import LabForgeCore
import SwiftUI

/// 计划与矩阵: daily plan (default), Eisenhower matrix and spark notes behind a calm 3-segment switcher.
struct PlanAndMatrixView: View {
    enum Segment: String, CaseIterable, Identifiable {
        case daily, matrix, notes
        var id: String { rawValue }
        var title: String {
            switch self {
            case .daily: return "每日计划"
            case .matrix: return "艾森豪矩阵"
            case .notes: return "闪念便条"
            }
        }
        var symbol: String {
            switch self {
            case .daily: return "sun.horizon"
            case .matrix: return "square.grid.2x2"
            case .notes: return "note.text"
            }
        }
    }

    @Environment(LabForgeViewModel.self) private var viewModel
    @State private var segment: Segment = .daily
    @State private var editingTask: TaskItem?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                ClaudePageHeader(eyebrow: "Plan & Matrix", title: "计划与矩阵",
                                 subtitle: "今天只盯住两三件真正重要的事，其余的交给矩阵安放。")
                SegmentSwitcher(selection: $segment, badge: { seg in
                    seg == .notes && !viewModel.unresolvedSparkNotes.isEmpty ? "\(viewModel.unresolvedSparkNotes.count)" : nil
                })
                switch segment {
                case .daily: DailyPlanSection(onEdit: { editingTask = $0 })
                case .matrix: MatrixSection(onEdit: { editingTask = $0 })
                case .notes: SparkNotesSection()
                }
            }
            .padding(.horizontal, 36)
            .padding(.vertical, 32)
            .frame(maxWidth: 1100, alignment: .leading)
        }
        .scrollContentBackground(.hidden)
        .animation(.easeOut(duration: 0.18), value: segment)
        .sheet(item: $editingTask) { task in
            TaskEditorSheet(task: task)
                .environment(viewModel)
                .preferredColorScheme(viewModel.preferredColorScheme)
        }
    }
}

// MARK: - Segment switcher

private struct SegmentSwitcher: View {
    @Binding var selection: PlanAndMatrixView.Segment
    let badge: (PlanAndMatrixView.Segment) -> String?

    var body: some View {
        HStack(spacing: 4) {
            ForEach(PlanAndMatrixView.Segment.allCases) { seg in
                let isSelected = seg == selection
                Button {
                    selection = seg
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: seg.symbol)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(isSelected ? ClaudePalette.primary : ClaudePalette.muted)
                        Text(seg.title)
                            .font(ClaudeTypography.navLink)
                            .foregroundStyle(isSelected ? ClaudePalette.ink : ClaudePalette.muted)
                        if let text = badge(seg) {
                            Text(text)
                                .font(ClaudeTypography.number(10.5, weight: .medium))
                                .foregroundStyle(ClaudePalette.accentForeground)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(ClaudePalette.primary.opacity(0.12)))
                        }
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 32)
                    .background(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous)
                        .fill(isSelected ? ClaudePalette.canvas : Color.clear))
                    .overlay(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous)
                        .strokeBorder(isSelected ? ClaudePalette.hairline : Color.clear, lineWidth: 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: ClaudeRadius.lg, style: .continuous).fill(ClaudePalette.surfaceSoft))
        .overlay(RoundedRectangle(cornerRadius: ClaudeRadius.lg, style: .continuous).strokeBorder(ClaudePalette.hairline, lineWidth: 1))
    }
}

// MARK: - Daily plan

private struct DailyPlanSection: View {
    @Environment(LabForgeViewModel.self) private var viewModel
    let onEdit: (TaskItem) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if viewModel.latestTomorrowFirstStep != nil || !viewModel.carryOverCandidates.isEmpty {
                CarryOverCard()
            }
            CoreFocusCard(onEdit: onEdit)
            if !viewModel.unslottedTodayTasks.isEmpty {
                UnslottedTodayTasksCard(onEdit: onEdit)
            }
            TimeBoxesSection(onEdit: onEdit)
            ReflectionCard()
        }
    }
}

/// Today's planned tasks that are not in the 3 core tasks and have no time box yet (e.g. carried-over overflow).
private struct UnslottedTodayTasksCard: View {
    @Environment(LabForgeViewModel.self) private var viewModel
    let onEdit: (TaskItem) -> Void

    var body: some View {
        let tasks = viewModel.unslottedTodayTasks
        VStack(alignment: .leading, spacing: 12) {
            ClaudeCardHeader(title: "今日其他计划事项 · \(tasks.count)",
                             subtitle: "尚未分配时间盒的今日事项，可随时排入时段或直接专注。")
            VStack(spacing: 6) {
                ForEach(tasks) { task in
                    CompactTaskLine(task: task, onEdit: { onEdit(task) })
                }
            }
        }
        .claudeCard(.soft, padding: 18)
    }
}

/// 「昨日延续 & 醒来第一步」.
private struct CarryOverCard: View {
    @Environment(LabForgeViewModel.self) private var viewModel

    var body: some View {
        let carry = viewModel.carryOverCandidates
        VStack(alignment: .leading, spacing: 14) {
            ClaudeCardHeader(title: "昨日延续 & 醒来第一步", subtitle: "不用重新规划，接着昨天的线头走就好。") {
                if viewModel.latestTomorrowFirstStep != nil {
                    Button("收起", action: viewModel.dismissFirstStepCard)
                        .buttonStyle(ClaudeTextButtonStyle())
                }
            }
            if let first = viewModel.latestTomorrowFirstStep {
                HStack(spacing: 12) {
                    Image(systemName: "sunrise")
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(ClaudePalette.accentForeground)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("昨晚留给自己的第一步")
                            .font(ClaudeTypography.caption)
                            .foregroundStyle(ClaudePalette.mutedSoft)
                        Text(first.step)
                            .font(ClaudeTypography.serif(17))
                            .tracking(-0.3)
                            .foregroundStyle(ClaudePalette.ink)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 8)
                    Button {
                        viewModel.startFocus(mode: .fifteen, goalOverride: first.step)
                        viewModel.dismissFirstStepCard()
                    } label: {
                        Label("直接 15m 开干", systemImage: "play.fill")
                    }
                    .buttonStyle(ClaudePrimaryButtonStyle(height: 34))
                    .disabled(viewModel.isActive)
                }
            }
            if !carry.isEmpty {
                if viewModel.latestTomorrowFirstStep != nil { ClaudeDivider(color: ClaudePalette.hairlineSoft) }
                HStack {
                    Text("之前没做完的核心正事 · \(carry.count) 件")
                        .font(ClaudeTypography.caption)
                        .foregroundStyle(ClaudePalette.muted)
                    Spacer()
                    if carry.count > 1 {
                        Button("全部延续到今天", action: viewModel.carryOverAllToToday)
                            .buttonStyle(ClaudeTextButtonStyle(color: ClaudePalette.accentForeground))
                    }
                }
                VStack(spacing: 0) {
                    ForEach(Array(carry.prefix(5).enumerated()), id: \.element.id) { index, task in
                        if index > 0 { ClaudeDivider(color: ClaudePalette.hairlineSoft) }
                        HStack(spacing: 10) {
                            QuadrantBadge(quadrant: task.quadrant, compact: true)
                            Text(task.trimmedTitle)
                                .font(ClaudeTypography.bodyMD)
                                .foregroundStyle(ClaudePalette.ink)
                                .lineLimit(1)
                            if let key = task.plannedDateKey {
                                Text(key.dropFirst(5).replacingOccurrences(of: "-", with: "/"))
                                    .font(ClaudeTypography.number(11))
                                    .foregroundStyle(ClaudePalette.mutedSoft)
                            }
                            Spacer(minLength: 8)
                            Button("延续到今天") { viewModel.carryOverToToday(id: task.id) }
                                .buttonStyle(ClaudeSecondaryButtonStyle(compact: true))
                        }
                        .padding(.vertical, 7)
                    }
                }
            }
        }
        .claudeCard(.soft, padding: 20)
    }
}

/// 「今日核心正事（X / 3）」 hero card.
private struct CoreFocusCard: View {
    @Environment(LabForgeViewModel.self) private var viewModel
    let onEdit: (TaskItem) -> Void

    var body: some View {
        let tasks = viewModel.dailyFocusTasks
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("今日核心正事（\(tasks.count) / \(TaskPlanningEngine.maxDailyFocusTasks)）")
                        .claudeDisplay(24)
                        .foregroundStyle(ClaudePalette.ink)
                    Text(tasks.isEmpty ? "最多 3 件。做完它们，今天就赢了。" : "已完成 \(tasks.filter(\.isCompleted).count) 件 · 做完它们，今天就赢了。")
                        .font(ClaudeTypography.bodySM)
                        .foregroundStyle(ClaudePalette.muted)
                }
                Spacer()
                if viewModel.hasEarnedGuiltFreePlay {
                    ClaudeBadgePill(text: "今日已赢", systemImage: "sparkles", style: .amber)
                }
            }
            if tasks.isEmpty {
                Text("还没有核心正事。写下今天最重要的一件，哪怕只是 15 分钟的小步。")
                    .font(ClaudeTypography.bodySM)
                    .foregroundStyle(ClaudePalette.mutedSoft)
                    .padding(.vertical, 4)
            } else {
                VStack(spacing: 10) {
                    ForEach(tasks) { task in
                        CoreFocusTaskRow(task: task, showsSubsteps: true, onEdit: { onEdit(task) })
                    }
                }
            }
            if tasks.count < TaskPlanningEngine.maxDailyFocusTasks {
                CoreTaskQuickAddField()
            }
        }
        .claudeCard(.canvas, padding: 24, radius: ClaudeRadius.xl)
    }
}

/// 「3 个自然时间盒子」.
private struct TimeBoxesSection: View {
    @Environment(LabForgeViewModel.self) private var viewModel
    let onEdit: (TaskItem) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ClaudeCardHeader(title: "3 个自然时间盒子", subtitle: "跟着你自己的精力节奏走，不必非得 6 点起床。")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 14, alignment: .top)], alignment: .leading, spacing: 14) {
                ForEach(TimeBoxSlot.allCases) { slot in
                    TimeBoxCard(slot: slot, onEdit: onEdit)
                }
            }
        }
    }
}

private struct TimeBoxCard: View {
    @Environment(LabForgeViewModel.self) private var viewModel
    let slot: TimeBoxSlot
    let onEdit: (TaskItem) -> Void
    @State private var draft = ""

    private var focusTitle: String {
        switch slot {
        case .peakCreativity: return "清醒高峰（创造力）"
        case .steadyExecution: return "平稳执行（执行力）"
        case .eveningReview: return "晚间轻缓（复盘）"
        }
    }

    var body: some View {
        let tasks = viewModel.timeBoxTasks(in: slot)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: slot.symbolName)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ClaudePalette.primary)
                Text(focusTitle)
                    .font(ClaudeTypography.titleSM)
                    .foregroundStyle(ClaudePalette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            Text(slot.subtitle)
                .font(ClaudeTypography.caption)
                .foregroundStyle(ClaudePalette.mutedSoft)
                .fixedSize(horizontal: false, vertical: true)
            if tasks.isEmpty {
                Text("空着也没关系。")
                    .font(ClaudeTypography.bodySM)
                    .foregroundStyle(ClaudePalette.mutedSoft)
            } else {
                VStack(spacing: 6) {
                    ForEach(tasks) { task in
                        CompactTaskLine(task: task, onEdit: { onEdit(task) })
                    }
                }
            }
            HStack(spacing: 6) {
                TextField("添加到这个时段…", text: $draft)
                    .claudeTextField(height: 30)
                    .onSubmit(add)
                Button(action: add) { Image(systemName: "plus") }
                    .buttonStyle(ClaudeIconButtonStyle(size: 28))
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .claudeCard(.card, padding: 16)
    }

    private func add() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if viewModel.addTask(title: text, timeBox: slot) != nil { draft = "" }
    }
}

/// 「早晚极简小结」.
private struct ReflectionCard: View {
    @Environment(LabForgeViewModel.self) private var viewModel

    var body: some View {
        @Bindable var vm = viewModel
        VStack(alignment: .leading, spacing: 14) {
            ClaudeCardHeader(title: "早晚极简小结", subtitle: "可选，一句话就够；自动保存，明早会再提醒你。")
            HStack(alignment: .top, spacing: 16) {
                field("今日一句复盘") {
                    TextField("例如：引物 Tm 偏高，明天换梯度", text: $vm.todayEveningReview)
                        .claudeTextField(height: 36)
                }
                field("明天醒来第一件 15 分钟小事") {
                    TextField("例如：先读完 Fig.3 的方法部分", text: $vm.todayTomorrowFirstStep)
                        .claudeTextField(height: 36)
                }
            }
        }
        .claudeCard(.soft, padding: 20)
    }

    private func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(ClaudeTypography.caption)
                .foregroundStyle(ClaudePalette.muted)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Matrix

private struct MatrixSection: View {
    @Environment(LabForgeViewModel.self) private var viewModel
    let onEdit: (TaskItem) -> Void
    @State private var showCompleted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            MatrixQuickCaptureBar()
            HStack {
                Text("Q2 是巅峰主战场：把最清醒的时段留给它。")
                    .font(ClaudeTypography.bodySM)
                    .foregroundStyle(ClaudePalette.muted)
                Spacer()
                Toggle("显示已完成", isOn: $showCompleted)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(ClaudePalette.primary)
                    .font(ClaudeTypography.caption)
                    .foregroundStyle(ClaudePalette.muted)
            }
            Grid(horizontalSpacing: 14, verticalSpacing: 14) {
                GridRow {
                    QuadrantCard(quadrant: .urgentImportant, showCompleted: showCompleted, onEdit: onEdit)
                    QuadrantCard(quadrant: .importantNotUrgent, showCompleted: showCompleted, onEdit: onEdit)
                }
                GridRow {
                    QuadrantCard(quadrant: .urgentNotImportant, showCompleted: showCompleted, onEdit: onEdit)
                    QuadrantCard(quadrant: .neither, showCompleted: showCompleted, onEdit: onEdit)
                }
            }
        }
    }
}

private struct MatrixQuickCaptureBar: View {
    @Environment(LabForgeViewModel.self) private var viewModel
    @State private var title = ""
    @State private var quadrant: EisenhowerQuadrant = .importantNotUrgent
    @State private var minutes = 15
    @State private var addToToday = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                TextField("快速记下一件事…", text: $title)
                    .claudeTextField(height: 38)
                    .onSubmit(add)
                Button(action: add) {
                    Label("添加", systemImage: "plus")
                }
                .buttonStyle(ClaudePrimaryButtonStyle(height: 38))
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            HStack(spacing: 14) {
                HStack(spacing: 4) {
                    ForEach(EisenhowerQuadrant.allCases) { q in
                        QuadrantChoicePill(quadrant: q, isSelected: quadrant == q) { quadrant = q }
                    }
                }
                Spacer(minLength: 8)
                Picker("", selection: $minutes) {
                    Text("15m").tag(15)
                    Text("25m").tag(25)
                    Text("45m").tag(45)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 150)
                Toggle("加入今日正事", isOn: $addToToday)
                    .toggleStyle(.checkbox)
                    .font(ClaudeTypography.caption)
                    .foregroundStyle(ClaudePalette.body)
                    .disabled(!viewModel.canAddDailyFocus)
            }
        }
        .claudeCard(.soft, padding: 16)
    }

    private func add() {
        guard viewModel.addTask(title: title, quadrant: quadrant, suggestedMinutes: minutes,
                                addToToday: addToToday && viewModel.canAddDailyFocus) != nil else { return }
        title = ""
        addToToday = false
    }
}

private struct QuadrantChoicePill: View {
    let quadrant: EisenhowerQuadrant
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Circle().fill(ClaudePalette.quadrant(quadrant)).frame(width: 6, height: 6)
                Text("Q\(quadrant.sortOrder + 1)")
                    .font(ClaudeTypography.caption.monospacedDigit())
                    .foregroundStyle(isSelected ? ClaudePalette.ink : ClaudePalette.muted)
            }
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(Capsule().fill(isSelected ? ClaudePalette.canvas : Color.clear))
            .overlay(Capsule().strokeBorder(isSelected ? ClaudePalette.hairline : ClaudePalette.hairlineSoft, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help(quadrant.title)
    }
}

private struct QuadrantCard: View {
    @Environment(LabForgeViewModel.self) private var viewModel
    let quadrant: EisenhowerQuadrant
    let showCompleted: Bool
    let onEdit: (TaskItem) -> Void

    private var headline: String {
        switch quadrant {
        case .urgentImportant: return "Q1 重要且紧急"
        case .importantNotUrgent: return "Q2 重要不紧急 · 巅峰主战场"
        case .urgentNotImportant: return "Q3 紧急不重要"
        case .neither: return "Q4 暂缓 / 清理"
        }
    }

    var body: some View {
        let tasks = viewModel.tasks(in: quadrant, includeCompleted: showCompleted)
        let emphasized = quadrant == .importantNotUrgent
        let shape = RoundedRectangle(cornerRadius: ClaudeRadius.lg, style: .continuous)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Circle().fill(ClaudePalette.quadrant(quadrant)).frame(width: 7, height: 7)
                Text(headline)
                    .font(ClaudeTypography.titleSM)
                    .foregroundStyle(ClaudePalette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 6)
                Text("\(tasks.filter { !$0.isCompleted }.count)")
                    .font(ClaudeTypography.number(12, weight: .medium))
                    .foregroundStyle(ClaudePalette.muted)
            }
            Text(quadrant.subtitle)
                .font(ClaudeTypography.caption)
                .foregroundStyle(ClaudePalette.mutedSoft)
            if tasks.isEmpty {
                Text(quadrant == .neither ? "清清爽爽。" : "暂时没有任务。")
                    .font(ClaudeTypography.bodySM)
                    .foregroundStyle(ClaudePalette.mutedSoft)
                    .padding(.vertical, 6)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(tasks.enumerated()), id: \.element.id) { index, task in
                        if index > 0 { ClaudeDivider(color: ClaudePalette.hairlineSoft) }
                        MatrixTaskRow(task: task, onEdit: { onEdit(task) })
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .frame(maxWidth: .infinity, minHeight: 200, alignment: .topLeading)
        .background(shape.fill(emphasized ? ClaudePalette.surfaceCard : ClaudePalette.canvas))
        .overlay(shape.strokeBorder(ClaudePalette.hairline, lineWidth: 1))
    }
}

private struct MatrixTaskRow: View {
    @Environment(LabForgeViewModel.self) private var viewModel
    let task: TaskItem
    let onEdit: () -> Void
    @State private var isHovered = false

    var body: some View {
        let isPinnedToday = task.isDailyFocus && task.plannedDateKey == viewModel.todayKey
        HStack(spacing: 10) {
            ClaudeCheckCircle(isOn: task.isCompleted, size: 16) { viewModel.toggleTaskCompleted(id: task.id) }
            VStack(alignment: .leading, spacing: 3) {
                Text(task.trimmedTitle)
                    .font(ClaudeTypography.bodyMD)
                    .foregroundStyle(task.isCompleted ? ClaudePalette.mutedSoft : ClaudePalette.ink)
                    .strikethrough(task.isCompleted, color: ClaudePalette.mutedSoft)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    if isPinnedToday {
                        Label("今日正事", systemImage: "pin.fill")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(ClaudePalette.accentForeground)
                    }
                    if !task.substeps.isEmpty {
                        SubstepProgressText(task: task)
                    }
                    Text("\(task.suggestedMinutes)m")
                        .font(ClaudeTypography.number(10.5))
                        .foregroundStyle(ClaudePalette.mutedSoft)
                }
            }
            Spacer(minLength: 6)
            if !task.isCompleted {
                StartTaskFocusButton(task: task, compact: true)
            }
            Menu {
                Button(isPinnedToday ? "移出今日正事" : "加入今日正事") {
                    viewModel.setDailyFocus(id: task.id, !isPinnedToday)
                }
                .disabled(!isPinnedToday && !viewModel.canAddDailyFocus)
                Menu("移到象限") {
                    ForEach(EisenhowerQuadrant.allCases.filter { $0 != task.quadrant }) { q in
                        Button("Q\(q.sortOrder + 1) \(q.title)") { viewModel.moveTask(id: task.id, to: q) }
                    }
                }
                Menu("放入时间盒") {
                    ForEach(TimeBoxSlot.allCases) { slot in
                        Button(slot.title) { viewModel.setTimeBox(id: task.id, slot) }
                    }
                    if task.timeBox != nil {
                        Divider()
                        Button("移出时间盒") { viewModel.setTimeBox(id: task.id, nil) }
                    }
                }
                Divider()
                Button("编辑…", action: onEdit)
                Button("删除", role: .destructive) { viewModel.deleteTask(id: task.id) }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ClaudePalette.muted)
                    .frame(width: 24, height: 24)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .opacity(isHovered ? 1 : 0.6)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture(count: 2, perform: onEdit)
    }
}

// MARK: - Spark notes

private struct SparkNotesSection: View {
    @Environment(LabForgeViewModel.self) private var viewModel
    @State private var draft = ""

    var body: some View {
        let notes = viewModel.unresolvedSparkNotes
        let resolvedCount = viewModel.data.sparkNotes.count - notes.count
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    TextField("脑子里冒出来的念头，先放这里…", text: $draft)
                        .claudeTextField(height: 38)
                        .onSubmit(add)
                    Button(action: add) { Label("存入", systemImage: "tray.and.arrow.down") }
                        .buttonStyle(ClaudePrimaryButtonStyle(height: 38))
                        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                Text("随时按 \(GlobalHotKeyService.quickCaptureShortcutLabel) 在任意应用中记下分心念头")
                    .font(ClaudeTypography.caption)
                    .foregroundStyle(ClaudePalette.mutedSoft)
            }
            .claudeCard(.soft, padding: 16)

            VStack(alignment: .leading, spacing: 12) {
                ClaudeCardHeader(title: "待处理 · \(notes.count) 条",
                                 subtitle: resolvedCount > 0 ? "已划掉 \(resolvedCount) 条" : "专注结束后再来清理，一条一条处理就好。")
                if notes.isEmpty {
                    Text("脑子很清爽。专注时冒出的念头，都可以先丢进来。")
                        .font(ClaudeTypography.bodySM)
                        .foregroundStyle(ClaudePalette.mutedSoft)
                        .padding(.vertical, 6)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(notes.enumerated()), id: \.element.id) { index, note in
                            if index > 0 { ClaudeDivider(color: ClaudePalette.hairlineSoft) }
                            SparkNoteRow(note: note)
                        }
                    }
                }
            }
            .claudeCard(.canvas, padding: 20)
        }
    }

    private func add() {
        if viewModel.addSparkNote(draft) { draft = "" }
    }
}

/// One unresolved spark note with its 1-click actions. `compact` is used by the menu bar popover.
struct SparkNoteRow: View {
    @Environment(LabForgeViewModel.self) private var viewModel
    let note: SparkNote
    var compact = false

    var body: some View {
        HStack(alignment: compact ? .center : .top, spacing: 10) {
            Circle()
                .fill(ClaudePalette.primary.opacity(0.6))
                .frame(width: 5, height: 5)
                .padding(.top, compact ? 0 : 7)
            VStack(alignment: .leading, spacing: 2) {
                Text(note.text)
                    .font(compact ? ClaudeTypography.bodySM : ClaudeTypography.bodyMD)
                    .foregroundStyle(ClaudePalette.ink)
                    .lineLimit(compact ? 1 : 3)
                    .truncationMode(.tail)
                if !compact {
                    Text(timestamp)
                        .font(ClaudeTypography.number(11))
                        .foregroundStyle(ClaudePalette.mutedSoft)
                }
            }
            Spacer(minLength: 6)
            if compact {
                actionsMenu
            } else {
                HStack(spacing: 6) {
                    Menu {
                        ForEach(EisenhowerQuadrant.allCases) { q in
                            Button("Q\(q.sortOrder + 1) \(q.title)") { viewModel.convertSparkNoteToTask(id: note.id, quadrant: q) }
                        }
                    } label: {
                        Text("转入矩阵")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .font(ClaudeTypography.caption)
                    Button("加入今日正事") { viewModel.convertSparkNoteToTask(id: note.id, addToToday: true) }
                        .buttonStyle(ClaudeSecondaryButtonStyle(compact: true))
                        .disabled(!viewModel.canAddDailyFocus)
                    Button("并入今日日志") { viewModel.appendSparkNoteToTodayLog(id: note.id) }
                        .buttonStyle(ClaudeSecondaryButtonStyle(compact: true))
                    Button("划掉") { viewModel.resolveSparkNote(id: note.id) }
                        .buttonStyle(ClaudeTextButtonStyle())
                        .padding(.leading, 4)
                }
            }
        }
        .padding(.vertical, compact ? 5 : 10)
        .contextMenu {
            Button("划掉") { viewModel.resolveSparkNote(id: note.id) }
            Button("删除", role: .destructive) { viewModel.deleteSparkNote(id: note.id) }
        }
    }

    private var actionsMenu: some View {
        Menu {
            Menu("转入矩阵") {
                ForEach(EisenhowerQuadrant.allCases) { q in
                    Button("Q\(q.sortOrder + 1) \(q.title)") { viewModel.convertSparkNoteToTask(id: note.id, quadrant: q) }
                }
            }
            Button("加入今日正事") { viewModel.convertSparkNoteToTask(id: note.id, addToToday: true) }
                .disabled(!viewModel.canAddDailyFocus)
            Button("并入今日日志") { viewModel.appendSparkNoteToTodayLog(id: note.id) }
            Divider()
            Button("划掉") { viewModel.resolveSparkNote(id: note.id) }
            Button("删除", role: .destructive) { viewModel.deleteSparkNote(id: note.id) }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(ClaudePalette.muted)
                .frame(width: 22, height: 22)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private var timestamp: String {
        let calendar = viewModel.calendar
        if calendar.isDate(note.createdAt, inSameDayAs: viewModel.now) {
            return "今天 \(LabForgeViewModel.timeString(note.createdAt))"
        }
        return "\(LabForgeViewModel.shortDate(note.createdAt)) \(LabForgeViewModel.timeString(note.createdAt))"
    }
}

// MARK: - Shared task pieces (also used by Today & the menu bar popover)

/// A core-task row: checkbox, title, badges, optional inline substeps, 1-click focus, edit, unpin.
struct CoreFocusTaskRow: View {
    @Environment(LabForgeViewModel.self) private var viewModel
    let task: TaskItem
    var showsSubsteps = false
    var compact = false
    var onEdit: (() -> Void)? = nil
    @State private var substepDraft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: compact ? 8 : 12) {
                ClaudeCheckCircle(isOn: task.isCompleted, size: compact ? 15 : 18) { viewModel.toggleTaskCompleted(id: task.id) }
                VStack(alignment: .leading, spacing: 4) {
                    Text(task.trimmedTitle)
                        .font(compact ? ClaudeTypography.bodySM : ClaudeTypography.bodyMD.weight(.medium))
                        .foregroundStyle(task.isCompleted ? ClaudePalette.mutedSoft : ClaudePalette.ink)
                        .strikethrough(task.isCompleted, color: ClaudePalette.mutedSoft)
                        .lineLimit(compact ? 1 : 2)
                    if !compact {
                        HStack(spacing: 6) {
                            QuadrantBadge(quadrant: task.quadrant)
                            if let slot = task.timeBox { TimeBoxBadge(slot: slot) }
                            if !task.substeps.isEmpty { SubstepProgressText(task: task) }
                        }
                    }
                }
                Spacer(minLength: 6)
                if !task.isCompleted {
                    StartTaskFocusButton(task: task, compact: compact)
                }
                if !compact {
                    if let onEdit {
                        Button(action: onEdit) { Image(systemName: "pencil") }
                            .buttonStyle(ClaudeIconButtonStyle(size: 28))
                            .help("编辑")
                    }
                    Button { viewModel.setDailyFocus(id: task.id, false) } label: { Image(systemName: "pin.slash") }
                        .buttonStyle(ClaudeIconButtonStyle(size: 28))
                        .help("移出今日正事（保留在矩阵）")
                }
            }
            if showsSubsteps && !compact {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(task.substeps) { step in
                        HStack(spacing: 8) {
                            ClaudeCheckCircle(isOn: step.isCompleted, size: 13) {
                                viewModel.toggleSubstep(taskID: task.id, substepID: step.id)
                            }
                            Text(step.title)
                                .font(ClaudeTypography.bodySM)
                                .foregroundStyle(step.isCompleted ? ClaudePalette.mutedSoft : ClaudePalette.body)
                                .strikethrough(step.isCompleted, color: ClaudePalette.mutedSoft)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Button { viewModel.removeSubstep(taskID: task.id, substepID: step.id) } label: {
                                Image(systemName: "xmark").font(.system(size: 9, weight: .medium))
                            }
                            .buttonStyle(ClaudeTextButtonStyle(color: ClaudePalette.mutedSoft))
                        }
                    }
                    if task.substeps.count < TaskItem.maxSubsteps && !task.isCompleted {
                        HStack(spacing: 8) {
                            Image(systemName: "plus")
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(ClaudePalette.mutedSoft)
                                .frame(width: 13)
                            TextField("拆一个 15 分钟能完成的小交付…", text: $substepDraft)
                                .textFieldStyle(.plain)
                                .font(ClaudeTypography.bodySM)
                                .foregroundStyle(ClaudePalette.body)
                                .onSubmit {
                                    viewModel.addSubstep(taskID: task.id, title: substepDraft)
                                    substepDraft = ""
                                }
                        }
                    }
                }
                .padding(.leading, 30)
            }
        }
        .padding(compact ? 0 : 14)
        .background {
            if !compact {
                RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous).fill(ClaudePalette.surfaceSoft)
            }
        }
        .overlay {
            if !compact {
                RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous)
                    .strokeBorder(isActiveTask ? ClaudePalette.primary.opacity(0.5) : ClaudePalette.hairline, lineWidth: 1)
            }
        }
    }

    private var isActiveTask: Bool { viewModel.isActive && viewModel.activeFocusTaskID == task.id }
}

/// Plays "专注 15m" for a task, or shows a calm "专注中" marker when it is the running one.
struct StartTaskFocusButton: View {
    @Environment(LabForgeViewModel.self) private var viewModel
    let task: TaskItem
    var compact = false

    var body: some View {
        if viewModel.isActive && viewModel.activeFocusTaskID == task.id {
            HStack(spacing: 4) {
                StatusDot(active: true)
                Text("专注中")
                    .font(ClaudeTypography.caption)
                    .foregroundStyle(ClaudePalette.accentForeground)
            }
            .fixedSize()
        } else if compact {
            Button { viewModel.startFocus(task: task) } label: {
                Image(systemName: "play.fill").font(.system(size: 9, weight: .medium))
            }
            .buttonStyle(ClaudeIconButtonStyle(size: 24))
            .help("专注 \(task.suggestedMinutes) 分钟")
        } else {
            Button { viewModel.startFocus(task: task) } label: {
                Label("专注 \(task.suggestedMinutes)m", systemImage: "play.fill")
                    .font(ClaudeTypography.caption.monospacedDigit())
            }
            .buttonStyle(ClaudeSecondaryButtonStyle(height: 28, compact: true))
        }
    }
}

struct SubstepProgressText: View {
    let task: TaskItem

    var body: some View {
        let done = task.substeps.filter(\.isCompleted).count
        HStack(spacing: 3) {
            Image(systemName: "list.bullet")
                .font(.system(size: 9, weight: .medium))
            Text("\(done)/\(task.substeps.count)")
                .font(ClaudeTypography.number(10.5, weight: .medium))
        }
        .foregroundStyle(done == task.substeps.count ? ClaudePalette.accentForeground : ClaudePalette.mutedSoft)
        .help("小步骤进度")
    }
}

/// Single-line task line used inside time-box cards.
private struct CompactTaskLine: View {
    @Environment(LabForgeViewModel.self) private var viewModel
    let task: TaskItem
    let onEdit: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            ClaudeCheckCircle(isOn: task.isCompleted, size: 14) { viewModel.toggleTaskCompleted(id: task.id) }
            Text(task.trimmedTitle)
                .font(ClaudeTypography.bodySM)
                .foregroundStyle(task.isCompleted ? ClaudePalette.mutedSoft : ClaudePalette.ink)
                .strikethrough(task.isCompleted, color: ClaudePalette.mutedSoft)
                .lineLimit(1)
            if task.isDailyFocus {
                Image(systemName: "pin.fill")
                    .font(.system(size: 8.5, weight: .medium))
                    .foregroundStyle(ClaudePalette.accentForeground)
                    .help("今日正事")
            }
            Spacer(minLength: 4)
            if !task.isCompleted { StartTaskFocusButton(task: task, compact: true) }
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2, perform: onEdit)
        .contextMenu {
            Button("编辑…", action: onEdit)
            Button("移出时间盒") { viewModel.setTimeBox(id: task.id, nil) }
        }
    }
}

/// Compact single-line "添加今日正事…" input.
struct CoreTaskQuickAddField: View {
    @Environment(LabForgeViewModel.self) private var viewModel
    var height: CGFloat = 36
    var placeholder = "添加今日正事…"
    @State private var draft = ""

    var body: some View {
        HStack(spacing: 8) {
            TextField(placeholder, text: $draft)
                .claudeTextField(height: height)
                .onSubmit(add)
            Button(action: add) { Image(systemName: "plus") }
                .buttonStyle(ClaudeIconButtonStyle(size: height - 4))
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("加入今日正事")
        }
    }

    private func add() {
        if viewModel.addTask(title: draft, addToToday: true) != nil { draft = "" }
    }
}

// MARK: - Task editor

struct TaskEditorSheet: View {
    @Environment(LabForgeViewModel.self) private var viewModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft: TaskItem
    @State private var newSubstep = ""

    init(task: TaskItem) {
        _draft = State(initialValue: task)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("编辑任务")
                .claudeDisplay(26)
                .foregroundStyle(ClaudePalette.ink)

            field("标题") {
                TextField("任务标题", text: $draft.title)
                    .claudeTextField()
            }
            field("备注") {
                ClaudeTextEditor(text: $draft.notes, placeholder: "可选：背景、链接、注意事项", minHeight: 64)
            }
            HStack(alignment: .top, spacing: 16) {
                field("象限") {
                    Picker("", selection: $draft.quadrant) {
                        ForEach(EisenhowerQuadrant.allCases) { q in
                            Text("Q\(q.sortOrder + 1) \(q.title)").tag(q)
                        }
                    }
                    .labelsHidden()
                }
                field("时间盒") {
                    Picker("", selection: $draft.timeBox) {
                        Text("不放入").tag(TimeBoxSlot?.none)
                        ForEach(TimeBoxSlot.allCases) { slot in
                            Text(slot.title).tag(TimeBoxSlot?.some(slot))
                        }
                    }
                    .labelsHidden()
                }
            }
            HStack(alignment: .top, spacing: 16) {
                field("分类") {
                    Picker("", selection: $draft.category) {
                        ForEach(SessionCategory.allCases) { c in Text(c.title).tag(c) }
                    }
                    .labelsHidden()
                }
                field("建议专注时长") {
                    HStack(spacing: 8) {
                        Picker("", selection: $draft.suggestedMinutes) {
                            ForEach(minuteOptions, id: \.self) { Text("\($0)m").tag($0) }
                        }
                        .labelsHidden()
                    }
                }
            }
            Toggle("设为今日核心正事", isOn: $draft.isDailyFocus)
                .toggleStyle(.checkbox)
                .font(ClaudeTypography.bodySM)
                .foregroundStyle(ClaudePalette.body)

            field("小步骤（最多 3 个可交付的小块）") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach($draft.substeps) { $step in
                        HStack(spacing: 8) {
                            Toggle("", isOn: $step.isCompleted)
                                .toggleStyle(.checkbox)
                                .labelsHidden()
                            TextField("小步骤", text: $step.title)
                                .claudeTextField(height: 32)
                            Button {
                                draft.substeps.removeAll { $0.id == step.id }
                            } label: {
                                Image(systemName: "minus")
                            }
                            .buttonStyle(ClaudeIconButtonStyle(size: 26))
                        }
                    }
                    if draft.substeps.count < TaskItem.maxSubsteps {
                        HStack(spacing: 8) {
                            TextField("添加一个小步骤…", text: $newSubstep)
                                .claudeTextField(height: 32)
                                .onSubmit(addSubstep)
                            Button(action: addSubstep) { Image(systemName: "plus") }
                                .buttonStyle(ClaudeIconButtonStyle(size: 26))
                                .disabled(newSubstep.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                }
            }

            HStack {
                Button("删除任务", role: .destructive) {
                    viewModel.deleteTask(id: draft.id)
                    dismiss()
                }
                .buttonStyle(ClaudeTextButtonStyle(color: ClaudePalette.error))
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(ClaudeSecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    addSubstep()
                    viewModel.updateTask(draft)
                    dismiss()
                }
                .buttonStyle(ClaudePrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(draft.trimmedTitle.isEmpty)
            }
        }
        .padding(28)
        .frame(width: 520)
        .background(ClaudePalette.canvas)
    }

    private var minuteOptions: [Int] {
        let base = [5, 10, 15, 20, 25, 30, 45, 60, 90, 120]
        return base.contains(draft.suggestedMinutes) ? base : (base + [draft.suggestedMinutes]).sorted()
    }

    private func addSubstep() {
        let text = newSubstep.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, draft.substeps.count < TaskItem.maxSubsteps else { return }
        draft.substeps.append(TaskSubstep(title: text))
        newSubstep = ""
    }

    private func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(ClaudeTypography.caption)
                .foregroundStyle(ClaudePalette.muted)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
