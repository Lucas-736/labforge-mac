import AppKit
import Foundation
import LabForgeCore
import Observation
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Supporting UI types

enum WorkbenchTab: String, CaseIterable, Identifiable {
    case today, plan, heatmap, ranks, history, settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .today: return "今日打卡"
        case .plan: return "计划与矩阵"
        case .heatmap: return "科研热力图"
        case .ranks: return "段位与徽章"
        case .history: return "历史记录"
        case .settings: return "设置"
        }
    }

    var symbol: String {
        switch self {
        case .today: return "sun.max"
        case .plan: return "square.grid.2x2"
        case .heatmap: return "square.grid.3x3"
        case .ranks: return "rosette"
        case .history: return "clock.arrow.circlepath"
        case .settings: return "gearshape"
        }
    }
}

private struct RunningSessionIdentity: Equatable {
    let id: UUID
    let start: Date

    init(_ session: LabSession) {
        id = session.id
        start = session.startTime
    }
}

/// Published when a running session looks forgotten: after a long sleep / screen sleep / no input,
/// across midnight, or past the continuous-session cap. `sleepStart` is the suggested end.
struct SleepRecoveryPrompt: Identifiable, Equatable {
    let id = UUID()
    let sleepStart: Date
    fileprivate let session: RunningSessionIdentity
    let awaySeconds: TimeInterval
    let reason: RunawaySessionGuard.RecoveryReason
}

/// Shown after the runaway guard quietly closed a forgotten session.
struct AutoClosedSessionNotice: Identifiable, Equatable {
    let id = UUID()
    let sessionID: UUID
    let startTime: Date
    let endTime: Date
    let reason: RunawaySessionGuard.AutoCloseReason
}

/// Shown when a countdown focus block reaches its planned length. The session keeps running
/// (overtime) until the user picks an action, so no time is ever lost.
struct FocusCompletionPrompt: Identifiable, Equatable {
    let id = UUID()
    let plannedMinutes: Int
    let taskID: UUID?
    let taskTitle: String?
    /// Set when the block was one round/substep of a split task.
    let substepID: UUID?
    let substepTitle: String?
    let reachedAt: Date
}

struct ToastMessage: Identifiable, Equatable {
    enum Kind: Equatable { case success, info, error }
    let id = UUID()
    let text: String
    let kind: Kind
}

// MARK: - View model

/// Main-actor state coordinator: persistence, LabForgeCore engines, live ticker, sleep/wake,
/// settings, services, import/export and transient UI feedback.
@MainActor
@Observable
final class LabForgeViewModel {

    // MARK: Observed state

    private(set) var data: LabStoreData
    /// Refreshed once per second while a session is active, and on wake / activation / day change.
    private(set) var now = Date()
    var selectedTab: WorkbenchTab = .today
    var isReportSheetPresented = false
    private(set) var currentQuote: ResearchQuote
    private(set) var toast: ToastMessage?
    private(set) var celebration: CelebrationTrigger?
    private(set) var notificationStatus: NotificationService.Status = .notDetermined
    private(set) var launchStatus: LaunchAtLoginService.Status = .disabled
    private(set) var isGlobalShortcutRegistered = false
    private(set) var pendingSleepRecovery: SleepRecoveryPrompt?
    /// Set by heatmap click-to-backfill; consumed by `HistoryView`.
    private(set) var pendingBackfillDate: Date?
    /// Set by "微调结束时间" / "手动改时间"; consumed by `HistoryView` to open the session editor.
    /// When `suggestedEnd` is non-nil, the session is still running and will only be closed if the user confirms Save.
    struct PendingSessionEdit: Equatable {
        let sessionID: UUID
        let suggestedEnd: Date?
    }
    private(set) var pendingSessionEdit: PendingSessionEdit?
    /// Calm notice after the runaway guard auto-closed a forgotten session.
    private(set) var autoClosedNotice: AutoClosedSessionNotice?
    /// Category used by the next check-in when no session is running.
    private var nextCategory: SessionCategory = .default

    // MARK: v1.2 focus countdown & break state

    /// Mode the next one-click start uses (initialized from settings).
    var selectedTimerMode: FocusTimerMode = .fifteen
    /// Wall-clock end of the running countdown; `nil` when open-ended or once reached (overtime).
    private(set) var activeCountdownEnd: Date?
    private(set) var activePlannedMinutes: Int?
    /// The task the running session is focused on, if any.
    private(set) var activeFocusTaskID: UUID?
    /// The substep (round) of `activeFocusTaskID` being worked on, persisted on `LabSession.focusSubstepID`.
    private(set) var activeFocusSubstepID: UUID?
    private(set) var focusCompletionPrompt: FocusCompletionPrompt?
    /// Optional 5-minute break after a focus block (never recorded as a session).
    private(set) var restEnd: Date?
    private(set) var isQuickCaptureShortcutRegistered = false
    private(set) var dismissedWakePromptDayKey: String?
    private(set) var dismissedFirstStepDateKey: String?
    /// UI-level preference: start "自由" (open-ended) by default instead of `defaultFocusMinutes`.
    private(set) var defaultFocusOpenEnded = false

    // MARK: v1.3 hard schedule, single-task wall, power nap & shutdown ritual

    private(set) var calendarAccessStatus: CalendarSyncService.AccessStatus = .notDetermined
    private(set) var systemCalendars: [CalendarSyncService.SystemCalendarInfo] = []
    /// Today's system calendar events (never persisted in `records.json`).
    private(set) var systemTodayEvents: [HardEvent] = []
    /// Apple Calendar events for the next 7 days (enabled & authorized only; never persisted).
    private(set) var systemUpcomingEvents: [HardEvent] = []
    /// v1.4 ICS subscriptions: last parsed feed per subscription (mirrors `ics-cache.json`, never in `records.json`).
    /// Mutated only by `LabForgeViewModel+ICSSubscriptions.swift`.
    var icsCachedFeeds: [UUID: ICSSubscriptionService.CachedSubscriptionFeed] = [:]
    /// Per-subscription sync status. Mutated only by `LabForgeViewModel+ICSSubscriptions.swift`.
    var icsSyncStates: [UUID: ICSSyncState] = [:]
    /// Hosted at `MainWorkbenchView` so compact cards disappearing on sync never tear down active sheets/dialogs.
    var editingHardEvent: HardEvent?
    var pendingDeleteHardEvent: HardEvent?
    var pendingDeleteHardEventNotice: String?
    /// Opt-in prompt when a new/moved event was written to an Apple calendar currently excluded from `selectedCalendarIDs`.
    struct HiddenCalendarPrompt: Equatable, Identifiable, Sendable {
        let id: String
        let title: String
    }
    private(set) var hiddenWrittenCalendarPrompt: HiddenCalendarPrompt?
    /// "暂时展开其他事项" while the single-task wall is on (ephemeral, reset on each new focus).
    var isWallModeTemporarilyExpanded = false
    /// The running break is a 20-minute Power Nap.
    private(set) var isCurrentRestPowerNap = false
    /// Day key of the last completed / skipped shutdown ritual (mirrored to `UserDefaults`).
    private(set) var completedShutdownDateKey: String?
    var isShutdownSheetPresented = false

    // MARK: Auto macOS Focus (Do Not Disturb via Apple Shortcuts)

    private(set) var installedShortcuts: [String] = []
    private(set) var hasLoadedShortcuts = false
    private(set) var isRefreshingShortcuts = false
    private(set) var isInstallingFocusShortcut: SystemFocusService.ShortcutKind?
    private(set) var isTestingFocusShortcut: SystemFocusService.ShortcutKind?
    /// LabForge turned system Focus on (mirrored to `UserDefaults` so a relaunch mid-session remembers it).
    private(set) var isSystemFocusActiveByLabForge = false
    /// Non-nil when an automatic OFF shortcut failed and needs user retry or dismissal (mirrored to `UserDefaults`).
    private(set) var pendingSystemFocusCleanupOffShortcut: String?
    private(set) var systemFocusLastError: String?

    // MARK: Shared-folder (iCloud Drive) sync

    /// Mutated only by `LabForgeViewModel+Sync.swift`.
    var isSyncEnabled = false
    /// Display path, e.g. `iCloud 云盘 / LabForge`. Mutated only by `LabForgeViewModel+Sync.swift`.
    var syncFolderPath = ""
    var syncFolderURL: URL?
    var syncStatus: FolderSyncStatus = .disabled
    var syncPeers: [SyncPeerInfo] = []
    var lastSyncedAt: Date?
    var syncPendingDownloads = 0
    var syncSkippedCorruptFiles = 0
    var syncLastError: String?
    var isICloudDriveAvailable = false
    var localDeviceName = ""

    // MARK: Non-observed internals

    @ObservationIgnored let store: LabPersistenceStore
    @ObservationIgnored private let notificationService = NotificationService()
    @ObservationIgnored private let launchService = LaunchAtLoginService()
    @ObservationIgnored private let hotKeyService = GlobalHotKeyService()
    @ObservationIgnored private let soundService = SoundService()
    @ObservationIgnored private let focusGuard = FocusGuardService()
    @ObservationIgnored private let panelController = QuickCapturePanelController()
    /// Session the countdown / focus-task state belongs to.
    @ObservationIgnored private var focusSessionID: UUID?
    /// Installed by the app delegate: brings the dashboard window forward (opening it if needed).
    @ObservationIgnored var showDashboardHandler: (@MainActor () -> Void)?
    /// When the Mac or its screens went to sleep during the running session (earliest wins).
    @ObservationIgnored private var awayMark: (date: Date, reason: RunawaySessionGuard.RecoveryReason, session: RunningSessionIdentity)?
    /// Last known keyboard / mouse activity of the running session (mirrored to `UserDefaults`).
    @ObservationIgnored private var lastActive: (sessionID: UUID, date: Date)?
    @ObservationIgnored private var lastActiveWrittenAt: Date?
    @ObservationIgnored private var lastGuardEvaluation: Date?
    /// The user chose "保留全部计时" for this session's overnight / cap prompt on this day.
    @ObservationIgnored private var dismissedOvernightOrCapKey: (sessionID: UUID, dayKey: String)?
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    /// Low-power 1-minute clock tick while idle, only when shutdown time or today's hard events need freshness.
    @ObservationIgnored private var idleClockTask: Task<Void, Never>?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var pendingSaveTask: Task<Void, Never>?
    @ObservationIgnored private var observerTokens: [(NotificationCenter, NSObjectProtocol)] = []
    @ObservationIgnored private var lastDayKey: String
    @ObservationIgnored private(set) var isShutDown = false
    @ObservationIgnored private var writesBlocked = false
    @ObservationIgnored private var reminderTask: Task<Void, Never>?
    @ObservationIgnored private var notificationStatusTask: Task<Void, Never>?
    @ObservationIgnored private let calendarService = CalendarSyncService()
    @ObservationIgnored let icsService = ICSSubscriptionService()
    @ObservationIgnored var icsSyncTasks: [UUID: Task<Void, Never>] = [:]
    /// Last ICS fetch attempt per subscription (failure back-off for background syncs).
    @ObservationIgnored var icsLastAttemptAt: [UUID: Date] = [:]
    @ObservationIgnored var icsPeriodicRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var calendarRequestTask: Task<Void, Never>?
    @ObservationIgnored private var isObservingCalendarChanges = false
    @ObservationIgnored private var shutdownReminderTask: Task<Void, Never>?
    @ObservationIgnored private let systemFocusService = SystemFocusService()
    @ObservationIgnored private var shortcutsRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var shortcutsInstallTask: Task<Void, Never>?
    /// Set while `startFocus` swaps sessions in place so Focus never flashes off between blocks.
    @ObservationIgnored private var suppressSystemFocusDeactivation = false
    /// An ON request is in flight or applied; lets a quick start → stop still turn Focus off.
    @ObservationIgnored private var systemFocusRequestedOn = false
    /// Exact OFF shortcut paired when LabForge turned Focus on (persisted so settings edits/overwrites never lose it).
    @ObservationIgnored private var claimedFocusOffShortcutName: String?
    @ObservationIgnored let syncEngine: SharedFolderSyncEngine
    @ObservationIgnored let folderSyncService = FolderSyncService()
    /// Local sync bookkeeping (`sync-state.json`). Mutated only by `LabForgeViewModel+Sync.swift`.
    @ObservationIgnored var syncState = SyncState()
    /// Last `LabStoreData` written to `records.json`; every local write records its diff against it.
    @ObservationIgnored var lastSyncedBaselineData = LabStoreData()
    /// Bumped on every local write, so an in-flight sync can tell it raced with an edit.
    @ObservationIgnored var localEditGeneration: UInt64 = 0
    /// Bumped whenever sync is enabled, switched to another folder, disabled, or shut down, so an
    /// in-flight sync round from an older folder configuration can never commit or publish.
    @ObservationIgnored var syncConfigGeneration: UInt64 = 0
    @ObservationIgnored var syncTask: Task<Void, Never>?
    @ObservationIgnored var debouncedSyncTask: Task<Void, Never>?
    @ObservationIgnored var needsFollowUpSync = false

    var calendar: Calendar { .current }

    // MARK: Lifecycle

    init(store: LabPersistenceStore = LabPersistenceStore()) {
        self.store = store
        let syncEngine = SharedFolderSyncEngine(persistenceStore: store)
        self.syncEngine = syncEngine
        var startupMessage: ToastMessage?
        do {
            self.data = try store.load()
        } catch {
            // Never overwrite a damaged file: move it aside first, then start fresh.
            let backup: URL?
            switch error as? LabStoreError {
            case .corruptedData, .invalidSessionRange:
                backup = Self.backUpDamagedFile(at: store.fileURL)
            default:
                backup = nil
            }
            writesBlocked = backup == nil
            self.data = LabStoreData()
            startupMessage = ToastMessage(
                text: "数据文件无法读取（\(error.localizedDescription)）\(backup.map { "，已备份为 \($0.lastPathComponent)" } ?? "，已暂停写入以保留原文件")",
                kind: .error)
        }
        let start = Date()
        self.now = start
        self.currentQuote = QuoteLibrary.dailyQuote(for: start)
        self.lastDayKey = CalendarDayHelper.dateKey(for: start)
        self.nextCategory = data.sessions.max { $0.startTime < $1.startTime }?.category ?? .default
        let defaults = UserDefaults.standard
        let openEnded = defaults.bool(forKey: Self.defaultOpenEndedKey)
        self.defaultFocusOpenEnded = openEnded
        self.selectedTimerMode = openEnded ? .openEnded : data.settings.defaultFocusMode
        self.dismissedWakePromptDayKey = defaults.string(forKey: Self.dismissedWakeKey)
        self.dismissedFirstStepDateKey = defaults.string(forKey: Self.dismissedFirstStepKey)
        self.completedShutdownDateKey = defaults.string(forKey: Self.completedShutdownKey)
        self.lastActive = Self.loadLastActive(defaults)
        let focusClaimed = defaults.bool(forKey: Self.systemFocusActivatedKey)
        self.isSystemFocusActiveByLabForge = focusClaimed
        self.systemFocusRequestedOn = focusClaimed
        self.claimedFocusOffShortcutName = defaults.string(forKey: Self.systemFocusClaimedOffKey)
        self.pendingSystemFocusCleanupOffShortcut = defaults.string(forKey: Self.systemFocusPendingCleanupOffKey)
        self.syncState = syncEngine.loadLocalSyncState()
        self.lastSyncedBaselineData = data

        applyAppKitAppearance()
        installObservers()
        // With no running session this turns off a Focus left on by a previous launch (even if auto-focus was disabled).
        reconcileFocusState()
        evaluateTimers(forceGuard: true)
        loadICSSubscriptionCache(storeLoadedCleanly: startupMessage == nil && !writesBlocked)
        updateTicker()
        refreshServiceStatuses()
        if data.settings.autoSystemFocusEnabled { refreshInstalledShortcuts() }
        if let startupMessage { show(startupMessage) }
        configureFolderSyncAtLaunch()
    }

    /// Stops the ticker, flushes pending writes and removes observers. Called on app termination.
    func shutdown() {
        guard !isShutDown else { return }
        isShutDown = true
        tickTask?.cancel()
        tickTask = nil
        idleClockTask?.cancel()
        idleClockTask = nil
        toastTask?.cancel()
        reminderTask?.cancel()
        notificationStatusTask?.cancel()
        calendarRequestTask?.cancel()
        calendarRequestTask = nil
        shutdownReminderTask?.cancel()
        shutdownReminderTask = nil
        calendarService.shutdown()
        isObservingCalendarChanges = false
        cancelAllICSSyncTasks()
        icsService.shutdown()
        // A running session survives relaunch, so Focus is intentionally left as-is here.
        shortcutsRefreshTask?.cancel()
        shortcutsRefreshTask = nil
        shortcutsInstallTask?.cancel()
        shortcutsInstallTask = nil
        isTestingFocusShortcut = nil
        systemFocusService.shutdown()
        hotKeyService.shutdown()
        isGlobalShortcutRegistered = false
        isQuickCaptureShortcutRegistered = false
        focusGuard.shutdown()
        panelController.shutdown()
        shutdownFolderSync()
        if pendingSaveTask != nil {
            pendingSaveTask?.cancel()
            pendingSaveTask = nil
            persist()
        }
        for (center, token) in observerTokens { center.removeObserver(token) }
        observerTokens.removeAll()
    }

    // MARK: Live ticker & sleep/wake

    /// Runs a 1-second structured tick loop only while a session or a break is running.
    private func updateTicker() {
        guard !isShutDown else { return }
        // Align ticks to whole seconds of the running session (countdowns end on those too) or the break.
        if let anchor = data.activeSession?.startTime ?? restEnd {
            idleClockTask?.cancel()
            idleClockTask = nil
            guard tickTask == nil else { return }
            tickTask = Task { [weak self] in
                while !Task.isCancelled {
                    let offset = Date().timeIntervalSince(anchor)
                    let fraction = offset.isFinite ? offset - offset.rounded(.down) : 0
                    let wait = 1 - fraction
                    try? await Task.sleep(for: .milliseconds(Int((wait.isFinite && wait > 0 ? wait : 1) * 1000) + 5))
                    guard !Task.isCancelled, let self else { return }
                    self.tick()
                }
            }
        } else {
            tickTask?.cancel()
            tickTask = nil
            refreshNow()
            updateIdleClock()
        }
    }

    /// Runs a low-power minute-aligned tick while idle if shutdown time or today's hard events
    /// are active, so `isShutdownDue` and next-event countdowns stay fresh without a 1-second loop.
    func updateIdleClock() {
        guard !isShutDown else { return }
        let needsIdleTick = data.activeSession == nil && restEnd == nil && (
            (data.settings.shutdownEnabled && !isShutdownCompletedToday)
                || !todayHardEvents.isEmpty
        )
        guard needsIdleTick else {
            idleClockTask?.cancel()
            idleClockTask = nil
            return
        }
        guard idleClockTask == nil else { return }
        idleClockTask = Task { [weak self] in
            while !Task.isCancelled {
                let nowSec = Date().timeIntervalSinceReferenceDate
                let rem = nowSec.truncatingRemainder(dividingBy: 60)
                let wait = 60 - (rem >= 0 ? rem : rem + 60)
                let millis = max(250, Int((wait.isFinite && wait > 0 ? wait : 60) * 1000) + 50)
                try? await Task.sleep(for: .milliseconds(millis))
                guard !Task.isCancelled, let self else { return }
                self.refreshNow()
                let stillNeeded = self.data.activeSession == nil && self.restEnd == nil && (
                    (self.data.settings.shutdownEnabled && !self.isShutdownCompletedToday)
                        || !self.todayHardEvents.isEmpty
                )
                if !stillNeeded {
                    self.idleClockTask = nil
                    return
                }
            }
        }
    }

    private func restartTicker() {
        tickTask?.cancel()
        tickTask = nil
        refreshNow()
        evaluateTimers(forceGuard: true)
        updateTicker()
    }

    private func tick() {
        let previousDay = lastDayKey
        refreshNow()
        evaluateTimers(forceGuard: lastDayKey != previousDay)
    }

    /// Wall-clock checks for the runaway guard, countdown completion and break end (sleep-safe).
    /// - Parameter forceGuard: run the runaway guard now instead of at most every 15 seconds.
    private func evaluateTimers(forceGuard: Bool = false) {
        guard !isShutDown else { return }
        let date = Date()
        if isActive {
            let countdownReached = activeCountdownEnd.map { date >= $0 } ?? false
            let due = lastGuardEvaluation.map { date.timeIntervalSince($0) >= Self.guardInterval || $0 > date } ?? true
            if forceGuard || countdownReached || due { evaluateRunawayGuard(at: date) }
        }
        if isActive, let end = activeCountdownEnd, date >= end, focusCompletionPrompt == nil {
            if let recovery = pendingSleepRecovery, recovery.sleepStart < end {
                // Defer completion until the user decides whether to keep the sleep time.
            } else {
                completeCountdown(reachedAt: end)
            }
        }
        if let restEnd, date >= restEnd {
            let wasNap = isCurrentRestPowerNap
            self.restEnd = nil
            isCurrentRestPowerNap = false
            playChime()
            let service = notificationService
            Task { await service.postRestCompletedNotification(isPowerNap: wasNap) }
            show(wasNap ? "20 分钟午睡结束，大脑已重启。喝口水伸个懒腰，准备好了再开下一轮。"
                        : "休息结束。准备好了就再来 15 分钟，不急。", .info)
            restartTicker()
        }
    }

    private func completeCountdown(reachedAt end: Date) {
        let minutes = activePlannedMinutes ?? max(1, Int((end.timeIntervalSince(activeSession?.startTime ?? end) / 60).rounded()))
        let task = activeFocusTaskID.flatMap { id in data.tasks.first { $0.id == id } }
        let substep = activeFocusSubstepID.flatMap { id in task?.substeps.first { $0.id == id } }
        activeCountdownEnd = nil
        // Keep `plannedCountdownEnd` persisted on disk while the completion prompt awaits user action,
        // so relaunching during the 15-minute grace window preserves both the prompt and auto-close.
        // It is cleared in `continueAfterCountdown()` or when the session closes.
        focusCompletionPrompt = FocusCompletionPrompt(plannedMinutes: minutes, taskID: task?.id,
                                                      taskTitle: task?.trimmedTitle, substepID: substep?.id,
                                                      substepTitle: substep?.title, reachedAt: end)
        playChime()
        syncFocusGuard()
        let service = notificationService
        let title = task?.trimmedTitle
        Task { await service.postFocusCompletedNotification(minutes: minutes, taskTitle: title) }
    }

    /// Recomputes `now` (and the daily quote when the calendar day rolls over).
    func refreshNow() {
        let date = Date()
        now = date
        let key = CalendarDayHelper.dateKey(for: date, calendar: calendar)
        if key != lastDayKey {
            lastDayKey = key
            currentQuote = QuoteLibrary.dailyQuote(for: date, calendar: calendar)
            refreshCalendarSync()
            reparseCachedICSFeedsIfNeeded()
            syncAllICSSubscriptions(userInitiated: false, onlyIfStale: true)
        }
    }

    private func installObservers() {
        let handler: @Sendable (Notification) -> Void = { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isShutDown else { return }
                self.restartTicker()
            }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        observerTokens.append((workspace, workspace.addObserver(forName: NSWorkspace.willSleepNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            // The observer runs on OperationQueue.main; capture the active session before sleep.
            MainActor.assumeIsolated {
                guard let self, !self.isShutDown else { return }
                self.handleWillSleep()
            }
        }))
        observerTokens.append((workspace, workspace.addObserver(forName: NSWorkspace.didWakeNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isShutDown else { return }
                self.handleDidWake()
            }
        }))
        observerTokens.append((workspace, workspace.addObserver(forName: NSWorkspace.screensDidSleepNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isShutDown else { return }
                self.handleScreensDidSleep()
            }
        }))
        observerTokens.append((workspace, workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isShutDown else { return }
                self.handleDidWake()
            }
        }))
        let center = NotificationCenter.default
        observerTokens.append((center, center.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isShutDown else { return }
                self.restartTicker()
                self.refreshServiceStatuses()
                self.refreshCalendarSync()
                self.syncAllICSSubscriptions(userInitiated: false, onlyIfStale: true)
                self.triggerFolderSync(reason: .activation)
                if self.data.settings.autoSystemFocusEnabled || self.selectedTab == .settings {
                    self.refreshInstalledShortcuts()
                }
            }
        }))
        for name in [Notification.Name.NSCalendarDayChanged, .NSSystemClockDidChange] {
            observerTokens.append((center, center.addObserver(forName: name, object: nil, queue: .main, using: handler)))
        }
        observerTokens.append((center, center.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isShutDown else { return }
                self.restartTicker()
                self.refreshCalendarSync()
                self.reparseCachedICSFeedsIfNeeded()
            }
        }))
    }

    // MARK: Derived — sessions & time

    var activeSession: LabSession? { data.activeSession }
    var isActive: Bool { data.activeSession != nil }
    var todayKey: String { CalendarDayHelper.dateKey(for: now, calendar: calendar) }

    /// Elapsed seconds of the running session, computed from wall-clock time (sleep-safe).
    var activeElapsedSeconds: TimeInterval {
        _ = now // observation dependency: re-evaluated on each tick
        guard let active = data.activeSession else { return 0 }
        return max(0, Date().timeIntervalSince(active.startTime))
    }

    /// Seconds left in the running countdown (wall-clock based), or `nil` when not counting down.
    var activeRemainingSeconds: TimeInterval? {
        guard isActive, let end = activeCountdownEnd else { return nil }
        return max(0, end.timeIntervalSince(now))
    }

    /// Seconds left in the current break, or `nil` when not resting.
    var restRemainingSeconds: TimeInterval? {
        guard let restEnd else { return nil }
        return max(0, restEnd.timeIntervalSince(now))
    }

    /// `mm:ss` under an hour, `h:mm:ss` otherwise (rounded up so a fresh 15m reads 15:00).
    static func countdownString(_ seconds: TimeInterval) -> String {
        let total = seconds.isFinite ? max(0, Int(seconds.rounded(.up))) : 0
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }

    var todayTotalSeconds: TimeInterval {
        CalendarDayHelper.totalSeconds(on: now, sessions: data.sessions, now: now, calendar: calendar)
    }

    var totalSeconds: TimeInterval { CalendarDayHelper.totalSeconds(sessions: data.sessions, now: now) }

    var todaySessions: [LabSession] {
        let key = todayKey
        return data.sessions
            .filter { s in CalendarDayHelper.daySegments(for: s, now: now, calendar: calendar).contains { $0.dateKey == key } }
            .sorted { $0.startTime < $1.startTime }
    }

    var streak: StreakSummary { StreakCalculator.compute(sessions: data.sessions, now: now, calendar: calendar) }
    var rankProgress: RankProgress { RankEngine.progress(forTotalSeconds: totalSeconds) }
    var badges: [AchievementBadge] { BadgeEngine.evaluate(sessions: data.sessions, dailyGoals: data.dailyGoals, now: now, calendar: calendar) }
    var heatmapDays: [HeatmapDay] { HeatmapBuilder.build365Days(sessions: data.sessions, dailyGoals: data.dailyGoals, now: now, calendar: calendar,
                                                                      dailyTargetSeconds: dailyTargetSeconds) }
    var dailySummaries: [DailySummary] { CalendarDayHelper.dailySummaries(sessions: data.sessions, dailyGoals: data.dailyGoals, now: now, calendar: calendar) }

    var dailyTargetSeconds: TimeInterval { data.settings.dailyTargetSeconds }
    var dailyTargetProgress: Double {
        guard dailyTargetSeconds > 0 else { return 0 }
        return min(todayTotalSeconds / dailyTargetSeconds, 1)
    }

    // MARK: Derived — weekly target & insights

    /// Monday-first weeks (ISO-style), matching Chinese academic convention.
    var weekCalendar: Calendar {
        var c = calendar
        c.firstWeekday = 2
        c.minimumDaysInFirstWeek = 4
        return c
    }

    var weeklyProgress: InsightsEngine.WeeklyProgress {
        InsightsEngine.weeklyProgress(sessions: data.sessions, weeklyTargetSeconds: data.settings.weeklyTargetSeconds,
                                      now: now, calendar: weekCalendar,
                                      weeklyFocusDaysTarget: data.settings.weeklyFocusDaysTarget)
    }

    /// Last 28 days.
    var categoryBreakdown: [InsightsEngine.CategoryBreakdown] {
        InsightsEngine.categoryBreakdown(sessions: data.sessions, withinLastDays: InsightsEngine.observationWindowDays,
                                         now: now, calendar: calendar)
    }

    var allTimeCategoryBreakdown: [InsightsEngine.CategoryBreakdown] {
        InsightsEngine.categoryBreakdown(sessions: data.sessions, withinLastDays: nil, now: now, calendar: calendar)
    }

    var recentGoals: [String] {
        InsightsEngine.recentGoals(sessions: data.sessions, dailyGoals: data.dailyGoals, limit: 5, calendar: calendar)
    }

    var calmObservations: [InsightsEngine.CalmObservation] {
        InsightsEngine.calmObservations(sessions: data.sessions, dailyTargetSeconds: data.settings.dailyTargetSeconds,
                                        weeklyTargetSeconds: data.settings.weeklyTargetSeconds,
                                        now: now, calendar: weekCalendar,
                                        weeklyFocusDaysTarget: data.settings.weeklyFocusDaysTarget)
    }

    // MARK: Menu bar label

    var menuBarStyle: MenuBarDisplayStyle {
        get { data.settings.menuBarStyle }
        set { updateSettings { $0.menuBarStyle = newValue } }
    }

    /// Status-bar title for the current `menuBarStyle` (empty for `.iconOnly`).
    var menuBarTitle: String {
        let style = data.settings.menuBarStyle
        guard style != .iconOnly else { return "" }
        let duration = DurationFormatter.menuBarDuration(todayTotalSeconds)
        let checkedInToday = !todaySessions.isEmpty
        let full = style == .full
        let streakCount = streak.currentStreak
        if let remaining = activeRemainingSeconds {
            let text = Self.countdownString(remaining)
            return full ? "🔥\(streakCount) · 剩 \(text)" : text
        }
        if !isActive, let rest = restRemainingSeconds {
            let text = Self.countdownString(rest)
            if isCurrentRestPowerNap { return "午睡 \(text)" }
            return full ? "休息 \(text)" : text
        }
        if isActive { return full ? "🔥\(streakCount) · \(duration)" : duration }
        if hasEarnedGuiltFreePlay { return full ? "✦ 今日已赢 · \(duration)" : "已赢 \(duration)" }
        if checkedInToday { return full ? "🔥\(streakCount) · 今日 \(duration)" : "今日 \(duration)" }
        return full ? "LabForge · 15m起步" : "15m起步"
    }

    /// SF Symbol for the icon-only menu bar style.
    var menuBarSymbol: String {
        isActive || !todaySessions.isEmpty ? "flame.fill" : "flame"
    }

    /// VoiceOver description of the menu bar item.
    var menuBarAccessibilityLabel: String {
        let duration = DurationFormatter.humanReadable(todayTotalSeconds)
        if let remaining = activeRemainingSeconds { return "LabForge 专注倒计时，剩余 \(DurationFormatter.humanReadable(remaining))" }
        if !isActive, let rest = restRemainingSeconds {
            return "LabForge \(isCurrentRestPowerNap ? "午睡重启中" : "休息中")，剩余 \(DurationFormatter.humanReadable(rest))"
        }
        if isActive { return "LabForge 实验进行中，今日 \(duration)" }
        if hasEarnedGuiltFreePlay { return "LabForge 今日正事已完成，累计 \(duration)" }
        if !todaySessions.isEmpty { return "LabForge 今日已打卡，累计 \(duration)" }
        return "LabForge 今日待打卡"
    }

    /// Warm editorial status line for the popover / hero.
    var statusLine: String {
        let taskTitle = activeFocusTask?.trimmedTitle
        if let active = data.activeSession {
            if activeCountdownEnd != nil {
                if let taskTitle, !taskTitle.isEmpty { return "正在推进「\(taskTitle)」· 只管眼前这一件，杂念按 ⌃⌥⌘N 先存起来。" }
                return "专注 \(activePlannedMinutes ?? 15) 分钟 · 只管眼前这一件，杂念按 ⌃⌥⌘N 先存起来。"
            }
            if focusCompletionPrompt != nil { return "这一轮已到点，计时仍在继续——顺手多做的每一分钟都算数。" }
            if activePlannedMinutes != nil { return "顺手继续中 · 自 \(Self.timeString(active.startTime)) 起专注，状态正好就别停。" }
            return "自 \(Self.timeString(active.startTime)) 起专注，时间正在安静地累积。"
        }
        if restEnd != nil {
            return isCurrentRestPowerNap ? "午睡重启中：闭眼放空 20 分钟，到点温和唤醒，不睡过头。"
                                         : "休息一下：起身喝口水、看看远处，大脑正在后台整理。"
        }
        if hasEarnedGuiltFreePlay { return "今日正事已赢 · 剩下的时间安心去玩，零负罪感。" }
        if todaySessions.isEmpty {
            return "不用和早起的人比，状态来了就是好时候。先专注 15 分钟热热身。"
        }
        let label = abs(dailyTargetSeconds - 4 * 3600) < 1 ? "巅峰 4 小时" : "今日目标"
        return "今日已专注 \(DurationFormatter.humanReadable(todayTotalSeconds))，离\(label)还有 \(DurationFormatter.humanReadable(max(0, dailyTargetSeconds - todayTotalSeconds)))，慢慢来。"
    }

    var greeting: String {
        let name = effectiveResearcherName
        switch calendar.component(.hour, from: now) {
        case 5..<11: return "早上好，\(name)"
        case 11..<14: return "中午好，\(name)"
        case 14..<18: return "下午好，\(name)"
        case 18..<23: return "晚上好，\(name)"
        default: return "夜深了，\(name)"
        }
    }

    // MARK: Researcher profile (debounced text fields)

    var researcherName: String {
        get { data.settings.researcherName }
        set {
            guard newValue != data.settings.researcherName else { return }
            data.settings.researcherName = newValue
            scheduleSave()
        }
    }

    var labName: String {
        get { data.settings.labName }
        set {
            guard newValue != data.settings.labName else { return }
            data.settings.labName = newValue
            scheduleSave()
        }
    }

    var researchFocus: String {
        get { data.settings.researchFocus }
        set {
            guard newValue != data.settings.researchFocus else { return }
            data.settings.researchFocus = newValue
            scheduleSave()
        }
    }

    var effectiveResearcherName: String { data.settings.effectiveResearcherName }
    var trimmedLabName: String { data.settings.trimmedLabName }
    var trimmedResearchFocus: String { data.settings.trimmedResearchFocus }

    // MARK: Session category

    /// The running session's category, or the one the next check-in will use.
    var activeCategory: SessionCategory {
        get { data.activeSession?.category ?? nextCategory }
        set {
            nextCategory = newValue
            guard let active = data.activeSession, active.category != newValue,
                  let i = data.sessions.firstIndex(where: { $0.id == active.id }) else { return }
            var candidate = data
            candidate.sessions[i].category = newValue
            candidate.sessions[i].updatedAt = Date()
            _ = saveSessionChange(candidate)
        }
    }

    // MARK: Check-in / out

    /// Start with `selectedTimerMode` when idle; end the running session otherwise.
    func toggleCheckIn() {
        if isActive { finishFocusSession() } else { startFocus() }
    }

    func checkIn() {
        guard data.activeSession == nil else { return }
        startFocus()
    }

    func checkOut() {
        finishFocusSession()
    }

    /// The task the running session is focused on.
    var activeFocusTask: TaskItem? {
        guard isActive, let id = activeFocusTaskID else { return nil }
        return data.tasks.first { $0.id == id }
    }

    /// The substep (round) the running session is focused on.
    var activeFocusSubstep: TaskSubstep? {
        guard let id = activeFocusSubstepID else { return nil }
        return activeFocusTask?.substeps.first { $0.id == id }
    }

    /// One-click start. While a session is running this cleanly ends it and starts the new one.
    /// - A task sets the goal, category and (unless `mode` is given) its countdown. Without an explicit
    ///   `substep`, a split task automatically focuses its next unfinished round with that round's minutes.
    func startFocus(mode: FocusTimerMode? = nil, task: TaskItem? = nil, substep: TaskSubstep? = nil,
                    category: SessionCategory? = nil, goalOverride: String? = nil) {
        guard !isShutDown else { return }
        // Resolve against the latest stored copy so a stale row value never focuses a finished step.
        let task = task.map { t in data.tasks.first { $0.id == t.id } ?? t }
        let target: (substep: TaskSubstep?, minutes: Int)? = task.map { t in
            if let substep {
                let current = t.substeps.first { $0.id == substep.id } ?? substep
                return (current, current.estimatedMinutes ?? t.suggestedMinutes)
            }
            return TaskPlanningEngine.nextFocusTarget(for: t)
        }
        if isActive {
            suppressSystemFocusDeactivation = true
            defer { suppressSystemFocusDeactivation = false }
            guard endActiveSession(feedback: nil) else { return }
        }
        let focusSubstep = target?.substep
        let resolvedMode = (mode ?? target.map { .countdown(clamping: $0.minutes) } ?? selectedTimerMode).normalized
        let start = Date()
        let dayGoal = (data.dailyGoals[CalendarDayHelper.dateKey(for: start, calendar: calendar)] ?? "")
        let taskGoal = task.map { t in focusSubstep.map { "\(t.trimmedTitle) · \($0.title)" } ?? t.trimmedTitle }
        let goal = (goalOverride ?? taskGoal ?? dayGoal).trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedCategory = category ?? task?.category ?? nextCategory
        let countdownEnd = resolvedMode.durationSeconds.map { start.addingTimeInterval($0) }
        let session = LabSession(startTime: start, goal: goal, category: resolvedCategory,
                                 plannedFocusMinutes: resolvedMode.minutes,
                                 plannedCountdownEnd: countdownEnd,
                                 focusTaskID: task?.id,
                                 focusSubstepID: focusSubstep?.id)
        var candidate = data
        candidate.sessions.append(session)
        guard saveSessionChange(candidate) else {
            // The previous session may already be closed; never leave Focus on with nothing running.
            if !isActive { deactivateSystemFocusIfNeeded() }
            return
        }
        nextCategory = resolvedCategory
        focusSessionID = session.id
        activeFocusTaskID = task?.id
        activeFocusSubstepID = focusSubstep?.id
        activePlannedMinutes = resolvedMode.minutes
        activeCountdownEnd = countdownEnd
        focusCompletionPrompt = nil
        restEnd = nil
        isCurrentRestPowerNap = false
        isWallModeTemporarilyExpanded = false
        restartTicker()
        syncFocusGuard()
        playChime()
        celebration = CelebrationTrigger(kind: .checkIn)
        if data.settings.autoSystemFocusEnabled { activateSystemFocusIfEnabled() }
        if let minutes = resolvedMode.minutes {
            if let step = focusSubstep, let title = task?.trimmedTitle, !title.isEmpty {
                show("开始「\(title)」的「\(step.title)」· \(minutes) 分钟。只推这一轮。", .success)
            } else if let title = task?.trimmedTitle, !title.isEmpty {
                show("开始专注「\(title)」· \(minutes) 分钟。只管眼前这一件。", .success)
            } else {
                show("专注 \(minutes) 分钟开始。开始本身就是胜利。", .success)
            }
        } else {
            show("自由专注开始，计时正在累积。", .success)
        }
    }

    /// Dismisses the completion prompt; the session keeps counting up seamlessly.
    func continueAfterCountdown() {
        guard focusCompletionPrompt != nil else { return }
        focusCompletionPrompt = nil
        activeCountdownEnd = nil
        if let active = data.activeSession, let i = data.sessions.firstIndex(where: { $0.id == active.id }),
           data.sessions[i].plannedCountdownEnd != nil {
            data.sessions[i].plannedCountdownEnd = nil
            data.sessions[i].updatedAt = Date()
            scheduleSave()
        }
        show("顺手继续，状态正好就别停。", .info)
    }

    /// Ends the session (optionally completing its task or just the active substep) and starts a break
    /// (5 minutes by default, or a Power Nap clamped to `1...20` minutes).
    func finishAndStartRest(completeActiveTask: Bool = false, completeActiveSubstep: Bool = false,
                            minutes: Int = 5, isPowerNap: Bool = false) {
        let resolved = isPowerNap ? min(max(minutes, 1), Self.powerNapMinutes) : min(max(minutes, 1), 60)
        let restMessage = isPowerNap ? Self.powerNapStartMessage : "收工，休息 \(resolved) 分钟。起身喝口水、看看远处。"
        let suffix = isPowerNap ? "先午睡 \(resolved) 分钟，醒来再推下一轮。" : "休息 \(resolved) 分钟再推下一轮。"
        guard finishFocusSession(completeActiveTask: completeActiveTask, completeActiveSubstep: completeActiveSubstep,
                                 feedback: nil, roundToastSuffix: suffix) else { return }
        restEnd = Date().addingTimeInterval(TimeInterval(resolved) * 60)
        isCurrentRestPowerNap = isPowerNap
        restartTicker()
        playChime()
        celebration = CelebrationTrigger(kind: .checkOut)
        // A finished round shows its own "next round" toast; everything else gets the rest reminder.
        if !completeActiveSubstep { show(restMessage, .success) }
    }

    static let powerNapMinutes = 20
    static let powerNapStartMessage = "20 分钟午睡重启开始，到点温和唤醒，不睡过头。"

    /// Starts a 20-minute Power Nap now (closing a running session first).
    func startPowerNap() {
        guard !isShutDown else { return }
        if isActive {
            finishAndStartRest(minutes: Self.powerNapMinutes, isPowerNap: true)
            return
        }
        focusCompletionPrompt = nil
        restEnd = Date().addingTimeInterval(TimeInterval(Self.powerNapMinutes) * 60)
        isCurrentRestPowerNap = true
        restartTicker()
        playChime()
        show(Self.powerNapStartMessage, .success)
    }

    /// Ends the session (optionally completing its task or just the active substep) and dismisses the prompt.
    func finishFocusSession(completeActiveTask: Bool = false, completeActiveSubstep: Bool = false) {
        finishFocusSession(completeActiveTask: completeActiveTask, completeActiveSubstep: completeActiveSubstep,
                           feedback: .default, roundToastSuffix: "下一轮随时开始。")
    }

    func skipRest() {
        guard restEnd != nil else { return }
        restEnd = nil
        isCurrentRestPowerNap = false
        restartTicker()
    }

    private enum EndFeedback { case `default` }

    @discardableResult
    private func finishFocusSession(completeActiveTask: Bool, completeActiveSubstep: Bool,
                                    feedback: EndFeedback?, roundToastSuffix: String) -> Bool {
        let taskID = activeFocusTaskID
        let substepID = activeFocusSubstepID
        focusCompletionPrompt = nil
        guard isActive else { return false }
        guard endActiveSession(feedback: feedback) else { return false }
        if completeActiveTask, let taskID {
            setTaskCompleted(id: taskID, true)
        } else if completeActiveSubstep, let taskID, let substepID {
            completeSubstepAfterFocus(taskID: taskID, substepID: substepID, toastSuffix: roundToastSuffix)
        } else if completeActiveSubstep, let taskID {
            setTaskCompleted(id: taskID, true)
        }
        return true
    }

    /// Closes the running session now. Returns `false` if nothing was running or saving failed.
    @discardableResult
    private func endActiveSession(feedback: EndFeedback?) -> Bool {
        guard let active = data.activeSession, let index = data.sessions.firstIndex(where: { $0.id == active.id }) else { return false }
        let end = Date()
        var candidate = data
        candidate.sessions[index].endTime = max(end, active.startTime)
        candidate.sessions[index].plannedCountdownEnd = nil
        candidate.sessions[index].updatedAt = end
        guard saveSessionChange(candidate) else { return false }
        nextCategory = active.category
        clearFocusState()
        updateTicker()
        if feedback != nil {
            playChime()
            celebration = CelebrationTrigger(kind: .checkOut)
            show("收工！本次专注 \(DurationFormatter.humanReadable(data.sessions[index].duration(asOf: end)))。", .success)
        }
        return true
    }

    private func clearFocusState() {
        focusSessionID = nil
        activeCountdownEnd = nil
        activePlannedMinutes = nil
        activeFocusTaskID = nil
        activeFocusSubstepID = nil
        focusCompletionPrompt = nil
        isWallModeTemporarilyExpanded = false
        syncFocusGuard()
        // If auto Focus is disabled (e.g. disabled mid-session before a quit, or via backup overwrite),
        // restore notifications immediately instead of waiting until the resumed session ends.
        if !data.settings.autoSystemFocusEnabled, hasSystemFocusClaim {
            deactivateSystemFocusIfNeeded(force: true)
        }
    }

    /// Synchronizes runtime countdown / task focus state with the persisted `data.activeSession`
    /// (restoring across restarts, updating when edited/imported, or clearing when no longer running).
    private func reconcileFocusState() {
        guard let active = data.activeSession else {
            clearFocusState()
            // Single hook for every session-ending path (check-out, nap, shutdown ritual, auto-close,
            // sleep recovery, editor, delete, import) so system Focus is never left on.
            if !suppressSystemFocusDeactivation, hasSystemFocusClaim {
                deactivateSystemFocusIfNeeded(force: true)
            }
            return
        }
        let sessionChanged = focusSessionID != active.id
        focusSessionID = active.id
        activeFocusTaskID = active.focusTaskID
        activeFocusSubstepID = active.focusTaskID == nil ? nil : active.focusSubstepID
        activePlannedMinutes = active.plannedFocusMinutes
        if sessionChanged {
            focusCompletionPrompt = nil
            activeCountdownEnd = active.plannedCountdownEnd
        } else if let end = active.plannedCountdownEnd {
            if end > Date() {
                focusCompletionPrompt = nil
                activeCountdownEnd = end
            } else if focusCompletionPrompt != nil {
                activeCountdownEnd = nil
            } else {
                activeCountdownEnd = end
            }
        } else {
            activeCountdownEnd = nil
        }
        syncFocusGuard()
        // If auto Focus is disabled (e.g. disabled mid-session before a quit, or via backup overwrite),
        // restore notifications immediately instead of waiting until the resumed session ends.
        if !data.settings.autoSystemFocusEnabled, hasSystemFocusClaim {
            deactivateSystemFocusIfNeeded(force: true)
        }
    }

    // MARK: Gentle focus guard

    /// Monitors only while a countdown is running, the guard is on and apps are chosen.
    func syncFocusGuard() {
        guard !isShutDown else { return }
        let ids = Set(data.settings.distractionAppBundleIDs)
        if isActive, activeCountdownEnd != nil, data.settings.focusGuardEnabled, !ids.isEmpty {
            if focusGuard.isMonitoring {
                focusGuard.updateBlockedBundleIDs(ids)
            } else {
                focusGuard.startMonitoring(blockedBundleIDs: ids) { [weak self] event in
                    self?.handleDistraction(event)
                }
            }
        } else {
            if focusGuard.isMonitoring { focusGuard.stopMonitoring() }
            panelController.dismissFocusGuardBanner()
        }
    }

    private func handleDistraction(_ event: FocusGuardService.DistractionEvent) {
        guard !isShutDown, let remaining = activeRemainingSeconds else { return }
        panelController.showFocusGuardBanner(
            appName: event.appName,
            remainingText: Self.countdownString(remaining),
            preferredColorScheme: preferredColorScheme,
            onReturnToWork: { [weak self] in
                guard let self else { return }
                if let handler = self.showDashboardHandler { handler() } else { LabForgeAppDelegate.focusExistingDashboard() }
            },
            onPauseFocus: { [weak self] in
                self?.finishFocusSession()
            },
            onDismiss: {})
    }

    // MARK: Quick capture

    func openQuickCapture() {
        guard !isShutDown else { return }
        panelController.showQuickCapture(preferredColorScheme: preferredColorScheme) { [weak self] text in
            guard let self, !self.isShutDown else { return nil }
            return self.addSparkNoteResult(text)
        }
    }

    // MARK: Today goal & research log

    var todayGoal: String {
        get { data.dailyGoals[todayKey] ?? "" }
        set {
            let key = todayKey
            let previous = (data.dailyGoals[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            data.dailyGoals[key] = newValue
            if let active = data.activeSession,
               active.focusTaskID == nil,
               activeFocusTaskID == nil,
               (active.goal.isEmpty || active.goal == previous),
               let i = data.sessions.firstIndex(where: { $0.id == active.id }) {
                data.sessions[i].goal = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                data.sessions[i].updatedAt = Date()
            }
            scheduleSave()
        }
    }

    /// The session today's log is attached to: the running one, else today's most recent.
    var logSessionID: UUID? {
        data.activeSession?.id ?? todaySessions.last?.id
    }

    var canEditTodayLog: Bool { logSessionID != nil }

    var todayLog: String {
        get {
            guard let id = logSessionID else { return "" }
            return data.sessions.first { $0.id == id }?.notes ?? ""
        }
        set {
            guard let id = logSessionID, let i = data.sessions.firstIndex(where: { $0.id == id }) else { return }
            data.sessions[i].notes = newValue
            data.sessions[i].updatedAt = Date()
            scheduleSave()
        }
    }

    // MARK: Manual backfill / edit / delete

    enum SessionEditError: LocalizedError {
        case invalidRange, futureEnd, futureStart, notFound

        var errorDescription: String? {
            switch self {
            case .invalidRange: return "结束时间必须晚于开始时间。"
            case .futureEnd: return "结束时间不能晚于现在。"
            case .futureStart: return "开始时间不能晚于现在。"
            case .notFound: return "找不到这条记录，可能已被删除。"
            }
        }
    }

    static func validate(start: Date, end: Date?, now: Date = Date()) -> SessionEditError? {
        if start > now.addingTimeInterval(60) { return .futureStart }
        guard let end else { return nil }
        if end <= start { return .invalidRange }
        if end > now.addingTimeInterval(60) { return .futureEnd }
        return nil
    }

    func addManualSession(start: Date, end: Date, goal: String, notes: String,
                          category: SessionCategory = .default) throws {
        if let error = Self.validate(start: start, end: end) { throw error }
        try store.validateSession(startTime: start, endTime: end)
        let session = LabSession(startTime: start, endTime: end,
                                 goal: goal.trimmingCharacters(in: .whitespacesAndNewlines),
                                 notes: notes, isManualEntry: true, category: category,
                                 createdAt: Date(), updatedAt: Date())
        var candidate = data
        candidate.sessions.append(session)
        candidate.sessions.sort { $0.startTime < $1.startTime }
        try commit(candidate)
        refreshNow()
        show("已补卡：\(DurationFormatter.humanReadable(session.duration()))。", .success)
    }

    /// `end == nil` keeps a running session running.
    func updateSession(id: UUID, start: Date, end: Date?, goal: String, notes: String,
                       category: SessionCategory? = nil) throws {
        guard let i = data.sessions.firstIndex(where: { $0.id == id }) else { throw SessionEditError.notFound }
        let wasActive = data.sessions[i].isActive
        let resolvedEnd = wasActive ? nil : (end ?? data.sessions[i].endTime)
        if let error = Self.validate(start: start, end: resolvedEnd) { throw error }
        try store.validateSession(startTime: start, endTime: resolvedEnd)
        var candidate = data
        let oldStart = candidate.sessions[i].startTime
        candidate.sessions[i].startTime = start
        candidate.sessions[i].endTime = resolvedEnd
        if wasActive, start != oldStart,
           let minutes = candidate.sessions[i].plannedFocusMinutes,
           candidate.sessions[i].plannedCountdownEnd != nil {
            candidate.sessions[i].plannedCountdownEnd = start.addingTimeInterval(TimeInterval(minutes) * 60)
        }
        candidate.sessions[i].goal = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        candidate.sessions[i].notes = notes
        if let category { candidate.sessions[i].category = category }
        candidate.sessions[i].updatedAt = Date()
        candidate.sessions.sort { $0.startTime < $1.startTime }
        try commit(candidate)
        restartTicker()
        show("记录已更新。", .success)
    }

    /// Heatmap click-to-backfill: opens the manual entry sheet for `date` in History.
    func requestBackfill(on date: Date) {
        pendingBackfillDate = calendar.startOfDay(for: date)
        selectedTab = .history
    }

    /// Returns and clears the pending backfill day.
    func consumePendingBackfill() -> Date? {
        defer { pendingBackfillDate = nil }
        return pendingBackfillDate
    }

    /// Closes a currently running session with an edited end time in one atomic save (used when
    /// confirming "手动改时间" from a recovery banner; cancelling the sheet leaves the session running).
    func closeAndUpdateSession(id: UUID, start: Date, end: Date, goal: String, notes: String,
                               category: SessionCategory? = nil) throws {
        guard let i = data.sessions.firstIndex(where: { $0.id == id }) else { throw SessionEditError.notFound }
        if let error = Self.validate(start: start, end: end) { throw error }
        try store.validateSession(startTime: start, endTime: end)
        var candidate = data
        candidate.sessions[i].startTime = start
        candidate.sessions[i].endTime = end
        candidate.sessions[i].plannedCountdownEnd = nil
        candidate.sessions[i].goal = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        candidate.sessions[i].notes = notes
        if let category { candidate.sessions[i].category = category }
        candidate.sessions[i].updatedAt = Date()
        candidate.sessions.sort { $0.startTime < $1.startTime }
        try commit(candidate)
        pendingSleepRecovery = nil
        awayMark = nil
        restartTicker()
        show("已按 \(Self.timeString(end)) 收工，记录 \(DurationFormatter.humanReadable(end.timeIntervalSince(start)))。", .success)
    }

    /// Opens the session editor for `id` in History (bringing the dashboard forward).
    func requestEditSession(id: UUID, suggestedEnd: Date? = nil) {
        guard data.sessions.contains(where: { $0.id == id }) else {
            show(SessionEditError.notFound.localizedDescription, .info)
            return
        }
        pendingSessionEdit = PendingSessionEdit(sessionID: id, suggestedEnd: suggestedEnd)
        openDashboard(tab: .history)
    }

    /// Returns and clears the pending session edit request.
    func consumePendingSessionEdit() -> PendingSessionEdit? {
        defer { pendingSessionEdit = nil }
        return pendingSessionEdit
    }

    func deleteSession(id: UUID) {
        guard let i = data.sessions.firstIndex(where: { $0.id == id }) else { return }
        var candidate = data
        candidate.sessions.remove(at: i)
        guard saveSessionChange(candidate) else { return }
        updateTicker()
        show("记录已删除。", .info)
    }

    // MARK: Appearance

    var appearanceMode: AppearanceMode { data.settings.appearanceMode }

    var preferredColorScheme: ColorScheme? {
        switch data.settings.appearanceMode {
        case .light: return .light
        case .dark: return .dark
        case .system: return nil
        }
    }

    /// Whether the app currently renders dark (resolving `.system` through AppKit).
    var isEffectivelyDark: Bool {
        switch data.settings.appearanceMode {
        case .light: return false
        case .dark: return true
        case .system:
            return NSApp?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        }
    }

    func setAppearance(_ mode: AppearanceMode) {
        guard data.settings.appearanceMode != mode else { return }
        data.settings.appearanceMode = mode
        applyAppKitAppearance()
        persist()
    }

    /// 1-click light ↔ warm charcoal toggle.
    func toggleAppearance() {
        setAppearance(isEffectivelyDark ? .light : .dark)
    }

    /// Keeps AppKit chrome (title bar, menu-bar window, dynamic `NSColor`s) in sync with the mode.
    private func applyAppKitAppearance() {
        guard let app = NSApp else { return }
        switch data.settings.appearanceMode {
        case .light: app.appearance = NSAppearance(named: .aqua)
        case .dark: app.appearance = NSAppearance(named: .darkAqua)
        case .system: app.appearance = nil
        }
    }

    /// Re-applies the AppKit appearance once `NSApp` exists (called from the app delegate).
    func applicationDidFinishLaunching() {
        applyAppKitAppearance()
        if !applyDockIconPolicy() { show("无法切换程序坞图标。", .error) }
        refreshServiceStatuses()
        if !writesBlocked { syncReminder(showFeedback: false) }
        syncGlobalShortcut(showFeedback: false)
        syncQuickCaptureShortcut(showFeedback: false)
        refreshCalendarSync()
        if !writesBlocked { syncShutdownReminder(showFeedback: false) }
    }

    // MARK: Dock icon (menu-bar-only mode)

    var hideDockIcon: Bool { data.settings.hideDockIcon }

    func setHideDockIcon(_ hidden: Bool) {
        guard updateSettings({ $0.hideDockIcon = hidden }) else { return }
        guard applyDockIconPolicy() else {
            show("设置已保存，但 macOS 未能切换程序坞图标。", .error)
            return
        }
        show(hidden ? "已隐藏程序坞图标，仅在顶部菜单栏显示。" : "已在程序坞显示 LabForge 图标。", hidden ? .success : .info)
    }

    /// Applies the saved preference and restores focus to the dashboard if it was in use.
    private func applyDockIconPolicy() -> Bool {
        guard let app = NSApp else { return false }
        let target: NSApplication.ActivationPolicy = data.settings.hideDockIcon ? .accessory : .regular
        guard app.activationPolicy() != target else { return true }
        let dashboard = LabForgeAppDelegate.dashboardWindow()
        let restoreFocus = app.isActive && dashboard?.isVisible == true
        guard app.setActivationPolicy(target) else { return false }
        guard restoreFocus else { return true }
        dashboard?.makeKeyAndOrderFront(nil)
        app.activate()
        Task { @MainActor in
            guard NSApp.activationPolicy() == target,
                  let dashboard = LabForgeAppDelegate.dashboardWindow(),
                  dashboard.isVisible, !dashboard.isMiniaturized else { return }
            dashboard.makeKeyAndOrderFront(nil)
        }
        return true
    }

    // MARK: Daily target

    var dailyTargetHours: Double {
        get { data.settings.dailyTargetHours }
        set {
            let stepped = (newValue * 2).rounded() / 2
            guard stepped != data.settings.dailyTargetHours else { return }
            data.settings.dailyTargetHours = stepped
            persist()
        }
    }

    var weeklyTargetHours: Double {
        get { data.settings.weeklyTargetHours }
        set {
            guard newValue.isFinite else { return }
            let range = LabSettings.weeklyTargetRange
            let stepped = min(max(newValue.rounded(), range.lowerBound), range.upperBound)
            guard stepped != data.settings.weeklyTargetHours else { return }
            updateSettings { $0.weeklyTargetHours = stepped }
        }
    }

    // MARK: Sound

    var soundEnabled: Bool {
        get { data.settings.soundEnabled }
        set { updateSettings { $0.soundEnabled = newValue } }
    }

    var soundName: String {
        get { data.settings.effectiveSoundName }
        set {
            guard updateSettings({ $0.soundName = newValue }) else { return }
            previewSound()
        }
    }

    func previewSound() {
        soundService.play(data.settings.effectiveSoundName)
    }

    func playChime() {
        guard data.settings.soundEnabled else { return }
        soundService.play(data.settings.effectiveSoundName)
    }

    // MARK: Global shortcut

    var globalShortcutEnabled: Bool {
        get { data.settings.globalShortcutEnabled }
        set {
            guard newValue != data.settings.globalShortcutEnabled,
                  updateSettings({ $0.globalShortcutEnabled = newValue }) else { return }
            syncGlobalShortcut(showFeedback: true)
        }
    }

    private func syncGlobalShortcut(showFeedback: Bool) {
        guard !isShutDown else { return }
        if data.settings.globalShortcutEnabled {
            let ok = hotKeyService.register { [weak self] in
                guard let self, !self.isShutDown else { return }
                self.toggleCheckIn()
            }
            isGlobalShortcutRegistered = ok
            guard showFeedback else { return }
            if ok {
                show("已开启全局快捷键 \(GlobalHotKeyService.shortcutLabel)", .success)
            } else {
                show("全局快捷键 \(GlobalHotKeyService.shortcutLabel) 注册失败，可能已被其他应用占用。", .error)
            }
        } else {
            hotKeyService.unregister()
            isGlobalShortcutRegistered = false
            if showFeedback { show("已关闭全局快捷键", .info) }
        }
    }

    var globalShortcutStatusText: String {
        if !data.settings.globalShortcutEnabled { return "已关闭 · 开启后可在任意应用中按 \(GlobalHotKeyService.shortcutLabel) 打卡 / 收工" }
        if isGlobalShortcutRegistered { return "已生效 · 任意应用中按 \(GlobalHotKeyService.shortcutLabel) 打卡 / 收工，无需辅助功能权限" }
        return "未能注册 \(GlobalHotKeyService.shortcutLabel)，可能与其他应用的快捷键冲突"
    }

    var quickCaptureShortcutEnabled: Bool {
        get { data.settings.quickCaptureShortcutEnabled }
        set {
            guard newValue != data.settings.quickCaptureShortcutEnabled,
                  updateSettings({ $0.quickCaptureShortcutEnabled = newValue }) else { return }
            syncQuickCaptureShortcut(showFeedback: true)
        }
    }

    private func syncQuickCaptureShortcut(showFeedback: Bool) {
        guard !isShutDown else { return }
        let label = GlobalHotKeyService.quickCaptureShortcutLabel
        if data.settings.quickCaptureShortcutEnabled {
            let ok = hotKeyService.registerQuickCapture { [weak self] in
                guard let self, !self.isShutDown else { return }
                self.openQuickCapture()
            }
            isQuickCaptureShortcutRegistered = ok
            guard showFeedback else { return }
            show(ok ? "已开启闪念速记 \(label)" : "闪念速记 \(label) 注册失败，可能已被其他应用占用。", ok ? .success : .error)
        } else {
            hotKeyService.unregisterQuickCapture()
            isQuickCaptureShortcutRegistered = false
            if showFeedback { show("已关闭闪念速记快捷键", .info) }
        }
    }

    var quickCaptureShortcutStatusText: String {
        let label = GlobalHotKeyService.quickCaptureShortcutLabel
        if !data.settings.quickCaptureShortcutEnabled { return "已关闭 · 开启后可在任意应用中按 \(label) 记下分心念头" }
        if isQuickCaptureShortcutRegistered { return "已生效 · 任意应用中按 \(label) 弹出闪念便条，记完自动回到原应用" }
        return "未能注册 \(label)，可能与其他应用的快捷键冲突"
    }

    // MARK: Sleep recovery & runaway session guard

    var sleepPromptThresholdMinutes: Int {
        get { data.settings.sleepPromptThresholdMinutes }
        set {
            guard updateSettings({ $0.sleepPromptThresholdMinutes = newValue }) else { return }
            if !data.settings.sleepPromptEnabled, let reason = pendingSleepRecovery?.reason,
               [.sleep, .screenSleep, .idle].contains(reason) {
                pendingSleepRecovery = nil
            }
            evaluateTimers(forceGuard: true)
        }
    }

    var autoStopUnattendedEnabled: Bool {
        get { data.settings.autoStopUnattendedEnabled }
        set {
            guard updateSettings({ $0.autoStopUnattendedEnabled = newValue }) else { return }
            evaluateTimers(forceGuard: true)
        }
    }

    var maxSessionHours: Int {
        get { data.settings.maxSessionHours }
        set {
            guard updateSettings({ $0.maxSessionHours = newValue }) else { return }
            if data.settings.maxSessionHours == 0, pendingSleepRecovery?.reason == .maxDurationActive {
                pendingSleepRecovery = nil
            }
            evaluateTimers(forceGuard: true)
        }
    }

    private static let guardInterval: TimeInterval = 15
    private static let lastActiveWriteInterval: TimeInterval = 30
    static let lastActiveKey = "LabForge.lastActiveAt"

    private func handleWillSleep() {
        markAway(reason: .sleep)
    }

    private func handleScreensDidSleep() {
        markAway(reason: .screenSleep)
    }

    /// Remembers when the user left (earliest of sleep / screen sleep) and the last real input.
    private func markAway(reason: RunawaySessionGuard.RecoveryReason) {
        guard let active = data.activeSession else {
            awayMark = nil
            return
        }
        let date = Date()
        guard date > active.startTime else { return }
        let identity = RunningSessionIdentity(active)
        if let mark = awayMark, mark.session == identity, mark.date <= date {
            // Keep the earliest departure (screens usually sleep before the system does).
        } else {
            awayMark = (date, reason, identity)
        }
        let idle = IdleMonitorService.systemIdleSeconds()
        recordLastActive(max(active.startTime, date.addingTimeInterval(-idle)), for: active.id, force: true)
    }

    /// Evaluates the guard immediately on wake / screen wake, then forgets the away mark.
    private func handleDidWake() {
        refreshNow()
        tickTask?.cancel()
        tickTask = nil
        evaluateTimers(forceGuard: true)
        awayMark = nil
        updateTicker()
        syncAllICSSubscriptions(userInitiated: false, onlyIfStale: true)
        triggerFolderSync(reason: .wake)
    }

    /// Runs `RunawaySessionGuard` against the live session and applies its decision.
    private func evaluateRunawayGuard(at date: Date) {
        guard !isShutDown, let active = data.activeSession else { return }
        lastGuardEvaluation = date
        let identity = RunningSessionIdentity(active)
        if let mark = awayMark, mark.session != identity { awayMark = nil }
        let idle = IdleMonitorService.systemIdleSeconds()
        let storedLastActive = lastActive.flatMap { $0.sessionID == active.id ? $0.date : nil }

        // Use the in-memory countdown deadline (cleared on disk once the completion prompt shows).
        var subject = active
        if subject.plannedCountdownEnd == nil, let prompt = focusCompletionPrompt, focusSessionID == active.id {
            subject.plannedCountdownEnd = prompt.reachedAt
        }
        // Only a live sleep / screen-sleep mark counts as active machine absence;
        // an already-shown recovery banner is never recycled as ongoing sleep once the user is back.
        let away: (date: Date, reason: RunawaySessionGuard.RecoveryReason)? = awayMark.map { ($0.date, $0.reason) }
        let dayKey = CalendarDayHelper.dateKey(for: date, calendar: calendar)
        let dismissed = dismissedOvernightOrCapKey.map { $0.sessionID == active.id && $0.dayKey == dayKey } ?? false

        let action = RunawaySessionGuard.evaluate(
            activeSession: subject, now: date, lastActiveAt: storedLastActive,
            awayStart: away?.date, awayReason: away?.reason, idleSeconds: idle,
            thresholdMinutes: data.settings.sleepPromptThresholdMinutes,
            maxSessionHours: data.settings.maxSessionHours,
            autoStopUnattendedEnabled: data.settings.autoStopUnattendedEnabled,
            dismissedOvernightOrCap: dismissed, calendar: calendar)

        switch action {
        case .none:
            break
        case let .autoClose(endTime, reason):
            autoClose(active, at: endTime, reason: reason)
            return
        case let .promptRecovery(awayStart, awaySeconds, reason):
            if pendingSleepRecovery?.session != identity {
                pendingSleepRecovery = SleepRecoveryPrompt(sleepStart: awayStart, session: identity,
                                                           awaySeconds: awaySeconds, reason: reason)
            }
        }
        // Record activity only after deciding, so a long gap is seen before it is overwritten.
        if idle < 60 { recordLastActive(max(active.startTime, date.addingTimeInterval(-idle)), for: active.id, force: false) }
    }

    private func autoClose(_ active: LabSession, at proposedEnd: Date, reason: RunawaySessionGuard.AutoCloseReason) {
        guard let i = data.sessions.firstIndex(where: { $0.id == active.id }) else { return }
        let date = Date()
        let end = min(max(proposedEnd, active.startTime), date)
        var candidate = data
        candidate.sessions[i].endTime = end
        candidate.sessions[i].plannedCountdownEnd = nil
        candidate.sessions[i].updatedAt = date
        guard saveSessionChange(candidate) else { return }
        nextCategory = active.category
        clearFocusState()
        pendingSleepRecovery = nil
        awayMark = nil
        updateTicker()
        autoClosedNotice = AutoClosedSessionNotice(sessionID: active.id, startTime: active.startTime,
                                                   endTime: end, reason: reason)
        let body = "\(Self.timeString(active.startTime))–\(Self.timeString(end)) · \(Self.autoCloseReasonText(reason))，"
            + "已按 \(Self.timeString(end)) 收工，记录 \(DurationFormatter.humanReadable(end.timeIntervalSince(active.startTime)))。可随时微调。"
        let service = notificationService
        Task { await service.postGentleNudgeNotification(title: "LabForge · 已自动帮你收工", body: body) }
    }

    static func autoCloseReasonText(_ reason: RunawaySessionGuard.AutoCloseReason) -> String {
        switch reason {
        case .countdownUnattended: return "倒计时到点后一直没人操作"
        case .overnightUnattended: return "离开电脑后计时跨过了午夜"
        case .maxDurationExceeded: return "离开电脑后计时超过了单段上限"
        }
    }

    func dismissAutoClosedNotice() {
        autoClosedNotice = nil
    }

    /// Opens the editor for the auto-closed session so the end time can be fine-tuned.
    func adjustAutoClosedSession() {
        guard let notice = autoClosedNotice else { return }
        autoClosedNotice = nil
        requestEditSession(id: notice.sessionID)
    }

    /// Keeps the full running time (including the time away).
    func keepSleepTime() {
        guard let prompt = pendingSleepRecovery else { return }
        rememberDismissal(of: prompt)
        if let active = data.activeSession, prompt.session == RunningSessionIdentity(active) {
            // The user is clearly here now; don't re-read the old gap as "unattended".
            recordLastActive(Date(), for: active.id, force: true)
        }
        pendingSleepRecovery = nil
        awayMark = nil
        show("已保留全部计时，继续专注。", .info)
        evaluateTimers()
    }

    /// Closes the running session at the suggested departure moment (works for every recovery reason).
    @discardableResult
    func endSessionAtSleepStart() -> Bool {
        guard let prompt = pendingSleepRecovery else { return false }
        let end = prompt.sleepStart
        guard let active = data.activeSession, prompt.session == RunningSessionIdentity(active),
              let i = data.sessions.firstIndex(where: { $0.id == active.id }),
              end > active.startTime, end <= Date() else {
            pendingSleepRecovery = nil
            show("无法按离开时刻结束这条记录。", .info)
            return false
        }
        var candidate = data
        candidate.sessions[i].endTime = end
        candidate.sessions[i].plannedCountdownEnd = nil
        candidate.sessions[i].updatedAt = Date()
        guard saveSessionChange(candidate) else { return false }
        pendingSleepRecovery = nil
        awayMark = nil
        nextCategory = active.category
        updateTicker()
        show("已按离开时刻 \(Self.timeString(end)) 收工，本次实验 \(DurationFormatter.humanReadable(end.timeIntervalSince(active.startTime)))。", .success)
        return true
    }

    /// "手动改时间": opens the editor pre-filled with the suggested end time without closing the
    /// session early. Cancelling the editor keeps the session running untouched.
    func endSessionAndEditFromRecovery() {
        guard let prompt = pendingSleepRecovery, let active = data.activeSession,
              prompt.session == RunningSessionIdentity(active) else {
            pendingSleepRecovery = nil
            return
        }
        let suggested = min(max(prompt.sleepStart, active.startTime.addingTimeInterval(60)), Date())
        requestEditSession(id: active.id, suggestedEnd: suggested)
    }

    func dismissSleepRecovery() {
        if let prompt = pendingSleepRecovery { rememberDismissal(of: prompt) }
        pendingSleepRecovery = nil
        awayMark = nil
        evaluateTimers()
    }

    private func rememberDismissal(of prompt: SleepRecoveryPrompt) {
        guard prompt.reason == .overnightActive || prompt.reason == .maxDurationActive,
              let active = data.activeSession, prompt.session == RunningSessionIdentity(active) else { return }
        dismissedOvernightOrCapKey = (active.id, todayKey)
    }

    /// Short reason-aware banner copy.
    static func recoveryTitle(_ reason: RunawaySessionGuard.RecoveryReason) -> String {
        switch reason {
        case .sleep: return "电脑刚刚休眠过"
        case .screenSleep: return "屏幕熄灭了一阵"
        case .idle: return "好一会儿没有键鼠操作"
        case .overnightActive: return "计时跨过了午夜"
        case .maxDurationActive: return "这段计时已经很长了"
        }
    }

    static func recoveryDetail(_ reason: RunawaySessionGuard.RecoveryReason, awayText: String, since: Date) -> String {
        let time = timeString(since)
        switch reason {
        case .sleep: return "电脑休眠了 \(awayText)（自 \(time) 起），是不是忘了点结束？"
        case .screenSleep: return "熄屏离开了 \(awayText)（自 \(time) 起），这段要算进来吗？"
        case .idle: return "已经 \(awayText) 没有键鼠操作（自 \(time) 起），可能离开了电脑。"
        case .overnightActive: return "这段计时从昨天一直延续到现在，建议按 \(time) 收工，也可以全部保留。"
        case .maxDurationActive: return "已连续计时很久，可能忘了点结束。建议按 \(time) 收工，也可以全部保留。"
        }
    }

    static func recoverySymbol(_ reason: RunawaySessionGuard.RecoveryReason) -> String {
        switch reason {
        case .sleep: return "moon.zzz"
        case .screenSleep: return "display"
        case .idle: return "hand.raised"
        case .overnightActive: return "moon.stars"
        case .maxDurationActive: return "hourglass"
        }
    }

    static func awayText(_ seconds: TimeInterval) -> String {
        let minutes = seconds.isFinite ? max(0, Int(seconds / 60)) : 0
        let h = minutes / 60, m = minutes % 60
        return h > 0 ? "\(h) 小时 \(m) 分钟" : "\(m) 分钟"
    }

    // MARK: Last-active persistence

    private func recordLastActive(_ date: Date, for sessionID: UUID, force: Bool) {
        if let current = lastActive, current.sessionID == sessionID, current.date >= date { return }
        lastActive = (sessionID, date)
        let wall = Date()
        guard force || (lastActiveWrittenAt.map { wall.timeIntervalSince($0) >= Self.lastActiveWriteInterval || $0 > wall } ?? true) else { return }
        lastActiveWrittenAt = wall
        UserDefaults.standard.set(["sessionID": sessionID.uuidString, "date": date.timeIntervalSince1970],
                                  forKey: Self.lastActiveKey)
    }

    private func clearLastActive() {
        lastActive = nil
        lastActiveWrittenAt = nil
        UserDefaults.standard.removeObject(forKey: Self.lastActiveKey)
    }

    private static func loadLastActive(_ defaults: UserDefaults) -> (sessionID: UUID, date: Date)? {
        guard let dict = defaults.dictionary(forKey: lastActiveKey),
              let raw = dict["sessionID"] as? String, let id = UUID(uuidString: raw),
              let seconds = dict["date"] as? Double, seconds.isFinite else { return nil }
        return (id, Date(timeIntervalSince1970: seconds))
    }

    // MARK: Reminder

    var reminderEnabled: Bool { data.settings.reminderEnabled }

    var reminderTime: Date {
        get {
            calendar.date(bySettingHour: data.settings.reminderHour, minute: data.settings.reminderMinute, second: 0, of: now) ?? now
        }
        set {
            let c = calendar.dateComponents([.hour, .minute], from: newValue)
            data.settings.reminderHour = c.hour ?? 9
            data.settings.reminderMinute = c.minute ?? 0
            persist()
            if data.settings.reminderEnabled { syncReminder(showFeedback: false) }
        }
    }

    var notificationStatusText: String {
        NotificationService.description(for: notificationStatus, enabled: data.settings.reminderEnabled,
                                        hour: data.settings.reminderHour, minute: data.settings.reminderMinute)
    }

    var isNotificationAvailable: Bool { NotificationService.isAvailable }

    func setReminderEnabled(_ enabled: Bool) {
        data.settings.reminderEnabled = enabled
        persist()
        syncReminder(showFeedback: true)
    }

    private func syncReminder(showFeedback: Bool) {
        let settings = data.settings
        let previous = reminderTask
        previous?.cancel()
        notificationStatusTask?.cancel()

        // Wait for an in-flight system add before applying the newest settings.
        reminderTask = Task { [weak self] in
            await previous?.value
            guard !Task.isCancelled, let self else { return }
            let status: NotificationService.Status
            if settings.reminderEnabled {
                status = await self.notificationService.scheduleDailyReminder(
                    hour: settings.reminderHour, minute: settings.reminderMinute)
            } else {
                self.notificationService.cancelDailyReminder()
                status = await self.notificationService.currentStatus()
            }
            guard !Task.isCancelled else { return }
            self.reminderTask = nil
            self.notificationStatus = status
            guard showFeedback else { return }
            if !settings.reminderEnabled {
                self.show("已关闭每日打卡提醒。", .info)
            } else if status == .authorized(scheduled: true) {
                self.show(String(format: "已开启每日 %02d:%02d 打卡提醒。",
                                 settings.reminderHour, settings.reminderMinute), .success)
            } else {
                self.data.settings.reminderEnabled = false
                self.persist()
                self.show(self.notificationStatusText, .error)
            }
        }
    }

    // MARK: Launch at login

    var launchAtLoginEnabled: Bool { launchStatus == .enabled || launchStatus == .requiresApproval }
    var launchStatusText: String { LaunchAtLoginService.description(for: launchStatus) }
    var isLaunchAtLoginAvailable: Bool { LaunchAtLoginService.isAvailable }

    func setLaunchAtLogin(_ enabled: Bool) {
        let status = launchService.setEnabled(enabled)
        launchStatus = status
        data.settings.launchAtLogin = (status == .enabled || status == .requiresApproval)
        persist()
        switch status {
        case .enabled: show("已开启开机自启动。", .success)
        case .disabled: show("已关闭开机自启动。", .info)
        case .requiresApproval: show("请在「系统设置 → 登录项」中允许 LabForge。", .info)
        case .unavailable, .notFound, .error: show(LaunchAtLoginService.description(for: status), .error)
        }
    }

    func openLoginItemsSettings() { launchService.openSystemSettings() }

    func refreshServiceStatuses() {
        launchStatus = launchService.currentStatus()
        guard reminderTask == nil, !isShutDown else { return }
        notificationStatusTask?.cancel()
        notificationStatusTask = Task { [weak self] in
            guard let self else { return }
            let status = await self.notificationService.currentStatus()
            guard !Task.isCancelled else { return }
            self.notificationStatus = status
        }
    }

    // MARK: Quotes

    func nextQuote() {
        currentQuote = QuoteLibrary.nextQuote(after: currentQuote.id)
    }

    // MARK: Data backup

    var dataFilePath: String {
        (store.fileURL.path as NSString).abbreviatingWithTildeInPath
    }

    func revealDataFileInFinder() {
        let url = store.fileURL
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            let dir = url.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            NSWorkspace.shared.open(dir)
        }
    }

    func exportJSONBackup() {
        let panel = NSSavePanel()
        panel.title = "导出 LabForge JSON 备份"
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        let c = calendar.dateComponents([.year, .month, .day], from: Date())
        panel.nameFieldStringValue = String(format: "LabForge-备份-%04d-%02d-%02d.json", c.year ?? 0, c.month ?? 0, c.day ?? 0)
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard url.resolvingSymlinksInPath().standardizedFileURL != store.fileURL.resolvingSymlinksInPath().standardizedFileURL else {
            show("请选择不同于当前数据文件的备份位置。", .error)
            return
        }
        do {
            let json = try store.exportJSONData(from: data)
            try json.write(to: url, options: .atomic)
            show("已导出 \(data.sessions.count) 条记录到 \(url.lastPathComponent)。", .success)
        } catch {
            show("导出失败：\(error.localizedDescription)", .error)
        }
    }

    func exportCSVBackup() {
        let panel = NSSavePanel()
        panel.title = "导出 LabForge CSV 表格"
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.canCreateDirectories = true
        let c = calendar.dateComponents([.year, .month, .day], from: Date())
        panel.nameFieldStringValue = String(format: "LabForge-记录-%04d-%02d-%02d.csv", c.year ?? 0, c.month ?? 0, c.day ?? 0)
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard url.resolvingSymlinksInPath().standardizedFileURL != store.fileURL.resolvingSymlinksInPath().standardizedFileURL else {
            show("请选择不同于当前数据文件的导出位置。", .error)
            return
        }
        do {
            let csv = CSVExporter.exportCSVData(sessions: data.sessions, now: Date(), calendar: calendar)
            try csv.write(to: url, options: .atomic)
            show("已导出 \(data.sessions.count) 条记录到 \(url.lastPathComponent)。", .success)
        } catch {
            show("导出失败：\(error.localizedDescription)", .error)
        }
    }

    func importJSONBackup() {
        let panel = NSOpenPanel()
        panel.title = "选择 LabForge JSON 备份"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let backup: LabPersistenceStore.ImportedBackup
        do {
            backup = try store.decodeImportedJSONWithReport(try Data(contentsOf: url))
        } catch {
            show("导入失败：\(error.localizedDescription)", .error)
            return
        }
        let imported = backup.data

        let alert = NSAlert()
        alert.messageText = "如何导入这份备份？"
        var details = "备份包含 \(imported.sessions.count) 条打卡记录、\(imported.tasks.count) 条事项、\(imported.sparkNotes.count) 条闪念便条"
        if !imported.manualEvents.isEmpty {
            details += "、\(imported.manualEvents.count) 条手动硬日程"
        }
        if !imported.settings.icsSubscriptions.isEmpty {
            details += "、\(imported.settings.icsSubscriptions.count) 个 ICS 订阅链接"
        }
        details += "。"
        if backup.skippedEntries > 0 {
            details += "\n注意：备份中有 \(backup.skippedEntries) 条格式异常的条目已被跳过。"
        }
        details += "\n\n「合并」：按记录 ID 去重，保留较新的版本，当前设置与订阅不变。\n「覆盖」：用备份完整替换当前全部数据与设置（不可撤销），恢复其中的 ICS 订阅链接并自动同步已启用的订阅。"
        alert.informativeText = details
        alert.addButton(withTitle: "合并")
        alert.addButton(withTitle: "覆盖")
        alert.addButton(withTitle: "取消")
        alert.alertStyle = .informational

        NSApp.activate()
        let choice = alert.runModal()
        let before = data.sessions.count
        let replace: Bool
        let candidate: LabStoreData
        switch choice {
        case .alertFirstButtonReturn:
            replace = false
            candidate = store.merge(imported: imported, into: data)
        case .alertSecondButtonReturn:
            replace = true
            candidate = imported
        default:
            return
        }

        do {
            try commit(candidate)
        } catch {
            show("导入失败：\(error.localizedDescription)", .error)
            return
        }
        restartTicker()
        if replace {
            pendingSleepRecovery = nil
            awayMark = nil
            nextCategory = data.activeSession?.category
                ?? data.sessions.max { $0.startTime < $1.startTime }?.category ?? .default
            applyAppKitAppearance()
            let dockPolicyApplied = applyDockIconPolicy()
            syncReminder(showFeedback: false)
            syncGlobalShortcut(showFeedback: false)
            syncQuickCaptureShortcut(showFeedback: false)
            syncFocusGuard()
            refreshServiceStatuses()
            refreshCalendarSync()
            reloadICSSubscriptionsAfterRestore()
            syncShutdownReminder(showFeedback: false)
            if data.settings.autoSystemFocusEnabled {
                refreshInstalledShortcuts()
                if isActive && !hasSystemFocusClaim { activateSystemFocusIfEnabled() }
            } else if hasSystemFocusClaim {
                // Imported backup disabled auto Focus while an active session remains: restore notifications now.
                deactivateSystemFocusIfNeeded(force: true)
            }
            let summary = "已用备份覆盖，共 \(data.sessions.count) 条记录。"
            show(dockPolicyApplied ? summary : summary + " macOS 未能切换程序坞图标。", dockPolicyApplied ? .success : .error)
        } else {
            show("合并完成：新增 \(max(0, data.sessions.count - before)) 条，共 \(data.sessions.count) 条记录。", .success)
        }
    }

    // MARK: v1.3/v1.4 Apple Calendar (bidirectional) sync

    /// Re-reads the calendar authorization, today's system events and the calendar list.
    /// Starts observing calendar database changes while enabled & authorized; stops otherwise.
    func refreshCalendarSync() {
        guard !isShutDown else { return }
        let status = calendarService.currentStatus()
        if calendarAccessStatus != status { calendarAccessStatus = status }
        guard data.settings.calendarIntegrationEnabled, status == .authorized else {
            if !systemTodayEvents.isEmpty { systemTodayEvents = [] }
            if !systemUpcomingEvents.isEmpty { systemUpcomingEvents = [] }
            if status != .authorized, !systemCalendars.isEmpty { systemCalendars = [] }
            calendarService.stopObservingChanges()
            isObservingCalendarChanges = false
            return
        }
        let calendars = calendarService.fetchCalendars()
        if calendars != systemCalendars { systemCalendars = calendars }
        let ids = data.settings.selectedCalendarIDs
        let events = calendarService.fetchEvents(for: now, calendarIDs: ids.isEmpty ? nil : Set(ids), calendar: calendar)
            .map(Self.hardEvent(from:))
        if events != systemTodayEvents { systemTodayEvents = events }
        let upcoming = calendarService.fetchUpcomingEvents(after: now, days: Self.upcomingDayCount,
                                                           calendarIDs: ids.isEmpty ? nil : Set(ids), calendar: calendar)
            .map(Self.hardEvent(from:))
        if upcoming != systemUpcomingEvents { systemUpcomingEvents = upcoming }
        if let prompt = hiddenWrittenCalendarPrompt,
           ids.isEmpty || ids.contains(prompt.id) || !calendars.contains(where: { $0.id == prompt.id }) {
            hiddenWrittenCalendarPrompt = nil
        }
        if !isObservingCalendarChanges {
            calendarService.startObservingChanges { [weak self] in
                guard let self, !self.isShutDown else { return }
                self.refreshNow()
                self.refreshCalendarSync()
            }
            isObservingCalendarChanges = true
        }
        updateIdleClock()
    }

    static func hardEvent(from e: CalendarSyncService.SystemCalendarEvent) -> HardEvent {
        HardEvent(id: e.id, title: e.title, startTime: e.startTime, endTime: e.endTime, isAllDay: e.isAllDay,
                  location: e.location, calendarTitle: e.calendarTitle, source: .systemCalendar,
                  externalEventID: e.externalEventID, calendarID: e.calendarID,
                  isReadOnly: e.isReadOnly, isRecurring: e.isRecurring,
                  isDetached: e.isDetached, occurrenceStartTime: e.occurrenceDate)
    }

    /// Saves the toggle; enabling requests read access and reverts the toggle when it is not granted.
    func setCalendarIntegrationEnabled(_ enabled: Bool) {
        guard !isShutDown, updateSettings({ $0.calendarIntegrationEnabled = enabled }) else { return }
        calendarRequestTask?.cancel()
        calendarRequestTask = nil
        guard enabled else {
            refreshCalendarSync()
            show("已断开 Apple 日历同步，手动硬日程仍会保留。", .info)
            return
        }
        calendarRequestTask = Task { [weak self] in
            guard let self else { return }
            let status = await self.calendarService.requestAccess()
            guard !Task.isCancelled, !self.isShutDown else { return }
            self.calendarRequestTask = nil
            self.calendarAccessStatus = status
            guard self.data.settings.calendarIntegrationEnabled else { return }
            if status == .authorized {
                self.refreshCalendarSync()
                let count = self.systemTodayEvents.count
                let today = count > 0 ? "今日 \(count) 个固定日程" : "今天暂无固定日程"
                let mode = self.writableSystemCalendars.isEmpty ? "（暂无可写日历，仅读取）" : "，可直接在这里增删改硬日程"
                self.show("已双向连接 Apple 日历 · \(today)\(mode)。", .success)
            } else {
                self.updateSettings { $0.calendarIntegrationEnabled = false }
                self.refreshCalendarSync()
                self.show(CalendarSyncService.description(for: status, enabled: true,
                                                          calendarCount: self.data.settings.selectedCalendarIDs.count,
                                                          writableCount: 0),
                          status == .unavailable ? .info : .error)
            }
        }
    }

    // MARK: v1.4 Hard schedule CRUD (manual + Apple Calendar write-back)

    enum HardEventWriteDestination: Equatable, Hashable, Sendable {
        case automatic
        case calendar(id: String, title: String)
        case localOnly
    }

    enum HardEventSaveResult: Equatable, Sendable {
        case saved
        case failed(String)
        case conflict(message: String, latest: HardEvent)
    }

    enum HardEventDeleteResult: Equatable, Sendable {
        case deleted
        case failed(String)
        case stale(message: String, latest: HardEvent)
    }

    /// Automatic Apple Calendar target resolved purely from cached `systemCalendars` (no EventKit call on render).
    var resolvedWriteCalendar: CalendarSyncService.SystemCalendarInfo? {
        guard canWriteToAppleCalendar else { return nil }
        let preferred = data.settings.defaultWriteCalendarID
        return CalendarSyncService.resolveWriteCalendar(
            from: systemCalendars,
            preferredID: preferred.isEmpty ? nil : preferred,
            selectedIDs: data.settings.selectedCalendarIDs
        )
    }

    /// Adds a hard event using an explicit destination intent. Explicit or automatic Apple Calendar
    /// writes never silently downgrade to local storage or silently reroute to a different calendar.
    @discardableResult
    func addHardEvent(title: String, location: String = "",
                      schedule: CalendarSyncService.ScheduleInput,
                      destination: HardEventWriteDestination) -> HardEventSaveResult {
        guard !isShutDown else { return .failed("应用正在关闭。") }
        switch destination {
        case .localOnly:
            if let error = addManualHardEventResult(title: title, location: location, schedule: schedule) {
                return .failed(error)
            }
            return .saved

        case .automatic, .calendar:
            guard calendarIntegrationEnabled && calendarAccessStatus == .authorized else {
                let message = "Apple 日历同步未开启或已失去权限，草稿已保留；可切换为「仅保存在 LabForge」或前往设置重新授权。"
                show(message, .error)
                return .failed(message)
            }
            let target: CalendarSyncService.WriteTarget
            switch destination {
            case .automatic:
                let preferred = data.settings.defaultWriteCalendarID
                target = .automatic(preferredID: preferred.isEmpty ? nil : preferred,
                                    selectedIDs: data.settings.selectedCalendarIDs)
            case .calendar(let id, let calTitle):
                target = .explicit(calendarID: id, calendarTitle: calTitle)
            case .localOnly:
                return .failed("内部状态错误。")
            }
            do {
                let created = try calendarService.createEvent(
                    title: title, location: location, schedule: schedule, target: target, calendar: calendar)
                refreshCalendarSync()
                updateIdleClock()
                noteHiddenCalendarIfNeeded(calendarID: created.calendarID, calendarTitle: created.calendarTitle)
                let where_ = created.calendarTitle.isEmpty ? "Apple 日历" : "Apple 日历「\(created.calendarTitle)」"
                if hiddenWrittenCalendarPrompt?.id == created.calendarID {
                    show("已添加到\(where_)（该日历暂未勾选读取，可在下方一键加入今日显示）。", .success)
                } else {
                    show("已添加到\(where_)。", .success)
                }
                return .saved
            } catch {
                refreshCalendarSync()
                let message = error.localizedDescription
                show(message, .error)
                return .failed(message)
            }
        }
    }

    /// Edits a manual event, or patches user-modified fields of a writable Apple Calendar event.
    /// `locateHint` is used solely to re-locate a rescheduled event on conflict overwrite without altering
    /// which fields are treated as user-modified (always diffed strictly against `event`).
    @discardableResult
    func updateHardEvent(_ event: HardEvent, title: String, location: String,
                         schedule: CalendarSyncService.ScheduleInput,
                         targetCalendarID: String? = nil,
                         span: CalendarSyncService.RecurrenceEditSpan = .thisEvent,
                         locateHint: HardEvent? = nil,
                         allowOverwriteExternalChanges: Bool = false) -> HardEventSaveResult {
        guard !isShutDown else { return .failed("应用正在关闭。") }
        switch event.source {
        case .icsSubscription:
            let msg = "课表订阅中的日程为只读，请在原日历中修改。"
            show(msg, .error)
            return .failed(msg)

        case .manual:
            if let error = updateManualHardEventResult(id: event.id, title: title, location: location, schedule: schedule) {
                return .failed(error)
            }
            return .saved

        case .systemCalendar:
            guard event.canEdit else {
                let msg = CalendarSyncService.CalendarWriteError.readOnlyCalendar(event.calendarTitle).localizedDescription
                show(msg, .error)
                return .failed(msg)
            }
            let effectiveTarget = locateHint ?? event
            do {
                let updated = try calendarService.updateEvent(
                    origin: CalendarSyncService.EventOrigin(from: event),
                    locateHint: locateHint.map(CalendarSyncService.EventOrigin.init(from:)),
                    title: title, location: location, schedule: schedule,
                    targetCalendarID: effectiveTarget.canMoveCalendar ? targetCalendarID : nil,
                    span: effectiveTarget.supportsFutureRecurrenceSpan ? span : .thisEvent,
                    allowOverwriteExternalChanges: allowOverwriteExternalChanges,
                    calendar: calendar)
                refreshCalendarSync()
                updateIdleClock()
                if effectiveTarget.canMoveCalendar, let targetCalendarID, !targetCalendarID.isEmpty,
                   targetCalendarID != effectiveTarget.calendarID {
                    noteHiddenCalendarIfNeeded(calendarID: updated.calendarID, calendarTitle: updated.calendarTitle)
                }
                show(effectiveTarget.supportsFutureRecurrenceSpan && span == .futureEvents
                     ? "已同步修改本次及以后的日程。" : "已同步修改到 Apple 日历。", .success)
                return .saved
            } catch let writeError as CalendarSyncService.CalendarWriteError {
                refreshCalendarSync()
                switch writeError {
                case .externalConflict(let live), .staleEvent(let live):
                    let latest = Self.hardEvent(from: live)
                    let msg = writeError.localizedDescription
                    return .conflict(message: msg, latest: latest)
                default:
                    let msg = writeError.localizedDescription
                    show(msg, .error)
                    return .failed(msg)
                }
            } catch {
                refreshCalendarSync()
                let msg = error.localizedDescription
                show(msg, .error)
                return .failed(msg)
            }
        }
    }

    /// Deletes a manual event, or deletes a writable Apple Calendar event after checking it wasn't externally altered.
    @discardableResult
    func deleteHardEvent(_ event: HardEvent,
                         span: CalendarSyncService.RecurrenceEditSpan = .thisEvent) -> HardEventDeleteResult {
        guard !isShutDown else { return .failed("应用正在关闭。") }
        switch event.source {
        case .icsSubscription:
            let msg = "课表订阅中的日程为只读，请在原日历中删除。"
            show(msg, .error)
            return .failed(msg)

        case .manual:
            guard data.manualEvents.contains(where: { $0.id == event.id }) else {
                return .failed("找不到这条硬日程，可能已被删除。")
            }
            if let err = commitPlanningResult({ $0.manualEvents.removeAll { $0.id == event.id } }) {
                show(err, .error)
                return .failed(err)
            }
            updateIdleClock()
            show("已删除这条硬日程。", .info)
            return .deleted

        case .systemCalendar:
            guard event.canEdit else {
                let msg = CalendarSyncService.CalendarWriteError.readOnlyCalendar(event.calendarTitle).localizedDescription
                show(msg, .error)
                return .failed(msg)
            }
            do {
                try calendarService.deleteEvent(
                    origin: CalendarSyncService.EventOrigin(from: event),
                    span: event.supportsFutureRecurrenceSpan ? span : .thisEvent,
                    calendar: calendar)
                refreshCalendarSync()
                updateIdleClock()
                show(event.supportsFutureRecurrenceSpan && span == .futureEvents
                     ? "已从 Apple 日历删除本次及以后的日程。" : "已从 Apple 日历删除。", .info)
                return .deleted
            } catch let writeError as CalendarSyncService.CalendarWriteError {
                refreshCalendarSync()
                switch writeError {
                case .staleEvent(let live):
                    let latest = Self.hardEvent(from: live)
                    let msg = writeError.localizedDescription
                    show(msg, .error)
                    return .stale(message: msg, latest: latest)
                default:
                    let msg = writeError.localizedDescription
                    show(msg, .error)
                    return .failed(msg)
                }
            } catch {
                refreshCalendarSync()
                let msg = error.localizedDescription
                show(msg, .error)
                return .failed(msg)
            }
        }
    }

    /// Triggers a delete confirmation hosted at `MainWorkbenchView` (stable across card lifecycle changes).
    func requestDeleteHardEvent(_ event: HardEvent, notice: String? = nil) {
        pendingDeleteHardEventNotice = notice
        pendingDeleteHardEvent = event
    }

    /// Opt-in: adds a recently written hidden calendar into `selectedCalendarIDs`, reporting any save failure.
    func includeHiddenWrittenCalendar() {
        guard let prompt = hiddenWrittenCalendarPrompt else { return }
        let selected = data.settings.selectedCalendarIDs
        guard !selected.isEmpty, !selected.contains(prompt.id) else {
            hiddenWrittenCalendarPrompt = nil
            return
        }
        guard updateSettings({ $0.selectedCalendarIDs = selected + [prompt.id] }) else {
            // `updateSettings` already reports the persistence failure toast; keep the prompt visible.
            return
        }
        hiddenWrittenCalendarPrompt = nil
        refreshCalendarSync()
        show("已将「\(prompt.title)」加入今日读取范围。", .success)
    }

    func dismissHiddenWrittenCalendarPrompt() {
        hiddenWrittenCalendarPrompt = nil
    }

    private func noteHiddenCalendarIfNeeded(calendarID: String, calendarTitle: String) {
        let id = calendarID.trimmingCharacters(in: .whitespacesAndNewlines)
        let selected = data.settings.selectedCalendarIDs
        guard !id.isEmpty, !selected.isEmpty, !selected.contains(id) else { return }
        let name = calendarTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        hiddenWrittenCalendarPrompt = HiddenCalendarPrompt(id: id, title: name.isEmpty ? "该日历" : name)
    }

    // MARK: v1.3 Shutdown ritual (reminder & completion)

    /// (Re)schedules or cancels the evening shutdown notification. The in-app banner works regardless
    /// of notification permission, so the setting is never reverted here.
    func syncShutdownReminder(showFeedback: Bool) {
        guard !isShutDown else { return }
        let settings = data.settings
        let previous = shutdownReminderTask
        previous?.cancel()
        shutdownReminderTask = Task { [weak self] in
            await previous?.value
            guard !Task.isCancelled, let self else { return }
            let time = String(format: "%02d:%02d", settings.shutdownHour, settings.shutdownMinute)
            guard settings.shutdownEnabled else {
                self.notificationService.cancelShutdownReminder()
                self.shutdownReminderTask = nil
                if showFeedback { self.show("已关闭强制关机时间。", .info) }
                return
            }
            let status = await self.notificationService.scheduleShutdownReminder(
                hour: settings.shutdownHour, minute: settings.shutdownMinute)
            guard !Task.isCancelled else { return }
            self.shutdownReminderTask = nil
            guard showFeedback else { return }
            if status == .authorized(scheduled: true) {
                self.show("已开启每晚 \(time) 强制关机提醒。到点就收工，天大的事明天再说。", .success)
            } else {
                self.show("已开启每晚 \(time) 收工仪式；系统通知暂不可用，到点会在 LabForge 内温和提醒。", .info)
            }
        }
    }

    /// Records today's ritual as done (or skipped) so the banner stays quiet until tomorrow.
    func markShutdownCompletedToday() {
        let key = todayKey
        completedShutdownDateKey = key
        UserDefaults.standard.set(key, forKey: Self.completedShutdownKey)
        updateIdleClock()
    }

    /// 「正式关机下班」: atomically ends the running session (if requested), updates tomorrow's first step
    /// (including clearing it when emptied), and defers today's unfinished core tasks without demoting
    /// tasks already pinned for tomorrow.
    func completeShutdownRitual(deferUnfinishedTasks: Bool, endRunningSession: Bool, tomorrowFirstStep: String) {
        guard !isShutDown else { return }
        refreshNow()
        let key = todayKey
        let tomorrowKey = CalendarGapEngine.nextCalendarDayKey(after: now, calendar: calendar)
        let step = tomorrowFirstStep.trimmingCharacters(in: .whitespacesAndNewlines)
        let date = Date()
        let closedCategory = endRunningSession ? data.activeSession?.category : nil

        let saved = commitPlanning { d in
            if endRunningSession, let active = d.activeSession,
               let idx = d.sessions.firstIndex(where: { $0.id == active.id }) {
                d.sessions[idx].endTime = max(date, active.startTime)
                d.sessions[idx].plannedCountdownEnd = nil
                d.sessions[idx].updatedAt = date
            }
            if !step.isEmpty || d.dailyReflections[key] != nil {
                var r = d.dailyReflections[key] ?? DailyReflection(dateKey: key)
                r.tomorrowFirstStep = step
                r.dateKey = key
                r.updatedAt = date
                d.dailyReflections[key] = r
            }
            if deferUnfinishedTasks {
                var freeSlots = max(0, TaskPlanningEngine.maxDailyFocusTasks
                    - TaskPlanningEngine.dailyFocusTasks(in: d.tasks, forDateKey: tomorrowKey).count)
                let unfinishedIDs = TaskPlanningEngine.dailyFocusTasks(in: d.tasks, forDateKey: key)
                    .filter { !$0.isCompleted }
                    .map(\.id)
                for taskID in unfinishedIDs {
                    guard let i = d.tasks.firstIndex(where: { $0.id == taskID }) else { continue }
                    d.tasks[i].plannedDateKey = tomorrowKey
                    if freeSlots > 0 {
                        d.tasks[i].isDailyFocus = true
                        freeSlots -= 1
                    } else {
                        // Preserve tomorrow's already-pinned core tasks; deferred extras stay planned for tomorrow.
                        d.tasks[i].isDailyFocus = false
                    }
                    d.tasks[i].updatedAt = date
                }
            }
        }
        guard saved else { return }
        if let closedCategory {
            nextCategory = closedCategory
            clearFocusState()
        }
        markShutdownCompletedToday()
        restEnd = nil
        isCurrentRestPowerNap = false
        restartTicker()
        isShutdownSheetPresented = false
        playChime()
        show("今日正式关机下班！天大的事明天再说，安心去放松和睡觉。", .success)
    }

    // MARK: Report card

    func makeReportSnapshot() -> ReportCardSnapshot {
        let days = heatmapDays
        let streakSummary = streak
        let rank = rankProgress
        let week = weeklyProgress
        return ReportCardSnapshot(
            date: now,
            todaySeconds: todayTotalSeconds,
            targetSeconds: dailyTargetSeconds,
            sessionCount: todaySessions.count,
            streak: streakSummary.currentStreak,
            longestStreak: streakSummary.longestStreak,
            totalActiveDays: streakSummary.totalActiveDays,
            totalHours: rank.totalHours,
            rankTitle: rank.currentRank.title,
            rankSubtitle: rank.currentRank.englishSubtitle,
            goal: todayGoal.trimmingCharacters(in: .whitespacesAndNewlines),
            log: todaySessions.map(\.notes).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.joined(separator: "\n"),
            quote: currentQuote,
            recentLevels: days.suffix(14).map(\.intensityLevel),
            isActive: isActive,
            researcherName: effectiveResearcherName,
            labName: trimmedLabName,
            researchFocus: trimmedResearchFocus,
            weeklySeconds: week.totalSeconds,
            weeklyTargetSeconds: week.targetSeconds,
            coreTasks: dailyFocusTasks.map { (title: $0.trimmedTitle, isCompleted: $0.isCompleted) }
        )
    }

    // MARK: Toast

    func show(_ text: String, _ kind: ToastMessage.Kind) {
        show(ToastMessage(text: text, kind: kind))
    }

    private func show(_ message: ToastMessage) {
        guard !isShutDown else { return }
        toast = message
        toastTask?.cancel()
        let id = message.id
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(message.kind == .error ? 4.5 : 2.8))
            guard !Task.isCancelled, let self, self.toast?.id == id else { return }
            self.toast = nil
        }
    }

    func dismissToast() {
        toastTask?.cancel()
        toast = nil
    }

    // MARK: Persistence

    /// Immediate atomic write.
    func persist() {
        pendingSaveTask?.cancel()
        pendingSaveTask = nil
        do {
            try save(data)
        } catch {
            show("保存失败：\(error.localizedDescription)", .error)
        }
    }

    /// Write-before-mutate settings change for toggles / pickers. Returns `false` if saving failed
    /// (in which case `data` is left untouched).
    @discardableResult
    func updateSettings(_ mutate: (inout LabSettings) -> Void) -> Bool {
        var candidate = data
        mutate(&candidate.settings)
        guard candidate.settings != data.settings else { return true }
        return saveSessionChange(candidate)
    }

    private func commit(_ candidate: LabStoreData) throws {
        try save(candidate)
        pendingSaveTask?.cancel()
        pendingSaveTask = nil
        if data.activeSession.map(RunningSessionIdentity.init) != candidate.activeSession.map(RunningSessionIdentity.init) {
            pendingSleepRecovery = nil
            awayMark = nil
        }
        if let stored = lastActive, stored.sessionID != candidate.activeSession?.id { clearLastActive() }
        data = candidate
        reconcileFocusState()
    }

    func saveSessionChange(_ candidate: LabStoreData) -> Bool {
        do {
            try commit(candidate)
            return true
        } catch {
            show("保存失败：\(error.localizedDescription)", .error)
            return false
        }
    }

    private func save(_ candidate: LabStoreData) throws {
        guard !writesBlocked else {
            throw LabStoreError.ioFailure("原始数据文件受保护。请先备份并移走该文件，然后重新启动 LabForge。")
        }
        try store.save(candidate)
        recordLocalSyncDiffIfNeeded(from: lastSyncedBaselineData, to: candidate)
    }

    /// Persists data + sync state merged from other devices atomically before reconciling live focus /
    /// rest / ticker / reminder / ICS state (never recorded as a local diff).
    func applySyncedData(_ merged: LabStoreData, mergedState: SyncState, saveState: Bool) throws {
        guard !writesBlocked else {
            throw LabStoreError.ioFailure("原始数据文件受保护，暂停同步写入。")
        }
        let previousData = data
        let previousState = syncState
        try store.save(merged)
        if saveState {
            do {
                try syncEngine.saveLocalSyncState(mergedState)
            } catch {
                // Roll back records.json so local data and sync state never drift apart.
                try? store.save(previousData)
                syncState = previousState
                throw error
            }
        }
        syncState = mergedState
        lastSyncedBaselineData = merged
        if previousData.activeSession.map(RunningSessionIdentity.init) != merged.activeSession.map(RunningSessionIdentity.init) {
            // The running session was started, replaced or ended on another device.
            pendingSleepRecovery = nil
            awayMark = nil
            focusCompletionPrompt = nil
            restEnd = nil
            isCurrentRestPowerNap = false
        } else if previousData.activeSession?.plannedCountdownEnd != merged.activeSession?.plannedCountdownEnd {
            focusCompletionPrompt = nil
        }
        if merged.activeSession != nil, restEnd != nil {
            restEnd = nil
            isCurrentRestPowerNap = false
        }
        if let stored = lastActive, stored.sessionID != merged.activeSession?.id { clearLastActive() }
        data = merged
        if merged.activeSession == nil {
            nextCategory = merged.sessions.max { $0.startTime < $1.startTime }?.category ?? nextCategory
        }
        reconcileFocusState()
        restartTicker()
        if previousData.settings.icsSubscriptions != merged.settings.icsSubscriptions {
            reloadICSSubscriptionsAfterRestore()
        }
        if SyncedSettingsSnapshot(from: previousData.settings) != SyncedSettingsSnapshot(from: merged.settings)
            || previousData.manualEvents != merged.manualEvents {
            syncShutdownReminder(showFeedback: false)
            updateIdleClock()
        }
    }

    /// `true` while text edits are waiting for the debounced write.
    var hasPendingDebouncedSave: Bool { pendingSaveTask != nil }

    /// `false` when the original `records.json` is protected and nothing may be written.
    var canWriteRecords: Bool { !writesBlocked }

    /// Coalesces rapid text edits into one write shortly after typing pauses.
    func scheduleSave() {
        pendingSaveTask?.cancel()
        pendingSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            self.pendingSaveTask = nil
            self.persist()
        }
    }

    private static func backUpDamagedFile(at url: URL) -> URL? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let stamp = UUID().uuidString
        let backup = url.deletingLastPathComponent().appendingPathComponent("records.damaged-\(stamp).json")
        do {
            try FileManager.default.moveItem(at: url, to: backup)
            return backup
        } catch {
            return nil
        }
    }

    // MARK: Planning mutation hooks (used by LabForgeViewModel+Planning.swift)

    /// Write-before-mutate change of planning data. Returns `false` if saving failed.
    @discardableResult
    func commitPlanning(_ mutate: (inout LabStoreData) -> Void) -> Bool {
        var candidate = data
        mutate(&candidate)
        candidate = LabPersistenceStore.enforceDailyFocusCap(candidate)
        guard candidate != data else { return true }
        return saveSessionChange(candidate)
    }

    /// Saves a planning mutation and returns an error string on failure (without overwriting inline UI errors).
    func commitPlanningResult(_ mutate: (inout LabStoreData) -> Void) -> String? {
        var candidate = data
        mutate(&candidate)
        candidate = LabPersistenceStore.enforceDailyFocusCap(candidate)
        guard candidate != data else { return nil }
        do {
            try commit(candidate)
            return nil
        } catch {
            return "保存失败：\(error.localizedDescription)"
        }
    }

    /// In-place change for text editing, written after typing pauses.
    func mutatePlanningDebounced(_ mutate: (inout LabStoreData) -> Void) {
        var candidate = data
        mutate(&candidate)
        guard candidate != data else { return }
        data = candidate
        scheduleSave()
    }

    func celebrate(_ kind: CelebrationKind) {
        celebration = CelebrationTrigger(kind: kind)
    }

    static let defaultOpenEndedKey = "LabForge.defaultFocusOpenEnded"
    static let dismissedWakeKey = "LabForge.dismissedWakePromptDayKey"
    static let dismissedFirstStepKey = "LabForge.dismissedFirstStepDateKey"
    static let completedShutdownKey = "LabForge.completedShutdownDateKey"

    func dismissGentleWakePrompt() {
        dismissedWakePromptDayKey = todayKey
        UserDefaults.standard.set(todayKey, forKey: Self.dismissedWakeKey)
    }

    func dismissFirstStepCard() {
        guard let key = latestTomorrowFirstStep?.dateKey else { return }
        dismissedFirstStepDateKey = key
        UserDefaults.standard.set(key, forKey: Self.dismissedFirstStepKey)
    }

    /// "自由" or a countdown; stored as `defaultFocusMinutes` + a UI-level open-ended flag.
    var defaultFocusModeSetting: FocusTimerMode {
        get { defaultFocusOpenEnded ? .openEnded : data.settings.defaultFocusMode }
        set {
            if let minutes = newValue.minutes {
                guard updateSettings({ $0.defaultFocusMinutes = minutes }) else { return }
                defaultFocusOpenEnded = false
            } else {
                defaultFocusOpenEnded = true
            }
            UserDefaults.standard.set(defaultFocusOpenEnded, forKey: Self.defaultOpenEndedKey)
            if !isActive { selectedTimerMode = newValue.normalized }
        }
    }

    // MARK: Formatting helpers

    static func timeString(_ date: Date) -> String {
        date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
    }

    static func chineseDate(_ date: Date, weekday: Bool = true) -> String {
        var style = Date.FormatStyle(locale: Locale(identifier: "zh_CN")).year().month(.defaultDigits).day()
        if weekday { style = style.weekday(.wide) }
        return date.formatted(style)
    }

    static func shortDate(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(locale: Locale(identifier: "zh_CN")).month(.defaultDigits).day())
    }
}

// MARK: - Auto macOS Focus (private service plumbing; UI-facing wrappers live in +SystemFocus.swift)

extension LabForgeViewModel {
    static let systemFocusActivatedKey = "LabForge.systemFocusActivatedByApp"
    static let systemFocusClaimedOffKey = "LabForge.systemFocusClaimedOffShortcut"
    static let systemFocusPendingCleanupOffKey = "LabForge.systemFocusPendingCleanupOff"

    /// LabForge has turned Focus on, or has an ON request in flight.
    private var hasSystemFocusClaim: Bool { isSystemFocusActiveByLabForge || systemFocusRequestedOn }

    private func persistSystemFocusClaim(active: Bool, offShortcut: String?) {
        let defaults = UserDefaults.standard
        defaults.set(active, forKey: Self.systemFocusActivatedKey)
        claimedFocusOffShortcutName = offShortcut
        if let offShortcut, !offShortcut.isEmpty {
            defaults.set(offShortcut, forKey: Self.systemFocusClaimedOffKey)
        } else {
            defaults.removeObject(forKey: Self.systemFocusClaimedOffKey)
        }
    }

    private func setPendingSystemFocusCleanup(_ offShortcut: String?) {
        let trimmed = offShortcut?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = (trimmed?.isEmpty == false) ? trimmed : nil
        pendingSystemFocusCleanupOffShortcut = normalized
        let defaults = UserDefaults.standard
        if let normalized {
            defaults.set(normalized, forKey: Self.systemFocusPendingCleanupOffKey)
        } else {
            defaults.removeObject(forKey: Self.systemFocusPendingCleanupOffKey)
        }
    }

    func clearSystemFocusLastError() {
        systemFocusLastError = nil
    }

    /// Persists the toggle and applies it right away (turning Focus off when disabled mid-session).
    func applyAutoSystemFocusEnabled(_ enabled: Bool) {
        guard enabled != data.settings.autoSystemFocusEnabled,
              updateSettings({ $0.autoSystemFocusEnabled = enabled }) else { return }
        systemFocusLastError = nil
        if enabled {
            refreshInstalledShortcuts()
            if isActive { activateSystemFocusIfEnabled() }
            show("已开启：开始专注时自动打开系统勿扰，收工自动恢复。", .info)
        } else if hasSystemFocusClaim {
            deactivateSystemFocusIfNeeded(force: true)
        }
    }

    func applyFocusShortcutName(_ name: String, kind: SystemFocusService.ShortcutKind) {
        let changed: Bool
        switch kind {
        case .turnOn:
            guard name != data.settings.focusOnShortcutName else { return }
            changed = updateSettings { $0.focusOnShortcutName = name }
        case .turnOff:
            guard name != data.settings.focusOffShortcutName else { return }
            changed = updateSettings { $0.focusOffShortcutName = name }
        }
        if changed { systemFocusLastError = nil }
    }

    func refreshInstalledShortcuts() {
        guard !isShutDown, shortcutsRefreshTask == nil else { return }
        isRefreshingShortcuts = true
        let service = systemFocusService
        shortcutsRefreshTask = Task { [weak self] in
            let result = await service.fetchInstalledShortcuts()
            guard let self, !Task.isCancelled else { return }
            self.shortcutsRefreshTask = nil
            self.isRefreshingShortcuts = false
            self.hasLoadedShortcuts = true
            switch result {
            case let .success(names):
                self.installedShortcuts = names
                if self.systemFocusLastError != nil, self.isSystemFocusReady, self.pendingSystemFocusCleanupOffShortcut == nil {
                    self.systemFocusLastError = nil
                }
            case let .failure(error):
                self.systemFocusLastError = error.localizedDescription
            }
        }
    }

    func installSystemFocusShortcut(_ kind: SystemFocusService.ShortcutKind) {
        guard !isShutDown, isInstallingFocusShortcut == nil else { return }
        let name = kind == .turnOn ? data.settings.focusOnShortcutName : data.settings.focusOffShortcutName
        isInstallingFocusShortcut = kind
        let service = systemFocusService
        shortcutsInstallTask = Task { [weak self] in
            let result = await service.installShortcut(kind: kind, named: name)
            guard let self, !Task.isCancelled else { return }
            self.shortcutsInstallTask = nil
            self.isInstallingFocusShortcut = nil
            switch result {
            case .success:
                self.systemFocusLastError = nil
                self.show("已在「快捷指令」打开，点一下「添加快捷指令」后切回 LabForge 即自动识别。", .info)
            case let .failure(error):
                self.systemFocusLastError = error.localizedDescription
                self.show(error.localizedDescription, .error)
            }
        }
    }

    /// Runs the configured ON / OFF shortcut through the SAME serialized queue as automatic transitions,
    /// so testing can never interleave out of order with session start / stop.
    func testSystemFocusShortcut(_ kind: SystemFocusService.ShortcutKind) {
        guard !isShutDown, isTestingFocusShortcut == nil else { return }
        let name = kind == .turnOn ? data.settings.focusOnShortcutName : data.settings.focusOffShortcutName
        let wasActiveAtStart = isActive
        let wasAutoEnabledAtStart = data.settings.autoSystemFocusEnabled
        let offAtStart = data.settings.focusOffShortcutName
        isTestingFocusShortcut = kind
        systemFocusService.runSerializedTest(on: kind == .turnOn, shortcutName: name) { [weak self] result, hasPendingAuto in
            guard let self, !self.isShutDown else { return }
            self.isTestingFocusShortcut = nil
            switch result {
            case .success:
                self.systemFocusLastError = nil
                if kind == .turnOff {
                    self.systemFocusRequestedOn = false
                    self.isSystemFocusActiveByLabForge = false
                    self.persistSystemFocusClaim(active: false, offShortcut: nil)
                    self.setPendingSystemFocusCleanup(nil)
                    self.show("测试成功：勿扰已关闭。", .success)
                } else if hasPendingAuto {
                    // An automatic session transition was queued while testing ON and will run immediately next.
                    self.show("测试成功：勿扰指令可正常运行（正在同步当前专注状态）。", .success)
                } else if self.isActive && self.data.settings.autoSystemFocusEnabled {
                    self.systemFocusRequestedOn = true
                    self.isSystemFocusActiveByLabForge = true
                    self.persistSystemFocusClaim(active: true, offShortcut: self.data.settings.focusOffShortcutName)
                    self.setPendingSystemFocusCleanup(nil)
                    self.show("测试成功：勿扰已开启，本次收工时会自动关闭。", .success)
                } else if (wasActiveAtStart && !self.isActive) || (wasAutoEnabledAtStart && !self.data.settings.autoSystemFocusEnabled) {
                    // Session ended or auto Focus was disabled while the manual ON test was running — restore off.
                    self.deactivateSystemFocusIfNeeded(force: true, overrideOffShortcut: offAtStart)
                    self.show("测试成功；由于专注已结束或自动开关已关闭，正在自动恢复勿扰。", .info)
                } else {
                    self.show("测试成功：勿扰已开启。可再测试「关闭」指令恢复。", .success)
                }
            case let .failure(error):
                self.systemFocusLastError = error.localizedDescription
                self.show(error.localizedDescription, .error)
                if case .shortcutNotInstalled = error { self.refreshInstalledShortcuts() }
            }
        }
    }

    func retryPendingSystemFocusCleanup() {
        guard let pending = pendingSystemFocusCleanupOffShortcut else { return }
        systemFocusLastError = nil
        deactivateSystemFocusIfNeeded(force: true, overrideOffShortcut: pending)
    }

    func dismissPendingSystemFocusCleanup() {
        setPendingSystemFocusCleanup(nil)
        systemFocusLastError = nil
    }

    func openShortcutsApp() {
        systemFocusService.openShortcutsApp()
    }

    func activateSystemFocusIfEnabled() {
        guard !isShutDown, data.settings.autoSystemFocusEnabled, SystemFocusService.isAvailable, isActive else { return }
        let onName = data.settings.focusOnShortcutName
        let offName = data.settings.focusOffShortcutName
        let hadPriorClaim = hasSystemFocusClaim
        systemFocusRequestedOn = true
        // When Focus is NOT yet claimed, persist the claim up front so a quit mid-ON can restore it on relaunch.
        // When a claim already exists (e.g. switching sessions in place), keep the proven `claimedFocusOffShortcutName`
        // persisted until the new pair succeeds so a rejected replacement never strands Focus on.
        if !hadPriorClaim {
            persistSystemFocusClaim(active: true, offShortcut: offName)
        }
        systemFocusService.requestState(on: true, shortcutName: onName, companionOffShortcutName: offName) { [weak self] on, result, isLatest in
            self?.handleSystemFocusResult(on: on, offShortcutUsed: offName, result: result, isLatest: isLatest)
        }
    }

    /// Turns Focus off if LabForge turned it on (or when retrying a pending cleanup).
    /// Always uses the exact OFF shortcut paired when Focus was activated so settings edits or backup
    /// overwrites cannot strand Do Not Disturb on.
    func deactivateSystemFocusIfNeeded(force: Bool = false, overrideOffShortcut: String? = nil) {
        guard !isShutDown, force || hasSystemFocusClaim else { return }
        let offName = overrideOffShortcut ?? claimedFocusOffShortcutName ?? data.settings.focusOffShortcutName
        guard SystemFocusService.isAvailable else {
            systemFocusRequestedOn = false
            isSystemFocusActiveByLabForge = false
            persistSystemFocusClaim(active: false, offShortcut: nil)
            setPendingSystemFocusCleanup(offName)
            return
        }
        systemFocusRequestedOn = false
        isSystemFocusActiveByLabForge = false
        // Keep the persisted claim in UserDefaults until OFF actually succeeds (if the app quits mid-OFF,
        // next launch will still restore notifications cleanly).
        persistSystemFocusClaim(active: true, offShortcut: offName)
        systemFocusService.requestState(on: false, shortcutName: offName) { [weak self] on, result, isLatest in
            self?.handleSystemFocusResult(on: on, offShortcutUsed: offName, result: result, isLatest: isLatest)
        }
    }

    private func handleSystemFocusResult(on: Bool, offShortcutUsed: String,
                                         result: Result<Void, SystemFocusService.SystemFocusError>,
                                         isLatest: Bool) {
        guard !isShutDown else { return }
        // Even if a newer automatic request is queued behind this one, record real Focus activation /
        // deactivation so a subsequent rejected replacement ON can never forget that Focus is already ON.
        if !isLatest {
            switch (on, result) {
            case (true, .success):
                isSystemFocusActiveByLabForge = true
                persistSystemFocusClaim(active: true, offShortcut: offShortcutUsed)
            case (false, .success):
                isSystemFocusActiveByLabForge = false
                persistSystemFocusClaim(active: false, offShortcut: nil)
            default:
                break
            }
            return
        }
        switch (on, result) {
        case (true, .success):
            isSystemFocusActiveByLabForge = true
            persistSystemFocusClaim(active: true, offShortcut: offShortcutUsed)
            setPendingSystemFocusCleanup(nil)
            if systemFocusLastError != nil { systemFocusLastError = nil }
        case (false, .success):
            systemFocusRequestedOn = false
            isSystemFocusActiveByLabForge = false
            persistSystemFocusClaim(active: false, offShortcut: nil)
            setPendingSystemFocusCleanup(nil)
            if systemFocusLastError != nil { systemFocusLastError = nil }
        case let (true, .failure(error)):
            if isSystemFocusActiveByLabForge && isActive {
                // Focus was already ON from the prior session; retain its verified OFF shortcut so ending
                // the current session still cleanly restores notifications.
                systemFocusRequestedOn = true
                persistSystemFocusClaim(active: true, offShortcut: claimedFocusOffShortcutName)
            } else if isSystemFocusActiveByLabForge && !isActive {
                // Focus was turned on earlier, session is now idle: clean it up with the verified OFF shortcut.
                deactivateSystemFocusIfNeeded(force: true)
            } else {
                systemFocusRequestedOn = false
                isSystemFocusActiveByLabForge = false
                persistSystemFocusClaim(active: false, offShortcut: nil)
            }
            systemFocusLastError = error.localizedDescription
            show("未能开启系统勿扰：\(error.localizedDescription)", .error)
            switch error {
            case .shortcutNotInstalled, .companionOffShortcutMissing:
                refreshInstalledShortcuts()
            default:
                break
            }
        case let (false, .failure(error)):
            // Clear the active session claim so subsequent commits do not spam retries,
            // while persisting `pendingSystemFocusCleanupOffShortcut` so Settings offers a 1-click retry.
            systemFocusRequestedOn = false
            isSystemFocusActiveByLabForge = false
            persistSystemFocusClaim(active: false, offShortcut: nil)
            setPendingSystemFocusCleanup(offShortcutUsed)
            systemFocusLastError = error.localizedDescription
            show("未能自动关闭系统专注模式：\(error.localizedDescription)，请在控制中心关闭或到设置中重试", .error)
            if case .shortcutNotInstalled = error { refreshInstalledShortcuts() }
        }
    }
}
