import Foundation

/// Result of parsing one ICS feed.
public struct ParsedICSCalendar: Sendable, Equatable {
    /// `X-WR-CALNAME`, unescaped and trimmed (`nil` when absent / blank).
    public var calendarName: String?
    /// `X-WR-TIMEZONE`, trimmed (`nil` when absent / blank).
    public var timeZoneID: String?
    /// Read-only `.icsSubscription` events, sorted by `(startTime, endTime, id)`.
    public var events: [HardEvent]

    public init(calendarName: String?, timeZoneID: String?, events: [HardEvent]) {
        self.calendarName = calendarName
        self.timeZoneID = timeZoneID
        self.events = events
    }
}

public enum ICSParserError: Error, LocalizedError, Sendable, Equatable {
    /// The payload is not an iCalendar feed (e.g. an HTML login / 404 page).
    case notAnICSCalendar
    /// The payload exceeds `ICSParser.maxInputBytes`.
    case payloadTooLarge
    /// Component nesting, dates, durations, or recurrence parameters are syntactically broken.
    case malformedCalendar(String)
    /// The feed exceeds whole-calendar expansion limits (`maxTotalEvents` / `maxTotalIterations`).
    case feedTooComplex
    /// An event uses an RFC 5545 recurrence construct that cannot be accurately expanded yet.
    case unsupportedRecurrence(String)
    /// An event explicitly references a `TZID` that is neither a system/alias zone nor defined in `VTIMEZONE`.
    case unknownTimeZone(String)

    public var errorDescription: String? {
        switch self {
        case .notAnICSCalendar:
            return "链接返回的内容不是 ICS 日历（缺少 BEGIN:VCALENDAR），请检查订阅地址。"
        case .payloadTooLarge:
            return "日历文件过大（超过 5 MB），已停止解析。"
        case .malformedCalendar(let detail):
            return "日历内容格式异常（\(detail)），已保留上次缓存。"
        case .feedTooComplex:
            return "日历重复规则过于庞大，已停止解析并保留上次缓存。"
        case .unsupportedRecurrence(let detail):
            return "日历包含暂不支持的重复规则（\(detail)），为避免排课出错已停止解析。"
        case .unknownTimeZone(let tzid):
            return "日历包含无法识别的时区「\(tzid)」，为避免时间偏移已停止解析。"
        }
    }
}

/// Minimal, dependency-free RFC 5545 parser for read-only calendar subscriptions (course timetables etc.).
///
/// Supports byte-level line unfolding (UTF-8 multi-byte safe), quoted parameters, text unescaping,
/// `VTIMEZONE` resolution, strict Gregorian `VALUE=DATE` all-day events (exclusive `DTEND`),
/// UTC / `TZID` / floating date-times (with Windows time zone aliases), overflow-checked `DURATION`,
/// `STATUS:CANCELLED`, `RDATE`, `EXDATE`, `RECURRENCE-ID` overrides, and RFC 5545 §3.3.10 `RRULE`
/// (`DAILY` / `WEEKLY` / `MONTHLY` / `YEARLY` with `INTERVAL`, `COUNT`, `UNTIL`, `BYMONTH`,
/// `BYMONTHDAY`, `BYDAY`, `WKST`) with DST gap validation.
///
/// Only events overlapping `[referenceDate - 31 days, referenceDate + 366 days]` are returned, with
/// per-event and whole-calendar resource caps plus cooperative cancellation.
public enum ICSParser: Sendable {
    public static let maxInputBytes = 5 * 1024 * 1024
    public static let maxOccurrencesPerEvent = 500
    public static let maxTotalEvents = 5_000
    public static let maxTotalIterations = 250_000
    static let windowDaysBefore = 31
    static let windowDaysAfter = 366
    static let maxRecurrenceIterations = 100_000
    static let maxDurationDays = 3_660
    static let maxDurationSeconds = 3_660 * 86_400
    static let maxInterval = 10_000
    static let maxCount = 1_000_000

    // MARK: Entry points

    public static func parse(_ data: Data, subscriptionID: UUID, fallbackCalendarTitle: String = "",
                             referenceDate: Date = Date(), defaultTimeZone: TimeZone = .current,
                             calendar: Calendar = .current,
                             isCancelled: @escaping @Sendable () -> Bool = { false }) throws -> ParsedICSCalendar {
        guard data.count <= maxInputBytes else { throw ICSParserError.payloadTooLarge }
        if isCancelled() { throw CancellationError() }
        // Unfold continuation lines at the raw byte level before UTF-8 decoding so multi-byte
        // characters split across a 75-octet fold boundary decode without corruption.
        let unfolded = unfoldBytes(data)
        guard let text = String(data: unfolded, encoding: .utf8) ?? String(data: unfolded, encoding: .isoLatin1) else {
            throw ICSParserError.notAnICSCalendar
        }
        return try parsePreUnfolded(text, subscriptionID: subscriptionID,
                                    fallbackCalendarTitle: fallbackCalendarTitle,
                                    referenceDate: referenceDate, defaultTimeZone: defaultTimeZone,
                                    calendar: calendar, alreadyUnfolded: true, isCancelled: isCancelled)
    }

    public static func parse(_ text: String, subscriptionID: UUID, fallbackCalendarTitle: String = "",
                             referenceDate: Date = Date(), defaultTimeZone: TimeZone = .current,
                             calendar: Calendar = .current,
                             isCancelled: @escaping @Sendable () -> Bool = { false }) throws -> ParsedICSCalendar {
        guard text.utf8.count <= maxInputBytes else { throw ICSParserError.payloadTooLarge }
        return try parsePreUnfolded(text, subscriptionID: subscriptionID,
                                    fallbackCalendarTitle: fallbackCalendarTitle,
                                    referenceDate: referenceDate, defaultTimeZone: defaultTimeZone,
                                    calendar: calendar, alreadyUnfolded: false, isCancelled: isCancelled)
    }

    private static func parsePreUnfolded(_ text: String, subscriptionID: UUID, fallbackCalendarTitle: String,
                                         referenceDate: Date, defaultTimeZone: TimeZone, calendar: Calendar,
                                         alreadyUnfolded: Bool, isCancelled: @escaping @Sendable () -> Bool) throws -> ParsedICSCalendar {
        if isCancelled() { throw CancellationError() }
        let lines = alreadyUnfolded ? splitLines(text) : unfoldedLines(text)
        let hasBeginCalendar = lines.contains { $0.trimmingCharacters(in: .whitespaces).uppercased() == "BEGIN:VCALENDAR" }
        guard hasBeginCalendar else { throw ICSParserError.notAnICSCalendar }

        // 1. Tokenize into calendar-level properties, VTIMEZONE definitions, and raw VEVENTs
        //    while strictly validating component balance.
        var calendarName: String?
        var timeZoneID: String?
        var rawEvents: [RawEvent] = []
        var vtimezones: [String: TimeZone] = [:]
        var stack: [String] = []
        var closedCalendars = 0
        var currentEvent: RawEvent?
        var currentTZ: RawTimeZone?

        for (lineIndex, line) in lines.enumerated() where !line.trimmingCharacters(in: .whitespaces).isEmpty {
            if (lineIndex & 255) == 0, isCancelled() { throw CancellationError() }
            guard let prop = ContentLine(line) else {
                if !stack.isEmpty { throw ICSParserError.malformedCalendar("无法解析的属性行") }
                continue
            }
            switch prop.name {
            case "BEGIN":
                let comp = prop.value.trimmingCharacters(in: .whitespaces).uppercased()
                guard !comp.isEmpty else { throw ICSParserError.malformedCalendar("空的 BEGIN 组件") }
                if stack.isEmpty && comp != "VCALENDAR" {
                    throw ICSParserError.malformedCalendar("VCALENDAR 外部出现组件 \(comp)")
                }
                stack.append(comp)
                if stack == ["VCALENDAR", "VEVENT"] { currentEvent = RawEvent(index: rawEvents.count) }
                if stack == ["VCALENDAR", "VTIMEZONE"] { currentTZ = RawTimeZone() }
                continue
            case "END":
                let comp = prop.value.trimmingCharacters(in: .whitespaces).uppercased()
                guard let top = stack.last, top == comp else {
                    throw ICSParserError.malformedCalendar("组件闭合不匹配：END:\(comp)")
                }
                if stack == ["VCALENDAR", "VEVENT"], let ev = currentEvent {
                    rawEvents.append(ev)
                    currentEvent = nil
                } else if stack == ["VCALENDAR", "VTIMEZONE"], let tz = currentTZ {
                    if let resolved = tz.resolve(), !tz.tzid.isEmpty {
                        vtimezones[tz.tzid] = resolved
                        vtimezones[tz.tzid.uppercased()] = resolved
                    }
                    currentTZ = nil
                }
                stack.removeLast()
                if stack.isEmpty && comp == "VCALENDAR" { closedCalendars += 1 }
                continue
            default:
                break
            }
            if stack == ["VCALENDAR"] {
                switch prop.name {
                case "X-WR-CALNAME":
                    let name = collapsedText(unescapeText(prop.value))
                    calendarName = name.isEmpty ? nil : name
                case "X-WR-TIMEZONE":
                    let tz = prop.value.trimmingCharacters(in: .whitespacesAndNewlines)
                    timeZoneID = tz.isEmpty ? nil : tz
                default: break
                }
            } else if stack == ["VCALENDAR", "VEVENT"] {
                currentEvent?.apply(prop)
            } else if stack == ["VCALENDAR", "VTIMEZONE"] {
                currentTZ?.applyRoot(prop)
            } else if stack.count == 3, stack[0] == "VCALENDAR", stack[1] == "VTIMEZONE",
                      (stack[2] == "STANDARD" || stack[2] == "DAYLIGHT") {
                currentTZ?.applyObservance(prop, isStandard: stack[2] == "STANDARD")
            }
        }

        guard stack.isEmpty else {
            throw ICSParserError.malformedCalendar("组件未闭合：\(stack.joined(separator: "/"))")
        }
        guard closedCalendars > 0 else { throw ICSParserError.notAnICSCalendar }

        // 2. Resolve floating time zone and the recurrence window.
        let floatingTZ = timeZoneID.flatMap { resolveTimeZone($0, vtimezones: vtimezones) } ?? defaultTimeZone
        let context = Context(
            subscriptionID: subscriptionID,
            calendarTitle: resolvedTitle(fallback: fallbackCalendarTitle, calendarName: calendarName),
            floatingTZ: floatingTZ,
            vtimezones: vtimezones,
            calendar: calendar,
            windowStart: referenceDate.addingTimeInterval(-Double(windowDaysBefore) * 86_400),
            windowEnd: referenceDate.addingTimeInterval(Double(windowDaysAfter) * 86_400)
        )

        // 3. Build events: masters (with expansion + RDATE + EXDATE) first, then detached overrides.
        var overridesByUID: [String: [RawEvent]] = [:]
        var masters: [RawEvent] = []
        for ev in rawEvents {
            if let rec = ev.recurrenceID {
                if rec.params["RANGE"]?.uppercased() == "THISANDFUTURE" {
                    throw ICSParserError.unsupportedRecurrence("RECURRENCE-ID;RANGE=THISANDFUTURE")
                }
                if !ev.uid.isEmpty {
                    overridesByUID[ev.uid, default: []].append(ev)
                } else {
                    masters.append(ev)
                }
            } else {
                masters.append(ev)
            }
        }

        var budget = ParseBudget(isCancelled: isCancelled)
        var cancelledSeries = Set<String>()
        var built: [HardEvent] = []

        for master in masters {
            if isCancelled() { throw CancellationError() }
            if master.isCancelled {
                if !master.uid.isEmpty { cancelledSeries.insert(master.uid) }
                continue
            }
            var overrideIDs: [ParsedDate] = []
            for ov in overridesByUID[master.uid] ?? [] {
                if let rec = ov.recurrenceID {
                    overrideIDs.append(try parseDateStrict(rec.value, params: rec.params, context: context))
                }
            }
            let expanded = try expand(master, overrideIDs: overrideIDs, context: context, budget: &budget)
            built.append(contentsOf: expanded)
            if built.count > maxTotalEvents { throw ICSParserError.feedTooComplex }
        }

        for (uid, overrides) in overridesByUID where !cancelledSeries.contains(uid) {
            for ov in overrides where !ov.isCancelled {
                if isCancelled() { throw CancellationError() }
                guard let occ = try single(ov, context: context) else { continue }
                let recurrence = try ov.recurrenceID.map { try parseDateStrict($0.value, params: $0.params, context: context) }
                let occurrenceStart = recurrence.map { context.instant(of: $0) }
                if let event = makeEvent(ov, start: occ.start, end: occ.end, isAllDay: occ.isAllDay,
                                         isRecurring: true, isDetached: true,
                                         occurrenceStart: occurrenceStart, context: context),
                   context.overlapsWindow(event) {
                    built.append(event)
                    if built.count > maxTotalEvents { throw ICSParserError.feedTooComplex }
                }
            }
        }

        // 4. Unique ids (`-#n` suffix on collisions) and stable ordering.
        built.sort { ($0.startTime, $0.endTime, $0.id) < ($1.startTime, $1.endTime, $1.id) }
        var seen: [String: Int] = [:]
        for i in built.indices {
            let base = built[i].id
            let n = (seen[base] ?? 0) + 1
            seen[base] = n
            if n > 1 {
                var candidate = "\(base)-#\(n)"
                var bump = n
                while seen[candidate] != nil { bump += 1; candidate = "\(base)-#\(bump)" }
                seen[candidate] = 1
                built[i].id = candidate
            }
        }
        built.sort { ($0.startTime, $0.endTime, $0.id) < ($1.startTime, $1.endTime, $1.id) }
        return ParsedICSCalendar(calendarName: calendarName, timeZoneID: timeZoneID, events: built)
    }

    // MARK: Lines & properties

    /// Unfolds RFC 5545 continuation lines at the raw byte level (before UTF-8 decoding) and strips
    /// a leading UTF-8 BOM, preserving multi-byte characters split across fold boundaries.
    static func unfoldBytes(_ data: Data) -> Data {
        let bytes = Array(data)
        var start = 0
        if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF { start = 3 }
        var out = Data()
        out.reserveCapacity(bytes.count - start)
        var i = start
        while i < bytes.count {
            let b = bytes[i]
            if b == 0x0D, i + 2 < bytes.count, bytes[i + 1] == 0x0A,
               (bytes[i + 2] == 0x20 || bytes[i + 2] == 0x09) {
                i += 3
                continue
            }
            if (b == 0x0A || b == 0x0D), i + 1 < bytes.count,
               (bytes[i + 1] == 0x20 || bytes[i + 1] == 0x09) {
                i += 2
                continue
            }
            out.append(b)
            i += 1
        }
        return out
    }

    private static func splitLines(_ text: String) -> [String] {
        var body = text
        if body.hasPrefix("\u{FEFF}") { body.removeFirst() }
        let normalized = body.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        return normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    /// Normalizes line endings and unfolds continuation lines (leading space / tab) for `String` callers.
    static func unfoldedLines(_ text: String) -> [String] {
        var out: [String] = []
        for raw in splitLines(text) {
            if let first = raw.first, first == " " || first == "\t", !out.isEmpty {
                out[out.count - 1] += raw.dropFirst()
            } else {
                out.append(raw)
            }
        }
        return out
    }

    /// `NAME;PARAM=VAL;PARAM="quoted:;value":VALUE` with upper-cased names.
    struct ContentLine: Sendable, Equatable {
        var name: String
        var params: [String: String]
        var value: String

        init?(_ line: String) {
            var inQuotes = false
            var colon: String.Index?
            for i in line.indices {
                let ch = line[i]
                if ch == "\"" { inQuotes.toggle() } else if ch == ":" && !inQuotes { colon = i; break }
            }
            guard let colon else { return nil }
            let head = line[..<colon]
            value = String(line[line.index(after: colon)...])

            var parts: [Substring] = []
            var start = head.startIndex
            inQuotes = false
            for i in head.indices {
                let ch = head[i]
                if ch == "\"" { inQuotes.toggle() } else if ch == ";" && !inQuotes {
                    parts.append(head[start..<i])
                    start = head.index(after: i)
                }
            }
            parts.append(head[start...])
            let rawName = parts.removeFirst().trimmingCharacters(in: .whitespaces).uppercased()
            guard !rawName.isEmpty else { return nil }
            name = rawName
            params = [:]
            for part in parts {
                guard let eq = part.firstIndex(of: "=") else { continue }
                let key = part[..<eq].trimmingCharacters(in: .whitespaces).uppercased()
                var val = part[part.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                if val.count >= 2, val.hasPrefix("\""), val.hasSuffix("\"") { val = String(val.dropFirst().dropLast()) }
                if !key.isEmpty { params[key] = val }
            }
        }
    }

    /// RFC 5545 TEXT unescaping: `\\`, `\n` / `\N`, `\,`, `\;`.
    static func unescapeText(_ raw: String) -> String {
        var out = ""
        var escaping = false
        for ch in raw {
            if escaping {
                switch ch {
                case "n", "N": out.append("\n")
                default: out.append(ch)
                }
                escaping = false
            } else if ch == "\\" {
                escaping = true
            } else {
                out.append(ch)
            }
        }
        if escaping { out.append("\\") }
        return out
    }

    /// Single-line display text: newlines become single spaces, surrounding whitespace trimmed.
    static func collapsedText(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    static func resolvedTitle(fallback: String, calendarName: String?) -> String {
        let trimmed = fallback.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if let calendarName, !calendarName.isEmpty { return calendarName }
        return CalendarSubscription.defaultName
    }

    // MARK: Time zones & VTIMEZONE

    struct RawTimeZone: Sendable {
        var tzid = ""
        var xLicLocation = ""
        var standardOffset: Int?
        var daylightOffset: Int?

        mutating func applyRoot(_ p: ContentLine) {
            switch p.name {
            case "TZID": tzid = stripQuotes(p.value)
            case "X-LIC-LOCATION": xLicLocation = stripQuotes(p.value)
            default: break
            }
        }

        mutating func applyObservance(_ p: ContentLine, isStandard: Bool) {
            guard p.name == "TZOFFSETTO", let offset = ICSParser.parseUTCOffset(p.value) else { return }
            if isStandard { standardOffset = offset } else if daylightOffset == nil { daylightOffset = offset }
        }

        func resolve() -> TimeZone? {
            if !xLicLocation.isEmpty, let tz = ICSParser.resolveTimeZone(xLicLocation) { return tz }
            if !tzid.isEmpty, let tz = ICSParser.resolveTimeZone(tzid) { return tz }
            if let seconds = standardOffset ?? daylightOffset {
                return TimeZone(secondsFromGMT: seconds)
            }
            return nil
        }

        private func stripQuotes(_ raw: String) -> String {
            var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if s.count >= 2, s.hasPrefix("\""), s.hasSuffix("\"") { s = String(s.dropFirst().dropLast()) }
            return s
        }
    }

    /// Parses RFC 5545 `TZOFFSETTO` (`+0800`, `-0500`, `+0530`, `+080000`) into seconds from GMT.
    static func parseUTCOffset(_ raw: String) -> Int? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = s.first, first == "+" || first == "-" else { return nil }
        let sign = first == "-" ? -1 : 1
        let digits = Array(s.dropFirst())
        guard digits.count == 4 || digits.count == 6, digits.allSatisfy(\.isNumber) else { return nil }
        guard let h = Int(String(digits[0..<2])), let m = Int(String(digits[2..<4])),
              (0...23).contains(h), (0...59).contains(m) else { return nil }
        let sec = digits.count == 6 ? (Int(String(digits[4..<6])) ?? 0) : 0
        guard (0...59).contains(sec) else { return nil }
        let total = sign * (h * 3600 + m * 60 + sec)
        guard abs(total) <= 18 * 3600 else { return nil }
        return total
    }

    /// Common Windows / alias time zone names seen in Outlook / Exchange / campus system exports.
    static let timeZoneAliases: [String: String] = [
        "CHINA STANDARD TIME": "Asia/Shanghai",
        "CHINA TIME": "Asia/Shanghai",
        "BEIJING": "Asia/Shanghai",
        "TAIPEI STANDARD TIME": "Asia/Taipei",
        "TOKYO STANDARD TIME": "Asia/Tokyo",
        "KOREA STANDARD TIME": "Asia/Seoul",
        "SINGAPORE STANDARD TIME": "Asia/Singapore",
        "INDIA STANDARD TIME": "Asia/Kolkata",
        "UTC": "GMT",
        "ETC/UTC": "GMT",
        "Z": "GMT",
        "COORDINATED UNIVERSAL TIME": "GMT",
        "GMT STANDARD TIME": "Europe/London",
        "W. EUROPE STANDARD TIME": "Europe/Berlin",
        "ROMANCE STANDARD TIME": "Europe/Paris",
        "CENTRAL EUROPE STANDARD TIME": "Europe/Budapest",
        "EASTERN STANDARD TIME": "America/New_York",
        "CENTRAL STANDARD TIME": "America/Chicago",
        "MOUNTAIN STANDARD TIME": "America/Denver",
        "PACIFIC STANDARD TIME": "America/Los_Angeles",
        "AUS EASTERN STANDARD TIME": "Australia/Sydney",
    ]

    /// Resolves an IANA id, a known alias, a vendor-prefixed id (`/mozilla.org/.../Asia/Shanghai`),
    /// or a calendar-defined `VTIMEZONE`.
    static func resolveTimeZone(_ raw: String, vtimezones: [String: TimeZone] = [:]) -> TimeZone? {
        var id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if id.count >= 2, id.hasPrefix("\""), id.hasSuffix("\"") { id = String(id.dropFirst().dropLast()) }
        guard !id.isEmpty else { return nil }
        if let alias = timeZoneAliases[id.uppercased()] {
            return alias == "GMT" ? TimeZone(secondsFromGMT: 0) : TimeZone(identifier: alias)
        }
        if let tz = TimeZone(identifier: id) { return tz }
        let parts = id.split(separator: "/").map(String.init)
        if parts.count >= 2, let tz = TimeZone(identifier: parts.suffix(2).joined(separator: "/")) { return tz }
        if let custom = vtimezones[id] ?? vtimezones[id.uppercased()] { return custom }
        return nil
    }

    // MARK: Dates

    /// Calendar day independent of time zone.
    struct YMD: Sendable, Hashable, Comparable {
        var y: Int, m: Int, d: Int
        static func < (a: YMD, b: YMD) -> Bool { (a.y, a.m, a.d) < (b.y, b.m, b.d) }
    }

    enum ParsedDate: Sendable, Equatable {
        case date(YMD)
        /// Instant plus the zone whose wall clock it was written in (used for recurrence expansion).
        case dateTime(Date, TimeZone)
    }

    struct ParseBudget {
        var iterations = 0
        var isCancelled: @Sendable () -> Bool

        mutating func step() throws {
            iterations += 1
            if (iterations & 255) == 0, isCancelled() { throw CancellationError() }
            if iterations > ICSParser.maxTotalIterations { throw ICSParserError.feedTooComplex }
        }
    }

    struct Context: Sendable {
        var subscriptionID: UUID
        var calendarTitle: String
        var floatingTZ: TimeZone
        var vtimezones: [String: TimeZone]
        var calendar: Calendar
        var windowStart: Date
        var windowEnd: Date

        /// Start of Gregorian civil date `ymd` mapped onto the user's local calendar day.
        func dayStart(_ ymd: YMD) -> Date? {
            let localGregorian = ICSParser.gregorian(in: calendar.timeZone)
            guard let date = localGregorian.date(from: DateComponents(year: ymd.y, month: ymd.m, day: ymd.d)) else {
                return nil
            }
            return calendar.startOfDay(for: date)
        }

        func instant(of date: ParsedDate) -> Date {
            switch date {
            case .date(let ymd): return dayStart(ymd) ?? windowStart
            case .dateTime(let t, _): return t
            }
        }

        func overlapsWindow(_ e: HardEvent) -> Bool {
            max(e.endTime, e.startTime.addingTimeInterval(1)) > windowStart && e.startTime <= windowEnd
        }
    }

    /// Fixed UTC Gregorian calendar for time-zone-free day arithmetic.
    static let dayCalendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return c
    }()

    static func gregorian(in tz: TimeZone, firstWeekday: Int = 2) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = tz
        c.firstWeekday = firstWeekday
        return c
    }

    static func addDays(_ ymd: YMD, _ n: Int) -> YMD? {
        guard let base = dayCalendar.date(from: DateComponents(year: ymd.y, month: ymd.m, day: ymd.d)),
              let shifted = dayCalendar.date(byAdding: .day, value: n, to: base) else { return nil }
        let c = dayCalendar.dateComponents([.year, .month, .day], from: shifted)
        guard let y = c.year, let m = c.month, let d = c.day, (1...9999).contains(y) else { return nil }
        return YMD(y: y, m: m, d: d)
    }

    /// 1 = Sunday … 7 = Saturday.
    static func weekday(_ ymd: YMD) -> Int {
        guard let date = dayCalendar.date(from: DateComponents(year: ymd.y, month: ymd.m, day: ymd.d)) else { return 1 }
        return dayCalendar.component(.weekday, from: date)
    }

    static func daysInMonth(year: Int, month: Int) -> Int {
        guard (1...9999).contains(year), (1...12).contains(month),
              let date = dayCalendar.date(from: DateComponents(year: year, month: month, day: 1)),
              let range = dayCalendar.range(of: .day, in: .month, for: date) else { return 0 }
        return range.count
    }

    static func ymd(of date: Date, in calendar: Calendar) -> YMD {
        let g = gregorian(in: calendar.timeZone)
        let c = g.dateComponents([.year, .month, .day], from: date)
        return YMD(y: c.year ?? 1970, m: c.month ?? 1, d: c.day ?? 1)
    }

    /// Strictly parses RFC 5545 `YYYYMMDD` or `YYYYMMDDTHHMM[SS][Z]` with Gregorian calendar validation
    /// and explicit `TZID` resolution. Throws on malformed dates or unknown `TZID`.
    static func parseDateStrict(_ value: String, params: [String: String], context: Context) throws -> ParsedDate {
        let raw = value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let isExplicitDate = params["VALUE"]?.uppercased() == "DATE"
        let hasT = raw.contains("T")

        if isExplicitDate || (!hasT && raw.count == 8) {
            guard raw.count == 8, raw.allSatisfy(\.isNumber) else {
                throw ICSParserError.malformedCalendar("无效日期 \(value)")
            }
            let chars = Array(raw)
            guard let y = Int(String(chars[0..<4])), let m = Int(String(chars[4..<6])), let d = Int(String(chars[6..<8])),
                  (1...9999).contains(y), (1...12).contains(m) else {
                throw ICSParserError.malformedCalendar("无效日期 \(value)")
            }
            let dim = daysInMonth(year: y, month: m)
            guard dim > 0, (1...dim).contains(d) else {
                throw ICSParserError.malformedCalendar("不存在的日期 \(value)")
            }
            return .date(YMD(y: y, m: m, d: d))
        }

        let isUTC = raw.hasSuffix("Z")
        let core = isUTC ? String(raw.dropLast()) : raw
        let segments = core.split(separator: "T", omittingEmptySubsequences: false)
        guard segments.count == 2,
              segments[0].count == 8, segments[0].allSatisfy(\.isNumber),
              (segments[1].count == 4 || segments[1].count == 6), segments[1].allSatisfy(\.isNumber) else {
            throw ICSParserError.malformedCalendar("无效日期时间 \(value)")
        }
        let dChars = Array(segments[0])
        let tChars = Array(segments[1])
        guard let y = Int(String(dChars[0..<4])), let m = Int(String(dChars[4..<6])), let d = Int(String(dChars[6..<8])),
              (1...9999).contains(y), (1...12).contains(m) else {
            throw ICSParserError.malformedCalendar("无效日期 \(value)")
        }
        let dim = daysInMonth(year: y, month: m)
        guard dim > 0, (1...dim).contains(d) else {
            throw ICSParserError.malformedCalendar("不存在的日期 \(value)")
        }
        guard let hh = Int(String(tChars[0..<2])), let mm = Int(String(tChars[2..<4])),
              (0...23).contains(hh), (0...59).contains(mm) else {
            throw ICSParserError.malformedCalendar("无效时间 \(value)")
        }
        let rawSec = tChars.count == 6 ? (Int(String(tChars[4..<6])) ?? -1) : 0
        guard (0...60).contains(rawSec) else {
            throw ICSParserError.malformedCalendar("无效秒数 \(value)")
        }
        let ss = min(rawSec, 59)

        let tz: TimeZone
        if isUTC {
            tz = TimeZone(secondsFromGMT: 0) ?? .gmt
        } else if let tzid = params["TZID"]?.trimmingCharacters(in: .whitespacesAndNewlines), !tzid.isEmpty {
            guard let resolved = resolveTimeZone(tzid, vtimezones: context.vtimezones) else {
                throw ICSParserError.unknownTimeZone(tzid)
            }
            tz = resolved
        } else {
            tz = context.floatingTZ
        }

        let cal = gregorian(in: tz)
        guard let date = cal.date(from: DateComponents(year: y, month: m, day: d, hour: hh, minute: mm, second: ss)) else {
            throw ICSParserError.malformedCalendar("无法构造日期 \(value)")
        }
        return .dateTime(date, tz)
    }

    /// RFC 5545 duration: `[+/-]P[n]W` or `[+/-]P[n]D[T[n]H[n]M[n]S]`.
    /// Uses overflow-checked arithmetic capped at 10 years; negative durations clamp to zero.
    struct ICSDuration: Sendable, Equatable {
        var days: Int
        var seconds: Int
    }

    static func parseDuration(_ raw: String) throws -> ICSDuration {
        var s = Substring(raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased())
        var negative = false
        if s.hasPrefix("-") { negative = true; s = s.dropFirst() } else if s.hasPrefix("+") { s = s.dropFirst() }
        guard s.hasPrefix("P") else { throw ICSParserError.malformedCalendar("无效 DURATION \(raw)") }
        s = s.dropFirst()
        var days = 0, seconds = 0, number = "", inTime = false, sawUnit = false
        for ch in s {
            if ch.isNumber {
                if number.count > 12 { throw ICSParserError.malformedCalendar("DURATION 数值溢出 \(raw)") }
                number.append(ch)
                continue
            }
            if ch == "T" {
                guard !inTime, number.isEmpty else { throw ICSParserError.malformedCalendar("无效 DURATION \(raw)") }
                inTime = true
                continue
            }
            guard !number.isEmpty, let n = Int(number), n >= 0 else {
                throw ICSParserError.malformedCalendar("无效 DURATION \(raw)")
            }
            number = ""
            sawUnit = true
            switch (ch, inTime) {
            case ("W", false):
                let (wDays, ov1) = n.multipliedReportingOverflow(by: 7)
                let (sum, ov2) = days.addingReportingOverflow(wDays)
                guard !ov1, !ov2, sum <= maxDurationDays else {
                    throw ICSParserError.malformedCalendar("DURATION 超出范围 \(raw)")
                }
                days = sum
            case ("D", false):
                let (sum, ov) = days.addingReportingOverflow(n)
                guard !ov, sum <= maxDurationDays else {
                    throw ICSParserError.malformedCalendar("DURATION 超出范围 \(raw)")
                }
                days = sum
            case ("H", true):
                let (sec, ov1) = n.multipliedReportingOverflow(by: 3600)
                let (sum, ov2) = seconds.addingReportingOverflow(sec)
                guard !ov1, !ov2, sum <= maxDurationSeconds else {
                    throw ICSParserError.malformedCalendar("DURATION 超出范围 \(raw)")
                }
                seconds = sum
            case ("M", true):
                let (sec, ov1) = n.multipliedReportingOverflow(by: 60)
                let (sum, ov2) = seconds.addingReportingOverflow(sec)
                guard !ov1, !ov2, sum <= maxDurationSeconds else {
                    throw ICSParserError.malformedCalendar("DURATION 超出范围 \(raw)")
                }
                seconds = sum
            case ("S", true):
                let (sum, ov) = seconds.addingReportingOverflow(n)
                guard !ov, sum <= maxDurationSeconds else {
                    throw ICSParserError.malformedCalendar("DURATION 超出范围 \(raw)")
                }
                seconds = sum
            default:
                throw ICSParserError.malformedCalendar("无效 DURATION \(raw)")
            }
        }
        guard sawUnit, number.isEmpty else { throw ICSParserError.malformedCalendar("无效 DURATION \(raw)") }
        if negative { return ICSDuration(days: 0, seconds: 0) }
        return ICSDuration(days: days, seconds: seconds)
    }

    // MARK: Raw events

    struct RawProperty: Sendable, Equatable {
        var value: String
        var params: [String: String]
    }

    struct RawEvent: Sendable {
        var index: Int
        var uid = ""
        var summary = ""
        var location = ""
        var status = ""
        var dtStart: RawProperty?
        var dtEnd: RawProperty?
        var duration: String?
        var rrule: String?
        var exdates: [RawProperty] = []
        var rdates: [RawProperty] = []
        var recurrenceID: RawProperty?

        init(index: Int) { self.index = index }

        var isCancelled: Bool { status.trimmingCharacters(in: .whitespaces).uppercased() == "CANCELLED" }

        mutating func apply(_ p: ContentLine) {
            let raw = RawProperty(value: p.value, params: p.params)
            switch p.name {
            case "UID": uid = p.value.trimmingCharacters(in: .whitespacesAndNewlines)
            case "SUMMARY": summary = ICSParser.collapsedText(ICSParser.unescapeText(p.value))
            case "LOCATION": location = ICSParser.collapsedText(ICSParser.unescapeText(p.value))
            case "STATUS": status = p.value
            case "DTSTART": dtStart = raw
            case "DTEND": dtEnd = raw
            case "DURATION": duration = p.value
            case "RRULE": rrule = p.value
            case "RECURRENCE-ID": recurrenceID = raw
            case "EXDATE":
                for part in p.value.split(separator: ",") {
                    exdates.append(RawProperty(value: String(part), params: p.params))
                }
            case "RDATE":
                for part in p.value.split(separator: ",") {
                    rdates.append(RawProperty(value: String(part), params: p.params))
                }
            default: break
            }
        }
    }

    /// Resolved timing of a single (non-expanded) VEVENT.
    struct Timing: Sendable {
        var start: Date
        var end: Date
        var isAllDay: Bool
        var startDate: ParsedDate
        /// Inclusive all-day span length in days (≥ 1); unused for timed events.
        var spanDays: Int
        /// Timed duration, either exact (`DTEND - DTSTART`) or nominal (`DURATION`).
        var timedDuration: ICSDuration
    }

    static func timing(_ ev: RawEvent, context: Context) throws -> Timing? {
        guard let startProp = ev.dtStart else { return nil }
        let start = try parseDateStrict(startProp.value, params: startProp.params, context: context)
        let end = try ev.dtEnd.map { try parseDateStrict($0.value, params: $0.params, context: context) }
        let duration = try ev.duration.map { try parseDuration($0) }

        switch start {
        case .date(let startDay):
            var span = 1
            if case .date(let endDay)? = end, startDay < endDay,
               let a = dayCalendar.date(from: DateComponents(year: startDay.y, month: startDay.m, day: startDay.d)),
               let b = dayCalendar.date(from: DateComponents(year: endDay.y, month: endDay.m, day: endDay.d)) {
                span = min(maxDurationDays, max(1, dayCalendar.dateComponents([.day], from: a, to: b).day ?? 1))
            } else if case .dateTime(let t, _)? = end {
                let endDay = ymd(of: t, in: context.calendar)
                if startDay < endDay,
                   let a = dayCalendar.date(from: DateComponents(year: startDay.y, month: startDay.m, day: startDay.d)),
                   let b = dayCalendar.date(from: DateComponents(year: endDay.y, month: endDay.m, day: endDay.d)) {
                    span = min(maxDurationDays, max(1, dayCalendar.dateComponents([.day], from: a, to: b).day ?? 1))
                }
            } else if end == nil, let duration, duration.days > 0 {
                span = min(maxDurationDays, duration.days)
            }
            guard let bounds = allDayBounds(startDay, span: span, context: context) else { return nil }
            return Timing(start: bounds.start, end: bounds.end, isAllDay: true, startDate: start,
                          spanDays: span, timedDuration: ICSDuration(days: 0, seconds: 0))

        case .dateTime(let t, let tz):
            var dur = ICSDuration(days: 0, seconds: 0)
            if let end {
                let rawDelta = context.instant(of: end).timeIntervalSince(t)
                if rawDelta.isFinite && rawDelta > 0 {
                    let clamped = min(rawDelta, Double(maxDurationSeconds))
                    dur.seconds = Int(clamped.rounded())
                }
            } else if let duration {
                dur = duration
            }
            let endTime = applyDuration(dur, to: t, in: tz)
            return Timing(start: t, end: endTime, isAllDay: false, startDate: start, spanDays: 1, timedDuration: dur)
        }
    }

    static func allDayBounds(_ startDay: YMD, span: Int, context: Context) -> (start: Date, end: Date)? {
        guard let first = context.dayStart(startDay),
              let lastYMD = addDays(startDay, max(1, span) - 1),
              let last = context.dayStart(lastYMD) else { return nil }
        return CalendarGapEngine.localAllDayStorageBounds(
            for: CalendarGapEngine.InclusiveDayRange(startDay: first, endDay: last), calendar: context.calendar)
    }

    static func applyDuration(_ d: ICSDuration, to start: Date, in tz: TimeZone) -> Date {
        let cal = gregorian(in: tz)
        let shifted = d.days == 0 ? start : (cal.date(byAdding: .day, value: d.days, to: start) ?? start)
        return shifted.addingTimeInterval(TimeInterval(d.seconds))
    }

    static func single(_ ev: RawEvent, context: Context) throws -> Timing? { try timing(ev, context: context) }

    static func makeEvent(_ ev: RawEvent, start: Date, end: Date, isAllDay: Bool, isRecurring: Bool,
                          isDetached: Bool, occurrenceStart: Date?, context: Context) -> HardEvent? {
        let key = ev.uid.isEmpty ? "idx\(ev.index)" : ev.uid
        let id = "ics:\(context.subscriptionID.uuidString):\(key):\(Int(start.timeIntervalSince1970))"
        return HardEvent(id: id, title: ev.summary.isEmpty ? "未命名日程" : ev.summary,
                         startTime: start, endTime: end, isAllDay: isAllDay, location: ev.location,
                         calendarTitle: context.calendarTitle, source: .icsSubscription,
                         externalEventID: ev.uid, calendarID: context.subscriptionID.uuidString,
                         isReadOnly: true, isRecurring: isRecurring, isDetached: isDetached,
                         occurrenceStartTime: occurrenceStart)
    }

    // MARK: Recurrence (RFC 5545 §3.3.10)

    struct RRule: Sendable {
        enum Freq: String, Sendable { case daily = "DAILY", weekly = "WEEKLY", monthly = "MONTHLY", yearly = "YEARLY" }
        var freq: Freq
        var interval = 1
        var count: Int?
        var until: ParsedDate?
        /// `(ordinal, weekday)`; ordinal `0` = every such weekday.
        var byDay: [(Int, Int)] = []
        var byMonthDay: [Int] = []
        var byMonth: [Int] = []
        var weekStart = 2

        static let weekdays: [String: Int] = ["SU": 1, "MO": 2, "TU": 3, "WE": 4, "TH": 5, "FR": 6, "SA": 7]
        static let supportedKeys: Set<String> = [
            "FREQ", "INTERVAL", "COUNT", "UNTIL", "BYDAY", "BYMONTHDAY", "BYMONTH", "WKST"
        ]

        init(_ raw: String, context: Context) throws {
            var parts: [String: String] = [:]
            for part in raw.split(separator: ";") {
                let kv = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                guard kv.count == 2, !kv[0].isEmpty else {
                    throw ICSParserError.malformedCalendar("无效 RRULE：\(raw)")
                }
                let key = kv[0].uppercased()
                guard Self.supportedKeys.contains(key) else {
                    throw ICSParserError.unsupportedRecurrence("RRULE \(key)")
                }
                parts[key] = kv[1]
            }
            guard let freqRaw = parts["FREQ"]?.uppercased(), let f = Freq(rawValue: freqRaw) else {
                throw ICSParserError.unsupportedRecurrence("RRULE FREQ=\(parts["FREQ"] ?? "")")
            }
            freq = f

            if let intervalRaw = parts["INTERVAL"] {
                guard let i = Int(intervalRaw), (1...ICSParser.maxInterval).contains(i) else {
                    throw ICSParserError.malformedCalendar("无效 INTERVAL=\(intervalRaw)")
                }
                interval = i
            }
            if let countRaw = parts["COUNT"] {
                guard let c = Int(countRaw), (1...ICSParser.maxCount).contains(c) else {
                    throw ICSParserError.malformedCalendar("无效 COUNT=\(countRaw)")
                }
                count = c
            }
            if let u = parts["UNTIL"] {
                until = try ICSParser.parseDateStrict(u, params: [:], context: context)
            }
            if let wRaw = parts["WKST"] {
                guard let w = Self.weekdays[wRaw.uppercased()] else {
                    throw ICSParserError.malformedCalendar("无效 WKST=\(wRaw)")
                }
                weekStart = w
            }
            if let bmRaw = parts["BYMONTH"], !bmRaw.isEmpty {
                var months: [Int] = []
                for token in bmRaw.split(separator: ",") {
                    let t = token.trimmingCharacters(in: .whitespaces)
                    guard let m = Int(t), (1...12).contains(m) else {
                        throw ICSParserError.malformedCalendar("无效 BYMONTH=\(t)")
                    }
                    if !months.contains(m) { months.append(m) }
                }
                byMonth = months.sorted()
            }
            if let bdRaw = parts["BYDAY"], !bdRaw.isEmpty {
                for token in bdRaw.split(separator: ",") {
                    let t = token.trimmingCharacters(in: .whitespaces).uppercased()
                    guard t.count >= 2, let wd = Self.weekdays[String(t.suffix(2))] else {
                        throw ICSParserError.malformedCalendar("无效 BYDAY=\(t)")
                    }
                    let prefix = String(t.dropLast(2))
                    let ordinal: Int
                    if prefix.isEmpty {
                        ordinal = 0
                    } else {
                        guard let parsed = Int(prefix), (1...53).contains(parsed) || (-53 ... -1).contains(parsed) else {
                            throw ICSParserError.malformedCalendar("无效 BYDAY 序号=\(t)")
                        }
                        ordinal = parsed
                    }
                    if ordinal != 0 && (f == .daily || f == .weekly) {
                        throw ICSParserError.unsupportedRecurrence("\(f.rawValue) 中的序号 BYDAY=\(t)")
                    }
                    byDay.append((ordinal, wd))
                }
            }
            if let mdRaw = parts["BYMONTHDAY"], !mdRaw.isEmpty {
                var mds: [Int] = []
                for token in mdRaw.split(separator: ",") {
                    let t = token.trimmingCharacters(in: .whitespaces)
                    guard let v = Int(t), (1...31).contains(v) || (-31 ... -1).contains(v) else {
                        throw ICSParserError.malformedCalendar("无效 BYMONTHDAY=\(t)")
                    }
                    if !mds.contains(v) { mds.append(v) }
                }
                byMonthDay = mds
            }
        }
    }

    private static func matchesMonthDay(_ day: Int, dim: Int, rules: [Int]) -> Bool {
        rules.contains { md in
            let resolved = md > 0 ? md : dim + md + 1
            return resolved == day
        }
    }

    private static func monthDays(year y: Int, month m: Int, byMonthDay: [Int], byDay: [(Int, Int)],
                                  defaultDay: Int?) -> [YMD] {
        let dim = daysInMonth(year: y, month: m)
        guard dim > 0 else { return [] }

        var mdSet: Set<Int>?
        if !byMonthDay.isEmpty {
            var s = Set<Int>()
            for md in byMonthDay {
                let d = md > 0 ? md : dim + md + 1
                if (1...dim).contains(d) { s.insert(d) }
            }
            mdSet = s
        }

        var wdSet: Set<Int>?
        if !byDay.isEmpty {
            var s = Set<Int>()
            for (ordinal, wd) in byDay {
                let matching = (1...dim).filter { weekday(YMD(y: y, m: m, d: $0)) == wd }
                if ordinal == 0 {
                    s.formUnion(matching)
                } else if ordinal > 0, ordinal <= matching.count {
                    s.insert(matching[ordinal - 1])
                } else if ordinal < 0, -ordinal <= matching.count {
                    s.insert(matching[matching.count + ordinal])
                }
            }
            wdSet = s
        }

        let resolved: Set<Int>
        switch (mdSet, wdSet) {
        case let (a?, b?): resolved = a.intersection(b)
        case let (a?, nil): resolved = a
        case let (nil, b?): resolved = b
        case (nil, nil):
            if let def = defaultDay, (1...dim).contains(def) { resolved = [def] } else { resolved = [] }
        }
        return resolved.sorted().map { YMD(y: y, m: m, d: $0) }
    }

    /// Lower-bound day for period `k` (used to stop walking impossible/empty-candidate periods past `windowEnd`).
    private static func periodFloorDay(_ rule: RRule, start: YMD, period k: Int) -> YMD? {
        let (step, ov) = k.multipliedReportingOverflow(by: rule.interval)
        guard !ov else { return nil }
        switch rule.freq {
        case .daily:
            return addDays(start, step)
        case .weekly:
            let (days, ov2) = step.multipliedReportingOverflow(by: 7)
            guard !ov2 else { return nil }
            let back = (weekday(start) - rule.weekStart + 7) % 7
            return addDays(start, days - back)
        case .monthly:
            let (base, ov1) = start.y.multipliedReportingOverflow(by: 12)
            let (idx1, ov2) = base.addingReportingOverflow(start.m - 1)
            let (idx, ov3) = idx1.addingReportingOverflow(step)
            guard !ov1, !ov2, !ov3, idx >= 0 else { return nil }
            let y = idx / 12, m = idx % 12 + 1
            guard (1...9999).contains(y) else { return nil }
            return YMD(y: y, m: m, d: 1)
        case .yearly:
            let (y, ov2) = start.y.addingReportingOverflow(step)
            guard !ov2, (1...9999).contains(y) else { return nil }
            return YMD(y: y, m: 1, d: 1)
        }
    }

    /// Candidate days for period `k` in ascending order (may include days before DTSTART).
    static func candidates(_ rule: RRule, start: YMD, period k: Int) -> [YMD] {
        let (step, ov) = k.multipliedReportingOverflow(by: rule.interval)
        guard !ov else { return [] }
        switch rule.freq {
        case .daily:
            guard let day = addDays(start, step) else { return [] }
            if !rule.byMonth.isEmpty, !rule.byMonth.contains(day.m) { return [] }
            if !rule.byMonthDay.isEmpty, !matchesMonthDay(day.d, dim: daysInMonth(year: day.y, month: day.m), rules: rule.byMonthDay) {
                return []
            }
            if !rule.byDay.isEmpty, !rule.byDay.contains(where: { $0.1 == weekday(day) }) { return [] }
            return [day]

        case .weekly:
            let (days, ov2) = step.multipliedReportingOverflow(by: 7)
            guard !ov2 else { return [] }
            let back = (weekday(start) - rule.weekStart + 7) % 7
            guard let weekBase = addDays(start, days - back) else { return [] }
            let wds = rule.byDay.isEmpty ? [weekday(start)] : rule.byDay.map(\.1)
            let offsets = Set(wds.map { ($0 - rule.weekStart + 7) % 7 }).sorted()
            var out: [YMD] = []
            for offset in offsets {
                guard let day = addDays(weekBase, offset) else { continue }
                if !rule.byMonth.isEmpty, !rule.byMonth.contains(day.m) { continue }
                if !rule.byMonthDay.isEmpty, !matchesMonthDay(day.d, dim: daysInMonth(year: day.y, month: day.m), rules: rule.byMonthDay) {
                    continue
                }
                out.append(day)
            }
            return out

        case .monthly:
            let (base, ov1) = start.y.multipliedReportingOverflow(by: 12)
            let (idx1, ov2) = base.addingReportingOverflow(start.m - 1)
            let (idx, ov3) = idx1.addingReportingOverflow(step)
            guard !ov1, !ov2, !ov3, idx >= 0 else { return [] }
            let y = idx / 12, m = idx % 12 + 1
            guard (1...9999).contains(y) else { return [] }
            if !rule.byMonth.isEmpty, !rule.byMonth.contains(m) { return [] }
            return monthDays(year: y, month: m, byMonthDay: rule.byMonthDay, byDay: rule.byDay, defaultDay: start.d)

        case .yearly:
            let (y, ov2) = start.y.addingReportingOverflow(step)
            guard !ov2, (1...9999).contains(y) else { return [] }

            // RFC 5545 §3.3.10: YEARLY + BYDAY without BYMONTH expands over the whole year (and ordinals are year-scoped).
            if rule.byMonth.isEmpty, !rule.byDay.isEmpty {
                var allYearDays = Set<YMD>()
                for (ordinal, wd) in rule.byDay {
                    var matching: [YMD] = []
                    for m in 1...12 {
                        let dim = daysInMonth(year: y, month: m)
                        for d in 1...dim {
                            let candidate = YMD(y: y, m: m, d: d)
                            if weekday(candidate) == wd { matching.append(candidate) }
                        }
                    }
                    if ordinal == 0 {
                        allYearDays.formUnion(matching)
                    } else if ordinal > 0, ordinal <= matching.count {
                        allYearDays.insert(matching[ordinal - 1])
                    } else if ordinal < 0, -ordinal <= matching.count {
                        allYearDays.insert(matching[matching.count + ordinal])
                    }
                }
                var sorted = allYearDays.sorted()
                if !rule.byMonthDay.isEmpty {
                    sorted = sorted.filter { day in
                        matchesMonthDay(day.d, dim: daysInMonth(year: day.y, month: day.m), rules: rule.byMonthDay)
                    }
                }
                return sorted
            }

            let months = rule.byMonth.isEmpty ? [start.m] : rule.byMonth
            var out: [YMD] = []
            for m in months {
                out.append(contentsOf: monthDays(year: y, month: m, byMonthDay: rule.byMonthDay, byDay: rule.byDay,
                                                 defaultDay: start.d))
            }
            return out
        }
    }

    /// `true` when the occurrence `(day, start)` matches an EXDATE / RECURRENCE-ID value.
    static func matches(_ value: ParsedDate, day: YMD, start: Date, isAllDay: Bool, context: Context) -> Bool {
        switch value {
        case .date(let ymd): return ymd == day
        case .dateTime(let t, _):
            return isAllDay ? ymd(of: t, in: context.calendar) == day : abs(t.timeIntervalSince(start)) < 1
        }
    }

    /// Builds a strict local wall-clock instant in `zoneCal`, returning `nil` for non-existent DST gap times.
    private static func strictWallClockDate(_ day: YMD, hms: (Int, Int, Int), in zoneCal: Calendar) -> Date? {
        let comps = DateComponents(year: day.y, month: day.m, day: day.d, hour: hms.0, minute: hms.1, second: hms.2)
        guard let date = zoneCal.date(from: comps) else { return nil }
        let back = zoneCal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        guard back.year == day.y, back.month == day.m, back.day == day.d,
              back.hour == hms.0, back.minute == hms.1, back.second == hms.2 else {
            return nil
        }
        return date
    }

    static func expand(_ ev: RawEvent, overrideIDs: [ParsedDate], context: Context,
                       budget: inout ParseBudget) throws -> [HardEvent] {
        guard let base = try timing(ev, context: context) else { return [] }

        var exdates: [ParsedDate] = []
        for ex in ev.exdates {
            exdates.append(try parseDateStrict(ex.value, params: ex.params, context: context))
        }
        var rdates: [ParsedDate] = []
        for rd in ev.rdates {
            if rd.params["VALUE"]?.uppercased() == "PERIOD" {
                throw ICSParserError.unsupportedRecurrence("RDATE;VALUE=PERIOD")
            }
            rdates.append(try parseDateStrict(rd.value, params: rd.params, context: context))
        }

        let isSeries = ev.rrule != nil || !rdates.isEmpty

        let startDay: YMD
        let zone: TimeZone
        var hms = (0, 0, 0)
        switch base.startDate {
        case .date(let ymd):
            startDay = ymd
            zone = context.calendar.timeZone
        case .dateTime(let t, let tz):
            zone = tz
            let cal = gregorian(in: tz)
            let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: t)
            startDay = YMD(y: c.year ?? 1970, m: c.month ?? 1, d: c.day ?? 1)
            hms = (c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
        }
        let zoneCal = gregorian(in: zone)

        struct Occurrence {
            var day: YMD
            var start: Date
            var end: Date
        }

        var collected: [Occurrence] = []
        var seenKeys = Set<String>()

        func appendUnique(day: YMD, start: Date, end: Date) {
            let key = base.isAllDay ? "\(day.y)-\(day.m)-\(day.d)" : "\(Int(start.timeIntervalSince1970))"
            guard seenKeys.insert(key).inserted else { return }
            collected.append(Occurrence(day: day, start: start, end: end))
        }

        if let rruleText = ev.rrule {
            let rule = try RRule(rruleText, context: context)
            let windowEndYMD = ymd(of: context.windowEnd, in: zoneCal)
            let untilYMD: YMD? = rule.until.map { u in
                switch u {
                case .date(let d): return d
                case .dateTime(let t, _): return ymd(of: t, in: zoneCal)
                }
            }
            // Stop period search once period floor exceeds windowEnd (and until if earlier).
            let stopFloorYMD: YMD = {
                if let untilYMD, untilYMD < windowEndYMD { return untilYMD }
                return windowEndYMD
            }()
            // Allow one extra day margin for timezone boundaries.
            let stopFloorWithMargin = addDays(stopFloorYMD, 2) ?? stopFloorYMD

            var generated = 0
            var k = 0
            outer: while k < maxRecurrenceIterations {
                try budget.step()
                defer { k += 1 }
                guard let floor = periodFloorDay(rule, start: startDay, period: k) else { break outer }
                if floor > stopFloorWithMargin { break outer }

                for day in candidates(rule, start: startDay, period: k) where day >= startDay {
                    let occStart: Date
                    let occEnd: Date
                    if base.isAllDay {
                        guard let bounds = allDayBounds(day, span: base.spanDays, context: context) else { continue }
                        (occStart, occEnd) = bounds
                    } else {
                        guard let s = strictWallClockDate(day, hms: hms, in: zoneCal) else { continue }
                        occStart = s
                        occEnd = applyDuration(base.timedDuration, to: s, in: zone)
                    }
                    if let until = rule.until {
                        switch until {
                        case .date(let u): if day > u { break outer }
                        case .dateTime(let u, _): if occStart > u { break outer }
                        }
                    }
                    if let count = rule.count, generated >= count { break outer }
                    generated += 1
                    if occStart > context.windowEnd { break outer }
                    if max(occEnd, occStart.addingTimeInterval(1)) > context.windowStart {
                        appendUnique(day: day, start: occStart, end: occEnd)
                        if collected.count >= maxOccurrencesPerEvent { break outer }
                    }
                }
            }
        } else {
            appendUnique(day: startDay, start: base.start, end: base.end)
        }

        // Merge explicit RDATE makeup occurrences into the uniform recurrence set.
        for rd in rdates {
            try budget.step()
            let occDay: YMD
            let occStart: Date
            let occEnd: Date
            switch rd {
            case .date(let d):
                occDay = d
                if base.isAllDay {
                    guard let bounds = allDayBounds(d, span: base.spanDays, context: context) else { continue }
                    (occStart, occEnd) = bounds
                } else {
                    guard let s = strictWallClockDate(d, hms: hms, in: zoneCal) else { continue }
                    occStart = s
                    occEnd = applyDuration(base.timedDuration, to: s, in: zone)
                }
            case .dateTime(let t, let tz):
                let cal = gregorian(in: tz)
                occDay = ymd(of: t, in: cal)
                if base.isAllDay {
                    guard let bounds = allDayBounds(occDay, span: base.spanDays, context: context) else { continue }
                    (occStart, occEnd) = bounds
                } else {
                    occStart = t
                    occEnd = applyDuration(base.timedDuration, to: t, in: tz)
                }
            }
            if max(occEnd, occStart.addingTimeInterval(1)) > context.windowStart, occStart <= context.windowEnd {
                appendUnique(day: occDay, start: occStart, end: occEnd)
                if collected.count >= maxOccurrencesPerEvent { break }
            }
        }

        var out: [HardEvent] = []
        for occ in collected {
            if exdates.contains(where: { matches($0, day: occ.day, start: occ.start, isAllDay: base.isAllDay, context: context) }) {
                continue
            }
            if overrideIDs.contains(where: { matches($0, day: occ.day, start: occ.start, isAllDay: base.isAllDay, context: context) }) {
                continue
            }
            guard let e = makeEvent(ev, start: occ.start, end: occ.end, isAllDay: base.isAllDay, isRecurring: isSeries,
                                    isDetached: false, occurrenceStart: isSeries ? occ.start : nil, context: context),
                  context.overlapsWindow(e) else { continue }
            out.append(e)
        }
        return out
    }
}
