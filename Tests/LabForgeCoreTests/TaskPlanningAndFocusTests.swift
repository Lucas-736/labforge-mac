import Foundation
import Testing
@testable import LabForgeCore

private func task(_ title: String, quadrant: EisenhowerQuadrant = .importantNotUrgent, timeBox: TimeBoxSlot? = nil,
                  key: String? = nil, focus: Bool = false, done: Bool = false,
                  created: Date = d(2026, 3, 1, 9), updated: Date? = nil, id: UUID = UUID()) -> TaskItem {
    TaskItem(id: id, title: title, quadrant: quadrant, timeBox: timeBox, isCompleted: done,
             plannedDateKey: key, isDailyFocus: focus, createdAt: created, updatedAt: updated)
}

// MARK: - Models

@Suite struct FocusModelTests {
    @Test func timerModePresetsAndClamping() throws {
        #expect(FocusTimerMode.presets == [.countdown(minutes: 15), .countdown(minutes: 25), .countdown(minutes: 45), .openEnded])
        #expect(FocusTimerMode.presets.map(\.title) == ["15m 起步", "25m 番茄", "45m 深度", "自由"])
        #expect(FocusTimerMode.countdown(clamping: 0) == .countdown(minutes: 1))
        #expect(FocusTimerMode.countdown(clamping: 999) == .countdown(minutes: 180))
        #expect(FocusTimerMode.countdown(minutes: 500).minutes == 180)
        #expect(FocusTimerMode.openEnded.durationSeconds == nil && FocusTimerMode.fifteen.durationSeconds == 900.0)

        let enc = try JSONEncoder().encode([FocusTimerMode.pomodoro, .openEnded])
        #expect(try JSONDecoder().decode([FocusTimerMode].self, from: enc) == [.pomodoro, .openEnded])
        let raw = #"[{"kind":"countdown","minutes":999},{"kind":"countdown","minutes":-3},{"kind":"warp"},{}]"#
        #expect(try JSONDecoder().decode([FocusTimerMode].self, from: Data(raw.utf8))
                == [.countdown(minutes: 180), .countdown(minutes: 1), .openEnded, .openEnded])
    }

    @Test func quadrantAndSlotMetadata() throws {
        #expect(EisenhowerQuadrant.allCases.map(\.sortOrder) == [0, 1, 2, 3])
        #expect(EisenhowerQuadrant.allCases.map(\.shortTitle) == ["立即做", "巅峰主战场", "批次快清", "先放一边"])
        #expect(EisenhowerQuadrant.neither.title == "暂缓 / 清理" && EisenhowerQuadrant.urgentImportant.symbolName == "flame")
        #expect(TimeBoxSlot.allCases.map(\.title) == ["清醒高峰", "平稳执行", "晚间轻缓"])
        #expect(TimeBoxSlot.steadyExecution.symbolName == "hammer")
        #expect(try JSONDecoder().decode([EisenhowerQuadrant].self, from: Data(#"["neither","???"]"#.utf8)) == [.neither, .importantNotUrgent])
        #expect(try JSONDecoder().decode([TimeBoxSlot].self, from: Data(#"["eveningReview","nap"]"#.utf8)) == [.eveningReview, .peakCreativity])
    }

    @Test func taskClampingAndResilientDecoding() throws {
        #expect(TaskItem.maxSubsteps == 6)
        var t = TaskItem(title: "写引言", suggestedMinutes: 1, substeps: (0..<9).map { TaskSubstep(title: "\($0)") })
        #expect(t.suggestedMinutes == 5 && t.substeps.count == TaskItem.maxSubsteps)
        t.suggestedMinutes = 999
        t.substeps.append(TaskSubstep(title: "extra"))
        #expect(t.suggestedMinutes == 180 && t.substeps.count == 6)

        let id = UUID()
        let partial = #"{"id":"\#(id.uuidString)","title":"跑 qPCR","quadrant":"future","timeBox":"nap","category":"unknown","substeps":[{"title":"配体系"}],"plannedDateKey":"  "}"#
        let decoded = try LabPersistenceStore.makeDecoder().decode(TaskItem.self, from: Data(partial.utf8))
        #expect(decoded.id == id && decoded.title == "跑 qPCR")
        #expect(decoded.quadrant == .importantNotUrgent && decoded.timeBox == .peakCreativity && decoded.category == .experiment)
        #expect(decoded.suggestedMinutes == 15 && decoded.substeps.count == 1 && !decoded.substeps[0].isCompleted)
        #expect(decoded.plannedDateKey == nil && !decoded.isDailyFocus && !decoded.isCompleted)
        #expect(decoded.updatedAt == decoded.createdAt)

        let full = task("A", quadrant: .urgentImportant, timeBox: .eveningReview, key: "2026-03-02", focus: true, done: true)
        let enc = try LabPersistenceStore.makeEncoder().encode(full)
        #expect(try LabPersistenceStore.makeDecoder().decode(TaskItem.self, from: enc) == full)
    }

    @Test func reflectionAndSparkNoteDecoding() throws {
        let r = try LabPersistenceStore.makeDecoder().decode(DailyReflection.self, from: Data(#"{"tomorrowFirstStep":"读摘要"}"#.utf8))
        #expect(r.dateKey == "" && r.tomorrowFirstStep == "读摘要" && r.morningIntention.isEmpty && !r.isEmpty)
        #expect(DailyReflection(dateKey: "2026-03-01", eveningReview: "  ").isEmpty)
        let id = UUID()
        let n = try LabPersistenceStore.makeDecoder().decode(SparkNote.self, from: Data(#"{"id":"\#(id.uuidString)","text":"查抗体货号"}"#.utf8))
        #expect(n.id == id && n.text == "查抗体货号" && !n.isResolved && n.resolvedAt == nil)
    }
}

// MARK: - Settings & persistence

@Suite struct PeakFourHoursPersistenceTests {
    static let v11JSON = """
    {
      "schemaVersion" : 1,
      "sessions" : [
        {"id":"6F1C1D2E-0000-4000-8000-000000000001","startTime":"2026-01-01T01:00:00.000Z","endTime":"2026-01-01T04:00:00.000Z",
         "goal":"PCR","notes":"","isManualEntry":false,"category":"reading","createdAt":"2026-01-01T01:00:00.000Z","updatedAt":"2026-01-01T04:00:00.000Z"}
      ],
      "dailyGoals" : {},
      "settings" : {"appearanceMode":"light","dailyTargetHours":8,"weeklyTargetHours":40,"reminderEnabled":false,
                    "reminderHour":9,"reminderMinute":0,"launchAtLogin":false,"researcherName":"黄泽","hideDockIcon":false}
    }
    """

    @Test func newUserDefaults() {
        let s = LabSettings()
        #expect(s.dailyTargetHours == 4.0 && s.weeklyTargetHours == 20.0)
        #expect(s.weeklyFocusDaysTarget == 5 && s.defaultFocusMinutes == 15 && s.defaultFocusMode == .fifteen)
        #expect(s.quickCaptureShortcutEnabled && !s.focusGuardEnabled && s.distractionAppBundleIDs.isEmpty && s.gentleWakePromptEnabled)
        #expect(s.gapMicroActions == ["精读 1 篇论文摘要", "整理 3 条文献笔记", "推进 15 分钟核心草稿"])
        #expect(LabSettings.dailyTargetRange == 0.5...16.0 && LabSettings.weeklyFocusDaysRange == 1...7 && LabSettings.focusMinutesRange == 5...180)
    }

    @Test func v12Clamping() throws {
        var s = LabSettings(weeklyFocusDaysTarget: 9, defaultFocusMinutes: 1)
        #expect(s.weeklyFocusDaysTarget == 7 && s.defaultFocusMinutes == 5)
        s.weeklyFocusDaysTarget = 0
        s.defaultFocusMinutes = 500
        #expect(s.weeklyFocusDaysTarget == 1 && s.defaultFocusMinutes == 180)
        let raw = #"{"weeklyFocusDaysTarget":12,"defaultFocusMinutes":2,"gapMicroActions":["  "],"focusGuardEnabled":"yes"}"#
        let decoded = try JSONDecoder().decode(LabSettings.self, from: Data(raw.utf8))
        #expect(decoded.weeklyFocusDaysTarget == 7 && decoded.defaultFocusMinutes == 5 && !decoded.focusGuardEnabled)
        #expect(decoded.effectiveGapMicroActions == LabSettings.defaultGapMicroActions)
    }

    @Test func legacyJSONPreservesSavedTargetsAndFillsV12() throws {
        let store = LabPersistenceStore(fileURL: tempStoreURL())
        let data = try store.decodeImportedJSON(Data(Self.v11JSON.utf8))
        let s = data.settings
        #expect(s.dailyTargetHours == 8.0 && s.weeklyTargetHours == 40.0)
        #expect(s.researcherName == "黄泽" && !s.hideDockIcon)
        #expect(s.weeklyFocusDaysTarget == 5 && s.defaultFocusMinutes == 15 && s.quickCaptureShortcutEnabled && s.gentleWakePromptEnabled)
        #expect(data.tasks.isEmpty && data.dailyReflections.isEmpty && data.sparkNotes.isEmpty)
        #expect(data.sessions.count == 1 && data.sessions[0].category == .reading)
    }

    @Test func v12RoundTripOnDisk() throws {
        let url = tempStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = LabPersistenceStore(fileURL: url)
        let t = TaskItem(title: "推进讨论部分", quadrant: .urgentImportant, timeBox: .peakCreativity, category: .writing,
                         suggestedMinutes: 45, substeps: [TaskSubstep(title: "列提纲", isCompleted: true)],
                         plannedDateKey: "2026-03-02", isDailyFocus: true, createdAt: d(2026, 3, 1, 9))
        let data = LabStoreData(settings: LabSettings(weeklyFocusDaysTarget: 6, distractionAppBundleIDs: ["com.tencent.xinWeChat"]),
                                tasks: [t],
                                dailyReflections: ["2026-03-01": DailyReflection(dateKey: "2026-03-01", tomorrowFirstStep: "读一篇摘要", updatedAt: d(2026, 3, 1, 22))],
                                sparkNotes: [SparkNote(text: "查试剂", createdAt: d(2026, 3, 1, 10))])
        try store.save(data)
        #expect(try store.load() == data)
    }

    @Test func importRecognizesV12OnlyFiles() throws {
        let store = LabPersistenceStore(fileURL: tempStoreURL())
        #expect(try store.decodeImportedJSON(Data(#"{"tasks":[]}"#.utf8)) == LabStoreData())
        #expect(throws: LabStoreError.self) { try store.decodeImportedJSON(Data(#"{"foo":1}"#.utf8)) }
    }

    @Test func malformedPlanningEntriesAreSkippedAndReflectionKeysRepaired() throws {
        let id = UUID()
        let raw = """
        {"tasks":[{"title":"no id"},{"id":"\(id.uuidString)","title":"ok"}],
         "sparkNotes":[{"text":"no id"}],
         "dailyReflections":{"2026-03-01":{"dateKey":"wrong","tomorrowFirstStep":"x"},"2026-03-02":42}}
        """
        let data = try LabPersistenceStore(fileURL: tempStoreURL()).decodeImportedJSON(Data(raw.utf8))
        #expect(data.tasks.map(\.id) == [id])
        #expect(data.sparkNotes.isEmpty)
        #expect(Array(data.dailyReflections.keys) == ["2026-03-01"] && data.dailyReflections["2026-03-01"]?.dateKey == "2026-03-01")
    }

    @Test func duplicatePlanningIDsAreCollapsed() throws {
        let store = LabPersistenceStore(fileURL: tempStoreURL())
        let tid = UUID(), nid = UUID()
        let data = LabStoreData(
            tasks: [task("old", created: d(2026, 3, 1), updated: d(2026, 3, 1), id: tid),
                    task("other"),
                    task("new", created: d(2026, 3, 1), updated: d(2026, 3, 2), id: tid)],
            sparkNotes: [SparkNote(id: nid, text: "a", createdAt: d(2026, 3, 1), isResolved: true),
                         SparkNote(id: nid, text: "b", createdAt: d(2026, 3, 2))])
        let raw = try store.exportJSONData(from: data)
        let loaded = try store.decodeImportedJSON(raw)
        #expect(loaded.tasks.count == 2 && loaded.tasks[0].title == "new" && loaded.tasks[1].title == "other")
        #expect(loaded.sparkNotes.count == 1 && loaded.sparkNotes[0].text == "a")
    }

    @Test func mergePlanningCollections() {
        let store = LabPersistenceStore(fileURL: tempStoreURL())
        let shared = UUID(), olderImport = UUID(), noteA = UUID(), noteB = UUID()
        let existing = LabStoreData(
            tasks: [task("E-shared", created: d(2026, 3, 1), updated: d(2026, 3, 2), id: shared),
                    task("E-keep", created: d(2026, 3, 3), updated: d(2026, 3, 5), id: olderImport)],
            dailyReflections: [
                "2026-03-01": DailyReflection(dateKey: "2026-03-01", eveningReview: "E1", updatedAt: d(2026, 3, 1, 22)),
                "2026-03-02": DailyReflection(dateKey: "2026-03-02", eveningReview: "E2", updatedAt: d(2026, 3, 2, 23)),
            ],
            sparkNotes: [SparkNote(id: noteA, text: "A-open", createdAt: d(2026, 3, 1)),
                         SparkNote(id: noteB, text: "B-resolved", createdAt: d(2026, 3, 1), isResolved: true, resolvedAt: d(2026, 3, 2))])
        let newTask = task("I-new", created: d(2026, 3, 2))
        let imported = LabStoreData(
            tasks: [task("I-shared", created: d(2026, 3, 1), updated: d(2026, 3, 4), id: shared),
                    task("I-stale", created: d(2026, 3, 3), updated: d(2026, 3, 4), id: olderImport),
                    newTask],
            dailyReflections: [
                "2026-03-01": DailyReflection(dateKey: "2026-03-01", eveningReview: "I1", updatedAt: d(2026, 3, 2, 8)),
                "2026-03-02": DailyReflection(dateKey: "2026-03-02", eveningReview: "I2", updatedAt: d(2026, 3, 2, 21)),
                "2026-03-03": DailyReflection(dateKey: "2026-03-03", tomorrowFirstStep: "I3", updatedAt: d(2026, 3, 3, 21)),
            ],
            sparkNotes: [SparkNote(id: noteA, text: "A-resolved", createdAt: d(2026, 3, 1), isResolved: true),
                         SparkNote(id: noteB, text: "B-open-newer", createdAt: d(2026, 3, 5)),
                         SparkNote(text: "C", createdAt: d(2026, 3, 4))])

        let merged = store.merge(imported: imported, into: existing)
        #expect(merged.tasks.map(\.title) == ["I-shared", "I-new", "E-keep"]) // sorted by createdAt
        #expect(merged.tasks.contains(newTask))
        #expect(merged.dailyReflections.mapValues(\.eveningReview) == ["2026-03-01": "I1", "2026-03-02": "E2", "2026-03-03": ""])
        #expect(merged.dailyReflections["2026-03-03"]?.tomorrowFirstStep == "I3")
        #expect(merged.sparkNotes.map(\.text).sorted() == ["A-resolved", "B-resolved", "C"])
        #expect(merged.sparkNotes.last?.text == "C")
    }
}

// MARK: - Planning engine

@Suite struct TaskPlanningEngineTests {
    let today = "2026-03-02"

    @Test func dailyFocusCapAndOrdering() {
        let a = task("Q3", quadrant: .urgentNotImportant, key: today, focus: true, created: d(2026, 3, 2, 8))
        let b = task("Q1-done", quadrant: .urgentImportant, key: today, focus: true, done: true)
        let c = task("Q2-later", quadrant: .importantNotUrgent, key: today, focus: true, created: d(2026, 3, 2, 9))
        let e = task("Q2-earlier", quadrant: .importantNotUrgent, key: today, focus: true, created: d(2026, 3, 2, 7))
        let other = [task("not focus", key: today), task("other day", key: "2026-03-01", focus: true)]
        let tasks = [a, b, c] + other
        #expect(TaskPlanningEngine.dailyFocusTasks(in: tasks, forDateKey: today).map(\.title) == ["Q2-later", "Q3", "Q1-done"])
        #expect(!TaskPlanningEngine.canAddDailyFocus(in: tasks, forDateKey: today))
        #expect(TaskPlanningEngine.canAddDailyFocus(in: [a, c] + other, forDateKey: today))
        #expect(TaskPlanningEngine.dailyFocusTasks(in: [a, c, e], forDateKey: today).map(\.title) == ["Q2-earlier", "Q2-later", "Q3"])
        #expect(TaskPlanningEngine.maxDailyFocusTasks == 3)
    }

    @Test func matrixOrderingAndFilter() {
        let old = task("old", updated: d(2026, 3, 1))
        let new = task("new", updated: d(2026, 3, 3))
        let focus = task("focus", focus: true, updated: d(2026, 2, 1))
        let done = task("done", done: true, updated: d(2026, 3, 9))
        let q1 = task("q1", quadrant: .urgentImportant)
        let all = [old, new, focus, done, q1]
        #expect(TaskPlanningEngine.matrixTasks(in: all, quadrant: .importantNotUrgent).map(\.title) == ["focus", "new", "old"])
        #expect(TaskPlanningEngine.matrixTasks(in: all, quadrant: .importantNotUrgent, includeCompleted: true).map(\.title)
                == ["focus", "new", "old", "done"])
        #expect(TaskPlanningEngine.matrixTasks(in: all, quadrant: .urgentImportant).map(\.title) == ["q1"])
        #expect(TaskPlanningEngine.matrixTasks(in: all, quadrant: .neither).isEmpty)
    }

    @Test func timeBoxAndPlannedFiltering() {
        let peak = task("peak", timeBox: .peakCreativity, key: today)
        let peakFocus = task("peakFocus", timeBox: .peakCreativity, key: today, focus: true)
        let steady = task("steady", timeBox: .steadyExecution, key: today)
        let unboxed = task("unboxed", key: today)
        let otherDay = task("otherDay", timeBox: .peakCreativity, key: "2026-03-03")
        let undated = task("undated", timeBox: .peakCreativity)
        let all = [peak, peakFocus, steady, unboxed, otherDay, undated]
        #expect(TaskPlanningEngine.timeBoxTasks(in: all, slot: .peakCreativity, forDateKey: today).map(\.title) == ["peakFocus", "peak"])
        #expect(TaskPlanningEngine.timeBoxTasks(in: all, slot: .steadyExecution, forDateKey: today).map(\.title) == ["steady"])
        #expect(TaskPlanningEngine.timeBoxTasks(in: all, slot: .eveningReview, forDateKey: today).isEmpty)
        #expect(Set(TaskPlanningEngine.plannedTasks(in: all, forDateKey: today).map(\.title)) == ["peak", "peakFocus", "steady", "unboxed"])
    }

    @Test func carryOver() {
        let tasks = [
            task("yesterday", key: "2026-03-01", focus: true),
            task("lastWeek", key: "2026-02-23", focus: true),
            task("yesterdayDone", key: "2026-03-01", focus: true, done: true),
            task("yesterdayNotFocus", key: "2026-03-01"),
            task("today", key: today, focus: true),
            task("future", key: "2026-03-05", focus: true),
            task("noKey", focus: true),
            task("badKey", key: "someday", focus: true),
            task("emptyKey", key: "", focus: true),
        ]
        #expect(TaskPlanningEngine.carryOverCandidates(in: tasks, beforeDateKey: today).map(\.title) == ["lastWeek", "yesterday"])
        #expect(TaskPlanningEngine.isValidDateKey("2026-03-02") && !TaskPlanningEngine.isValidDateKey("2026-13-02") && !TaskPlanningEngine.isValidDateKey("2026-3-2"))
    }

    @Test func latestTomorrowFirstStep() {
        let reflections: [String: DailyReflection] = [
            "2026-02-27": DailyReflection(dateKey: "2026-02-27", tomorrowFirstStep: "旧的一步"),
            "2026-03-01": DailyReflection(dateKey: "2026-03-01", tomorrowFirstStep: "   "),
            "2026-02-28": DailyReflection(dateKey: "2026-02-28", tomorrowFirstStep: "  读 1 篇摘要 \n"),
            "2026-03-02": DailyReflection(dateKey: "2026-03-02", tomorrowFirstStep: "今天写的，留给明天"),
        ]
        let hit = TaskPlanningEngine.latestTomorrowFirstStep(in: reflections, beforeDateKey: today)
        #expect(hit?.dateKey == "2026-02-28" && hit?.step == "读 1 篇摘要")
        #expect(TaskPlanningEngine.latestTomorrowFirstStep(in: reflections, beforeDateKey: "2026-02-27") == nil)
        #expect(TaskPlanningEngine.latestTomorrowFirstStep(in: [:], beforeDateKey: today) == nil)
    }

    @Test func guiltFreePlay() {
        let target: TimeInterval = 4 * 3600
        let open = task("open", focus: true)
        let done = task("done", focus: true, done: true)
        #expect(TaskPlanningEngine.hasEarnedGuiltFreePlay(todaySeconds: target, dailyTargetSeconds: target, dailyFocusTasks: []))
        #expect(!TaskPlanningEngine.hasEarnedGuiltFreePlay(todaySeconds: target - 1, dailyTargetSeconds: target, dailyFocusTasks: []))
        #expect(!TaskPlanningEngine.hasEarnedGuiltFreePlay(todaySeconds: 3600, dailyTargetSeconds: target, dailyFocusTasks: [open, done]))
        #expect(TaskPlanningEngine.hasEarnedGuiltFreePlay(todaySeconds: 600, dailyTargetSeconds: target, dailyFocusTasks: [done, done]))
        #expect(!TaskPlanningEngine.hasEarnedGuiltFreePlay(todaySeconds: 99_999, dailyTargetSeconds: 0, dailyFocusTasks: []))
    }

    @Test func peakBlockFractions() {
        let target: TimeInterval = 4 * 3600
        #expect(TaskPlanningEngine.peakBlockFillFractions(todaySeconds: 0, dailyTargetSeconds: target) == [0, 0, 0, 0])
        #expect(TaskPlanningEngine.peakBlockFillFractions(todaySeconds: 900, dailyTargetSeconds: target) == [0.25, 0, 0, 0])
        #expect(TaskPlanningEngine.peakBlockFillFractions(todaySeconds: 2.5 * 3600, dailyTargetSeconds: target) == [1, 1, 0.5, 0])
        #expect(TaskPlanningEngine.peakBlockFillFractions(todaySeconds: 9 * 3600, dailyTargetSeconds: target) == [1, 1, 1, 1])
        #expect(TaskPlanningEngine.peakBlockFillFractions(todaySeconds: -5, dailyTargetSeconds: target) == [0, 0, 0, 0])
        #expect(TaskPlanningEngine.peakBlockFillFractions(todaySeconds: 3600, dailyTargetSeconds: 0) == [0, 0, 0, 0])
        #expect(TaskPlanningEngine.peakBlockFillFractions(todaySeconds: 3600, dailyTargetSeconds: target, blockCount: 0).isEmpty)
        #expect(TaskPlanningEngine.peakBlockFillFractions(todaySeconds: 3600, dailyTargetSeconds: target, blockCount: 2) == [0.5, 0])
    }

    @Test func sparkNotes() {
        let a = SparkNote(text: "a", createdAt: d(2026, 3, 1))
        let b = SparkNote(text: "b", createdAt: d(2026, 3, 2))
        let c = SparkNote(text: "c", createdAt: d(2026, 3, 3), isResolved: true)
        #expect(TaskPlanningEngine.unresolvedSparkNotes(in: [a, c, b]).map(\.text) == ["b", "a"])

        let now = d(2026, 3, 2, 10)
        let single = TaskPlanningEngine.convertSparkNoteToTask(SparkNote(text: "  查一下 CD8 抗体货号 \n"), now: now)
        #expect(single.title == "查一下 CD8 抗体货号" && single.notes.isEmpty)
        #expect(single.quadrant == .importantNotUrgent && single.category == .experiment && single.plannedDateKey == nil)
        #expect(!single.isDailyFocus && !single.isCompleted && single.createdAt == now && single.updatedAt == now && single.suggestedMinutes == 15)

        let multi = TaskPlanningEngine.convertSparkNoteToTask(SparkNote(text: "整理图 3\n换配色"), quadrant: .urgentImportant,
                                                             category: .writing, plannedDateKey: today, isDailyFocus: true, now: now)
        #expect(multi.title == "整理图 3" && multi.notes == "整理图 3\n换配色")
        #expect(multi.quadrant == .urgentImportant && multi.category == .writing && multi.plannedDateKey == today && multi.isDailyFocus)
    }
}

// MARK: - Heatmap, badges, weekly focus days

@Suite struct PeakFourHoursEngineTests {
    static let h: Double = 3600
    static let intensityCases: [(Double, Double, Int)] = [
        (900, 4 * h, 1),     // 15 minutes lights up
        (4 * h, 4 * h, 4),   // Peak 4 Hours reaches the top
        (2 * h, 8 * h, 2),   // 25% of 8h
        (1.9 * h, 8 * h, 1),
        (4.8 * h, 8 * h, 3), // 60% of 8h
        (0, 4 * h, 0),
        (Double.infinity, 4 * h, 0),
        (h, 0, 2),           // invalid target → 4h reference
        (h, -Double.infinity, 2),
        (4 * h, Double.nan, 4),
    ]

    @Test(arguments: intensityCases)
    func relativeIntensity(seconds: Double, target: Double, level: Int) {
        #expect(HeatmapBuilder.intensityLevel(forSeconds: seconds, dailyTargetSeconds: target) == level)
    }

    @Test func build365UsesTarget() {
        let now = d(2026, 1, 10, 15)
        let s = [session(d(2026, 1, 10, 9), d(2026, 1, 10, 13))] // 4h today
        #expect(HeatmapBuilder.build365Days(sessions: s, dailyGoals: [:], now: now, calendar: cal).last!.intensityLevel == 4)
        #expect(HeatmapBuilder.build365Days(sessions: s, dailyGoals: [:], now: now, calendar: cal,
                                            dailyTargetSeconds: 8 * 3600).last!.intensityLevel == 2)
    }

    @Test func gentleBadges() {
        let now = d(2026, 6, 30, 12)
        func eval(_ sessions: [LabSession]) -> [BadgeID: AchievementBadge] {
            Dictionary(uniqueKeysWithValues: BadgeEngine.evaluate(sessions: sessions, dailyGoals: [:], now: now, calendar: cal).map { ($0.id, $0) })
        }
        let short = eval([session(d(2026, 6, 1, 10), d(2026, 6, 1, 10, 10))])
        #expect(!short[.firstFifteen]!.isUnlocked && abs(short[.firstFifteen]!.progress - 2.0 / 3.0) < 1e-9)
        #expect(short[.firstFifteen]!.progressText == "10/15 分钟")

        let start = d(2026, 6, 2, 10)
        let b = eval([session(start, d(2026, 6, 2, 10, 15)), session(d(2026, 6, 3, 9), d(2026, 6, 3, 11))])
        #expect(b[.firstFifteen]!.isUnlocked && b[.firstFifteen]!.unlockedDate == start.addingTimeInterval(900))
        #expect(!b[.peakFourHours]!.isUnlocked && b[.peakFourHours]!.progress == 0.5)

        // Two sessions on one day adding to 4h.
        let p = eval([session(d(2026, 6, 4, 8), d(2026, 6, 4, 10)), session(d(2026, 6, 4, 14), d(2026, 6, 4, 16))])
        #expect(p[.peakFourHours]!.isUnlocked && p[.peakFourHours]!.unlockedDate == d(2026, 6, 4))
        #expect(!p[.eightHourDay]!.isUnlocked)
        #expect(BadgeEngine.metadata(.firstFifteen) == ("十五分钟破冰", "First 15 Minutes", "完成一次 15 分钟以上的专注", "timer"))
        #expect(BadgeEngine.metadata(.peakFourHours).symbol == "sun.max.fill")
        #expect(BadgeID.firstSpark.rawValue == "firstSpark" && BadgeID.logKeeper10.rawValue == "logKeeper10")
    }

    @Test func weeklyFocusDays() {
        var monday = cal
        monday.firstWeekday = 2
        let now = d(2026, 3, 5, 20) // Thursday
        let sessions = [hourOn(2026, 3, 2), hourOn(2026, 3, 3), hourOn(2026, 3, 4)]
        let p = InsightsEngine.weeklyProgress(sessions: sessions, weeklyTargetSeconds: 20 * 3600, now: now, calendar: monday,
                                              weeklyFocusDaysTarget: 5)
        #expect(p.activeDays == 3 && p.weeklyFocusDaysTarget == 5 && p.remainingFocusDays == 2 && abs(p.focusDaysProgress - 0.6) < 1e-9)
        let defaulted = InsightsEngine.weeklyProgress(sessions: sessions, weeklyTargetSeconds: 20 * 3600, now: now, calendar: monday)
        #expect(defaulted.weeklyFocusDaysTarget == 5)
        let met = InsightsEngine.weeklyProgress(sessions: sessions, weeklyTargetSeconds: 20 * 3600, now: now, calendar: monday,
                                                weeklyFocusDaysTarget: 2)
        #expect(met.remainingFocusDays == 0 && met.focusDaysProgress == 1.0)
        #expect(InsightsEngine.WeeklyProgress(weekStart: now, weekEnd: now, totalSeconds: 0, targetSeconds: 0, progress: 0,
                                              activeDays: 0, sessionCount: 0, previousWeekSeconds: 0, weeklyFocusDaysTarget: 99).weeklyFocusDaysTarget == 7)

        let obs = InsightsEngine.calmObservations(sessions: sessions, dailyTargetSeconds: 4 * 3600, weeklyTargetSeconds: 20 * 3600,
                                                  now: now, calendar: monday, weeklyFocusDaysTarget: 5)
        let weekly = obs.first { $0.id == "weekly-pace" }
        #expect(weekly?.detail.contains("专注日 3/5 天") == true)
        #expect(obs.count <= 3)
    }

    @Test func quoteLibraryIncludesPeakQuotes() {
        let ids = Set(QuoteLibrary.allQuotes.map(\.id))
        #expect(ids.count == QuoteLibrary.allQuotes.count)
        #expect(["lf-peak-four", "lf-fifteen", "lf-two-three", "lf-guilt-free"].allSatisfy(ids.contains))
    }
}

// MARK: - Stage D audit regressions

@Suite struct AuditRegressionTests {
    @Test func enforceDailyFocusCapOnMergeAndImport() throws {
        let store = LabPersistenceStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("cap-\(UUID()).json"))
        let day = "2026-12-03"
        let t1 = TaskItem(title: "Q1-A", quadrant: .urgentImportant, timeBox: .peakCreativity, plannedDateKey: day, isDailyFocus: true, createdAt: d(2026, 12, 3, 9))
        let t2 = TaskItem(title: "Q2-A", quadrant: .importantNotUrgent, timeBox: .peakCreativity, plannedDateKey: day, isDailyFocus: true, createdAt: d(2026, 12, 3, 10))
        let t3 = TaskItem(title: "Q2-B", quadrant: .importantNotUrgent, timeBox: .steadyExecution, plannedDateKey: day, isDailyFocus: true, createdAt: d(2026, 12, 3, 11))
        let t4 = TaskItem(title: "Q3-Overflow", quadrant: .urgentNotImportant, timeBox: .eveningReview, plannedDateKey: day, isDailyFocus: true, createdAt: d(2026, 12, 3, 12))

        let existing = LabStoreData(tasks: [t1, t2])
        let imported = LabStoreData(tasks: [t3, t4])
        let merged = store.merge(imported: imported, into: existing)
        let focus = TaskPlanningEngine.dailyFocusTasks(in: merged.tasks, forDateKey: day)
        #expect(focus.count == 3)
        #expect(focus.map(\.id) == [t1.id, t2.id, t3.id])
        let overflow = merged.tasks.first { $0.id == t4.id }!
        #expect(!overflow.isDailyFocus)
        #expect(overflow.plannedDateKey == day)
        #expect(overflow.timeBox == .eveningReview)

        let raw = try store.exportJSONData(from: LabStoreData(tasks: [t1, t2, t3, t4]))
        let decoded = try store.decodeImportedJSON(raw)
        #expect(TaskPlanningEngine.dailyFocusTasks(in: decoded.tasks, forDateKey: day).count == 3)
    }

    @Test func malformedTopLevelCollectionsRejectedAndSkippedCountReported() throws {
        let store = LabPersistenceStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("import-\(UUID()).json"))
        for bad in [#"{"tasks":"oops"}"#, #"{"sparkNotes":123}"#, #"{"dailyReflections":"bad"}"#, #"{"settings":"bad"}"#] {
            #expect(throws: LabStoreError.self) {
                _ = try store.decodeImportedJSON(Data(bad.utf8))
            }
        }
        let mixed = Data("""
        {
          "schemaVersion": 1,
          "tasks": [
            {"id":"11111111-1111-1111-1111-111111111111","title":"Valid"},
            {"title":"Missing ID"}
          ],
          "sparkNotes": [
            {"id":"22222222-2222-2222-2222-222222222222","text":"Valid note"},
            "bad-note"
          ]
        }
        """.utf8)
        let report = try store.decodeImportedJSONWithReport(mixed)
        #expect(report.data.tasks.count == 1)
        #expect(report.data.sparkNotes.count == 1)
        #expect(report.skippedEntries == 2)
    }

    @Test func activeSessionFocusMetadataRoundTripsAndLegacyDecodes() throws {
        let store = LabPersistenceStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("session-\(UUID()).json"))
        let start = d(2026, 12, 3, 14)
        let end = start.addingTimeInterval(25 * 60)
        let taskID = UUID()
        let active = LabSession(startTime: start, goal: "Focus", category: .writing,
                                plannedFocusMinutes: 25, plannedCountdownEnd: end, focusTaskID: taskID)
        let raw = try store.exportJSONData(from: LabStoreData(sessions: [active]))
        let decoded = try store.decodeImportedJSON(raw)
        let restored = try #require(decoded.activeSession)
        #expect(restored.plannedFocusMinutes == 25)
        #expect(restored.plannedCountdownEnd == end)
        #expect(restored.focusTaskID == taskID)

        // Legacy v1 session without v1.2 keys still decodes cleanly.
        let legacy = Data("""
        {
          "schemaVersion": 1,
          "sessions": [{
            "id":"33333333-3333-3333-3333-333333333333",
            "startTime":"2026-12-03T06:00:00Z",
            "goal":"Old",
            "notes":"",
            "isManualEntry":false,
            "createdAt":"2026-12-03T06:00:00Z",
            "updatedAt":"2026-12-03T06:00:00Z"
          }]
        }
        """.utf8)
        let legacyDecoded = try store.decodeImportedJSON(legacy)
        let legacySession = try #require(legacyDecoded.activeSession)
        #expect(legacySession.plannedFocusMinutes == nil && legacySession.plannedCountdownEnd == nil && legacySession.focusTaskID == nil)
    }
}

// MARK: - Long-task breakdown

@Suite struct LongTaskBreakdownTests {
    private func minutes(_ total: Int, _ block: Int) -> [Int] {
        TaskPlanningEngine.splitIntoBlocks(totalMinutes: total, blockMinutes: block).compactMap(\.estimatedMinutes)
    }

    @Test func splitsIntoCleanRounds() {
        #expect(minutes(120, 45) == [45, 45, 30])
        #expect(minutes(120, 30) == [30, 30, 30, 30])
        #expect(minutes(120, 25) == [25, 25, 25, 25, 20])
        #expect(minutes(90, 45) == [45, 45])
        #expect(minutes(100, 45) == [45, 45, 10])
        #expect(minutes(30, 45) == [30])
    }

    @Test func foldsTinyTailIntoLastRound() {
        #expect(minutes(95, 45) == [45, 50])
        #expect(minutes(15, 10) == [15])
    }

    @Test func overflowIsEvenlyCappedAtMaxSubsteps() {
        let rounds = minutes(180, 15)
        #expect(rounds == Array(repeating: 30, count: 6))
        let uneven = minutes(200, 10)
        #expect(uneven.count == TaskItem.maxSubsteps && uneven.reduce(0, +) == 200)
        #expect(uneven.max()! - uneven.min()! <= 1)
    }

    @Test func clampsInputsAndTotalsAlwaysMatch() {
        #expect(minutes(5, 45) == [15])                       // total clamps up to 15
        #expect(minutes(999, 90).reduce(0, +) == 480)          // total clamps down to 480
        #expect(minutes(60, 1) == Array(repeating: 10, count: 6)) // block clamps up to 10
        for total in stride(from: 15, through: 480, by: 5) {
            for block in [15, 25, 30, 45, 60, 90] {
                let r = minutes(total, block)
                #expect(r.reduce(0, +) == total && r.count <= TaskItem.maxSubsteps && r.allSatisfy { $0 >= 5 })
            }
        }
    }

    @Test func titlesAreEditableRoundLabels() {
        let steps = TaskPlanningEngine.splitIntoBlocks(totalMinutes: 120, blockMinutes: 45)
        #expect(steps.map(\.title) == ["第 1 轮（45 分钟）", "第 2 轮（45 分钟）", "第 3 轮（30 分钟）"])
        #expect(steps.allSatisfy { !$0.isCompleted } && Set(steps.map(\.id)).count == 3)
    }

    @Test func loggedSecondsSumsLinkedSessionsIncludingActive() {
        let taskID = UUID()
        let now = d(2026, 3, 2, 12)
        var a = session(d(2026, 3, 1, 9), d(2026, 3, 1, 9, 45)); a.focusTaskID = taskID
        var b = session(d(2026, 3, 2, 10), d(2026, 3, 2, 10, 30)); b.focusTaskID = taskID
        var active = session(d(2026, 3, 2, 11, 40), nil); active.focusTaskID = taskID
        var other = session(d(2026, 3, 2, 8), d(2026, 3, 2, 9)); other.focusTaskID = UUID()
        let plain = session(d(2026, 3, 2, 7), d(2026, 3, 2, 8))
        let total = TaskPlanningEngine.loggedSeconds(for: taskID, in: [a, b, active, other, plain], now: now)
        #expect(total == (45 + 30 + 20) * 60)
        #expect(TaskPlanningEngine.loggedSeconds(for: UUID(), in: [a, b], now: now) == 0)
    }

    @Test func nextFocusTargetAdvancesThroughRounds() {
        var t = TaskItem(title: "写综述", suggestedMinutes: 45,
                         substeps: TaskPlanningEngine.splitIntoBlocks(totalMinutes: 120, blockMinutes: 45))
        #expect(TaskPlanningEngine.nextFocusTarget(for: t).substep?.id == t.substeps[0].id)
        #expect(TaskPlanningEngine.nextFocusTarget(for: t).minutes == 45)
        t.substeps[0].isCompleted = true
        t.substeps[1].isCompleted = true
        let third = TaskPlanningEngine.nextFocusTarget(for: t)
        #expect(third.substep?.id == t.substeps[2].id && third.minutes == 30)
        t.substeps[2].isCompleted = true
        let done = TaskPlanningEngine.nextFocusTarget(for: t)
        #expect(done.substep == nil && done.minutes == 45)

        let manual = TaskItem(title: "整理数据", suggestedMinutes: 25, substeps: [TaskSubstep(title: "清洗表格")])
        #expect(TaskPlanningEngine.nextFocusTarget(for: manual).minutes == 25)
        let empty = TaskItem(title: "读文献", suggestedMinutes: 15)
        let fallback = TaskPlanningEngine.nextFocusTarget(for: empty)
        #expect(fallback.substep == nil && fallback.minutes == 15)
    }

    @Test func estimateFieldsClampAndRoundTrip() throws {
        var t = TaskItem(title: "长任务", estimatedTotalMinutes: 5, createdAt: d(2026, 3, 1, 9))
        #expect(t.estimatedTotalMinutes == 15)
        t.estimatedTotalMinutes = 9999
        #expect(t.estimatedTotalMinutes == 480)
        var step = TaskSubstep(title: "s", estimatedMinutes: 1)
        #expect(step.estimatedMinutes == 5)
        step.estimatedMinutes = 500
        #expect(step.estimatedMinutes == 180)

        t.estimatedTotalMinutes = 120
        t.substeps = TaskPlanningEngine.splitIntoBlocks(totalMinutes: 120, blockMinutes: 45)
        let data = try LabPersistenceStore.makeEncoder().encode(t)
        let back = try LabPersistenceStore.makeDecoder().decode(TaskItem.self, from: data)
        #expect(back == t)

        // nil estimates are omitted on encode.
        let plain = try LabPersistenceStore.makeEncoder().encode(TaskItem(title: "x", substeps: [TaskSubstep(title: "y")]))
        let json = String(decoding: plain, as: UTF8.self)
        #expect(!json.contains("estimatedTotalMinutes") && !json.contains("estimatedMinutes"))
    }

    @Test func legacyJSONDecodesWithoutNewFields() throws {
        let id = UUID()
        let legacyTask = #"{"id":"\#(id.uuidString)","title":"旧任务","substeps":[{"id":"\#(UUID().uuidString)","title":"旧步骤","isCompleted":true}]}"#
        let task = try LabPersistenceStore.makeDecoder().decode(TaskItem.self, from: Data(legacyTask.utf8))
        #expect(task.estimatedTotalMinutes == nil && task.substeps.count == 1)
        #expect(task.substeps[0].estimatedMinutes == nil && task.substeps[0].isCompleted)

        let malformed = #"{"id":"\#(id.uuidString)","estimatedTotalMinutes":"two hours","substeps":[{"title":"a","estimatedMinutes":"x"},{"title":"b","estimatedMinutes":999}]}"#
        let repaired = try LabPersistenceStore.makeDecoder().decode(TaskItem.self, from: Data(malformed.utf8))
        #expect(repaired.estimatedTotalMinutes == nil)
        #expect(repaired.substeps.map(\.estimatedMinutes) == [nil, 180])

        let legacySession = Data("""
        {"id":"33333333-3333-3333-3333-333333333333","startTime":"2026-12-03T06:00:00Z","goal":"Old","notes":"",
         "isManualEntry":false,"focusTaskID":"\(id.uuidString)",
         "createdAt":"2026-12-03T06:00:00Z","updatedAt":"2026-12-03T06:00:00Z"}
        """.utf8)
        let decoded = try LabPersistenceStore.makeDecoder().decode(LabSession.self, from: legacySession)
        #expect(decoded.focusTaskID == id && decoded.focusSubstepID == nil)

        let stepID = UUID()
        var s = session(d(2026, 3, 1, 9), nil)
        s.focusTaskID = id
        s.focusSubstepID = stepID
        let roundTrip = try LabPersistenceStore.makeDecoder().decode(
            LabSession.self, from: LabPersistenceStore.makeEncoder().encode(s))
        #expect(roundTrip.focusSubstepID == stepID && roundTrip == s)
        let noStep = String(decoding: try LabPersistenceStore.makeEncoder().encode(session(d(2026, 3, 1, 9), nil)), as: UTF8.self)
        #expect(!noStep.contains("focusSubstepID"))
    }
}
