import Foundation
import LabForgeCore
import UIKit

/// Watches the shared `devices/` folder for peer changes.
///
/// `NSFilePresenter` callbacks arrive on `presentedItemOperationQueue` (a private serial queue), so the
/// class is `@unchecked Sendable`: its only state is immutable after `init`, and every notification is
/// forwarded to the main actor through the `@Sendable` `onChange` closure.
final class FolderFilePresenter: NSObject, NSFilePresenter, @unchecked Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue: OperationQueue
    private let onChange: @Sendable () -> Void

    init(url: URL, onChange: @escaping @Sendable () -> Void) {
        self.presentedItemURL = url
        let queue = OperationQueue()
        queue.name = "com.labforge.ios.folder-presenter"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        self.presentedItemOperationQueue = queue
        self.onChange = onChange
        super.init()
    }

    func presentedItemDidChange() { onChange() }
    func presentedSubitemDidChange(at url: URL) { onChange() }
    func presentedSubitemDidAppear(at url: URL) { onChange() }
    func presentedSubitem(at oldURL: URL, didMoveTo newURL: URL) { onChange() }
}

/// iCloud Drive (or any Files provider) shared-folder sync plumbing for iOS.
///
/// - Persists a stable per-install `deviceID` and the security-scoped folder bookmark in `UserDefaults`.
/// - Every sync round runs off the main actor while holding a balanced
///   `startAccessingSecurityScopedResource()` / `stopAccessingSecurityScopedResource()` pair.
/// - The `devices/` `NSFilePresenter` is only registered while the scene is active; iOS may terminate a
///   suspended app that keeps file coordination presenters registered, so `stopWatching()` runs on
///   every transition away from `.active`.
@MainActor
final class IOSSyncFolderService {

    enum FolderError: LocalizedError {
        case accessDenied
        case bookmarkFailed(String)
        case bookmarkExpired

        var errorDescription: String? {
            switch self {
            case .accessDenied:
                return "无法访问所选文件夹。请在「文件」App 中确认 iCloud 云盘可用后重新选择。"
            case .bookmarkFailed(let detail):
                return "无法记住所选文件夹：\(detail)"
            case .bookmarkExpired:
                return "同步文件夹的授权已失效（可能被移动、重命名或 iCloud 已退出），请重新选择 LabForge 文件夹。"
            }
        }
    }

    static let deviceIDKey = "LabForge.iOS.syncDeviceID"
    static let bookmarkKey = "LabForge.iOS.syncFolderBookmark"
    static let folderNameKey = "LabForge.iOS.syncFolderDisplayName"

    private let defaults: UserDefaults
    let deviceID: String

    private var presenter: FolderFilePresenter?
    private var presenterAccessURL: URL?
    private var presenterAccessGranted = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let existing = defaults.string(forKey: Self.deviceIDKey), !existing.isEmpty {
            deviceID = existing
        } else {
            let created = UUID().uuidString
            defaults.set(created, forKey: Self.deviceIDKey)
            deviceID = created
        }
    }

    // MARK: Identity

    var deviceIdentity: SyncDeviceIdentity {
        SyncDeviceIdentity(deviceID: deviceID, deviceName: UIDevice.current.name, platform: .iOS)
    }

    // MARK: Folder configuration

    var hasConfiguredFolder: Bool { defaults.data(forKey: Self.bookmarkKey) != nil }

    var folderDisplayName: String? { defaults.string(forKey: Self.folderNameKey) }

    /// Accepts a folder picked with `.fileImporter`, stores a bookmark and returns the folder URL.
    func configureFolder(from pickedURL: URL) throws -> URL {
        stopWatching()
        let accessed = pickedURL.startAccessingSecurityScopedResource()
        defer { if accessed { pickedURL.stopAccessingSecurityScopedResource() } }
        guard accessed || FileManager.default.isReadableFile(atPath: pickedURL.path) else {
            throw FolderError.accessDenied
        }
        let bookmark: Data
        do {
            bookmark = try pickedURL.bookmarkData(options: .minimalBookmark,
                                                  includingResourceValuesForKeys: nil,
                                                  relativeTo: nil)
        } catch {
            throw FolderError.bookmarkFailed(error.localizedDescription)
        }
        defaults.set(bookmark, forKey: Self.bookmarkKey)
        defaults.set(Self.friendlyName(for: pickedURL), forKey: Self.folderNameKey)
        return pickedURL
    }

    /// Resolves the stored bookmark (refreshing it when stale). `nil` when no folder is configured.
    func resolveFolderURL() throws -> URL? {
        guard let data = defaults.data(forKey: Self.bookmarkKey) else { return nil }
        var isStale = false
        let url: URL
        do {
            url = try URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &isStale)
        } catch {
            throw FolderError.bookmarkExpired
        }
        if isStale {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            if let refreshed = try? url.bookmarkData(options: .minimalBookmark,
                                                     includingResourceValuesForKeys: nil,
                                                     relativeTo: nil) {
                defaults.set(refreshed, forKey: Self.bookmarkKey)
                defaults.set(Self.friendlyName(for: url), forKey: Self.folderNameKey)
            }
        }
        return url
    }

    /// Forgets the folder (stops watching, removes the bookmark). Never deletes any file.
    func clearFolder() {
        stopWatching()
        defaults.removeObject(forKey: Self.bookmarkKey)
        defaults.removeObject(forKey: Self.folderNameKey)
    }

    // MARK: Sync round

    /// Phase 1 (read-only): reads peer snapshots and computes the merge off the main actor inside a
    /// balanced security-scoped access window. Never writes local `sync-state.json` or the device file.
    /// Propagates parent task cancellation cleanly so security-scoped access is released immediately.
    nonisolated static func runPullAndMerge(
        engine: SharedFolderSyncEngine,
        folderURL: URL,
        device: SyncDeviceIdentity,
        localData: LabStoreData,
        localState: SyncState
    ) async throws -> SyncPullResult {
        let work = Task.detached(priority: .utility) { () throws -> SyncPullResult in
            try Task.checkCancellation()
            let accessed = folderURL.startAccessingSecurityScopedResource()
            defer { if accessed { folderURL.stopAccessingSecurityScopedResource() } }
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

    /// Phase 2 (publish): writes this device's redacted snapshot off the main actor if its content changed,
    /// inside a balanced security-scoped access window. Propagates parent task cancellation cleanly.
    nonisolated static func runPublishSnapshot(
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
            let accessed = folderURL.startAccessingSecurityScopedResource()
            defer { if accessed { folderURL.stopAccessingSecurityScopedResource() } }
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

    // MARK: Folder watching

    /// Registers the `devices/` presenter (holding security-scoped access while it watches).
    func startWatching(folderURL: URL, engine: SharedFolderSyncEngine, onChange: @escaping @MainActor @Sendable () -> Void) {
        stopWatching()
        let accessed = folderURL.startAccessingSecurityScopedResource()
        let devicesURL = engine.devicesDirectoryURL(in: folderURL)
        try? FileManager.default.createDirectory(at: devicesURL, withIntermediateDirectories: true)
        let watcher = FolderFilePresenter(url: devicesURL) {
            Task { @MainActor in onChange() }
        }
        NSFileCoordinator.addFilePresenter(watcher)
        presenter = watcher
        presenterAccessURL = folderURL
        presenterAccessGranted = accessed
    }

    /// Unregisters the presenter and balances its security-scoped access.
    func stopWatching() {
        if let presenter {
            NSFileCoordinator.removeFilePresenter(presenter)
        }
        presenter = nil
        if presenterAccessGranted, let url = presenterAccessURL {
            url.stopAccessingSecurityScopedResource()
        }
        presenterAccessURL = nil
        presenterAccessGranted = false
    }

    var isWatching: Bool { presenter != nil }

    // MARK: Helpers

    /// "iCloud 云盘 › LabForge" style label.
    static func friendlyName(for url: URL) -> String {
        let name = url.lastPathComponent
        let path = url.path
        if path.contains("Mobile Documents/com~apple~CloudDocs") || path.contains("com~apple~CloudDocs") {
            return "iCloud 云盘 › \(name)"
        }
        if path.contains("Mobile Documents") { return "iCloud › \(name)" }
        return name
    }
}
