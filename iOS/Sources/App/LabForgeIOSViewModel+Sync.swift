import Foundation
import LabForgeCore
import UIKit

enum IOSFolderSyncStatus: Equatable {
    case disabled
    case idle
    case syncing
    /// Synced, but some peer snapshots are still downloading from iCloud.
    case downloading
    case synced(Date)
    case error(String)
}

/// Two-way sync with the Mac app through a shared iCloud Drive (Files) folder.
///
/// Invariants (mirroring macOS `LabForgeViewModel+Sync.swift`):
/// - Every local write goes through `saveLocal`, which records its diff (`recordLocalSyncDiffIfNeeded`);
///   data merged from other devices is written by `applySyncedData` and never recorded as a local edit.
/// - Syncs are serialized: at most one round in flight, extra requests set `needsFollowUpSync`. A round that
///   raced with a local edit discards its stale merge and runs one follow-up round, so the newest local
///   edit is merged with peers instead of being overwritten.
/// - The `devices/` file presenter is only registered while the scene is active.
extension LabForgeIOSViewModel {

    static let localEditSyncDelay: Duration = .milliseconds(1200)

    var syncStatusText: String {
        switch syncStatus {
        case .disabled: return "未开启 · 选择 iCloud 云盘中与 Mac 共用的 LabForge 文件夹即可双向同步。"
        case .idle: return "已连接 \(syncFolderName)"
        case .syncing: return "正在同步…"
        case .downloading: return "已同步，另有 \(syncPendingDownloads) 份正在从 iCloud 下载"
        case .synced(let date): return "已同步 · \(Self.timeString(date))" + (syncPeers.isEmpty ? " · 尚未检测到其他设备" : " · 与 \(syncPeers.count) 台设备互通")
        case .error(let message): return "同步出错：\(message)"
        }
    }

    var isSyncing: Bool { syncTask != nil }

    /// Local edits not yet included in a successful sync round.
    var hasUnsyncedLocalChanges: Bool {
        hasPendingDebouncedSave || debouncedSyncTask != nil || localEditGeneration != syncedEditGeneration
    }

    // MARK: Lifecycle

    /// Called once at the end of `init`.
    func configureFolderSyncAtLaunch() {
        localDeviceName = syncFolderService.deviceIdentity.deviceName
        syncFolderName = syncFolderService.folderDisplayName ?? ""
        guard syncFolderService.hasConfiguredFolder else {
            isSyncEnabled = false
            syncStatus = .disabled
            return
        }
        isSyncEnabled = true
        syncStatus = .idle
        startSyncFolderWatching()
        performFolderSync(userInitiated: false)
    }

    /// `.active`: re-register the presenter and catch up with peers.
    func resumeFolderSyncAfterActivation() {
        guard isSyncEnabled else { return }
        startSyncFolderWatching()
        // A round already in flight (e.g. the launch sync) reads the newest peer files anyway.
        if syncTask == nil { triggerFolderSync() }
    }

    /// `.background`: unregister the presenter (iOS may kill suspended apps holding file presenters), then
    /// push unsynced local edits inside a background task so the Mac sees them promptly.
    func suspendFolderSyncForBackground() {
        syncFolderService.stopWatching()
        guard isSyncEnabled, canWriteRecords, hasUnsyncedLocalChanges || syncTask != nil else { return }
        beginBackgroundSyncTask()
        if syncTask != nil {
            needsFollowUpSync = needsFollowUpSync || localEditGeneration != syncedEditGeneration
        } else {
            performFolderSync(userInitiated: false)
        }
        if syncTask == nil { endBackgroundSyncTask() }
    }

    /// Background trigger (activation, folder events, local edits).
    func triggerFolderSync() {
        guard isSyncEnabled else { return }
        performFolderSync(userInitiated: false)
    }

    // MARK: Local edit tracking

    /// Records the diff of a local write into `syncState` and schedules a sync. Called by `saveLocal`
    /// after every successful write (never for data merged from other devices).
    func recordLocalSyncDiffIfNeeded(from previous: LabStoreData, to current: LabStoreData) {
        guard previous != current else { return }
        var state = syncState
        SyncDiffTracker.recordDiff(previous: previous, current: current, into: &state, at: Date())
        lastSyncedBaselineData = current
        localEditGeneration &+= 1
        if state != syncState {
            syncState = state
            try? syncEngine.saveLocalSyncState(state)
        }
        if isSyncEnabled { scheduleDebouncedSync() }
    }

    func scheduleDebouncedSync() {
        debouncedSyncTask?.cancel()
        debouncedSyncTask = Task { [weak self] in
            try? await Task.sleep(for: Self.localEditSyncDelay)
            guard !Task.isCancelled, let self else { return }
            self.debouncedSyncTask = nil
            // In the background only the protected round (started on `.background`) may touch the folder.
            guard self.isSceneActive || self.backgroundSyncTaskID != .invalid else { return }
            self.triggerFolderSync()
        }
    }

    // MARK: User actions

    /// Accepts a folder picked with `.fileImporter(allowedContentTypes: [.folder])`.
    func configureSyncFolder(from pickedURL: URL) {
        guard canWriteRecords else {
            show("数据文件受保护，暂时无法开启同步。", .error)
            return
        }
        let wasEnabled = isSyncEnabled
        do {
            _ = try syncFolderService.configureFolder(from: pickedURL)
        } catch {
            play(.warning)
            show(error.localizedDescription, .error)
            return
        }
        syncConfigGeneration &+= 1
        debouncedSyncTask?.cancel()
        debouncedSyncTask = nil
        syncTask?.cancel()
        syncTask = nil
        needsFollowUpSync = false
        isSyncEnabled = true
        syncFolderName = syncFolderService.folderDisplayName ?? pickedURL.lastPathComponent
        resetSyncResults()
        syncStatus = .idle
        startSyncFolderWatching()
        performFolderSync(userInitiated: true)
        play(.success)
        show(wasEnabled ? "已更换同步文件夹：\(syncFolderName)" : "已开启同步：\(syncFolderName)", .success)
    }

    /// Stops syncing and forgets the folder. Local data and every file in the shared folder are kept.
    func disconnectSyncFolder() {
        guard isSyncEnabled || syncFolderService.hasConfiguredFolder else { return }
        syncConfigGeneration &+= 1
        syncFolderService.clearFolder()
        debouncedSyncTask?.cancel()
        debouncedSyncTask = nil
        syncTask?.cancel()
        syncTask = nil
        needsFollowUpSync = false
        isSyncEnabled = false
        syncFolderName = ""
        resetSyncResults()
        syncStatus = .disabled
        endBackgroundSyncTask()
        show("已关闭同步。本机数据与共享文件夹中的文件都已保留。", .info)
    }

    func syncNow(userInitiated: Bool = true) {
        guard isSyncEnabled else { return }
        if syncTask != nil {
            needsFollowUpSync = true
            if userInitiated { show("正在同步，完成后会再同步一次。", .info) }
            return
        }
        performFolderSync(userInitiated: userInitiated)
    }

    /// For SwiftUI `.refreshable`: refreshes calendars / feeds and awaits the sync round (and its follow-up).
    func pullToRefreshSync() async {
        refreshNow()
        refreshCalendarSync()
        syncAllICSSubscriptions(userInitiated: false, onlyIfStale: true)
        guard isSyncEnabled else { return }
        if syncTask != nil {
            needsFollowUpSync = true
        } else {
            performFolderSync(userInitiated: true)
        }
        while let task = syncTask, !Task.isCancelled {
            await task.value
        }
    }

    // MARK: Private

    private func resetSyncResults() {
        syncPeers = []
        syncPendingDownloads = 0
        syncSkippedCorruptFiles = 0
        syncLastError = nil
    }

    private func setSyncError(_ message: String, userInitiated: Bool) {
        syncLastError = message
        syncStatus = .error(message)
        if userInitiated { show(message, .error) }
    }

    private func startSyncFolderWatching() {
        guard isSyncEnabled, isSceneActive, canWriteRecords else { return }
        do {
            guard let url = try syncFolderService.resolveFolderURL() else { return }
            syncFolderService.startWatching(folderURL: url, engine: syncEngine) { [weak self] in
                // Coalesce bursts of presenter callbacks (including echoes of our own snapshot write).
                guard let self, self.isSyncEnabled, self.isSceneActive else { return }
                self.scheduleDebouncedSync()
            }
        } catch {
            setSyncError(error.localizedDescription, userInitiated: false)
        }
    }

    private func performFolderSync(userInitiated: Bool) {
        guard isSyncEnabled else { return }
        guard canWriteRecords else {
            setSyncError("数据文件受保护，已暂停同步。", userInitiated: userInitiated)
            return
        }
        if syncTask != nil {
            needsFollowUpSync = true
            return
        }
        // Flush pending text edits first so their diff is recorded before the snapshot is taken.
        flushPendingSave()
        debouncedSyncTask?.cancel()
        debouncedSyncTask = nil

        let folderURL: URL
        do {
            guard let url = try syncFolderService.resolveFolderURL() else {
                isSyncEnabled = false
                syncStatus = .disabled
                return
            }
            folderURL = url
        } catch {
            setSyncError(error.localizedDescription, userInitiated: userInitiated)
            return
        }

        let startGeneration = localEditGeneration
        let startConfigGeneration = syncConfigGeneration
        let snapshotData = data
        let snapshotState = syncState
        let device = syncFolderService.deviceIdentity
        let engine = syncEngine
        syncStatus = .syncing
        syncTask = Task { [weak self] in
            // Phase 1 (read-only off main actor): never writes local sync-state.json or shared snapshot.
            let pulled: SyncPullResult
            do {
                pulled = try await IOSSyncFolderService.runPullAndMerge(
                    engine: engine, folderURL: folderURL, device: device,
                    localData: snapshotData, localState: snapshotState)
            } catch is CancellationError {
                self?.finishCancelledFolderSync(startConfigGeneration: startConfigGeneration)
                return
            } catch {
                self?.finishFolderSyncFailure(error, startConfigGeneration: startConfigGeneration, userInitiated: userInitiated)
                return
            }

            guard let self else { return }
            // Phase 2 (on MainActor): verify edit & folder generations before committing anything to disk.
            guard !Task.isCancelled, self.isSyncEnabled, self.syncConfigGeneration == startConfigGeneration else {
                self.finishCancelledFolderSync(startConfigGeneration: startConfigGeneration)
                return
            }

            let racedWithLocalEdit = self.localEditGeneration != startGeneration || self.data != snapshotData
            if racedWithLocalEdit {
                // Local records.json & sync-state.json were never touched by Phase 1; merge again immediately.
                self.syncTask = nil
                self.needsFollowUpSync = false
                self.performFolderSync(userInitiated: userInitiated)
                return
            }

            do {
                if pulled.didChangeLocalData {
                    try self.applySyncedData(pulled.mergedData, mergedState: pulled.mergedState,
                                             saveState: pulled.didChangeLocalState)
                } else if pulled.didChangeLocalState {
                    try self.syncEngine.saveLocalSyncState(pulled.mergedState)
                    self.syncState = pulled.mergedState
                }
            } catch {
                self.finishFolderSyncFailure(
                    LabStoreError.ioFailure("合并结果保存失败：\(error.localizedDescription)"),
                    startConfigGeneration: startConfigGeneration, userInitiated: userInitiated)
                return
            }

            // Re-check config generation before publishing (e.g., if background time expired or folder switched).
            guard !Task.isCancelled, self.isSyncEnabled, self.syncConfigGeneration == startConfigGeneration else {
                self.finishCancelledFolderSync(startConfigGeneration: startConfigGeneration)
                return
            }

            // Phase 3 (publish off main actor): publish the committed redacted snapshot (including any
            // immediate reconciliation mutation such as an auto-closed runaway session).
            let publishData = self.data
            let publishState = self.syncState
            let publishGeneration = self.localEditGeneration
            let didWrite: Bool
            do {
                didWrite = try await IOSSyncFolderService.runPublishSnapshot(
                    engine: engine, folderURL: folderURL, device: device,
                    data: publishData, syncState: publishState,
                    peers: pulled.peers, now: pulled.syncedAt)
            } catch is CancellationError {
                self.finishCancelledFolderSync(startConfigGeneration: startConfigGeneration)
                return
            } catch {
                self.finishFolderSyncFailure(error, startConfigGeneration: startConfigGeneration, userInitiated: userInitiated)
                return
            }

            let outcome = SyncOutcome(
                mergedData: publishData,
                mergedState: publishState,
                didChangeLocalData: pulled.didChangeLocalData,
                didChangeLocalState: pulled.didChangeLocalState,
                peers: pulled.peers,
                syncedAt: pulled.syncedAt,
                skippedCorruptFiles: pulled.skippedCorruptFiles,
                pendingDownloads: pulled.pendingDownloads,
                didWriteDeviceFile: didWrite
            )
            self.finishFolderSyncSuccess(outcome, startGeneration: publishGeneration,
                                         startConfigGeneration: startConfigGeneration, userInitiated: userInitiated)
        }
    }

    private func finishCancelledFolderSync(startConfigGeneration: UInt64) {
        guard syncConfigGeneration == startConfigGeneration else { return }
        syncTask = nil
        if syncStatus == .syncing {
            syncStatus = isSyncEnabled ? .idle : .disabled
        }
        if syncTask == nil { endBackgroundSyncTask() }
    }

    private func finishFolderSyncFailure(_ error: any Error, startConfigGeneration: UInt64, userInitiated: Bool) {
        guard syncConfigGeneration == startConfigGeneration else { return }
        syncTask = nil
        if isSyncEnabled { setSyncError(error.localizedDescription, userInitiated: false) }
        if userInitiated { show("同步失败：\(error.localizedDescription)", .error) }
        drainFollowUpSyncIfNeeded()
    }

    private func finishFolderSyncSuccess(_ outcome: SyncOutcome, startGeneration: UInt64,
                                         startConfigGeneration: UInt64, userInitiated: Bool) {
        guard syncConfigGeneration == startConfigGeneration else { return }
        syncTask = nil
        syncedEditGeneration = startGeneration
        if isSyncEnabled {
            syncPeers = outcome.peers
            lastSyncedAt = outcome.syncedAt
            syncPendingDownloads = outcome.pendingDownloads
            syncSkippedCorruptFiles = outcome.skippedCorruptFiles
            syncLastError = nil
            syncStatus = outcome.pendingDownloads > 0 ? .downloading : .synced(outcome.syncedAt)
        }
        if outcome.didChangeLocalData && !userInitiated { play(.selection) }
        if userInitiated { show(syncSummary(outcome), .success) }
        drainFollowUpSyncIfNeeded()
    }

    private func drainFollowUpSyncIfNeeded() {
        if needsFollowUpSync {
            needsFollowUpSync = false
            if isSyncEnabled { performFolderSync(userInitiated: false) }
        } else if syncStatus == .syncing {
            syncStatus = isSyncEnabled ? .idle : .disabled
        }
        if syncTask == nil { endBackgroundSyncTask() }
    }

    /// Persists data + sync state merged from other devices atomically before reconciling live
    /// focus / rest / countdown / alerts / ticker / ICS / shutdown state (never recorded as a local diff).
    func applySyncedData(_ merged: LabStoreData, mergedState: SyncState, saveState: Bool) throws {
        guard canWriteRecords else {
            throw LabStoreError.ioFailure("原始数据文件受保护，暂停同步写入。")
        }
        let previousData = data
        let previousState = syncState
        try store.save(merged)
        if saveState {
            do {
                try syncEngine.saveLocalSyncState(mergedState)
            } catch {
                try? store.save(previousData)
                syncState = previousState
                throw error
            }
        }
        syncState = mergedState
        lastSyncedBaselineData = merged
        adoptSyncedData(merged)
    }

    private func syncSummary(_ outcome: SyncOutcome) -> String {
        var text = outcome.peers.isEmpty ? "已同步（尚未检测到其他设备）" : "已同步，与 \(outcome.peers.count) 台设备互通"
        if outcome.didChangeLocalData { text += "，已合并其他设备的更新" }
        if outcome.pendingDownloads > 0 { text += "；另有 \(outcome.pendingDownloads) 份正在从 iCloud 下载" }
        if outcome.skippedCorruptFiles > 0 { text += "；跳过 \(outcome.skippedCorruptFiles) 份无法读取的文件" }
        return text + "。"
    }

    // MARK: Background task

    private func beginBackgroundSyncTask() {
        guard backgroundSyncTaskID == .invalid else { return }
        backgroundSyncTaskID = UIApplication.shared.beginBackgroundTask(withName: "LabForge.FolderSync") { [weak self] in
            // Called on the main thread shortly before the background time runs out: invalidate and cancel
            // any in-flight sync so security-scoped folder access is released before iOS suspends us.
            MainActor.assumeIsolated {
                guard let self else { return }
                self.syncConfigGeneration &+= 1
                self.debouncedSyncTask?.cancel()
                self.debouncedSyncTask = nil
                self.syncTask?.cancel()
                self.syncTask = nil
                self.needsFollowUpSync = false
                if self.syncStatus == .syncing {
                    self.syncStatus = self.isSyncEnabled ? .idle : .disabled
                }
                self.endBackgroundSyncTask()
            }
        }
    }

    private func endBackgroundSyncTask() {
        guard backgroundSyncTaskID != .invalid else { return }
        let id = backgroundSyncTaskID
        backgroundSyncTaskID = .invalid
        UIApplication.shared.endBackgroundTask(id)
    }
}
