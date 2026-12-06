import AppKit
import Foundation
import LabForgeCore

/// Two-way sync with the iPhone app through a shared iCloud Drive folder.
///
/// Invariants:
/// - Every local write to `records.json` records its diff (`recordLocalSyncDiffIfNeeded`); data merged
///   from other devices is written by `applySyncedData` and is never recorded as a local edit.
/// - Syncs are serialized. A round that raced with a local edit discards its stale merge and runs
///   one follow-up round, so the newest local edit is merged with peers instead of being overwritten.
extension LabForgeViewModel {

    enum FolderSyncStatus: Equatable {
        case disabled
        case idle
        case syncing
        /// Synced, but some peer snapshots are still downloading from iCloud.
        case downloading
        case synced(Date)
        case error(String)
    }

    enum FolderSyncTrigger {
        case launch, activation, wake, folderChange, localEdit, user, followUp
    }

    static let localEditSyncDelay: Duration = .milliseconds(1200)

    // MARK: Lifecycle

    /// Called once at the end of `init`.
    func configureFolderSyncAtLaunch() {
        isICloudDriveAvailable = FolderSyncService.isICloudDriveAvailable
        localDeviceName = folderSyncService.device.deviceName
        if let url = folderSyncService.folderURL {
            syncFolderURL = url
            syncFolderPath = FolderSyncService.displayPath(for: url)
        }
        guard folderSyncService.isEnabled, let url = folderSyncService.folderURL else {
            isSyncEnabled = false
            syncStatus = .disabled
            return
        }
        activateFolderSync(at: url, trigger: .launch)
    }

    /// Cancels sync work and tears down the folder watcher. Called from `shutdown()`.
    func shutdownFolderSync() {
        syncConfigGeneration &+= 1
        debouncedSyncTask?.cancel()
        debouncedSyncTask = nil
        syncTask?.cancel()
        syncTask = nil
        needsFollowUpSync = false
        folderSyncService.shutdown()
    }

    /// Background trigger (activation, wake, folder events, local edits).
    func triggerFolderSync(reason: FolderSyncTrigger) {
        guard !isShutDown, isSyncEnabled else { return }
        performFolderSync(userInitiated: false)
    }

    // MARK: Local edit tracking

    /// Records the diff of a local write into `syncState` and schedules a sync. Called after every
    /// successful `save(_:)` (and never for data merged from other devices).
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
        if isSyncEnabled && !isShutDown { scheduleDebouncedSync() }
    }

    func scheduleDebouncedSync() {
        debouncedSyncTask?.cancel()
        debouncedSyncTask = Task { [weak self] in
            try? await Task.sleep(for: Self.localEditSyncDelay)
            guard !Task.isCancelled, let self, !self.isShutDown else { return }
            self.debouncedSyncTask = nil
            self.triggerFolderSync(reason: .localEdit)
        }
    }

    // MARK: User actions

    func enableDefaultICloudDriveSync() {
        isICloudDriveAvailable = FolderSyncService.isICloudDriveAvailable
        guard isICloudDriveAvailable else {
            show("未检测到 iCloud 云盘，请在「系统设置 → Apple 账户 → iCloud」中打开 iCloud 云盘，或选择其他文件夹。", .error)
            return
        }
        let url = FolderSyncService.defaultSyncFolderURL
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        } catch {
            show("无法创建同步文件夹：\(error.localizedDescription)", .error)
            return
        }
        enableFolderSync(at: url)
    }

    func chooseCustomSyncFolder() {
        let panel = NSOpenPanel()
        panel.title = "选择 LabForge 同步文件夹"
        panel.message = "选择 iPhone 版也能访问的文件夹（推荐 iCloud 云盘中的 LabForge 文件夹）。"
        panel.prompt = "使用此文件夹"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if let current = syncFolderURL, FileManager.default.fileExists(atPath: current.path) {
            panel.directoryURL = current
        } else if FolderSyncService.isICloudDriveAvailable {
            panel.directoryURL = FolderSyncService.iCloudDriveRootURL
        }
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        enableFolderSync(at: url.standardizedFileURL)
    }

    /// Stops syncing. Local `records.json` and the shared folder are left untouched.
    func disableSync() {
        guard isSyncEnabled else { return }
        syncConfigGeneration &+= 1
        folderSyncService.isEnabled = false
        folderSyncService.stopWatching()
        debouncedSyncTask?.cancel()
        debouncedSyncTask = nil
        syncTask?.cancel()
        syncTask = nil
        needsFollowUpSync = false
        isSyncEnabled = false
        syncStatus = .disabled
        syncPeers = []
        syncPendingDownloads = 0
        syncSkippedCorruptFiles = 0
        syncLastError = nil
        show("已关闭同步。本机数据与共享文件夹中的文件都已保留。", .info)
    }

    func syncNow() {
        guard isSyncEnabled else { return }
        if syncTask != nil {
            needsFollowUpSync = true
            show("正在同步，完成后会再同步一次。", .info)
            return
        }
        performFolderSync(userInitiated: true)
    }

    func revealSyncFolderInFinder() {
        guard let url = syncFolderURL else { return }
        guard FileManager.default.fileExists(atPath: url.path) else {
            show("同步文件夹不存在：\(syncFolderPath)", .error)
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: Private

    private func enableFolderSync(at url: URL) {
        guard canWriteRecords else {
            show("数据文件受保护，暂时无法开启同步。", .error)
            return
        }
        let wasEnabled = isSyncEnabled
        folderSyncService.folderURL = url
        folderSyncService.isEnabled = true
        activateFolderSync(at: url, trigger: .user)
        show(wasEnabled ? "已更换同步文件夹：\(syncFolderPath)" : "已开启同步：\(syncFolderPath)", .success)
    }

    private func activateFolderSync(at url: URL, trigger: FolderSyncTrigger) {
        syncConfigGeneration &+= 1
        debouncedSyncTask?.cancel()
        debouncedSyncTask = nil
        syncTask?.cancel()
        syncTask = nil
        needsFollowUpSync = false
        isSyncEnabled = true
        syncFolderURL = url
        syncFolderPath = FolderSyncService.displayPath(for: url)
        syncPeers = []
        syncPendingDownloads = 0
        syncSkippedCorruptFiles = 0
        syncLastError = nil
        syncStatus = .idle
        guard canWriteRecords else {
            let message = "数据文件受保护，已暂停同步。"
            syncLastError = message
            syncStatus = .error(message)
            return
        }
        folderSyncService.startWatching(folderURL: url) { [weak self] in
            guard let self, !self.isShutDown else { return }
            self.triggerFolderSync(reason: .folderChange)
        }
        performFolderSync(userInitiated: trigger == .user)
    }

    private func performFolderSync(userInitiated: Bool) {
        guard !isShutDown, isSyncEnabled, let folderURL = syncFolderURL else { return }
        guard canWriteRecords else {
            let message = "数据文件受保护，已暂停同步。"
            syncLastError = message
            syncStatus = .error(message)
            return
        }
        if syncTask != nil {
            needsFollowUpSync = true
            return
        }
        // Flush pending text edits first so their diff is recorded before the snapshot is taken.
        if hasPendingDebouncedSave { persist() }
        debouncedSyncTask?.cancel()
        debouncedSyncTask = nil

        let parent = folderURL.deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: parent.path) else {
            let message = "找不到同步文件夹所在位置（\(syncFolderPath)），请检查 iCloud 云盘或更换文件夹。"
            syncLastError = message
            syncStatus = .error(message)
            if userInitiated { show(message, .error) }
            return
        }

        let startGeneration = localEditGeneration
        let startConfigGeneration = syncConfigGeneration
        let snapshotData = data
        let snapshotState = syncState
        let device = folderSyncService.device
        let engine = syncEngine
        let service = folderSyncService
        syncStatus = .syncing
        syncTask = Task { [weak self] in
            // Phase 1 (read-only off main actor): never writes local sync-state.json or shared snapshot.
            let pulled: SyncPullResult
            do {
                pulled = try await service.runPullAndMerge(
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
            // Phase 2 (on MainActor): verify generations before committing anything to disk.
            guard !Task.isCancelled, !self.isShutDown, self.isSyncEnabled,
                  self.syncConfigGeneration == startConfigGeneration else {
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

            // Re-check config generation before publishing (e.g., if reconcile triggered shutdown/disable).
            guard !Task.isCancelled, !self.isShutDown, self.isSyncEnabled,
                  self.syncConfigGeneration == startConfigGeneration else {
                self.finishCancelledFolderSync(startConfigGeneration: startConfigGeneration)
                return
            }

            // Phase 3 (publish off main actor): publish the committed redacted snapshot (including any
            // immediate reconciliation mutation such as an auto-closed runaway session).
            let publishData = self.data
            let publishState = self.syncState
            let didWrite: Bool
            do {
                didWrite = try await service.runPublishSnapshot(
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
                mergedData: pulled.mergedData,
                mergedState: pulled.mergedState,
                didChangeLocalData: pulled.didChangeLocalData,
                didChangeLocalState: pulled.didChangeLocalState,
                peers: pulled.peers,
                syncedAt: pulled.syncedAt,
                skippedCorruptFiles: pulled.skippedCorruptFiles,
                pendingDownloads: pulled.pendingDownloads,
                didWriteDeviceFile: didWrite
            )
            self.finishFolderSyncSuccess(outcome, startConfigGeneration: startConfigGeneration, userInitiated: userInitiated)
        }
    }

    private func finishCancelledFolderSync(startConfigGeneration: UInt64) {
        guard syncConfigGeneration == startConfigGeneration else { return }
        syncTask = nil
        if syncStatus == .syncing {
            syncStatus = isSyncEnabled ? .idle : .disabled
        }
    }

    private func finishFolderSyncFailure(_ error: Error, startConfigGeneration: UInt64, userInitiated: Bool) {
        guard !isShutDown, syncConfigGeneration == startConfigGeneration else { return }
        syncTask = nil
        let message = error.localizedDescription
        if isSyncEnabled {
            syncLastError = message
            syncStatus = .error(message)
        }
        if userInitiated { show("同步失败：\(message)", .error) }
        drainFollowUpSyncIfNeeded()
    }

    private func finishFolderSyncSuccess(_ outcome: SyncOutcome, startConfigGeneration: UInt64, userInitiated: Bool) {
        guard !isShutDown, syncConfigGeneration == startConfigGeneration else { return }
        syncTask = nil
        if isSyncEnabled {
            syncPeers = outcome.peers
            lastSyncedAt = outcome.syncedAt
            syncPendingDownloads = outcome.pendingDownloads
            syncSkippedCorruptFiles = outcome.skippedCorruptFiles
            syncLastError = nil
            syncStatus = outcome.pendingDownloads > 0 ? .downloading : .synced(outcome.syncedAt)
        }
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
    }

    private func syncSummary(_ outcome: SyncOutcome) -> String {
        var text = outcome.peers.isEmpty ? "已同步（尚未检测到其他设备）" : "已同步，与 \(outcome.peers.count) 台设备互通"
        if outcome.didChangeLocalData { text += "，已合并其他设备的更新" }
        if outcome.pendingDownloads > 0 { text += "；另有 \(outcome.pendingDownloads) 份正在从 iCloud 下载" }
        if outcome.skippedCorruptFiles > 0 { text += "；跳过 \(outcome.skippedCorruptFiles) 份无法读取的文件" }
        return text + "。"
    }
}
