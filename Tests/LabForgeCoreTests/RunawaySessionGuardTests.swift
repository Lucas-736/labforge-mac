import Foundation
import Testing
@testable import LabForgeCore

private func evaluate(
    _ s: LabSession, now: Date, lastActiveAt: Date? = nil, awayStart: Date? = nil,
    awayReason: RunawaySessionGuard.RecoveryReason? = nil, idle: TimeInterval = 0,
    threshold: Int = 30, maxHours: Int = 8, autoStop: Bool = true, dismissed: Bool = false
) -> RunawaySessionGuard.Action {
    RunawaySessionGuard.evaluate(activeSession: s, now: now, lastActiveAt: lastActiveAt, awayStart: awayStart,
                                 awayReason: awayReason, idleSeconds: idle, thresholdMinutes: threshold,
                                 maxSessionHours: maxHours, autoStopUnattendedEnabled: autoStop,
                                 dismissedOvernightOrCap: dismissed, calendar: cal)
}

private func countdown(_ start: Date, minutes: Int) -> LabSession {
    LabSession(startTime: start, plannedFocusMinutes: minutes,
               plannedCountdownEnd: start.addingTimeInterval(TimeInterval(minutes) * 60))
}

@Suite struct RunawaySessionGuardTests {

    // MARK: Countdown unattended

    @Test func countdownWithinGraceDoesNothing() {
        let s = countdown(d(2026, 12, 3, 10), minutes: 25)
        #expect(evaluate(s, now: d(2026, 12, 3, 10, 35), idle: 20 * 60) == .none)
    }

    @Test func countdownPastGraceWhileAwayClosesAtPlannedEnd() {
        let s = countdown(d(2026, 12, 3, 10), minutes: 25)
        let action = evaluate(s, now: d(2026, 12, 3, 10, 45), idle: 30 * 60)
        #expect(action == .autoClose(endTime: d(2026, 12, 3, 10, 25), reason: .countdownUnattended))
    }

    @Test func countdownKeepsRealOvertimeBeforeLeaving() {
        // Worked until 10:35, then left; checked at 11:00.
        let s = countdown(d(2026, 12, 3, 10), minutes: 25)
        let action = evaluate(s, now: d(2026, 12, 3, 11), idle: 25 * 60)
        #expect(action == .autoClose(endTime: d(2026, 12, 3, 10, 35), reason: .countdownUnattended))
    }

    @Test func countdownPastGraceButUserPresentDoesNotClose() {
        let s = countdown(d(2026, 12, 3, 10), minutes: 25)
        let now = d(2026, 12, 3, 10, 50)
        #expect(evaluate(s, now: now, lastActiveAt: now.addingTimeInterval(-20), idle: 5) == .none)
    }

    @Test func countdownPastGraceWithStaleLastActiveButLiveInputDoesNotClose() {
        // User has live keyboard/mouse input 2s ago; a stale lastActiveAt must not auto-close them.
        let s = countdown(d(2026, 12, 3, 10), minutes: 25)
        let now = d(2026, 12, 3, 10, 50)
        #expect(evaluate(s, now: now, lastActiveAt: now.addingTimeInterval(-30 * 60), idle: 2) == .none)
    }

    @Test func countdownKeepsFresherOvertimeWhenOldLastActiveExists() {
        // Stale lastActiveAt at 10:15, but HID shows real work until 10:35 before walking away.
        let s = countdown(d(2026, 12, 3, 10), minutes: 25)
        let action = evaluate(s, now: d(2026, 12, 3, 11), lastActiveAt: d(2026, 12, 3, 10, 15), idle: 25 * 60)
        #expect(action == .autoClose(endTime: d(2026, 12, 3, 10, 35), reason: .countdownUnattended))
    }

    @Test func countdownAfterSleepClosesAtPlannedEnd() {
        let s = countdown(d(2026, 12, 3, 10), minutes: 25)
        let action = evaluate(s, now: d(2026, 12, 3, 12), awayStart: d(2026, 12, 3, 10, 10), awayReason: .sleep, idle: 0)
        #expect(action == .autoClose(endTime: d(2026, 12, 3, 10, 25), reason: .countdownUnattended))
    }

    @Test func countdownAutoStopDisabledFallsBackToSleepPrompt() {
        let s = countdown(d(2026, 12, 3, 10), minutes: 25)
        let away = d(2026, 12, 3, 10, 10)
        let action = evaluate(s, now: d(2026, 12, 3, 12), awayStart: away, awayReason: .sleep, autoStop: false)
        #expect(action == .promptRecovery(awayStart: away, awaySeconds: 110 * 60, reason: .sleep))
    }

    @Test func continuedCountdownIsNotAutoClosed() {
        // "顺手继续" clears plannedCountdownEnd.
        var s = countdown(d(2026, 12, 3, 10), minutes: 25)
        s.plannedCountdownEnd = nil
        #expect(evaluate(s, now: d(2026, 12, 3, 11), lastActiveAt: d(2026, 12, 3, 10, 59), idle: 10, threshold: 0) == .none)
    }

    // MARK: Overnight

    @Test func overnightUnattendedClosesAtLastActivity() {
        let s = session(d(2026, 12, 2, 20), nil)
        let action = evaluate(s, now: d(2026, 12, 3, 9), lastActiveAt: d(2026, 12, 2, 23, 10), idle: 3)
        #expect(action == .autoClose(endTime: d(2026, 12, 2, 23, 10), reason: .overnightUnattended))
    }

    @Test func overnightUnattendedPrefersEarliestDeparture() {
        // Last input 23:00; the Mac only fell asleep at 00:30 on its own.
        let s = session(d(2026, 12, 2, 20), nil)
        let action = evaluate(s, now: d(2026, 12, 3, 9), lastActiveAt: d(2026, 12, 2, 23),
                              awayStart: d(2026, 12, 3, 0, 30), awayReason: .sleep)
        #expect(action == .autoClose(endTime: d(2026, 12, 2, 23), reason: .overnightUnattended))
    }

    @Test func overnightUnattendedWithoutDepartureUsesEndOfStartDay() {
        // Only the HID idle says "away", but it began before the session start (invalid candidate).
        let s = session(d(2026, 12, 2, 23), nil)
        let now = d(2026, 12, 3, 8)
        let action = evaluate(s, now: now, idle: 12 * 3600, maxHours: 0)
        #expect(action == .autoClose(endTime: d(2026, 12, 3, 0, 0, 0), reason: .overnightUnattended))
    }

    @Test func overnightStartedSubsecondBeforeMidnightYieldsValidSuggestedEnd() {
        let start = d(2026, 12, 2, 23, 59, 59).addingTimeInterval(0.5)
        let s = session(start, nil)
        let now = d(2026, 12, 3, 0, 10)
        let action = evaluate(s, now: now, lastActiveAt: now.addingTimeInterval(-5), idle: 1)
        guard case let .promptRecovery(suggested, _, reason) = action else {
            Issue.record("expected promptRecovery, got \(action)")
            return
        }
        #expect(reason == .overnightActive)
        #expect(suggested > start && suggested <= now)
    }

    @Test func overnightNightOwlIsPromptedNotClosed() {
        let s = session(d(2026, 12, 2, 22), nil)
        let now = d(2026, 12, 3, 0, 30)
        let action = evaluate(s, now: now, lastActiveAt: now.addingTimeInterval(-10), idle: 2)
        #expect(action == .promptRecovery(awayStart: d(2026, 12, 3, 0, 0, 0), awaySeconds: 30 * 60,
                                          reason: .overnightActive))
    }

    @Test func overnightDismissedDoesNotNag() {
        let s = session(d(2026, 12, 2, 22), nil)
        let now = d(2026, 12, 3, 0, 30)
        #expect(evaluate(s, now: now, lastActiveAt: now.addingTimeInterval(-10), idle: 2, dismissed: true) == .none)
    }

    @Test func overnightUnattendedWithAutoStopOffPromptsWithDeparture() {
        let s = session(d(2026, 12, 2, 20), nil)
        let left = d(2026, 12, 2, 23, 10)
        let now = d(2026, 12, 3, 9)
        let action = evaluate(s, now: now, lastActiveAt: left, autoStop: false)
        #expect(action == .promptRecovery(awayStart: left, awaySeconds: now.timeIntervalSince(left), reason: .overnightActive))
    }

    // MARK: Max duration

    @Test func capUnattendedClosesAtDeparture() {
        let s = session(d(2026, 12, 3, 8), nil)
        let action = evaluate(s, now: d(2026, 12, 3, 17), lastActiveAt: d(2026, 12, 3, 12), idle: 5 * 3600)
        #expect(action == .autoClose(endTime: d(2026, 12, 3, 12), reason: .maxDurationExceeded))
    }

    @Test func capUnattendedPreservesRealWorkPastCap() {
        // Worked past 16:00 cap until 17:20, then walked away; at 18:00 auto-close must keep 17:20, not truncate to 16:00.
        let s = session(d(2026, 12, 3, 8), nil)
        let action = evaluate(s, now: d(2026, 12, 3, 18), lastActiveAt: d(2026, 12, 3, 17, 20),
                              idle: 40 * 60, maxHours: 8, dismissed: true)
        #expect(action == .autoClose(endTime: d(2026, 12, 3, 17, 20), reason: .maxDurationExceeded))
    }

    @Test func capUnattendedWithoutDepartureFallsBackToCapEnd() {
        let s = session(d(2026, 12, 3, 8), nil)
        // Idle started before session start → no valid departure inside session → fall back to capEnd (16:00).
        let action = evaluate(s, now: d(2026, 12, 3, 18), idle: 12 * 3600, maxHours: 8)
        #expect(action == .autoClose(endTime: d(2026, 12, 3, 16), reason: .maxDurationExceeded))
    }

    @Test func capActivePromptsAtCapEnd() {
        let s = session(d(2026, 12, 3, 8), nil)
        let now = d(2026, 12, 3, 16, 5)
        let action = evaluate(s, now: now, lastActiveAt: now.addingTimeInterval(-5), idle: 1)
        #expect(action == .promptRecovery(awayStart: d(2026, 12, 3, 16), awaySeconds: 5 * 60, reason: .maxDurationActive))
        #expect(evaluate(s, now: now, lastActiveAt: now.addingTimeInterval(-5), idle: 1, dismissed: true) == .none)
    }

    @Test func capDisabledAndUnderCapDoNothing() {
        let s = session(d(2026, 12, 3, 8), nil)
        #expect(evaluate(s, now: d(2026, 12, 3, 20), idle: 1, maxHours: 0) == .none)
        #expect(evaluate(s, now: d(2026, 12, 3, 15), idle: 1, maxHours: 8) == .none)
    }

    // MARK: Same-day sleep / screen / idle

    @Test func sameDaySleepPromptsWithReason() {
        let s = session(d(2026, 12, 3, 9), nil)
        let away = d(2026, 12, 3, 10)
        #expect(evaluate(s, now: d(2026, 12, 3, 10, 45), awayStart: away, awayReason: .screenSleep)
                == .promptRecovery(awayStart: away, awaySeconds: 45 * 60, reason: .screenSleep))
        #expect(evaluate(s, now: d(2026, 12, 3, 10, 20), awayStart: away, awayReason: .sleep) == .none)
    }

    @Test func sameDayIdlePrompts() {
        let s = session(d(2026, 12, 3, 9), nil)
        let now = d(2026, 12, 3, 11)
        #expect(evaluate(s, now: now, idle: 40 * 60)
                == .promptRecovery(awayStart: d(2026, 12, 3, 10, 20), awaySeconds: 40 * 60, reason: .idle))
    }

    @Test func idleThatStartedBeforeSessionIsIgnored() {
        let s = session(d(2026, 12, 3, 10, 50), nil)
        #expect(evaluate(s, now: d(2026, 12, 3, 11), idle: 40 * 60) == .none)
    }

    @Test func promptDisabledStillGuardsOvernight() {
        let s = session(d(2026, 12, 2, 20), nil)
        let action = evaluate(s, now: d(2026, 12, 3, 9), lastActiveAt: d(2026, 12, 2, 21), threshold: 0)
        #expect(action == .autoClose(endTime: d(2026, 12, 2, 21), reason: .overnightUnattended))
        #expect(evaluate(session(d(2026, 12, 3, 9), nil), now: d(2026, 12, 3, 11), idle: 3 * 3600, threshold: 0) == .none)
    }

    // MARK: Robustness

    @Test func nonFiniteAndNegativeIdleAreIgnored() {
        let s = session(d(2026, 12, 3, 9), nil)
        #expect(evaluate(s, now: d(2026, 12, 3, 11), idle: .infinity) == .none)
        #expect(evaluate(s, now: d(2026, 12, 3, 11), idle: .nan) == .none)
        #expect(evaluate(s, now: d(2026, 12, 3, 11), idle: -500) == .none)
    }

    @Test func endTimesAreAlwaysWithinSession() {
        let start = d(2026, 12, 2, 23, 59, 50)
        let s = session(start, nil)
        let now = d(2026, 12, 3, 6)
        // Future / pre-start observations must never yield an end outside (start, now].
        let action = evaluate(s, now: now, lastActiveAt: d(2026, 12, 4), awayStart: d(2026, 12, 1), idle: 8 * 3600)
        guard case let .autoClose(end, reason) = action else {
            Issue.record("expected autoClose, got \(action)")
            return
        }
        #expect(reason == .overnightUnattended)
        #expect(end > start && end <= now)
    }

    @Test func endedOrFutureSessionsAreIgnored() {
        #expect(evaluate(session(d(2026, 12, 2, 8), d(2026, 12, 2, 9)), now: d(2026, 12, 3, 9), idle: 9999) == .none)
        #expect(evaluate(session(d(2026, 12, 3, 12), nil), now: d(2026, 12, 3, 9), idle: 9999) == .none)
    }

    // MARK: Settings compatibility

    @Test func settingsDefaultsAndLegacyDecoding() throws {
        let legacy = Data(#"{"appearanceMode":"dark","dailyTargetHours":5}"#.utf8)
        let decoded = try JSONDecoder().decode(LabSettings.self, from: legacy)
        #expect(decoded.autoStopUnattendedEnabled == true)
        #expect(decoded.maxSessionHours == 8)
        #expect(decoded.appearanceMode == .dark)
    }

    @Test func settingsRoundTripAndClamp() throws {
        var settings = LabSettings(autoStopUnattendedEnabled: false, maxSessionHours: 99)
        #expect(settings.maxSessionHours == 24)
        settings.maxSessionHours = -3
        #expect(settings.maxSessionHours == 0)
        settings.maxSessionHours = 6
        let data = try JSONEncoder().encode(settings)
        let back = try JSONDecoder().decode(LabSettings.self, from: data)
        #expect(back == settings)
        let bad = Data(#"{"maxSessionHours":"x","autoStopUnattendedEnabled":3}"#.utf8)
        let fallback = try JSONDecoder().decode(LabSettings.self, from: bad)
        #expect(fallback.maxSessionHours == 8 && fallback.autoStopUnattendedEnabled)
    }
}
