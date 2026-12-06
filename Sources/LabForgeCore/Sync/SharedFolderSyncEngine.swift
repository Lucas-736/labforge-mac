import Foundation

/// Syncs `LabStoreData` through a shared folder (typically an iCloud Drive folder chosen by the user).
///
/// Layout inside `folderURL`:
/// - `devices/<sanitizedDeviceID>.json` — one `LabSyncEnvelope` per device; each device writes only its own file;
/// - `sync-manifest.json` — best-effort metadata (format version, known devices).
///
/// All shared-folder IO goes through `NSFileCoordinator`. Unreadable or corrupt peer files are skipped
/// and never touch local data. A device file is rewritten only when its content (ignoring `exportedAt`)
/// changes, so polling or folder-watcher wake-ups never cause a sync loop.
///
/// Pure Foundation; works the same on macOS and iOS.
public struct SharedFolderSyncEngine: Sendable {
    public static let devicesDirectoryName = "devices"
    public static let manifestFileName = "sync-manifest.json"
    public static let syncStateFileName = "sync-state.json"
    public static let manifestFormatVersion = 1

    /// Local `sync-state.json` (never placed in the shared folder).
    public let syncStateURL: URL

    public init(syncStateURL: URL) {
        self.syncStateURL = syncStateURL
    }

    /// Uses `sync-state.json` beside the store's `records.json`.
    public init(persistenceStore: LabPersistenceStore = LabPersistenceStore()) {
        self.init(syncStateURL: persistenceStore.fileURL.deletingLastPathComponent()
            .appendingPathComponent(Self.syncStateFileName))
    }

    // MARK: Local state

    /// Returns `SyncState()` when the file is missing or unreadable.
    public func loadLocalSyncState() -> SyncState {
        guard let raw = try? Data(contentsOf: syncStateURL),
              let state = try? LabPersistenceStore.makeDecoder().decode(SyncState.self, from: raw) else {
            return SyncState()
        }
        return state
    }

    public func saveLocalSyncState(_ state: SyncState) throws {
        do {
            let encoded = try LabPersistenceStore.makeEncoder().encode(state)
            try FileManager.default.createDirectory(at: syncStateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoded.write(to: syncStateURL, options: .atomic)
        } catch {
            throw LabStoreError.ioFailure(error.localizedDescription)
        }
    }

    // MARK: Shared folder layout

    public func devicesDirectoryURL(in folderURL: URL) -> URL {
        folderURL.appendingPathComponent(Self.devicesDirectoryName, isDirectory: true)
    }

    public func deviceFileURL(for deviceID: String, in folderURL: URL) -> URL {
        devicesDirectoryURL(in: folderURL).appendingPathComponent(Self.sanitizedDeviceID(deviceID) + ".json")
    }

    /// ASCII letters, digits and `-` only (max 64 characters); `"device"` when nothing remains.
    public static func sanitizedDeviceID(_ deviceID: String) -> String {
        let allowed = deviceID.unicodeScalars.filter { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-") }
        let cleaned = String(String.UnicodeScalarView(allowed.prefix(64)))
        return cleaned.isEmpty ? "device" : cleaned
    }

    // MARK: Synchronize

    /// Phase 1 (read-only): bootstrap state → coordinate & enumerate peers → merge.
    ///
    /// Does NOT write local `sync-state.json` or the shared device snapshot, so a `@MainActor` caller can
    /// check edit & folder-configuration generations before committing locally and then calling
    /// `publishSnapshot`.
    public func pullAndMerge(
        folderURL: URL,
        device: SyncDeviceIdentity,
        localData: LabStoreData,
        localState: SyncState,
        now: Date = Date()
    ) throws -> SyncPullResult {
        try Task.checkCancellation()
        let bootstrapped = SyncDiffTracker.bootstrapState(for: localData, existing: localState, at: now)
        let devicesURL = devicesDirectoryURL(in: folderURL)
        let ownName = Self.sanitizedDeviceID(device.deviceID) + ".json"
        let scan = try readPeers(in: devicesURL, excludingFileName: ownName, ownDeviceID: device.deviceID)
        try Task.checkCancellation()

        let merged = SyncMergeEngine.merge(localData: localData, localState: bootstrapped, remotes: scan.envelopes, now: now)
        let peers = scan.envelopes
            .map { SyncPeerInfo(device: $0.device, lastExportedAt: $0.exportedAt) }
            .sorted { $0.device.deviceID < $1.device.deviceID }

        return SyncPullResult(
            mergedData: merged.data,
            mergedState: merged.state,
            didChangeLocalData: merged.didChangeData,
            didChangeLocalState: merged.state != localState,
            peers: peers,
            syncedAt: now,
            skippedCorruptFiles: scan.skipped,
            pendingDownloads: scan.pending
        )
    }

    /// Phase 2 (publish): writes this device's redacted snapshot (`devices/<id>.json`) if its content
    /// changed (ignoring `exportedAt`) and updates `sync-manifest.json` if the known device set changed.
    ///
    /// Device-local settings are stripped via `LabSyncEnvelope.redactedForSharing` before encoding.
    @discardableResult
    public func publishSnapshot(
        folderURL: URL,
        device: SyncDeviceIdentity,
        data: LabStoreData,
        syncState: SyncState,
        peers: [SyncPeerInfo],
        now: Date = Date()
    ) throws -> Bool {
        try Task.checkCancellation()
        let devicesURL = devicesDirectoryURL(in: folderURL)
        do {
            try FileManager.default.createDirectory(at: devicesURL, withIntermediateDirectories: true)
        } catch {
            throw LabStoreError.ioFailure(error.localizedDescription)
        }
        let ownName = Self.sanitizedDeviceID(device.deviceID) + ".json"
        let ownURL = devicesURL.appendingPathComponent(ownName)
        let redacted = LabSyncEnvelope.redactedForSharing(data)
        let envelope = LabSyncEnvelope(device: device, exportedAt: now, data: redacted, syncState: syncState)
        let didWrite = try writeIfChanged(envelope, to: ownURL)
        writeManifestIfNeeded(in: folderURL, devices: [device] + peers.map(\.device), now: now)
        return didWrite
    }

    /// Convenience single-call sync round (used by unit tests & single-threaded callers):
    /// pull & merge → publish redacted snapshot → persist local `sync-state.json` if changed.
    ///
    /// Multi-threaded UI coordinators should call `pullAndMerge`, commit locally on `@MainActor` after
    /// checking edit/config generations, and then call `publishSnapshot`.
    public func synchronize(
        folderURL: URL,
        device: SyncDeviceIdentity,
        localData: LabStoreData,
        localState: SyncState,
        now: Date = Date()
    ) throws -> SyncOutcome {
        let pulled = try pullAndMerge(folderURL: folderURL, device: device,
                                      localData: localData, localState: localState, now: now)
        let didWrite = try publishSnapshot(folderURL: folderURL, device: device,
                                           data: pulled.mergedData, syncState: pulled.mergedState,
                                           peers: pulled.peers, now: now)
        if pulled.didChangeLocalState {
            try saveLocalSyncState(pulled.mergedState)
        }
        return SyncOutcome(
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
    }

    // MARK: Reading peers

    private struct PeerScan {
        var envelopes: [LabSyncEnvelope] = []
        var skipped = 0
        var pending = 0
    }

    private func readPeers(in devicesURL: URL, excludingFileName ownName: String, ownDeviceID: String) throws -> PeerScan {
        var scan = PeerScan()
        let keys: [URLResourceKey] = [.isRegularFileKey, .ubiquitousItemDownloadingStatusKey]
        let entries = try coordinatedListDirectory(devicesURL, keys: keys)
        guard !entries.isEmpty else { return scan }

        for url in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            try Task.checkCancellation()
            let name = url.lastPathComponent
            // Evicted iCloud placeholder: `.<name>.json.icloud`.
            if name.hasPrefix("."), name.hasSuffix(".json.icloud") {
                let realName = String(name.dropFirst().dropLast(".icloud".count))
                guard realName != ownName else { continue }
                requestDownload(of: devicesURL.appendingPathComponent(realName), fallback: url)
                scan.pending += 1
                continue
            }
            guard !name.hasPrefix("."), url.pathExtension == "json", name != ownName else { continue }

            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isRegularFile == false { continue }
            // Evicted or downloading iCloud file presented under its normal `.json` path:
            // trigger download and defer reading until `.current` so we never misclassify it as corrupt.
            if let status = values?.ubiquitousItemDownloadingStatus, status != .current {
                requestDownload(of: url, fallback: nil)
                scan.pending += 1
                continue
            }

            guard let raw = coordinatedRead(url) else {
                scan.skipped += 1
                continue
            }
            guard let envelope = Self.validatedPeer(raw),
                  Self.sanitizedDeviceID(envelope.device.deviceID) != Self.sanitizedDeviceID(ownDeviceID) else {
                scan.skipped += 1
                continue
            }
            scan.envelopes.append(envelope)
        }
        return scan
    }

    /// Coordinates directory enumeration of `devices/` and propagates errors instead of pretending no peers exist.
    /// Returns `[]` only when the `devices/` directory simply does not exist yet on a first-ever sync.
    private func coordinatedListDirectory(_ devicesURL: URL, keys: [URLResourceKey]) throws -> [URL] {
        let fm = FileManager.default
        let parentURL = devicesURL.deletingLastPathComponent()
        var isParentDir: ObjCBool = false
        guard fm.fileExists(atPath: parentURL.path, isDirectory: &isParentDir), isParentDir.boolValue else {
            throw LabStoreError.ioFailure("找不到同步文件夹：\(parentURL.lastPathComponent)")
        }
        var isDevicesDir: ObjCBool = false
        if !fm.fileExists(atPath: devicesURL.path, isDirectory: &isDevicesDir) {
            return []
        }
        if !isDevicesDir.boolValue {
            throw LabStoreError.ioFailure("同步目录中的 devices 不是文件夹。")
        }
        var coordinationError: NSError?
        var readError: Error?
        var entries: [URL] = []
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: devicesURL, options: [], error: &coordinationError) { dirURL in
            do {
                entries = try fm.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: keys, options: [])
            } catch {
                readError = error
            }
        }
        if let error = coordinationError ?? readError {
            if let cocoa = error as? CocoaError, cocoa.code == .fileReadNoSuchFile {
                return []
            }
            throw LabStoreError.ioFailure(error.localizedDescription)
        }
        return entries
    }

    /// Decodes a peer snapshot, rejecting future formats and repairing duplicate / inverted records.
    static func validatedPeer(_ raw: Data) -> LabSyncEnvelope? {
        guard var envelope = try? LabSyncEnvelope.decode(from: raw),
              (1...LabSyncEnvelope.currentEnvelopeVersion).contains(envelope.envelopeVersion),
              (1...LabStoreData.currentSchemaVersion).contains(envelope.data.schemaVersion),
              envelope.syncState.schemaVersion <= SyncState.currentSchemaVersion else { return nil }
        var sessionsByID: [UUID: LabSession] = [:]
        for s in envelope.data.sessions {
            if let end = s.endTime, end < s.startTime { continue }
            if let current = sessionsByID[s.id], current.updatedAt >= s.updatedAt { continue }
            sessionsByID[s.id] = s
        }
        envelope.data.sessions = Array(sessionsByID.values)
        envelope.data = LabPersistenceStore.deduplicatePlanning(envelope.data)
        return envelope
    }

    private func requestDownload(of url: URL, fallback: URL?) {
        do {
            try FileManager.default.startDownloadingUbiquitousItem(at: url)
        } catch {
            if let fallback { try? FileManager.default.startDownloadingUbiquitousItem(at: fallback) }
        }
    }

    private func coordinatedRead(_ url: URL) -> Data? {
        var coordinationError: NSError?
        var result: Data?
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [], error: &coordinationError) { readURL in
            result = try? Data(contentsOf: readURL)
        }
        return coordinationError == nil ? result : nil
    }

    // MARK: Writing

    /// Writes `envelope` unless the file already holds the same content (ignoring `exportedAt`).
    private func writeIfChanged(_ envelope: LabSyncEnvelope, to url: URL) throws -> Bool {
        let fingerprint = try envelope.contentFingerprint()
        if let existingRaw = coordinatedRead(url),
           let existing = try? LabSyncEnvelope.decode(from: existingRaw),
           (try? existing.contentFingerprint()) == fingerprint {
            return false
        }
        let encoded = try envelope.encodedJSON()
        try coordinatedWrite(encoded, to: url)
        return true
    }

    private func coordinatedWrite(_ data: Data, to url: URL) throws {
        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { writeURL in
            do { try data.write(to: writeURL, options: .atomic) } catch { writeError = error }
        }
        if let error = coordinationError ?? writeError {
            throw LabStoreError.ioFailure(error.localizedDescription)
        }
    }

    private struct Manifest: Codable, Equatable {
        var formatVersion: Int
        var updatedAt: Date
        var knownDevices: [SyncDeviceIdentity]
    }

    /// Best effort: rewritten only when the set of known devices changes; failures are ignored.
    private func writeManifestIfNeeded(in folderURL: URL, devices: [SyncDeviceIdentity], now: Date) {
        let url = folderURL.appendingPathComponent(Self.manifestFileName)
        let existing = coordinatedRead(url).flatMap { try? LabPersistenceStore.makeDecoder().decode(Manifest.self, from: $0) }
        // Devices seen this round override; devices whose file is temporarily unavailable are kept.
        var byID: [String: SyncDeviceIdentity] = [:]
        for d in existing?.knownDevices ?? [] { byID[d.deviceID] = d }
        for d in devices { byID[d.deviceID] = d }
        let known = byID.values.sorted { $0.deviceID < $1.deviceID }
        if let existing, existing.formatVersion == Self.manifestFormatVersion, existing.knownDevices == known {
            return
        }
        let manifest = Manifest(formatVersion: Self.manifestFormatVersion, updatedAt: now, knownDevices: known)
        guard let encoded = try? LabPersistenceStore.makeEncoder().encode(manifest) else { return }
        try? coordinatedWrite(encoded, to: url)
    }
}
