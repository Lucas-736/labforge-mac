import AppKit
import Foundation
import LabForgeCore

/// v1.2 planning: Peak 4 Hours, daily focus (≤ 3 core tasks), Eisenhower matrix, time boxes,
/// reflections, spark notes and the new settings. All writes go through `commitPlanning`
/// (write-before-mutate) or `mutatePlanningDebounced` (text fields).
extension LabForgeViewModel {

    // MARK: Peak 4 Hours

    /// Four `0...1` block fills of today's focus against the daily target.
    var peakBlockFractions: [Double] {
        TaskPlanningEngine.peakBlockFillFractions(todaySeconds: todayTotalSeconds, dailyTargetSeconds: dailyTargetSeconds)
    }

    var hasEarnedGuiltFreePlay: Bool {
        TaskPlanningEngine.hasEarnedGuiltFreePlay(todaySeconds: todayTotalSeconds, dailyTargetSeconds: dailyTargetSeconds,
                                                  dailyFocusTasks: dailyFocusTasks)
    }

    /// "巅峰 4 小时" when the target is the default 4h, otherwise e.g. "每日目标 6.0h".
    var peakTargetLabel: String {
        abs(dailyTargetSeconds - 4 * 3600) < 1 ? "巅峰 4 小时" : "每日目标 \(DurationFormatter.shortHours(dailyTargetSeconds))"
    }

    // MARK: Gentle wake prompt

    var shouldShowGentleWakePrompt: Bool {
        data.settings.gentleWakePromptEnabled && !isActive && restEnd == nil && todaySessions.isEmpty
            && dismissedWakePromptDayKey != todayKey
    }

    // MARK: Task queries

    var dailyFocusTasks: [TaskItem] {
        TaskPlanningEngine.dailyFocusTasks(in: data.tasks, forDateKey: todayKey)
    }

    var canAddDailyFocus: Bool {
        TaskPlanningEngine.canAddDailyFocus(in: data.tasks, forDateKey: todayKey)
    }

    var plannedTasksToday: [TaskItem] {
        TaskPlanningEngine.plannedTasks(in: data.tasks, forDateKey: todayKey)
    }

    /// Today's planned tasks that are neither in the 3 core tasks nor assigned to a time box.
    var unslottedTodayTasks: [TaskItem] {
        plannedTasksToday.filter { !$0.isDailyFocus && $0.timeBox == nil }
    }

    var carryOverCandidates: [TaskItem] {
        TaskPlanningEngine.carryOverCandidates(in: data.tasks, beforeDateKey: todayKey)
    }

    /// The most recent "明天醒来第一件小事" from the last few days (hidden once dismissed).
    var latestTomorrowFirstStep: (dateKey: String, step: String)? {
        guard let latest = TaskPlanningEngine.latestTomorrowFirstStep(in: data.dailyReflections, beforeDateKey: todayKey),
              latest.dateKey != dismissedFirstStepDateKey else { return nil }
        let cutoff = calendar.date(byAdding: .day, value: -3, to: now).map { CalendarDayHelper.dateKey(for: $0, calendar: calendar) } ?? ""
        return latest.dateKey >= cutoff ? latest : nil
    }

    var unresolvedSparkNotes: [SparkNote] {
        TaskPlanningEngine.unresolvedSparkNotes(in: data.sparkNotes)
    }

    /// Newest first.
    var allSparkNotes: [SparkNote] {
        data.sparkNotes.sorted { $0.createdAt > $1.createdAt }
    }

    func tasks(in quadrant: EisenhowerQuadrant, includeCompleted: Bool = false) -> [TaskItem] {
        TaskPlanningEngine.matrixTasks(in: data.tasks, quadrant: quadrant, includeCompleted: includeCompleted)
    }

    func timeBoxTasks(in slot: TimeBoxSlot) -> [TaskItem] {
        TaskPlanningEngine.timeBoxTasks(in: data.tasks, slot: slot, forDateKey: todayKey)
    }

    func task(id: UUID) -> TaskItem? {
        data.tasks.first { $0.id == id }
    }

    // MARK: Task CRUD

    private static let dailyFocusFullMessage = "今日正事最多 3 件，先把眼前的做完，其余放进矩阵就好。"

    /// Adds a task. When `addToToday` is set but 3 core tasks already exist, the task still lands
    /// in the matrix and a friendly toast explains why. Returns the stored task.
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
        if next.isDailyFocus && !(current.isDailyFocus && current.plannedDateKey == todayKey) {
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
        if !celebrateIfEarned(before: before), completed {
            playChime()
            show("完成「\(t.trimmedTitle)」，又往前推了一步。", .success)
        }
    }

    /// Pins (≤ 3) or unpins a task from today's core focus.
    func setDailyFocus(id: UUID, _ pinned: Bool) {
        guard var t = task(id: id) else { return }
        if pinned {
            guard !(t.isDailyFocus && t.plannedDateKey == todayKey) else { return }
            guard canAddDailyFocus else {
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
        if replaceTask(t) { show(pinned ? "已加入今日正事。" : "已移出今日正事，仍保留在矩阵中。", .info) }
    }

    func moveTask(id: UUID, to quadrant: EisenhowerQuadrant) {
        guard var t = task(id: id), t.quadrant != quadrant else { return }
        t.quadrant = quadrant
        t.updatedAt = Date()
        if replaceTask(t) { show("已移到「Q\(quadrant.sortOrder + 1) \(quadrant.title)」。", .info) }
    }

    /// Assigns a task to one of today's time boxes (or clears it). Enforces today's 3-core-task cap.
    func setTimeBox(id: UUID, _ slot: TimeBoxSlot?) {
        guard var t = task(id: id), t.timeBox != slot || (slot != nil && t.plannedDateKey != todayKey) else { return }
        var demotedFromCore = false
        t.timeBox = slot
        if let slot {
            if t.isDailyFocus && t.plannedDateKey != todayKey && !canAddDailyFocus {
                t.isDailyFocus = false
                demotedFromCore = true
            }
            t.plannedDateKey = todayKey
            t.updatedAt = Date()
            if replaceTask(t), demotedFromCore {
                show("今日正事已满 3 件，已放入「\(slot.title)」时间盒（保留在今日计划）。", .info)
            }
            return
        } else if !t.isDailyFocus {
            t.plannedDateKey = nil
        }
        t.updatedAt = Date()
        replaceTask(t)
    }

    func deleteTask(id: UUID) {
        guard let t = task(id: id) else { return }
        guard commitPlanning({ $0.tasks.removeAll { $0.id == id } }) else { return }
        show("已删除「\(t.trimmedTitle)」。", .info)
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
        let ok = commitPlanning { data in
            for c in candidates {
                guard let i = data.tasks.firstIndex(where: { $0.id == c.id }) else { continue }
                data.tasks[i].plannedDateKey = key
                data.tasks[i].isDailyFocus = room > 0
                if room > 0 { room -= 1; pinnedCount += 1 }
                data.tasks[i].updatedAt = date
            }
        }
        guard ok else { return }
        show(pinnedCount == candidates.count ? "已把 \(pinnedCount) 件延续到今天。"
             : "已延续 \(pinnedCount) 件为今日正事，其余 \(candidates.count - pinnedCount) 件放入今日计划。", .success)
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

    // MARK: Long-task breakdown

    /// Splits a long task into focus rounds (e.g. 2h → 45m + 45m + 30m), replacing its substeps.
    func splitTask(id: UUID, totalMinutes: Int, blockMinutes: Int, replaceExisting: Bool = true) {
        guard var t = task(id: id) else { return }
        let rounds = TaskPlanningEngine.splitIntoBlocks(totalMinutes: totalMinutes, blockMinutes: blockMinutes)
        guard !rounds.isEmpty else { return }
        t.estimatedTotalMinutes = totalMinutes
        t.suggestedMinutes = min(blockMinutes, TaskItem.suggestedMinutesRange.upperBound)
        if replaceExisting || t.substeps.isEmpty {
            t.substeps = rounds
        } else {
            t.substeps = Array((t.substeps + rounds).prefix(TaskItem.maxSubsteps))
        }
        if t.isCompleted, t.substeps.contains(where: { !$0.isCompleted }) {
            t.isCompleted = false
            t.completedAt = nil
        }
        t.updatedAt = Date()
        let firstRoundID = t.substeps.first(where: { !$0.isCompleted })?.id
        let ok = commitPlanning { data in
            guard let i = data.tasks.firstIndex(where: { $0.id == id }) else { return }
            data.tasks[i] = t
            if let active = data.activeSession, active.focusTaskID == id,
               let sIdx = data.sessions.firstIndex(where: { $0.id == active.id }),
               let currentStepID = data.sessions[sIdx].focusSubstepID,
               !t.substeps.contains(where: { $0.id == currentStepID }) {
                data.sessions[sIdx].focusSubstepID = firstRoundID
                data.sessions[sIdx].updatedAt = Date()
            }
        }
        guard ok else { return }
        show("已拆成 \(rounds.count) 轮（\(Self.roundsSummary(rounds))），按节奏一轮轮推就好。", .success)
    }

    /// "45m + 45m + 30m".
    static func roundsSummary(_ steps: [TaskSubstep]) -> String {
        steps.map { "\($0.estimatedMinutes.map(String.init) ?? "?")m" }.joined(separator: " + ")
    }

    /// Focused seconds logged against `taskID` (the running session counts live via `now`).
    func loggedSeconds(for taskID: UUID) -> TimeInterval {
        TaskPlanningEngine.loggedSeconds(for: taskID, in: data.sessions, now: now)
    }

    /// Marks one round done after its focus block. Completes the whole task only when it was the last
    /// open round; otherwise encourages the next round without overstating progress.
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
            if t.isCompleted {
                replaceTask(t)
            } else {
                // Persist the substep first, then complete the task (celebration + toast live there).
                guard replaceTask(t) else { return }
                setTaskCompleted(id: taskID, true)
            }
            return
        }
        guard replaceTask(t) else { return }
        let remaining = t.substeps.filter { !$0.isCompleted }.count
        playChime()
        show("完成「\(title)」，还剩 \(remaining) 轮。\(toastSuffix)", .success)
    }

    func toggleSubstep(taskID: UUID, substepID: UUID) {
        guard var t = task(id: taskID), let i = t.substeps.firstIndex(where: { $0.id == substepID }) else { return }
        t.substeps[i].isCompleted.toggle()
        t.updatedAt = Date()
        replaceTask(t)
    }

    func renameSubstep(taskID: UUID, substepID: UUID, title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var t = task(id: taskID), let i = t.substeps.firstIndex(where: { $0.id == substepID }),
              t.substeps[i].title != trimmed else { return }
        t.substeps[i].title = trimmed
        t.updatedAt = Date()
        replaceTask(t)
    }

    func removeSubstep(taskID: UUID, substepID: UUID) {
        guard var t = task(id: taskID) else { return }
        t.substeps.removeAll { $0.id == substepID }
        t.updatedAt = Date()
        replaceTask(t)
    }

    @discardableResult
    private func replaceTask(_ t: TaskItem) -> Bool {
        commitPlanning { data in
            guard let i = data.tasks.firstIndex(where: { $0.id == t.id }) else { return }
            data.tasks[i] = t
        }
    }

    /// Celebrates the moment today's guilt-free rest is earned. Returns `true` if it celebrated.
    @discardableResult
    private func celebrateIfEarned(before: Bool) -> Bool {
        guard !before, hasEarnedGuiltFreePlay else { return false }
        playChime()
        celebrate(.checkIn)
        show("今日正事已赢 · 剩下时间安心去玩，零负罪感。", .success)
        return true
    }

    // MARK: Daily reflection (debounced)

    private func reflectionBinding(_ keyPath: WritableKeyPath<DailyReflection, String>) -> String {
        data.dailyReflections[todayKey]?[keyPath: keyPath] ?? ""
    }

    private func setReflection(_ keyPath: WritableKeyPath<DailyReflection, String>, _ value: String) {
        let key = todayKey
        guard reflectionBinding(keyPath) != value else { return }
        mutatePlanningDebounced { data in
            var r = data.dailyReflections[key] ?? DailyReflection(dateKey: key)
            r[keyPath: keyPath] = value
            r.dateKey = key
            r.updatedAt = Date()
            data.dailyReflections[key] = r
        }
    }

    var todayMorningIntention: String {
        get { reflectionBinding(\.morningIntention) }
        set { setReflection(\.morningIntention, newValue) }
    }

    var todayEveningReview: String {
        get { reflectionBinding(\.eveningReview) }
        set { setReflection(\.eveningReview, newValue) }
    }

    var todayTomorrowFirstStep: String {
        get { reflectionBinding(\.tomorrowFirstStep) }
        set { setReflection(\.tomorrowFirstStep, newValue) }
    }

    // MARK: Spark notes

    /// Adds a note. Returns `true` when saved.
    @discardableResult
    func addSparkNote(_ text: String, feedback: Bool = true) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let note = SparkNote(text: trimmed, createdAt: Date())
        guard commitPlanning({ $0.sparkNotes.append(note) }) else { return false }
        if feedback { show("已存入闪念便条", .success) }
        return true
    }

    /// Adds a note, returning an error message if persistence failed (`nil` on success).
    func addSparkNoteResult(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let note = SparkNote(text: trimmed, createdAt: Date())
        if let error = commitPlanningResult({ $0.sparkNotes.append(note) }) { return error }
        show("已存入闪念便条", .success)
        return nil
    }

    func resolveSparkNote(id: UUID) {
        guard data.sparkNotes.contains(where: { $0.id == id && !$0.isResolved }) else { return }
        let date = Date()
        commitPlanning { data in
            guard let i = data.sparkNotes.firstIndex(where: { $0.id == id }) else { return }
            data.sparkNotes[i].isResolved = true
            data.sparkNotes[i].resolvedAt = date
        }
    }

    func deleteSparkNote(id: UUID) {
        commitPlanning { $0.sparkNotes.removeAll { $0.id == id } }
    }

    /// Appends the note to today's research log and resolves it in a single atomic write.
    func appendSparkNoteToTodayLog(id: UUID) {
        guard let note = data.sparkNotes.first(where: { $0.id == id }) else { return }
        guard let sessionID = logSessionID else {
            show("今天开始专注后，才能并入今日日志。", .info)
            return
        }
        let text = note.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let date = Date()
        let ok = commitPlanning { data in
            guard let sessionIndex = data.sessions.firstIndex(where: { $0.id == sessionID }) else { return }
            let current = data.sessions[sessionIndex].notes
            data.sessions[sessionIndex].notes = current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "· \(text)"
                : current + "\n· \(text)"
            data.sessions[sessionIndex].updatedAt = date
            if let noteIndex = data.sparkNotes.firstIndex(where: { $0.id == id }) {
                data.sparkNotes[noteIndex].isResolved = true
                data.sparkNotes[noteIndex].resolvedAt = date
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
        let ok = commitPlanning { data in
            data.tasks.append(task)
            if let i = data.sparkNotes.firstIndex(where: { $0.id == id }) {
                data.sparkNotes[i].isResolved = true
                data.sparkNotes[i].resolvedAt = date
            }
        }
        if ok { show(addToToday ? "已加入今日正事。" : "已转入「Q\(quadrant.sortOrder + 1) \(quadrant.title)」。", .success) }
    }

    // MARK: v1.2 settings

    var weeklyFocusDaysTarget: Int {
        get { data.settings.weeklyFocusDaysTarget }
        set { updateSettings { $0.weeklyFocusDaysTarget = newValue } }
    }

    var defaultFocusMinutes: Int {
        get { data.settings.defaultFocusMinutes }
        set { updateSettings { $0.defaultFocusMinutes = newValue } }
    }

    var focusGuardEnabled: Bool {
        get { data.settings.focusGuardEnabled }
        set {
            guard updateSettings({ $0.focusGuardEnabled = newValue }) else { return }
            syncFocusGuard()
        }
    }

    var distractionAppBundleIDs: [String] {
        get { data.settings.distractionAppBundleIDs }
        set {
            var seen = Set<String>()
            let cleaned = newValue.filter { !$0.isEmpty && seen.insert($0).inserted }
            guard updateSettings({ $0.distractionAppBundleIDs = cleaned }) else { return }
            syncFocusGuard()
        }
    }

    func isDistractionApp(_ bundleID: String) -> Bool {
        data.settings.distractionAppBundleIDs.contains(bundleID)
    }

    func toggleDistractionApp(_ bundleID: String) {
        var ids = distractionAppBundleIDs
        if let i = ids.firstIndex(of: bundleID) { ids.remove(at: i) } else { ids.append(bundleID) }
        distractionAppBundleIDs = ids
    }

    var gentleWakePromptEnabled: Bool {
        get { data.settings.gentleWakePromptEnabled }
        set { updateSettings { $0.gentleWakePromptEnabled = newValue } }
    }

    static let maxGapMicroActions = 5

    /// Raw editable list (≤ 5); blank entries are kept while editing, trimmed in `effectiveGapMicroActions`.
    var gapMicroActions: [String] {
        get { data.settings.gapMicroActions }
        set {
            let limited = Array(newValue.prefix(Self.maxGapMicroActions))
            mutatePlanningDebounced { $0.settings.gapMicroActions = limited }
        }
    }

    var effectiveGapMicroActions: [String] {
        Array(data.settings.effectiveGapMicroActions.prefix(Self.maxGapMicroActions))
    }

    /// Starts a 15-minute focus on a gap micro action.
    func startGapMicroAction(_ action: String) {
        startFocus(mode: .fifteen, goalOverride: action)
    }

    // MARK: Navigation

    /// Brings the dashboard forward on a given tab.
    func openDashboard(tab: WorkbenchTab) {
        selectedTab = tab
        if let handler = showDashboardHandler { handler() } else { LabForgeAppDelegate.focusExistingDashboard() }
    }
}
