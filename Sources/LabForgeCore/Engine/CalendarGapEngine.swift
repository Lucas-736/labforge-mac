import Foundation

/// Pure helpers for the "日历 ≠ 待办" hard schedule: next-event countdown, free gaps between
/// fixed events, and the evening shutdown ritual. Inject `now` / `calendar` for testing.
public enum CalendarGapEngine: Sendable {

    /// The next (or current) timed hard event and how much focus fits before it.
    public struct NextEventInsight: Sendable, Equatable {
        public var event: HardEvent
        /// Seconds until `event.startTime`; `0` when the event is ongoing.
        public var secondsUntilStart: TimeInterval
        public var isOngoing: Bool
        /// Suggested focus block before the event (see `recommendedFocusMinutes`); `nil` when ongoing or too short.
        public var suggestedFocusMinutes: Int?

        public init(event: HardEvent, secondsUntilStart: TimeInterval, isOngoing: Bool, suggestedFocusMinutes: Int?) {
            self.event = event
            self.secondsUntilStart = secondsUntilStart
            self.isOngoing = isOngoing
            self.suggestedFocusMinutes = suggestedFocusMinutes
        }
    }

    /// An open window between hard events (or before the day horizon).
    public struct FreeGap: Sendable, Equatable, Identifiable {
        public var id: String
        public var start: Date
        public var end: Date
        public var durationSeconds: TimeInterval
        public var recommendedMinutes: Int

        public init(id: String, start: Date, end: Date, durationSeconds: TimeInterval, recommendedMinutes: Int) {
            self.id = id
            self.start = start
            self.end = end
            self.durationSeconds = durationSeconds
            self.recommendedMinutes = recommendedMinutes
        }
    }

    // MARK: Focus sizing

    /// Focus block that fits in `seconds` while leaving a small buffer before the next hard event:
    /// `>= 50m → 45`, `>= 35m → 30`, `>= 28m → 25`, `>= 18m → 15`, otherwise `nil`.
    public static func recommendedFocusMinutes(forAvailableSeconds seconds: TimeInterval) -> Int? {
        guard seconds.isFinite, seconds > 0 else { return nil }
        switch seconds {
        case (50 * 60)...: return 45
        case (35 * 60)...: return 30
        case (28 * 60)...: return 25
        case (18 * 60)...: return 15
        default: return nil
        }
    }

    // MARK: Day filtering

    /// Events overlapping `day`'s calendar day, all-day events first (by title, id), then timed
    /// events by `(startTime, endTime, id)`. Zero-length events count when they start inside the day.
    public static func events(on day: Date, from allEvents: [HardEvent], calendar: Calendar = .current) -> [HardEvent] {
        let (dayStart, nextDayStart) = dayBounds(for: day, calendar: calendar)
        let kept = allEvents.filter { e in
            if e.endTime <= e.startTime {
                return e.startTime >= dayStart && e.startTime < nextDayStart
            }
            return e.startTime < nextDayStart && e.endTime > dayStart
        }
        return kept.sorted { a, b in
            if a.isAllDay != b.isAllDay { return a.isAllDay }
            if a.isAllDay { return (a.title, a.id) < (b.title, b.id) }
            return (a.startTime, a.endTime, a.id) < (b.startTime, b.endTime, b.id)
        }
    }

    // MARK: Upcoming days

    /// Events for one upcoming calendar day.
    public struct DaySchedule: Sendable, Equatable, Identifiable {
        /// `yyyy-MM-dd` date key.
        public var id: String
        /// `startOfDay` of the day.
        public var date: Date
        /// Sorted like `events(on:from:calendar:)`.
        public var events: [HardEvent]

        public init(id: String, date: Date, events: [HardEvent]) {
            self.id = id
            self.date = date
            self.events = events
        }
    }

    /// Non-empty schedules for the `count` calendar days after `day` (today excluded), chronological.
    /// Multi-day events appear on every day they overlap.
    public static func upcomingDays(after day: Date, count: Int = 7, from allEvents: [HardEvent],
                                    calendar: Calendar = .current) -> [DaySchedule] {
        guard count > 0, !allEvents.isEmpty else { return [] }
        let start = calendar.startOfDay(for: day)
        var out: [DaySchedule] = []
        for offset in 1...count {
            guard let shifted = calendar.date(byAdding: .day, value: offset, to: start) else { continue }
            let target = calendar.startOfDay(for: shifted)
            let dayEvents = events(on: target, from: allEvents, calendar: calendar)
            guard !dayEvents.isEmpty else { continue }
            out.append(DaySchedule(id: CalendarDayHelper.dateKey(for: target, calendar: calendar),
                                   date: target, events: dayEvents))
        }
        return out
    }

    // MARK: Next event

    /// The ongoing timed event today (earliest-ending wins), else the earliest upcoming one today.
    /// All-day events are ignored. Returns `nil` when nothing timed remains today.
    public static func nextInsight(from events: [HardEvent], now: Date, calendar: Calendar = .current) -> NextEventInsight? {
        let timed = self.events(on: now, from: events, calendar: calendar).filter { !$0.isAllDay }
        let ongoing = timed.filter { $0.isOngoing(at: now) }
            .min { ($0.endTime, $0.startTime, $0.id) < ($1.endTime, $1.startTime, $1.id) }
        if let e = ongoing {
            return NextEventInsight(event: e, secondsUntilStart: 0, isOngoing: true, suggestedFocusMinutes: nil)
        }
        guard let next = timed.filter({ $0.isUpcoming(at: now) })
            .min(by: { ($0.startTime, $0.endTime, $0.id) < ($1.startTime, $1.endTime, $1.id) }) else { return nil }
        let gap = next.startTime.timeIntervalSince(now)
        return NextEventInsight(event: next, secondsUntilStart: gap, isOngoing: false,
                                suggestedFocusMinutes: recommendedFocusMinutes(forAvailableSeconds: gap))
    }

    // MARK: Free gaps

    /// Open windows from `now` until the horizon — today's `shutdownHour:shutdownMinute` when given and
    /// still ahead, otherwise the start of tomorrow. Overlapping timed events are merged; gaps shorter
    /// than `minimumGapMinutes` are dropped. Each gap carries `recommendedFocusMinutes ?? 15`.
    public static func remainingFreeGaps(
        from events: [HardEvent],
        now: Date,
        shutdownHour: Int? = nil,
        shutdownMinute: Int? = nil,
        minimumGapMinutes: Int = 18,
        calendar: Calendar = .current
    ) -> [FreeGap] {
        let (_, nextDayStart) = dayBounds(for: now, calendar: calendar)
        var horizon = nextDayStart
        if let h = shutdownHour,
           let t = time(hour: h, minute: shutdownMinute ?? 0, on: now, calendar: calendar),
           t > now, t < nextDayStart {
            horizon = t
        }
        guard horizon > now else { return [] }

        let busy = events.filter { !$0.isAllDay && $0.endTime > now && $0.startTime < horizon && $0.endTime > $0.startTime }
            .map { (max($0.startTime, now), min($0.endTime, horizon)) }
            .sorted { $0.0 < $1.0 }
        var merged: [(Date, Date)] = []
        for interval in busy {
            if let last = merged.last, interval.0 <= last.1 {
                merged[merged.count - 1].1 = max(last.1, interval.1)
            } else {
                merged.append(interval)
            }
        }

        let minimum = TimeInterval(max(0, minimumGapMinutes)) * 60
        var gaps: [FreeGap] = []
        var cursor = now
        func emit(_ end: Date) {
            let duration = end.timeIntervalSince(cursor)
            if duration > 0, duration >= minimum {
                gaps.append(FreeGap(id: "gap-\(Int(cursor.timeIntervalSince1970))-\(Int(end.timeIntervalSince1970))",
                                    start: cursor, end: end, durationSeconds: duration,
                                    recommendedMinutes: recommendedFocusMinutes(forAvailableSeconds: duration) ?? 15))
            }
        }
        for (start, end) in merged {
            emit(start)
            cursor = max(cursor, end)
        }
        emit(horizon)
        return gaps
    }

    // MARK: Shutdown ritual

    /// `true` once today's `hour:minute` has passed, the ritual is enabled, and it was not yet completed today.
    public static func isShutdownDue(now: Date, enabled: Bool, hour: Int, minute: Int,
                                     completedDateKey: String?, calendar: Calendar = .current) -> Bool {
        guard enabled else { return false }
        let todayKey = CalendarDayHelper.dateKey(for: now, calendar: calendar)
        if completedDateKey == todayKey { return false }
        guard let shutdownTime = time(hour: hour, minute: minute, on: now, calendar: calendar) else { return false }
        return now >= shutdownTime
    }

    /// Date key of the calendar day after `day` — target for "一键顺延未完正事到明天".
    public static func nextCalendarDayKey(after day: Date, calendar: Calendar = .current) -> String {
        let (_, nextDayStart) = dayBounds(for: day, calendar: calendar)
        return CalendarDayHelper.dateKey(for: nextDayStart, calendar: calendar)
    }

    /// Inclusive local calendar-day span `[startDay ... endDay]` for an all-day event (both normalized to startOfDay).
    public struct InclusiveDayRange: Sendable, Equatable, Hashable {
        public var startDay: Date
        public var endDay: Date

        public init(startDay: Date, endDay: Date) {
            self.startDay = startDay
            self.endDay = max(startDay, endDay)
        }
    }

    // MARK: All-day date conversions

    /// Extracts the inclusive local calendar-day span from a stored or EventKit all-day event.
    /// Handles exclusive start-of-next-day ends (`Dec 4 00:00 ..< Dec 5 00:00` → Dec 4, including
    /// midnight-DST days whose `startOfDay` is `01:00`), EventKit inclusive ends (`Dec 4 00:00 ... Dec 4 23:59:59`
    /// → Dec 4), and zero-length endpoints (`start == end` → Dec 4).
    public static func inclusiveAllDayRange(startTime: Date, endTime: Date,
                                            calendar: Calendar = .current) -> InclusiveDayRange {
        let startDay = calendar.startOfDay(for: startTime)
        guard endTime > startTime else { return InclusiveDayRange(startDay: startDay, endDay: startDay) }
        let endDayStart = calendar.startOfDay(for: endTime)
        if endDayStart == endTime {
            // Subtract 1 second and re-normalize to `startOfDay` so midnight-DST transitions
            // (e.g. America/Sao_Paulo 2018-11-04 starting at 01:00) land on the exact previous day start.
            let previousDay = calendar.startOfDay(for: endDayStart.addingTimeInterval(-1))
            return InclusiveDayRange(startDay: startDay, endDay: max(startDay, previousDay))
        }
        return InclusiveDayRange(startDay: startDay, endDay: max(startDay, endDayStart))
    }

    /// Builds a validated inclusive day range from two form dates, ignoring any hidden hours/minutes.
    /// Returns `nil` when `end`'s calendar day precedes `start`'s calendar day.
    public static func validatedAllDayRange(start: Date, end: Date,
                                            calendar: Calendar = .current) -> InclusiveDayRange? {
        let startDay = calendar.startOfDay(for: start)
        let endDay = calendar.startOfDay(for: end)
        guard endDay >= startDay else { return nil }
        return InclusiveDayRange(startDay: startDay, endDay: endDay)
    }

    /// Converts an inclusive day range to local `HardEvent` storage bounds: `[startDay, startOf(endDay + 1))`.
    /// Uses `dayBounds(for:)` so midnight-DST days (where `startOfDay` is `01:00`) never bleed into the next day.
    public static func localAllDayStorageBounds(for range: InclusiveDayRange,
                                                calendar: Calendar = .current) -> (start: Date, end: Date) {
        let start = calendar.startOfDay(for: range.startDay)
        let last = max(start, calendar.startOfDay(for: range.endDay))
        let (_, exclusiveEnd) = dayBounds(for: last, calendar: calendar)
        return (start, exclusiveEnd)
    }

    /// Converts an inclusive day range to EventKit `EKEvent` all-day bounds: `(startDay 00:00, endDay 00:00)`.
    /// Independent of any hidden time-of-day components from date pickers.
    public static func eventKitAllDayBounds(for range: InclusiveDayRange,
                                            calendar: Calendar = .current) -> (start: Date, end: Date) {
        let start = calendar.startOfDay(for: range.startDay)
        let last = max(start, calendar.startOfDay(for: range.endDay))
        return (start, last)
    }

    // MARK: Helpers

    public static func dayBounds(for day: Date, calendar: Calendar) -> (Date, Date) {
        let start = calendar.startOfDay(for: day)
        let next = calendar.dateInterval(of: .day, for: start)?.end
            ?? calendar.date(byAdding: .day, value: 1, to: start)
            ?? start.addingTimeInterval(86_400)
        return (start, next)
    }

    /// `hour:minute:00` (clamped to `0...23` / `0...59`) on `day`'s calendar day.
    static func time(hour: Int, minute: Int, on day: Date, calendar: Calendar) -> Date? {
        calendar.date(bySettingHour: min(max(hour, 0), 23), minute: min(max(minute, 0), 59), second: 0,
                      of: calendar.startOfDay(for: day))
    }
}
