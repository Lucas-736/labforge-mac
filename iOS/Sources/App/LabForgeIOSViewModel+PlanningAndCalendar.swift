import Foundation
import LabForgeCore

/// Per-subscription ICS sync status.
enum IOSICSSyncState: Equatable, Sendable {
    case idle
    case syncing
    /// Last successful sync time, event count, and whether the offline disk cache persisted cleanly.
    case synced(Date, Int, cached: Bool = true)
    case failed(String)
}

/// Planning (daily focus ≤ 3, Eisenhower matrix, substeps, spark notes), the evening shutdown ritual,
/// and the "日历 ≠ 待办" hard schedule: manual events, Apple Calendar (EventKit) and read-only ICS feeds.
/// Every write goes through `commitPlanning` / `commitPlanningResult` / `updateSettings` /
/// `mutateDebounced`, i.e. the single `saveLocal` funnel.
extension LabForgeIOSViewModel {

    // MARK: Gentle wake & first step

    var shouldShowGentleWakePrompt: Bool {
        data.settings.gentleWakePromptEnabled && !isActive && restEnd == nil && todaySessions.isEmpty
            && dismissedWakePromptDayKey != todayKey
    }

    func dismissGentleWakePrompt() {
        dismissedWakePromptDayKey = todayKey
        UserDefaults.standard.set(todayKey, forKey: Self.dismissedWakeKey)
    }

    /// The most recent "明天醒来第一件小事" from the last few days (hidden once dismissed).
    var latestTomorrowFirstStep: (dateKey: String, step: String)? {
        guard let latest = TaskPlanningEngine.latestTomorrowFirstStep(in: data.dailyReflections, beforeDateKey: todayKey),
              latest.dateKey != dismissedFirstStepDateKey else { return nil }
        let cutoff = calendar.date(byAdding: .day, value: -3, to: now).map { CalendarDayHelper.dateKey(for: $0, calendar: calendar) } ?? ""
        return latest.dateKey >= cutoff ? latest : nil
    }

    func dismissFirstStepCard() {
        guard let key = latestTomorrowFirstStep?.dateKey else { return }
        dismissedFirstStepDateKey = key
        UserDefaults.standard.set(key, forKey: Self.dismissedFirstStepKey)
    }

    // MARK: Task queries

    var dailyFocusTasks: [TaskItem] { TaskPlanningEngine.dailyFocusTasks(in: data.tasks, forDateKey: todayKey) }

    var canAddDailyFocus: Bool { TaskPlanningEngine.canAddDailyFocus(in: data.tasks, forDateKey: todayKey) }

    var plannedTasksToday: [TaskItem] { TaskPlanningEngine.plannedTasks(in: data.tasks, forDateKey: todayKey) }

    var carryOverCandidates: [TaskItem] { TaskPlanningEngine.carryOverCandidates(in: data.tasks, beforeDateKey: todayKey) }

    func tasks(in quadrant: EisenhowerQuadrant, includeCompleted: Bool = false) -> [TaskItem] {
        TaskPlanningEngine.matrixTasks(in: data.tasks, quadrant: quadrant, includeCompleted: includeCompleted)
    }

    func timeBoxTasks(in slot: TimeBoxSlot) -> [TaskItem] {
        TaskPlanningEngine.timeBoxTasks(in: data.tasks, slot: slot, forDateKey: todayKey)
    }

    func task(id: UUID) -> TaskItem? { data.tasks.first { $0.id == id } }

    func isDailyFocusToday(_ task: TaskItem) -> Bool { task.isDailyFocus && task.plannedDateKey == todayKey }

    /// Focused seconds logged against `taskID` (the running session counts live via `now`).
    func loggedSeconds(for taskID: UUID) -> TimeInterval {
        TaskPlanningEngine.loggedSeconds(for: taskID, in: data.sessions, now: now)
    }

    // MARK: Task CRUD

    private static let dailyFocusFullMessage = "今日正事最多 3 件，先把眼前的做完，其余放进矩阵就好。"

    /// Adds a task. With `addToToday` but 3 core tasks already set, it still lands in the matrix.
    @discardableResult
    func addTask(title: String, quadrant: EisenhowerQuadrant = .importantNotUrgent, timeBox: TimeBoxSlot? = nil,
                 suggestedMinutes: Int = 15, category: SessionCategory? = nil, notes: String = "",
                 addToToday: Bool = false) -> TaskItem? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let pinned = addToToday && canAddDailyFocus
        let date = Date()
        let task = TaskItem(title: trimmed, notes: notes, quadrant: quadrant, timeBox: timeBox,
                            category: category ?? activeCategory, suggestedMinutes: suggestedMinutes,
                            plannedDateKey: (pinned || timeBox != nil) ? todayKey : nil,
                            isDailyFocus: pinned, createdAt: date, updatedAt: date)
        guard commitPlanning({ $0.tasks.append(task) }) else { return nil }
        play(.selection)
        if addToToday && !pinned {
            show(Self.dailyFocusFullMessage + "已放入矩阵。", .info)
        } else {
            show(pinned ? "已加入今日正事。" : "已加入「\(quadrant.title)」。", .success)
        }
        return task
    }

    /// Replaces a task by id (editor sheet). Respects the 3-core-task cap.
    func updateTask(_ updated: TaskItem) {
        guard let current = task(id: updated.id) else { return }
        var next = updated
        next.title = next.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !next.title.isEmpty else {
            show("任务标题不能为空。", .error)
            return
        }
        if next.isDailyFocus && !isDailyFocusToday(current) {
            if !canAddDailyFocus {
                next.isDailyFocus = current.isDailyFocus
                next.plannedDateKey = current.plannedDateKey
                show(Self.dailyFocusFullMessage, .info)
            } else {
                next.plannedDateKey = todayKey
            }
        }
        if next.timeBox != nil && next.plannedDateKey == nil { next.plannedDateKey = todayKey }
        if next.isCompleted != current.isCompleted { next.completedAt = next.isCompleted ? Date() : nil }
        next.updatedAt = Date()
        let before = hasEarnedGuiltFreePlay
        guard replaceTask(next) else { return }
        celebrateIfEarned(before: before)
    }

    func deleteTask(id: UUID) {
        guard let t = task(id: id), commitPlanning({ $0.tasks.removeAll { $0.id == id } }) else { return }
        show("已删除「\(t.trimmedTitle)」。", .info)
    }

    func toggleTaskCompleted(id: UUID) {
        guard let t = task(id: id) else { return }
        setTaskCompleted(id: id, !t.isCompleted)
    }

    func setTaskCompleted(id: UUID, _ completed: Bool) {
        guard var t = task(id: id), t.isCompleted != completed else { return }
        let before = hasEarnedGuiltFreePlay
        let date = Date()
        t.isCompleted = completed
        t.completedAt = completed ? date : nil
        if completed { for i in t.substeps.indices { t.substeps[i].isCompleted = true } }
        t.updatedAt = date
        guard replaceTask(t) else { return }
        if !celebrateIfEarned(before: before) {
            if completed {
                play(.success)
                show("完成「\(t.trimmedTitle)」，又往前推了一步。", .success)
            } else {
                play(.selection)
            }
        }
    }

    /// Pins (≤ 3) or unpins a task from today's core focus.
    func toggleDailyFocus(id: UUID) {
        guard let t = task(id: id) else { return }
        setDailyFocus(id: id, !isDailyFocusToday(t))
    }

    func setDailyFocus(id: UUID, _ pinned: Bool) {
        guard var t = task(id: id) else { return }
        if pinned {
            guard !isDailyFocusToday(t) else { return }
            guard canAddDailyFocus else {
                play(.warning)
                show(Self.dailyFocusFullMessage, .info)
                return
            }
            t.isDailyFocus = true
            t.plannedDateKey = todayKey
        } else {
            guard t.isDailyFocus else { return }
            t.isDailyFocus = false
            if t.timeBox == nil { t.plannedDateKey = nil }
        }
        t.updatedAt = Date()
        guard replaceTask(t) else { return }
        play(.selection)
        show(pinned ? "已加入今日正事。" : "已移出今日正事，仍保留在矩阵中。", .info)
    }

    func moveTask(id: UUID, to quadrant: EisenhowerQuadrant) {
        guard var t = task(id: id), t.quadrant != quadrant else { return }
        t.quadrant = quadrant
        t.updatedAt = Date()
        guard replaceTask(t) else { return }
        play(.selection)
        show("已移到「Q\(quadrant.sortOrder + 1) \(quadrant.title)」。", .info)
    }

    /// Assigns a task to one of today's time boxes (or clears it). Enforces today's 3-core-task cap.
    func setTimeBox(id: UUID, _ slot: TimeBoxSlot?) {
        guard var t = task(id: id), t.timeBox != slot || (slot != nil && t.plannedDateKey != todayKey) else { return }
        t.timeBox = slot
        var demotedFromCore = false
        if let slot {
            if t.isDailyFocus && t.plannedDateKey != todayKey && !canAddDailyFocus {
                t.isDailyFocus = false
                demotedFromCore = true
            }
            t.plannedDateKey = todayKey
            if demotedFromCore { show("今日正事已满 3 件，已放入「\(slot.title)」时间盒（保留在今日计划）。", .info) }
        } else if !t.isDailyFocus {
            t.plannedDateKey = nil
        }
        t.updatedAt = Date()
        replaceTask(t)
    }

    /// Moves an unfinished earlier core task to today (as a core task when there is room).
    func carryOverToToday(id: UUID) {
        guard var t = task(id: id) else { return }
        let room = canAddDailyFocus
        t.plannedDateKey = todayKey
        t.isDailyFocus = room
        t.updatedAt = Date()
        guard replaceTask(t) else { return }
        show(room ? "已延续到今天的核心正事。" : Self.dailyFocusFullMessage + "已延续到今天的计划。", room ? .success : .info)
    }

    func carryOverAllToToday() {
        let candidates = carryOverCandidates
        guard !candidates.isEmpty else { return }
        var room = TaskPlanningEngine.maxDailyFocusTasks - dailyFocusTasks.count
        let key = todayKey
        let date = Date()
        var pinnedCount = 0
        let ok = commitPlanning { d in
            for c in candidates {
                guard let i = d.tasks.firstIndex(where: { $0.id == c.id }) else { continue }
                d.tasks[i].plannedDateKey = key
                d.tasks[i].isDailyFocus = room > 0
                if room > 0 { room -= 1; pinnedCount += 1 }
                d.tasks[i].updatedAt = date
            }
        }
        guard ok else { return }
        show(pinnedCount == candidates.count ? "已把 \(pinnedCount) 件延续到今天。"
             : "已延续 \(pinnedCount) 件为今日正事，其余 \(candidates.count - pinnedCount) 件放入今日计划。", .success)
    }

    /// Defers today's unfinished core tasks to tomorrow (without demoting tasks already pinned for tomorrow).
    func carryOverUnfinishedTasksToTomorrow() {
        let key = todayKey
        let tomorrowKey = CalendarGapEngine.nextCalendarDayKey(after: now, calendar: calendar)
        var moved = 0
        let ok = commitPlanning { d in
            moved = Self.deferUnfinishedCoreTasks(in: &d, from: key, to: tomorrowKey, at: Date())
        }
        guard ok else { return }
        show(moved > 0 ? "已把 \(moved) 件未完正事顺延到明天。" : "今天的正事都完成了，没有需要顺延的。", moved > 0 ? .success : .info)
    }

    /// Returns how many tasks were deferred. Tomorrow's free core slots are filled first; extras stay planned.
    static func deferUnfinishedCoreTasks(in d: inout LabStoreData, from key: String, to tomorrowKey: String,
                                         at date: Date) -> Int {
        var freeSlots = max(0, TaskPlanningEngine.maxDailyFocusTasks
            - TaskPlanningEngine.dailyFocusTasks(in: d.tasks, forDateKey: tomorrowKey).count)
        let unfinishedIDs = TaskPlanningEngine.dailyFocusTasks(in: d.tasks, forDateKey: key).filter { !$0.isCompleted }.map(\.id)
        for taskID in unfinishedIDs {
            guard let i = d.tasks.firstIndex(where: { $0.id == taskID }) else { continue }
            d.tasks[i].plannedDateKey = tomorrowKey
            d.tasks[i].isDailyFocus = freeSlots > 0
            if freeSlots > 0 { freeSlots -= 1 }
            d.tasks[i].updatedAt = date
        }
        return unfinishedIDs.count
    }

    // MARK: Substeps

    func addSubstep(taskID: UUID, title: String, estimatedMinutes: Int? = nil) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var t = task(id: taskID) else { return }
        guard t.substeps.count < TaskItem.maxSubsteps else {
            show("最多 \(TaskItem.maxSubsteps) 个小步骤，拆得够小就好。", .info)
            return
        }
        t.substeps.append(TaskSubstep(title: trimmed, estimatedMinutes: estimatedMinutes))
        t.updatedAt = Date()
        replaceTask(t)
    }

    func toggleSubstepCompleted(taskID: UUID, substepID: UUID) {
        guard var t = task(id: taskID), let i = t.substeps.firstIndex(where: { $0.id == substepID }) else { return }
        t.substeps[i].isCompleted.toggle()
        t.updatedAt = Date()
        guard replaceTask(t) else { return }
        play(t.substeps[i].isCompleted ? .success : .selection)
    }

    func renameSubstep(taskID: UUID, substepID: UUID, title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var t = task(id: taskID), let i = t.substeps.firstIndex(where: { $0.id == substepID }),
              t.substeps[i].title != trimmed else { return }
        t.substeps[i].title = trimmed
        t.updatedAt = Date()
        replaceTask(t)
    }

    func deleteSubstep(taskID: UUID, substepID: UUID) {
        guard var t = task(id: taskID), t.substeps.contains(where: { $0.id == substepID }) else { return }
        t.substeps.removeAll { $0.id == substepID }
        t.updatedAt = Date()
        replaceTask(t)
    }

    /// Replaces all substeps (editor reorder / bulk edit), keeping a running focus on a still-existing round.
    func replaceSubsteps(taskID: UUID, with substeps: [TaskSubstep]) {
        guard var t = task(id: taskID) else { return }
        t.substeps = Array(substeps.prefix(TaskItem.maxSubsteps))
        if t.isCompleted, t.substeps.contains(where: { !$0.isCompleted }) {
            t.isCompleted = false
            t.completedAt = nil
        }
        t.updatedAt = Date()
        replaceTask(t, repointActiveFocus: true)
    }

    /// Splits a long task into focus rounds (e.g. 2h → 45m + 45m + 30m), replacing its substeps.
    func splitTask(id: UUID, totalMinutes: Int, blockMinutes: Int) {
        guard var t = task(id: id) else { return }
        let rounds = TaskPlanningEngine.splitIntoBlocks(totalMinutes: totalMinutes, blockMinutes: blockMinutes)
        guard !rounds.isEmpty else { return }
        t.estimatedTotalMinutes = totalMinutes
        t.suggestedMinutes = min(blockMinutes, TaskItem.suggestedMinutesRange.upperBound)
        t.substeps = rounds
        if t.isCompleted {
            t.isCompleted = false
            t.completedAt = nil
        }
        t.updatedAt = Date()
        guard replaceTask(t, repointActiveFocus: true) else { return }
        show("已拆成 \(rounds.count) 轮（\(Self.roundsSummary(rounds))），按节奏一轮轮推就好。", .success)
    }

    /// "45m + 45m + 30m".
    static func roundsSummary(_ steps: [TaskSubstep]) -> String {
        steps.map { "\($0.estimatedMinutes.map(String.init) ?? "?")m" }.joined(separator: " + ")
    }

    /// Marks one round done after its focus block. Completes the whole task only when it was the last open round.
    func completeSubstepAfterFocus(taskID: UUID, substepID: UUID, toastSuffix: String) {
        guard var t = task(id: taskID) else { return }
        guard let i = t.substeps.firstIndex(where: { $0.id == substepID })
                ?? t.substeps.firstIndex(where: { !$0.isCompleted }) else { return }
        let title = t.substeps[i].title
        if !t.substeps[i].isCompleted {
            t.substeps[i].isCompleted = true
            t.updatedAt = Date()
        }
        if t.substeps.allSatisfy(\.isCompleted) {
            guard replaceTask(t), !t.isCompleted else { return }
            setTaskCompleted(id: taskID, true)
            return
        }
        guard replaceTask(t) else { return }
        let remaining = t.substeps.filter { !$0.isCompleted }.count
        play(.success)
        show("完成「\(title)」，还剩 \(remaining) 轮。\(toastSuffix)", .success)
    }

    /// When `repointActiveFocus`, a running session focused on a removed round moves to the first open round.
    @discardableResult
    private func replaceTask(_ t: TaskItem, repointActiveFocus: Bool = false) -> Bool {
        let firstOpenID = t.substeps.first(where: { !$0.isCompleted })?.id
        return commitPlanning { d in
            guard let i = d.tasks.firstIndex(where: { $0.id == t.id }) else { return }
            d.tasks[i] = t
            guard repointActiveFocus, let active = d.activeSession, active.focusTaskID == t.id,
                  let s = d.sessions.firstIndex(where: { $0.id == active.id }),
                  let current = d.sessions[s].focusSubstepID,
                  !t.substeps.contains(where: { $0.id == current }) else { return }
            d.sessions[s].focusSubstepID = firstOpenID
            d.sessions[s].updatedAt = Date()
        }
    }

    /// Celebrates the moment today's guilt-free rest is earned. Returns `true` if it celebrated.
    @discardableResult
    private func celebrateIfEarned(before: Bool) -> Bool {
        guard !before, hasEarnedGuiltFreePlay else { return false }
        play(.success)
        celebrate(.checkIn)
        show("今日正事已赢 · 剩下时间安心去玩，零负罪感。", .success)
        return true
    }

    // MARK: Daily reflection (debounced)

    var todayReflection: DailyReflection? { data.dailyReflections[todayKey] }

    private func reflectionText(_ keyPath: WritableKeyPath<DailyReflection, String>) -> String {
        data.dailyReflections[todayKey]?[keyPath: keyPath] ?? ""
    }

    private func setReflection(_ keyPath: WritableKeyPath<DailyReflection, String>, _ value: String) {
        let key = todayKey
        guard reflectionText(keyPath) != value else { return }
        mutateDebounced { d in
            var r = d.dailyReflections[key] ?? DailyReflection(dateKey: key)
            r[keyPath: keyPath] = value
            r.dateKey = key
            r.updatedAt = Date()
            d.dailyReflections[key] = r
        }
    }

    var todayMorningIntention: String {
        get { reflectionText(\.morningIntention) }
        set { setReflection(\.morningIntention, newValue) }
    }

    var todayEveningReview: String {
        get { reflectionText(\.eveningReview) }
        set { setReflection(\.eveningReview, newValue) }
    }

    var todayTomorrowFirstStep: String {
        get { reflectionText(\.tomorrowFirstStep) }
        set { setReflection(\.tomorrowFirstStep, newValue) }
    }

    // MARK: Spark notes

    var unresolvedSparkNotes: [SparkNote] { TaskPlanningEngine.unresolvedSparkNotes(in: data.sparkNotes) }

    /// Newest first.
    var allSparkNotes: [SparkNote] { data.sparkNotes.sorted { $0.createdAt > $1.createdAt } }

    /// Adds a note. Returns `true` when saved.
    @discardableResult
    func addSparkNote(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let note = SparkNote(text: trimmed, createdAt: Date())
        guard commitPlanning({ $0.sparkNotes.append(note) }) else { return false }
        play(.selection)
        show("已存入闪念便条", .success)
        return true
    }

    func toggleSparkNoteResolved(id: UUID) {
        guard let note = data.sparkNotes.first(where: { $0.id == id }) else { return }
        let resolved = !note.isResolved
        let date = Date()
        guard commitPlanning({ d in
            guard let i = d.sparkNotes.firstIndex(where: { $0.id == id }) else { return }
            d.sparkNotes[i].isResolved = resolved
            d.sparkNotes[i].resolvedAt = resolved ? date : nil
        }) else { return }
        play(.selection)
    }

    func deleteSparkNote(id: UUID) {
        commitPlanning { $0.sparkNotes.removeAll { $0.id == id } }
    }

    /// Appends the note to today's research log and resolves it in one atomic write.
    func appendSparkNoteToTodayLog(id: UUID) {
        guard let note = data.sparkNotes.first(where: { $0.id == id }) else { return }
        guard let sessionID = logSessionID else {
            show("今天开始专注后，才能并入今日日志。", .info)
            return
        }
        let text = note.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let date = Date()
        let ok = commitPlanning { d in
            guard let s = d.sessions.firstIndex(where: { $0.id == sessionID }) else { return }
            let current = d.sessions[s].notes
            d.sessions[s].notes = current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "· \(text)" : current + "\n· \(text)"
            d.sessions[s].updatedAt = date
            if let n = d.sparkNotes.firstIndex(where: { $0.id == id }) {
                d.sparkNotes[n].isResolved = true
                d.sparkNotes[n].resolvedAt = date
            }
        }
        if ok { show("已并入今日日志。", .success) }
    }

    /// Turns a note into a matrix task (optionally today's core task) and resolves the note.
    func convertSparkNoteToTask(id: UUID, quadrant: EisenhowerQuadrant = .importantNotUrgent, addToToday: Bool = false) {
        guard let note = data.sparkNotes.first(where: { $0.id == id }) else { return }
        if addToToday && !canAddDailyFocus {
            show(Self.dailyFocusFullMessage, .info)
            return
        }
        let date = Date()
        let task = TaskPlanningEngine.convertSparkNoteToTask(note, quadrant: quadrant, category: activeCategory,
                                                             plannedDateKey: addToToday ? todayKey : nil,
                                                             isDailyFocus: addToToday, now: date)
        guard !task.trimmedTitle.isEmpty else { return }
        let ok = commitPlanning { d in
            d.tasks.append(task)
            if let i = d.sparkNotes.firstIndex(where: { $0.id == id }) {
                d.sparkNotes[i].isResolved = true
                d.sparkNotes[i].resolvedAt = date
            }
        }
        if ok { show(addToToday ? "已加入今日正事。" : "已转入「Q\(quadrant.sortOrder + 1) \(quadrant.title)」。", .success) }
    }

    // MARK: Gap micro actions

    var effectiveGapMicroActions: [String] { Array(data.settings.effectiveGapMicroActions.prefix(5)) }

    /// Starts a 15-minute focus on a gap micro action.
    func startGapMicroAction(_ action: String) {
        startFocus(mode: .fifteen, goalOverride: action)
    }

    // MARK: Evening shutdown ritual

    var isShutdownDue: Bool {
        CalendarGapEngine.isShutdownDue(now: now, enabled: data.settings.shutdownEnabled,
                                        hour: data.settings.shutdownHour, minute: data.settings.shutdownMinute,
                                        completedDateKey: completedShutdownDateKey, calendar: calendar)
    }

    var isShutdownCompletedToday: Bool { completedShutdownDateKey == todayKey }

    /// Today's unfinished core tasks (preview for "顺延到明天").
    var unfinishedDailyFocusTasks: [TaskItem] { dailyFocusTasks.filter { !$0.isCompleted } }

    /// 「正式关机下班」: atomically ends the running session (optional), saves today's win / note as the evening
    /// review and tomorrow's first step (clearing it when emptied), and optionally defers unfinished core tasks.
    func saveShutdownReflection(win: String, note: String, tomorrowFirstStep: String, carryOverTasks: Bool,
                                endRunningSession: Bool = true) {
        flushPendingSave()
        refreshNow()
        let key = todayKey
        let tomorrowKey = CalendarGapEngine.nextCalendarDayKey(after: now, calendar: calendar)
        let step = tomorrowFirstStep.trimmingCharacters(in: .whitespacesAndNewlines)
        let review = [win, note].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            .joined(separator: "\n")
        let date = Date()
        let saved = commitPlanning { d in
            if endRunningSession, let active = d.activeSession, let i = d.sessions.firstIndex(where: { $0.id == active.id }) {
                d.sessions[i].endTime = max(date, active.startTime)
                d.sessions[i].plannedCountdownEnd = nil
                d.sessions[i].updatedAt = date
            }
            if !step.isEmpty || !review.isEmpty || d.dailyReflections[key] != nil {
                var r = d.dailyReflections[key] ?? DailyReflection(dateKey: key)
                r.tomorrowFirstStep = step
                if !review.isEmpty { r.eveningReview = review }
                r.dateKey = key
                r.updatedAt = date
                d.dailyReflections[key] = r
            }
            if carryOverTasks { _ = Self.deferUnfinishedCoreTasks(in: &d, from: key, to: tomorrowKey, at: date) }
        }
        guard saved else {
            play(.warning)
            return
        }
        markShutdownCompletedToday()
        if !endRestSilently() { restartTicker() }
        isShutdownSheetPresented = false
        play(.success)
        celebrate(.checkOut)
        show("今日正式关机下班！天大的事明天再说，安心去放松和睡觉。", .success)
    }

    /// 「今晚略过」: quiet until tomorrow without touching any data.
    func skipShutdownForToday() {
        markShutdownCompletedToday()
        isShutdownSheetPresented = false
        show("好的，今晚不再提醒。记得早点休息。", .info)
    }

    private func markShutdownCompletedToday() {
        let key = todayKey
        completedShutdownDateKey = key
        UserDefaults.standard.set(key, forKey: Self.completedShutdownKey)
        updateIdleClock()
    }

    // MARK: Hard schedule — derived

    /// Days shown in 「近期安排」 (today excluded).
    static let upcomingDayCount = 7

    var calendarIntegrationEnabled: Bool { data.settings.calendarIntegrationEnabled }

    private var allHardEvents: [HardEvent] {
        (calendarIntegrationEnabled ? systemEvents : []) + icsSubscribedEvents + data.manualEvents
    }

    /// Today's fixed events (Apple Calendar when enabled + ICS + manual), all-day first, then by time.
    var todayHardEvents: [HardEvent] { CalendarGapEngine.events(on: now, from: allHardEvents, calendar: calendar) }

    /// Non-empty schedules for the next 7 days.
    var upcomingHardEvents: [CalendarGapEngine.DaySchedule] {
        CalendarGapEngine.upcomingDays(after: now, count: Self.upcomingDayCount, from: allHardEvents, calendar: calendar)
    }

    var nextHardEvent: CalendarGapEngine.NextEventInsight? {
        CalendarGapEngine.nextInsight(from: todayHardEvents, now: now, calendar: calendar)
    }

    /// Open focus windows until shutdown time (or midnight) between today's hard events.
    var todayFocusGaps: [CalendarGapEngine.FreeGap] {
        let s = data.settings
        return CalendarGapEngine.remainingFreeGaps(from: todayHardEvents, now: now,
                                                   shutdownHour: s.shutdownEnabled ? s.shutdownHour : nil,
                                                   shutdownMinute: s.shutdownEnabled ? s.shutdownMinute : nil,
                                                   calendar: calendar)
    }

    // MARK: Hard schedule — CRUD (manual + Apple Calendar)

    var writableSystemCalendars: [IOSCalendarSyncService.SystemCalendarInfo] {
        systemCalendars.filter { $0.allowsContentModifications && !$0.isSubscribed }
    }

    var canWriteToAppleCalendar: Bool {
        calendarIntegrationEnabled && calendarAccessStatus == .authorized && !writableSystemCalendars.isEmpty
    }

    /// Normalized `(start, end)` for storage: all-day spans become `[startDay, startOf(endDay + 1))`.
    private func normalizedBounds(start: Date, end: Date, isAllDay: Bool) -> Result<(Date, Date), HardEventInputError> {
        if isAllDay {
            guard let range = CalendarGapEngine.validatedAllDayRange(start: start, end: end, calendar: calendar) else {
                return .failure(.init(message: "结束日期不能早于开始日期。"))
            }
            let bounds = CalendarGapEngine.localAllDayStorageBounds(for: range, calendar: calendar)
            return .success((bounds.start, bounds.end))
        }
        guard end >= start else { return .failure(.init(message: "结束时间不能早于开始时间。")) }
        return .success((start, end))
    }

    struct HardEventInputError: Error {
        let message: String
    }

    /// Adds a hard event to LabForge (`toAppleCalendar == false`) or to the preferred writable Apple calendar.
    /// Returns an error message on failure (also shown as a toast), `nil` on success.
    @discardableResult
    func addHardEvent(title: String, location: String = "", start: Date, end: Date, isAllDay: Bool = false,
                      toAppleCalendar: Bool = false) -> String? {
        guard toAppleCalendar else {
            return addManualHardEvent(title: title, startTime: start, endTime: end, isAllDay: isAllDay, location: location)
        }
        guard canWriteToAppleCalendar else {
            return fail("Apple 日历同步未开启或已失去权限，可改为仅保存在 LabForge，或前往设置重新授权。")
        }
        do {
            let created = try calendarService.createEvent(title: title, location: location, start: start, end: end,
                                                          isAllDay: isAllDay,
                                                          preferredCalendarID: data.settings.defaultWriteCalendarID)
            refreshCalendarSync()
            play(.success)
            show(created.calendarTitle.isEmpty ? "已添加到 Apple 日历。" : "已添加到 Apple 日历「\(created.calendarTitle)」。", .success)
            return nil
        } catch {
            refreshCalendarSync()
            return fail(error.localizedDescription)
        }
    }

    @discardableResult
    func addManualHardEvent(title: String, startTime: Date, endTime: Date, isAllDay: Bool = false,
                            location: String = "") -> String? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fail("请先写下日程名称。") }
        let bounds: (Date, Date)
        switch normalizedBounds(start: startTime, end: endTime, isAllDay: isAllDay) {
        case .success(let b): bounds = b
        case .failure(let e): return fail(e.message)
        }
        let event = HardEvent(title: trimmed, startTime: bounds.0, endTime: bounds.1, isAllDay: isAllDay,
                              location: location.trimmingCharacters(in: .whitespacesAndNewlines), source: .manual)
        if let error = commitPlanningResult({ $0.manualEvents.append(event) }) { return fail(error) }
        updateIdleClock()
        play(.selection)
        show("已添加硬日程。", .success)
        return nil
    }

    @discardableResult
    func updateManualHardEvent(id: String, title: String, startTime: Date, endTime: Date, isAllDay: Bool,
                               location: String) -> String? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fail("请先写下日程名称。") }
        let bounds: (Date, Date)
        switch normalizedBounds(start: startTime, end: endTime, isAllDay: isAllDay) {
        case .success(let b): bounds = b
        case .failure(let e): return fail(e.message)
        }
        guard data.manualEvents.contains(where: { $0.id == id }) else { return fail("找不到这条硬日程，可能已被删除。") }
        let place = location.trimmingCharacters(in: .whitespacesAndNewlines)
        if let error = commitPlanningResult({ d in
            guard let i = d.manualEvents.firstIndex(where: { $0.id == id }) else { return }
            d.manualEvents[i].title = trimmed
            d.manualEvents[i].isAllDay = isAllDay
            d.manualEvents[i].startTime = bounds.0
            d.manualEvents[i].endTime = bounds.1
            d.manualEvents[i].location = place
        }) { return fail(error) }
        updateIdleClock()
        show("已保存修改。", .success)
        return nil
    }

    /// Edits a manual event or a writable Apple Calendar event (single occurrence). ICS events are read-only.
    @discardableResult
    func updateHardEvent(_ event: HardEvent, title: String, location: String, start: Date, end: Date,
                         isAllDay: Bool) -> String? {
        switch event.source {
        case .icsSubscription:
            return fail("课表订阅中的日程为只读，请在原日历中修改。")
        case .manual:
            return updateManualHardEvent(id: event.id, title: title, startTime: start, endTime: end,
                                         isAllDay: isAllDay, location: location)
        case .systemCalendar:
            guard event.canEdit else {
                return fail(IOSCalendarSyncService.CalendarWriteError.readOnlyCalendar(event.calendarTitle).localizedDescription)
            }
            do {
                _ = try calendarService.updateEvent(event, title: title, location: location, start: start, end: end,
                                                    isAllDay: isAllDay)
                refreshCalendarSync()
                show("已同步修改到 Apple 日历。", .success)
                return nil
            } catch {
                refreshCalendarSync()
                return fail(error.localizedDescription)
            }
        }
    }

    /// Deletes a manual event or a writable Apple Calendar event (single occurrence). ICS events are read-only.
    @discardableResult
    func deleteHardEvent(_ event: HardEvent) -> String? {
        switch event.source {
        case .icsSubscription:
            return fail("课表订阅中的日程为只读，请在原日历中删除。")
        case .manual:
            guard data.manualEvents.contains(where: { $0.id == event.id }) else { return fail("找不到这条硬日程，可能已被删除。") }
            if let error = commitPlanningResult({ $0.manualEvents.removeAll { $0.id == event.id } }) { return fail(error) }
            updateIdleClock()
            show("已删除这条硬日程。", .info)
            return nil
        case .systemCalendar:
            guard event.canEdit else {
                return fail(IOSCalendarSyncService.CalendarWriteError.readOnlyCalendar(event.calendarTitle).localizedDescription)
            }
            do {
                try calendarService.deleteEvent(event)
                refreshCalendarSync()
                show("已从 Apple 日历删除。", .info)
                return nil
            } catch {
                refreshCalendarSync()
                return fail(error.localizedDescription)
            }
        }
    }

    private func fail(_ message: String) -> String {
        play(.warning)
        show(message, .error)
        return message
    }

    // MARK: Apple Calendar (EventKit)

    var calendarStatusText: String {
        guard calendarIntegrationEnabled else { return "未开启 · 开启后读取今日与近 7 天的固定日程，自动计算专注空档。" }
        return calendarAccessStatus.description
    }

    /// Preferred Apple calendar for new hard events; `""` follows the system default calendar.
    var defaultWriteCalendarID: String {
        get { data.settings.defaultWriteCalendarID }
        set {
            guard newValue != data.settings.defaultWriteCalendarID else { return }
            updateSettings { $0.defaultWriteCalendarID = newValue }
        }
    }

    func isCalendarSelected(id: String) -> Bool { data.settings.selectedCalendarIDs.contains(id) }

    /// Re-reads authorization, the calendar list and today + 7 days of system events (never persisted).
    func refreshCalendarSync() {
        let status = calendarService.currentStatus()
        if calendarAccessStatus != status { calendarAccessStatus = status }
        guard data.settings.calendarIntegrationEnabled, status == .authorized else {
            if !systemEvents.isEmpty { systemEvents = [] }
            if status != .authorized, !systemCalendars.isEmpty { systemCalendars = [] }
            updateIdleClock()
            return
        }
        let calendars = calendarService.fetchCalendars()
        if calendars != systemCalendars { systemCalendars = calendars }
        let events = calendarService.fetchEvents(from: now, days: Self.upcomingDayCount + 1,
                                                 calendarIDs: data.settings.selectedCalendarIDs, calendar: calendar)
        if events != systemEvents { systemEvents = events }
        updateIdleClock()
    }

    /// Requests full EventKit access (iOS 17 API), then refreshes.
    func requestCalendarAccess() {
        calendarRequestTask?.cancel()
        calendarRequestTask = Task { [weak self] in
            guard let self else { return }
            let status = await self.calendarService.requestAccess()
            guard !Task.isCancelled else { return }
            self.calendarRequestTask = nil
            self.calendarAccessStatus = status
            guard self.data.settings.calendarIntegrationEnabled else { return }
            if status == .authorized {
                self.refreshCalendarSync()
                let count = self.todayHardEvents.filter { $0.source == .systemCalendar }.count
                let today = count > 0 ? "今日 \(count) 个固定日程" : "今天暂无固定日程"
                let mode = self.writableSystemCalendars.isEmpty ? "（暂无可写日历，仅读取）" : "，可直接在这里增删改硬日程"
                self.play(.success)
                self.show("已连接 Apple 日历 · \(today)\(mode)。", .success)
            } else {
                self.updateSettings { $0.calendarIntegrationEnabled = false }
                self.refreshCalendarSync()
                self.play(.warning)
                self.show(status.description, .error)
            }
        }
    }

    /// Saves the toggle; enabling requests access and reverts the toggle when it is not granted.
    func setCalendarIntegrationEnabled(_ enabled: Bool) {
        guard updateSettings({ $0.calendarIntegrationEnabled = enabled }) else { return }
        calendarRequestTask?.cancel()
        calendarRequestTask = nil
        guard enabled else {
            refreshCalendarSync()
            show("已断开 Apple 日历，手动硬日程仍会保留。", .info)
            return
        }
        requestCalendarAccess()
    }

    /// Adds / removes a system calendar from the read set (empty = all personal calendars).
    func toggleSelectedCalendar(id: String) {
        var ids = data.settings.selectedCalendarIDs
        if let i = ids.firstIndex(of: id) { ids.remove(at: i) } else { ids.append(id) }
        guard updateSettings({ $0.selectedCalendarIDs = ids }) else { return }
        play(.selection)
        refreshCalendarSync()
    }

    // MARK: ICS subscriptions — derived

    /// Background syncs skip feeds refreshed within this window.
    static let icsStaleInterval: TimeInterval = 60 * 60
    /// Periodic check interval while the app stays in the foreground with enabled subscriptions.
    static let icsPeriodicCheckIntervalSeconds: Int = 15 * 60

    var icsSubscriptions: [CalendarSubscription] { data.settings.icsSubscriptions }

    var enabledICSSubscriptions: [CalendarSubscription] { icsSubscriptions.filter(\.isEnabled) }

    var isAnyICSSubscriptionSyncing: Bool { enabledICSSubscriptions.contains { icsSyncStates[$0.id] == .syncing } }

    func icsSyncState(for id: UUID) -> IOSICSSyncState { icsSyncStates[id] ?? .idle }

    /// Display title: custom name → parsed `X-WR-CALNAME` → host.
    func icsDisplayName(for subscription: CalendarSubscription) -> String {
        if !subscription.name.isEmpty { return subscription.name }
        if let name = validICSFeed(for: subscription)?.calendarName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !name.isEmpty { return name }
        return subscription.effectiveName
    }

    /// Cached events of every enabled subscription whose cache still matches its URL (current display name applied).
    var icsSubscribedEvents: [HardEvent] {
        var out: [HardEvent] = []
        for sub in enabledICSSubscriptions {
            guard let feed = validICSFeed(for: sub) else { continue }
            let title = icsDisplayName(for: sub)
            for var event in feed.events where event.source == .icsSubscription {
                if event.calendarTitle != title { event.calendarTitle = title }
                out.append(event)
            }
        }
        return out
    }

    private func validICSFeed(for sub: CalendarSubscription) -> IOSICSSubscriptionService.CachedSubscriptionFeed? {
        guard let feed = icsCachedFeeds[sub.id],
              feed.urlString == CalendarSubscription.canonicalURLKey(sub.urlString) else { return nil }
        return feed
    }

    // MARK: ICS subscriptions — CRUD

    /// Adds and immediately syncs a subscription. Returns a friendly error message on failure.
    func addICSSubscription(url rawURL: String, name rawName: String = "") -> String? {
        guard let normalized = CalendarSubscription.normalizeURL(rawURL) else {
            return rawURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "请先粘贴订阅链接。"
                : "链接格式无效：请粘贴以 https:// 或 webcal:// 开头的 .ics 订阅地址。"
        }
        if URL(string: normalized)?.scheme?.lowercased() == "http" {
            return "iOS 默认禁止明文 http:// 订阅（ATS 安全限制），请改用 https:// 或 webcal:// 链接。"
        }
        let key = CalendarSubscription.canonicalURLKey(normalized)
        guard !icsSubscriptions.contains(where: { CalendarSubscription.canonicalURLKey($0.urlString) == key }) else {
            return "这个订阅链接已经添加过了。"
        }
        guard icsSubscriptions.count < CalendarSubscription.maxSubscriptions else {
            return "最多支持添加 \(CalendarSubscription.maxSubscriptions) 个订阅日历。"
        }
        let sub = CalendarSubscription(name: rawName, urlString: normalized, isEnabled: true)
        guard updateSettings({ $0.icsSubscriptions.append(sub) }),
              icsSubscriptions.contains(where: { $0.id == sub.id }) else {
            return "保存订阅失败，请稍后重试。"
        }
        updateICSPeriodicRefresh()
        syncICSSubscription(id: sub.id, userInitiated: true)
        show("已添加订阅，正在同步课表…", .info)
        return nil
    }

    func toggleICSSubscriptionEnabled(id: UUID) {
        guard let sub = icsSubscriptions.first(where: { $0.id == id }) else { return }
        setICSSubscriptionEnabled(id: id, enabled: !sub.isEnabled)
    }

    func setICSSubscriptionEnabled(id: UUID, enabled: Bool) {
        guard let index = icsSubscriptions.firstIndex(where: { $0.id == id }),
              icsSubscriptions[index].isEnabled != enabled,
              updateSettings({ settings in
                  if let i = settings.icsSubscriptions.firstIndex(where: { $0.id == id }) {
                      settings.icsSubscriptions[i].isEnabled = enabled
                  }
              }) else { return }
        if enabled {
            if isICSStale(id: id, now: Date()) { syncICSSubscription(id: id) }
        } else {
            cancelICSSync(id: id)
        }
        play(.selection)
        updateICSPeriodicRefresh()
        updateIdleClock()
    }

    func renameICSSubscription(id: UUID, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let sub = icsSubscriptions.first(where: { $0.id == id }), sub.name != trimmed else { return }
        updateSettings { settings in
            if let i = settings.icsSubscriptions.firstIndex(where: { $0.id == id }) { settings.icsSubscriptions[i].name = trimmed }
        }
    }

    func removeICSSubscription(id: UUID) {
        guard icsSubscriptions.contains(where: { $0.id == id }),
              updateSettings({ $0.icsSubscriptions.removeAll { $0.id == id } }) else { return }
        icsSyncTasks[id]?.cancel()
        icsSyncTasks[id] = nil
        icsCachedFeeds[id] = nil
        icsSyncStates[id] = nil
        icsLastAttemptAt[id] = nil
        let snapshot = icsCachedFeeds
        let service = icsService
        Task {
            await service.removeRawICS(for: id)
            _ = await service.saveCache(snapshot, pruneRaw: true)
        }
        updateICSPeriodicRefresh()
        updateIdleClock()
        show("已移除该课表订阅。", .info)
    }

    // MARK: ICS subscriptions — sync

    /// Low-power periodic refresh while the scene is active and at least one subscription is enabled.
    func updateICSPeriodicRefresh() {
        guard isSceneActive, !enabledICSSubscriptions.isEmpty else {
            icsPeriodicRefreshTask?.cancel()
            icsPeriodicRefreshTask = nil
            return
        }
        guard icsPeriodicRefreshTask == nil else { return }
        icsPeriodicRefreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.icsPeriodicCheckIntervalSeconds))
                guard !Task.isCancelled, let self, self.isSceneActive else { return }
                self.syncAllICSSubscriptions(userInitiated: false, onlyIfStale: true)
            }
        }
    }

    /// Fetches one enabled subscription, cancelling any in-flight sync for the same id first.
    func syncICSSubscription(id: UUID, userInitiated: Bool = false) {
        guard let sub = icsSubscriptions.first(where: { $0.id == id }), sub.isEnabled else { return }
        icsSyncTasks[id]?.cancel()
        icsSyncStates[id] = .syncing
        let cached = validICSFeed(for: sub)
        let service = icsService
        icsSyncTasks[id] = Task { [weak self] in
            let result: Result<IOSICSSubscriptionService.FetchResult, any Error>
            do {
                result = .success(try await service.fetch(sub, cached: cached))
            } catch {
                result = .failure(error)
            }
            guard !Task.isCancelled, let self else { return }
            self.icsSyncTasks[id] = nil
            await self.finishICSSync(requested: sub, result: result, userInitiated: userInitiated)
        }
    }

    func syncAllICSSubscriptions(userInitiated: Bool = false, onlyIfStale: Bool = false) {
        let date = Date()
        for sub in enabledICSSubscriptions {
            if onlyIfStale {
                guard icsSyncStates[sub.id] != .syncing, isICSStale(id: sub.id, now: date) else { continue }
            }
            syncICSSubscription(id: sub.id, userInitiated: userInitiated)
        }
    }

    /// Re-expands local raw `.ics` snapshots when the day or time zone changed (works offline).
    func reparseCachedICSFeedsIfNeeded() {
        let currentDayKey = CalendarDayHelper.dateKey(for: now, calendar: calendar)
        let currentTZID = TimeZone.current.identifier
        let service = icsService
        let referenceNow = now
        for sub in enabledICSSubscriptions {
            guard icsSyncStates[sub.id] != .syncing,
                  let cached = validICSFeed(for: sub),
                  cached.parsedDayKey != currentDayKey || cached.parsedTimeZoneID != currentTZID else { continue }
            let id = sub.id
            icsSyncTasks[id]?.cancel()
            icsSyncTasks[id] = Task { [weak self] in
                let rebuilt = try? await service.reparseLocalFeed(cached, subscription: sub, now: referenceNow)
                guard !Task.isCancelled, let self else { return }
                self.icsSyncTasks[id] = nil
                guard let rebuilt,
                      let current = self.icsSubscriptions.first(where: { $0.id == id }), current.isEnabled,
                      CalendarSubscription.canonicalURLKey(current.urlString) == cached.urlString else { return }
                self.icsCachedFeeds[id] = rebuilt
                let saved = await service.saveCache(self.icsCachedFeeds, pruneRaw: false)
                self.icsSyncStates[id] = .synced(rebuilt.lastSyncedAt, rebuilt.events.count, cached: saved)
                self.updateIdleClock()
            }
        }
    }

    /// Loads `ics-cache.json` at launch (pruning disk only if `records.json` loaded cleanly), then refreshes.
    func loadICSSubscriptionCache(storeLoadedCleanly: Bool) {
        let loaded = icsService.loadCacheSync()
        let feeds = prunedICSFeeds(loaded)
        icsCachedFeeds = feeds
        icsSyncStates = feeds.mapValues { .synced($0.lastSyncedAt, $0.events.count, cached: true) }
        if storeLoadedCleanly && feeds.count != loaded.count {
            let service = icsService
            Task { _ = await service.saveCache(feeds, pruneRaw: true) }
        }
        updateICSPeriodicRefresh()
        reparseCachedICSFeedsIfNeeded()
        syncAllICSSubscriptions(userInitiated: false, onlyIfStale: false)
    }

    /// After a backup overwrite or a synced subscription change: drop in-flight syncs, prune mismatched caches, re-sync.
    func reloadICSSubscriptionsAfterRestore() {
        cancelAllICSSyncTasks()
        icsLastAttemptAt.removeAll()
        let loaded = icsService.loadCacheSync()
        let feeds = prunedICSFeeds(icsCachedFeeds.merging(loaded) { current, _ in current })
        icsCachedFeeds = feeds
        icsSyncStates = feeds.mapValues { .synced($0.lastSyncedAt, $0.events.count, cached: true) }
        let service = icsService
        Task { _ = await service.saveCache(feeds, pruneRaw: true) }
        updateICSPeriodicRefresh()
        updateIdleClock()
        syncAllICSSubscriptions(userInitiated: false, onlyIfStale: false)
    }

    func cancelAllICSSyncTasks() {
        icsPeriodicRefreshTask?.cancel()
        icsPeriodicRefreshTask = nil
        for task in icsSyncTasks.values { task.cancel() }
        icsSyncTasks.removeAll()
        for (id, state) in icsSyncStates where state == .syncing { icsSyncStates[id] = restingICSState(for: id) }
    }

    private func cancelICSSync(id: UUID) {
        icsSyncTasks[id]?.cancel()
        icsSyncTasks[id] = nil
        if icsSyncStates[id] == .syncing { icsSyncStates[id] = restingICSState(for: id) }
    }

    private func restingICSState(for id: UUID) -> IOSICSSyncState {
        guard let feed = icsCachedFeeds[id] else { return .idle }
        return .synced(feed.lastSyncedAt, feed.events.count, cached: true)
    }

    /// Never synced, or last success older than an hour; failures back off for 5 minutes.
    private func isICSStale(id: UUID, now date: Date) -> Bool {
        if case .failed = icsSyncStates[id], let attempt = icsLastAttemptAt[id],
           date.timeIntervalSince(attempt) < 5 * 60, date >= attempt { return false }
        guard let feed = icsCachedFeeds[id] else { return true }
        let age = date.timeIntervalSince(feed.lastSyncedAt)
        return age >= Self.icsStaleInterval || age < 0
    }

    private func prunedICSFeeds(_ feeds: [UUID: IOSICSSubscriptionService.CachedSubscriptionFeed])
        -> [UUID: IOSICSSubscriptionService.CachedSubscriptionFeed] {
        var out: [UUID: IOSICSSubscriptionService.CachedSubscriptionFeed] = [:]
        for sub in icsSubscriptions {
            if let feed = feeds[sub.id], feed.subscriptionID == sub.id,
               feed.urlString == CalendarSubscription.canonicalURLKey(sub.urlString) {
                out[sub.id] = feed
            }
        }
        return out
    }

    private func finishICSSync(requested: CalendarSubscription,
                               result: Result<IOSICSSubscriptionService.FetchResult, any Error>,
                               userInitiated: Bool) async {
        let id = requested.id
        icsLastAttemptAt[id] = Date()
        let requestedKey = CalendarSubscription.canonicalURLKey(requested.urlString)
        func currentMatching() -> CalendarSubscription? {
            icsSubscriptions.first { $0.id == id && $0.isEnabled && CalendarSubscription.canonicalURLKey($0.urlString) == requestedKey }
        }
        guard let current = currentMatching() else {
            if icsSyncStates[id] == .syncing { icsSyncStates[id] = restingICSState(for: id) }
            return
        }

        switch result {
        case .success(.updated(let feed, let rawData)):
            icsCachedFeeds[id] = feed
            let snapshot = icsCachedFeeds
            let service = icsService
            var rawSaved = true
            if let rawData { rawSaved = await service.saveRawICS(rawData, for: id) }
            let cacheSaved = await service.saveCache(snapshot, pruneRaw: false)
            guard let stillCurrent = currentMatching() else { return }
            let fullyCached = rawSaved && cacheSaved
            icsSyncStates[id] = .synced(feed.lastSyncedAt, feed.events.count, cached: fullyCached)
            updateIdleClock()
            if userInitiated {
                let title = icsDisplayName(for: stillCurrent)
                show(fullyCached ? "已同步「\(title)」（共 \(feed.events.count) 场日程）"
                                 : "已拉取「\(title)」（共 \(feed.events.count) 场），但本地离线缓存写入失败。",
                     fullyCached ? .success : .info)
            }

        case .success(.notModified(let syncedAt, let etag, let lastModified)):
            guard var feed = icsCachedFeeds[id] else {
                icsSyncStates[id] = .idle
                return
            }
            feed.lastSyncedAt = syncedAt
            feed.etag = etag
            feed.lastModified = lastModified
            icsCachedFeeds[id] = feed
            let cacheSaved = await icsService.saveCache(icsCachedFeeds, pruneRaw: false)
            guard let stillCurrent = currentMatching() else { return }
            icsSyncStates[id] = .synced(syncedAt, feed.events.count, cached: cacheSaved)
            if userInitiated { show("「\(icsDisplayName(for: stillCurrent))」已是最新（共 \(feed.events.count) 场日程）", .info) }

        case .failure(let error):
            if IOSICSSubscriptionService.isCancellation(error) {
                icsSyncStates[id] = restingICSState(for: id)
                return
            }
            // Keep the cached events (offline resilience); only the status reflects the failure.
            icsSyncStates[id] = .failed(error.localizedDescription)
            if userInitiated { show("「\(icsDisplayName(for: current))」同步失败：\(error.localizedDescription)", .error) }
        }
    }
}
