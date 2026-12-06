import Foundation
import LabForgeCore

/// Shared-folder (iCloud Drive) sync plumbing for the Mac app: per-install device identity and
/// configuration in `UserDefaults`, a debounced folder watcher, and off-main `synchronize` calls.
///
/// Merging and file layout live in `LabForgeCore.SharedFolderSyncEngine`; this service never touches
/// `records.json` itself.
@MainActor
final class FolderSyncService {
    static let deviceIDKey = "LabForge.sync.deviceID"
    static let enabledKey = "LabForge.sync.enabled"
    static let folderPathKey = "LabForge.sync.folderPath"

    private let defaults: UserDefaults
    /// Stable per-install identifier (generated once).
    let deviceID: String
    private var watcher: SharedFolderWatcher?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let stored = defaults.string(forKey: Self.deviceIDKey), !stored.isEmpty {
            deviceID = stored
        } else {
            let generated = UUID().uuidString
            defaults.set(generated, forKey: Self.deviceIDKey)
            deviceID = generated
        }
    }

    // MARK: Configuration

    var device: SyncDeviceIdentity {
        SyncDeviceIdentity(deviceID: deviceID, deviceName: Self.localDeviceName, platform: .macOS)
    }

    static var localDeviceName: String { Host.current().localizedName ?? "Mac" }

    var isEnabled: Bool {
        get { defaults.bool(forKey: Self.enabledKey) }
        set { defaults.set(newValue, forKey: Self.enabledKey) }
    }

    var folderURL: URL? {
        get {
            guard let path = defaults.string(forKey: Self.folderPathKey), !path.isEmpty else { return nil }
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        set { defaults.set(newValue?.standardizedFileURL.path, forKey: Self.folderPathKey) }
    }

    // MARK: iCloud Drive

    nonisolated static var iCloudDriveRootURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
    }

    nonisolated static var defaultSyncFolderURL: URL {
        iCloudDriveRootURL.appendingPathComponent("LabForge", isDirectory: true)
    }

    nonisolated static var isICloudDriveAvailable: Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: iCloudDriveRootURL.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// `iCloud 云盘 / LabForge` inside iCloud Drive, otherwise a `~`-abbreviated path.
    nonisolated static func displayPath(for url: URL) -> String {
        let path = url.standardizedFileURL.path
        let root = iCloudDriveRootURL.standardizedFileURL.path
        if path == root { return "iCloud 云盘" }
        if path.hasPrefix(root + "/") {
            let components = path.dropFirst(root.count + 1).split(separator: "/").map(String.init)
            return (["iCloud 云盘"] + components).joined(separator: " / ")
        }
        return (path as NSString).abbreviatingWithTildeInPath
    }

    // MARK: Watching

    /// Watches `<folderURL>/devices/` (directory events + coordinated iCloud updates) and calls
    /// `onChange` on the main actor once a burst of events has been quiet for ~1 second.
    func startWatching(folderURL: URL, onChange: @escaping @MainActor @Sendable () -> Void) {
        stopWatching()
        let devicesURL = folderURL.appendingPathComponent(SharedFolderSyncEngine.devicesDirectoryName, isDirectory: true)
        try? FileManager.default.createDirectory(at: devicesURL, withIntermediateDirectories: true)
        let watcher = SharedFolderWatcher(directoryURL: devicesURL, debounce: 1.0, onChange: onChange)
        watcher.start()
        self.watcher = watcher
    }

    func stopWatching() {
        watcher?.stop()
        watcher = nil
    }

    func shutdown() {
        stopWatching()
    }

    // MARK: Synchronize

    /// Phase 1 (read-only): reads peer snapshots and computes the merge off the main actor without
    /// writing local `sync-state.json` or the device file. Propagates parent task cancellation cleanly.
    nonisolated func runPullAndMerge(
        engine: SharedFolderSyncEngine,
        folderURL: URL,
        device: SyncDeviceIdentity,
        localData: LabStoreData,
        localState: SyncState
    ) async throws -> SyncPullResult {
        let work = Task.detached(priority: .utility) { () throws -> SyncPullResult in
            try Task.checkCancellation()
            return try engine.pullAndMerge(folderURL: folderURL, device: device,
                                           localData: localData, localState: localState, now: Date())
        }
        return try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }

    /// Phase 2 (publish): writes this device's redacted snapshot off the main actor if its content changed.
    /// Propagates parent task cancellation cleanly.
    nonisolated func runPublishSnapshot(
        engine: SharedFolderSyncEngine,
        folderURL: URL,
        device: SyncDeviceIdentity,
        data: LabStoreData,
        syncState: SyncState,
        peers: [SyncPeerInfo],
        now: Date
    ) async throws -> Bool {
        let work = Task.detached(priority: .utility) { () throws -> Bool in
            try Task.checkCancellation()
            return try engine.publishSnapshot(folderURL: folderURL, device: device,
                                              data: data, syncState: syncState, peers: peers, now: now)
        }
        return try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }
}

// MARK: - Watcher

/// Directory watcher combining a `DispatchSource` vnode source with an `NSFilePresenter`
/// (the latter sees iCloud Drive downloads and other coordinated writes).
///
/// All mutable state is confined to `queue`.
final class SharedFolderWatcher: @unchecked Sendable {
    private let directoryURL: URL
    private let debounce: TimeInterval
    private let onChange: @MainActor @Sendable () -> Void
    private let queue = DispatchQueue(label: "com.labforge.sync.folder-watcher", qos: .utility)
    private var source: DispatchSourceFileSystemObject?
    private var presenter: DevicesFolderPresenter?
    private var pendingWork: DispatchWorkItem?
    private var isStopped = false

    init(directoryURL: URL, debounce: TimeInterval, onChange: @escaping @MainActor @Sendable () -> Void) {
        self.directoryURL = directoryURL
        self.debounce = debounce
        self.onChange = onChange
    }

    func start() {
        let presenter = DevicesFolderPresenter(url: directoryURL) { [weak self] in self?.noteEvent() }
        queue.sync {
            guard !isStopped, source == nil else { return }
            let fd = open(directoryURL.path, O_EVTONLY)
            if fd >= 0 {
                let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .extend], queue: queue)
                source.setEventHandler { [weak self] in self?.scheduleNotify() }
                source.setCancelHandler { close(fd) }
                source.resume()
                self.source = source
            }
            self.presenter = presenter
        }
        NSFileCoordinator.addFilePresenter(presenter)
    }

    func stop() {
        let presenter: DevicesFolderPresenter? = queue.sync {
            isStopped = true
            pendingWork?.cancel()
            pendingWork = nil
            source?.cancel()
            source = nil
            let p = self.presenter
            self.presenter = nil
            return p
        }
        if let presenter { NSFileCoordinator.removeFilePresenter(presenter) }
    }

    private func noteEvent() {
        queue.async { [weak self] in self?.scheduleNotify() }
    }

    /// Runs on `queue`.
    private func scheduleNotify() {
        guard !isStopped else { return }
        pendingWork?.cancel()
        let onChange = onChange
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isStopped else { return }
            self.pendingWork = nil
            Task { @MainActor in onChange() }
        }
        pendingWork = work
        queue.asyncAfter(deadline: .now() + debounce, execute: work)
    }
}

/// Reports coordinated changes inside the watched `devices/` directory.
private final class DevicesFolderPresenter: NSObject, NSFilePresenter, @unchecked Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue: OperationQueue
    private let onEvent: @Sendable () -> Void

    init(url: URL, onEvent: @escaping @Sendable () -> Void) {
        presentedItemURL = url
        let queue = OperationQueue()
        queue.name = "com.labforge.sync.folder-presenter"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        presentedItemOperationQueue = queue
        self.onEvent = onEvent
        super.init()
    }

    func presentedItemDidChange() { onEvent() }
    func presentedSubitemDidChange(at url: URL) { onEvent() }
    func presentedSubitemDidAppear(at url: URL) { onEvent() }
    func presentedSubitem(at oldURL: URL, didMoveTo newURL: URL) { onEvent() }
    func accommodatePresentedSubitemDeletion(at url: URL, completionHandler: @escaping @Sendable (Error?) -> Void) {
        onEvent()
        completionHandler(nil)
    }
}
