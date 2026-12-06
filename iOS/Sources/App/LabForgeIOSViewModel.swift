import EventKit
import Foundation
import LabForgeCore
import Observation
import SwiftUI
import UIKit

// MARK: - Supporting UI types

enum IOSTab: String, CaseIterable, Identifiable {
    case today, plan, insights, history, settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .today: return "今日"
        case .plan: return "计划"
        case .insights: return "洞察"
        case .history: return "历史"
        case .settings: return "设置"
        }
    }

    var symbol: String {
        switch self {
        case .today: return "sun.max"
        case .plan: return "square.grid.2x2"
        case .insights: return "chart.bar.xaxis"
        case .history: return "clock.arrow.circlepath"
        case .settings: return "gearshape"
        }
    }
}

/// Identity of a running session (a restarted or replaced session never inherits old prompts).
struct IOSRunningSessionIdentity: Equatable, Sendable {
    let id: UUID
    let start: Date

    init(_ session: LabSession) {
        id = session.id
        start = session.startTime
    }
}

/// A running session looks forgotten (across midnight or past the continuous-session cap).
/// `sleepStart` is the suggested end.
struct IOSSleepRecoveryPrompt: Identifiable, Equatable {
    let id = UUID()
    let sleepStart: Date
    let session: IOSRunningSessionIdentity
    let awaySeconds: TimeInterval
    let reason: RunawaySessionGuard.RecoveryReason
}

/// Shown after the runaway guard quietly closed a forgotten session.
struct IOSAutoClosedNotice: Identifiable, Equatable {
    let id = UUID()
    let sessionID: UUID
    let startTime: Date
    let endTime: Date
    let reason: RunawaySessionGuard.AutoCloseReason
}

/// A countdown reached its planned length. The session keeps running (overtime) until the user acts.
struct IOSFocusCompletionPrompt: Identifiable, Equatable {
    let id = UUID()
    let plannedMinutes: Int
    let taskID: UUID?
    let taskTitle: String?
    let substepID: UUID?
    let substepTitle: String?
    let reachedAt: Date
}

/// Request for `IOSHistoryView` to open the session editor. A non-nil `suggestedEnd` means the session is
/// still running and is only closed if the user confirms (`closeAndUpdateSession`).
struct IOSPendingSessionEdit: Equatable {
    let sessionID: UUID
    let suggestedEnd: Date?
}

enum IOSSessionEditError: LocalizedError, Equatable {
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

// MARK: - View model

/// Main-actor state coordinator for the iOS app: persistence (single write funnel `saveLocal`),
/// LabForgeCore engines, the wall-clock ticker, scene-phase lifecycle, local completion alerts,
/// haptics, settings, backups and transient UI feedback.
@MainActor
@Observable
final class LabForgeIOSViewModel {

    // MARK: Observed state

    private(set) var data: LabStoreData
    /// Refreshed every second while a session or break runs (foreground only), and on activation / day change.
    private(set) var now = Date()
    var selectedTab: IOSTab = .today
    var isReportSheetPresented = false
    var isShutdownSheetPresented = false
    var isSparkCapturePresented = false
    private(set) var currentQuote: ResearchQuote
    private(set) var toast: IOSToastMessage?
    private(set) var celebration: IOSCelebrationTrigger?
    private(set) var notificationStatus: IOSNotificationService.Status = .notDetermined

    /// Mode the next one-click start uses.
    var selectedTimerMode: FocusTimerMode = .fifteen
    /// Wall-clock end of the running countdown; `nil` when open-ended or once reached (overtime).
    private(set) var activeCountdownEnd: Date?
    private(set) var activePlannedMinutes: Int?
    private(set) var activeFocusTaskID: UUID?
    private(set) var activeFocusSubstepID: UUID?
    private(set) var focusCompletionPrompt: IOSFocusCompletionPrompt?
    /// Break end (never recorded as a session).
    private(set) var restEnd: Date?
    private(set) var isCurrentRestPowerNap = false
    private(set) var pendingSleepRecovery: IOSSleepRecoveryPrompt?
    private(set) var autoClosedNotice: IOSAutoClosedNotice?
    /// Set by heatmap tap-to-backfill; consumed by `IOSHistoryView`.
    private(set) var pendingBackfillDate: Date?
    private(set) var pendingSessionEdit: IOSPendingSessionEdit?
    /// Mutated only by `+PlanningAndCalendar` (mirrored to `UserDefaults`).
    var dismissedWakePromptDayKey: String?
    var dismissedFirstStepDateKey: String?
    var completedShutdownDateKey: String?
    /// "暂时展开其他事项" while the single-task wall is on (reset on each new focus).
    var isWallModeTemporarilyExpanded = false
    /// UI-level preference: start "自由" (open-ended) by default.
    private(set) var defaultFocusOpenEnded = false
    /// Device-local (UserDefaults), never synced.
    private(set) var hapticsEnabled = true

    // MARK: Shared-folder sync (mutated only by `+Sync`)

    var isSyncEnabled = false
    /// e.g. "iCloud 云盘 › LabForge".
    var syncFolderName = ""
    var syncStatus: IOSFolderSyncStatus = .disabled
    var syncPeers: [SyncPeerInfo] = []
    var lastSyncedAt: Date?
    var syncPendingDownloads = 0
    var syncSkippedCorruptFiles = 0
    var syncLastError: String?
    var localDeviceName = ""

    // MARK: Hard schedule (mutated only by `+PlanningAndCalendar`)

    var calendarAccessStatus: IOSCalendarSyncService.AccessStatus = .notDetermined
    var systemCalendars: [IOSCalendarSyncService.SystemCalendarInfo] = []
    /// Apple Calendar events from today through the next 7 days (never persisted).
    var systemEvents: [HardEvent] = []
    /// Last parsed feed per ICS subscription (mirrors `ics-cache.json`, never in `records.json`).
    var icsCachedFeeds: [UUID: IOSICSSubscriptionService.CachedSubscriptionFeed] = [:]
    var icsSyncStates: [UUID: IOSICSSyncState] = [:]

    // MARK: Non-observed internals

    @ObservationIgnored let store: LabPersistenceStore
    @ObservationIgnored let notificationService = IOSNotificationService()
    @ObservationIgnored let feedbackService = IOSHapticsAndSoundService()
    @ObservationIgnored let calendarService = IOSCalendarSyncService()
    @ObservationIgnored let icsService = IOSICSSubscriptionService()
    @ObservationIgnored let syncFolderService = IOSSyncFolderService()
    @ObservationIgnored let syncEngine: SharedFolderSyncEngine
    /// Local sync bookkeeping (`sync-state.json`). Mutated only by `+Sync`.
    @ObservationIgnored var syncState = SyncState()
    /// Last `LabStoreData` written to `records.json`; every local write records its diff against it.
    @ObservationIgnored var lastSyncedBaselineData = LabStoreData()
    /// Bumped on every local write so an in-flight sync can tell it raced with an edit.
    @ObservationIgnored var localEditGeneration: UInt64 = 0
    /// `localEditGeneration` included in the last successful sync round.
    @ObservationIgnored var syncedEditGeneration: UInt64 = 0
    /// Bumped whenever sync is configured, switched, disconnected, or cancelled on background expiration,
    /// so an in-flight round from an older configuration can never commit or publish.
    @ObservationIgnored var syncConfigGeneration: UInt64 = 0
    @ObservationIgnored var syncTask: Task<Void, Never>?
    @ObservationIgnored var debouncedSyncTask: Task<Void, Never>?
    @ObservationIgnored var needsFollowUpSync = false
    @ObservationIgnored var backgroundSyncTaskID: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored var icsSyncTasks: [UUID: Task<Void, Never>] = [:]
    /// Last ICS fetch attempt per subscription (failure back-off).
    @ObservationIgnored var icsLastAttemptAt: [UUID: Date] = [:]
    @ObservationIgnored var icsPeriodicRefreshTask: Task<Void, Never>?
    @ObservationIgnored var calendarRequestTask: Task<Void, Never>?
    /// `false` between `.background` and the next `.active` (no tickers, presenters or periodic work).
    @ObservationIgnored private(set) var isSceneActive = true

    /// Session the countdown / focus-task state belongs to.
    @ObservationIgnored private var focusSessionID: UUID?
    /// When the app went to the background during the running session (persisted across app kills).
    @ObservationIgnored private var awayMark: (sessionID: UUID, date: Date)?
    @ObservationIgnored private var lastGuardEvaluation: Date?
    /// The user chose "保留全部计时" for this session's overnight / cap prompt on this day.
    @ObservationIgnored private var dismissedOvernightOrCapKey: (sessionID: UUID, dayKey: String)?
    @ObservationIgnored private var nextCategory: SessionCategory = .default
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    @ObservationIgnored private var idleClockTask: Task<Void, Never>?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var pendingSaveTask: Task<Void, Never>?
    @ObservationIgnored private var reminderTask: Task<Void, Never>?
    @ObservationIgnored private var shutdownReminderTask: Task<Void, Never>?
    @ObservationIgnored private var notificationStatusTask: Task<Void, Never>?
    /// Serializes scheduling / cancelling of the focus & rest completion alerts.
    @ObservationIgnored private var completionAlertTask: Task<Void, Never>?
    @ObservationIgnored private var observerTokens: [NSObjectProtocol] = []
    @ObservationIgnored private var lastDayKey: String
    @ObservationIgnored private var writesBlocked = false

    var calendar: Calendar { .current }

    // MARK: Lifecycle

    init(store: LabPersistenceStore = LabPersistenceStore()) {
        self.store = store
        self.syncEngine = SharedFolderSyncEngine(persistenceStore: store)
        var startupMessage: IOSToastMessage?
        let loaded: LabStoreData
        do {
            loaded = try store.load()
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
            loaded = LabStoreData()
            startupMessage = IOSToastMessage(
                text: "数据文件无法读取（\(error.localizedDescription)）\(backup.map { "，已备份为 \($0.lastPathComponent)" } ?? "，已暂停写入以保留原文件")",
                kind: .error)
        }
        self.data = loaded
        let start = Date()
        self.now = start
        self.currentQuote = QuoteLibrary.dailyQuote(for: start)
        self.lastDayKey = CalendarDayHelper.dateKey(for: start)
        self.nextCategory = loaded.sessions.max { $0.startTime < $1.startTime }?.category ?? .default
        let defaults = UserDefaults.standard
        let openEnded = defaults.bool(forKey: Self.defaultOpenEndedKey)
        self.defaultFocusOpenEnded = openEnded
        self.selectedTimerMode = openEnded ? .openEnded : loaded.settings.defaultFocusMode
        self.hapticsEnabled = defaults.object(forKey: Self.hapticsKey) as? Bool ?? true
        self.dismissedWakePromptDayKey = defaults.string(forKey: Self.dismissedWakeKey)
        self.dismissedFirstStepDateKey = defaults.string(forKey: Self.dismissedFirstStepKey)
        self.completedShutdownDateKey = defaults.string(forKey: Self.completedShutdownKey)
        self.awayMark = Self.loadAwayMark(defaults, activeSessionID: loaded.activeSession?.id)
        self.syncState = syncEngine.loadLocalSyncState()
        self.lastSyncedBaselineData = loaded

        applyFeedbackPreferences()
        installObservers()
        reconcileFocusState()
        // Evaluates a session left running before the app was killed against the persisted away mark.
        evaluateTimers(forceGuard: true)
        clearAwayMark()
        loadICSSubscriptionCache(storeLoadedCleanly: startupMessage == nil && !writesBlocked)
        updateTicker()
        refreshNotificationStatus()
        if !writesBlocked {
            syncReminder(showFeedback: false)
            syncShutdownReminder(showFeedback: false)
        }
        refreshCalendarSync()
        if let startupMessage { show(startupMessage) }
        configureFolderSyncAtLaunch()
    }

    // MARK: Scene phase

    /// Required by `LabForgeIOSApp`.
    func handleScenePhaseChange(_ phase: ScenePhase) {
        switch phase {
        case .active: sceneDidBecomeActive()
        case .inactive: flushPendingSave()
        case .background: sceneDidEnterBackground()
        @unknown default: break
        }
    }

    private func sceneDidBecomeActive() {
        isSceneActive = true
        refreshNow()
        tickTask?.cancel()
        tickTask = nil
        // The away mark (set when backgrounded) is evaluated once, then forgotten: the user is back.
        evaluateTimers(forceGuard: true)
        clearAwayMark()
        updateTicker()
        resumeFolderSyncAfterActivation()
        refreshNotificationStatus()
        refreshCalendarSync()
        reparseCachedICSFeedsIfNeeded()
        syncAllICSSubscriptions(userInitiated: false, onlyIfStale: true)
        updateICSPeriodicRefresh()
    }

    private func sceneDidEnterBackground() {
        flushPendingSave()
        isSceneActive = false
        stopClocks()
        icsPeriodicRefreshTask?.cancel()
        icsPeriodicRefreshTask = nil
        markAway()
        suspendFolderSyncForBackground()
    }

    /// Writes debounced text edits right away.
    func flushPendingSave() {
        guard pendingSaveTask != nil else { return }
        pendingSaveTask?.cancel()
        pendingSaveTask = nil
        persist()
    }

    private func installObservers() {
        let center = NotificationCenter.default
        let timeChanged: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isSceneActive else { return }
                self.restartTicker()
                self.refreshCalendarSync()
                self.reparseCachedICSFeedsIfNeeded()
            }
        }
        for name in [UIApplication.significantTimeChangeNotification, .NSSystemTimeZoneDidChange, .NSCalendarDayChanged] {
            observerTokens.append(center.addObserver(forName: name, object: nil, queue: .main, using: timeChanged))
        }
        observerTokens.append(center.addObserver(forName: .EKEventStoreChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isSceneActive else { return }
                self.refreshCalendarSync()
            }
        })
    }

    // MARK: Ticker

    /// 1-second wall-clock ticker while a session or break runs and the scene is active; otherwise a
    /// low-power minute tick when shutdown time or today's hard events need freshness. Also re-syncs the
    /// scheduled completion alerts, so every focus / rest transition keeps lock-screen alerts accurate.
    func updateTicker() {
        syncCompletionAlerts()
        guard isSceneActive else {
            stopClocks()
            return
        }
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

    private var needsIdleClock: Bool {
        isSceneActive && data.activeSession == nil && restEnd == nil
            && ((data.settings.shutdownEnabled && !isShutdownCompletedToday) || !todayHardEvents.isEmpty)
    }

    func updateIdleClock() {
        guard needsIdleClock else {
            idleClockTask?.cancel()
            idleClockTask = nil
            return
        }
        guard idleClockTask == nil else { return }
        idleClockTask = Task { [weak self] in
            while !Task.isCancelled {
                let rem = Date().timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 60)
                let wait = 60 - (rem >= 0 ? rem : rem + 60)
                try? await Task.sleep(for: .milliseconds(max(250, Int((wait.isFinite && wait > 0 ? wait : 60) * 1000) + 50)))
                guard !Task.isCancelled, let self else { return }
                self.refreshNow()
                if !self.needsIdleClock {
                    self.idleClockTask = nil
                    return
                }
            }
        }
    }

    private func stopClocks() {
        tickTask?.cancel()
        tickTask = nil
        idleClockTask?.cancel()
        idleClockTask = nil
    }

    func restartTicker() {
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

    /// Wall-clock checks for the runaway guard, countdown completion and break end (suspension-safe).
    private func evaluateTimers(forceGuard: Bool = false) {
        let date = Date()
        if isActive {
            let countdownReached = activeCountdownEnd.map { date >= $0 } ?? false
            let due = lastGuardEvaluation.map { date.timeIntervalSince($0) >= Self.guardInterval || $0 > date } ?? true
            if forceGuard || countdownReached || due { evaluateRunawayGuard(at: date) }
        }
        if isActive, let end = activeCountdownEnd, date >= end, focusCompletionPrompt == nil {
            if let recovery = pendingSleepRecovery, recovery.sleepStart < end {
                // Defer completion until the user decides whether to keep the time away.
            } else {
                completeCountdown(reachedAt: end, at: date)
            }
        }
        if let restEnd, date >= restEnd {
            let wasNap = isCurrentRestPowerNap
            self.restEnd = nil
            isCurrentRestPowerNap = false
            // The lock-screen alert already fired if this ended while suspended.
            if date.timeIntervalSince(restEnd) < 5 { play(.chime) }
            show(wasNap ? "20 分钟午睡结束，大脑已重启。喝口水伸个懒腰，准备好了再开下一轮。"
                        : "休息结束。准备好了就再来 15 分钟，不急。", .info)
            restartTicker()
        }
    }

    private func completeCountdown(reachedAt end: Date, at date: Date) {
        let minutes = activePlannedMinutes ?? max(1, Int((end.timeIntervalSince(activeSession?.startTime ?? end) / 60).rounded()))
        let task = activeFocusTaskID.flatMap { id in data.tasks.first { $0.id == id } }
        let substep = activeFocusSubstepID.flatMap { id in task?.substeps.first { $0.id == id } }
        activeCountdownEnd = nil
        // `plannedCountdownEnd` stays on disk while the prompt waits, so the guard's 15-minute grace
        // window survives an app kill. It is cleared by `continueAfterCountdown()` or when the session closes.
        focusCompletionPrompt = IOSFocusCompletionPrompt(plannedMinutes: minutes, taskID: task?.id,
                                                         taskTitle: task?.trimmedTitle, substepID: substep?.id,
                                                         substepTitle: substep?.title, reachedAt: end)
        if date.timeIntervalSince(end) < 5 { play(.chime) }
        syncCompletionAlerts()
    }

    /// Recomputes `now` (and the daily quote / day-scoped feeds when the calendar day rolls over).
    func refreshNow() {
        let date = Date()
        now = date
        let key = CalendarDayHelper.dateKey(for: date, calendar: calendar)
        guard key != lastDayKey else { return }
        lastDayKey = key
        currentQuote = QuoteLibrary.dailyQuote(for: date, calendar: calendar)
        refreshCalendarSync()
        reparseCachedICSFeedsIfNeeded()
        syncAllICSSubscriptions(userInitiated: false, onlyIfStale: true)
    }

    // MARK: Completion alerts (lock-screen notifications)

    /// Replaces / cancels the scheduled focus and rest completion notifications so they always match the
    /// current state. Runs serially; each round reads the newest state after the previous round finished.
    func syncCompletionAlerts() {
        let previous = completionAlertTask
        completionAlertTask = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            let service = self.notificationService
            if self.isActive, let end = self.activeCountdownEnd, end > Date() {
                let wasUndetermined = self.notificationStatus == .notDetermined
                let allowed = await service.ensureAuthorization()
                if wasUndetermined { self.refreshNotificationStatus() }
                // A newer round (queued behind this one) applies any state that changed meanwhile.
                if allowed, self.isActive, self.activeCountdownEnd == end {
                    await service.scheduleFocusCompletion(
                        at: end, minutes: self.activePlannedMinutes ?? Int((end.timeIntervalSince(self.activeSession?.startTime ?? end) / 60).rounded()),
                        taskTitle: self.activeFocusTask?.trimmedTitle)
                }
            } else {
                service.cancelFocusCompletion()
            }
            if let rest = self.restEnd, rest > Date() {
                await service.scheduleRestCompletion(at: rest, isPowerNap: self.isCurrentRestPowerNap)
            } else {
                service.cancelRestCompletion()
            }
        }
    }

    // MARK: Derived — sessions & time

    var activeSession: LabSession? { data.activeSession }
    var isActive: Bool { data.activeSession != nil }
    var todayKey: String { CalendarDayHelper.dateKey(for: now, calendar: calendar) }

    /// Elapsed seconds of the running session, from wall-clock time (sleep- and suspension-safe).
    var activeElapsedSeconds: TimeInterval {
        _ = now // observation dependency: re-evaluated on each tick
        guard let active = data.activeSession else { return 0 }
        return max(0, Date().timeIntervalSince(active.startTime))
    }

    /// Seconds left in the running countdown, or `nil` when not counting down.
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
    var badges: [AchievementBadge] {
        BadgeEngine.evaluate(sessions: data.sessions, dailyGoals: data.dailyGoals, now: now, calendar: calendar)
    }
    var heatmapDays: [HeatmapDay] {
        HeatmapBuilder.build365Days(sessions: data.sessions, dailyGoals: data.dailyGoals, now: now, calendar: calendar,
                                    dailyTargetSeconds: dailyTargetSeconds)
    }
    var dailySummaries: [DailySummary] {
        CalendarDayHelper.dailySummaries(sessions: data.sessions, dailyGoals: data.dailyGoals, now: now, calendar: calendar)
    }

    var dailyTargetSeconds: TimeInterval { data.settings.dailyTargetSeconds }
    var dailyTargetProgress: Double {
        guard dailyTargetSeconds > 0 else { return 0 }
        return min(todayTotalSeconds / dailyTargetSeconds, 1)
    }

    // MARK: Derived — weekly target & insights

    /// Monday-first weeks, matching Chinese academic convention.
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

    /// Four `0...1` block fills of today's focus against the daily target.
    var peakBlockFractions: [Double] {
        TaskPlanningEngine.peakBlockFillFractions(todaySeconds: todayTotalSeconds, dailyTargetSeconds: dailyTargetSeconds)
    }

    var hasEarnedGuiltFreePlay: Bool {
        TaskPlanningEngine.hasEarnedGuiltFreePlay(todaySeconds: todayTotalSeconds, dailyTargetSeconds: dailyTargetSeconds,
                                                  dailyFocusTasks: dailyFocusTasks)
    }

    /// "巅峰 4 小时" for the default 4h target, otherwise e.g. "每日目标 6.0h".
    var peakTargetLabel: String {
        abs(dailyTargetSeconds - 4 * 3600) < 1 ? "巅峰 4 小时" : "每日目标 \(DurationFormatter.shortHours(dailyTargetSeconds))"
    }

    // MARK: Copy

    /// Warm editorial status line for the Today hero.
    var statusLine: String {
        let taskTitle = activeFocusTask?.trimmedTitle
        if let active = data.activeSession {
            if activeCountdownEnd != nil {
                if let taskTitle, !taskTitle.isEmpty { return "正在推进「\(taskTitle)」· 只管眼前这一件，杂念先记进闪念便条。" }
                return "专注 \(activePlannedMinutes ?? 15) 分钟 · 只管眼前这一件，锁屏也会准时提醒你。"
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
        if todaySessions.isEmpty { return "不用和早起的人比，状态来了就是好时候。先专注 15 分钟热热身。" }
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

    // MARK: Researcher profile & today's goal / log (debounced text fields)

    var researcherName: String {
        get { data.settings.researcherName }
        set { mutateDebounced { $0.settings.researcherName = newValue } }
    }

    var labName: String {
        get { data.settings.labName }
        set { mutateDebounced { $0.settings.labName = newValue } }
    }

    var researchFocus: String {
        get { data.settings.researchFocus }
        set { mutateDebounced { $0.settings.researchFocus = newValue } }
    }

    var effectiveResearcherName: String { data.settings.effectiveResearcherName }
    var trimmedLabName: String { data.settings.trimmedLabName }
    var trimmedResearchFocus: String { data.settings.trimmedResearchFocus }

    /// Today's goal. Also updates the running session's goal while it still mirrors the previous goal.
    var dailyGoal: String {
        get { data.dailyGoals[todayKey] ?? "" }
        set {
            let key = todayKey
            let previous = (data.dailyGoals[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let focusTaskID = activeFocusTaskID
            mutateDebounced { d in
                d.dailyGoals[key] = newValue
                if let active = d.activeSession, active.focusTaskID == nil, focusTaskID == nil,
                   active.goal.isEmpty || active.goal == previous,
                   let i = d.sessions.firstIndex(where: { $0.id == active.id }) {
                    d.sessions[i].goal = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                    d.sessions[i].updatedAt = Date()
                }
            }
        }
    }

    /// The session today's log is attached to: the running one, else today's most recent.
    var logSessionID: UUID? { data.activeSession?.id ?? todaySessions.last?.id }
    var canEditTodayLog: Bool { logSessionID != nil }

    var todayLog: String {
        get {
            guard let id = logSessionID else { return "" }
            return data.sessions.first { $0.id == id }?.notes ?? ""
        }
        set {
            guard let id = logSessionID else { return }
            mutateDebounced { d in
                guard let i = d.sessions.firstIndex(where: { $0.id == id }) else { return }
                d.sessions[i].notes = newValue
                d.sessions[i].updatedAt = Date()
            }
        }
    }

    /// The running session's category, or the one the next check-in uses.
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

    // MARK: Check-in / out & focus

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

    /// Starts with `selectedTimerMode` when idle; ends the running session otherwise.
    func toggleCheckIn() {
        if isActive { finishFocusSession() } else { startFocus() }
    }

    func checkIn() {
        guard !isActive else { return }
        startFocus()
    }

    func checkOut() {
        finishFocusSession()
    }

    /// One-tap start. While a session runs this cleanly ends it and starts the new one.
    /// A task sets the goal, category and (unless `mode` is given) its countdown; without an explicit
    /// `substep`, a split task focuses its next unfinished round with that round's minutes.
    func startFocus(mode: FocusTimerMode? = nil, task: TaskItem? = nil, substep: TaskSubstep? = nil,
                    category: SessionCategory? = nil, goalOverride: String? = nil) {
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
            guard endActiveSession(feedback: false) else { return }
        }
        let focusSubstep = target?.substep
        let resolvedMode = (mode ?? target.map { .countdown(clamping: $0.minutes) } ?? selectedTimerMode).normalized
        let start = Date()
        let dayGoal = data.dailyGoals[CalendarDayHelper.dateKey(for: start, calendar: calendar)] ?? ""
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
            play(.warning)
            updateTicker()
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
        play(.start)
        celebration = IOSCelebrationTrigger(kind: .checkIn)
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
            var candidate = data
            candidate.sessions[i].plannedCountdownEnd = nil
            candidate.sessions[i].updatedAt = Date()
            _ = saveSessionChange(candidate)
        }
        syncCompletionAlerts()
        play(.selection)
        show("顺手继续，状态正好就别停。", .info)
    }

    /// Ends the session (optionally completing its task or the active round) and dismisses the prompt.
    func finishFocusSession(completeActiveTask: Bool = false, completeActiveSubstep: Bool = false) {
        finishFocusSession(completeActiveTask: completeActiveTask, completeActiveSubstep: completeActiveSubstep,
                           feedback: true, roundToastSuffix: "下一轮随时开始。")
    }

    static let powerNapMinutes = 20
    static let powerNapStartMessage = "20 分钟午睡重启开始，到点温和唤醒，不睡过头。"

    /// Ends the running session (if any) and starts a break: 5 minutes by default, or a 20-minute Power Nap.
    func startRest(isPowerNap: Bool = false, minutes: Int = 5) {
        if isActive {
            finishAndStartRest(minutes: isPowerNap ? Self.powerNapMinutes : minutes, isPowerNap: isPowerNap)
            return
        }
        let resolved = isPowerNap ? Self.powerNapMinutes : min(max(minutes, 1), 60)
        focusCompletionPrompt = nil
        restEnd = Date().addingTimeInterval(TimeInterval(resolved) * 60)
        isCurrentRestPowerNap = isPowerNap
        restartTicker()
        play(.success)
        show(isPowerNap ? Self.powerNapStartMessage : "休息 \(resolved) 分钟。起身喝口水、看看远处。", .success)
    }

    /// Ends the session (optionally completing its task / round) and starts a break.
    func finishAndStartRest(completeActiveTask: Bool = false, completeActiveSubstep: Bool = false,
                            minutes: Int = 5, isPowerNap: Bool = false) {
        let resolved = isPowerNap ? min(max(minutes, 1), Self.powerNapMinutes) : min(max(minutes, 1), 60)
        let restMessage = isPowerNap ? Self.powerNapStartMessage : "收工，休息 \(resolved) 分钟。起身喝口水、看看远处。"
        let suffix = isPowerNap ? "先午睡 \(resolved) 分钟，醒来再推下一轮。" : "休息 \(resolved) 分钟再推下一轮。"
        guard finishFocusSession(completeActiveTask: completeActiveTask, completeActiveSubstep: completeActiveSubstep,
                                 feedback: false, roundToastSuffix: suffix) else { return }
        restEnd = Date().addingTimeInterval(TimeInterval(resolved) * 60)
        isCurrentRestPowerNap = isPowerNap
        restartTicker()
        play(.success)
        celebration = IOSCelebrationTrigger(kind: .checkOut)
        if !completeActiveSubstep { show(restMessage, .success) }
    }

    /// Skips the remaining break.
    func cancelRest() {
        guard endRestSilently() else { return }
        play(.selection)
    }

    /// Clears a running break (ticker and alerts follow). Returns `false` when no break was running.
    @discardableResult
    func endRestSilently() -> Bool {
        guard restEnd != nil else { return false }
        restEnd = nil
        isCurrentRestPowerNap = false
        restartTicker()
        return true
    }

    @discardableResult
    private func finishFocusSession(completeActiveTask: Bool, completeActiveSubstep: Bool,
                                    feedback: Bool, roundToastSuffix: String) -> Bool {
        let taskID = activeFocusTaskID
        let substepID = activeFocusSubstepID
        focusCompletionPrompt = nil
        guard isActive, endActiveSession(feedback: feedback) else { return false }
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
    private func endActiveSession(feedback: Bool) -> Bool {
        guard let active = data.activeSession, let index = data.sessions.firstIndex(where: { $0.id == active.id }) else { return false }
        let rankBefore = rankProgress.currentRank
        let unlockedBefore = Set(badges.filter(\.isUnlocked).map(\.id))
        let end = Date()
        var candidate = data
        candidate.sessions[index].endTime = max(end, active.startTime)
        candidate.sessions[index].plannedCountdownEnd = nil
        candidate.sessions[index].updatedAt = end
        guard saveSessionChange(candidate) else {
            play(.warning)
            return false
        }
        nextCategory = active.category
        clearFocusState()
        updateTicker()
        if celebrateMilestones(rankBefore: rankBefore, unlockedBefore: unlockedBefore) { return true }
        if feedback {
            play(.success)
            celebration = IOSCelebrationTrigger(kind: .checkOut)
            show("收工！本次专注 \(DurationFormatter.humanReadable(data.sessions[index].duration(asOf: end)))。", .success)
        }
        return true
    }

    /// Rank-up or newly unlocked badge after a session closes. Returns `true` when it celebrated.
    private func celebrateMilestones(rankBefore: ResearchRank, unlockedBefore: Set<BadgeID>) -> Bool {
        let rank = rankProgress.currentRank
        let newBadges = badges.filter { $0.isUnlocked && !unlockedBefore.contains($0.id) }
        let message: String
        if rank > rankBefore {
            message = "段位晋升：\(rank.title) · \(rank.motto)"
        } else if let badge = newBadges.first {
            message = newBadges.count > 1 ? "解锁 \(newBadges.count) 枚徽章：「\(badge.title)」等" : "解锁徽章「\(badge.title)」· \(badge.subtitle)"
        } else {
            return false
        }
        play(.success)
        celebration = IOSCelebrationTrigger(kind: .checkIn)
        show(message, .success)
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
    }

    /// Synchronizes runtime countdown / task focus state with the persisted `data.activeSession`
    /// (restoring across launches, following edits / imports / sync, or clearing when nothing runs).
    private func reconcileFocusState() {
        guard let active = data.activeSession else {
            clearFocusState()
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
    }

    // MARK: Runaway session guard & recovery

    /// Same-day "screen off / idle" prompts are disabled on iPhone: locking the phone during focus is normal.
    /// The guard still closes forgotten sessions (countdown long over, overnight, past the cap) using the
    /// moment the app went to the background as the departure estimate.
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
    static let awayMarkKey = "LabForge.iOS.backgroundedAt"

    private func markAway() {
        guard let active = data.activeSession else {
            clearAwayMark()
            return
        }
        let date = Date()
        guard date > active.startTime else { return }
        if let mark = awayMark, mark.sessionID == active.id, mark.date <= date { return }
        awayMark = (active.id, date)
        UserDefaults.standard.set(["sessionID": active.id.uuidString, "date": date.timeIntervalSince1970],
                                  forKey: Self.awayMarkKey)
    }

    private func clearAwayMark() {
        awayMark = nil
        UserDefaults.standard.removeObject(forKey: Self.awayMarkKey)
    }

    private static func loadAwayMark(_ defaults: UserDefaults, activeSessionID: UUID?) -> (sessionID: UUID, date: Date)? {
        guard let activeSessionID,
              let dict = defaults.dictionary(forKey: awayMarkKey),
              let raw = dict["sessionID"] as? String, UUID(uuidString: raw) == activeSessionID,
              let seconds = dict["date"] as? Double, seconds.isFinite else { return nil }
        return (activeSessionID, Date(timeIntervalSince1970: seconds))
    }

    private func evaluateRunawayGuard(at date: Date) {
        guard let active = data.activeSession else { return }
        lastGuardEvaluation = date
        let identity = IOSRunningSessionIdentity(active)
        let away = awayMark.flatMap { $0.sessionID == active.id ? $0.date : nil }
        // Use the in-memory deadline when the completion prompt is showing.
        var subject = active
        if subject.plannedCountdownEnd == nil, let prompt = focusCompletionPrompt, focusSessionID == active.id {
            subject.plannedCountdownEnd = prompt.reachedAt
        }
        let dayKey = CalendarDayHelper.dateKey(for: date, calendar: calendar)
        let dismissed = dismissedOvernightOrCapKey.map { $0.sessionID == active.id && $0.dayKey == dayKey } ?? false
        let action = RunawaySessionGuard.evaluate(
            activeSession: subject, now: date, lastActiveAt: away,
            awayStart: away, awayReason: away == nil ? nil : .screenSleep, idleSeconds: 0,
            thresholdMinutes: 0,
            maxSessionHours: data.settings.maxSessionHours,
            autoStopUnattendedEnabled: data.settings.autoStopUnattendedEnabled,
            dismissedOvernightOrCap: dismissed, calendar: calendar)
        switch action {
        case .none:
            break
        case let .autoClose(endTime, reason):
            autoClose(active, at: endTime, reason: reason)
        case let .promptRecovery(awayStart, awaySeconds, reason):
            if pendingSleepRecovery?.session != identity {
                pendingSleepRecovery = IOSSleepRecoveryPrompt(sleepStart: awayStart, session: identity,
                                                              awaySeconds: awaySeconds, reason: reason)
                play(.warning)
            }
        }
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
        clearAwayMark()
        updateTicker()
        autoClosedNotice = IOSAutoClosedNotice(sessionID: active.id, startTime: active.startTime, endTime: end, reason: reason)
        let body = "\(Self.timeString(active.startTime))–\(Self.timeString(end)) · \(Self.autoCloseReasonText(reason))，"
            + "已按 \(Self.timeString(end)) 收工，记录 \(DurationFormatter.humanReadable(end.timeIntervalSince(active.startTime)))。可随时微调。"
        if !isSceneActive {
            let service = notificationService
            Task { await service.postGentleNudge(title: "LabForge · 已自动帮你收工", body: body) }
        }
    }

    static func autoCloseReasonText(_ reason: RunawaySessionGuard.AutoCloseReason) -> String {
        switch reason {
        case .countdownUnattended: return "倒计时到点后一直没回来"
        case .overnightUnattended: return "离开后计时跨过了午夜"
        case .maxDurationExceeded: return "离开后计时超过了单段上限"
        }
    }

    func dismissAutoClosedNotice() {
        autoClosedNotice = nil
    }

    /// Opens the editor for the auto-closed session so its end time can be fine-tuned.
    func adjustAutoClosedSession() {
        guard let notice = autoClosedNotice else { return }
        autoClosedNotice = nil
        requestEditSession(id: notice.sessionID)
    }

    /// Keeps the full running time.
    func keepSleepTime() {
        guard let prompt = pendingSleepRecovery else { return }
        rememberDismissal(of: prompt)
        pendingSleepRecovery = nil
        clearAwayMark()
        show("已保留全部计时，继续专注。", .info)
        evaluateTimers()
    }

    /// Closes the running session at the suggested departure moment.
    @discardableResult
    func endSessionAtSleepStart() -> Bool {
        guard let prompt = pendingSleepRecovery else { return false }
        let end = prompt.sleepStart
        guard let active = data.activeSession, prompt.session == IOSRunningSessionIdentity(active),
              let i = data.sessions.firstIndex(where: { $0.id == active.id }),
              end > active.startTime, end <= Date() else {
            pendingSleepRecovery = nil
            show("无法按建议时刻结束这条记录。", .info)
            return false
        }
        var candidate = data
        candidate.sessions[i].endTime = end
        candidate.sessions[i].plannedCountdownEnd = nil
        candidate.sessions[i].updatedAt = Date()
        guard saveSessionChange(candidate) else { return false }
        pendingSleepRecovery = nil
        clearAwayMark()
        nextCategory = active.category
        updateTicker()
        play(.success)
        show("已按 \(Self.timeString(end)) 收工，本次实验 \(DurationFormatter.humanReadable(end.timeIntervalSince(active.startTime)))。", .success)
        return true
    }

    /// "手动改时间": opens the editor with the suggested end without closing the session early.
    func endSessionAndEditFromRecovery() {
        guard let prompt = pendingSleepRecovery, let active = data.activeSession,
              prompt.session == IOSRunningSessionIdentity(active) else {
            pendingSleepRecovery = nil
            return
        }
        let suggested = min(max(prompt.sleepStart, active.startTime.addingTimeInterval(60)), Date())
        requestEditSession(id: active.id, suggestedEnd: suggested)
    }

    func dismissSleepRecovery() {
        if let prompt = pendingSleepRecovery { rememberDismissal(of: prompt) }
        pendingSleepRecovery = nil
        clearAwayMark()
        evaluateTimers()
    }

    private func rememberDismissal(of prompt: IOSSleepRecoveryPrompt) {
        guard prompt.reason == .overnightActive || prompt.reason == .maxDurationActive,
              let active = data.activeSession, prompt.session == IOSRunningSessionIdentity(active) else { return }
        dismissedOvernightOrCapKey = (active.id, todayKey)
    }

    static func recoveryTitle(_ reason: RunawaySessionGuard.RecoveryReason) -> String {
        switch reason {
        case .sleep, .screenSleep: return "离开 LabForge 好一阵了"
        case .idle: return "好一会儿没有操作"
        case .overnightActive: return "计时跨过了午夜"
        case .maxDurationActive: return "这段计时已经很长了"
        }
    }

    static func recoveryDetail(_ reason: RunawaySessionGuard.RecoveryReason, awayText: String, since: Date) -> String {
        let time = timeString(since)
        switch reason {
        case .sleep, .screenSleep: return "已离开 \(awayText)（自 \(time) 起），是不是忘了点结束？"
        case .idle: return "已经 \(awayText) 没有操作（自 \(time) 起），可能离开了。"
        case .overnightActive: return "这段计时从昨天一直延续到现在，建议按 \(time) 收工，也可以全部保留。"
        case .maxDurationActive: return "已连续计时很久，可能忘了点结束。建议按 \(time) 收工，也可以全部保留。"
        }
    }

    static func recoverySymbol(_ reason: RunawaySessionGuard.RecoveryReason) -> String {
        switch reason {
        case .sleep, .screenSleep: return "iphone.slash"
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

    // MARK: Session CRUD

    static func validate(start: Date, end: Date?, now: Date = Date()) -> IOSSessionEditError? {
        if start > now.addingTimeInterval(60) { return .futureStart }
        guard let end else { return nil }
        if end <= start { return .invalidRange }
        if end > now.addingTimeInterval(60) { return .futureEnd }
        return nil
    }

    func addManualSession(startTime: Date, endTime: Date, category: SessionCategory = .default,
                          note: String = "", goal: String = "") throws {
        if let error = Self.validate(start: startTime, end: endTime) { throw error }
        try store.validateSession(startTime: startTime, endTime: endTime)
        let date = Date()
        let session = LabSession(startTime: startTime, endTime: endTime,
                                 goal: goal.trimmingCharacters(in: .whitespacesAndNewlines),
                                 notes: note, isManualEntry: true, category: category,
                                 createdAt: date, updatedAt: date)
        var candidate = data
        candidate.sessions.append(session)
        candidate.sessions.sort { $0.startTime < $1.startTime }
        try commit(candidate)
        refreshNow()
        play(.success)
        show("已补卡：\(DurationFormatter.humanReadable(session.duration()))。", .success)
    }

    /// `endTime == nil` keeps a running session running (a running session can never be closed here).
    func updateSession(id: UUID, startTime: Date, endTime: Date?, category: SessionCategory? = nil,
                       note: String, goal: String? = nil) throws {
        guard let i = data.sessions.firstIndex(where: { $0.id == id }) else { throw IOSSessionEditError.notFound }
        let wasActive = data.sessions[i].isActive
        let resolvedEnd = wasActive ? nil : (endTime ?? data.sessions[i].endTime)
        if let error = Self.validate(start: startTime, end: resolvedEnd) { throw error }
        try store.validateSession(startTime: startTime, endTime: resolvedEnd)
        var candidate = data
        let oldStart = candidate.sessions[i].startTime
        candidate.sessions[i].startTime = startTime
        candidate.sessions[i].endTime = resolvedEnd
        if wasActive, startTime != oldStart, let minutes = candidate.sessions[i].plannedFocusMinutes,
           candidate.sessions[i].plannedCountdownEnd != nil {
            candidate.sessions[i].plannedCountdownEnd = startTime.addingTimeInterval(TimeInterval(minutes) * 60)
        }
        if let goal { candidate.sessions[i].goal = goal.trimmingCharacters(in: .whitespacesAndNewlines) }
        candidate.sessions[i].notes = note
        if let category { candidate.sessions[i].category = category }
        candidate.sessions[i].updatedAt = Date()
        candidate.sessions.sort { $0.startTime < $1.startTime }
        try commit(candidate)
        restartTicker()
        show("记录已更新。", .success)
    }

    /// Closes a running session with an edited end time in one atomic save (confirming "手动改时间").
    func closeAndUpdateSession(id: UUID, startTime: Date, endTime: Date, category: SessionCategory? = nil,
                               note: String, goal: String? = nil) throws {
        guard let i = data.sessions.firstIndex(where: { $0.id == id }) else { throw IOSSessionEditError.notFound }
        if let error = Self.validate(start: startTime, end: endTime) { throw error }
        try store.validateSession(startTime: startTime, endTime: endTime)
        var candidate = data
        candidate.sessions[i].startTime = startTime
        candidate.sessions[i].endTime = endTime
        candidate.sessions[i].plannedCountdownEnd = nil
        if let goal { candidate.sessions[i].goal = goal.trimmingCharacters(in: .whitespacesAndNewlines) }
        candidate.sessions[i].notes = note
        if let category { candidate.sessions[i].category = category }
        candidate.sessions[i].updatedAt = Date()
        candidate.sessions.sort { $0.startTime < $1.startTime }
        try commit(candidate)
        pendingSleepRecovery = nil
        clearAwayMark()
        restartTicker()
        show("已按 \(Self.timeString(endTime)) 收工，记录 \(DurationFormatter.humanReadable(endTime.timeIntervalSince(startTime)))。", .success)
    }

    func deleteSession(id: UUID) {
        guard let i = data.sessions.firstIndex(where: { $0.id == id }) else { return }
        var candidate = data
        candidate.sessions.remove(at: i)
        guard saveSessionChange(candidate) else { return }
        updateTicker()
        show("记录已删除。", .info)
    }

    /// Heatmap tap-to-backfill: opens the manual entry sheet for `date` in History.
    func requestBackfill(on date: Date) {
        pendingBackfillDate = calendar.startOfDay(for: date)
        selectedTab = .history
    }

    func consumePendingBackfill() -> Date? {
        defer { pendingBackfillDate = nil }
        return pendingBackfillDate
    }

    /// Opens the session editor for `id` in History.
    func requestEditSession(id: UUID, suggestedEnd: Date? = nil) {
        guard data.sessions.contains(where: { $0.id == id }) else {
            show(IOSSessionEditError.notFound.localizedDescription, .info)
            return
        }
        pendingSessionEdit = IOSPendingSessionEdit(sessionID: id, suggestedEnd: suggestedEnd)
        selectedTab = .history
    }

    func consumePendingSessionEdit() -> IOSPendingSessionEdit? {
        defer { pendingSessionEdit = nil }
        return pendingSessionEdit
    }

    // MARK: Appearance & feedback

    var appearanceMode: AppearanceMode { data.settings.appearanceMode }

    /// Required by `LabForgeIOSApp` (`nil` follows the system).
    var preferredColorScheme: ColorScheme? {
        switch data.settings.appearanceMode {
        case .light: return .light
        case .dark: return .dark
        case .system: return nil
        }
    }

    func setAppearance(_ mode: AppearanceMode) {
        guard data.settings.appearanceMode != mode else { return }
        updateSettings { $0.appearanceMode = mode }
        play(.selection)
    }

    var soundEnabled: Bool {
        get { data.settings.soundEnabled }
        set {
            guard updateSettings({ $0.soundEnabled = newValue }) else { return }
            applyFeedbackPreferences()
        }
    }

    func setHapticsEnabled(_ enabled: Bool) {
        hapticsEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.hapticsKey)
        applyFeedbackPreferences()
        play(.selection)
    }

    private func applyFeedbackPreferences() {
        feedbackService.soundEnabled = data.settings.soundEnabled
        feedbackService.hapticsEnabled = hapticsEnabled
    }

    /// Haptics + soft chime (foreground only).
    func play(_ feedback: IOSHapticsAndSoundService.Feedback) {
        guard isSceneActive else { return }
        feedbackService.play(feedback)
    }

    func celebrate(_ kind: IOSCelebrationKind) {
        celebration = IOSCelebrationTrigger(kind: kind)
    }

    // MARK: Targets & focus defaults

    var dailyTargetHours: Double {
        get { data.settings.dailyTargetHours }
        set {
            guard newValue.isFinite else { return }
            let stepped = (newValue * 2).rounded() / 2
            guard stepped != data.settings.dailyTargetHours else { return }
            updateSettings { $0.dailyTargetHours = stepped }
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

    var weeklyFocusDaysTarget: Int {
        get { data.settings.weeklyFocusDaysTarget }
        set { updateSettings { $0.weeklyFocusDaysTarget = newValue } }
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

    var singleTaskWallModeEnabled: Bool {
        get { data.settings.singleTaskWallModeEnabled }
        set {
            guard newValue != data.settings.singleTaskWallModeEnabled,
                  updateSettings({ $0.singleTaskWallModeEnabled = newValue }) else { return }
            isWallModeTemporarilyExpanded = false
            show(newValue ? "已开启单任务「四堵墙」：专注时只看眼前这一件。" : "已关闭单任务隔离模式。", .info)
        }
    }

    var isInSingleTaskWallMode: Bool {
        isActive && data.settings.singleTaskWallModeEnabled && !isWallModeTemporarilyExpanded
    }

    var gentleWakePromptEnabled: Bool {
        get { data.settings.gentleWakePromptEnabled }
        set { updateSettings { $0.gentleWakePromptEnabled = newValue } }
    }

    // MARK: Reminders

    var reminderEnabled: Bool { data.settings.reminderEnabled }

    var reminderTime: Date {
        get { calendar.date(bySettingHour: data.settings.reminderHour, minute: data.settings.reminderMinute, second: 0, of: now) ?? now }
        set {
            let c = calendar.dateComponents([.hour, .minute], from: newValue)
            guard updateSettings({ $0.reminderHour = c.hour ?? 9; $0.reminderMinute = c.minute ?? 0 }) else { return }
            if data.settings.reminderEnabled { syncReminder(showFeedback: false) }
        }
    }

    var notificationStatusText: String {
        IOSNotificationService.description(for: notificationStatus, enabled: data.settings.reminderEnabled,
                                           hour: data.settings.reminderHour, minute: data.settings.reminderMinute)
    }

    func setReminderEnabled(_ enabled: Bool) {
        guard updateSettings({ $0.reminderEnabled = enabled }) else { return }
        syncReminder(showFeedback: true)
    }

    /// Asks for notification permission (e.g. from Settings) so completion alerts work while locked.
    func requestNotificationPermission() {
        let service = notificationService
        Task { [weak self] in
            let granted = await service.ensureAuthorization()
            guard let self else { return }
            self.refreshNotificationStatus()
            if !granted { self.show(IOSNotificationService.description(for: .denied, enabled: false, hour: 0, minute: 0), .error) }
        }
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
            let status: IOSNotificationService.Status
            if settings.reminderEnabled {
                status = await self.notificationService.scheduleDailyReminder(hour: settings.reminderHour,
                                                                              minute: settings.reminderMinute)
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
                self.show(String(format: "已开启每日 %02d:%02d 打卡提醒。", settings.reminderHour, settings.reminderMinute), .success)
            } else {
                self.updateSettings { $0.reminderEnabled = false }
                self.show(self.notificationStatusText, .error)
            }
        }
    }

    func refreshNotificationStatus() {
        guard reminderTask == nil else { return }
        notificationStatusTask?.cancel()
        notificationStatusTask = Task { [weak self] in
            guard let self else { return }
            let status = await self.notificationService.currentStatus()
            guard !Task.isCancelled else { return }
            self.notificationStatus = status
        }
    }

    var shutdownEnabled: Bool { data.settings.shutdownEnabled }

    func setShutdownEnabled(_ enabled: Bool) {
        guard enabled != data.settings.shutdownEnabled,
              updateSettings({ $0.shutdownEnabled = enabled }) else { return }
        syncShutdownReminder(showFeedback: true)
        updateIdleClock()
    }

    /// Today's shutdown time (for the `DatePicker`); setting it reschedules the reminder.
    var shutdownTime: Date {
        get { calendar.date(bySettingHour: data.settings.shutdownHour, minute: data.settings.shutdownMinute, second: 0, of: now) ?? now }
        set {
            let c = calendar.dateComponents([.hour, .minute], from: newValue)
            let hour = min(max(c.hour ?? 22, 0), 23)
            let minute = min(max(c.minute ?? 30, 0), 59)
            guard hour != data.settings.shutdownHour || minute != data.settings.shutdownMinute,
                  updateSettings({ $0.shutdownHour = hour; $0.shutdownMinute = minute }) else { return }
            if data.settings.shutdownEnabled { syncShutdownReminder(showFeedback: false) }
            updateIdleClock()
        }
    }

    var shutdownTimeLabel: String {
        String(format: "%02d:%02d", data.settings.shutdownHour, data.settings.shutdownMinute)
    }

    /// (Re)schedules or cancels the evening shutdown notification. The in-app banner works regardless of
    /// notification permission, so the setting is never reverted here.
    func syncShutdownReminder(showFeedback: Bool) {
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
                if showFeedback { self.show("已关闭收工提醒。", .info) }
                return
            }
            let status = await self.notificationService.scheduleShutdownReminder(hour: settings.shutdownHour,
                                                                                 minute: settings.shutdownMinute)
            guard !Task.isCancelled else { return }
            self.shutdownReminderTask = nil
            guard showFeedback else { return }
            if status == .authorized(scheduled: true) {
                self.show("已开启每晚 \(time) 收工提醒。到点就收工，天大的事明天再说。", .success)
            } else {
                self.show("已开启每晚 \(time) 收工仪式；系统通知暂不可用，到点会在 LabForge 内温和提醒。", .info)
            }
        }
    }

    // MARK: Quotes & report card

    func nextQuote() {
        currentQuote = QuoteLibrary.nextQuote(after: currentQuote.id)
        play(.selection)
    }

    /// Snapshot for `IOSReportCardContent` (the variant only changes the palette, not the data).
    func reportCardSnapshot() -> IOSReportCardSnapshot {
        let streakSummary = streak
        let rank = rankProgress
        let week = weeklyProgress
        return IOSReportCardSnapshot(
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
            goal: dailyGoal.trimmingCharacters(in: .whitespacesAndNewlines),
            log: todaySessions.map(\.notes).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.joined(separator: "\n"),
            quote: currentQuote,
            recentLevels: heatmapDays.suffix(14).map(\.intensityLevel),
            isActive: isActive,
            researcherName: effectiveResearcherName,
            labName: trimmedLabName,
            researchFocus: trimmedResearchFocus,
            weeklySeconds: week.totalSeconds,
            weeklyTargetSeconds: week.targetSeconds,
            coreTasks: dailyFocusTasks.map { (title: $0.trimmedTitle, isCompleted: $0.isCompleted) })
    }

    /// Renders the 1080 × 1440 PNG for `ShareLink`.
    func renderReportCard(variant: IOSReportCardVariant) -> IOSReportCardExporter.RenderedReport? {
        let rendered = IOSReportCardExporter.render(snapshot: reportCardSnapshot(), variant: variant)
        if rendered == nil { show("战报图片生成失败，请稍后重试。", .error) }
        return rendered
    }

    // MARK: Backup (`.fileExporter` / `.fileImporter`)

    var jsonBackupFileName: String { Self.datedFileName("LabForge-备份", ext: "json", date: now, calendar: calendar) }
    var csvFileName: String { Self.datedFileName("LabForge-记录", ext: "csv", date: now, calendar: calendar) }

    /// `records.json`-format backup of everything (flushes pending text edits first).
    func makeJSONBackupDocument() -> IOSJSONBackupDocument? {
        flushPendingSave()
        do {
            return IOSJSONBackupDocument(data: try store.exportJSONData(from: data))
        } catch {
            show("导出失败：\(error.localizedDescription)", .error)
            return nil
        }
    }

    func makeCSVDocument() -> IOSCSVDocument {
        IOSCSVDocument(data: CSVExporter.exportCSVData(sessions: data.sessions, now: Date(), calendar: calendar))
    }

    /// Feedback for `.fileExporter` completion.
    func handleExportResult(_ result: Result<URL, any Error>) {
        switch result {
        case .success(let url): show("已导出 \(data.sessions.count) 条记录到 \(url.lastPathComponent)。", .success)
        case .failure(let error):
            if (error as? CocoaError)?.code == .userCancelled { return }
            show("导出失败：\(error.localizedDescription)", .error)
        }
    }

    /// Reads a `.fileImporter` URL inside a balanced security-scoped access window.
    private func readImportedBackup(at url: URL) throws -> LabPersistenceStore.ImportedBackup {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        return try store.decodeImportedJSONWithReport(try Data(contentsOf: url))
    }

    /// Short description of a backup for the merge / overwrite confirmation (`nil` + error toast on failure).
    func describeJSONBackup(at url: URL) -> String? {
        do {
            let backup = try readImportedBackup(at: url)
            let imported = backup.data
            var details = "备份包含 \(imported.sessions.count) 条打卡记录、\(imported.tasks.count) 条事项、\(imported.sparkNotes.count) 条闪念便条"
            if !imported.manualEvents.isEmpty { details += "、\(imported.manualEvents.count) 条手动硬日程" }
            if !imported.settings.icsSubscriptions.isEmpty { details += "、\(imported.settings.icsSubscriptions.count) 个 ICS 订阅链接" }
            details += "。"
            if backup.skippedEntries > 0 { details += "\n注意：有 \(backup.skippedEntries) 条格式异常的条目会被跳过。" }
            return details + "\n\n「合并」按记录 ID 去重并保留较新版本，当前设置不变；「覆盖」用备份完整替换当前全部数据与设置（不可撤销）。"
        } catch {
            show("无法读取备份：\(error.localizedDescription)", .error)
            return nil
        }
    }

    /// Merges (`replace == false`) or overwrites with a JSON backup picked via `.fileImporter`.
    func importJSONBackup(from url: URL, replace: Bool) {
        flushPendingSave()
        let imported: LabStoreData
        do {
            imported = try readImportedBackup(at: url).data
        } catch {
            play(.warning)
            show("导入失败：\(error.localizedDescription)", .error)
            return
        }
        let before = data.sessions.count
        let previousSettings = data.settings
        let candidate = replace ? imported : store.merge(imported: imported, into: data)
        do {
            try commit(candidate)
        } catch {
            play(.warning)
            show("导入失败：\(error.localizedDescription)", .error)
            return
        }
        restartTicker()
        if replace {
            pendingSleepRecovery = nil
            clearAwayMark()
            nextCategory = data.activeSession?.category ?? data.sessions.max { $0.startTime < $1.startTime }?.category ?? .default
            applyFeedbackPreferences()
            if previousSettings.reminderEnabled != data.settings.reminderEnabled
                || previousSettings.reminderHour != data.settings.reminderHour
                || previousSettings.reminderMinute != data.settings.reminderMinute {
                syncReminder(showFeedback: false)
            }
            syncShutdownReminder(showFeedback: false)
            refreshCalendarSync()
            reloadICSSubscriptionsAfterRestore()
            play(.success)
            show("已用备份覆盖，共 \(data.sessions.count) 条记录。", .success)
        } else {
            play(.success)
            show("合并完成：新增 \(max(0, data.sessions.count - before)) 条，共 \(data.sessions.count) 条记录。", .success)
        }
    }

    // MARK: Toast

    func show(_ text: String, _ kind: IOSToastMessage.Kind) {
        show(IOSToastMessage(text: text, kind: kind))
    }

    private func show(_ message: IOSToastMessage) {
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

    // MARK: Persistence (single write funnel)

    /// `false` when the original `records.json` is protected and nothing may be written.
    var canWriteRecords: Bool { !writesBlocked }

    /// `true` while text edits are waiting for the debounced write.
    var hasPendingDebouncedSave: Bool { pendingSaveTask != nil }

    /// The ONLY path that writes local edits to `records.json`: atomic save, then the diff against the last
    /// written baseline is recorded for sync (updating the baseline, bumping `localEditGeneration`,
    /// persisting `syncState` and scheduling a debounced sync). Data merged from other devices is written
    /// by `applySyncedData` instead and is never recorded as a local edit.
    func saveLocal(_ candidate: LabStoreData) throws {
        guard !writesBlocked else {
            throw LabStoreError.ioFailure("原始数据文件受保护。请先导出备份，然后删除并重新安装 LabForge。")
        }
        try store.save(candidate)
        recordLocalSyncDiffIfNeeded(from: lastSyncedBaselineData, to: candidate)
    }

    /// Immediate write of the in-memory state.
    func persist() {
        pendingSaveTask?.cancel()
        pendingSaveTask = nil
        do {
            try saveLocal(data)
        } catch {
            show("保存失败：\(error.localizedDescription)", .error)
        }
    }

    /// Write-before-mutate: `data` only changes when the write succeeded.
    private func commit(_ candidate: LabStoreData) throws {
        try saveLocal(candidate)
        pendingSaveTask?.cancel()
        pendingSaveTask = nil
        if data.activeSession.map(IOSRunningSessionIdentity.init) != candidate.activeSession.map(IOSRunningSessionIdentity.init) {
            pendingSleepRecovery = nil
            clearAwayMark()
        }
        data = candidate
        reconcileFocusState()
    }

    @discardableResult
    func saveSessionChange(_ candidate: LabStoreData) -> Bool {
        do {
            try commit(candidate)
            return true
        } catch {
            show("保存失败：\(error.localizedDescription)", .error)
            return false
        }
    }

    /// Write-before-mutate settings change for toggles / pickers. Returns `false` if saving failed.
    @discardableResult
    func updateSettings(_ mutate: (inout LabSettings) -> Void) -> Bool {
        var candidate = data
        mutate(&candidate.settings)
        guard candidate.settings != data.settings else { return true }
        return saveSessionChange(candidate)
    }

    /// Write-before-mutate planning change (enforcing the 3-core-task cap). Returns `false` if saving failed.
    @discardableResult
    func commitPlanning(_ mutate: (inout LabStoreData) -> Void) -> Bool {
        var candidate = data
        mutate(&candidate)
        candidate = LabPersistenceStore.enforceDailyFocusCap(candidate)
        guard candidate != data else { return true }
        return saveSessionChange(candidate)
    }

    /// Like `commitPlanning`, returning an error string instead of showing a toast (`nil` on success).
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

    /// In-place change for text editing, written ~0.4s after typing pauses (and on `.inactive`).
    func mutateDebounced(_ mutate: (inout LabStoreData) -> Void) {
        var candidate = data
        mutate(&candidate)
        guard candidate != data else { return }
        data = candidate
        scheduleSave()
    }

    private func scheduleSave() {
        pendingSaveTask?.cancel()
        pendingSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            self.pendingSaveTask = nil
            self.persist()
        }
    }

    /// Adopts data merged from other devices (already written by `applySyncedData`) and reconciles live
    /// focus / rest / countdown / completion alerts / ticker / ICS feeds / shutdown reminder with it.
    func adoptSyncedData(_ merged: LabStoreData) {
        let previous = data
        if previous.activeSession.map(IOSRunningSessionIdentity.init) != merged.activeSession.map(IOSRunningSessionIdentity.init) {
            // The running session was started, replaced or ended on another device.
            pendingSleepRecovery = nil
            clearAwayMark()
            focusCompletionPrompt = nil
            restEnd = nil
            isCurrentRestPowerNap = false
        } else if previous.activeSession?.plannedCountdownEnd != merged.activeSession?.plannedCountdownEnd {
            focusCompletionPrompt = nil
        }
        if merged.activeSession != nil, restEnd != nil {
            restEnd = nil
            isCurrentRestPowerNap = false
        }
        data = merged
        if merged.activeSession == nil {
            nextCategory = merged.sessions.max { $0.startTime < $1.startTime }?.category ?? nextCategory
        }
        reconcileFocusState()
        restartTicker()
        if previous.settings.icsSubscriptions != merged.settings.icsSubscriptions {
            reloadICSSubscriptionsAfterRestore()
        }
        if SyncedSettingsSnapshot(from: previous.settings) != SyncedSettingsSnapshot(from: merged.settings)
            || previous.manualEvents != merged.manualEvents {
            syncShutdownReminder(showFeedback: false)
            updateIdleClock()
        }
    }

    private static func backUpDamagedFile(at url: URL) -> URL? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let backup = url.deletingLastPathComponent().appendingPathComponent("records.damaged-\(UUID().uuidString).json")
        do {
            try FileManager.default.moveItem(at: url, to: backup)
            return backup
        } catch {
            return nil
        }
    }

    // MARK: Keys & formatting

    static let defaultOpenEndedKey = "LabForge.defaultFocusOpenEnded"
    static let dismissedWakeKey = "LabForge.dismissedWakePromptDayKey"
    static let dismissedFirstStepKey = "LabForge.dismissedFirstStepDateKey"
    static let completedShutdownKey = "LabForge.completedShutdownDateKey"
    static let hapticsKey = "LabForge.iOS.hapticsEnabled"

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

    private static func datedFileName(_ prefix: String, ext: String, date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%@-%04d-%02d-%02d.%@", prefix, c.year ?? 0, c.month ?? 0, c.day ?? 0, ext)
    }
}
