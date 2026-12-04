import LabForgeCore
import SwiftUI

struct TodayDashboardView: View {
    @Environment(LabForgeViewModel.self) private var viewModel
    @State private var isEditingProfile = false
    @State private var isAddingCompactHardEvent = false

    var body: some View {
        @Bindable var vm = viewModel
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                if viewModel.shouldShowGentleWakePrompt {
                    GentleWakeBanner()
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                if let prompt = viewModel.pendingSleepRecovery {
                    SessionRecoveryBanner(prompt: prompt)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                if let notice = viewModel.autoClosedNotice {
                    AutoClosedNoticeBanner(notice: notice)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                if let prompt = viewModel.focusCompletionPrompt {
                    FocusCompletionBanner(prompt: prompt)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                if viewModel.isShutdownDue {
                    ShutdownDueBanner()
                        .transition(.opacity.combined(with: .move(edge: .top)))
                } else if viewModel.isShutdownCompletedToday && !viewModel.isActive {
                    ShutdownCompletedNote()
                        .transition(.opacity)
                }
                if viewModel.hasEarnedGuiltFreePlay {
                    GuiltFreePlayBanner()
                        .transition(.opacity)
                }
                if viewModel.isInSingleTaskWallMode {
                    HeroCheckInCard()
                        .frame(maxWidth: .infinity)
                    SingleTaskWallCard()
                } else {
                    HStack(alignment: .top, spacing: 20) {
                        HeroCheckInCard()
                            .frame(maxWidth: .infinity)
                        QuoteCard()
                            .frame(width: 300)
                    }
                    HStack(alignment: .top, spacing: 20) {
                        TodayCoreTasksCard()
                        TodaySparkNotesCard()
                            .frame(width: 300)
                    }
                    HStack(alignment: .top, spacing: 20) {
                        GoalAndLogCard()
                        VStack(alignment: .leading, spacing: 20) {
                            if !viewModel.todayHardEvents.isEmpty
                                || isAddingCompactHardEvent
                                || viewModel.hiddenWrittenCalendarPrompt != nil {
                                HardEventsCard(compact: true, externalIsAdding: $isAddingCompactHardEvent)
                            }
                            TodaySessionsCard()
                        }
                        .frame(width: 300)
                    }
                }
            }
            .padding(.horizontal, 36)
            .padding(.vertical, 32)
            .frame(maxWidth: 1100, alignment: .leading)
        }
        .scrollContentBackground(.hidden)
        .animation(.easeOut(duration: 0.2), value: viewModel.pendingSleepRecovery)
        .animation(.easeOut(duration: 0.2), value: viewModel.autoClosedNotice)
        .animation(.easeOut(duration: 0.2), value: viewModel.focusCompletionPrompt)
        .animation(.easeOut(duration: 0.2), value: viewModel.shouldShowGentleWakePrompt)
        .animation(.easeOut(duration: 0.2), value: viewModel.isShutdownDue)
        .animation(.easeOut(duration: 0.2), value: viewModel.isInSingleTaskWallMode)
        .sheet(isPresented: $isEditingProfile) {
            QuickProfileEditorSheet(researcherName: $vm.researcherName, labName: $vm.labName,
                                    researchFocus: $vm.researchFocus)
                .preferredColorScheme(viewModel.preferredColorScheme)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(LabForgeViewModel.chineseDate(viewModel.now)).claudeEyebrow(ClaudePalette.primary)
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(viewModel.greeting)
                    .claudeDisplay(40)
                    .foregroundStyle(ClaudePalette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Button {
                    isEditingProfile = true
                } label: {
                    Image(systemName: "pencil")
                }
                .buttonStyle(ClaudeIconButtonStyle(size: 28))
                .help("编辑资料")
                .accessibilityLabel("编辑资料")
            }
            Text(viewModel.statusLine)
                .font(ClaudeTypography.bodyMD)
                .foregroundStyle(ClaudePalette.muted)
        }
    }
}

// MARK: - Hero

private struct HeroCheckInCard: View {
    @Environment(LabForgeViewModel.self) private var viewModel

    var body: some View {
        @Bindable var vm = viewModel
        let streak = viewModel.streak
        let rank = viewModel.rankProgress
        let week = viewModel.weeklyProgress

        ZStack {
            VStack(alignment: .leading, spacing: 22) {
                HStack {
                    HStack(spacing: 8) {
                        StatusDot(active: viewModel.isActive)
                        Text(stateCaption)
                            .font(ClaudeTypography.caption)
                            .foregroundStyle(ClaudePalette.muted)
                        if viewModel.showsSystemFocusPill {
                            ClaudeBadgePill(text: "勿扰中", systemImage: "moon.fill", style: .neutral)
                                .help("系统勿扰已由 LabForge 开启，收工后自动关闭")
                        }
                    }
                    Spacer()
                    ClaudeBadgePill(text: rank.currentRank.title, systemImage: rank.currentRank.symbolName, style: .neutral)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(timerText)
                        .font(ClaudeTypography.heroTimer)
                        .foregroundStyle(ClaudePalette.ink)
                        .contentTransition(.numericText())
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    Text(timerSubtitle)
                        .font(ClaudeTypography.bodySM)
                        .foregroundStyle(ClaudePalette.muted)
                }

                if let insight = viewModel.nextHardEventInsight, !viewModel.isInSingleTaskWallMode {
                    NextHardEventStrip(insight: insight)
                }

                if !viewModel.isActive {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("专注起步时长")
                            .font(ClaudeTypography.caption)
                            .foregroundStyle(ClaudePalette.mutedSoft)
                        FocusModeStrip(selection: $vm.selectedTimerMode)
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text(viewModel.isActive ? "本次专注分类" : "下一段专注分类")
                        .font(ClaudeTypography.caption)
                        .foregroundStyle(ClaudePalette.mutedSoft)
                    ViewThatFits(in: .horizontal) {
                        CategorySelectorStrip(selection: $vm.activeCategory)
                        CategorySelectorStrip(selection: $vm.activeCategory, compact: true)
                    }
                }

                VStack(spacing: 8) {
                    Button(action: viewModel.toggleCheckIn) {
                        Label(viewModel.isActive ? "结束本次专注" : MenuBarPopoverView.primaryCTA(for: viewModel.selectedTimerMode),
                              systemImage: viewModel.isActive ? "stop.circle" : "play.fill")
                            .font(.system(size: 15, weight: .medium))
                    }
                    .buttonStyle(ClaudePrimaryButtonStyle(fullWidth: true, height: 48))
                    .keyboardShortcut(.return, modifiers: [.command])

                    HStack(spacing: 10) {
                        Text(shortcutHint)
                            .font(ClaudeTypography.number(11))
                            .foregroundStyle(ClaudePalette.mutedSoft)
                        if viewModel.isActive && viewModel.focusCompletionPrompt == nil {
                            Text("·").foregroundStyle(ClaudePalette.mutedSoft)
                            Button(action: viewModel.startPowerNap) {
                                Label("收工午睡 20m", systemImage: "moon.zzz")
                            }
                            .buttonStyle(ClaudeTextButtonStyle(color: ClaudePalette.accentForeground))
                            .help("结束本次专注并开启 20 分钟午睡重启")
                        } else if !viewModel.isActive && viewModel.restRemainingSeconds == nil {
                            Text("·").foregroundStyle(ClaudePalette.mutedSoft)
                            Button(action: viewModel.startPowerNap) {
                                Label("午睡 20m", systemImage: "moon.zzz")
                            }
                            .buttonStyle(ClaudeTextButtonStyle(color: ClaudePalette.accentForeground))
                            .help("20 分钟午睡重启，到点温和唤醒，不睡过头")
                        } else if !viewModel.isActive, viewModel.restRemainingSeconds != nil {
                            Text("·").foregroundStyle(ClaudePalette.mutedSoft)
                            Button(viewModel.isCurrentRestPowerNap ? "提前醒来" : "跳过休息", action: viewModel.skipRest)
                                .buttonStyle(ClaudeTextButtonStyle())
                        }
                    }
                    .frame(maxWidth: .infinity)
                }

                HStack(spacing: 24) {
                    metric(icon: "flame.fill", label: "当前连胜", value: "\(streak.currentStreak) 天",
                           tint: streak.isCheckedInToday ? ClaudePalette.primary : ClaudePalette.mutedSoft)
                    metric(icon: "trophy", label: "最长连胜", value: "\(streak.longestStreak) 天", tint: ClaudePalette.accentAmber)
                    metric(icon: "hourglass", label: "累计", value: String(format: "%.1f h", rank.totalHours), tint: ClaudePalette.muted)
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(viewModel.peakTargetLabel)
                            .font(ClaudeTypography.caption)
                            .foregroundStyle(ClaudePalette.muted)
                        Spacer()
                        Text("\(DurationFormatter.menuBarDuration(viewModel.todayTotalSeconds)) / \(DurationFormatter.shortHours(viewModel.dailyTargetSeconds)) · \(Int((viewModel.dailyTargetProgress * 100).rounded()))%")
                            .font(ClaudeTypography.number(12, weight: .medium))
                            .foregroundStyle(ClaudePalette.body)
                    }
                    PeakHoursBlocksBar(fractions: viewModel.peakBlockFractions, height: 12)
                    HStack {
                        Text("本周节奏")
                            .font(ClaudeTypography.caption)
                            .foregroundStyle(ClaudePalette.muted)
                        Spacer()
                        Text("本周守住 \(week.activeDays) / \(week.weeklyFocusDaysTarget) 个专注日")
                            .font(ClaudeTypography.number(12, weight: .medium))
                            .foregroundStyle(week.remainingFocusDays == 0 ? ClaudePalette.accentForeground : ClaudePalette.body)
                    }
                    .padding(.top, 4)
                    HStack {
                        Text("本周目标")
                            .font(ClaudeTypography.caption)
                            .foregroundStyle(ClaudePalette.muted)
                        Spacer()
                        Text(String(format: "本周 %.1fh / %.1fh · %d%%", week.totalSeconds / 3600, week.targetSeconds / 3600,
                                    Int((week.progress * 100).rounded())))
                            .font(ClaudeTypography.number(12, weight: .medium))
                            .foregroundStyle(ClaudePalette.body)
                    }
                    .padding(.top, 4)
                    ClaudeProgressBar(value: week.progress, height: 5, fill: ClaudePalette.primary.opacity(0.75))
                }
            }
            SparkCelebrationView(trigger: viewModel.celebration)
        }
        .claudeCard(.canvas, padding: 28, radius: ClaudeRadius.xl)
    }

    private var stateCaption: String {
        if viewModel.activeRemainingSeconds != nil {
            if let title = viewModel.activeFocusTask?.trimmedTitle, !title.isEmpty { return "专注倒计时 · \(title)" }
            return "专注倒计时 · \(viewModel.activePlannedMinutes ?? 15) 分钟"
        }
        if viewModel.isActive { return viewModel.focusCompletionPrompt != nil ? "已到点 · 计时继续" : "专注进行中" }
        if viewModel.restRemainingSeconds != nil { return viewModel.isCurrentRestPowerNap ? "午睡重启中 · 到点温和唤醒" : "休息中" }
        return viewModel.todaySessions.isEmpty ? "今天还没开始 · 随时都好" : "今日已收工"
    }

    private var timerText: String {
        if let remaining = viewModel.activeRemainingSeconds { return LabForgeViewModel.countdownString(remaining) }
        if !viewModel.isActive, let rest = viewModel.restRemainingSeconds { return LabForgeViewModel.countdownString(rest) }
        return DurationFormatter.liveTimer(viewModel.isActive ? viewModel.activeElapsedSeconds : viewModel.todayTotalSeconds)
    }

    private var timerSubtitle: String {
        let today = DurationFormatter.humanReadable(viewModel.todayTotalSeconds)
        if viewModel.activeRemainingSeconds != nil { return "剩余时间 · 今日累计 \(today)" }
        if viewModel.isActive { return "本次专注 · 今日累计 \(today)" }
        if viewModel.restRemainingSeconds != nil {
            return "\(viewModel.isCurrentRestPowerNap ? "午睡剩余" : "休息剩余") · 今日累计 \(today)"
        }
        return "今日累计时长"
    }

    private var shortcutHint: String {
        let action = viewModel.isActive ? "收工" : "开始"
        if viewModel.isGlobalShortcutRegistered {
            return "⌘↩ \(action) · 任意应用中 \(GlobalHotKeyService.shortcutLabel)"
        }
        return "⌘↩ 快速\(action)"
    }

    private func metric(icon: String, label: String, value: String, tint: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(ClaudeTypography.caption)
                    .foregroundStyle(ClaudePalette.mutedSoft)
                Text(value)
                    .font(ClaudeTypography.number(15, weight: .medium))
                    .foregroundStyle(ClaudePalette.ink)
            }
        }
    }
}

// MARK: - Quote

private struct QuoteCard: View {
    @Environment(LabForgeViewModel.self) private var viewModel

    var body: some View {
        let quote = viewModel.currentQuote
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("每日一言").claudeEyebrow()
                Spacer()
                Button(action: viewModel.nextQuote) {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(ClaudeIconButtonStyle(size: 28))
                .help("换一句")
            }
            Text(quote.text)
                .font(ClaudeTypography.quote)
                .tracking(ClaudeTracking.quote)
                .lineSpacing(5)
                .foregroundStyle(ClaudePalette.ink)
                .fixedSize(horizontal: false, vertical: true)
                .id(quote.id)
                .transition(.opacity)
            Spacer(minLength: 0)
            HStack {
                Text("—— \(quote.author)")
                    .font(ClaudeTypography.bodySM)
                    .foregroundStyle(ClaudePalette.muted)
                    .lineLimit(1)
                Spacer()
                ClaudeBadgePill(text: quote.tag, style: .amber)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .claudeCard(.card, padding: 24)
        .animation(.easeOut(duration: 0.25), value: quote.id)
    }
}

// MARK: - Goal & log

private struct GoalAndLogCard: View {
    @Environment(LabForgeViewModel.self) private var viewModel

    var body: some View {
        @Bindable var vm = viewModel
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 10) {
                ClaudeCardHeader(title: "今日实验目标", subtitle: "可选 · 没有绑定任务时，会作为专注的目标")
                TextField("例如：完成 CD8⁺ T 细胞流式染色", text: $vm.todayGoal)
                    .claudeTextField()
                let current = viewModel.todayGoal.trimmingCharacters(in: .whitespacesAndNewlines)
                let suggestions = Array(viewModel.recentGoals.filter { $0 != current }.prefix(4))
                if !suggestions.isEmpty {
                    HStack(alignment: .top, spacing: 8) {
                        Text("最近")
                            .font(ClaudeTypography.caption)
                            .foregroundStyle(ClaudePalette.mutedSoft)
                            .padding(.top, 4)
                        ClaudeFlowLayout(spacing: 6, lineSpacing: 6) {
                            ForEach(suggestions, id: \.self) { goal in
                                SuggestionPill(text: goal) { vm.todayGoal = goal }
                            }
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                ClaudeCardHeader(title: "今日科研日志",
                                 subtitle: viewModel.canEditTodayLog ? "可选 · 记录步骤、现象与下一步，自动保存" : "可选 · 开始专注后即可记录")
                ClaudeTextEditor(text: $vm.todayLog,
                                 placeholder: viewModel.canEditTodayLog ? "今天观察到了什么？哪一步需要调整？" : "先开始一段专注",
                                 minHeight: 140,
                                 isDisabled: !viewModel.canEditTodayLog)
            }
        }
        .claudeCard(.canvas, padding: 24)
    }
}

// MARK: - Sessions

private struct TodaySessionsCard: View {
    @Environment(LabForgeViewModel.self) private var viewModel

    var body: some View {
        let sessions = viewModel.todaySessions
        VStack(alignment: .leading, spacing: 14) {
            ClaudeCardHeader(title: "今日记录", subtitle: "\(sessions.count) 段 · \(DurationFormatter.humanReadable(viewModel.todayTotalSeconds))")
            if sessions.isEmpty {
                Text("还没有记录。每一段专注都会安静地出现在这里。")
                    .font(ClaudeTypography.bodySM)
                    .foregroundStyle(ClaudePalette.mutedSoft)
                    .padding(.vertical, 8)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(sessions.reversed().enumerated()), id: \.element.id) { index, session in
                        if index > 0 { ClaudeDivider(color: ClaudePalette.hairlineSoft) }
                        row(session)
                    }
                }
            }
            Button {
                viewModel.isReportSheetPresented = true
            } label: {
                Label("生成今日科研战报", systemImage: "doc.richtext")
            }
            .buttonStyle(ClaudeSecondaryButtonStyle(fullWidth: true))
        }
        .claudeCard(.soft, padding: 24)
    }

    private func row(_ session: LabSession) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(session.isActive ? ClaudePalette.accentTeal : ClaudePalette.category(session.category).opacity(0.8))
                .frame(width: 6, height: 6)
                .padding(.top, 6)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("\(LabForgeViewModel.timeString(session.startTime)) – \(session.endTime.map(LabForgeViewModel.timeString) ?? "进行中")")
                        .font(ClaudeTypography.number(13, weight: .medium))
                        .foregroundStyle(ClaudePalette.ink)
                        .lineLimit(1)
                    CategoryTagPill(category: session.category, compact: true)
                }
                if !session.goal.isEmpty {
                    Text(session.goal)
                        .font(ClaudeTypography.bodySM)
                        .foregroundStyle(ClaudePalette.muted)
                        .lineLimit(1)
                }
            }
            Spacer()
            Text(DurationFormatter.menuBarDuration(session.duration(asOf: viewModel.now)))
                .font(ClaudeTypography.number(13))
                .foregroundStyle(ClaudePalette.body)
        }
        .padding(.vertical, 9)
    }
}

// MARK: - Core tasks & spark notes

private struct TodayCoreTasksCard: View {
    @Environment(LabForgeViewModel.self) private var viewModel
    @State private var editingTask: TaskItem?

    var body: some View {
        let tasks = viewModel.dailyFocusTasks
        VStack(alignment: .leading, spacing: 14) {
            ClaudeCardHeader(title: "今日核心正事（1–3 件）",
                             subtitle: tasks.isEmpty ? "只写最重要的一件也可以" : "已完成 \(tasks.filter(\.isCompleted).count) / \(tasks.count) · 做完就安心休息") {
                Button("整理计划与矩阵 →") { viewModel.selectedTab = .plan }
                    .buttonStyle(ClaudeTextButtonStyle(color: ClaudePalette.accentForeground))
            }
            if !tasks.isEmpty {
                VStack(spacing: 8) {
                    ForEach(tasks) { task in
                        CoreFocusTaskRow(task: task, showsSubsteps: true, onEdit: { editingTask = task })
                    }
                }
            }
            if tasks.count < TaskPlanningEngine.maxDailyFocusTasks {
                CoreTaskQuickAddField(placeholder: tasks.isEmpty ? "今天最重要的一件事是…" : "添加今日正事…")
            }
        }
        .claudeCard(.canvas, padding: 24)
        .sheet(item: $editingTask) { task in
            TaskEditorSheet(task: task)
                .environment(viewModel)
                .preferredColorScheme(viewModel.preferredColorScheme)
        }
    }
}

private struct TodaySparkNotesCard: View {
    @Environment(LabForgeViewModel.self) private var viewModel

    var body: some View {
        let notes = viewModel.unresolvedSparkNotes
        VStack(alignment: .leading, spacing: 12) {
            ClaudeCardHeader(title: "闪念便条", subtitle: notes.isEmpty ? "专注时的杂念，先存起来" : "\(notes.count) 条待处理") {
                Button {
                    viewModel.openQuickCapture()
                } label: {
                    Image(systemName: "square.and.pencil")
                }
                .buttonStyle(ClaudeIconButtonStyle(size: 28))
                .help("速记 \(GlobalHotKeyService.quickCaptureShortcutLabel)")
            }
            if notes.isEmpty {
                Text("随时按 \(GlobalHotKeyService.quickCaptureShortcutLabel)，在任意应用中记下分心念头。")
                    .font(ClaudeTypography.bodySM)
                    .foregroundStyle(ClaudePalette.mutedSoft)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(notes.prefix(4).enumerated()), id: \.element.id) { index, note in
                        if index > 0 { ClaudeDivider(color: ClaudePalette.hairlineSoft) }
                        SparkNoteRow(note: note, compact: true)
                    }
                }
                if notes.count > 4 {
                    Button("查看全部 \(notes.count) 条 →") { viewModel.selectedTab = .plan }
                        .buttonStyle(ClaudeTextButtonStyle())
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .claudeCard(.soft, padding: 20)
    }
}

// MARK: - Gentle wake & completion banners

/// First open of the day: never scolds for waking late, offers a 15-minute warm-up.
private struct GentleWakeBanner: View {
    @Environment(LabForgeViewModel.self) private var viewModel

    var body: some View {
        let first = viewModel.latestTomorrowFirstStep
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: "sunrise")
                .font(.system(size: 17, weight: .regular))
                .foregroundStyle(ClaudePalette.accentForeground)
                .frame(width: 36, height: 36)
                .background(Circle().fill(ClaudePalette.canvas))
                .overlay(Circle().strokeBorder(ClaudePalette.hairline, lineWidth: 1))
            VStack(alignment: .leading, spacing: 4) {
                Text("醒来就是好时候")
                    .font(ClaudeTypography.serif(18))
                    .tracking(-0.3)
                    .foregroundStyle(ClaudePalette.ink)
                Text(first.map { "昨晚留给自己的第一步：「\($0.step)」。先做 15 分钟，热起来再说。" }
                     ?? "不用和早起的人比。先专注 15 分钟，热起来再决定今天的节奏。")
                    .font(ClaudeTypography.bodySM)
                    .foregroundStyle(ClaudePalette.body)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button {
                        viewModel.startFocus(mode: .fifteen, goalOverride: first?.step)
                        viewModel.dismissGentleWakePrompt()
                    } label: {
                        Label(first == nil ? "先专注 15 分钟" : "直接 15m 开干", systemImage: "play.fill")
                    }
                    .buttonStyle(ClaudePrimaryButtonStyle(height: 32))
                    Button("稍后再说", action: viewModel.dismissGentleWakePrompt)
                        .buttonStyle(ClaudeTextButtonStyle())
                        .padding(.leading, 6)
                }
                .padding(.top, 6)
            }
            Spacer(minLength: 0)
        }
        .claudeCard(.soft, padding: 18)
    }
}

/// Countdown reached: the session keeps running until the user picks what's next.
private struct FocusCompletionBanner: View {
    @Environment(LabForgeViewModel.self) private var viewModel
    let prompt: FocusCompletionPrompt

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: "checkmark.seal")
                .font(.system(size: 17, weight: .regular))
                .foregroundStyle(ClaudePalette.accentForeground)
                .frame(width: 36, height: 36)
                .background(Circle().fill(ClaudePalette.canvas))
                .overlay(Circle().strokeBorder(ClaudePalette.hairline, lineWidth: 1))
            VStack(alignment: .leading, spacing: 4) {
                Text("这 \(prompt.plannedMinutes) 分钟完成了")
                    .font(ClaudeTypography.serif(18))
                    .tracking(-0.3)
                    .foregroundStyle(ClaudePalette.ink)
                Text(FocusCompletionCopy.subject(prompt).map { "\($0) · 计时仍在继续，不丢一秒。状态正好就顺手继续，累了就休息 5 分钟，犯困就午睡 20 分钟。" }
                     ?? "计时仍在继续，不丢一秒。状态正好就顺手继续，累了就休息 5 分钟，犯困就午睡 20 分钟。")
                    .font(ClaudeTypography.bodySM)
                    .foregroundStyle(ClaudePalette.body)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("顺手继续", action: viewModel.continueAfterCountdown)
                        .buttonStyle(ClaudePrimaryButtonStyle(height: 32))
                    Button("休息 5m") { viewModel.finishAndStartRest() }
                        .buttonStyle(ClaudeSecondaryButtonStyle(height: 32, compact: true))
                    Button("午睡 20m", action: viewModel.startPowerNap)
                        .buttonStyle(ClaudeSecondaryButtonStyle(height: 32, compact: true))
                        .help("结束本轮并开始 20 分钟午睡重启，到点温和唤醒")
                    Button("收工") { viewModel.finishFocusSession() }
                        .buttonStyle(ClaudeSecondaryButtonStyle(height: 32, compact: true))
                    if prompt.substepID != nil {
                        Button("完成本轮小步并休息 5m") { viewModel.finishAndStartRest(completeActiveSubstep: true) }
                            .buttonStyle(ClaudeTextButtonStyle(color: ClaudePalette.accentForeground))
                            .padding(.leading, 6)
                        Button("完成本轮小步并收工") { viewModel.finishFocusSession(completeActiveSubstep: true) }
                            .buttonStyle(ClaudeTextButtonStyle(color: ClaudePalette.accentForeground))
                            .padding(.leading, 6)
                    } else if prompt.taskID != nil {
                        Button("完成任务并收工") { viewModel.finishFocusSession(completeActiveTask: true) }
                            .buttonStyle(ClaudeTextButtonStyle(color: ClaudePalette.accentForeground))
                            .padding(.leading, 6)
                    }
                }
                .padding(.top, 6)
            }
            Spacer(minLength: 0)
        }
        .claudeCard(.soft, padding: 18)
    }
}

/// Shared copy for the countdown-completion prompt (dashboard banner + menu bar card).
enum FocusCompletionCopy {
    /// "「论文初稿」第 1 轮（45 分钟）" / "「论文初稿」" / nil.
    static func subject(_ prompt: FocusCompletionPrompt) -> String? {
        guard let title = prompt.taskTitle else { return nil }
        return prompt.substepTitle.map { "「\(title)」\($0)" } ?? "「\(title)」"
    }
}
