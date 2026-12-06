import LabForgeCore
import SwiftUI

/// 「计划」: today's core (≤ 3), Eisenhower matrix, hard schedule and the spark inbox.
struct IOSPlanView: View {
    enum Segment: String, CaseIterable, Identifiable {
        case core, matrix, schedule, sparks
        var id: String { rawValue }
        var title: String {
            switch self {
            case .core: return "今日核心"
            case .matrix: return "四象限"
            case .schedule: return "日程课表"
            case .sparks: return "闪念箱"
            }
        }
    }

    @Environment(LabForgeIOSViewModel.self) private var viewModel
    @State private var segment: Segment = .core
    @State private var editor: IOSTaskEditorRequest?
    @State private var splitting: TaskItem?
    @State private var eventEditor: IOSHardEventEditorRequest?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: IOSClaudeSpacing.lg) {
                    IOSClaudePageHeader(eyebrow: "Plan · 计划", title: headline, subtitle: subtitle)
                    Picker("视图", selection: $segment) {
                        ForEach(Segment.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)

                    switch segment {
                    case .core:
                        IOSPlanCoreSection(actions: actions)
                    case .matrix:
                        IOSPlanMatrixSection(actions: actions)
                    case .schedule:
                        IOSPlanScheduleSection { eventEditor = $0 }
                    case .sparks:
                        IOSPlanSparksSection()
                    }
                }
                .padding(.horizontal, IOSClaudeSpacing.page)
                .padding(.top, IOSClaudeSpacing.xs)
                .padding(.bottom, IOSClaudeSpacing.xxl)
            }
            .scrollDismissesKeyboard(.interactively)
            .claudePageBackground()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        if segment == .schedule {
                            eventEditor = IOSHardEventEditorRequest(event: nil)
                        } else {
                            editor = IOSTaskEditorRequest(taskID: nil, quadrant: .default, addToToday: segment == .core)
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel(segment == .schedule ? "添加硬日程" : "添加事项")
                }
            }
            .claudeNavigationChrome()
            .sheet(item: $editor) { request in
                IOSTaskEditorSheet(request: request).environment(viewModel)
            }
            .sheet(item: $splitting) { task in
                IOSTaskSplitSheet(task: task).environment(viewModel)
            }
            .sheet(item: $eventEditor) { request in
                IOSHardEventEditorSheet(request: request).environment(viewModel)
            }
        }
    }

    private var actions: IOSTaskRowActions {
        IOSTaskRowActions(
            edit: { editor = IOSTaskEditorRequest(taskID: $0.id, quadrant: $0.quadrant, addToToday: false) },
            split: { splitting = $0 },
            add: { quadrant, today in editor = IOSTaskEditorRequest(taskID: nil, quadrant: quadrant, addToToday: today) })
    }

    private var headline: String {
        switch segment {
        case .core: return "今天只做最重要的三件"
        case .matrix: return "要事第一，其余排队"
        case .schedule: return "日历 ≠ 待办"
        case .sparks: return "杂念先落地，再回来"
        }
    }

    private var subtitle: String {
        switch segment {
        case .core: return "正事做完，剩下的时间安心去玩。"
        case .matrix: return "按重要与紧急分组，轻点 ⋯ 调整象限、拆分或开始专注。"
        case .schedule: return "固定日程是硬边界，空档才是你的专注时间。"
        case .sparks: return "专注时冒出的念头都收在这里，收工后再处理。"
        }
    }
}

// MARK: - Shared task UI

/// Callbacks from task rows back to the hosting `IOSPlanView` sheets.
struct IOSTaskRowActions {
    var edit: (TaskItem) -> Void
    var split: (TaskItem) -> Void
    var add: (EisenhowerQuadrant, Bool) -> Void
}

/// Task row: completion, title, badges, substep progress, play and a "⋯" action menu.
private struct IOSPlanTaskRow: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel
    let task: TaskItem
    let actions: IOSTaskRowActions
    var showsQuadrant = true
    var showsSubsteps = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                Button {
                    viewModel.toggleTaskCompleted(id: task.id)
                } label: {
                    IOSClaudeCheckCircle(isOn: task.isCompleted).frame(width: 40, height: 40)
                }
                .buttonStyle(.plain)

                Button {
                    actions.edit(task)
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(task.trimmedTitle)
                            .font(IOSClaudeTypography.titleSM)
                            .foregroundStyle(task.isCompleted ? IOSClaudePalette.mutedSoft : IOSClaudePalette.ink)
                            .strikethrough(task.isCompleted, color: IOSClaudePalette.mutedSoft)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        badges
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if !task.isCompleted { playButton }
                menu
            }
            if showsSubsteps && !task.substeps.isEmpty { substepList }
        }
    }

    private var badges: some View {
        HStack(spacing: 6) {
            if viewModel.isDailyFocusToday(task) {
                IOSClaudeBadgePill(text: "今日正事", systemImage: "target", style: .amber)
            }
            if showsQuadrant { IOSQuadrantBadge(quadrant: task.quadrant) }
            if !task.substeps.isEmpty {
                Text("\(task.substeps.filter(\.isCompleted).count)/\(task.substeps.count) 轮")
                    .font(IOSClaudeTypography.number(12, weight: .medium))
                    .foregroundStyle(IOSClaudePalette.muted)
            } else {
                Text("\(task.suggestedMinutes)m")
                    .font(IOSClaudeTypography.number(12, weight: .medium))
                    .foregroundStyle(IOSClaudePalette.muted)
            }
            if viewModel.activeFocusTask?.id == task.id { IOSClaudeBadgePill(text: "进行中", style: .success) }
        }
    }

    private var playButton: some View {
        Button {
            viewModel.startFocus(task: task)
        } label: {
            Image(systemName: "play.fill")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(IOSClaudePalette.onPrimary)
                .frame(width: 36, height: 36)
                .background(Circle().fill(IOSClaudePalette.primary))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("专注「\(task.trimmedTitle)」")
    }

    private var menu: some View {
        Menu {
            Button {
                viewModel.toggleDailyFocus(id: task.id)
            } label: {
                if viewModel.isDailyFocusToday(task) {
                    Label("移出今日正事", systemImage: "minus.circle")
                } else {
                    Label("设为今日正事", systemImage: "target")
                }
            }
            Button { actions.edit(task) } label: { Label("编辑与小步骤", systemImage: "square.and.pencil") }
            Button { actions.split(task) } label: { Label("拆成几轮专注", systemImage: "scissors") }
            Menu {
                ForEach(EisenhowerQuadrant.allCases) { quadrant in
                    Button {
                        viewModel.moveTask(id: task.id, to: quadrant)
                    } label: {
                        Label("Q\(quadrant.sortOrder + 1) \(quadrant.title)",
                              systemImage: quadrant == task.quadrant ? "checkmark" : quadrant.symbolName)
                    }
                }
            } label: {
                Label("移到象限", systemImage: "square.grid.2x2")
            }
            Divider()
            Button(role: .destructive) {
                viewModel.deleteTask(id: task.id)
            } label: {
                Label("删除", systemImage: "trash")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(IOSClaudePalette.muted)
                .frame(width: 36, height: 40)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("更多操作")
    }

    private var substepList: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(task.substeps) { step in
                HStack(spacing: 10) {
                    Button {
                        viewModel.toggleSubstepCompleted(taskID: task.id, substepID: step.id)
                    } label: {
                        IOSClaudeCheckCircle(isOn: step.isCompleted, size: 18).frame(width: 36, height: 36)
                    }
                    .buttonStyle(.plain)
                    Text(step.title)
                        .font(IOSClaudeTypography.bodySM)
                        .foregroundStyle(step.isCompleted ? IOSClaudePalette.mutedSoft : IOSClaudePalette.body)
                        .strikethrough(step.isCompleted, color: IOSClaudePalette.mutedSoft)
                    if let minutes = step.estimatedMinutes {
                        Text("\(minutes)m")
                            .font(IOSClaudeTypography.number(12))
                            .foregroundStyle(IOSClaudePalette.mutedSoft)
                    }
                    Spacer(minLength: 4)
                    if !step.isCompleted && !task.isCompleted {
                        Button {
                            viewModel.startFocus(task: task, substep: step)
                        } label: {
                            Image(systemName: "play")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(IOSClaudePalette.accentForeground)
                                .frame(width: 36, height: 36)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("专注这一轮")
                    }
                }
            }
        }
        .padding(.leading, 30)
    }
}

// MARK: - 今日核心

private struct IOSPlanCoreSection: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel
    let actions: IOSTaskRowActions

    var body: some View {
        let core = viewModel.dailyFocusTasks
        let others = viewModel.plannedTasksToday.filter { !viewModel.isDailyFocusToday($0) }
        let carry = viewModel.carryOverCandidates
        VStack(alignment: .leading, spacing: IOSClaudeSpacing.md) {
            if viewModel.hasEarnedGuiltFreePlay { IOSGuiltFreePlayBanner() }

            VStack(alignment: .leading, spacing: 12) {
                IOSClaudeCardHeader(title: "今日正事",
                                    subtitle: "\(core.count) / \(TaskPlanningEngine.maxDailyFocusTasks) 件 · 已完成 \(core.filter(\.isCompleted).count) 件",
                                    systemImage: "target")
                if core.isEmpty {
                    Text("挑 1–3 件今天最想推进的正事。少即是多。")
                        .font(IOSClaudeTypography.bodySM)
                        .foregroundStyle(IOSClaudePalette.muted)
                }
                ForEach(Array(core.enumerated()), id: \.element.id) { index, task in
                    if index > 0 { IOSClaudeDivider(color: IOSClaudePalette.hairlineSoft) }
                    IOSPlanTaskRow(task: task, actions: actions, showsSubsteps: true)
                }
                if viewModel.canAddDailyFocus {
                    Button {
                        actions.add(.default, true)
                    } label: {
                        Label("添加今日正事", systemImage: "plus")
                    }
                    .buttonStyle(IOSClaudeSecondaryButtonStyle(fullWidth: true))
                }
            }
            .claudeCard(.canvas)

            if !carry.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    IOSClaudeCardHeader(title: "之前未完成的正事", subtitle: "不用自责，挑还重要的延续到今天。",
                                        systemImage: "arrow.uturn.forward") {
                        Button("全部延续") { viewModel.carryOverAllToToday() }
                            .buttonStyle(IOSClaudeTextButtonStyle())
                    }
                    ForEach(carry) { task in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(task.trimmedTitle)
                                    .font(IOSClaudeTypography.titleSM)
                                    .foregroundStyle(IOSClaudePalette.ink)
                                if let key = task.plannedDateKey {
                                    Text("原计划 \(key)")
                                        .font(IOSClaudeTypography.number(12))
                                        .foregroundStyle(IOSClaudePalette.mutedSoft)
                                }
                            }
                            Spacer(minLength: 8)
                            Button("延续") { viewModel.carryOverToToday(id: task.id) }
                                .buttonStyle(IOSClaudeSecondaryButtonStyle(compact: true))
                        }
                    }
                }
                .claudeCard(.soft)
            }

            if !others.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    IOSClaudeCardHeader(title: "今日计划中的其他事项", systemImage: "list.bullet")
                    ForEach(others) { task in
                        IOSPlanTaskRow(task: task, actions: actions)
                    }
                }
                .claudeCard(.canvas)
            }
        }
    }
}

// MARK: - 四象限

private struct IOSPlanMatrixSection: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel
    let actions: IOSTaskRowActions
    @State private var showsCompleted = false

    var body: some View {
        VStack(alignment: .leading, spacing: IOSClaudeSpacing.md) {
            IOSClaudeToggleRow(title: "显示已完成", isOn: $showsCompleted)
                .padding(.horizontal, 4)
            ForEach(EisenhowerQuadrant.allCases.sorted { $0.sortOrder < $1.sortOrder }) { quadrant in
                quadrantCard(quadrant)
            }
        }
    }

    private func quadrantCard(_ quadrant: EisenhowerQuadrant) -> some View {
        let tasks = viewModel.tasks(in: quadrant, includeCompleted: showsCompleted)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle().fill(IOSClaudePalette.quadrant(quadrant)).frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Q\(quadrant.sortOrder + 1) · \(quadrant.title)")
                        .font(IOSClaudeTypography.titleMD)
                        .foregroundStyle(IOSClaudePalette.ink)
                    Text("\(quadrant.shortTitle) · \(quadrant.subtitle)")
                        .font(IOSClaudeTypography.bodySM)
                        .foregroundStyle(IOSClaudePalette.muted)
                }
                Spacer(minLength: 8)
                Button {
                    actions.add(quadrant, false)
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 14, weight: .medium))
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(IOSClaudeTextButtonStyle())
                .accessibilityLabel("添加到 \(quadrant.title)")
            }
            if tasks.isEmpty {
                Text("暂无事项")
                    .font(IOSClaudeTypography.bodySM)
                    .foregroundStyle(IOSClaudePalette.mutedSoft)
            } else {
                ForEach(Array(tasks.enumerated()), id: \.element.id) { index, task in
                    if index > 0 { IOSClaudeDivider(color: IOSClaudePalette.hairlineSoft) }
                    IOSPlanTaskRow(task: task, actions: actions, showsQuadrant: false)
                }
            }
        }
        .claudeCard(.canvas)
    }
}

// MARK: - 日程课表

private struct IOSPlanScheduleSection: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel
    let onEdit: (IOSHardEventEditorRequest) -> Void

    var body: some View {
        let today = viewModel.todayHardEvents
        let gaps = viewModel.todayFocusGaps
        let upcoming = viewModel.upcomingHardEvents
        VStack(alignment: .leading, spacing: IOSClaudeSpacing.md) {
            VStack(alignment: .leading, spacing: 14) {
                IOSClaudeCardHeader(title: "今天", subtitle: LabForgeIOSViewModel.chineseDate(viewModel.now),
                                    systemImage: "calendar") {
                    Button {
                        onEdit(IOSHardEventEditorRequest(event: nil))
                    } label: {
                        Label("添加", systemImage: "plus")
                    }
                    .buttonStyle(IOSClaudeTextButtonStyle())
                }
                if today.isEmpty {
                    Text("今天没有固定日程。")
                        .font(IOSClaudeTypography.bodySM)
                        .foregroundStyle(IOSClaudePalette.muted)
                }
                ForEach(today) { event in
                    eventButton(event)
                }
            }
            .claudeCard(.canvas)

            VStack(alignment: .leading, spacing: 12) {
                IOSClaudeCardHeader(title: "剩余专注空档",
                                    subtitle: gaps.isEmpty ? "今天的空档已用完，或已过收工时间。"
                                        : "共 \(gaps.count) 段 · 约 \(DurationFormatter.humanReadable(gaps.reduce(0) { $0 + $1.durationSeconds }))",
                                    systemImage: "hourglass")
                ForEach(gaps) { gap in
                    HStack {
                        Text(LabForgeIOSViewModel.timeRange(gap.start, gap.end))
                            .font(IOSClaudeTypography.number(14, weight: .medium))
                            .foregroundStyle(IOSClaudePalette.ink)
                        Spacer()
                        Text("建议 \(gap.recommendedMinutes)m")
                            .font(IOSClaudeTypography.caption)
                            .foregroundStyle(IOSClaudePalette.muted)
                    }
                }
            }
            .claudeCard(.soft)

            VStack(alignment: .leading, spacing: 14) {
                IOSClaudeCardHeader(title: "近 \(LabForgeIOSViewModel.upcomingDayCount) 天", systemImage: "calendar.badge.clock")
                if upcoming.isEmpty {
                    Text("接下来一周没有固定日程。")
                        .font(IOSClaudeTypography.bodySM)
                        .foregroundStyle(IOSClaudePalette.muted)
                }
                ForEach(upcoming) { day in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(LabForgeIOSViewModel.chineseDate(day.date)).claudeEyebrow()
                        ForEach(day.events) { event in
                            eventButton(event)
                        }
                    }
                }
            }
            .claudeCard(.canvas)

            if !viewModel.calendarIntegrationEnabled || viewModel.icsSubscriptions.isEmpty {
                IOSNoticeBanner(systemImage: "link", title: "连接 Apple 日历或订阅课表",
                                detail: "在「设置」中开启 Apple 日历读取，或粘贴教务系统的 ICS 课表订阅链接，固定日程会自动出现在这里。") {
                    Button("前往设置") { viewModel.selectedTab = .settings }
                        .buttonStyle(IOSClaudeSecondaryButtonStyle(compact: true))
                }
            }
        }
    }

    private func eventButton(_ event: HardEvent) -> some View {
        Button {
            onEdit(IOSHardEventEditorRequest(event: event))
        } label: {
            IOSHardEventRow(event: event, now: viewModel.now)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 闪念箱

private struct IOSPlanSparksSection: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel
    @State private var draft = ""
    @State private var showsResolved = false
    @FocusState private var focused: Bool

    var body: some View {
        let unresolved = viewModel.unresolvedSparkNotes
        let resolved = viewModel.allSparkNotes.filter(\.isResolved)
        VStack(alignment: .leading, spacing: IOSClaudeSpacing.md) {
            VStack(alignment: .leading, spacing: 10) {
                TextField("脑子里冒出了什么？先写下来…", text: $draft, axis: .vertical)
                    .lineLimit(1...4)
                    .focused($focused)
                    .claudeInput()
                Button {
                    if viewModel.addSparkNote(draft) {
                        draft = ""
                        focused = false
                    }
                } label: {
                    Label("存入闪念箱", systemImage: "tray.and.arrow.down")
                }
                .buttonStyle(IOSClaudePrimaryButtonStyle())
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .claudeCard(.card)

            VStack(alignment: .leading, spacing: 12) {
                IOSClaudeCardHeader(title: "待处理", subtitle: unresolved.isEmpty ? "闪念箱是空的，心也清爽。" : "\(unresolved.count) 条",
                                    systemImage: "sparkles")
                ForEach(Array(unresolved.enumerated()), id: \.element.id) { index, note in
                    if index > 0 { IOSClaudeDivider(color: IOSClaudePalette.hairlineSoft) }
                    IOSSparkNoteRow(note: note)
                }
            }
            .claudeCard(.canvas)

            if !resolved.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Button {
                        withAnimation(.easeOut(duration: 0.2)) { showsResolved.toggle() }
                    } label: {
                        HStack {
                            Text("已处理 · \(resolved.count) 条")
                                .font(IOSClaudeTypography.titleSM)
                                .foregroundStyle(IOSClaudePalette.body)
                            Spacer()
                            Image(systemName: showsResolved ? "chevron.up" : "chevron.down")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(IOSClaudePalette.muted)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if showsResolved {
                        ForEach(resolved) { note in
                            IOSSparkNoteRow(note: note)
                        }
                    }
                }
                .claudeCard(.soft)
            }
        }
    }
}

private struct IOSSparkNoteRow: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel
    let note: SparkNote

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Button {
                viewModel.toggleSparkNoteResolved(id: note.id)
            } label: {
                IOSClaudeCheckCircle(isOn: note.isResolved, size: 20).frame(width: 36, height: 36)
            }
            .buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 4) {
                Text(note.text)
                    .font(IOSClaudeTypography.bodyMD)
                    .foregroundStyle(note.isResolved ? IOSClaudePalette.mutedSoft : IOSClaudePalette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Text(note.createdAt.formatted(Date.FormatStyle(locale: Locale(identifier: "zh_CN"))
                    .month(.defaultDigits).day().hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)))
                    .font(IOSClaudeTypography.number(12))
                    .foregroundStyle(IOSClaudePalette.mutedSoft)
            }
            .padding(.top, 7)
            Spacer(minLength: 4)
            Menu {
                if !note.isResolved {
                    Button { viewModel.convertSparkNoteToTask(id: note.id) } label: {
                        Label("转为矩阵任务", systemImage: "square.grid.2x2")
                    }
                    Button { viewModel.convertSparkNoteToTask(id: note.id, addToToday: true) } label: {
                        Label("转为今日正事", systemImage: "target")
                    }
                    Button { viewModel.appendSparkNoteToTodayLog(id: note.id) } label: {
                        Label("并入今日日志", systemImage: "text.append")
                    }
                }
                Button { viewModel.toggleSparkNoteResolved(id: note.id) } label: {
                    Label(note.isResolved ? "恢复为待处理" : "标记已处理",
                          systemImage: note.isResolved ? "arrow.uturn.backward" : "checkmark")
                }
                Divider()
                Button(role: .destructive) { viewModel.deleteSparkNote(id: note.id) } label: {
                    Label("删除", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(IOSClaudePalette.muted)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
        }
    }
}

// MARK: - Task editor sheet

struct IOSTaskEditorRequest: Identifiable {
    let id = UUID()
    /// `nil` adds a new task.
    let taskID: UUID?
    var quadrant: EisenhowerQuadrant
    var addToToday: Bool
}

/// Add / edit a task, including its substeps (rounds).
struct IOSTaskEditorSheet: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel
    @Environment(\.dismiss) private var dismiss
    let request: IOSTaskEditorRequest

    @State private var loaded = false
    @State private var title = ""
    @State private var notes = ""
    @State private var quadrant: EisenhowerQuadrant = .default
    @State private var category: SessionCategory = .default
    @State private var minutes = 15
    @State private var isDailyFocus = false
    @State private var substeps: [TaskSubstep] = []
    @State private var newSubstep = ""
    @State private var confirmDelete = false

    private var isNew: Bool { request.taskID == nil }
    private var original: TaskItem? { request.taskID.flatMap { viewModel.task(id: $0) } }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: IOSClaudeSpacing.lg) {
                    VStack(alignment: .leading, spacing: 6) {
                        IOSFieldCaption(text: "事项")
                        TextField("例如：整理 qPCR 原始数据", text: $title, axis: .vertical)
                            .lineLimit(1...3)
                            .claudeInput()
                    }
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            IOSRowLabel(title: "象限")
                            Spacer()
                            Picker("象限", selection: $quadrant) {
                                ForEach(EisenhowerQuadrant.allCases) { q in
                                    Text("Q\(q.sortOrder + 1) \(q.title)").tag(q)
                                }
                            }
                            .pickerStyle(.menu)
                        }
                        IOSClaudeDivider(color: IOSClaudePalette.hairlineSoft)
                        VStack(alignment: .leading, spacing: 8) {
                            IOSRowLabel(title: "分类")
                            IOSCategoryStrip(selection: $category)
                        }
                        IOSClaudeDivider(color: IOSClaudePalette.hairlineSoft)
                        Stepper(value: $minutes, in: TaskItem.suggestedMinutesRange, step: 5) {
                            IOSRowLabel(title: "每轮专注 \(minutes) 分钟", subtitle: "点 ▶︎ 开始时使用的倒计时")
                        }
                        IOSClaudeDivider(color: IOSClaudePalette.hairlineSoft)
                        IOSClaudeToggleRow(title: "设为今日正事",
                                           subtitle: canPin ? "每天最多 3 件" : "今日正事已满 3 件",
                                           isOn: $isDailyFocus)
                            .disabled(!canPin && !isDailyFocus)
                    }
                    .claudeCard(.canvas)

                    if !isNew { substepEditor }

                    VStack(alignment: .leading, spacing: 6) {
                        IOSFieldCaption(text: "备注")
                        TextField("可选", text: $notes, axis: .vertical)
                            .lineLimit(2...6)
                            .claudeInput()
                    }

                    if !isNew {
                        Button(role: .destructive) {
                            confirmDelete = true
                        } label: {
                            Label("删除这件事", systemImage: "trash")
                                .foregroundStyle(IOSClaudePalette.error)
                        }
                        .buttonStyle(IOSClaudeSecondaryButtonStyle(fullWidth: true))
                    }
                }
                .padding(IOSClaudeSpacing.page)
            }
            .scrollDismissesKeyboard(.interactively)
            .claudePageBackground()
            .navigationTitle(isNew ? "新事项" : "编辑事项")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .claudeNavigationChrome()
            .confirmationDialog("删除这件事？", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("删除", role: .destructive) {
                    if let id = request.taskID { viewModel.deleteTask(id: id) }
                    dismiss()
                }
            } message: {
                Text("已记录的专注时长会保留。")
            }
        }
        .claudeSheetChrome()
        .onAppear(perform: load)
    }

    private var canPin: Bool {
        viewModel.canAddDailyFocus || (original.map { viewModel.isDailyFocusToday($0) } ?? false)
    }

    private var substepEditor: some View {
        VStack(alignment: .leading, spacing: 12) {
            IOSClaudeCardHeader(title: "小步骤 / 专注轮次",
                                subtitle: "最多 \(TaskItem.maxSubsteps) 步，拆到一眼就能开始。",
                                systemImage: "list.number")
            ForEach($substeps) { stepBinding in
                HStack(spacing: 10) {
                    Button {
                        stepBinding.wrappedValue.isCompleted.toggle()
                    } label: {
                        IOSClaudeCheckCircle(isOn: stepBinding.wrappedValue.isCompleted, size: 18).frame(width: 32, height: 32)
                    }
                    .buttonStyle(.plain)
                    TextField("步骤", text: stepBinding.title)
                        .font(IOSClaudeTypography.bodyMD)
                    Menu {
                        Button("不设时长") { stepBinding.wrappedValue.estimatedMinutes = nil }
                        ForEach([15, 25, 30, 45, 60, 90], id: \.self) { m in
                            Button("\(m) 分钟") { stepBinding.wrappedValue.estimatedMinutes = m }
                        }
                    } label: {
                        Text(stepBinding.wrappedValue.estimatedMinutes.map { "\($0)m" } ?? "时长")
                            .font(IOSClaudeTypography.number(12.5, weight: .medium))
                            .foregroundStyle(IOSClaudePalette.muted)
                            .frame(minWidth: 40, minHeight: 32)
                    }
                    Button {
                        let id = stepBinding.wrappedValue.id
                        substeps.removeAll { $0.id == id }
                    } label: {
                        Image(systemName: "minus.circle")
                            .foregroundStyle(IOSClaudePalette.mutedSoft)
                            .frame(width: 32, height: 32)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("删除步骤")
                }
            }
            if substeps.count < TaskItem.maxSubsteps {
                HStack(spacing: 8) {
                    TextField("添加一个小步骤", text: $newSubstep)
                        .onSubmit(appendSubstep)
                        .claudeInput()
                    Button("添加", action: appendSubstep)
                        .buttonStyle(IOSClaudeSecondaryButtonStyle(compact: true))
                        .disabled(newSubstep.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .claudeCard(.soft)
    }

    private func appendSubstep() {
        let trimmed = newSubstep.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, substeps.count < TaskItem.maxSubsteps else { return }
        substeps.append(TaskSubstep(title: trimmed))
        newSubstep = ""
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        if let task = original {
            title = task.title
            notes = task.notes
            quadrant = task.quadrant
            category = task.category
            minutes = task.suggestedMinutes
            isDailyFocus = viewModel.isDailyFocusToday(task)
            substeps = task.substeps
        } else {
            quadrant = request.quadrant
            category = viewModel.activeCategory
            minutes = 15
            isDailyFocus = request.addToToday && viewModel.canAddDailyFocus
        }
    }

    private func save() {
        guard let id = request.taskID else {
            if viewModel.addTask(title: title, quadrant: quadrant, suggestedMinutes: minutes, category: category,
                                 notes: notes, addToToday: isDailyFocus) != nil {
                dismiss()
            }
            return
        }
        guard var task = viewModel.task(id: id) else {
            dismiss()
            return
        }
        let wasPinned = viewModel.isDailyFocusToday(task)
        task.title = title
        task.notes = notes
        task.quadrant = quadrant
        task.category = category
        task.suggestedMinutes = minutes
        viewModel.updateTask(task)
        if isDailyFocus != wasPinned { viewModel.setDailyFocus(id: id, isDailyFocus) }
        let cleaned = substeps.compactMap { step -> TaskSubstep? in
            var s = step
            s.title = s.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return s.title.isEmpty ? nil : s
        }
        if cleaned != viewModel.task(id: id)?.substeps { viewModel.replaceSubsteps(taskID: id, with: cleaned) }
        dismiss()
    }
}

// MARK: - Split sheet

/// Splits a long task into focus rounds (e.g. 2h → 45m + 45m + 30m).
struct IOSTaskSplitSheet: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel
    @Environment(\.dismiss) private var dismiss
    let task: TaskItem

    @State private var totalMinutes = 120
    @State private var blockMinutes = 45
    @State private var loaded = false

    var body: some View {
        let rounds = TaskPlanningEngine.splitIntoBlocks(totalMinutes: totalMinutes, blockMinutes: blockMinutes)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: IOSClaudeSpacing.lg) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("拆分").claudeEyebrow(IOSClaudePalette.accentForeground)
                        Text(task.trimmedTitle)
                            .claudeDisplay(24)
                            .foregroundStyle(IOSClaudePalette.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("大事拆成几轮，每次只推一轮，开始就不难。")
                            .font(IOSClaudeTypography.bodySM)
                            .foregroundStyle(IOSClaudePalette.muted)
                    }
                    VStack(alignment: .leading, spacing: 16) {
                        Stepper(value: $totalMinutes, in: TaskItem.estimatedTotalMinutesRange, step: 15) {
                            IOSRowLabel(title: "预计总时长", subtitle: DurationFormatter.humanReadable(TimeInterval(totalMinutes) * 60))
                        }
                        IOSClaudeDivider(color: IOSClaudePalette.hairlineSoft)
                        VStack(alignment: .leading, spacing: 8) {
                            IOSRowLabel(title: "每轮时长")
                            Picker("每轮时长", selection: $blockMinutes) {
                                ForEach([25, 45, 60, 90], id: \.self) { Text("\($0)m").tag($0) }
                            }
                            .pickerStyle(.segmented)
                        }
                    }
                    .claudeCard(.canvas)

                    VStack(alignment: .leading, spacing: 10) {
                        Text("预览 · \(rounds.count) 轮").claudeEyebrow()
                        Text(LabForgeIOSViewModel.roundsSummary(rounds))
                            .font(IOSClaudeTypography.number(17, weight: .medium))
                            .foregroundStyle(IOSClaudePalette.ink)
                        ForEach(rounds) { step in
                            HStack {
                                Text(step.title).font(IOSClaudeTypography.bodyMD).foregroundStyle(IOSClaudePalette.body)
                                Spacer()
                                Text(step.estimatedMinutes.map { "\($0)m" } ?? "")
                                    .font(IOSClaudeTypography.number(13))
                                    .foregroundStyle(IOSClaudePalette.muted)
                            }
                        }
                        if !task.substeps.isEmpty {
                            Text("会替换现有的 \(task.substeps.count) 个小步骤。")
                                .font(IOSClaudeTypography.bodySM)
                                .foregroundStyle(IOSClaudePalette.accentForeground)
                        }
                    }
                    .claudeCard(.soft)

                    Button("按这个节奏拆分") {
                        viewModel.splitTask(id: task.id, totalMinutes: totalMinutes, blockMinutes: blockMinutes)
                        dismiss()
                    }
                    .buttonStyle(IOSClaudePrimaryButtonStyle())
                    .disabled(rounds.isEmpty)
                }
                .padding(IOSClaudeSpacing.page)
            }
            .claudePageBackground()
            .navigationTitle("拆成几轮")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
            .claudeNavigationChrome()
        }
        .claudeSheetChrome()
        .presentationDetents([.large])
        .onAppear {
            guard !loaded else { return }
            loaded = true
            totalMinutes = task.estimatedTotalMinutes ?? 120
            blockMinutes = [25, 45, 60, 90].contains(task.suggestedMinutes) ? task.suggestedMinutes : 45
        }
    }
}

// MARK: - Hard event editor sheet

struct IOSHardEventEditorRequest: Identifiable {
    let id = UUID()
    /// `nil` adds a new event.
    let event: HardEvent?
}

/// Add / edit / delete a hard event: manual, or written to Apple Calendar when authorized. ICS events are read-only.
struct IOSHardEventEditorSheet: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel
    @Environment(\.dismiss) private var dismiss
    let request: IOSHardEventEditorRequest

    @State private var loaded = false
    @State private var title = ""
    @State private var location = ""
    @State private var isAllDay = false
    @State private var start = Date()
    @State private var end = Date().addingTimeInterval(3600)
    @State private var toAppleCalendar = false
    @State private var errorMessage: String?
    @State private var confirmDelete = false

    private var event: HardEvent? { request.event }
    private var isEditable: Bool { event?.canEdit ?? true }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: IOSClaudeSpacing.lg) {
                    if let event, !event.canEdit {
                        IOSNoticeBanner(systemImage: "lock", title: "只读日程",
                                        detail: event.source == .icsSubscription
                                            ? "来自课表订阅「\(event.calendarTitle)」，请在原日历中修改。"
                                            : "日历「\(event.calendarTitle)」不允许修改。")
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        IOSFieldCaption(text: "名称")
                        TextField("例如：组会 / 细胞传代", text: $title)
                            .claudeInput()
                        IOSFieldCaption(text: "地点（可选）").padding(.top, 6)
                        TextField("例如：B3-402", text: $location)
                            .claudeInput()
                    }
                    .disabled(!isEditable)

                    VStack(alignment: .leading, spacing: 14) {
                        IOSClaudeToggleRow(title: "全天", isOn: $isAllDay)
                        IOSClaudeDivider(color: IOSClaudePalette.hairlineSoft)
                        DatePicker("开始", selection: $start, displayedComponents: isAllDay ? [.date] : [.date, .hourAndMinute])
                        DatePicker("结束", selection: $end, in: start..., displayedComponents: isAllDay ? [.date] : [.date, .hourAndMinute])
                    }
                    .font(IOSClaudeTypography.bodyMD)
                    .foregroundStyle(IOSClaudePalette.ink)
                    .claudeCard(.canvas)
                    .disabled(!isEditable)

                    if event == nil {
                        VStack(alignment: .leading, spacing: 8) {
                            IOSRowLabel(title: "保存到",
                                        subtitle: viewModel.canWriteToAppleCalendar
                                            ? "写入 Apple 日历后，Mac 与其他设备的日历也会看到。"
                                            : "在设置中授权 Apple 日历后，也可直接写入系统日历。")
                            Picker("保存到", selection: $toAppleCalendar) {
                                Text("仅 LabForge").tag(false)
                                Text("Apple 日历").tag(true)
                            }
                            .pickerStyle(.segmented)
                            .disabled(!viewModel.canWriteToAppleCalendar)
                        }
                        .claudeCard(.soft)
                    } else if let event {
                        HStack(spacing: 8) {
                            Text("来源").font(IOSClaudeTypography.caption).foregroundStyle(IOSClaudePalette.muted)
                            IOSHardEventSourceBadge(event: event)
                        }
                    }

                    if let errorMessage { IOSInlineError(message: errorMessage) }

                    if let event, event.canEdit {
                        Button(role: .destructive) {
                            confirmDelete = true
                        } label: {
                            Label("删除这条日程", systemImage: "trash")
                                .foregroundStyle(IOSClaudePalette.error)
                        }
                        .buttonStyle(IOSClaudeSecondaryButtonStyle(fullWidth: true))
                    }
                }
                .padding(IOSClaudeSpacing.page)
            }
            .scrollDismissesKeyboard(.interactively)
            .claudePageBackground()
            .navigationTitle(event == nil ? "添加硬日程" : (isEditable ? "编辑硬日程" : "日程详情"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(isEditable ? "取消" : "关闭") { dismiss() } }
                if isEditable {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") { save() }
                            .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .claudeNavigationChrome()
            .confirmationDialog("删除这条日程？", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("删除", role: .destructive) {
                    guard let event else { return }
                    if let error = viewModel.deleteHardEvent(event) {
                        errorMessage = error
                    } else {
                        dismiss()
                    }
                }
            } message: {
                Text(event?.source == .systemCalendar ? "会同时从 Apple 日历中删除（仅这一次）。" : "删除后无法恢复。")
            }
        }
        .claudeSheetChrome()
        .onAppear(perform: load)
        .onChange(of: start) { _, new in
            if end < new { end = isAllDay ? new : new.addingTimeInterval(3600) }
        }
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        if let event {
            title = event.title
            location = event.location
            isAllDay = event.isAllDay
            if event.isAllDay {
                let range = CalendarGapEngine.inclusiveAllDayRange(startTime: event.startTime, endTime: event.endTime,
                                                                   calendar: viewModel.calendar)
                start = range.startDay
                end = range.endDay
            } else {
                start = event.startTime
                end = event.endTime
            }
        } else {
            let calendar = viewModel.calendar
            let now = viewModel.now
            let hourStart = calendar.dateInterval(of: .hour, for: now)?.start ?? now
            start = hourStart.addingTimeInterval(3600)
            end = start.addingTimeInterval(3600)
            toAppleCalendar = false
        }
    }

    private func save() {
        errorMessage = nil
        let error: String?
        if let event {
            error = viewModel.updateHardEvent(event, title: title, location: location, start: start, end: end, isAllDay: isAllDay)
        } else {
            error = viewModel.addHardEvent(title: title, location: location, start: start, end: end, isAllDay: isAllDay,
                                           toAppleCalendar: toAppleCalendar && viewModel.canWriteToAppleCalendar)
        }
        if let error {
            errorMessage = error
        } else {
            dismiss()
        }
    }
}
