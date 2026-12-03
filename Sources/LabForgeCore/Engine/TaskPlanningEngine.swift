import Foundation

/// Pure planning helpers for the Eisenhower matrix, daily focus (≤ 3 core tasks), energy time boxes,
/// reflections and spark notes. Date keys are `yyyy-MM-dd` strings (see `CalendarDayHelper.dateKey`),
/// which compare chronologically as plain strings.
public enum TaskPlanningEngine: Sendable {

    /// At most 3 core tasks per day.
    public static let maxDailyFocusTasks = 3

    // MARK: Daily focus

    /// Daily-focus tasks planned for `key`: incomplete first, then Q1→Q4, then oldest `createdAt` first.
    public static func dailyFocusTasks(in tasks: [TaskItem], forDateKey key: String) -> [TaskItem] {
        tasks.filter { $0.isDailyFocus && $0.plannedDateKey == key }.sorted { a, b in
            if a.isCompleted != b.isCompleted { return !a.isCompleted }
            if a.quadrant.sortOrder != b.quadrant.sortOrder { return a.quadrant.sortOrder < b.quadrant.sortOrder }
            if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
            return a.id.uuidString < b.id.uuidString
        }
    }

    /// `true` while fewer than `maxDailyFocusTasks` daily-focus tasks are planned for `key`.
    public static func canAddDailyFocus(in tasks: [TaskItem], forDateKey key: String) -> Bool {
        dailyFocusTasks(in: tasks, forDateKey: key).count < maxDailyFocusTasks
    }

    // MARK: Matrix

    /// Tasks in `quadrant`: incomplete first, daily focus first, newest `updatedAt` first.
    public static func matrixTasks(in tasks: [TaskItem], quadrant: EisenhowerQuadrant,
                                   includeCompleted: Bool = false) -> [TaskItem] {
        tasks.filter { $0.quadrant == quadrant && (includeCompleted || !$0.isCompleted) }.sorted { a, b in
            if a.isCompleted != b.isCompleted { return !a.isCompleted }
            if a.isDailyFocus != b.isDailyFocus { return a.isDailyFocus }
            if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt }
            return a.id.uuidString < b.id.uuidString
        }
    }

    // MARK: Time boxes

    /// All tasks planned for `key`, ordered like `dailyFocusTasks` but with daily focus first.
    public static func plannedTasks(in tasks: [TaskItem], forDateKey key: String) -> [TaskItem] {
        tasks.filter { $0.plannedDateKey == key }.sorted(by: planOrder)
    }

    /// Tasks planned for `key` and assigned to `slot` (same order as `plannedTasks`).
    public static func timeBoxTasks(in tasks: [TaskItem], slot: TimeBoxSlot, forDateKey key: String) -> [TaskItem] {
        plannedTasks(in: tasks, forDateKey: key).filter { $0.timeBox == slot }
    }

    // MARK: Carry-over

    /// Unfinished daily-focus tasks from days before `todayKey` (oldest day first, then Q1→Q4).
    /// Tasks without a valid `yyyy-MM-dd` key are ignored.
    public static func carryOverCandidates(in tasks: [TaskItem], beforeDateKey todayKey: String) -> [TaskItem] {
        tasks.filter { t in
            guard !t.isCompleted, t.isDailyFocus, let key = t.plannedDateKey, isValidDateKey(key) else { return false }
            return key < todayKey
        }.sorted { a, b in
            if a.plannedDateKey != b.plannedDateKey { return (a.plannedDateKey ?? "") < (b.plannedDateKey ?? "") }
            return planOrder(a, b)
        }
    }

    // MARK: Reflections

    /// The most recent reflection before `todayKey` with a non-blank `tomorrowFirstStep` (trimmed).
    public static func latestTomorrowFirstStep(in reflections: [String: DailyReflection],
                                               beforeDateKey todayKey: String) -> (dateKey: String, step: String)? {
        reflections
            .compactMap { key, r -> (dateKey: String, step: String)? in
                let step = r.tomorrowFirstStep.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !step.isEmpty, isValidDateKey(key), key < todayKey else { return nil }
                return (key, step)
            }
            .max { $0.dateKey < $1.dateKey }
    }

    // MARK: Peak 4 hours

    /// Guilt-free rest is earned once today's focus reaches the daily target, or every daily-focus
    /// task (when there is at least one) is completed.
    public static func hasEarnedGuiltFreePlay(todaySeconds: TimeInterval, dailyTargetSeconds: TimeInterval,
                                              dailyFocusTasks: [TaskItem]) -> Bool {
        let reachedTarget = dailyTargetSeconds.isFinite && dailyTargetSeconds > 0
            && todaySeconds.isFinite && todaySeconds >= dailyTargetSeconds
        let finishedCore = !dailyFocusTasks.isEmpty && dailyFocusTasks.allSatisfy(\.isCompleted)
        return reachedTarget || finishedCore
    }

    /// Splits the daily target into `blockCount` equal blocks and returns each block's fill in `0...1`.
    /// Returns `[]` when `blockCount <= 0`, and all zeros when the target is not positive.
    public static func peakBlockFillFractions(todaySeconds: TimeInterval, dailyTargetSeconds: TimeInterval,
                                              blockCount: Int = 4) -> [Double] {
        guard blockCount > 0 else { return [] }
        guard dailyTargetSeconds.isFinite, dailyTargetSeconds > 0 else { return Array(repeating: 0, count: blockCount) }
        let done = todaySeconds.isFinite ? max(0, todaySeconds) : 0
        let block = dailyTargetSeconds / Double(blockCount)
        return (0..<blockCount).map { i in
            min(1, max(0, (done - Double(i) * block) / block))
        }
    }

    // MARK: Long-task breakdown

    /// Allowed per-round focus length for `splitIntoBlocks`.
    public static let splitBlockMinutesRange: ClosedRange<Int> = 10...90
    /// A trailing remainder shorter than this is folded into the previous round instead of
    /// becoming its own tiny round.
    public static let minimumTailMinutes = 10

    /// Minutes per round when splitting `totalMinutes` (clamped `15...480`) into `blockMinutes`
    /// (clamped `10...90`) focus rounds. Always sums to the clamped total and never exceeds
    /// `TaskItem.maxSubsteps` rounds (evenly redistributed when it would).
    public static func splitMinutes(totalMinutes: Int, blockMinutes: Int) -> [Int] {
        let range = TaskItem.estimatedTotalMinutesRange
        let total = min(max(totalMinutes, range.lowerBound), range.upperBound)
        let block = min(max(blockMinutes, splitBlockMinutesRange.lowerBound), splitBlockMinutesRange.upperBound)
        let maxRounds = TaskItem.maxSubsteps

        var rounds = Array(repeating: block, count: total / block)
        let remainder = total % block
        if remainder > 0 {
            if remainder < minimumTailMinutes, let last = rounds.indices.last {
                rounds[last] = min(rounds[last] + remainder, TaskSubstep.estimatedMinutesRange.upperBound)
            } else {
                rounds.append(remainder)
            }
        }
        guard rounds.count > maxRounds else { return rounds }
        let base = total / maxRounds
        let extra = total % maxRounds
        return (0..<maxRounds).map { base + ($0 < extra ? 1 : 0) }
    }

    /// Editable substeps like "第 1 轮（45 分钟）", one per round of `splitMinutes`, each carrying
    /// its own `estimatedMinutes`.
    public static func splitIntoBlocks(totalMinutes: Int, blockMinutes: Int, labelPrefix: String = "第") -> [TaskSubstep] {
        splitMinutes(totalMinutes: totalMinutes, blockMinutes: blockMinutes).enumerated().map { index, minutes in
            TaskSubstep(title: "\(labelPrefix) \(index + 1) 轮（\(minutes) 分钟）", estimatedMinutes: minutes)
        }
    }

    /// Total focused seconds linked to `taskID` (active sessions counted up to `now`).
    public static func loggedSeconds(for taskID: UUID, in sessions: [LabSession], now: Date = Date()) -> TimeInterval {
        sessions.reduce(0) { sum, session in
            session.focusTaskID == taskID ? sum + session.duration(asOf: now) : sum
        }
    }

    /// The first incomplete substep (with its minutes, falling back to `suggestedMinutes`), or
    /// `nil` + `suggestedMinutes` when the task has no open substeps.
    public static func nextFocusTarget(for task: TaskItem) -> (substep: TaskSubstep?, minutes: Int) {
        if let step = task.substeps.first(where: { !$0.isCompleted }) {
            return (step, step.estimatedMinutes ?? task.suggestedMinutes)
        }
        return (nil, task.suggestedMinutes)
    }

    // MARK: Spark notes

    /// Unresolved notes, newest first.
    public static func unresolvedSparkNotes(in notes: [SparkNote]) -> [SparkNote] {
        notes.filter { !$0.isResolved }.sorted { a, b in
            a.createdAt != b.createdAt ? a.createdAt > b.createdAt : a.id.uuidString < b.id.uuidString
        }
    }

    /// A new task whose title is the note's trimmed text (notes keep the original text when multi-line).
    public static func convertSparkNoteToTask(_ note: SparkNote, quadrant: EisenhowerQuadrant = .importantNotUrgent,
                                              category: SessionCategory = .experiment, plannedDateKey: String? = nil,
                                              isDailyFocus: Bool = false, now: Date = Date()) -> TaskItem {
        let text = note.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = text.split(whereSeparator: \.isNewline)
        let title = lines.first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
        return TaskItem(title: title, notes: lines.count > 1 ? text : "", quadrant: quadrant, category: category,
                        plannedDateKey: plannedDateKey, isDailyFocus: isDailyFocus, createdAt: now, updatedAt: now)
    }

    // MARK: Helpers

    /// `true` for strings shaped like `yyyy-MM-dd` with plausible month/day values.
    public static func isValidDateKey(_ key: String) -> Bool {
        let parts = key.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              parts.allSatisfy({ $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
              let m = Int(parts[1]), let d = Int(parts[2]) else { return false }
        return (1...12).contains(m) && (1...31).contains(d)
    }

    static func planOrder(_ a: TaskItem, _ b: TaskItem) -> Bool {
        if a.isCompleted != b.isCompleted { return !a.isCompleted }
        if a.isDailyFocus != b.isDailyFocus { return a.isDailyFocus }
        if a.quadrant.sortOrder != b.quadrant.sortOrder { return a.quadrant.sortOrder < b.quadrant.sortOrder }
        if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
        return a.id.uuidString < b.id.uuidString
    }
}
