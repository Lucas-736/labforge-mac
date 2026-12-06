import Foundation

public enum LabStoreError: Error, LocalizedError, Sendable, Equatable {
    case invalidSessionRange
    case corruptedData(String)
    case unsupportedSchemaVersion(Int)
    case ioFailure(String)

    public var errorDescription: String? {
        switch self {
        case .invalidSessionRange: return "结束时间必须晚于开始时间。"
        case .corruptedData(let detail): return "数据文件已损坏或格式不正确：\(detail)"
        case .unsupportedSchemaVersion(let v): return "不支持的数据版本 \(v)（当前版本 \(LabStoreData.currentSchemaVersion)），请升级 LabForge。"
        case .ioFailure(let detail): return "读写数据文件失败：\(detail)"
        }
    }
}

/// JSON persistence for `LabStoreData`. Stateless apart from the file URL, so it is `Sendable`.
///
/// Dates are encoded as ISO 8601 strings with millisecond precision (UTC); decoding also accepts
/// ISO 8601 without fractional seconds.
public struct LabPersistenceStore: Sendable {
    public let fileURL: URL

    /// `~/Library/Application Support/LabForge/records.json`
    public static var defaultFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("LabForge", isDirectory: true).appendingPathComponent("records.json")
    }

    public init(fileURL: URL = LabPersistenceStore.defaultFileURL) {
        self.fileURL = fileURL
    }

    // MARK: File IO

    /// Returns `LabStoreData()` when the file does not exist yet.
    public func load() throws -> LabStoreData {
        let raw: Data
        do {
            raw = try Data(contentsOf: fileURL)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return LabStoreData()
        } catch {
            throw LabStoreError.ioFailure(error.localizedDescription)
        }
        return try validatedData(from: decode(raw))
    }

    /// Creates parent directories and writes pretty-printed JSON atomically.
    public func save(_ data: LabStoreData) throws {
        let encoded = try exportJSONData(from: data)
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoded.write(to: fileURL, options: .atomic)
        } catch {
            throw LabStoreError.ioFailure(error.localizedDescription)
        }
    }

    // MARK: Import / Export

    public func exportJSONData(from data: LabStoreData) throws -> Data {
        do { return try Self.makeEncoder().encode(data) } catch { throw LabStoreError.corruptedData(error.localizedDescription) }
    }

    /// Result of decoding an imported backup, including how many malformed planning entries were skipped.
    public struct ImportedBackup: Sendable, Equatable {
        public var data: LabStoreData
        public var skippedEntries: Int

        public init(data: LabStoreData, skippedEntries: Int) {
            self.data = data
            self.skippedEntries = skippedEntries
        }
    }

    /// Decodes and validates imported JSON:
    /// - `schemaVersion` must be `1...currentSchemaVersion`;
    /// - any session with `endTime < startTime` throws `invalidSessionRange`;
    /// - session IDs must be unique;
    /// - top-level collection types must match expected JSON arrays/objects;
    /// - multiple active sessions are repaired (newest kept, older ones closed);
    /// - duplicate task / spark note IDs are collapsed and daily 3-core-task caps are enforced.
    public func decodeImportedJSON(_ rawData: Data) throws -> LabStoreData {
        try decodeImportedJSONWithReport(rawData).data
    }

    /// Like `decodeImportedJSON`, also reporting how many malformed elements inside `tasks`,
    /// `sparkNotes`, `dailyReflections`, or `manualEvents` were skipped.
    public func decodeImportedJSONWithReport(_ rawData: Data) throws -> ImportedBackup {
        let rawDecoded = try decode(rawData)
        let data = try validatedData(from: rawDecoded)
        let rawObject = (try? JSONSerialization.jsonObject(with: rawData)) as? [String: Any]
        if data == LabStoreData() {
            guard LabStoreData.CodingKeys.allCases.contains(where: { rawObject?[$0.rawValue] != nil }) else {
                throw LabStoreError.corruptedData("找不到 LabForge 备份字段")
            }
        }
        let rawTaskCount = (rawObject?["tasks"] as? [Any])?.count ?? 0
        let rawNoteCount = (rawObject?["sparkNotes"] as? [Any])?.count ?? 0
        let rawReflectionCount = (rawObject?["dailyReflections"] as? [String: Any])?.count ?? 0
        let rawEventCount = (rawObject?["manualEvents"] as? [Any])?.count ?? 0
        let skipped = max(0, rawTaskCount - rawDecoded.tasks.count)
            + max(0, rawNoteCount - rawDecoded.sparkNotes.count)
            + max(0, rawReflectionCount - rawDecoded.dailyReflections.count)
            + max(0, rawEventCount - rawDecoded.manualEvents.count)
        return ImportedBackup(data: data, skippedEntries: skipped)
    }

    private func validatedData(from data: LabStoreData) throws -> LabStoreData {
        try checkSchema(data)
        var ids = Set<UUID>()
        for session in data.sessions {
            guard ids.insert(session.id).inserted else {
                throw LabStoreError.corruptedData("重复的记录 ID：\(session.id)")
            }
            if let end = session.endTime, end < session.startTime { throw LabStoreError.invalidSessionRange }
        }
        return Self.enforceDailyFocusCap(Self.deduplicatePlanning(Self.normalizeActiveSessions(data)))
    }

    /// Merges `imported` into `existing`: sessions deduplicated by `id` (newer `updatedAt` wins, ties keep
    /// existing), non-empty imported daily goals override, existing settings are kept, and at most one
    /// session remains active. Sessions are returned sorted by `startTime`.
    ///
    /// v1.2 collections: tasks merge by `id` (newer `updatedAt` wins, ties keep existing); reflections
    /// merge by `dateKey` (newer `updatedAt` wins, ties keep existing); spark notes merge by `id`
    /// (a resolved note beats an unresolved one, otherwise newer `createdAt` wins, ties keep existing).
    /// Tasks are sorted by `createdAt`, spark notes by `createdAt`.
    ///
    /// v1.3 manual events merge by `id` (imported replaces existing), keeping only `.manual` entries,
    /// sorted by `(startTime, endTime, id)`.
    public func merge(imported: LabStoreData, into existing: LabStoreData) -> LabStoreData {
        var byID: [UUID: LabSession] = [:]
        for s in existing.sessions { byID[s.id] = s }
        for s in imported.sessions {
            if let current = byID[s.id], current.updatedAt >= s.updatedAt { continue }
            byID[s.id] = s
        }
        var goals = existing.dailyGoals
        for (key, goal) in imported.dailyGoals where !goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            goals[key] = goal
        }
        let sessions = byID.values.sorted { ($0.startTime, $0.id.uuidString) < ($1.startTime, $1.id.uuidString) }

        var tasksByID: [UUID: TaskItem] = [:]
        for t in existing.tasks where tasksByID[t.id].map({ $0.updatedAt < t.updatedAt }) ?? true { tasksByID[t.id] = t }
        for t in imported.tasks {
            if let current = tasksByID[t.id], current.updatedAt >= t.updatedAt { continue }
            tasksByID[t.id] = t
        }

        var reflections = existing.dailyReflections
        for (key, r) in imported.dailyReflections {
            if let current = reflections[key], current.updatedAt >= r.updatedAt { continue }
            var copy = r
            copy.dateKey = key
            reflections[key] = copy
        }

        var notesByID: [UUID: SparkNote] = [:]
        for n in existing.sparkNotes where notesByID[n.id].map({ Self.sparkNote(n, beats: $0) }) ?? true { notesByID[n.id] = n }
        for n in imported.sparkNotes {
            if let current = notesByID[n.id], !Self.sparkNote(n, beats: current) { continue }
            notesByID[n.id] = n
        }

        let merged = LabStoreData(schemaVersion: LabStoreData.currentSchemaVersion, sessions: sessions,
                                  dailyGoals: goals, settings: existing.settings,
                                  tasks: Self.sortedTasks(Array(tasksByID.values)),
                                  dailyReflections: reflections,
                                  sparkNotes: Self.sortedNotes(Array(notesByID.values)),
                                  manualEvents: Self.mergedManualEvents(existing.manualEvents, imported.manualEvents))
        return Self.enforceDailyFocusCap(Self.normalizeActiveSessions(merged))
    }

    /// Throws `invalidSessionRange` when `endTime` is set and not after `startTime`.
    public func validateSession(startTime: Date, endTime: Date?) throws {
        if let end = endTime, end <= startTime { throw LabStoreError.invalidSessionRange }
    }

    // MARK: Helpers

    /// Keeps only the newest (by `startTime`) active session; older ones are closed at their
    /// `updatedAt` when that is after `startTime`, otherwise at `startTime`.
    public static func normalizeActiveSessions(_ data: LabStoreData) -> LabStoreData {
        let active = data.sessions.filter(\.isActive)
        guard active.count > 1, let keep = active.max(by: { $0.startTime < $1.startTime }) else { return data }
        var out = data
        out.sessions = data.sessions.map { s in
            guard s.isActive, s.id != keep.id else { return s }
            var closed = s
            closed.endTime = s.updatedAt > s.startTime ? s.updatedAt : s.startTime
            return closed
        }
        return out
    }

    /// Collapses duplicate task IDs (newest `updatedAt` kept) and spark note IDs (resolved, then newest
    /// `createdAt` kept) and aligns each reflection's `dateKey` with its dictionary key. Original order
    /// is preserved (first occurrence position) when there are no duplicates.
    ///
    /// Manual events are deduplicated by `id` (last occurrence wins), restricted to `.manual`
    /// entries, and sorted by `(startTime, endTime, id)`.
    public static func deduplicatePlanning(_ data: LabStoreData) -> LabStoreData {
        var out = data
        var taskIndex: [UUID: Int] = [:]
        var tasks: [TaskItem] = []
        for t in data.tasks {
            if let i = taskIndex[t.id] {
                if tasks[i].updatedAt < t.updatedAt { tasks[i] = t }
            } else {
                taskIndex[t.id] = tasks.count
                tasks.append(t)
            }
        }
        out.tasks = tasks

        var noteIndex: [UUID: Int] = [:]
        var notes: [SparkNote] = []
        for n in data.sparkNotes {
            if let i = noteIndex[n.id] {
                if sparkNote(n, beats: notes[i]) { notes[i] = n }
            } else {
                noteIndex[n.id] = notes.count
                notes.append(n)
            }
        }
        out.sparkNotes = notes

        for (key, r) in data.dailyReflections where r.dateKey != key {
            var copy = r
            copy.dateKey = key
            out.dailyReflections[key] = copy
        }
        out.manualEvents = mergedManualEvents(data.manualEvents, [])
        return out
    }

    /// Union by `id` (later entries replace earlier ones), `.manual` only, sorted by `(startTime, endTime, id)`.
    static func mergedManualEvents(_ existing: [HardEvent], _ imported: [HardEvent]) -> [HardEvent] {
        var byID: [String: HardEvent] = [:]
        for e in existing + imported where e.source == .manual { byID[e.id] = e }
        return byID.values.sorted { ($0.startTime, $0.endTime, $0.id) < ($1.startTime, $1.endTime, $1.id) }
    }

    /// Ensures no calendar day has more than `TaskPlanningEngine.maxDailyFocusTasks` (3) core tasks.
    /// Excess tasks keep their `plannedDateKey` and `timeBox` intact; only `isDailyFocus` is cleared.
    public static func enforceDailyFocusCap(_ data: LabStoreData) -> LabStoreData {
        var datesWithCore = Set<String>()
        for t in data.tasks where t.isDailyFocus {
            if let key = t.plannedDateKey { datesWithCore.insert(key) }
        }
        guard !datesWithCore.isEmpty else { return data }

        var demotedIDs = Set<UUID>()
        for key in datesWithCore {
            let ordered = TaskPlanningEngine.dailyFocusTasks(in: data.tasks, forDateKey: key)
            if ordered.count > TaskPlanningEngine.maxDailyFocusTasks {
                for excess in ordered.dropFirst(TaskPlanningEngine.maxDailyFocusTasks) {
                    demotedIDs.insert(excess.id)
                }
            }
        }
        guard !demotedIDs.isEmpty else { return data }
        var out = data
        for i in out.tasks.indices where demotedIDs.contains(out.tasks[i].id) {
            out.tasks[i].isDailyFocus = false
        }
        return out
    }

    /// `true` when `candidate` should replace `current` (same id): resolved beats unresolved,
    /// otherwise strictly newer `createdAt` wins.
    static func sparkNote(_ candidate: SparkNote, beats current: SparkNote) -> Bool {
        if candidate.isResolved != current.isResolved { return candidate.isResolved }
        return candidate.createdAt > current.createdAt
    }

    static func sortedTasks(_ tasks: [TaskItem]) -> [TaskItem] {
        tasks.sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
    }

    static func sortedNotes(_ notes: [SparkNote]) -> [SparkNote] {
        notes.sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
    }

    private func decode(_ raw: Data) throws -> LabStoreData {
        do {
            return try Self.makeDecoder().decode(LabStoreData.self, from: raw)
        } catch {
            throw LabStoreError.corruptedData(String(describing: error))
        }
    }

    private func checkSchema(_ data: LabStoreData) throws {
        guard data.schemaVersion >= 1 else { throw LabStoreError.corruptedData("schemaVersion \(data.schemaVersion)") }
        guard data.schemaVersion <= LabStoreData.currentSchemaVersion else {
            throw LabStoreError.unsupportedSchemaVersion(data.schemaVersion)
        }
    }

    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, enc in
            var c = enc.singleValueContainer()
            try c.encode(iso8601String(date))
        }
        return encoder
    }

    /// ISO 8601 UTC with milliseconds, rounded to the nearest millisecond so that decoding and
    /// re-encoding is stable (formatting the raw `Double` can truncate e.g. `.124` to `.123`).
    static func iso8601String(_ date: Date) -> String {
        let totalMillis = (date.timeIntervalSince1970 * 1000).rounded()
        let seconds = (totalMillis / 1000).rounded(.down)
        let millis = Int(totalMillis - seconds * 1000)
        let base = Date(timeIntervalSince1970: seconds).formatted(Date.ISO8601FormatStyle())
        guard base.hasSuffix("Z") else { return date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }
        return base.dropLast() + "." + String(format: "%03d", millis) + "Z"
    }

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { dec in
            let c = try dec.singleValueContainer()
            let string = try c.decode(String.self)
            if let d = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(string) { return d }
            if let d = try? Date.ISO8601FormatStyle().parse(string) { return d }
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Invalid ISO 8601 date: \(string)")
        }
        return decoder
    }
}
