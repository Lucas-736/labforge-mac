import Foundation

public enum HeatmapBuilder: Sendable {

    /// Reference daily target (Peak 4 Hours) used when no valid target is given.
    public static let defaultDailyTargetSeconds: TimeInterval = 4 * 3600

    /// Intensity relative to the Peak 4 Hours default target (see `intensityLevel(forSeconds:dailyTargetSeconds:)`).
    public static func intensityLevel(forSeconds seconds: TimeInterval) -> Int {
        intensityLevel(forSeconds: seconds, dailyTargetSeconds: defaultDailyTargetSeconds)
    }

    /// Intensity relative to the daily target `t` (non-positive / non-finite `t` falls back to 4h):
    /// 0 = none, 1 = (0, 25%), 2 = [25%, 60%), 3 = [60%, 100%), 4 = >= 100%.
    /// Any recorded time — even 15 minutes — lights up at least level 1.
    public static func intensityLevel(forSeconds seconds: TimeInterval, dailyTargetSeconds: TimeInterval) -> Int {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        let target = dailyTargetSeconds.isFinite && dailyTargetSeconds > 0 ? dailyTargetSeconds : defaultDailyTargetSeconds
        let ratio = seconds / target
        switch ratio {
        case ..<0.25: return 1
        case ..<0.60: return 2
        case ..<1.00: return 3
        default: return 4
        }
    }

    /// 365 consecutive days (oldest first), the last one being `startOfDay(for: now)`.
    public static func build365Days(sessions: [LabSession], dailyGoals: [String: String], now: Date = Date(), calendar: Calendar = .current,
                                    dailyTargetSeconds: TimeInterval = 4 * 3600) -> [HeatmapDay] {
        let seconds = CalendarDayHelper.secondsByDay(for: sessions, now: now, calendar: calendar)
        let counts = CalendarDayHelper.sessionCountsByDay(for: sessions, now: now, calendar: calendar)
        var sessionGoals: [String: [String]] = [:]
        for s in sessions.sorted(by: { $0.startTime < $1.startTime }) {
            let g = s.goal.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !g.isEmpty else { continue }
            let key = CalendarDayHelper.dateKey(for: s.startTime, calendar: calendar)
            if !(sessionGoals[key]?.contains(g) ?? false) { sessionGoals[key, default: []].append(g) }
        }

        let today = calendar.startOfDay(for: now)
        return (0..<365).reversed().compactMap { offset -> HeatmapDay? in
            guard let raw = calendar.date(byAdding: .day, value: -offset, to: today) else { return nil }
            let day = calendar.startOfDay(for: raw)
            let key = CalendarDayHelper.dateKey(for: day, calendar: calendar)
            let total = seconds[key] ?? 0
            let dailyGoal = (dailyGoals[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let summary = dailyGoal.isEmpty ? (sessionGoals[key] ?? []).joined(separator: " · ") : dailyGoal
            return HeatmapDay(id: key, date: day, totalSeconds: total, sessionCount: counts[key] ?? 0,
                              goalSummary: summary, intensityLevel: intensityLevel(forSeconds: total, dailyTargetSeconds: dailyTargetSeconds))
        }
    }

    /// Arranges days into week columns (oldest column first). Each column has exactly 7 rows.
    ///
    /// Row order follows `calendar.firstWeekday`: with `firstWeekday == 1` rows are
    /// Sunday…Saturday; with `firstWeekday == 2` rows are Monday…Sunday. Slots before the first
    /// day and after the last day (or for missing dates) are `nil`.
    public static func buildWeeksGrid(days: [HeatmapDay], calendar: Calendar = .current) -> [[HeatmapDay?]] {
        let sorted = days.sorted { $0.date < $1.date }
        guard let first = sorted.first else { return [] }
        let firstColumnStart = calendar.date(byAdding: .day, value: -rowIndex(for: first.date, calendar: calendar),
                                             to: calendar.startOfDay(for: first.date)) ?? first.date
        var grid: [[HeatmapDay?]] = []
        for day in sorted {
            let offset = calendar.dateComponents([.day], from: firstColumnStart, to: calendar.startOfDay(for: day.date)).day ?? 0
            let column = offset / 7
            let row = rowIndex(for: day.date, calendar: calendar)
            while grid.count <= column { grid.append(Array(repeating: nil, count: 7)) }
            grid[column][row] = day
        }
        return grid
    }

    /// 0-based row of `date` given `calendar.firstWeekday`.
    public static func rowIndex(for date: Date, calendar: Calendar = .current) -> Int {
        let weekday = calendar.component(.weekday, from: date) // 1 = Sunday
        return (weekday - calendar.firstWeekday + 7) % 7
    }
}
