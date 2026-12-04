import Foundation

/// A single lab check-in session. `endTime == nil` means the session is still running.
public struct LabSession: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: UUID
    public var startTime: Date
    public var endTime: Date?
    public var goal: String
    public var notes: String
    public var isManualEntry: Bool
    /// Kind of work. Missing / unknown values in older files decode as `.experiment`.
    public var category: SessionCategory
    /// v1.2 planned countdown minutes for this session (clamped to `1...180` when present).
    public var plannedFocusMinutes: Int?
    /// v1.2 active countdown deadline (cleared once completed, extended, or closed).
    public var plannedCountdownEnd: Date?
    /// v1.2 linked `TaskItem.id` when started from a planned/matrix task.
    public var focusTaskID: UUID?
    /// v1.3 linked `TaskSubstep.id` when focusing one round/step of a split task.
    public var focusSubstepID: UUID?
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        startTime: Date,
        endTime: Date? = nil,
        goal: String = "",
        notes: String = "",
        isManualEntry: Bool = false,
        category: SessionCategory = .experiment,
        plannedFocusMinutes: Int? = nil,
        plannedCountdownEnd: Date? = nil,
        focusTaskID: UUID? = nil,
        focusSubstepID: UUID? = nil,
        createdAt: Date? = nil,
        updatedAt: Date? = nil
    ) {
        self.id = id
        self.startTime = startTime
        self.endTime = endTime
        self.goal = goal
        self.notes = notes
        self.isManualEntry = isManualEntry
        self.category = category
        self.plannedFocusMinutes = plannedFocusMinutes.map { FocusTimerMode.countdown(clamping: $0).minutes ?? $0 }
        self.plannedCountdownEnd = plannedCountdownEnd
        self.focusTaskID = focusTaskID
        self.focusSubstepID = focusSubstepID
        let created = createdAt ?? startTime
        self.createdAt = created
        self.updatedAt = updatedAt ?? created
    }

    private enum CodingKeys: String, CodingKey {
        case id, startTime, endTime, goal, notes, isManualEntry, category
        case plannedFocusMinutes, plannedCountdownEnd, focusTaskID, focusSubstepID
        case createdAt, updatedAt
    }

    /// v1 fields keep their original strictness; `category` (v1.1) and v1.2 focus metadata are
    /// optional and degrade safely when missing or malformed.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.startTime = try c.decode(Date.self, forKey: .startTime)
        self.endTime = try c.decodeIfPresent(Date.self, forKey: .endTime)
        self.goal = try c.decode(String.self, forKey: .goal)
        self.notes = try c.decode(String.self, forKey: .notes)
        self.isManualEntry = try c.decode(Bool.self, forKey: .isManualEntry)
        self.category = (try? c.decodeIfPresent(SessionCategory.self, forKey: .category)) ?? .experiment
        let rawMinutes = (try? c.decodeIfPresent(Int.self, forKey: .plannedFocusMinutes)) ?? nil
        self.plannedFocusMinutes = rawMinutes.map { FocusTimerMode.countdown(clamping: $0).minutes ?? $0 }
        self.plannedCountdownEnd = (try? c.decodeIfPresent(Date.self, forKey: .plannedCountdownEnd)) ?? nil
        self.focusTaskID = (try? c.decodeIfPresent(UUID.self, forKey: .focusTaskID)) ?? nil
        self.focusSubstepID = (try? c.decodeIfPresent(UUID.self, forKey: .focusSubstepID)) ?? nil
        self.createdAt = try c.decode(Date.self, forKey: .createdAt)
        self.updatedAt = try c.decode(Date.self, forKey: .updatedAt)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(startTime, forKey: .startTime)
        try c.encodeIfPresent(endTime, forKey: .endTime)
        try c.encode(goal, forKey: .goal)
        try c.encode(notes, forKey: .notes)
        try c.encode(isManualEntry, forKey: .isManualEntry)
        try c.encode(category, forKey: .category)
        try c.encodeIfPresent(plannedFocusMinutes, forKey: .plannedFocusMinutes)
        try c.encodeIfPresent(plannedCountdownEnd, forKey: .plannedCountdownEnd)
        try c.encodeIfPresent(focusTaskID, forKey: .focusTaskID)
        try c.encodeIfPresent(focusSubstepID, forKey: .focusSubstepID)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(updatedAt, forKey: .updatedAt)
    }

    /// `true` while the session has no end time.
    public var isActive: Bool { endTime == nil }

    /// Elapsed seconds; active sessions are measured up to `now`. Never negative.
    public func duration(asOf now: Date = Date()) -> TimeInterval {
        max(0, (endTime ?? now).timeIntervalSince(startTime))
    }

    /// The effective end used for calculations (`endTime` or `now` when active).
    public func effectiveEnd(asOf now: Date = Date()) -> Date {
        endTime ?? max(now, startTime)
    }
}
