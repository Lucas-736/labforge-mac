import Foundation

// MARK: - Focus timer mode

/// How a focus session is timed: open-ended (count up) or a countdown of `1...180` minutes.
///
/// Build countdowns with `FocusTimerMode.countdown(clamping:)` (or decode them) to get a clamped
/// value; `minutes` / `durationSeconds` always report a clamped duration even for a raw case.
/// JSON shape: `{"kind":"openEnded"}` or `{"kind":"countdown","minutes":25}`. Unknown kinds decode
/// as `.openEnded`.
public enum FocusTimerMode: Codable, Sendable, Equatable, Hashable {
    case openEnded
    case countdown(minutes: Int)

    public static let countdownRange: ClosedRange<Int> = 1...180

    /// 15 分钟起步 — the anti-anxiety default.
    public static let fifteen: FocusTimerMode = .countdown(minutes: 15)
    public static let pomodoro: FocusTimerMode = .countdown(minutes: 25)
    public static let deep: FocusTimerMode = .countdown(minutes: 45)

    /// Presets in display order: 15m 起步, 25m 番茄, 45m 深度, 自由.
    public static let presets: [FocusTimerMode] = [.fifteen, .pomodoro, .deep, .openEnded]

    /// A countdown with `minutes` clamped to `1...180`.
    public static func countdown(clamping minutes: Int) -> FocusTimerMode {
        .countdown(minutes: min(max(minutes, countdownRange.lowerBound), countdownRange.upperBound))
    }

    /// Same mode with its minutes clamped to `1...180`.
    public var normalized: FocusTimerMode {
        switch self {
        case .openEnded: return .openEnded
        case .countdown(let m): return .countdown(clamping: m)
        }
    }

    /// Clamped countdown minutes, or `nil` when open-ended.
    public var minutes: Int? {
        guard case .countdown(let m) = self else { return nil }
        return min(max(m, Self.countdownRange.lowerBound), Self.countdownRange.upperBound)
    }

    /// Countdown length in seconds, or `nil` when open-ended.
    public var durationSeconds: TimeInterval? { minutes.map { TimeInterval($0) * 60 } }

    public var isCountdown: Bool { minutes != nil }

    /// Short label, e.g. "15m 起步", "25m 番茄", "45m 深度", "自由", or "30m" for other countdowns.
    public var title: String {
        switch minutes {
        case nil: return "自由"
        case 15?: return "15m 起步"
        case 25?: return "25m 番茄"
        case 45?: return "45m 深度"
        case let m?: return "\(m)m"
        }
    }

    private enum CodingKeys: String, CodingKey { case kind, minutes }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = (try? c.decodeIfPresent(String.self, forKey: .kind)) ?? "openEnded"
        if kind == "countdown", let m = (try? c.decodeIfPresent(Int.self, forKey: .minutes)) ?? nil {
            self = .countdown(clamping: m)
        } else {
            self = .openEnded
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch normalized {
        case .openEnded:
            try c.encode("openEnded", forKey: .kind)
        case .countdown(let m):
            try c.encode("countdown", forKey: .kind)
            try c.encode(m, forKey: .minutes)
        }
    }
}

// MARK: - Eisenhower quadrant

/// Eisenhower matrix quadrant. Unknown raw values decode as `.importantNotUrgent`.
public enum EisenhowerQuadrant: String, Codable, Sendable, CaseIterable, Identifiable {
    case urgentImportant
    case importantNotUrgent
    case urgentNotImportant
    case neither

    public var id: String { rawValue }

    public static let `default`: EisenhowerQuadrant = .importantNotUrgent

    public var title: String {
        switch self {
        case .urgentImportant: return "重要且紧急"
        case .importantNotUrgent: return "重要不紧急"
        case .urgentNotImportant: return "紧急不重要"
        case .neither: return "暂缓 / 清理"
        }
    }

    public var shortTitle: String {
        switch self {
        case .urgentImportant: return "立即做"
        case .importantNotUrgent: return "巅峰主战场"
        case .urgentNotImportant: return "批次快清"
        case .neither: return "先放一边"
        }
    }

    public var subtitle: String {
        switch self {
        case .urgentImportant: return "优先处理的关键要事"
        case .importantNotUrgent: return "带来长期复利的核心正事"
        case .urgentNotImportant: return "快速处理或合并解决"
        case .neither: return "不必占用今日黄金精力"
        }
    }

    /// SF Symbol name.
    public var symbolName: String {
        switch self {
        case .urgentImportant: return "flame"
        case .importantNotUrgent: return "star"
        case .urgentNotImportant: return "bolt"
        case .neither: return "tray"
        }
    }

    /// Q1 = 0 … Q4 = 3.
    public var sortOrder: Int {
        switch self {
        case .urgentImportant: return 0
        case .importantNotUrgent: return 1
        case .urgentNotImportant: return 2
        case .neither: return 3
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = EisenhowerQuadrant(rawValue: raw) ?? .default
    }
}

// MARK: - Time box slot

/// Energy-based time box for the day. Unknown raw values decode as `.peakCreativity`.
public enum TimeBoxSlot: String, Codable, Sendable, CaseIterable, Identifiable {
    case peakCreativity
    case steadyExecution
    case eveningReview

    public var id: String { rawValue }

    public static let `default`: TimeBoxSlot = .peakCreativity

    public var title: String {
        switch self {
        case .peakCreativity: return "清醒高峰"
        case .steadyExecution: return "平稳执行"
        case .eveningReview: return "晚间轻缓"
        }
    }

    public var subtitle: String {
        switch self {
        case .peakCreativity: return "主打创造力 · 醒来最清醒时推核心难事"
        case .steadyExecution: return "主打执行力 · 处理推进与常规事务"
        case .eveningReview: return "主打轻松收尾与复盘"
        }
    }

    /// SF Symbol name.
    public var symbolName: String {
        switch self {
        case .peakCreativity: return "sparkles"
        case .steadyExecution: return "hammer"
        case .eveningReview: return "moon"
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = TimeBoxSlot(rawValue: raw) ?? .default
    }
}

// MARK: - Task substep

public struct TaskSubstep: Codable, Sendable, Equatable, Hashable, Identifiable {
    public static let estimatedMinutesRange: ClosedRange<Int> = 5...180

    public var id: UUID
    public var title: String
    public var isCompleted: Bool
    /// Optional planned focus length for this step (clamped to `5...180`). `nil` in legacy data.
    public var estimatedMinutes: Int? {
        didSet { if let m = estimatedMinutes, !Self.estimatedMinutesRange.contains(m) { estimatedMinutes = Self.clamp(m) } }
    }

    public init(id: UUID = UUID(), title: String, isCompleted: Bool = false, estimatedMinutes: Int? = nil) {
        self.id = id
        self.title = title
        self.isCompleted = isCompleted
        self.estimatedMinutes = estimatedMinutes.map(Self.clamp)
    }

    private enum CodingKeys: String, CodingKey { case id, title, isCompleted, estimatedMinutes }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        self.title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
        self.isCompleted = (try? c.decodeIfPresent(Bool.self, forKey: .isCompleted)) ?? false
        self.estimatedMinutes = ((try? c.decodeIfPresent(Int.self, forKey: .estimatedMinutes)) ?? nil).map(Self.clamp)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(isCompleted, forKey: .isCompleted)
        try c.encodeIfPresent(estimatedMinutes, forKey: .estimatedMinutes)
    }

    static func clamp(_ value: Int) -> Int {
        min(max(value, estimatedMinutesRange.lowerBound), estimatedMinutesRange.upperBound)
    }
}

// MARK: - Task item

/// A planned piece of research work placed on the Eisenhower matrix and (optionally) a day's time box.
///
/// `suggestedMinutes` is always clamped to `5...180` and `substeps` never exceeds `maxSubsteps`.
/// Decoding is resilient: only `id` is required; every other field falls back to its default.
public struct TaskItem: Codable, Sendable, Equatable, Hashable, Identifiable {
    /// Enough to split a 2–3h task into 25m/30m/45m rounds without becoming an endless checklist.
    public static let maxSubsteps = 6
    public static let suggestedMinutesRange: ClosedRange<Int> = 5...180
    public static let estimatedTotalMinutesRange: ClosedRange<Int> = 15...480

    public var id: UUID
    public var title: String
    public var notes: String
    public var quadrant: EisenhowerQuadrant
    public var timeBox: TimeBoxSlot?
    public var category: SessionCategory
    /// Clamped to `5...180`.
    public var suggestedMinutes: Int {
        didSet { suggestedMinutes = Self.clampMinutes(suggestedMinutes) }
    }
    /// At most `maxSubsteps` entries.
    public var substeps: [TaskSubstep] {
        didSet { if substeps.count > Self.maxSubsteps { substeps = Array(substeps.prefix(Self.maxSubsteps)) } }
    }
    /// Optional whole-task estimate (clamped to `15...480`), e.g. 120 for a 2h core task.
    public var estimatedTotalMinutes: Int? {
        didSet {
            if let m = estimatedTotalMinutes, !Self.estimatedTotalMinutesRange.contains(m) {
                estimatedTotalMinutes = Self.clampTotal(m)
            }
        }
    }
    public var isCompleted: Bool
    public var completedAt: Date?
    /// `yyyy-MM-dd` day the task is planned for (see `CalendarDayHelper.dateKey`).
    public var plannedDateKey: String?
    /// One of the (at most 3) core tasks of `plannedDateKey`.
    public var isDailyFocus: Bool
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        title: String,
        notes: String = "",
        quadrant: EisenhowerQuadrant = .importantNotUrgent,
        timeBox: TimeBoxSlot? = nil,
        category: SessionCategory = .experiment,
        suggestedMinutes: Int = 15,
        substeps: [TaskSubstep] = [],
        estimatedTotalMinutes: Int? = nil,
        isCompleted: Bool = false,
        completedAt: Date? = nil,
        plannedDateKey: String? = nil,
        isDailyFocus: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.notes = notes
        self.quadrant = quadrant
        self.timeBox = timeBox
        self.category = category
        self.suggestedMinutes = Self.clampMinutes(suggestedMinutes)
        self.substeps = Array(substeps.prefix(Self.maxSubsteps))
        self.estimatedTotalMinutes = estimatedTotalMinutes.map(Self.clampTotal)
        self.isCompleted = isCompleted
        self.completedAt = completedAt
        self.plannedDateKey = plannedDateKey
        self.isDailyFocus = isDailyFocus
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }

    /// Trimmed title.
    public var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Completed substeps / total substeps (0 when there are none).
    public var substepProgress: Double {
        substeps.isEmpty ? 0 : Double(substeps.filter(\.isCompleted).count) / Double(substeps.count)
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, notes, quadrant, timeBox, category, suggestedMinutes, substeps, estimatedTotalMinutes
        case isCompleted, completedAt, plannedDateKey, isDailyFocus, createdAt, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ type: T.Type, _ key: CodingKeys) -> T? {
            (try? c.decodeIfPresent(type, forKey: key)) ?? nil
        }
        let created = value(Date.self, .createdAt) ?? value(Date.self, .updatedAt) ?? Date(timeIntervalSince1970: 0)
        let key = value(String.self, .plannedDateKey).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        self.init(
            id: try c.decode(UUID.self, forKey: .id),
            title: value(String.self, .title) ?? "",
            notes: value(String.self, .notes) ?? "",
            quadrant: value(EisenhowerQuadrant.self, .quadrant) ?? .default,
            timeBox: value(TimeBoxSlot.self, .timeBox),
            category: value(SessionCategory.self, .category) ?? .default,
            suggestedMinutes: value(Int.self, .suggestedMinutes) ?? 15,
            substeps: value([TaskSubstep].self, .substeps) ?? [],
            estimatedTotalMinutes: value(Int.self, .estimatedTotalMinutes),
            isCompleted: value(Bool.self, .isCompleted) ?? false,
            completedAt: value(Date.self, .completedAt),
            plannedDateKey: (key?.isEmpty ?? true) ? nil : key,
            isDailyFocus: value(Bool.self, .isDailyFocus) ?? false,
            createdAt: created,
            updatedAt: value(Date.self, .updatedAt) ?? created
        )
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(notes, forKey: .notes)
        try c.encode(quadrant, forKey: .quadrant)
        try c.encodeIfPresent(timeBox, forKey: .timeBox)
        try c.encode(category, forKey: .category)
        try c.encode(suggestedMinutes, forKey: .suggestedMinutes)
        try c.encode(substeps, forKey: .substeps)
        try c.encodeIfPresent(estimatedTotalMinutes, forKey: .estimatedTotalMinutes)
        try c.encode(isCompleted, forKey: .isCompleted)
        try c.encodeIfPresent(completedAt, forKey: .completedAt)
        try c.encodeIfPresent(plannedDateKey, forKey: .plannedDateKey)
        try c.encode(isDailyFocus, forKey: .isDailyFocus)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(updatedAt, forKey: .updatedAt)
    }

    static func clampMinutes(_ value: Int) -> Int {
        min(max(value, suggestedMinutesRange.lowerBound), suggestedMinutesRange.upperBound)
    }

    static func clampTotal(_ value: Int) -> Int {
        min(max(value, estimatedTotalMinutesRange.lowerBound), estimatedTotalMinutesRange.upperBound)
    }
}

// MARK: - Daily reflection

/// Morning intention + evening review for one `yyyy-MM-dd` day.
public struct DailyReflection: Codable, Sendable, Equatable, Hashable {
    public var dateKey: String
    public var morningIntention: String
    public var eveningReview: String
    /// 明天醒来第一件 15 分钟小事。
    public var tomorrowFirstStep: String
    public var updatedAt: Date

    public init(dateKey: String, morningIntention: String = "", eveningReview: String = "",
                tomorrowFirstStep: String = "", updatedAt: Date = Date()) {
        self.dateKey = dateKey
        self.morningIntention = morningIntention
        self.eveningReview = eveningReview
        self.tomorrowFirstStep = tomorrowFirstStep
        self.updatedAt = updatedAt
    }

    /// `true` when every text field is blank.
    public var isEmpty: Bool {
        [morningIntention, eveningReview, tomorrowFirstStep]
            .allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private enum CodingKeys: String, CodingKey {
        case dateKey, morningIntention, eveningReview, tomorrowFirstStep, updatedAt
    }

    /// Missing `dateKey` decodes as `""` (`LabStoreData` repairs it from the dictionary key).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ type: T.Type, _ key: CodingKeys) -> T? {
            (try? c.decodeIfPresent(type, forKey: key)) ?? nil
        }
        self.init(dateKey: value(String.self, .dateKey) ?? "",
                  morningIntention: value(String.self, .morningIntention) ?? "",
                  eveningReview: value(String.self, .eveningReview) ?? "",
                  tomorrowFirstStep: value(String.self, .tomorrowFirstStep) ?? "",
                  updatedAt: value(Date.self, .updatedAt) ?? Date(timeIntervalSince1970: 0))
    }
}

// MARK: - Spark note

/// A distracting thought captured mid-focus ("灵感暂存"), to be resolved or turned into a task later.
public struct SparkNote: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: UUID
    public var text: String
    public var createdAt: Date
    public var isResolved: Bool
    public var resolvedAt: Date?

    public init(id: UUID = UUID(), text: String, createdAt: Date = Date(), isResolved: Bool = false, resolvedAt: Date? = nil) {
        self.id = id
        self.text = text
        self.createdAt = createdAt
        self.isResolved = isResolved
        self.resolvedAt = resolvedAt
    }

    private enum CodingKeys: String, CodingKey { case id, text, createdAt, isResolved, resolvedAt }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ type: T.Type, _ key: CodingKeys) -> T? {
            (try? c.decodeIfPresent(type, forKey: key)) ?? nil
        }
        self.init(id: try c.decode(UUID.self, forKey: .id),
                  text: value(String.self, .text) ?? "",
                  createdAt: value(Date.self, .createdAt) ?? Date(timeIntervalSince1970: 0),
                  isResolved: value(Bool.self, .isResolved) ?? false,
                  resolvedAt: value(Date.self, .resolvedAt))
    }
}
