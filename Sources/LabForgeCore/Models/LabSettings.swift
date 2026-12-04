import Foundation

/// UI appearance preference.
public enum AppearanceMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case light
    case dark
    case system

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .light: return "Claude 暖浅色"
        case .dark: return "暖炭黑"
        case .system: return "跟随系统"
        }
    }

    public static let `default`: AppearanceMode = .light
}

/// How the menu bar item renders while a session is running.
/// Unknown raw values decode as `.full`.
public enum MenuBarDisplayStyle: String, Codable, Sendable, CaseIterable, Identifiable {
    case full
    case compact
    case iconOnly

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .full: return "完整：火焰与时长"
        case .compact: return "极简：仅时长"
        case .iconOnly: return "纯图标：省空间"
        }
    }

    public static let `default`: MenuBarDisplayStyle = .full

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = MenuBarDisplayStyle(rawValue: raw) ?? .default
    }
}

/// User preferences. Decoding is resilient: missing or invalid keys fall back to defaults,
/// so v1 files (without the v1.1 profile / preference keys) load cleanly.
public struct LabSettings: Codable, Sendable, Equatable, Hashable {
    public static let dailyTargetRange: ClosedRange<Double> = 0.5...16.0
    public static let weeklyTargetRange: ClosedRange<Double> = 2.0...112.0
    public static let weeklyFocusDaysRange: ClosedRange<Int> = 1...7
    public static let focusMinutesRange: ClosedRange<Int> = 5...180
    /// Peak 4 Hours: default daily deep-focus target for new users.
    public static let defaultDailyTargetHours = 4.0
    /// 4h × 5 days.
    public static let defaultWeeklyTargetHours = 20.0
    public static let defaultGapMicroActions: [String] = ["精读 1 篇论文摘要", "整理 3 条文献笔记", "推进 15 分钟核心草稿"]
    public static let sleepPromptThresholdRange: ClosedRange<Int> = 0...240
    /// `0` disables the max continuous session guard.
    public static let maxSessionHoursRange: ClosedRange<Int> = 0...24
    public static let availableSoundNames: [String] = ["Glass", "Hero", "Pop", "Tink", "Submarine", "Purr"]
    public static let defaultSoundName = "Glass"
    public static let defaultResearcherName = "研究者"
    /// Apple Shortcuts that LabForge can generate to turn macOS Do Not Disturb on / off.
    public static let defaultFocusOnShortcutName = "LabForge 开启勿扰"
    public static let defaultFocusOffShortcutName = "LabForge 关闭勿扰"

    public var appearanceMode: AppearanceMode
    /// Daily target in hours, always clamped to `0.5...16.0`.
    public var dailyTargetHours: Double {
        didSet { dailyTargetHours = Self.clampTarget(dailyTargetHours) }
    }
    public var reminderEnabled: Bool
    /// 0...23
    public var reminderHour: Int {
        didSet { reminderHour = Self.clamp(reminderHour, 0...23) }
    }
    /// 0...59
    public var reminderMinute: Int {
        didSet { reminderMinute = Self.clamp(reminderMinute, 0...59) }
    }
    public var launchAtLogin: Bool

    // MARK: v1.1 profile

    public var researcherName: String
    public var labName: String
    public var researchFocus: String

    // MARK: v1.1 preferences

    /// Weekly target in hours, always clamped to `2.0...112.0`.
    public var weeklyTargetHours: Double {
        didSet { weeklyTargetHours = Self.clampWeeklyTarget(weeklyTargetHours) }
    }
    public var menuBarStyle: MenuBarDisplayStyle
    public var soundEnabled: Bool
    /// A macOS system sound name; see `availableSoundNames` and `effectiveSoundName`.
    public var soundName: String
    public var globalShortcutEnabled: Bool
    /// Idle/sleep minutes before asking whether to keep the time; `0` disables. Clamped to `0...240`.
    public var sleepPromptThresholdMinutes: Int {
        didSet { sleepPromptThresholdMinutes = Self.clamp(sleepPromptThresholdMinutes, Self.sleepPromptThresholdRange) }
    }
    /// Menu-bar-only mode: hide the Dock icon (`.accessory` activation policy). Defaults to `true`.
    public var hideDockIcon: Bool

    // MARK: v1.2 Peak 4 Hours

    /// Days per week with focus time the user aims for. Clamped to `1...7`.
    public var weeklyFocusDaysTarget: Int {
        didSet { weeklyFocusDaysTarget = Self.clamp(weeklyFocusDaysTarget, Self.weeklyFocusDaysRange) }
    }
    /// Default countdown length for a new focus session. Clamped to `5...180`.
    public var defaultFocusMinutes: Int {
        didSet { defaultFocusMinutes = Self.clamp(defaultFocusMinutes, Self.focusMinutesRange) }
    }
    public var quickCaptureShortcutEnabled: Bool
    /// Gently nudge when a distraction app comes to the front during focus.
    public var focusGuardEnabled: Bool
    public var distractionAppBundleIDs: [String]
    /// Offer "明天醒来第一件小事" on the first open of a day.
    public var gentleWakePromptEnabled: Bool
    /// Short suggestions for fragmented time between experiments.
    public var gapMicroActions: [String]

    // MARK: v1.3 runaway session guard

    /// Auto-close forgotten sessions (countdown long past, or unattended across midnight / past the cap).
    public var autoStopUnattendedEnabled: Bool = true
    /// Longest continuous session before the guard asks / auto-closes. `0` disables. Clamped to `0...24`.
    public var maxSessionHours: Int = 8 {
        didSet { maxSessionHours = Self.clamp(maxSessionHours, Self.maxSessionHoursRange) }
    }

    // MARK: v1.3 hard schedule, single-task wall & shutdown ritual

    /// Read fixed events from the system calendar (EventKit) in addition to manual events.
    public var calendarIntegrationEnabled: Bool = false
    /// System calendar identifiers to read; trimmed, non-empty and de-duplicated (first occurrence kept).
    public var selectedCalendarIDs: [String] = [] {
        didSet {
            let cleaned = Self.cleanedIDs(selectedCalendarIDs)
            if cleaned != selectedCalendarIDs { selectedCalendarIDs = cleaned }
        }
    }
    /// Apple Calendar that new hard events are written to; `""` = automatic (system default calendar).
    /// Always trimmed.
    public var defaultWriteCalendarID: String = "" {
        didSet {
            let trimmed = defaultWriteCalendarID.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed != defaultWriteCalendarID { defaultWriteCalendarID = trimmed }
        }
    }
    /// During focus, show only the single current task ("四堵墙").
    public var singleTaskWallModeEnabled: Bool = true
    /// Offer the evening shutdown ritual at `shutdownHour:shutdownMinute`.
    public var shutdownEnabled: Bool = false
    /// 0...23
    public var shutdownHour: Int = 22 {
        didSet { shutdownHour = Self.clamp(shutdownHour, 0...23) }
    }
    /// 0...59
    public var shutdownMinute: Int = 30 {
        didSet { shutdownMinute = Self.clamp(shutdownMinute, 0...59) }
    }

    // MARK: v1.4 auto macOS Focus (Do Not Disturb via Apple Shortcuts)

    /// Run the "on" shortcut when focus starts and the "off" shortcut when it ends.
    public var autoSystemFocusEnabled: Bool = false
    /// Shortcut run when focus starts. Trimmed; blank falls back to `defaultFocusOnShortcutName`.
    public var focusOnShortcutName: String = LabSettings.defaultFocusOnShortcutName {
        didSet {
            let cleaned = Self.cleanedShortcutName(focusOnShortcutName, fallback: Self.defaultFocusOnShortcutName)
            if cleaned != focusOnShortcutName { focusOnShortcutName = cleaned }
        }
    }
    /// Shortcut run when focus ends. Trimmed; blank falls back to `defaultFocusOffShortcutName`.
    public var focusOffShortcutName: String = LabSettings.defaultFocusOffShortcutName {
        didSet {
            let cleaned = Self.cleanedShortcutName(focusOffShortcutName, fallback: Self.defaultFocusOffShortcutName)
            if cleaned != focusOffShortcutName { focusOffShortcutName = cleaned }
        }
    }

    // MARK: v1.4 ICS / URL calendar subscriptions

    /// Read-only ICS / webcal subscriptions. Only valid http(s) URLs are kept (stored normalized),
    /// de-duplicated by `id` and by `CalendarSubscription.canonicalURLKey` (first occurrence wins),
    /// and capped to `CalendarSubscription.maxSubscriptions`.
    public var icsSubscriptions: [CalendarSubscription] = [] {
        didSet {
            let cleaned = Self.cleanedSubscriptions(icsSubscriptions)
            if cleaned != icsSubscriptions { icsSubscriptions = cleaned }
        }
    }

    public init(
        appearanceMode: AppearanceMode = .light,
        dailyTargetHours: Double = LabSettings.defaultDailyTargetHours,
        reminderEnabled: Bool = false,
        reminderHour: Int = 9,
        reminderMinute: Int = 0,
        launchAtLogin: Bool = false,
        researcherName: String = "",
        labName: String = "",
        researchFocus: String = "",
        weeklyTargetHours: Double = LabSettings.defaultWeeklyTargetHours,
        menuBarStyle: MenuBarDisplayStyle = .full,
        soundEnabled: Bool = true,
        soundName: String = LabSettings.defaultSoundName,
        globalShortcutEnabled: Bool = true,
        sleepPromptThresholdMinutes: Int = 30,
        hideDockIcon: Bool = true,
        weeklyFocusDaysTarget: Int = 5,
        defaultFocusMinutes: Int = 15,
        quickCaptureShortcutEnabled: Bool = true,
        focusGuardEnabled: Bool = false,
        distractionAppBundleIDs: [String] = [],
        gentleWakePromptEnabled: Bool = true,
        gapMicroActions: [String] = LabSettings.defaultGapMicroActions,
        autoStopUnattendedEnabled: Bool = true,
        maxSessionHours: Int = 8,
        calendarIntegrationEnabled: Bool = false,
        selectedCalendarIDs: [String] = [],
        singleTaskWallModeEnabled: Bool = true,
        shutdownEnabled: Bool = false,
        shutdownHour: Int = 22,
        shutdownMinute: Int = 30,
        defaultWriteCalendarID: String = "",
        autoSystemFocusEnabled: Bool = false,
        focusOnShortcutName: String = LabSettings.defaultFocusOnShortcutName,
        focusOffShortcutName: String = LabSettings.defaultFocusOffShortcutName,
        icsSubscriptions: [CalendarSubscription] = []
    ) {
        self.appearanceMode = appearanceMode
        self.dailyTargetHours = Self.clampTarget(dailyTargetHours)
        self.reminderEnabled = reminderEnabled
        self.reminderHour = Self.clamp(reminderHour, 0...23)
        self.reminderMinute = Self.clamp(reminderMinute, 0...59)
        self.launchAtLogin = launchAtLogin
        self.researcherName = researcherName
        self.labName = labName
        self.researchFocus = researchFocus
        self.weeklyTargetHours = Self.clampWeeklyTarget(weeklyTargetHours)
        self.menuBarStyle = menuBarStyle
        self.soundEnabled = soundEnabled
        self.soundName = soundName
        self.globalShortcutEnabled = globalShortcutEnabled
        self.sleepPromptThresholdMinutes = Self.clamp(sleepPromptThresholdMinutes, Self.sleepPromptThresholdRange)
        self.hideDockIcon = hideDockIcon
        self.weeklyFocusDaysTarget = Self.clamp(weeklyFocusDaysTarget, Self.weeklyFocusDaysRange)
        self.defaultFocusMinutes = Self.clamp(defaultFocusMinutes, Self.focusMinutesRange)
        self.quickCaptureShortcutEnabled = quickCaptureShortcutEnabled
        self.focusGuardEnabled = focusGuardEnabled
        self.distractionAppBundleIDs = distractionAppBundleIDs
        self.gentleWakePromptEnabled = gentleWakePromptEnabled
        self.gapMicroActions = gapMicroActions
        self.autoStopUnattendedEnabled = autoStopUnattendedEnabled
        self.maxSessionHours = Self.clamp(maxSessionHours, Self.maxSessionHoursRange)
        self.calendarIntegrationEnabled = calendarIntegrationEnabled
        self.selectedCalendarIDs = Self.cleanedIDs(selectedCalendarIDs)
        self.singleTaskWallModeEnabled = singleTaskWallModeEnabled
        self.shutdownEnabled = shutdownEnabled
        self.shutdownHour = Self.clamp(shutdownHour, 0...23)
        self.shutdownMinute = Self.clamp(shutdownMinute, 0...59)
        self.defaultWriteCalendarID = defaultWriteCalendarID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.autoSystemFocusEnabled = autoSystemFocusEnabled
        self.focusOnShortcutName = Self.cleanedShortcutName(focusOnShortcutName, fallback: Self.defaultFocusOnShortcutName)
        self.focusOffShortcutName = Self.cleanedShortcutName(focusOffShortcutName, fallback: Self.defaultFocusOffShortcutName)
        self.icsSubscriptions = Self.cleanedSubscriptions(icsSubscriptions)
    }

    /// Daily target expressed in seconds.
    public var dailyTargetSeconds: TimeInterval { dailyTargetHours * 3600 }

    /// Weekly target expressed in seconds.
    public var weeklyTargetSeconds: TimeInterval { weeklyTargetHours * 3600 }

    /// Trimmed `researcherName`, or `"研究者"` when blank.
    public var effectiveResearcherName: String {
        trimmedResearcherName.isEmpty ? Self.defaultResearcherName : trimmedResearcherName
    }

    private var trimmedResearcherName: String { researcherName.trimmingCharacters(in: .whitespacesAndNewlines) }

    public var trimmedLabName: String { labName.trimmingCharacters(in: .whitespacesAndNewlines) }

    public var trimmedResearchFocus: String { researchFocus.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// `soundName` if it is one of `availableSoundNames`, otherwise `"Glass"`.
    public var effectiveSoundName: String {
        Self.availableSoundNames.contains(soundName) ? soundName : Self.defaultSoundName
    }

    /// `true` when the sleep/idle prompt is enabled (threshold > 0).
    public var sleepPromptEnabled: Bool { sleepPromptThresholdMinutes > 0 }

    private enum CodingKeys: String, CodingKey {
        case appearanceMode, dailyTargetHours, reminderEnabled, reminderHour, reminderMinute, launchAtLogin
        case researcherName, labName, researchFocus, weeklyTargetHours, menuBarStyle
        case soundEnabled, soundName, globalShortcutEnabled, sleepPromptThresholdMinutes
        case hideDockIcon
        case weeklyFocusDaysTarget, defaultFocusMinutes, quickCaptureShortcutEnabled, focusGuardEnabled
        case distractionAppBundleIDs, gentleWakePromptEnabled, gapMicroActions
        case autoStopUnattendedEnabled, maxSessionHours
        case calendarIntegrationEnabled, selectedCalendarIDs, singleTaskWallModeEnabled
        case shutdownEnabled, shutdownHour, shutdownMinute
        case defaultWriteCalendarID
        case autoSystemFocusEnabled, focusOnShortcutName, focusOffShortcutName
        case icsSubscriptions
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = LabSettings()
        func value<T: Decodable>(_ type: T.Type, _ key: CodingKeys, _ fallback: T) -> T {
            (try? c.decodeIfPresent(type, forKey: key)) ?? fallback
        }
        self.init(
            appearanceMode: value(AppearanceMode.self, .appearanceMode, defaults.appearanceMode),
            dailyTargetHours: value(Double.self, .dailyTargetHours, defaults.dailyTargetHours),
            reminderEnabled: value(Bool.self, .reminderEnabled, defaults.reminderEnabled),
            reminderHour: value(Int.self, .reminderHour, defaults.reminderHour),
            reminderMinute: value(Int.self, .reminderMinute, defaults.reminderMinute),
            launchAtLogin: value(Bool.self, .launchAtLogin, defaults.launchAtLogin),
            researcherName: value(String.self, .researcherName, defaults.researcherName),
            labName: value(String.self, .labName, defaults.labName),
            researchFocus: value(String.self, .researchFocus, defaults.researchFocus),
            weeklyTargetHours: value(Double.self, .weeklyTargetHours, defaults.weeklyTargetHours),
            menuBarStyle: value(MenuBarDisplayStyle.self, .menuBarStyle, defaults.menuBarStyle),
            soundEnabled: value(Bool.self, .soundEnabled, defaults.soundEnabled),
            soundName: value(String.self, .soundName, defaults.soundName),
            globalShortcutEnabled: value(Bool.self, .globalShortcutEnabled, defaults.globalShortcutEnabled),
            sleepPromptThresholdMinutes: value(Int.self, .sleepPromptThresholdMinutes, defaults.sleepPromptThresholdMinutes),
            hideDockIcon: value(Bool.self, .hideDockIcon, defaults.hideDockIcon),
            weeklyFocusDaysTarget: value(Int.self, .weeklyFocusDaysTarget, defaults.weeklyFocusDaysTarget),
            defaultFocusMinutes: value(Int.self, .defaultFocusMinutes, defaults.defaultFocusMinutes),
            quickCaptureShortcutEnabled: value(Bool.self, .quickCaptureShortcutEnabled, defaults.quickCaptureShortcutEnabled),
            focusGuardEnabled: value(Bool.self, .focusGuardEnabled, defaults.focusGuardEnabled),
            distractionAppBundleIDs: value([String].self, .distractionAppBundleIDs, defaults.distractionAppBundleIDs),
            gentleWakePromptEnabled: value(Bool.self, .gentleWakePromptEnabled, defaults.gentleWakePromptEnabled),
            gapMicroActions: value([String].self, .gapMicroActions, defaults.gapMicroActions),
            autoStopUnattendedEnabled: value(Bool.self, .autoStopUnattendedEnabled, defaults.autoStopUnattendedEnabled),
            maxSessionHours: value(Int.self, .maxSessionHours, defaults.maxSessionHours),
            calendarIntegrationEnabled: value(Bool.self, .calendarIntegrationEnabled, defaults.calendarIntegrationEnabled),
            selectedCalendarIDs: value([String].self, .selectedCalendarIDs, defaults.selectedCalendarIDs),
            singleTaskWallModeEnabled: value(Bool.self, .singleTaskWallModeEnabled, defaults.singleTaskWallModeEnabled),
            shutdownEnabled: value(Bool.self, .shutdownEnabled, defaults.shutdownEnabled),
            shutdownHour: value(Int.self, .shutdownHour, defaults.shutdownHour),
            shutdownMinute: value(Int.self, .shutdownMinute, defaults.shutdownMinute),
            defaultWriteCalendarID: value(String.self, .defaultWriteCalendarID, defaults.defaultWriteCalendarID),
            autoSystemFocusEnabled: value(Bool.self, .autoSystemFocusEnabled, defaults.autoSystemFocusEnabled),
            focusOnShortcutName: value(String.self, .focusOnShortcutName, defaults.focusOnShortcutName),
            focusOffShortcutName: value(String.self, .focusOffShortcutName, defaults.focusOffShortcutName),
            // Element-wise lossy decoding: one corrupt entry never drops the others.
            icsSubscriptions: value([Lossy<CalendarSubscription>].self, .icsSubscriptions, []).compactMap(\.value)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(appearanceMode, forKey: .appearanceMode)
        try c.encode(dailyTargetHours, forKey: .dailyTargetHours)
        try c.encode(reminderEnabled, forKey: .reminderEnabled)
        try c.encode(reminderHour, forKey: .reminderHour)
        try c.encode(reminderMinute, forKey: .reminderMinute)
        try c.encode(launchAtLogin, forKey: .launchAtLogin)
        try c.encode(trimmedResearcherName, forKey: .researcherName)
        try c.encode(trimmedLabName, forKey: .labName)
        try c.encode(trimmedResearchFocus, forKey: .researchFocus)
        try c.encode(weeklyTargetHours, forKey: .weeklyTargetHours)
        try c.encode(menuBarStyle, forKey: .menuBarStyle)
        try c.encode(soundEnabled, forKey: .soundEnabled)
        try c.encode(soundName, forKey: .soundName)
        try c.encode(globalShortcutEnabled, forKey: .globalShortcutEnabled)
        try c.encode(sleepPromptThresholdMinutes, forKey: .sleepPromptThresholdMinutes)
        try c.encode(hideDockIcon, forKey: .hideDockIcon)
        try c.encode(weeklyFocusDaysTarget, forKey: .weeklyFocusDaysTarget)
        try c.encode(defaultFocusMinutes, forKey: .defaultFocusMinutes)
        try c.encode(quickCaptureShortcutEnabled, forKey: .quickCaptureShortcutEnabled)
        try c.encode(focusGuardEnabled, forKey: .focusGuardEnabled)
        try c.encode(distractionAppBundleIDs, forKey: .distractionAppBundleIDs)
        try c.encode(gentleWakePromptEnabled, forKey: .gentleWakePromptEnabled)
        try c.encode(gapMicroActions, forKey: .gapMicroActions)
        try c.encode(autoStopUnattendedEnabled, forKey: .autoStopUnattendedEnabled)
        try c.encode(maxSessionHours, forKey: .maxSessionHours)
        try c.encode(calendarIntegrationEnabled, forKey: .calendarIntegrationEnabled)
        try c.encode(selectedCalendarIDs, forKey: .selectedCalendarIDs)
        try c.encode(singleTaskWallModeEnabled, forKey: .singleTaskWallModeEnabled)
        try c.encode(shutdownEnabled, forKey: .shutdownEnabled)
        try c.encode(shutdownHour, forKey: .shutdownHour)
        try c.encode(shutdownMinute, forKey: .shutdownMinute)
        try c.encode(defaultWriteCalendarID, forKey: .defaultWriteCalendarID)
        try c.encode(autoSystemFocusEnabled, forKey: .autoSystemFocusEnabled)
        try c.encode(focusOnShortcutName, forKey: .focusOnShortcutName)
        try c.encode(focusOffShortcutName, forKey: .focusOffShortcutName)
        try c.encode(icsSubscriptions, forKey: .icsSubscriptions)
    }

    static func clampTarget(_ value: Double) -> Double {
        guard value.isFinite else { return defaultDailyTargetHours }
        return min(max(value, dailyTargetRange.lowerBound), dailyTargetRange.upperBound)
    }

    static func clampWeeklyTarget(_ value: Double) -> Double {
        guard value.isFinite else { return defaultWeeklyTargetHours }
        return min(max(value, weeklyTargetRange.lowerBound), weeklyTargetRange.upperBound)
    }

    /// `defaultFocusMinutes` as a countdown timer mode.
    public var defaultFocusMode: FocusTimerMode { .countdown(clamping: defaultFocusMinutes) }

    /// Trimmed, non-empty micro actions, falling back to the built-in list when none remain.
    public var effectiveGapMicroActions: [String] {
        let cleaned = gapMicroActions.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return cleaned.isEmpty ? Self.defaultGapMicroActions : cleaned
    }

    /// Trimmed, non-empty identifiers with duplicates removed (first occurrence kept).
    static func cleanedIDs(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// Valid (normalized) subscriptions, unique by `id` and canonical URL (first kept), capped at the maximum.
    static func cleanedSubscriptions(_ items: [CalendarSubscription]) -> [CalendarSubscription] {
        var seenIDs = Set<UUID>()
        var seenURLs = Set<String>()
        var out: [CalendarSubscription] = []
        for item in items {
            guard out.count < CalendarSubscription.maxSubscriptions else { break }
            guard let normalized = CalendarSubscription.normalizeURL(item.urlString) else { continue }
            let key = CalendarSubscription.canonicalURLKey(normalized)
            guard !seenIDs.contains(item.id), !seenURLs.contains(key) else { continue }
            seenIDs.insert(item.id)
            seenURLs.insert(key)
            var copy = item
            copy.urlString = normalized
            out.append(copy)
        }
        return out
    }

    /// Trimmed shortcut name, or `fallback` when blank.
    static func cleanedShortcutName(_ name: String, fallback: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : trimmed
    }

    static func clamp(_ value: Int, _ range: ClosedRange<Int>) -> Int {
        min(max(value, range.lowerBound), range.upperBound)
    }
}
