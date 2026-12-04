import Foundation
import Testing
@testable import LabForgeCore

private let subID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
private let shanghai = TimeZone(identifier: "Asia/Shanghai")!
private let ref = d(2026, 9, 20)

private func ics(_ body: String, header: String = "") -> String {
    let lines = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Test//EN"] + (header.isEmpty ? [] : [header])
        + [body, "END:VCALENDAR"]
    return lines.joined(separator: "\r\n")
}

private func parse(_ text: String, fallback: String = "", reference: Date = ref,
                   tz: TimeZone = shanghai) throws -> ParsedICSCalendar {
    try ICSParser.parse(text, subscriptionID: subID, fallbackCalendarTitle: fallback,
                        referenceDate: reference, defaultTimeZone: tz, calendar: cal)
}

private func utc(_ y: Int, _ m: Int, _ day: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(secondsFromGMT: 0)!
    return c.date(from: DateComponents(year: y, month: m, day: day, hour: h, minute: min))!
}

// MARK: - CalendarSubscription

@Suite struct CalendarSubscriptionTests {
    @Test func normalizeURLAcceptsHTTPAndWebcal() {
        #expect(CalendarSubscription.normalizeURL("https://example.edu/cal.ics") == "https://example.edu/cal.ics")
        #expect(CalendarSubscription.normalizeURL("http://example.edu/a.ics?x=1") == "http://example.edu/a.ics?x=1")
        #expect(CalendarSubscription.normalizeURL("webcal://example.edu/feed.ics") == "https://example.edu/feed.ics")
        #expect(CalendarSubscription.normalizeURL("WEBCALS://example.edu/feed.ics") == "https://example.edu/feed.ics")
        #expect(CalendarSubscription.normalizeURL("  \n https://example.edu/x.ics \t") == "https://example.edu/x.ics")
        #expect(CalendarSubscription.normalizeURL("HTTPS://Example.edu/Path") == "https://Example.edu/Path")
    }

    @Test func normalizeURLRejectsUnsafeOrMalformed() {
        for bad in ["", "   ", "file:///etc/passwd", "javascript:alert(1)", "data:text/calendar,BEGIN",
                    "ftp://example.edu/a.ics", "https://", "https:///path", "example.edu/cal.ics",
                    "https://exa mple.edu/a.ics", "not a url"] {
            #expect(CalendarSubscription.normalizeURL(bad) == nil, "\(bad)")
        }
    }

    @Test func canonicalKeyIgnoresSchemeAndHostCaseOnly() {
        let a = CalendarSubscription.canonicalURLKey("HTTPS://Example.EDU/Feed.ics")
        let b = CalendarSubscription.canonicalURLKey("webcal://example.edu/Feed.ics")
        let c = CalendarSubscription.canonicalURLKey("https://example.edu/feed.ics")
        #expect(a == b && a != c)
    }

    @Test func modelTrimsAndFallsBack() {
        var s = CalendarSubscription(name: "  课表  ", urlString: " webcal://example.edu/a.ics ")
        #expect(s.name == "课表" && s.urlString == "https://example.edu/a.ics" && s.isEnabled)
        #expect(s.url == URL(string: "https://example.edu/a.ics") && s.effectiveName == "课表")
        s.name = "   "
        #expect(s.name.isEmpty && s.effectiveName == "example.edu")
        s.urlString = "  webcal://other.edu/b.ics  "
        #expect(s.urlString == "https://other.edu/b.ics")
        let bad = CalendarSubscription(urlString: "  javascript:x ")
        #expect(bad.urlString == "javascript:x" && bad.url == nil && bad.effectiveName == "课表订阅")
    }

    @Test func codableRoundTripAndRejection() throws {
        let s = CalendarSubscription(name: "课表", urlString: "https://example.edu/a.ics", isEnabled: false)
        let enc = try LabPersistenceStore.makeEncoder().encode(s)
        #expect(try LabPersistenceStore.makeDecoder().decode(CalendarSubscription.self, from: enc) == s)

        let minimal = #"{"id":"\#(UUID().uuidString)","urlString":"webcal://example.edu/a.ics"}"#
        let m = try LabPersistenceStore.makeDecoder().decode(CalendarSubscription.self, from: Data(minimal.utf8))
        #expect(m.name.isEmpty && m.isEnabled && m.urlString == "https://example.edu/a.ics")

        for bad in [#"{"urlString":"https://example.edu/a.ics"}"#,
                    #"{"id":"\#(UUID().uuidString)","urlString":"file:///x"}"#,
                    #"{"id":"\#(UUID().uuidString)","urlString":""}"#] {
            #expect(throws: (any Error).self) {
                try LabPersistenceStore.makeDecoder().decode(CalendarSubscription.self, from: Data(bad.utf8))
            }
        }
    }

    @Test func settingsDeduplicateFilterAndCap() {
        let id = UUID()
        let items = [
            CalendarSubscription(id: id, name: "A", urlString: "https://example.edu/a.ics"),
            CalendarSubscription(id: id, name: "dup id", urlString: "https://example.edu/z.ics"),
            CalendarSubscription(name: "dup url", urlString: "webcal://EXAMPLE.edu/a.ics"),
            CalendarSubscription(name: "bad", urlString: "file:///x.ics"),
            CalendarSubscription(name: "B", urlString: "webcal://example.edu/b.ics"),
        ]
        var settings = LabSettings(icsSubscriptions: items)
        #expect(settings.icsSubscriptions.map(\.name) == ["A", "B"])
        #expect(settings.icsSubscriptions[1].urlString == "https://example.edu/b.ics")

        settings.icsSubscriptions = (0..<30).map { CalendarSubscription(urlString: "https://example.edu/\($0).ics") }
        #expect(settings.icsSubscriptions.count == CalendarSubscription.maxSubscriptions)
        #expect(settings.icsSubscriptions.first?.urlString == "https://example.edu/0.ics")
        #expect(LabSettings().icsSubscriptions.isEmpty)
    }

    @Test func settingsLossyDecodingAndRoundTrip() throws {
        let good1 = UUID(), good2 = UUID()
        let json = """
        {"dailyTargetHours": 5, "icsSubscriptions": [
          {"id": "\(good1.uuidString)", "name": "课表", "urlString": "webcal://example.edu/a.ics"},
          {"id": "not-a-uuid", "urlString": "https://example.edu/x.ics"},
          {"id": "\(UUID().uuidString)", "urlString": "javascript:alert(1)"},
          42,
          {"id": "\(good2.uuidString)", "urlString": "https://example.edu/b.ics", "isEnabled": false}
        ]}
        """
        let s = try LabPersistenceStore.makeDecoder().decode(LabSettings.self, from: Data(json.utf8))
        #expect(s.dailyTargetHours == 5)
        #expect(s.icsSubscriptions.map(\.id) == [good1, good2])
        #expect(s.icsSubscriptions[0].urlString == "https://example.edu/a.ics" && !s.icsSubscriptions[1].isEnabled)

        let broken = #"{"dailyTargetHours": 5, "icsSubscriptions": "oops"}"#
        let b = try LabPersistenceStore.makeDecoder().decode(LabSettings.self, from: Data(broken.utf8))
        #expect(b.icsSubscriptions.isEmpty && b.dailyTargetHours == 5)

        let enc = try LabPersistenceStore.makeEncoder().encode(s)
        #expect(try LabPersistenceStore.makeDecoder().decode(LabSettings.self, from: enc) == s)
    }
}

// MARK: - HardEvent ICS source

@Suite struct ICSHardEventTests {
    @Test func subscriptionEventsAreStrictlyReadOnly() throws {
        let e = HardEvent(id: "ics:1", title: "课", startTime: d(2026, 9, 21, 8), endTime: d(2026, 9, 21, 9),
                          source: .icsSubscription, isReadOnly: false, isRecurring: true)
        #expect(e.isReadOnly && !e.canEdit && !e.canMoveCalendar && !e.supportsFutureRecurrenceSpan)

        let enc = try LabPersistenceStore.makeEncoder().encode(e)
        let back = try LabPersistenceStore.makeDecoder().decode(HardEvent.self, from: enc)
        #expect(back == e && back.source == .icsSubscription)

        let manual = HardEvent(id: "m", title: "m", startTime: d(2026, 9, 21, 8), endTime: d(2026, 9, 21, 9))
        let merged = LabPersistenceStore.mergedManualEvents([manual, e], [e])
        #expect(merged.map(\.id) == ["m"])
    }

    @Test func unknownSourceStillDecodesAsManual() throws {
        let json = #"{"id":"x","title":"t","startTime":"2026-09-21T00:00:00Z","endTime":"2026-09-21T01:00:00Z","source":"futureThing"}"#
        let e = try LabPersistenceStore.makeDecoder().decode(HardEvent.self, from: Data(json.utf8))
        #expect(e.source == .manual)
    }
}

// MARK: - ICSParser

@Suite struct ICSParserTests {
    @Test func realWorldFeed() throws {
        let text = [
            "BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//School//Timetable//CN",
            "X-WR-CALNAME:2026秋季课表\\, 研一", "X-WR-TIMEZONE:Asia/Shanghai",
            "BEGIN:VTIMEZONE", "TZID:Asia/Shanghai", "BEGIN:STANDARD", "DTSTART:19700101T000000",
            "TZOFFSETFROM:+0800", "TZOFFSETTO:+0800", "END:STANDARD", "END:VTIMEZONE",
            "BEGIN:VEVENT", "UID:course-1@school", "DTSTART;TZID=Asia/Shanghai:20260921T080000",
            "DTEND;TZID=Asia/Shanghai:20260921T093500",
            "SUMMARY:高级免疫学\\, 第1讲\\; 必修\\nA班 \\\\ 双周",
            "LOCATION:逸夫楼 3", " 02 教室", "END:VEVENT",
            "BEGIN:VEVENT", "UID:holiday", "DTSTART;VALUE=DATE:20260922", "DTEND;VALUE=DATE:20260923",
            "SUMMARY:校运会停课", "END:VEVENT",
            "BEGIN:VEVENT", "UID:trip", "DTSTART;VALUE=DATE:20260925", "DTEND;VALUE=DATE:20260928",
            "SUMMARY:学术会议", "END:VEVENT",
            "END:VCALENDAR",
        ].joined(separator: "\r\n")
        let parsed = try parse(text)
        #expect(parsed.calendarName == "2026秋季课表, 研一" && parsed.timeZoneID == "Asia/Shanghai")
        #expect(parsed.events.count == 3)

        let course = try #require(parsed.events.first { $0.externalEventID == "course-1@school" })
        #expect(course.title == "高级免疫学, 第1讲; 必修 A班 \\ 双周")
        #expect(course.location == "逸夫楼 302 教室")
        #expect(course.startTime == d(2026, 9, 21, 8) && course.endTime == d(2026, 9, 21, 9, 35))
        #expect(!course.isAllDay && course.source == .icsSubscription && course.isReadOnly && !course.canEdit)
        #expect(course.calendarID == subID.uuidString && course.calendarTitle == "2026秋季课表, 研一")
        #expect(course.id == "ics:\(subID.uuidString):course-1@school:\(Int(d(2026, 9, 21, 8).timeIntervalSince1970))")
        #expect(!course.isRecurring && !course.isDetached)

        let holiday = try #require(parsed.events.first { $0.externalEventID == "holiday" })
        #expect(holiday.isAllDay && holiday.startTime == d(2026, 9, 22) && holiday.endTime == d(2026, 9, 23))

        let trip = try #require(parsed.events.first { $0.externalEventID == "trip" })
        #expect(trip.isAllDay && trip.startTime == d(2026, 9, 25) && trip.endTime == d(2026, 9, 28))
        let range = CalendarGapEngine.inclusiveAllDayRange(startTime: trip.startTime, endTime: trip.endTime, calendar: cal)
        #expect(range.startDay == d(2026, 9, 25) && range.endDay == d(2026, 9, 27))

        #expect(parsed.events.map(\.startTime) == parsed.events.map(\.startTime).sorted())
        #expect(try parse(text, fallback: "  我的课表 ").events.allSatisfy { $0.calendarTitle == "我的课表" })
    }

    @Test func allDayEdgeCases() throws {
        let text = ics("""
        BEGIN:VEVENT\r\nUID:a\r\nDTSTART;VALUE=DATE:20260921\r\nSUMMARY:no end\r\nEND:VEVENT\r
        BEGIN:VEVENT\r\nUID:b\r\nDTSTART;VALUE=DATE:20260921\r\nDTEND;VALUE=DATE:20260921\r\nSUMMARY:same\r\nEND:VEVENT\r
        BEGIN:VEVENT\r\nUID:c\r\nDTSTART:20260921\r\nDURATION:P3D\r\nSUMMARY:dur\r\nEND:VEVENT
        """)
        let byUID = Dictionary(uniqueKeysWithValues: try parse(text).events.map { ($0.externalEventID, $0) })
        #expect(byUID["a"]?.isAllDay == true && byUID["a"]?.endTime == d(2026, 9, 22))
        #expect(byUID["b"]?.endTime == d(2026, 9, 22))
        #expect(byUID["c"]?.isAllDay == true && byUID["c"]?.endTime == d(2026, 9, 24))
    }

    @Test func nestedAlarmDoesNotClobberEvent() throws {
        let text = ics("""
        BEGIN:VEVENT
        UID:with-alarm
        DTSTART;TZID=Asia/Shanghai:20260921T140000
        DURATION:PT1H30M
        SUMMARY:组会
        BEGIN:VALARM
        ACTION:DISPLAY
        SUMMARY:提醒：组会
        DESCRIPTION:Reminder
        DURATION:PT15M
        TRIGGER:-PT15M
        END:VALARM
        LOCATION:B302
        END:VEVENT
        BEGIN:VTODO
        UID:todo
        DTSTART:20260921T100000
        SUMMARY:todo should be ignored
        END:VTODO
        """)
        let events = try parse(text).events
        #expect(events.count == 1)
        let e = try #require(events.first)
        #expect(e.title == "组会" && e.location == "B302")
        #expect(e.startTime == d(2026, 9, 21, 14) && e.endTime == d(2026, 9, 21, 15, 30))
    }

    @Test func cancelledEventsSkipped() throws {
        let text = ics("""
        BEGIN:VEVENT\nUID:x\nDTSTART:20260921T080000\nSTATUS:cancelled\nSUMMARY:gone\nEND:VEVENT
        BEGIN:VEVENT\nUID:y\nDTSTART:20260921T090000\nSTATUS:CONFIRMED\nSUMMARY:kept\nEND:VEVENT
        BEGIN:VEVENT\nUID:z\nSUMMARY:no start\nEND:VEVENT
        """)
        #expect(try parse(text).events.map(\.title) == ["kept"])
    }

    @Test func timeZoneVariants() throws {
        let text = ics("""
        BEGIN:VEVENT\nUID:utc\nDTSTART:20260921T000000Z\nDTEND:20260921T010000Z\nSUMMARY:utc\nEND:VEVENT
        BEGIN:VEVENT\nUID:float\nDTSTART:20260921T100000\nDURATION:PT45M\nSUMMARY:float\nEND:VEVENT
        BEGIN:VEVENT\nUID:quoted\nDTSTART;TZID="Asia/Shanghai":20260921T110000\nSUMMARY:quoted\nEND:VEVENT
        BEGIN:VEVENT\nUID:win\nDTSTART;TZID=China Standard Time:20260921T120000\nDTEND;TZID=China Standard Time:20260921T130000\nSUMMARY:win\nEND:VEVENT
        BEGIN:VEVENT\nUID:ny\nDTSTART;TZID=Eastern Standard Time:20260921T080000\nDURATION:PT1H\nSUMMARY:ny\nEND:VEVENT
        BEGIN:VEVENT\nUID:etc\nDTSTART;TZID=Etc/UTC:20260921T020000\nSUMMARY:etc\nEND:VEVENT
        """, header: "X-WR-TIMEZONE:Asia/Tokyo")
        let byUID = Dictionary(uniqueKeysWithValues: try parse(text, tz: TimeZone(identifier: "America/Los_Angeles")!)
            .events.map { ($0.externalEventID, $0) })
        #expect(byUID["utc"]?.startTime == utc(2026, 9, 21, 0) && byUID["utc"]?.endTime == utc(2026, 9, 21, 1))
        // Floating → X-WR-TIMEZONE (Tokyo, UTC+9).
        #expect(byUID["float"]?.startTime == utc(2026, 9, 21, 1) && byUID["float"]?.endTime == utc(2026, 9, 21, 1, 45))
        #expect(byUID["quoted"]?.startTime == d(2026, 9, 21, 11))
        #expect(byUID["win"]?.startTime == d(2026, 9, 21, 12) && byUID["win"]?.endTime == d(2026, 9, 21, 13))
        #expect(byUID["ny"]?.startTime == utc(2026, 9, 21, 12) && byUID["ny"]?.durationSeconds == 3600)
        #expect(byUID["etc"]?.startTime == utc(2026, 9, 21, 2))
        #expect(byUID["etc"]?.durationSeconds == 0)

        // Unknown explicit TZID is rejected instead of silently shifting times.
        let unknownTZ = ics("BEGIN:VEVENT\nUID:unknown\nDTSTART;TZID=Mars/Olympus:20260921T150000\nSUMMARY:unknown\nEND:VEVENT")
        #expect(throws: ICSParserError.unknownTimeZone("Mars/Olympus")) { try parse(unknownTZ) }

        // Floating without X-WR-TIMEZONE → defaultTimeZone.
        let plain = ics("BEGIN:VEVENT\nUID:f\nDTSTART:20260921T100000\nEND:VEVENT")
        #expect(try parse(plain).events.first?.startTime == d(2026, 9, 21, 10))
    }

    @Test func durationParsingAndOverflowSafety() throws {
        #expect(try ICSParser.parseDuration("PT1H30M") == .init(days: 0, seconds: 5400))
        #expect(try ICSParser.parseDuration("P1W") == .init(days: 7, seconds: 0))
        #expect(try ICSParser.parseDuration("P1DT2H3M4S") == .init(days: 1, seconds: 7384))
        #expect(try ICSParser.parseDuration("-PT15M") == .init(days: 0, seconds: 0))
        #expect(throws: ICSParserError.self) { _ = try ICSParser.parseDuration("1H") }
        #expect(throws: ICSParserError.self) { _ = try ICSParser.parseDuration("P") }
        #expect(throws: ICSParserError.self) { _ = try ICSParser.parseDuration("P999999999999999999D") }
        #expect(throws: ICSParserError.self) { _ = try ICSParser.parseDuration("PT999999999999999H") }
    }

    @Test func weeklyRRuleWithCountAndExdate() throws {
        // 2026-09-21 is a Monday.
        let text = ics("""
        BEGIN:VEVENT
        UID:weekly
        DTSTART;TZID=Asia/Shanghai:20260921T080000
        DTEND;TZID=Asia/Shanghai:20260921T093500
        RRULE:FREQ=WEEKLY;BYDAY=MO,WE;COUNT=6;WKST=MO
        EXDATE;TZID=Asia/Shanghai:20260923T080000,20260930T080000
        EXDATE;TZID=Asia/Shanghai:20261005T080000
        SUMMARY:分子生物学
        END:VEVENT
        """)
        let events = try parse(text).events
        #expect(events.map(\.startTime) == [d(2026, 9, 21, 8), d(2026, 9, 28, 8), d(2026, 10, 7, 8)])
        #expect(events.allSatisfy { $0.isRecurring && !$0.isDetached && $0.durationSeconds == 95 * 60 })
        #expect(events.allSatisfy { $0.occurrenceStartTime == $0.startTime })
        #expect(Set(events.map(\.id)).count == events.count)
    }

    @Test func rruleUntilDailyAndMonthly() throws {
        let text = ics("""
        BEGIN:VEVENT\nUID:until\nDTSTART:20260921T190000Z\nDURATION:PT1H\nRRULE:FREQ=WEEKLY;UNTIL=20261005T190000Z\nSUMMARY:u\nEND:VEVENT
        BEGIN:VEVENT\nUID:daily\nDTSTART;VALUE=DATE:20260921\nRRULE:FREQ=DAILY;INTERVAL=2;COUNT=3\nSUMMARY:d\nEND:VEVENT
        BEGIN:VEVENT\nUID:monthly\nDTSTART;TZID=Asia/Shanghai:20260131T090000\nRRULE:FREQ=MONTHLY;COUNT=4\nSUMMARY:m\nEND:VEVENT
        BEGIN:VEVENT\nUID:firstmon\nDTSTART;TZID=Asia/Shanghai:20261005T090000\nRRULE:FREQ=MONTHLY;BYDAY=1MO;COUNT=3\nSUMMARY:fm\nEND:VEVENT
        """)
        let events = try parse(text, reference: d(2026, 2, 15)).events
        let until = events.filter { $0.externalEventID == "until" }.map(\.startTime)
        #expect(until == [utc(2026, 9, 21, 19), utc(2026, 9, 28, 19), utc(2026, 10, 5, 19)])
        let daily = events.filter { $0.externalEventID == "daily" }
        #expect(daily.map(\.startTime) == [d(2026, 9, 21), d(2026, 9, 23), d(2026, 9, 25)] && daily.allSatisfy(\.isAllDay))
        // Jan 31 monthly: months without day 31 are skipped (Jan, Mar, May, Jul).
        let monthly = events.filter { $0.externalEventID == "monthly" }.map(\.startTime)
        #expect(monthly == [d(2026, 1, 31, 9), d(2026, 3, 31, 9), d(2026, 5, 31, 9), d(2026, 7, 31, 9)])
        let firstMon = events.filter { $0.externalEventID == "firstmon" }.map(\.startTime)
        #expect(firstMon == [d(2026, 10, 5, 9), d(2026, 11, 2, 9), d(2026, 12, 7, 9)])
    }

    @Test func infiniteRRuleIsBounded() throws {
        let text = ics("""
        BEGIN:VEVENT\nUID:forever\nDTSTART:20000101T080000Z\nRRULE:FREQ=DAILY\nSUMMARY:forever\nEND:VEVENT
        BEGIN:VEVENT\nUID:weekly\nDTSTART;TZID=Asia/Shanghai:20240101T080000\nRRULE:FREQ=WEEKLY\nSUMMARY:w\nEND:VEVENT
        """)
        let events = try parse(text)
        let daily = events.events.filter { $0.externalEventID == "forever" }
        // 31 + 366 days window → one occurrence per day, never more than the per-event cap.
        #expect(daily.count == 397 && daily.count <= ICSParser.maxOccurrencesPerEvent)
        #expect(daily.allSatisfy { $0.startTime >= ref.addingTimeInterval(-31 * 86_400) })
        let weekly = events.events.filter { $0.externalEventID == "weekly" }
        #expect((50...60).contains(weekly.count))
        #expect(weekly.allSatisfy { $0.startTime <= ref.addingTimeInterval(366 * 86_400) })
    }

    @Test func recurrenceIDOverrideAndCancellation() throws {
        let text = ics("""
        BEGIN:VEVENT
        UID:series
        DTSTART;TZID=Asia/Shanghai:20260921T080000
        DTEND;TZID=Asia/Shanghai:20260921T090000
        RRULE:FREQ=WEEKLY;COUNT=4
        SUMMARY:免疫学
        END:VEVENT
        BEGIN:VEVENT
        UID:series
        RECURRENCE-ID;TZID=Asia/Shanghai:20260928T080000
        DTSTART;TZID=Asia/Shanghai:20260929T140000
        DTEND;TZID=Asia/Shanghai:20260929T150000
        SUMMARY:免疫学（调课）
        LOCATION:新教室
        END:VEVENT
        BEGIN:VEVENT
        UID:series
        RECURRENCE-ID;TZID=Asia/Shanghai:20261005T080000
        DTSTART;TZID=Asia/Shanghai:20261005T080000
        STATUS:CANCELLED
        SUMMARY:国庆停课
        END:VEVENT
        """)
        let events = try parse(text).events
        #expect(events.map(\.startTime) == [d(2026, 9, 21, 8), d(2026, 9, 29, 14), d(2026, 10, 12, 8)])
        let override = events[1]
        #expect(override.title == "免疫学（调课）" && override.location == "新教室")
        #expect(override.isRecurring && override.isDetached && override.occurrenceStartTime == d(2026, 9, 28, 8))
        #expect(events[0].isRecurring && !events[0].isDetached)
        #expect(events.allSatisfy { $0.source == .icsSubscription && !$0.canEdit })
    }

    @Test func duplicateIDsGetSuffix() throws {
        let text = ics("""
        BEGIN:VEVENT\nUID:same\nDTSTART:20260921T080000\nSUMMARY:a\nEND:VEVENT
        BEGIN:VEVENT\nUID:same\nDTSTART:20260921T080000\nSUMMARY:b\nEND:VEVENT
        BEGIN:VEVENT\nDTSTART:20260921T090000\nSUMMARY:no uid\nEND:VEVENT
        """)
        let ids = try parse(text).events.map(\.id)
        let base = "ics:\(subID.uuidString):same:\(Int(d(2026, 9, 21, 8).timeIntervalSince1970))"
        #expect(Set(ids).count == 3 && ids.contains(base) && ids.contains("\(base)-#2"))
        #expect(ids.contains { $0.hasPrefix("ics:\(subID.uuidString):idx") })
    }

    @Test func rejectsNonCalendarAndOversizedPayloads() throws {
        #expect(throws: ICSParserError.notAnICSCalendar) {
            try parse("<!DOCTYPE html><html><body>404 Not Found</body></html>")
        }
        #expect(throws: ICSParserError.self) { try parse("BEGIN:VCALENDAR\nVERSION:2.0") }
        #expect(throws: ICSParserError.notAnICSCalendar) { try parse("") }

        let big = Data(count: ICSParser.maxInputBytes + 1)
        #expect(throws: ICSParserError.payloadTooLarge) {
            try ICSParser.parse(big, subscriptionID: subID, calendar: cal)
        }
        let bigText = String(repeating: "X", count: ICSParser.maxInputBytes + 1)
        #expect(throws: ICSParserError.payloadTooLarge) { try parse(bigText) }
        #expect(ICSParserError.notAnICSCalendar.errorDescription?.isEmpty == false)
    }

    @Test func dataEntryPointAndEmptyCalendar() throws {
        let text = "\u{FEFF}" + ics("BEGIN:VEVENT\nUID:u\nDTSTART:20260921T080000\nSUMMARY:课\nEND:VEVENT")
        let parsed = try ICSParser.parse(Data(text.utf8), subscriptionID: subID, referenceDate: ref,
                                         defaultTimeZone: shanghai, calendar: cal)
        #expect(parsed.events.map(\.title) == ["课"] && parsed.calendarName == nil)
        #expect(parsed.events.first?.calendarTitle == "课表订阅")
        #expect(try parse(ics("")).events.isEmpty)
    }

    @Test func contentLineParsing() throws {
        let line = try #require(ICSParser.ContentLine(#"dtStart;tzid="Asia/Shanghai";X-NOTE="a:b;c":20260921T080000"#))
        #expect(line.name == "DTSTART" && line.params["TZID"] == "Asia/Shanghai" && line.params["X-NOTE"] == "a:b;c")
        #expect(line.value == "20260921T080000")
        #expect(ICSParser.ContentLine("no colon here") == nil)
        #expect(ICSParser.unfoldedLines("A:1\r\n 2\r\n\t3\rB:4\nC:5") == ["A:123", "B:4", "C:5"])
        #expect(ICSParser.unescapeText(#"a\,b\;c\nd\Ne\\f"#) == "a,b;c\nd\ne\\f")
    }

    // MARK: Codex audit regression tests

    @Test func byteLevelUnfoldingPreservesSplitUTF8ChineseCharacters() throws {
        // Split a 3-byte UTF-8 Chinese character ("研" = E7 A0 94) across a CRLF + space fold boundary.
        var raw = Data("BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\nUID:utf8\r\nDTSTART;TZID=Asia/Shanghai:20260921T090000\r\nDTEND;TZID=Asia/Shanghai:20260921T100000\r\nSUMMARY:".utf8)
        let titleBytes = Array("研铸实验室课表".utf8)
        raw.append(contentsOf: titleBytes[0..<2]) // mid-character split inside "研"
        raw.append(contentsOf: "\r\n ".utf8)
        raw.append(contentsOf: titleBytes[2...])
        raw.append(contentsOf: "\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n".utf8)

        let parsed = try ICSParser.parse(raw, subscriptionID: subID, referenceDate: ref,
                                         defaultTimeZone: shanghai, calendar: cal)
        #expect(parsed.events.map(\.title) == ["研铸实验室课表"])
    }

    @Test func rruleOverflowSafetyAndUnsupportedKeys() throws {
        // Int.min in BYMONTHDAY must never trap on abs().
        let minMonthDay = ics("BEGIN:VEVENT\nUID:a\nDTSTART:20260921T090000Z\nRRULE:FREQ=MONTHLY;BYMONTHDAY=-9223372036854775808\nEND:VEVENT")
        #expect(throws: ICSParserError.self) { try parse(minMonthDay) }

        let hugeInterval = ics("BEGIN:VEVENT\nUID:b\nDTSTART:20260921T090000Z\nRRULE:FREQ=DAILY;INTERVAL=999999999999999\nEND:VEVENT")
        #expect(throws: ICSParserError.self) { try parse(hugeInterval) }

        let unsupportedByHour = ics("BEGIN:VEVENT\nUID:c\nDTSTART:20260921T090000Z\nRRULE:FREQ=DAILY;BYHOUR=9,14\nEND:VEVENT")
        #expect(throws: ICSParserError.self) { try parse(unsupportedByHour) }
    }

    @Test func rruleIntersectionsFriday13thDailyWeeklyAndYearly() throws {
        // MONTHLY intersection: Friday the 13th (2026 has Feb 13, Mar 13, Nov 13).
        let fri13 = ics("""
        BEGIN:VEVENT
        UID:fri13
        DTSTART;TZID=Asia/Shanghai:20260213T100000
        DTEND;TZID=Asia/Shanghai:20260213T110000
        RRULE:FREQ=MONTHLY;BYMONTHDAY=13;BYDAY=FR;COUNT=3
        SUMMARY:十三号星期五
        END:VEVENT
        """)
        let friEvents = try parse(fri13, reference: d(2026, 2, 1)).events
        #expect(friEvents.map(\.startTime) == [d(2026, 2, 13, 10), d(2026, 3, 13, 10), d(2026, 11, 13, 10)])

        // DAILY with BYMONTHDAY filters rather than ignoring BYMONTHDAY.
        let dailyMD = ics("""
        BEGIN:VEVENT
        UID:dmd
        DTSTART;TZID=Asia/Shanghai:20260910T090000
        RRULE:FREQ=DAILY;BYMONTHDAY=10,15;COUNT=2
        SUMMARY:dmd
        END:VEVENT
        """)
        #expect(try parse(dailyMD).events.map(\.startTime) == [d(2026, 9, 10, 9), d(2026, 9, 15, 9)])

        // YEARLY with BYMONTH + BYDAY (e.g. 4th Thursday of November = Thanksgiving 2026-11-26).
        let yearlyBD = ics("""
        BEGIN:VEVENT
        UID:ybd
        DTSTART;TZID=Asia/Shanghai:20261126T180000
        RRULE:FREQ=YEARLY;BYMONTH=11;BYDAY=4TH;COUNT=1
        SUMMARY:感恩节
        END:VEVENT
        """)
        #expect(try parse(yearlyBD).events.map(\.startTime) == [d(2026, 11, 26, 18)])
    }

    @Test func dstSpringForwardGapSkippedWithoutConsumingCount() throws {
        // America/New_York springs forward on 2026-03-08 (02:00 -> 03:00), so 02:30 does not exist on Mar 8.
        let text = ics("""
        BEGIN:VEVENT
        UID:dst
        DTSTART;TZID=America/New_York:20260307T023000
        DURATION:PT30M
        RRULE:FREQ=DAILY;COUNT=3
        SUMMARY:DST Test
        END:VEVENT
        """)
        let ny = TimeZone(identifier: "America/New_York")!
        var nyCal = Calendar(identifier: .gregorian)
        nyCal.timeZone = ny
        let events = try ICSParser.parse(text, subscriptionID: subID,
                                         referenceDate: nyCal.date(from: DateComponents(year: 2026, month: 3, day: 1))!,
                                         defaultTimeZone: ny, calendar: nyCal).events
        #expect(events.count == 3)
        let days = events.map { nyCal.dateComponents([.year, .month, .day, .hour, .minute], from: $0.startTime) }
        #expect(days.map(\.day) == [7, 9, 10])
        #expect(days.allSatisfy { $0.hour == 2 && $0.minute == 30 })
    }

    @Test func customVTimeZoneAndRDateAndExdateOnNonRRule() throws {
        let text = ics("""
        BEGIN:VTIMEZONE
        TZID:Custom/Campus+08
        BEGIN:STANDARD
        DTSTART:19700101T000000
        TZOFFSETFROM:+0800
        TZOFFSETTO:+0800
        END:STANDARD
        END:VTIMEZONE
        BEGIN:VEVENT
        UID:makeup
        DTSTART;TZID=Custom/Campus+08:20260921T085000
        DTEND;TZID=Custom/Campus+08:20260921T102500
        RDATE;TZID=Custom/Campus+08:20260926T085000
        EXDATE;TZID=Custom/Campus+08:20260921T085000
        SUMMARY:补课测试
        END:VEVENT
        """)
        let events = try parse(text).events
        // Original 09-21 excluded by EXDATE even without RRULE; RDATE 09-26 retained in Custom/Campus+08 (+08:00).
        #expect(events.count == 1)
        #expect(events[0].startTime == d(2026, 9, 26, 8, 50))
        #expect(events[0].endTime == d(2026, 9, 26, 10, 25))
    }

    @Test func rejectsInvalidDatesTruncatedCalendarAndThisAndFuture() throws {
        let feb30 = ics("BEGIN:VEVENT\nUID:bad\nDTSTART;VALUE=DATE:20260230\nSUMMARY:bad\nEND:VEVENT")
        #expect(throws: ICSParserError.self) { try parse(feb30) }

        let truncated = "BEGIN:VCALENDAR\nVERSION:2.0\nBEGIN:VEVENT\nUID:t\nDTSTART:20260921T090000Z\nEND:VCALENDAR"
        #expect(throws: ICSParserError.self) { try parse(truncated) }

        let thisAndFuture = ics("""
        BEGIN:VEVENT
        UID:taf
        RECURRENCE-ID;RANGE=THISANDFUTURE;TZID=Asia/Shanghai:20260928T080000
        DTSTART;TZID=Asia/Shanghai:20260928T090000
        SUMMARY:批量改期
        END:VEVENT
        """)
        #expect(throws: ICSParserError.self) { try parse(thisAndFuture) }
    }

    @Test func cooperativeCancellationAndCanonicalURLNormalization() throws {
        let text = ics("BEGIN:VEVENT\nUID:u\nDTSTART:20260921T080000\nSUMMARY:a\nEND:VEVENT")
        #expect(throws: CancellationError.self) {
            try ICSParser.parse(text, subscriptionID: subID, referenceDate: ref,
                                defaultTimeZone: shanghai, calendar: cal, isCancelled: { true })
        }

        #expect(CalendarSubscription.canonicalURLKey("https://Example.COM:443#frag")
                == CalendarSubscription.canonicalURLKey("https://example.com/"))
        #expect(CalendarSubscription.canonicalURLKey("http://example.com:80/a.ics#top")
                == CalendarSubscription.canonicalURLKey("http://example.com/a.ics"))
        #expect(CalendarSubscription.canonicalURLKey("https://example.com:8443/a.ics")
                != CalendarSubscription.canonicalURLKey("https://example.com/a.ics"))
    }
}
