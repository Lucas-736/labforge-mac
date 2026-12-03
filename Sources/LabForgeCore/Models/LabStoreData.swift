import Foundation

/// Root document persisted to `records.json`.
///
/// v1.2 adds `tasks`, `dailyReflections` and `sparkNotes` as optional keys (schema version stays 1).
/// These collections decode element-wise: a malformed entry is skipped instead of failing the file.
public struct LabStoreData: Codable, Sendable, Equatable, Hashable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var sessions: [LabSession]
    /// Daily goals keyed by `yyyy-MM-dd` (see `CalendarDayHelper.dateKey`).
    public var dailyGoals: [String: String]
    public var settings: LabSettings
    /// v1.2 planned tasks (Eisenhower matrix / daily focus / time boxes).
    public var tasks: [TaskItem]
    /// v1.2 reflections keyed by `yyyy-MM-dd`; each value's `dateKey` matches its key.
    public var dailyReflections: [String: DailyReflection]
    /// v1.2 thoughts captured during focus.
    public var sparkNotes: [SparkNote]
    /// v1.3 manually entered hard (fixed-time) events. System-calendar events are never persisted.
    public var manualEvents: [HardEvent] = []

    public init(
        schemaVersion: Int = LabStoreData.currentSchemaVersion,
        sessions: [LabSession] = [],
        dailyGoals: [String: String] = [:],
        settings: LabSettings = LabSettings(),
        tasks: [TaskItem] = [],
        dailyReflections: [String: DailyReflection] = [:],
        sparkNotes: [SparkNote] = [],
        manualEvents: [HardEvent] = []
    ) {
        self.schemaVersion = schemaVersion
        self.sessions = sessions
        self.dailyGoals = dailyGoals
        self.settings = settings
        self.tasks = tasks
        self.dailyReflections = dailyReflections
        self.sparkNotes = sparkNotes
        self.manualEvents = manualEvents
    }

    /// The currently running session (newest by `startTime` if, unexpectedly, several exist).
    public var activeSession: LabSession? {
        sessions.filter(\.isActive).max { $0.startTime < $1.startTime }
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case schemaVersion, sessions, dailyGoals, settings
        case tasks, dailyReflections, sparkNotes
        case manualEvents
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? LabStoreData.currentSchemaVersion
        self.sessions = try c.decodeIfPresent([LabSession].self, forKey: .sessions) ?? []
        self.dailyGoals = try c.decodeIfPresent([String: String].self, forKey: .dailyGoals) ?? [:]
        self.settings = try c.decodeIfPresent(LabSettings.self, forKey: .settings) ?? LabSettings()
        // Validate top-level container types strictly (reject e.g. `"tasks": "oops"`),
        // while tolerating malformed individual elements inside valid arrays/dictionaries.
        let decodedTasks = try c.decodeIfPresent([Lossy<TaskItem>].self, forKey: .tasks) ?? []
        self.tasks = decodedTasks.compactMap(\.value)
        let decodedNotes = try c.decodeIfPresent([Lossy<SparkNote>].self, forKey: .sparkNotes) ?? []
        self.sparkNotes = decodedNotes.compactMap(\.value)
        let decodedEvents = try c.decodeIfPresent([Lossy<HardEvent>].self, forKey: .manualEvents) ?? []
        self.manualEvents = decodedEvents.compactMap(\.value)
        let reflections = try c.decodeIfPresent([String: Lossy<DailyReflection>].self, forKey: .dailyReflections) ?? [:]
        var repaired: [String: DailyReflection] = [:]
        for (key, entry) in reflections {
            guard var r = entry.value else { continue }
            r.dateKey = key
            repaired[key] = r
        }
        self.dailyReflections = repaired
    }
}

/// Decodes `T` or yields `nil` without failing the enclosing container.
private struct Lossy<T: Decodable & Sendable>: Decodable, Sendable {
    let value: T?

    init(from decoder: Decoder) throws {
        value = try? T(from: decoder)
    }
}
