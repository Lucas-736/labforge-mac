import Foundation

/// Pure decision engine for forgotten / unattended running sessions ("防忘关计时保护").
///
/// Given the running session and a few observations (last known activity, sleep / screen-sleep
/// start, current HID idle time), it decides whether to leave the timer alone, quietly close it at
/// the best departure estimate, or ask the user. Deterministic and side-effect free.
public enum RunawaySessionGuard: Sendable {
    /// How long after a countdown ends with nobody around before it is closed automatically.
    public static let countdownGraceSeconds: TimeInterval = 15 * 60
    /// Idle threshold used for "unattended" when the sleep / idle prompt is turned off.
    public static let fallbackIdleThresholdSeconds: TimeInterval = 30 * 60

    public enum AutoCloseReason: String, Codable, Sendable, Equatable {
        case countdownUnattended
        case overnightUnattended
        case maxDurationExceeded
    }

    public enum RecoveryReason: String, Codable, Sendable, Equatable {
        case sleep
        case screenSleep
        case idle
        case overnightActive
        case maxDurationActive
    }

    public enum Action: Sendable, Equatable {
        case none
        case autoClose(endTime: Date, reason: AutoCloseReason)
        case promptRecovery(awayStart: Date, awaySeconds: TimeInterval, reason: RecoveryReason)
    }

    /// - Parameters:
    ///   - lastActiveAt: last known keyboard / mouse activity during this session (persisted across restarts).
    ///   - awayStart: when the Mac (or its screens) went to sleep, if that is known.
    ///   - idleSeconds: current system-wide HID idle time.
    ///   - thresholdMinutes: sleep / idle prompt threshold (`0` = prompt disabled).
    ///   - maxSessionHours: continuous session cap (`0` = disabled).
    ///   - dismissedOvernightOrCap: the user already chose to keep this session's overnight / cap time today.
    public static func evaluate(
        activeSession: LabSession,
        now: Date,
        lastActiveAt: Date?,
        awayStart: Date?,
        awayReason: RecoveryReason?,
        idleSeconds: TimeInterval,
        thresholdMinutes: Int,
        maxSessionHours: Int,
        autoStopUnattendedEnabled: Bool,
        dismissedOvernightOrCap: Bool = false,
        calendar: Calendar = .current
    ) -> Action {
        let start = activeSession.startTime
        guard activeSession.isActive, now > start else { return .none }
        let idle = idleSeconds.isFinite ? max(0, idleSeconds) : 0
        let thresholdSec: TimeInterval = thresholdMinutes > 0 ? TimeInterval(thresholdMinutes) * 60 : 0

        /// Clamps a proposed end into `(start, now]`.
        func clampEnd(_ proposed: Date) -> Date {
            if proposed > start && proposed <= now { return proposed }
            if proposed > now { return now }
            return max(start, now)
        }

        /// Whether the user is genuinely unattended for at least `threshold`:
        /// - currently idle for `>= threshold`, OR
        /// - just woke from a sleep / screen-sleep of `>= threshold`, OR
        /// - `allowStaleLastActive` is true (e.g. cross-midnight cold launch) and `lastActiveAt`
        ///   is at least `threshold` old.
        /// A stale `lastActiveAt` alone never overrides live keyboard/mouse presence (`idle < threshold`)
        /// during same-day active work.
        func isUnattended(threshold: TimeInterval, allowStaleLastActive: Bool) -> Bool {
            let sleeping = awayStart.map { now.timeIntervalSince($0) >= threshold } ?? false
            let currentlyIdle = idle >= threshold
            let staleLastActive = allowStaleLastActive && (lastActiveAt.map { now.timeIntervalSince($0) >= threshold } ?? false)
            return sleeping || currentlyIdle || staleLastActive
        }

        /// Best departure estimate strictly inside `(start, now)`:
        /// - prefers the *freshest* human activity timestamp (`lastActiveAt` vs `now - idle` when idle),
        /// - caps by machine sleep (`awayStart`) only if no human activity occurred after sleep started.
        func departure(threshold: TimeInterval, allowStaleLastActive: Bool) -> Date? {
            var humanCandidates: [Date] = []
            if idle >= threshold {
                let idleStart = now.addingTimeInterval(-idle)
                if idleStart > start && idleStart < now { humanCandidates.append(idleStart) }
            }
            if let lastActiveAt, now.timeIntervalSince(lastActiveAt) >= threshold,
               (allowStaleLastActive || idle >= threshold || (awayStart.map { now.timeIntervalSince($0) >= threshold } ?? false)),
               lastActiveAt > start && lastActiveAt < now {
                humanCandidates.append(lastActiveAt)
            }
            let validAway = awayStart.flatMap { d -> Date? in
                guard now.timeIntervalSince(d) >= threshold, d > start, d < now else { return nil }
                return d
            }
            if let latestHuman = humanCandidates.max() {
                // If the Mac later fell asleep after the user stopped typing (e.g. last input 23:00,
                // machine auto-slept 00:30), keep the earlier human departure (23:00).
                if let validAway, validAway > latestHuman { return latestHuman }
                return latestHuman
            }
            return validAway
        }

        // 1. Countdown finished long ago with nobody around → close at the planned end
        //    (or at the latest real activity after it, so real overtime is never thrown away).
        if autoStopUnattendedEnabled, let end = activeSession.plannedCountdownEnd,
           now >= end.addingTimeInterval(countdownGraceSeconds),
           isUnattended(threshold: countdownGraceSeconds, allowStaleLastActive: false) {
            let plannedEnd = max(start, end)
            let left = departure(threshold: countdownGraceSeconds, allowStaleLastActive: false) ?? plannedEnd
            return .autoClose(endTime: clampEnd(min(now, max(plannedEnd, left))), reason: .countdownUnattended)
        }

        let idleThreshold = thresholdSec > 0 ? thresholdSec : fallbackIdleThresholdSeconds

        // 2. Forgotten across midnight.
        let startDay = calendar.startOfDay(for: start)
        let todayStart = calendar.startOfDay(for: now)
        if startDay < todayStart {
            let nextDay = calendar.date(byAdding: .day, value: 1, to: startDay) ?? todayStart
            // Use midnight itself (strictly > start even if started at 23:59:59.5).
            let endOfStartDay = min(now, nextDay)
            // Overnight cold-launch: a lastActiveAt from a prior day (with gap >= idleThreshold)
            // counts as genuine overnight absence even if the user just touched the mouse to unlock.
            let overnightUnattended = isUnattended(threshold: idleThreshold, allowStaleLastActive: true)
            let overnightLeftAt = departure(threshold: idleThreshold, allowStaleLastActive: true)
            if autoStopUnattendedEnabled && overnightUnattended {
                let cutoff = overnightLeftAt ?? (endOfStartDay > start ? endOfStartDay : now)
                return .autoClose(endTime: clampEnd(cutoff), reason: .overnightUnattended)
            } else if !dismissedOvernightOrCap {
                let suggested = overnightLeftAt ?? (endOfStartDay > start ? endOfStartDay : now)
                return .promptRecovery(awayStart: clampEnd(suggested), awaySeconds: max(0, now.timeIntervalSince(suggested)),
                                       reason: .overnightActive)
            }
        }

        let unattended = isUnattended(threshold: idleThreshold, allowStaleLastActive: false)
        let leftAt = departure(threshold: idleThreshold, allowStaleLastActive: false)

        // 3. Continuous session cap.
        if maxSessionHours > 0 {
            let cap = TimeInterval(maxSessionHours) * 3600
            if activeSession.duration(asOf: now) >= cap {
                let capEnd = min(now, start.addingTimeInterval(cap))
                if autoStopUnattendedEnabled && unattended {
                    // Never discard genuine work performed past the cap: use the actual departure
                    // timestamp whenever available, falling back to `capEnd` only when unknown.
                    let chosen = leftAt ?? capEnd
                    return .autoClose(endTime: clampEnd(chosen), reason: .maxDurationExceeded)
                } else if !dismissedOvernightOrCap {
                    let suggested = leftAt ?? capEnd
                    return .promptRecovery(awayStart: clampEnd(suggested), awaySeconds: max(0, now.timeIntervalSince(suggested)),
                                           reason: .maxDurationActive)
                }
            }
        }

        // 4. Same-day sleep / screen sleep / no input.
        if thresholdSec > 0 {
            if let away = awayStart, away > start, now.timeIntervalSince(away) >= thresholdSec {
                return .promptRecovery(awayStart: away, awaySeconds: now.timeIntervalSince(away), reason: awayReason ?? .sleep)
            }
            if idle >= thresholdSec {
                let idleStart = now.addingTimeInterval(-idle)
                if idleStart > start {
                    return .promptRecovery(awayStart: idleStart, awaySeconds: idle, reason: .idle)
                }
            }
        }
        return .none
    }
}
