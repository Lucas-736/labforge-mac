import Foundation

/// Where a hard (fixed-time) calendar event came from. Unknown raw values decode as `.manual`.
public enum HardEventSource: String, Codable, Sendable, Equatable, Hashable {
    case manual
    case systemCalendar
    /// Read-only events parsed from an ICS / webcal URL subscription (see `ICSParser`).
    case icsSubscription

    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? ""
        self = HardEventSource(rawValue: raw) ?? .manual
    }
}

/// A fixed-time commitment (组会、仪器预约、上课…) — the "hard schedule" that is kept separate from to-dos.
///
/// `endTime` is always `>= startTime` (clamped in `init` and when decoding). Decoding requires
/// `id`, `title`, `startTime` and `endTime`; other keys fall back to defaults, so a malformed
/// array element fails on its own and is skipped by lossy collection decoding.
public struct HardEvent: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String
    public var title: String
    public var startTime: Date
    public var endTime: Date
    public var isAllDay: Bool
    public var location: String
    public var calendarTitle: String
    public var source: HardEventSource
    /// Raw EventKit `eventIdentifier` for `.systemCalendar` events (`""` for manual events).
    public var externalEventID: String
    /// EventKit `calendarIdentifier` for `.systemCalendar` events (`""` for manual events).
    public var calendarID: String
    /// `true` for events from read-only / subscribed Apple calendars. Always `true` for `.icsSubscription`.
    public var isReadOnly: Bool
    /// `true` when the system event belongs to a recurring series (including detached occurrences).
    public var isRecurring: Bool
    /// `true` when the system event is a detached occurrence of a recurring series (`EKEvent.isDetached`).
    public var isDetached: Bool
    /// Canonical occurrence timestamp (`EKEvent.occurrenceDate`) for locating recurring/detached events.
    public var occurrenceStartTime: Date?

    public init(
        id: String = UUID().uuidString,
        title: String,
        startTime: Date,
        endTime: Date,
        isAllDay: Bool = false,
        location: String = "",
        calendarTitle: String = "",
        source: HardEventSource = .manual,
        externalEventID: String = "",
        calendarID: String = "",
        isReadOnly: Bool = false,
        isRecurring: Bool = false,
        isDetached: Bool = false,
        occurrenceStartTime: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.startTime = startTime
        self.endTime = max(startTime, endTime)
        self.isAllDay = isAllDay
        self.location = location
        self.calendarTitle = calendarTitle
        self.source = source
        self.externalEventID = externalEventID
        self.calendarID = calendarID
        self.isReadOnly = isReadOnly || source == .icsSubscription
        self.isRecurring = isRecurring || isDetached
        self.isDetached = isDetached
        self.occurrenceStartTime = occurrenceStartTime
    }

    /// Manual events are always editable; system events only when their calendar allows modifications.
    /// ICS subscription events are never editable.
    public var canEdit: Bool { source == .manual || (source == .systemCalendar && !isReadOnly) }

    /// Single non-recurring events can move across calendars; recurring & detached events stay in their calendar.
    public var canMoveCalendar: Bool { source == .systemCalendar && !isReadOnly && !isRecurring && !isDetached }

    /// Non-detached recurring events support choosing `.thisEvent` vs `.futureEvents`.
    public var supportsFutureRecurrenceSpan: Bool { source == .systemCalendar && isRecurring && !isDetached }

    public var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// `endTime - startTime`, never negative.
    public var durationSeconds: TimeInterval { max(0, endTime.timeIntervalSince(startTime)) }

    /// Timed event in progress at `now` (all-day events are never "ongoing").
    public func isOngoing(at now: Date) -> Bool { !isAllDay && startTime <= now && endTime > now }

    /// Timed event that has not started yet.
    public func isUpcoming(at now: Date) -> Bool { !isAllDay && startTime > now }

    /// Timed event that has already finished.
    public func isPast(at now: Date) -> Bool { !isAllDay && endTime <= now }

    private enum CodingKeys: String, CodingKey {
        case id, title, startTime, endTime, isAllDay, location, calendarTitle, source
        case externalEventID, calendarID, isReadOnly, isRecurring, isDetached, occurrenceStartTime
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(String.self, forKey: .id)
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .id, in: c, debugDescription: "Empty HardEvent id")
        }
        self.init(
            id: id,
            title: try c.decode(String.self, forKey: .title),
            startTime: try c.decode(Date.self, forKey: .startTime),
            endTime: try c.decode(Date.self, forKey: .endTime),
            isAllDay: (try? c.decodeIfPresent(Bool.self, forKey: .isAllDay)) ?? false,
            location: (try? c.decodeIfPresent(String.self, forKey: .location)) ?? "",
            calendarTitle: (try? c.decodeIfPresent(String.self, forKey: .calendarTitle)) ?? "",
            source: (try? c.decodeIfPresent(HardEventSource.self, forKey: .source)) ?? .manual,
            externalEventID: (try? c.decodeIfPresent(String.self, forKey: .externalEventID)) ?? "",
            calendarID: (try? c.decodeIfPresent(String.self, forKey: .calendarID)) ?? "",
            isReadOnly: (try? c.decodeIfPresent(Bool.self, forKey: .isReadOnly)) ?? false,
            isRecurring: (try? c.decodeIfPresent(Bool.self, forKey: .isRecurring)) ?? false,
            isDetached: (try? c.decodeIfPresent(Bool.self, forKey: .isDetached)) ?? false,
            occurrenceStartTime: try? c.decodeIfPresent(Date.self, forKey: .occurrenceStartTime)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(startTime, forKey: .startTime)
        try c.encode(endTime, forKey: .endTime)
        try c.encode(isAllDay, forKey: .isAllDay)
        try c.encode(location, forKey: .location)
        try c.encode(calendarTitle, forKey: .calendarTitle)
        try c.encode(source, forKey: .source)
        try c.encode(externalEventID, forKey: .externalEventID)
        try c.encode(calendarID, forKey: .calendarID)
        try c.encode(isReadOnly, forKey: .isReadOnly)
        try c.encode(isRecurring, forKey: .isRecurring)
        try c.encode(isDetached, forKey: .isDetached)
        try c.encodeIfPresent(occurrenceStartTime, forKey: .occurrenceStartTime)
    }
}
