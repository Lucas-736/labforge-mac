import LabForgeCore
import SwiftUI

/// 「今日」: editorial header, calm banners, the hero focus card, quote, core tasks, schedule and log.
struct IOSTodayView: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: IOSClaudeSpacing.lg) {
                    IOSTodayHeader()
                    IOSTodayBanners()
                    IOSTodayHeroCard()
                    if !viewModel.isInSingleTaskWallMode {
                        if viewModel.hasEarnedGuiltFreePlay { IOSGuiltFreePlayBanner() }
                        IOSTodayQuoteCard()
                        IOSTodayCoreTasksCard()
                        IOSTodayScheduleCard()
                        IOSTodayGoalAndLogCard()
                    }
                }
                .padding(.horizontal, IOSClaudeSpacing.page)
                .padding(.top, IOSClaudeSpacing.xs)
                .padding(.bottom, IOSClaudeSpacing.xxl)
            }
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await viewModel.pullToRefreshSync() }
            .claudePageBackground()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbarContent }
            .claudeNavigationChrome()
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            HStack(spacing: 6) {
                IOSLabForgeMarkView(size: 16)
                Text("LabForge")
                    .font(IOSClaudeTypography.serif(17))
                    .foregroundStyle(IOSClaudePalette.ink)
            }
            .accessibilityElement(children: .combine)
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button {
                viewModel.isSparkCapturePresented = true
            } label: {
                Image(systemName: viewModel.isActive ? "bolt" : "sparkles")
            }
            .accessibilityLabel("记下闪念")
            if viewModel.shutdownEnabled || viewModel.isShutdownDue {
                Button {
                    viewModel.isShutdownSheetPresented = true
                } label: {
                    Image(systemName: "moon.stars")
                        .symbolVariant(viewModel.isShutdownDue ? .fill : .none)
                }
                .accessibilityLabel("晚间收工仪式")
            }
        }
    }
}

// MARK: - Header

private struct IOSTodayHeader: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Text(LabForgeIOSViewModel.chineseDate(viewModel.now))
                    .claudeEyebrow(IOSClaudePalette.accentForeground)
                Spacer(minLength: 8)
                IOSSyncStatusPill()
            }
            Text(viewModel.greeting)
                .claudeDisplay(32)
                .foregroundStyle(IOSClaudePalette.ink)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                IOSStreakFlameBadge(streak: viewModel.streak.currentStreak, lit: viewModel.streak.isCheckedInToday)
                IOSClaudeBadgePill(text: "今日 \(DurationFormatter.humanReadable(viewModel.todayTotalSeconds))",
                                   systemImage: "clock")
            }
        }
        .padding(.top, IOSClaudeSpacing.xs)
    }
}

/// Tappable sync status: syncs now, or jumps to Settings when sync is not configured.
struct IOSSyncStatusPill: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel

    var body: some View {
        Button {
            if viewModel.isSyncEnabled {
                viewModel.syncNow()
            } else {
                viewModel.selectedTab = .settings
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 11, weight: .medium))
                Text(label).font(IOSClaudeTypography.caption)
            }
            .lineLimit(1)
            .foregroundStyle(isError ? IOSClaudePalette.error : IOSClaudePalette.body)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(IOSClaudePalette.surfaceSoft))
            .overlay(Capsule().strokeBorder(IOSClaudePalette.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(viewModel.syncStatusText)
    }

    private var hasMacPeer: Bool { viewModel.syncPeers.contains { $0.device.platform == .macOS } }
    private var isError: Bool { if case .error = viewModel.syncStatus { return true } else { return false } }

    private var label: String {
        switch viewModel.syncStatus {
        case .disabled: return "配置同步"
        case .syncing: return "同步中"
        case .downloading: return "下载中"
        case .idle: return "已连接"
        case .synced: return hasMacPeer ? "Mac · 已同步" : "已同步"
        case .error: return "同步出错"
        }
    }

    private var symbol: String {
        switch viewModel.syncStatus {
        case .disabled: return "icloud.slash"
        case .syncing, .downloading: return "arrow.triangle.2.circlepath"
        case .idle: return "icloud"
        case .synced: return hasMacPeer ? "laptopcomputer.and.iphone" : "checkmark.icloud"
        case .error: return "exclamationmark.icloud"
        }
    }
}

// MARK: - Calm banners

private struct IOSTodayBanners: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel

    var body: some View {
        VStack(spacing: IOSClaudeSpacing.sm) {
            if let notice = viewModel.autoClosedNotice { autoClosed(notice) }
            if let recovery = viewModel.pendingSleepRecovery { sleepRecovery(recovery) }
            if let prompt = viewModel.focusCompletionPrompt { IOSFocusCompletionBanner(prompt: prompt) }
            if viewModel.restRemainingSeconds != nil { IOSRestCountdownCard() }
            if viewModel.isShutdownDue && !viewModel.isShutdownSheetPresented { shutdownDue }
            if showsStarter { IOSWakeStarterCard() }
        }
    }

    private var showsStarter: Bool {
        !viewModel.isActive && viewModel.restEnd == nil
            && (viewModel.shouldShowGentleWakePrompt || viewModel.latestTomorrowFirstStep != nil)
    }

    private func autoClosed(_ notice: IOSAutoClosedNotice) -> some View {
        let range = LabForgeIOSViewModel.timeRange(notice.startTime, notice.endTime)
        let duration = DurationFormatter.humanReadable(notice.endTime.timeIntervalSince(notice.startTime))
        return IOSNoticeBanner(systemImage: "moon.zzz", title: "已自动帮你收工",
                               detail: "\(range) · \(LabForgeIOSViewModel.autoCloseReasonText(notice.reason))，已记录 \(duration)。可随时微调。") {
            HStack(spacing: 10) {
                Button("调整时间") { viewModel.adjustAutoClosedSession() }
                    .buttonStyle(IOSClaudeSecondaryButtonStyle(compact: true))
                Button("知道了") { viewModel.dismissAutoClosedNotice() }
                    .buttonStyle(IOSClaudeTextButtonStyle(color: IOSClaudePalette.muted))
            }
        }
    }

    private func sleepRecovery(_ prompt: IOSSleepRecoveryPrompt) -> some View {
        let detail = LabForgeIOSViewModel.recoveryDetail(prompt.reason,
                                                         awayText: LabForgeIOSViewModel.awayText(prompt.awaySeconds),
                                                         since: prompt.sleepStart)
        return IOSNoticeBanner(systemImage: LabForgeIOSViewModel.recoverySymbol(prompt.reason),
                               title: LabForgeIOSViewModel.recoveryTitle(prompt.reason), detail: detail,
                               tint: IOSClaudePalette.accentAmber) {
            VStack(spacing: 8) {
                Button("按离开时刻收工 · \(LabForgeIOSViewModel.timeString(prompt.sleepStart))") {
                    viewModel.endSessionAtSleepStart()
                }
                .buttonStyle(IOSClaudePrimaryButtonStyle(height: 44))
                HStack(spacing: 8) {
                    Button("手动改时间") { viewModel.endSessionAndEditFromRecovery() }
                        .buttonStyle(IOSClaudeSecondaryButtonStyle(fullWidth: true, height: 40))
                    Button("保留全部计时") { viewModel.keepSleepTime() }
                        .buttonStyle(IOSClaudeSecondaryButtonStyle(fullWidth: true, height: 40))
                }
            }
        }
    }

    private var shutdownDue: some View {
        IOSNoticeBanner(systemImage: "moon.stars", title: "\(viewModel.shutdownTimeLabel) · 收工时间到了",
                        detail: "花两分钟收个尾：记下今天的小胜利和明天醒来的第一件小事，然后安心下班。") {
            HStack(spacing: 10) {
                Button("开始收工仪式") { viewModel.isShutdownSheetPresented = true }
                    .buttonStyle(IOSClaudePrimaryButtonStyle(fullWidth: false, height: 40))
                Button("今晚略过") { viewModel.skipShutdownForToday() }
                    .buttonStyle(IOSClaudeTextButtonStyle(color: IOSClaudePalette.muted))
            }
        }
    }
}

/// Countdown reached its planned length: rest, keep going, or finish (optionally completing the task / round).
private struct IOSFocusCompletionBanner: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel
    let prompt: IOSFocusCompletionPrompt
    @State private var markDone = false

    var body: some View {
        IOSNoticeBanner(systemImage: "bell", title: "\(prompt.plannedMinutes) 分钟到点啦", detail: detail) {
            VStack(alignment: .leading, spacing: 10) {
                if let target = completionTarget {
                    Button {
                        markDone.toggle()
                    } label: {
                        HStack(spacing: 10) {
                            IOSClaudeCheckCircle(isOn: markDone, size: 20)
                            Text("顺手标记「\(target)」已完成")
                                .font(IOSClaudeTypography.bodySM)
                                .foregroundStyle(IOSClaudePalette.body)
                                .multilineTextAlignment(.leading)
                        }
                    }
                    .buttonStyle(.plain)
                }
                Button("完成并休息 5m") {
                    viewModel.finishAndStartRest(completeActiveTask: completesTask, completeActiveSubstep: completesSubstep)
                }
                .buttonStyle(IOSClaudePrimaryButtonStyle(height: 44))
                HStack(spacing: 8) {
                    Button("顺手继续") { viewModel.continueAfterCountdown() }
                        .buttonStyle(IOSClaudeSecondaryButtonStyle(fullWidth: true, height: 40))
                    Button("直接收工") {
                        viewModel.finishFocusSession(completeActiveTask: completesTask, completeActiveSubstep: completesSubstep)
                    }
                    .buttonStyle(IOSClaudeSecondaryButtonStyle(fullWidth: true, height: 40))
                }
            }
        }
        .onChange(of: prompt.id) { _, _ in markDone = false }
    }

    private var completionTarget: String? { prompt.substepTitle ?? prompt.taskTitle }
    private var completesSubstep: Bool { markDone && prompt.substepID != nil }
    private var completesTask: Bool { markDone && prompt.substepID == nil && prompt.taskID != nil }

    private var detail: String {
        if let step = prompt.substepTitle, let task = prompt.taskTitle {
            return "「\(task)」的「\(step)」这一轮已到点，计时仍在继续。休息一下，还是状态正好顺手继续？"
        }
        if let task = prompt.taskTitle {
            return "「\(task)」这一轮已到点，计时仍在继续。休息一下，还是状态正好顺手继续？"
        }
        return "这一轮已到点，计时仍在继续。顺手多做的每一分钟都算数。"
    }
}

/// Active 5m rest / 20m Power Nap countdown.
private struct IOSRestCountdownCard: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(viewModel.isCurrentRestPowerNap ? "20 分钟午睡重启" : "休息一下")
                    .claudeEyebrow(IOSClaudePalette.accentForeground)
                Text(LabForgeIOSViewModel.countdownString(viewModel.restRemainingSeconds ?? 0))
                    .font(IOSClaudeTypography.number(38, weight: .light))
                    .foregroundStyle(IOSClaudePalette.ink)
                Text(viewModel.isCurrentRestPowerNap ? "闭眼放空，到点温和唤醒。" : "起身喝口水，看看远处。")
                    .font(IOSClaudeTypography.bodySM)
                    .foregroundStyle(IOSClaudePalette.muted)
            }
            Spacer(minLength: 8)
            Button("跳过休息") { viewModel.cancelRest() }
                .buttonStyle(IOSClaudeSecondaryButtonStyle(compact: true))
        }
        .claudeCard(.soft, padding: 18)
    }
}

/// Gentle wake prompt / yesterday's "明天醒来第一件小事".
private struct IOSWakeStarterCard: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel

    var body: some View {
        let step = viewModel.latestTomorrowFirstStep?.step
        IOSNoticeBanner(systemImage: "sun.horizon",
                        title: step == nil ? "醒来先做一件小事" : "昨晚的你留了一件小事",
                        detail: step.map { "「\($0)」——先做 15 分钟，开始本身就是胜利。" }
                            ?? "不用和早起的人比，状态来了就是好时候。先专注 15 分钟热热身。") {
            HStack(spacing: 10) {
                Button(step == nil ? "专注 15 分钟" : "就做这件 · 15m") {
                    if let step {
                        viewModel.startFocus(mode: .fifteen, goalOverride: step)
                    } else {
                        viewModel.startFocus(mode: .fifteen)
                    }
                    dismiss()
                }
                .buttonStyle(IOSClaudePrimaryButtonStyle(fullWidth: false, height: 40))
                Button("不用了") { dismiss() }
                    .buttonStyle(IOSClaudeTextButtonStyle(color: IOSClaudePalette.muted))
            }
        }
    }

    private func dismiss() {
        viewModel.dismissGentleWakePrompt()
        viewModel.dismissFirstStepCard()
    }
}

// MARK: - Hero focus card

private struct IOSTodayHeroCard: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel

    var body: some View {
        @Bindable var vm = viewModel
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center) {
                Text(eyebrow).claudeEyebrow(viewModel.isActive ? IOSClaudePalette.accentForeground : IOSClaudePalette.muted)
                Spacer(minLength: 8)
                if viewModel.isActive {
                    IOSCategoryChip(category: viewModel.activeCategory, isSelected: true, compact: true)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(timerText)
                    .font(IOSClaudeTypography.heroTimer)
                    .foregroundStyle(IOSClaudePalette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .accessibilityLabel(viewModel.isActive ? "计时 \(timerText)" : "准备 \(timerText)")
                Text(viewModel.statusLine)
                    .font(IOSClaudeTypography.bodySM)
                    .foregroundStyle(IOSClaudePalette.body)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(viewModel.peakTargetLabel)
                        .font(IOSClaudeTypography.caption)
                        .foregroundStyle(IOSClaudePalette.muted)
                    Spacer()
                    Text("\(DurationFormatter.shortHours(viewModel.todayTotalSeconds)) / \(DurationFormatter.shortHours(viewModel.dailyTargetSeconds))")
                        .font(IOSClaudeTypography.number(12.5, weight: .medium))
                        .foregroundStyle(IOSClaudePalette.body)
                }
                IOSPeakHoursBlocksBar(fractions: viewModel.peakBlockFractions)
            }

            if viewModel.isInSingleTaskWallMode {
                IOSSingleTaskWallCard()
            } else {
                if viewModel.isActive && viewModel.singleTaskWallModeEnabled && viewModel.isWallModeTemporarilyExpanded {
                    Button {
                        viewModel.isWallModeTemporarilyExpanded = false
                    } label: {
                        Label("回到单任务「四堵墙」", systemImage: "rectangle.center.inset.filled")
                    }
                    .buttonStyle(IOSClaudeTextButtonStyle())
                }
                if !viewModel.isActive {
                    IOSFocusModeStrip(selection: $vm.selectedTimerMode) { viewModel.play(.selection) }
                }
                IOSCategoryStrip(selection: $vm.activeCategory)
            }

            Button {
                viewModel.toggleCheckIn()
            } label: {
                Label(viewModel.isActive ? "完成本轮收工" : "开始专注",
                      systemImage: viewModel.isActive ? "checkmark.circle" : "play.fill")
            }
            .buttonStyle(IOSClaudePrimaryButtonStyle(height: 52))

            secondaryActions
        }
        .claudeCard(.card, padding: 22, radius: IOSClaudeRadius.xl)
    }

    @ViewBuilder
    private var secondaryActions: some View {
        if viewModel.isActive {
            HStack(spacing: 8) {
                Button {
                    viewModel.finishAndStartRest()
                } label: {
                    Label("收工休息 5m", systemImage: "cup.and.saucer")
                }
                .buttonStyle(IOSClaudeSecondaryButtonStyle(fullWidth: true, height: 42))
                Button {
                    viewModel.isSparkCapturePresented = true
                } label: {
                    Label("记下杂念", systemImage: "bolt")
                }
                .buttonStyle(IOSClaudeSecondaryButtonStyle(fullWidth: true, height: 42))
            }
        } else if viewModel.restEnd == nil {
            HStack(spacing: 8) {
                Button {
                    viewModel.startRest()
                } label: {
                    Label("休息 5m", systemImage: "cup.and.saucer")
                }
                .buttonStyle(IOSClaudeSecondaryButtonStyle(fullWidth: true, height: 42))
                Button {
                    viewModel.startRest(isPowerNap: true)
                } label: {
                    Label("20m 午睡", systemImage: "moon.zzz")
                }
                .buttonStyle(IOSClaudeSecondaryButtonStyle(fullWidth: true, height: 42))
            }
        }
    }

    private var eyebrow: String {
        if viewModel.focusCompletionPrompt != nil { return "已到点 · 顺手继续中" }
        if let minutes = viewModel.activePlannedMinutes, viewModel.activeRemainingSeconds != nil { return "专注中 · \(minutes) 分钟" }
        if viewModel.isActive { return "专注中 · 正计时" }
        if viewModel.restEnd != nil { return viewModel.isCurrentRestPowerNap ? "午睡重启中" : "休息中" }
        return "下一轮 · \(viewModel.selectedTimerMode.title)"
    }

    private var timerText: String {
        if let remaining = viewModel.activeRemainingSeconds { return LabForgeIOSViewModel.countdownString(remaining) }
        if viewModel.isActive { return LabForgeIOSViewModel.countdownString(viewModel.activeElapsedSeconds) }
        if let minutes = viewModel.selectedTimerMode.minutes {
            return LabForgeIOSViewModel.countdownString(TimeInterval(minutes) * 60)
        }
        return "00:00"
    }
}

/// Calm single-task wall: only the current task / round, a spark capture and a quiet escape hatch.
private struct IOSSingleTaskWallCard: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("四堵墙 · 只做这一件").claudeEyebrow()
            Text(focusTitle)
                .claudeDisplay(24)
                .foregroundStyle(IOSClaudePalette.ink)
                .fixedSize(horizontal: false, vertical: true)
            if viewModel.activeFocusSubstep != nil, let task = viewModel.activeFocusTask {
                Text("属于「\(task.trimmedTitle)」")
                    .font(IOSClaudeTypography.bodySM)
                    .foregroundStyle(IOSClaudePalette.muted)
            }
            HStack(spacing: 10) {
                Button {
                    viewModel.isSparkCapturePresented = true
                } label: {
                    Label("杂念先记下", systemImage: "bolt")
                }
                .buttonStyle(IOSClaudeSecondaryButtonStyle(compact: true))
                Spacer(minLength: 0)
                Button("暂时展开其他事项") { viewModel.isWallModeTemporarilyExpanded = true }
                    .buttonStyle(IOSClaudeTextButtonStyle(color: IOSClaudePalette.muted))
                    .font(IOSClaudeTypography.caption)
            }
        }
        .claudeCard(.canvas, padding: 18)
    }

    private var focusTitle: String {
        if let step = viewModel.activeFocusSubstep { return step.title }
        if let task = viewModel.activeFocusTask { return task.trimmedTitle }
        let goal = viewModel.activeSession?.goal.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return goal.isEmpty ? "眼前这一件事" : goal
    }
}

// MARK: - Quote

private struct IOSTodayQuoteCard: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel

    var body: some View {
        let quote = viewModel.currentQuote
        Button {
            withAnimation(.easeOut(duration: 0.2)) { viewModel.nextQuote() }
        } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("今日一句").claudeEyebrow()
                    Spacer()
                    if !quote.tag.isEmpty { IOSClaudeBadgePill(text: quote.tag, style: .outline) }
                }
                Text("“\(quote.text)”")
                    .font(IOSClaudeTypography.quote)
                    .tracking(IOSClaudeTracking.quote)
                    .italic()
                    .foregroundStyle(IOSClaudePalette.ink)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Text("— \(quote.author)")
                        .font(IOSClaudeTypography.bodySM)
                        .foregroundStyle(IOSClaudePalette.muted)
                    Spacer()
                    Text("轻点换一句")
                        .font(IOSClaudeTypography.captionUppercase)
                        .foregroundStyle(IOSClaudePalette.mutedSoft)
                }
            }
            .claudeCard(.soft)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Core tasks

private struct IOSTodayCoreTasksCard: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel

    var body: some View {
        let tasks = viewModel.dailyFocusTasks
        VStack(alignment: .leading, spacing: 14) {
            IOSClaudeCardHeader(title: "今日核心正事",
                                subtitle: tasks.isEmpty ? "最多 3 件，做完就安心去玩。"
                                    : "已完成 \(tasks.filter(\.isCompleted).count) / \(tasks.count) · 点 ▶︎ 立即专注",
                                systemImage: "target") {
                Button("计划") { viewModel.selectedTab = .plan }
                    .buttonStyle(IOSClaudeTextButtonStyle())
            }
            if tasks.isEmpty {
                Text("还没有定下今天的正事。去「计划」挑最重要的 1–3 件吧。")
                    .font(IOSClaudeTypography.bodySM)
                    .foregroundStyle(IOSClaudePalette.muted)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(tasks.enumerated()), id: \.element.id) { index, task in
                        if index > 0 { IOSClaudeDivider(color: IOSClaudePalette.hairlineSoft) }
                        IOSQuickTaskRow(task: task)
                    }
                }
            }
            let carry = viewModel.carryOverCandidates
            if !carry.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.uturn.forward")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(IOSClaudePalette.accentForeground)
                    Text("之前还有 \(carry.count) 件未完成的正事")
                        .font(IOSClaudeTypography.bodySM)
                        .foregroundStyle(IOSClaudePalette.body)
                    Spacer(minLength: 4)
                    Button("延续到今天") { viewModel.carryOverAllToToday() }
                        .buttonStyle(IOSClaudeSecondaryButtonStyle(compact: true))
                }
            }
        }
        .claudeCard(.canvas)
    }
}

/// Today-tab task row: checkbox, title + substep progress, play.
private struct IOSQuickTaskRow: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel
    let task: TaskItem

    var body: some View {
        let isFocusing = viewModel.activeFocusTask?.id == task.id
        HStack(alignment: .center, spacing: 12) {
            Button {
                viewModel.toggleTaskCompleted(id: task.id)
            } label: {
                IOSClaudeCheckCircle(isOn: task.isCompleted)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 5) {
                Text(task.trimmedTitle)
                    .font(IOSClaudeTypography.titleSM)
                    .foregroundStyle(task.isCompleted ? IOSClaudePalette.mutedSoft : IOSClaudePalette.ink)
                    .strikethrough(task.isCompleted, color: IOSClaudePalette.mutedSoft)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    IOSCategoryChip(category: task.category, compact: true)
                    if !task.substeps.isEmpty {
                        Text("\(task.substeps.filter(\.isCompleted).count)/\(task.substeps.count) 轮")
                            .font(IOSClaudeTypography.number(12, weight: .medium))
                            .foregroundStyle(IOSClaudePalette.muted)
                    } else {
                        Text("\(task.suggestedMinutes)m")
                            .font(IOSClaudeTypography.number(12, weight: .medium))
                            .foregroundStyle(IOSClaudePalette.muted)
                    }
                    if isFocusing { IOSClaudeBadgePill(text: "进行中", style: .success) }
                }
                if !task.substeps.isEmpty {
                    IOSClaudeProgressBar(value: task.substepProgress, height: 4)
                        .frame(maxWidth: 160)
                }
            }
            Spacer(minLength: 4)
            if !task.isCompleted && !isFocusing {
                Button {
                    viewModel.startFocus(task: task)
                } label: {
                    Image(systemName: "play.fill")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(IOSClaudePalette.onPrimary)
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(IOSClaudePalette.primary))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("专注「\(task.trimmedTitle)」")
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Schedule & gaps

private struct IOSTodayScheduleCard: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel

    var body: some View {
        let events = viewModel.todayHardEvents
        let gaps = viewModel.todayFocusGaps
        VStack(alignment: .leading, spacing: 14) {
            IOSClaudeCardHeader(title: "今日硬日程与专注空档", subtitle: insightLine, systemImage: "calendar") {
                Button("日程") { viewModel.selectedTab = .plan }
                    .buttonStyle(IOSClaudeTextButtonStyle())
            }
            if events.isEmpty {
                Text("今天没有固定日程，整块时间都属于你。")
                    .font(IOSClaudeTypography.bodySM)
                    .foregroundStyle(IOSClaudePalette.muted)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(events.prefix(6)) { event in
                        IOSHardEventRow(event: event, now: viewModel.now)
                    }
                    if events.count > 6 {
                        Text("还有 \(events.count - 6) 项…")
                            .font(IOSClaudeTypography.caption)
                            .foregroundStyle(IOSClaudePalette.mutedSoft)
                    }
                }
            }
            if !gaps.isEmpty {
                IOSClaudeDivider(color: IOSClaudePalette.hairlineSoft)
                Text("可用空档").claudeEyebrow()
                ForEach(gaps.prefix(3)) { gap in
                    IOSGapRow(gap: gap)
                }
            }
        }
        .claudeCard(.canvas)
    }

    private var insightLine: String? {
        guard let next = viewModel.nextHardEvent else { return nil }
        let title = next.event.trimmedTitle
        if next.isOngoing { return "正在进行：\(title)" }
        let minutes = Int(next.secondsUntilStart / 60)
        let until = minutes >= 60 ? "\(minutes / 60) 小时 \(minutes % 60) 分钟" : "\(minutes) 分钟"
        if let focus = next.suggestedFocusMinutes { return "\(until)后「\(title)」，足够先专注 \(focus) 分钟。" }
        return "\(until)后「\(title)」。"
    }
}

private struct IOSGapRow: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel
    let gap: CalendarGapEngine.FreeGap

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(LabForgeIOSViewModel.timeRange(gap.start, gap.end))
                    .font(IOSClaudeTypography.number(14, weight: .medium))
                    .foregroundStyle(IOSClaudePalette.ink)
                Text("约 \(DurationFormatter.humanReadable(gap.durationSeconds)) · 建议专注 \(gap.recommendedMinutes)m")
                    .font(IOSClaudeTypography.bodySM)
                    .foregroundStyle(IOSClaudePalette.muted)
            }
            Spacer(minLength: 8)
            Menu {
                Button {
                    viewModel.startFocus(mode: .countdown(clamping: gap.recommendedMinutes))
                } label: {
                    Label("专注 \(gap.recommendedMinutes) 分钟", systemImage: "play")
                }
                Section("空档小动作 · 15 分钟") {
                    ForEach(viewModel.effectiveGapMicroActions, id: \.self) { action in
                        Button(action) { viewModel.startGapMicroAction(action) }
                    }
                }
            } label: {
                Label("开始", systemImage: "play.fill")
                    .font(IOSClaudeTypography.caption)
                    .foregroundStyle(IOSClaudePalette.ink)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 34)
                    .background(Capsule().fill(IOSClaudePalette.surfaceCard))
                    .overlay(Capsule().strokeBorder(IOSClaudePalette.hairline, lineWidth: 1))
            }
            .disabled(viewModel.isActive)
        }
    }
}

// MARK: - Goal & log

private struct IOSTodayGoalAndLogCard: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel

    var body: some View {
        @Bindable var vm = viewModel
        VStack(alignment: .leading, spacing: 14) {
            IOSClaudeCardHeader(title: "今日目标与日志", systemImage: "square.and.pencil")
            VStack(alignment: .leading, spacing: 6) {
                IOSFieldCaption(text: "今天最想推进的一件事")
                TextField("例如：完成 Figure 3 的流式分析", text: $vm.dailyGoal, axis: .vertical)
                    .lineLimit(1...3)
                    .submitLabel(.done)
                    .claudeInput()
            }
            VStack(alignment: .leading, spacing: 6) {
                IOSFieldCaption(text: "科研日志")
                TextField(viewModel.canEditTodayLog ? "记下今天的进展、卡点或灵感…" : "开始第一轮专注后即可记录今日日志",
                          text: $vm.todayLog, axis: .vertical)
                    .lineLimit(3...8)
                    .disabled(!viewModel.canEditTodayLog)
                    .claudeInput()
            }
        }
        .claudeCard(.canvas)
    }
}
