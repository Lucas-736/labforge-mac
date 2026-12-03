import Foundation

/// Where a hard (fixed-time) calendar event came from. Unknown raw values decode as `.manual`.
public enum HardEventSource: String, Codable, Sendable, Equatable, Hashable {
    case manual
    case systemCalendar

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

    public init(
        id: String = UUID().uuidString,
        title: String,
        startTime: Date,
        endTime: Date,
        isAllDay: Bool = false,
        location: String = "",
        calendarTitle: String = "",
        source: HardEventSource = .manual
    ) {
        self.id = id
        self.title = title
        self.startTime = startTime
        self.endTime = max(startTime, endTime)
        self.isAllDay = isAllDay
        self.location = location
        self.calendarTitle = calendarTitle
        self.source = source
    }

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
            source: (try? c.decodeIfPresent(HardEventSource.self, forKey: .source)) ?? .manual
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
    }
}
