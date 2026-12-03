import AppKit
import Foundation

/// Gentle, permissionless distraction detector for focus sessions.
///
/// Listens only to `NSWorkspace.didActivateApplicationNotification` on
/// `NSWorkspace.shared.notificationCenter` — no Accessibility or Screen Recording permission is
/// needed. It never kills, hides or terminates any application; it only reports the switch so the
/// UI can show a calm reminder, rate-limited per bundle identifier by `cooldownSeconds`.
///
/// The owner must call `stopMonitoring()` / `shutdown()` before releasing the service.
@MainActor
final class FocusGuardService {

    struct InstalledAppInfo: Identifiable, Hashable, Sendable {
        var id: String { bundleIdentifier }
        let bundleIdentifier: String
        let name: String
        let appPath: String?
        let isRunning: Bool

        @MainActor
        func loadIcon() -> NSImage {
            if let appPath {
                return NSWorkspace.shared.icon(forFile: appPath)
            }
            return NSImage(systemSymbolName: "app", accessibilityDescription: nil) ?? NSImage()
        }
    }

    struct DistractionEvent: Identifiable, Equatable, Sendable {
        let id: UUID
        let bundleIdentifier: String
        let appName: String
        let detectedAt: Date
    }

    /// Minimum interval between two reminders for the same app.
    var cooldownSeconds: TimeInterval = 60

    private(set) var isMonitoring = false

    private var blockedBundleIDs: Set<String> = []
    private var onDistraction: (@MainActor (DistractionEvent) -> Void)?
    private var lastTriggered: [String: ContinuousClock.Instant] = [:]
    private var activationObserver: NSObjectProtocol?

    // MARK: - Monitoring

    /// Starts (or restarts with new parameters) watching app activations.
    func startMonitoring(blockedBundleIDs: Set<String>, onDistraction: @escaping @MainActor (DistractionEvent) -> Void) {
        self.blockedBundleIDs = blockedBundleIDs
        self.onDistraction = onDistraction
        guard activationObserver == nil else { return }

        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard let bundleID = app?.bundleIdentifier else { return }
            let name = app?.localizedName ?? bundleID
            // Delivered on the main queue.
            MainActor.assumeIsolated {
                self?.handleActivation(bundleID: bundleID, appName: name)
            }
        }
        isMonitoring = true
    }

    func updateBlockedBundleIDs(_ bundleIDs: Set<String>) {
        blockedBundleIDs = bundleIDs
        lastTriggered = lastTriggered.filter { bundleIDs.contains($0.key) }
    }

    /// Stops watching. Safe to call repeatedly.
    func stopMonitoring() {
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
            self.activationObserver = nil
        }
        onDistraction = nil
        lastTriggered.removeAll()
        isMonitoring = false
    }

    /// Clears the cooldown for one app, or for all apps when `bundleID` is `nil`.
    func resetCooldown(for bundleID: String? = nil) {
        if let bundleID {
            lastTriggered[bundleID] = nil
        } else {
            lastTriggered.removeAll()
        }
    }

    func shutdown() {
        stopMonitoring()
        blockedBundleIDs.removeAll()
    }

    private func handleActivation(bundleID: String, appName: String, now: Date = Date(),
                                  instant: ContinuousClock.Instant = .now) {
        guard isMonitoring,
              bundleID != Bundle.main.bundleIdentifier,
              blockedBundleIDs.contains(bundleID) else { return }
        if let last = lastTriggered[bundleID], last.duration(to: instant) < .seconds(cooldownSeconds) { return }
        lastTriggered[bundleID] = instant
        onDistraction?(DistractionEvent(id: UUID(), bundleIdentifier: bundleID, appName: appName, detectedAt: now))
    }

    // MARK: - Candidate discovery

    /// Running regular apps plus top-level `.app` bundles in `/Applications` and `~/Applications`,
    /// deduplicated by bundle identifier, excluding LabForge itself; running apps first, then by
    /// localized name.
    static func discoverCandidateApps() -> [InstalledAppInfo] {
        let selfID = Bundle.main.bundleIdentifier
        let running = runningRegularApps(excluding: selfID)
        let installed = scanApplicationDirectories(excluding: selfID)
        return mergeCandidates(running: running, installed: installed)
    }

    /// Async version that scans `/Applications` and `~/Applications` off the main actor.
    static func discoverCandidateAppsAsync() async -> [InstalledAppInfo] {
        let selfID = Bundle.main.bundleIdentifier
        let running = runningRegularApps(excluding: selfID)
        let installed = await Task.detached(priority: .userInitiated) {
            Self.scanApplicationDirectories(excluding: selfID)
        }.value
        return mergeCandidates(running: running, installed: installed)
    }

    private static func runningRegularApps(excluding selfID: String?) -> [InstalledAppInfo] {
        var seen = Set<String>()
        var result: [InstalledAppInfo] = []
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            guard let bundleID = app.bundleIdentifier, bundleID != selfID, seen.insert(bundleID).inserted else { continue }
            result.append(InstalledAppInfo(bundleIdentifier: bundleID,
                                           name: app.localizedName ?? bundleID,
                                           appPath: app.bundleURL?.path,
                                           isRunning: true))
        }
        return result
    }

    private nonisolated static func scanApplicationDirectories(excluding selfID: String?) -> [InstalledAppInfo] {
        let fileManager = FileManager.default
        let directories = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true),
        ]
        var seen = Set<String>()
        var result: [InstalledAppInfo] = []
        for directory in directories {
            let urls = (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                             options: [.skipsHiddenFiles])) ?? []
            for url in urls where url.pathExtension == "app" {
                guard let bundleID = Bundle(url: url)?.bundleIdentifier,
                      bundleID != selfID,
                      seen.insert(bundleID).inserted else { continue }
                result.append(InstalledAppInfo(bundleIdentifier: bundleID,
                                               name: displayName(for: url),
                                               appPath: url.path,
                                               isRunning: false))
            }
        }
        return result
    }

    private static func mergeCandidates(running: [InstalledAppInfo], installed: [InstalledAppInfo]) -> [InstalledAppInfo] {
        var byID: [String: InstalledAppInfo] = [:]
        for app in running { byID[app.bundleIdentifier] = app }
        for app in installed {
            if let existing = byID[app.bundleIdentifier] {
                if existing.appPath == nil {
                    byID[app.bundleIdentifier] = InstalledAppInfo(bundleIdentifier: app.bundleIdentifier,
                                                                  name: existing.name,
                                                                  appPath: app.appPath,
                                                                  isRunning: existing.isRunning)
                }
            } else {
                byID[app.bundleIdentifier] = app
            }
        }
        return byID.values.sorted { lhs, rhs in
            if lhs.isRunning != rhs.isRunning { return lhs.isRunning }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    private nonisolated static func displayName(for appURL: URL) -> String {
        let name = FileManager.default.displayName(atPath: appURL.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }
}
