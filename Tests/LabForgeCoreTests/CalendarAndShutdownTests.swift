import Foundation
import Testing
@testable import LabForgeCore

private func ev(_ id: String, _ start: Date, _ end: Date, title: String? = nil, allDay: Bool = false,
                source: HardEventSource = .manual) -> HardEvent {
    HardEvent(id: id, title: title ?? id, startTime: start, endTime: end, isAllDay: allDay, source: source)
}

private func tempStore() -> LabPersistenceStore {
    LabPersistenceStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("cal-\(UUID()).json"))
}

// MARK: - HardEvent

@Suite struct HardEventTests {
    @Test func clampingAndHelpers() {
        let e = HardEvent(title: "  组会  ", startTime: d(2026, 12, 3, 14), endTime: d(2026, 12, 3, 13))
        #expect(e.endTime == e.startTime && e.durationSeconds == 0)
        #expect(e.trimmedTitle == "组会" && !e.id.isEmpty && e.source == .manual && !e.isAllDay)
        #expect(e.location.isEmpty && e.calendarTitle.isEmpty)

        let m = ev("m", d(2026, 12, 3, 14), d(2026, 12, 3, 15))
        #expect(m.durationSeconds == 3600)
        #expect(m.isUpcoming(at: d(2026, 12, 3, 13)) && !m.isOngoing(at: d(2026, 12, 3, 13)) && !m.isPast(at: d(2026, 12, 3, 13)))
        #expect(m.isOngoing(at: d(2026, 12, 3, 14)) && !m.isUpcoming(at: d(2026, 12, 3, 14)))
        #expect(m.isOngoing(at: d(2026, 12, 3, 14, 59)))
        #expect(m.isPast(at: d(2026, 12, 3, 15)) && !m.isOngoing(at: d(2026, 12, 3, 15)))

        let allDay = ev("a", d(2026, 12, 3), d(2026, 12, 4), allDay: true)
        for t in [d(2026, 12, 2), d(2026, 12, 3, 12), d(2026, 12, 5)] {
            #expect(!allDay.isOngoing(at: t) && !allDay.isUpcoming(at: t) && !allDay.isPast(at: t))
        }
    }

    @Test func codableRoundTripAndResilience() throws {
        let full = HardEvent(id: "x1", title: "流式上机", startTime: d(2026, 12, 3, 9), endTime: d(2026, 12, 3, 11),
                             isAllDay: false, location: "B302", calendarTitle: "仪器", source: .systemCalendar)
        let enc = try LabPersistenceStore.makeEncoder().encode(full)
        #expect(try LabPersistenceStore.makeDecoder().decode(HardEvent.self, from: enc) == full)

        let raw = """
        [
          {"id":"a","title":"组会","startTime":"2026-12-03T06:00:00Z","endTime":"2026-12-03T07:00:00Z","source":"outlook","isAllDay":"no"},
          {"id":"b","title":"倒置","startTime":"2026-12-03T08:00:00Z","endTime":"2026-12-03T07:00:00Z"}
        ]
        """
        let list = try LabPersistenceStore.makeDecoder().decode([HardEvent].self, from: Data(raw.utf8))
        #expect(list[0].source == .manual && !list[0].isAllDay && list[0].location.isEmpty)
        #expect(list[1].endTime == list[1].startTime)
        #expect(try JSONDecoder().decode([HardEventSource].self, from: Data(#"["systemCalendar","??"]"#.utf8)) == [.systemCalendar, .manual])

        for bad in [
            #"{"title":"无ID","startTime":"2026-12-03T06:00:00Z","endTime":"2026-12-03T07:00:00Z"}"#,
            #"{"id":"  ","title":"空ID","startTime":"2026-12-03T06:00:00Z","endTime":"2026-12-03T07:00:00Z"}"#,
            #"{"id":"c","title":"无开始","endTime":"2026-12-03T07:00:00Z"}"#,
            #"{"id":"c","title":"无结束","startTime":"2026-12-03T06:00:00Z"}"#,
            #"{"id":"c","startTime":"2026-12-03T06:00:00Z","endTime":"2026-12-03T07:00:00Z"}"#,
        ] {
            #expect(throws: DecodingError.self) { _ = try LabPersistenceStore.makeDecoder().decode(HardEvent.self, from: Data(bad.utf8)) }
        }
    }

    @Test func appleCalendarWriteMetadata() throws {
        let manual = HardEvent(title: "组会", startTime: d(2026, 12, 3, 9), endTime: d(2026, 12, 3, 10))
        #expect(manual.externalEventID.isEmpty && manual.calendarID.isEmpty)
        #expect(!manual.isReadOnly && !manual.isRecurring && manual.canEdit)

        let writable = HardEvent(id: "ek-1-1", title: "上课", startTime: d(2026, 12, 3, 9), endTime: d(2026, 12, 3, 10),
                                 source: .systemCalendar, externalEventID: "ek-1", calendarID: "cal-A",
                                 isReadOnly: false, isRecurring: true)
        #expect(writable.canEdit && writable.isRecurring && writable.externalEventID == "ek-1" && writable.calendarID == "cal-A")

        let readOnly = HardEvent(id: "ek-2-1", title: "节假日", startTime: d(2026, 12, 3, 0), endTime: d(2026, 12, 3, 0),
                                 isAllDay: true, source: .systemCalendar, externalEventID: "ek-2", calendarID: "cal-H",
                                 isReadOnly: true)
        #expect(!readOnly.canEdit)
        // A manual event is always editable even if the flag were somehow set.
        var odd = manual
        odd.isReadOnly = true
        #expect(odd.canEdit)

        for e in [writable, readOnly] {
            let enc = try LabPersistenceStore.makeEncoder().encode(e)
            #expect(try LabPersistenceStore.makeDecoder().decode(HardEvent.self, from: enc) == e)
        }

        let legacy = #"{"id":"old","title":"旧日程","startTime":"2026-12-03T06:00:00Z","endTime":"2026-12-03T07:00:00Z","source":"systemCalendar"}"#
        let old = try LabPersistenceStore.makeDecoder().decode(HardEvent.self, from: Data(legacy.utf8))
        #expect(old.externalEventID.isEmpty && old.calendarID.isEmpty && !old.isReadOnly && !old.isRecurring && old.canEdit)

        let messy = #"{"id":"m","title":"脏数据","startTime":"2026-12-03T06:00:00Z","endTime":"2026-12-03T07:00:00Z","externalEventID":5,"calendarID":null,"isReadOnly":"yes","isRecurring":1,"isDetached":"no","occurrenceStartTime":"bad"}"#
        let m = try LabPersistenceStore.makeDecoder().decode(HardEvent.self, from: Data(messy.utf8))
        #expect(m.externalEventID.isEmpty && m.calendarID.isEmpty && !m.isReadOnly && !m.isDetached && m.occurrenceStartTime == nil)

        // Single writable system event can move calendars; recurring & detached cannot.
        let single = HardEvent(id: "ek-s", title: "单次", startTime: d(2026, 12, 3, 9), endTime: d(2026, 12, 3, 10),
                               source: .systemCalendar, externalEventID: "s1", calendarID: "cal-A")
        #expect(single.canMoveCalendar && !single.supportsFutureRecurrenceSpan)
        #expect(!writable.canMoveCalendar && writable.supportsFutureRecurrenceSpan)

        // Detached occurrence forces `isRecurring == true` and disables `.futureEvents` & calendar move.
        let detached = HardEvent(id: "ek-d", title: "改期组会", startTime: d(2026, 12, 3, 15), endTime: d(2026, 12, 3, 16),
                                 source: .systemCalendar, externalEventID: "rec-1", calendarID: "cal-A",
                                 isRecurring: false, isDetached: true, occurrenceStartTime: d(2026, 12, 3, 14))
        #expect(detached.isRecurring && detached.isDetached && detached.canEdit)
        #expect(!detached.canMoveCalendar && !detached.supportsFutureRecurrenceSpan)
        let detachedData = try LabPersistenceStore.makeEncoder().encode(detached)
        #expect(try LabPersistenceStore.makeDecoder().decode(HardEvent.self, from: detachedData) == detached)
    }
}

// MARK: - CalendarGapEngine

@Suite struct CalendarGapEngineTests {
    @Test func allDayRangeIndependentOfHiddenTimesAndDST() throws {
        // Hidden hour/minute components must never alter the inclusive day range (P1-2 regression).
        let rMidnight = try #require(CalendarGapEngine.validatedAllDayRange(
            start: d(2026, 12, 4, 0, 0), end: d(2026, 12, 5, 0, 0), calendar: cal))
        let rOneAM = try #require(CalendarGapEngine.validatedAllDayRange(
            start: d(2026, 12, 4, 9, 30), end: d(2026, 12, 5, 1, 0), calendar: cal))
        let rLateNight = try #require(CalendarGapEngine.validatedAllDayRange(
            start: d(2026, 12, 4, 23, 59), end: d(2026, 12, 5, 23, 59), calendar: cal))
        #expect(rMidnight == rOneAM && rOneAM == rLateNight)
        #expect(rMidnight.startDay == d(2026, 12, 4) && rMidnight.endDay == d(2026, 12, 5))

        // Inverted calendar days must be rejected even if times differ.
        #expect(CalendarGapEngine.validatedAllDayRange(
            start: d(2026, 12, 5, 0, 0), end: d(2026, 12, 4, 23, 59), calendar: cal) == nil)

        // EventKit bounds: inclusive startDay ... inclusive endDay (independent of hidden times).
        let ek2Day = CalendarGapEngine.eventKitAllDayBounds(for: rMidnight, calendar: cal)
        #expect(ek2Day.start == d(2026, 12, 4) && ek2Day.end == d(2026, 12, 5))
        // EventKit read-back for a 2-day event (Dec 4 00:00 ... Dec 5 23:59:59) round-trips losslessly.
        #expect(CalendarGapEngine.inclusiveAllDayRange(
            startTime: d(2026, 12, 4, 0, 0), endTime: d(2026, 12, 5, 23, 59, 59), calendar: cal) == rMidnight)
        // EventKit read-back for a 1-day event (Dec 4 00:00 ... Dec 4 23:59:59) or zero-length round-trips to 1 day.
        let oneDay = CalendarGapEngine.InclusiveDayRange(startDay: d(2026, 12, 4), endDay: d(2026, 12, 4))
        #expect(CalendarGapEngine.inclusiveAllDayRange(
            startTime: d(2026, 12, 4, 0, 0), endTime: d(2026, 12, 4, 23, 59, 59), calendar: cal) == oneDay)
        #expect(CalendarGapEngine.inclusiveAllDayRange(
            startTime: d(2026, 12, 4, 0, 0), endTime: d(2026, 12, 4, 0, 0), calendar: cal) == oneDay)

        // Local storage bounds: [startDay 00:00, (endDay + 1) 00:00), matching `events(on:)` cleanly.
        let local2Day = CalendarGapEngine.localAllDayStorageBounds(for: rMidnight, calendar: cal)
        #expect(local2Day.start == d(2026, 12, 4) && local2Day.end == d(2026, 12, 6))
        #expect(CalendarGapEngine.inclusiveAllDayRange(startTime: local2Day.start, endTime: local2Day.end, calendar: cal) == rMidnight)
        let storedEvent = HardEvent(id: "conf", title: "学术会议", startTime: local2Day.start, endTime: local2Day.end, isAllDay: true)
        #expect(CalendarGapEngine.events(on: d(2026, 12, 3, 12), from: [storedEvent], calendar: cal).isEmpty)
        #expect(CalendarGapEngine.events(on: d(2026, 12, 4, 12), from: [storedEvent], calendar: cal).count == 1)
        #expect(CalendarGapEngine.events(on: d(2026, 12, 5, 12), from: [storedEvent], calendar: cal).count == 1)
        #expect(CalendarGapEngine.events(on: d(2026, 12, 6, 12), from: [storedEvent], calendar: cal).isEmpty)

        // DST transitions (America/Los_Angeles: 2026-03-08 23h spring-forward & 2026-11-01 25h fall-back).
        var dstCal = Calendar(identifier: .gregorian)
        dstCal.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        func dstDate(_ y: Int, _ m: Int, _ day: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
            dstCal.date(from: DateComponents(year: y, month: m, day: day, hour: h, minute: min))!
        }
        for (m, startD, endD, nextD) in [(3, 7, 9, 10), (11, 1, 2, 3)] {
            let range = try #require(CalendarGapEngine.validatedAllDayRange(
                start: dstDate(2026, m, startD, 12), end: dstDate(2026, m, endD, 0), calendar: dstCal))
            let stored = CalendarGapEngine.localAllDayStorageBounds(for: range, calendar: dstCal)
            #expect(stored.start == dstDate(2026, m, startD, 0))
            #expect(stored.end == dstDate(2026, m, nextD, 0))
            #expect(CalendarGapEngine.inclusiveAllDayRange(startTime: stored.start, endTime: stored.end, calendar: dstCal) == range)
            let ek = CalendarGapEngine.eventKitAllDayBounds(for: range, calendar: dstCal)
            #expect(ek.start == dstDate(2026, m, startD, 0) && ek.end == dstDate(2026, m, endD, 0))
        }

        // Midnight-DST transition (America/Sao_Paulo 2018-11-04 jumps 00:00 -> 01:00).
        var brCal = Calendar(identifier: .gregorian)
        brCal.timeZone = try #require(TimeZone(identifier: "America/Sao_Paulo"))
        func brNoon(_ day: Int) -> Date {
            brCal.date(from: DateComponents(year: 2018, month: 11, day: day, hour: 12))!
        }
        // 1-day event on Nov 4 must appear ONLY on Nov 4 (not bleed into Nov 5) and round-trip to 1 day.
        let nov4Range = try #require(CalendarGapEngine.validatedAllDayRange(start: brNoon(4), end: brNoon(4), calendar: brCal))
        let nov4Stored = CalendarGapEngine.localAllDayStorageBounds(for: nov4Range, calendar: brCal)
        #expect(nov4Stored.start == brCal.startOfDay(for: brNoon(4)))
        #expect(nov4Stored.end == brCal.startOfDay(for: brNoon(5)))
        #expect(CalendarGapEngine.inclusiveAllDayRange(startTime: nov4Stored.start, endTime: nov4Stored.end, calendar: brCal) == nov4Range)
        let nov4Event = HardEvent(id: "br4", title: "当日全天", startTime: nov4Stored.start, endTime: nov4Stored.end, isAllDay: true)
        #expect(CalendarGapEngine.events(on: brNoon(3), from: [nov4Event], calendar: brCal).isEmpty)
        #expect(CalendarGapEngine.events(on: brNoon(4), from: [nov4Event], calendar: brCal).count == 1)
        #expect(CalendarGapEngine.events(on: brNoon(5), from: [nov4Event], calendar: brCal).isEmpty)

        // 1-day event on Nov 3 ends at Nov 4's startOfDay (01:00) and must round-trip strictly to Nov 3.
        let nov3Range = try #require(CalendarGapEngine.validatedAllDayRange(start: brNoon(3), end: brNoon(3), calendar: brCal))
        let nov3Stored = CalendarGapEngine.localAllDayStorageBounds(for: nov3Range, calendar: brCal)
        #expect(nov3Stored.end == brCal.startOfDay(for: brNoon(4)))
        #expect(CalendarGapEngine.inclusiveAllDayRange(startTime: nov3Stored.start, endTime: nov3Stored.end, calendar: brCal) == nov3Range)
        let nov3Event = HardEvent(id: "br3", title: "前日全天", startTime: nov3Stored.start, endTime: nov3Stored.end, isAllDay: true)
        #expect(CalendarGapEngine.events(on: brNoon(3), from: [nov3Event], calendar: brCal).count == 1)
        #expect(CalendarGapEngine.events(on: brNoon(4), from: [nov3Event], calendar: brCal).isEmpty)
    }

    @Test func recommendedMinutesBoundaries() {
        let m = { (min: Double) in CalendarGapEngine.recommendedFocusMinutes(forAvailableSeconds: min * 60) }
        #expect(m(120) == 45 && m(50) == 45 && m(49.99) == 30 && m(35) == 30 && m(34.99) == 25)
        #expect(m(28) == 25 && m(27.99) == 15 && m(18) == 15 && m(17.99) == nil && m(0) == nil && m(-5) == nil)
        #expect(CalendarGapEngine.recommendedFocusMinutes(forAvailableSeconds: .infinity) == nil)
        #expect(CalendarGapEngine.recommendedFocusMinutes(forAvailableSeconds: .nan) == nil)
    }

    @Test func eventsOnDayFilteringAndOrdering() {
        let day = d(2026, 12, 3, 12)
        let events = [
            ev("late", d(2026, 12, 3, 16), d(2026, 12, 3, 17)),
            ev("early", d(2026, 12, 3, 9), d(2026, 12, 3, 10)),
            ev("early-b", d(2026, 12, 3, 9), d(2026, 12, 3, 9, 30)),
            ev("allZ", d(2026, 12, 3), d(2026, 12, 4), title: "Z 学术周", allDay: true),
            ev("allA", d(2026, 12, 2), d(2026, 12, 5), title: "A 出差", allDay: true),
            ev("overnight", d(2026, 12, 2, 22), d(2026, 12, 3, 1)),
            ev("yesterday", d(2026, 12, 2, 9), d(2026, 12, 2, 10)),
            ev("endsAtMidnight", d(2026, 12, 2, 23), d(2026, 12, 3)),
            ev("tomorrow", d(2026, 12, 4), d(2026, 12, 4, 1)),
            ev("pointToday", d(2026, 12, 3), d(2026, 12, 3)),
            ev("pointTomorrow", d(2026, 12, 4), d(2026, 12, 4)),
        ]
        let ids = CalendarGapEngine.events(on: day, from: events, calendar: cal).map(\.id)
        #expect(ids == ["allA", "allZ", "overnight", "pointToday", "early-b", "early", "late"])
        #expect(CalendarGapEngine.events(on: d(2026, 12, 6), from: events, calendar: cal).isEmpty)
    }

    @Test func nextInsightPrefersOngoingAndIgnoresAllDay() throws {
        let now = d(2026, 12, 3, 10)
        let events = [
            ev("allday", d(2026, 12, 3), d(2026, 12, 4), allDay: true),
            ev("longOngoing", d(2026, 12, 3, 9), d(2026, 12, 3, 12)),
            ev("shortOngoing", d(2026, 12, 3, 9, 30), d(2026, 12, 3, 10, 30)),
            ev("upcoming", d(2026, 12, 3, 10, 20), d(2026, 12, 3, 11)),
        ]
        let insight = try #require(CalendarGapEngine.nextInsight(from: events, now: now, calendar: cal))
        #expect(insight.event.id == "shortOngoing" && insight.isOngoing)
        #expect(insight.secondsUntilStart == 0 && insight.suggestedFocusMinutes == nil)

        let onlyAllDay = [events[0], ev("past", d(2026, 12, 3, 8), d(2026, 12, 3, 9)), ev("tomorrow", d(2026, 12, 4, 9), d(2026, 12, 4, 10))]
        #expect(CalendarGapEngine.nextInsight(from: onlyAllDay, now: now, calendar: cal) == nil)
        #expect(CalendarGapEngine.nextInsight(from: [], now: now, calendar: cal) == nil)
    }

    @Test func nextInsightSuggestedMinutesBoundaries() throws {
        let now = d(2026, 12, 3, 13)
        let cases: [(Int, Int?)] = [(50, 45), (49, 30), (35, 30), (28, 25), (18, 15), (17, nil)]
        for (minutes, expected) in cases {
            let start = now.addingTimeInterval(TimeInterval(minutes * 60))
            let events = [
                ev("later", start.addingTimeInterval(3600), start.addingTimeInterval(7200)),
                ev("next", start, start.addingTimeInterval(1800)),
                ev("allday", d(2026, 12, 3), d(2026, 12, 4), allDay: true),
            ]
            let insight = try #require(CalendarGapEngine.nextInsight(from: events, now: now, calendar: cal))
            #expect(insight.event.id == "next" && !insight.isOngoing)
            #expect(insight.secondsUntilStart == TimeInterval(minutes * 60))
            #expect(insight.suggestedFocusMinutes == expected, "\(minutes)m")
        }
    }

    @Test func freeGapsMergeOverlapsAndFilterShortGaps() {
        let now = d(2026, 12, 3, 13)
        let events = [
            ev("a", d(2026, 12, 3, 13, 30), d(2026, 12, 3, 14, 30)),
            ev("b", d(2026, 12, 3, 14), d(2026, 12, 3, 15)),          // overlaps a
            ev("c", d(2026, 12, 3, 15, 10), d(2026, 12, 3, 16)),      // 10m gap → dropped
            ev("ongoing", d(2026, 12, 3, 12), d(2026, 12, 3, 13, 5)), // clamps cursor to 13:05
            ev("allday", d(2026, 12, 3), d(2026, 12, 4), allDay: true),
            ev("past", d(2026, 12, 3, 9), d(2026, 12, 3, 10)),
        ]
        let gaps = CalendarGapEngine.remainingFreeGaps(from: events, now: now, calendar: cal)
        #expect(gaps.count == 2)
        #expect(gaps[0].start == d(2026, 12, 3, 13, 5) && gaps[0].end == d(2026, 12, 3, 13, 30))
        #expect(gaps[0].durationSeconds == 25 * 60 && gaps[0].recommendedMinutes == 15)
        #expect(gaps[1].start == d(2026, 12, 3, 16) && gaps[1].end == d(2026, 12, 4))
        #expect(gaps[1].recommendedMinutes == 45)
        #expect(Set(gaps.map(\.id)).count == 2)

        let lowMin = CalendarGapEngine.remainingFreeGaps(from: events, now: now, minimumGapMinutes: 5, calendar: cal)
        #expect(lowMin.count == 3 && lowMin[1].durationSeconds == 600 && lowMin[1].recommendedMinutes == 15)
    }

    @Test func freeGapsRespectShutdownHorizon() {
        let now = d(2026, 12, 3, 20)
        let events = [ev("x", d(2026, 12, 3, 21), d(2026, 12, 3, 22)), ev("y", d(2026, 12, 3, 23), d(2026, 12, 3, 23, 30))]
        let gaps = CalendarGapEngine.remainingFreeGaps(from: events, now: now, shutdownHour: 22, shutdownMinute: 30, calendar: cal)
        #expect(gaps.map(\.start) == [d(2026, 12, 3, 20), d(2026, 12, 3, 22)])
        #expect(gaps.map(\.end) == [d(2026, 12, 3, 21), d(2026, 12, 3, 22, 30)])
        #expect(gaps.map(\.recommendedMinutes) == [45, 25])

        // Shutdown time already passed → horizon falls back to midnight.
        let late = CalendarGapEngine.remainingFreeGaps(from: [], now: d(2026, 12, 3, 23), shutdownHour: 22, shutdownMinute: 30, calendar: cal)
        #expect(late.count == 1 && late[0].end == d(2026, 12, 4) && late[0].recommendedMinutes == 45)

        // Fully booked until horizon.
        let booked = CalendarGapEngine.remainingFreeGaps(from: [ev("z", d(2026, 12, 3, 19), d(2026, 12, 4, 2))], now: now, calendar: cal)
        #expect(booked.isEmpty)
    }

    @Test func shutdownDueAndNextDayKey() {
        let due = { (now: Date, enabled: Bool, done: String?) in
            CalendarGapEngine.isShutdownDue(now: now, enabled: enabled, hour: 22, minute: 30, completedDateKey: done, calendar: cal)
        }
        #expect(!due(d(2026, 12, 3, 22, 29, 59), true, nil))
        #expect(due(d(2026, 12, 3, 22, 30), true, nil))
        #expect(due(d(2026, 12, 3, 23, 50), true, nil))
        #expect(!due(d(2026, 12, 3, 23), false, nil))
        #expect(!due(d(2026, 12, 3, 23), true, "2026-12-03"))
        #expect(due(d(2026, 12, 3, 23), true, "2026-12-02"))
        #expect(!due(d(2026, 12, 4, 0, 10), true, "2026-12-03"))

        #expect(CalendarGapEngine.nextCalendarDayKey(after: d(2026, 12, 3, 23, 59), calendar: cal) == "2026-12-04")
        #expect(CalendarGapEngine.nextCalendarDayKey(after: d(2026, 12, 31, 8), calendar: cal) == "2027-01-01")
        #expect(CalendarGapEngine.nextCalendarDayKey(after: d(2028, 2, 28), calendar: cal) == "2028-02-29")
    }
}

// MARK: - Settings & persistence

@Suite struct CalendarSettingsAndPersistenceTests {
    @Test func settingsDefaultsClampingAndLegacyDecode() throws {
        let s = LabSettings()
        #expect(!s.calendarIntegrationEnabled && s.selectedCalendarIDs.isEmpty && s.singleTaskWallModeEnabled)
        #expect(!s.shutdownEnabled && s.shutdownHour == 22 && s.shutdownMinute == 30)

        var c = LabSettings(selectedCalendarIDs: [" a ", "b", "a", "", "  "], shutdownHour: 99, shutdownMinute: -4)
        #expect(c.selectedCalendarIDs == ["a", "b"] && c.shutdownHour == 23 && c.shutdownMinute == 0)
        c.shutdownHour = -1
        c.shutdownMinute = 75
        c.selectedCalendarIDs = ["x", " x", "y"]
        #expect(c.shutdownHour == 0 && c.shutdownMinute == 59 && c.selectedCalendarIDs == ["x", "y"])

        let legacy = #"{"appearanceMode":"dark","dailyTargetHours":5,"maxSessionHours":6}"#
        let decoded = try JSONDecoder().decode(LabSettings.self, from: Data(legacy.utf8))
        #expect(decoded.appearanceMode == .dark && decoded.maxSessionHours == 6)
        #expect(!decoded.calendarIntegrationEnabled && decoded.singleTaskWallModeEnabled && decoded.shutdownHour == 22)

        let messy = #"{"calendarIntegrationEnabled":"yes","selectedCalendarIDs":["k"," k ","j"],"shutdownHour":30,"shutdownMinute":"x","shutdownEnabled":true,"singleTaskWallModeEnabled":false}"#
        let m = try JSONDecoder().decode(LabSettings.self, from: Data(messy.utf8))
        #expect(!m.calendarIntegrationEnabled && m.selectedCalendarIDs == ["k", "j"])
        #expect(m.shutdownHour == 23 && m.shutdownMinute == 30 && m.shutdownEnabled && !m.singleTaskWallModeEnabled)

        let full = LabSettings(calendarIntegrationEnabled: true, selectedCalendarIDs: ["cal-1"], singleTaskWallModeEnabled: false,
                               shutdownEnabled: true, shutdownHour: 21, shutdownMinute: 45)
        #expect(try JSONDecoder().decode(LabSettings.self, from: JSONEncoder().encode(full)) == full)
    }

    @Test func defaultWriteCalendarIDTrimEncodeAndLegacyDecode() throws {
        #expect(LabSettings().defaultWriteCalendarID.isEmpty)
        var s = LabSettings(defaultWriteCalendarID: "  cal-W \n")
        #expect(s.defaultWriteCalendarID == "cal-W")
        s.defaultWriteCalendarID = " cal-X "
        #expect(s.defaultWriteCalendarID == "cal-X")
        s.defaultWriteCalendarID = "   "
        #expect(s.defaultWriteCalendarID.isEmpty)

        let full = LabSettings(defaultWriteCalendarID: "cal-Y")
        let data = try JSONEncoder().encode(full)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect(object?["defaultWriteCalendarID"] as? String == "cal-Y")
        #expect(try JSONDecoder().decode(LabSettings.self, from: data) == full)

        let legacy = #"{"calendarIntegrationEnabled":true,"selectedCalendarIDs":["a"]}"#
        #expect(try JSONDecoder().decode(LabSettings.self, from: Data(legacy.utf8)).defaultWriteCalendarID.isEmpty)
        let messy = #"{"defaultWriteCalendarID":42}"#
        #expect(try JSONDecoder().decode(LabSettings.self, from: Data(messy.utf8)).defaultWriteCalendarID.isEmpty)
        let padded = #"{"defaultWriteCalendarID":"  cal-Z  "}"#
        #expect(try JSONDecoder().decode(LabSettings.self, from: Data(padded.utf8)).defaultWriteCalendarID == "cal-Z")
    }

    @Test func storeRoundTripAndLegacyFile() throws {
        let store = tempStore()
        let events = [ev("b", d(2026, 12, 3, 15), d(2026, 12, 3, 16)), ev("a", d(2026, 12, 3, 9), d(2026, 12, 3, 10))]
        try store.save(LabStoreData(manualEvents: events))
        let loaded = try store.load()
        #expect(loaded.manualEvents.map(\.id) == ["a", "b"])
        #expect(loaded.manualEvents[0] == events[1])

        let legacy = try store.decodeImportedJSON(Data(#"{"schemaVersion":1,"sessions":[]}"#.utf8))
        #expect(legacy.manualEvents.isEmpty)
        #expect(try JSONDecoder().decode(LabStoreData.self, from: Data("{}".utf8)).manualEvents.isEmpty)
    }

    @Test func importSkipsMalformedEventsAndRejectsBadTopLevel() throws {
        let store = tempStore()
        for bad in [#"{"manualEvents":"bad"}"#, #"{"manualEvents":{"id":"a"}}"#, #"{"manualEvents":42}"#] {
            #expect(throws: LabStoreError.self) { _ = try store.decodeImportedJSON(Data(bad.utf8)) }
        }
        let mixed = Data("""
        {
          "schemaVersion": 1,
          "manualEvents": [
            {"id":"ok","title":"组会","startTime":"2026-12-03T06:00:00Z","endTime":"2026-12-03T07:00:00Z"},
            {"id":"ok","title":"组会（改）","startTime":"2026-12-03T06:00:00Z","endTime":"2026-12-03T07:30:00Z"},
            {"id":"sys","title":"系统","startTime":"2026-12-03T01:00:00Z","endTime":"2026-12-03T02:00:00Z","source":"systemCalendar"},
            {"title":"无ID","startTime":"2026-12-03T06:00:00Z","endTime":"2026-12-03T07:00:00Z"},
            "garbage"
          ]
        }
        """.utf8)
        let report = try store.decodeImportedJSONWithReport(mixed)
        #expect(report.skippedEntries == 2)
        #expect(report.data.manualEvents.count == 1)
        #expect(report.data.manualEvents[0].title == "组会（改）")
    }

    @Test func mergeManualEvents() {
        let store = tempStore()
        let existing = LabStoreData(manualEvents: [
            ev("keep", d(2026, 12, 3, 16), d(2026, 12, 3, 17)),
            ev("shared", d(2026, 12, 3, 9), d(2026, 12, 3, 10), title: "旧"),
        ])
        let imported = LabStoreData(manualEvents: [
            ev("shared", d(2026, 12, 3, 11), d(2026, 12, 3, 12), title: "新"),
            ev("new", d(2026, 12, 3, 8), d(2026, 12, 3, 8, 30)),
            ev("sys", d(2026, 12, 3, 7), d(2026, 12, 3, 8), source: .systemCalendar),
        ])
        let merged = store.merge(imported: imported, into: existing).manualEvents
        #expect(merged.map(\.id) == ["new", "shared", "keep"])
        #expect(merged[1].title == "新")
        #expect(merged.allSatisfy { $0.source == .manual })
    }

    @Test func newQuotesPresent() {
        let ids = Set(QuoteLibrary.allQuotes.map(\.id))
        for id in ["lf-attention", "lf-four-walls", "lf-shutdown"] { #expect(ids.contains(id)) }
    }
}

// MARK: - Upcoming days

@Suite struct UpcomingDaysTests {
    @Test func nonEmptyDaysInOrderWithinCount() {
        let today = d(2026, 12, 4, 15)
        let events = [
            ev("today", d(2026, 12, 4, 9), d(2026, 12, 4, 10)),
            ev("d1-late", d(2026, 12, 5, 16), d(2026, 12, 5, 17)),
            ev("d1-early", d(2026, 12, 5, 8), d(2026, 12, 5, 9)),
            ev("d3", d(2026, 12, 7, 10), d(2026, 12, 7, 11), source: .icsSubscription),
            ev("trip", d(2026, 12, 8), d(2026, 12, 10), allDay: true),
            ev("d7", d(2026, 12, 11, 9), d(2026, 12, 11, 10)),
            ev("d8", d(2026, 12, 12, 9), d(2026, 12, 12, 10)),
        ]
        let days = CalendarGapEngine.upcomingDays(after: today, from: events, calendar: cal)
        #expect(days.map(\.id) == ["2026-12-05", "2026-12-07", "2026-12-08", "2026-12-09", "2026-12-11"])
        #expect(days.map(\.date) == [d(2026, 12, 5), d(2026, 12, 7), d(2026, 12, 8), d(2026, 12, 9), d(2026, 12, 11)])
        #expect(days[0].events.map(\.id) == ["d1-early", "d1-late"])
        #expect(days[2].events.map(\.id) == ["trip"] && days[3].events.map(\.id) == ["trip"])
        #expect(!days.contains { $0.events.contains { $0.id == "today" || $0.id == "d8" } })

        #expect(CalendarGapEngine.upcomingDays(after: today, count: 1, from: events, calendar: cal).map(\.id) == ["2026-12-05"])
        #expect(CalendarGapEngine.upcomingDays(after: today, count: 0, from: events, calendar: cal).isEmpty)
        #expect(CalendarGapEngine.upcomingDays(after: today, count: -3, from: events, calendar: cal).isEmpty)
        #expect(CalendarGapEngine.upcomingDays(after: today, from: [], calendar: cal).isEmpty)
    }

    @Test func eventSpanningIntoTomorrowAppears() {
        let overnight = ev("night", d(2026, 12, 4, 22), d(2026, 12, 5, 2))
        let days = CalendarGapEngine.upcomingDays(after: d(2026, 12, 4), count: 3, from: [overnight], calendar: cal)
        #expect(days.map(\.id) == ["2026-12-05"])
    }
}
