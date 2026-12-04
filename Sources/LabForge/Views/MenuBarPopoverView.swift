import AppKit
import LabForgeCore
import SwiftUI

/// Menu bar extra window (~360pt): calm one-click daily execution, no panel tinkering.
struct MenuBarPopoverView: View {
    @Environment(LabForgeViewModel.self) private var viewModel
    @Environment(\.openWindow) private var openWindow
    @State private var notesExpanded = false

    var body: some View {
        let rank = viewModel.rankProgress
        let streak = viewModel.streak

        VStack(alignment: .leading, spacing: 0) {
            // Header: brand + rank + streak
            HStack(spacing: 8) {
                LabForgeWordmark(markSize: 18, fontSize: 17)
                Spacer(minLength: 4)
                ClaudeBadgePill(text: rank.currentRank.title, systemImage: rank.currentRank.symbolName)
                StreakFlameBadge(streak: streak.currentStreak, lit: streak.isCheckedInToday)
            }
            .padding(.bottom, 14)
            .layoutPriority(1)

            timerBlock
                .padding(.bottom, 12)
                .layoutPriority(1)

            if let insight = viewModel.nextHardEventInsight, !viewModel.isInSingleTaskWallMode {
                NextHardEventStrip(insight: insight, compact: true)
                    .padding(.bottom, 12)
                    .layoutPriority(1)
            }

            if let recovery = viewModel.pendingSleepRecovery, viewModel.isActive {
                SessionRecoveryBanner(prompt: recovery, compact: true)
                    .padding(.bottom, 12)
                    .layoutPriority(1)
            } else if let notice = viewModel.autoClosedNotice, !viewModel.isActive {
                AutoClosedNoticeBanner(notice: notice, compact: true)
                    .padding(.bottom, 12)
                    .layoutPriority(1)
            } else if let prompt = viewModel.focusCompletionPrompt {
                completionCard(prompt)
                    .padding(.bottom, 12)
                    .layoutPriority(1)
            } else if let rest = viewModel.restRemainingSeconds, !viewModel.isActive {
                restStrip(rest)
                    .padding(.bottom, 12)
                    .layoutPriority(1)
            } else if viewModel.isShutdownDue {
                ShutdownDueBanner(compact: true)
                    .padding(.bottom, 12)
                    .layoutPriority(1)
            }

            controls
                .padding(.bottom, 12)
                .layoutPriority(1)

            ViewThatFits(in: .vertical) {
                middleSections
                ScrollView(.vertical, showsIndicators: true) {
                    middleSections
                        .padding(.trailing, 4)
                }
                .frame(minHeight: 72, maxHeight: 260)
            }
            .padding(.bottom, 12)

            ClaudeDivider()
                .padding(.bottom, 10)
                .layoutPriority(1)
            footer
                .layoutPriority(1)
        }
        .padding(18)
        .frame(width: 360)
        .frame(maxHeight: 640)
        .background(ClaudePalette.canvas)
        .animation(.easeOut(duration: 0.18), value: viewModel.focusCompletionPrompt)
        .animation(.easeOut(duration: 0.18), value: viewModel.pendingSleepRecovery)
        .animation(.easeOut(duration: 0.18), value: viewModel.autoClosedNotice)
        .animation(.easeOut(duration: 0.18), value: notesExpanded)
        .animation(.easeOut(duration: 0.18), value: viewModel.isInSingleTaskWallMode)
        .onAppear { viewModel.refreshNow() }
    }

    private var middleSections: some View {
        VStack(alignment: .leading, spacing: 12) {
            if viewModel.hasEarnedGuiltFreePlay {
                GuiltFreePlayBanner(compact: true)
            }

            if let toast = viewModel.toast, toast.kind == .error {
                Text(toast.text)
                    .font(ClaudeTypography.caption)
                    .foregroundStyle(ClaudePalette.error)
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if viewModel.isInSingleTaskWallMode {
                SingleTaskWallCard(compact: true)
            } else {
                coreTasksSection

                if !viewModel.isActive && viewModel.focusCompletionPrompt == nil {
                    microActionsSection
                }

                sparkNotesSection
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Timer

    private var timerBlock: some View {
        ZStack {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    StatusDot(active: viewModel.isActive)
                    Text(timerCaption)
                        .font(ClaudeTypography.caption)
                        .foregroundStyle(ClaudePalette.muted)
                        .lineLimit(1)
                    if viewModel.showsSystemFocusPill {
                        Label("勿扰中", systemImage: "moon.fill")
                            .font(ClaudeTypography.caption)
                            .labelStyle(.titleAndIcon)
                            .foregroundStyle(ClaudePalette.muted)
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(ClaudePalette.surfaceCard))
                            .help("系统勿扰已由 LabForge 开启，收工后自动关闭")
                    }
                    Spacer(minLength: 4)
                    Text("\(DurationFormatter.menuBarDuration(viewModel.todayTotalSeconds)) / \(DurationFormatter.shortHours(viewModel.dailyTargetSeconds))")
                        .font(ClaudeTypography.number(11.5, weight: .medium))
                        .foregroundStyle(ClaudePalette.muted)
                }
                Text(timerText)
                    .font(.system(size: 40, weight: .light).monospacedDigit())
                    .foregroundStyle(ClaudePalette.ink)
                    .contentTransition(.numericText())
                    .lineLimit(1)
                PeakHoursBlocksBar(fractions: viewModel.peakBlockFractions, height: 8)
                Text(viewModel.statusLine)
                    .font(ClaudeTypography.serif(13.5))
                    .tracking(-0.2)
                    .foregroundStyle(ClaudePalette.body)
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            SparkCelebrationView(trigger: viewModel.celebration)
        }
        .claudeCard(.card, padding: 16)
    }

    private var timerCaption: String {
        if let remaining = viewModel.activeRemainingSeconds, remaining >= 0 {
            if let title = viewModel.activeFocusTask?.trimmedTitle, !title.isEmpty { return "专注倒计时 · \(title)" }
            return "专注倒计时 · \(viewModel.activePlannedMinutes ?? 15) 分钟"
        }
        if viewModel.isActive { return viewModel.focusCompletionPrompt != nil ? "已到点 · 计时继续" : "专注进行中" }
        return "今日累计 · \(viewModel.peakTargetLabel)"
    }

    private var timerText: String {
        if let remaining = viewModel.activeRemainingSeconds { return LabForgeViewModel.countdownString(remaining) }
        return DurationFormatter.liveTimer(viewModel.isActive ? viewModel.activeElapsedSeconds : viewModel.todayTotalSeconds)
    }

    // MARK: Completion & rest

    private func completionCard(_ prompt: FocusCompletionPrompt) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("这 \(prompt.plannedMinutes) 分钟完成了")
                .claudeDisplay(18, tracking: -0.3)
                .foregroundStyle(ClaudePalette.ink)
            Text(FocusCompletionCopy.subject(prompt).map { "\($0) · 计时仍在继续，不丢一秒。" } ?? "计时仍在继续，不丢一秒。")
                .font(ClaudeTypography.bodySM)
                .foregroundStyle(ClaudePalette.muted)
                .lineLimit(2)
            HStack(spacing: 6) {
                Button("顺手继续", action: viewModel.continueAfterCountdown)
                    .buttonStyle(ClaudePrimaryButtonStyle(fullWidth: true, height: 32))
                Button("休息 5m") { viewModel.finishAndStartRest() }
                    .buttonStyle(ClaudeSecondaryButtonStyle(fullWidth: true, height: 32, compact: true))
                Button("午睡 20m", action: viewModel.startPowerNap)
                    .buttonStyle(ClaudeSecondaryButtonStyle(fullWidth: true, height: 32, compact: true))
                    .help("结束本轮并开始 20 分钟午睡重启，到点温和唤醒")
                Button("收工") { viewModel.finishFocusSession() }
                    .buttonStyle(ClaudeSecondaryButtonStyle(fullWidth: true, height: 32, compact: true))
            }
            if prompt.substepID != nil {
                HStack(spacing: 14) {
                    Button {
                        viewModel.finishAndStartRest(completeActiveSubstep: true)
                    } label: {
                        Label("完成本轮小步并休息 5m", systemImage: "checkmark.circle")
                    }
                    Button("完成本轮小步并收工") { viewModel.finishFocusSession(completeActiveSubstep: true) }
                }
                .buttonStyle(ClaudeTextButtonStyle(color: ClaudePalette.accentForeground))
                .lineLimit(1)
            } else if prompt.taskID != nil {
                Button {
                    viewModel.finishFocusSession(completeActiveTask: true)
                } label: {
                    Label("完成任务并收工", systemImage: "checkmark.circle")
                }
                .buttonStyle(ClaudeTextButtonStyle(color: ClaudePalette.accentForeground))
            }
        }
        .claudeCard(.soft, padding: 14)
    }

    private func restStrip(_ remaining: TimeInterval) -> some View {
        HStack(spacing: 10) {
            Image(systemName: viewModel.isCurrentRestPowerNap ? "moon.zzz" : "cup.and.saucer")
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(ClaudePalette.accentForeground)
            Text("\(viewModel.isCurrentRestPowerNap ? "午睡重启中" : "休息中") · \(LabForgeViewModel.countdownString(remaining))")
                .font(ClaudeTypography.number(13, weight: .medium))
                .foregroundStyle(ClaudePalette.ink)
            Spacer()
            Button(viewModel.isCurrentRestPowerNap ? "提前醒来" : "跳过休息", action: viewModel.skipRest)
                .buttonStyle(ClaudeTextButtonStyle())
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .background(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous).fill(ClaudePalette.surfaceSoft))
        .overlay(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous).strokeBorder(ClaudePalette.hairline, lineWidth: 1))
    }

    // MARK: Controls

    @ViewBuilder
    private var controls: some View {
        @Bindable var vm = viewModel
        if viewModel.isActive {
            HStack(spacing: 8) {
                Button { viewModel.finishFocusSession() } label: {
                    Label("结束本次专注", systemImage: "stop.circle")
                }
                .buttonStyle(ClaudeSecondaryButtonStyle(fullWidth: true, height: 40))

                if viewModel.focusCompletionPrompt == nil {
                    Button(action: viewModel.startPowerNap) {
                        Label("午睡 20m", systemImage: "moon.zzz")
                    }
                    .buttonStyle(ClaudeSecondaryButtonStyle(height: 40, compact: true))
                    .help("收工并开启 20 分钟午睡重启")
                }
            }
        } else {
            VStack(spacing: 8) {
                FocusModeStrip(selection: $vm.selectedTimerMode, compact: true)
                Button { viewModel.startFocus() } label: {
                    Label(Self.primaryCTA(for: viewModel.selectedTimerMode), systemImage: "play.fill")
                }
                .buttonStyle(ClaudePrimaryButtonStyle(fullWidth: true, height: 40))
            }
        }
    }

    static func primaryCTA(for mode: FocusTimerMode) -> String {
        switch mode.minutes {
        case nil: return "开始自由专注"
        case 15?: return "先专注 15 分钟"
        case let m?: return "开始专注 \(m) 分钟"
        }
    }

    // MARK: Core tasks

    private var coreTasksSection: some View {
        let tasks = viewModel.dailyFocusTasks
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("今日核心正事（最多 3 件）")
                    .font(ClaudeTypography.caption)
                    .foregroundStyle(ClaudePalette.muted)
                Spacer()
                if !tasks.isEmpty {
                    Text("\(tasks.filter(\.isCompleted).count)/\(tasks.count)")
                        .font(ClaudeTypography.number(11.5, weight: .medium))
                        .foregroundStyle(ClaudePalette.mutedSoft)
                }
            }
            if !tasks.isEmpty {
                VStack(spacing: 6) {
                    ForEach(tasks) { task in
                        CoreFocusTaskRow(task: task, compact: true)
                    }
                }
            }
            if tasks.count < TaskPlanningEngine.maxDailyFocusTasks {
                CoreTaskQuickAddField(height: 30)
            }
        }
    }

    // MARK: Gap micro actions

    private var microActionsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("15m 空档微行动")
                    .font(ClaudeTypography.caption)
                    .foregroundStyle(ClaudePalette.muted)
                Spacer()
                if viewModel.restRemainingSeconds == nil {
                    Button(action: viewModel.startPowerNap) {
                        Label("午睡 20m", systemImage: "moon.zzz")
                            .font(ClaudeTypography.caption)
                            .foregroundStyle(ClaudePalette.body)
                            .padding(.horizontal, 9)
                            .frame(height: 22)
                            .background(Capsule().fill(ClaudePalette.surfaceSoft))
                            .overlay(Capsule().strokeBorder(ClaudePalette.hairline, lineWidth: 1))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .help("20 分钟午睡重启，到点温和唤醒，不睡过头")
                }
            }
            ClaudeFlowLayout(spacing: 6, lineSpacing: 6) {
                ForEach(viewModel.effectiveGapMicroActions, id: \.self) { action in
                    SuggestionPill(text: action, systemImage: "play.fill", maxWidth: 150) {
                        viewModel.startGapMicroAction(action)
                    }
                    .help("立即专注 15 分钟：\(action)")
                }
            }
        }
    }

    // MARK: Spark notes

    private var sparkNotesSection: some View {
        let notes = viewModel.unresolvedSparkNotes
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    notesExpanded.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: notesExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(ClaudePalette.mutedSoft)
                            .frame(width: 10)
                        Text("闪念便条")
                            .font(ClaudeTypography.caption)
                            .foregroundStyle(ClaudePalette.muted)
                        if !notes.isEmpty {
                            Text("\(notes.count)")
                                .font(ClaudeTypography.number(10.5, weight: .medium))
                                .foregroundStyle(ClaudePalette.accentForeground)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(ClaudePalette.primary.opacity(0.12)))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .disabled(notes.isEmpty)
                Spacer()
                Button {
                    viewModel.openQuickCapture()
                } label: {
                    Label(viewModel.isQuickCaptureShortcutRegistered ? "速记 \(GlobalHotKeyService.quickCaptureShortcutLabel)" : "速记",
                          systemImage: "square.and.pencil")
                }
                .buttonStyle(ClaudeSecondaryButtonStyle(height: 26, compact: true))
            }
            if notesExpanded && !notes.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(notes.prefix(4).enumerated()), id: \.element.id) { index, note in
                        if index > 0 { ClaudeDivider(color: ClaudePalette.hairlineSoft) }
                        SparkNoteRow(note: note, compact: true)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous).fill(ClaudePalette.surfaceSoft))
                if notes.count > 4 {
                    Button("在「计划与矩阵」中查看全部 \(notes.count) 条") { openDashboard(tab: .plan) }
                        .buttonStyle(ClaudeTextButtonStyle())
                }
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 6) {
            Button { openDashboard(tab: nil) } label: {
                Label("主仪表盘", systemImage: "macwindow")
            }
            .buttonStyle(ClaudeSecondaryButtonStyle(height: 28, compact: true))

            Button { openDashboard(tab: .plan) } label: {
                Label("计划与矩阵", systemImage: "square.grid.2x2")
            }
            .buttonStyle(ClaudeSecondaryButtonStyle(height: 28, compact: true))

            Button {
                viewModel.toggleAppearance()
            } label: {
                Image(systemName: viewModel.isEffectivelyDark ? "sun.max" : "moon")
            }
            .buttonStyle(ClaudeIconButtonStyle(size: 28))
            .help("切换浅色 / 暖炭黑")

            Spacer()

            Button("退出") { NSApp.terminate(nil) }
                .buttonStyle(ClaudeTextButtonStyle())
                .keyboardShortcut("q")
        }
    }

    private func openDashboard(tab: WorkbenchTab?) {
        if let tab { viewModel.selectedTab = tab }
        if LabForgeAppDelegate.focusExistingDashboard() { return }
        openWindow(id: LabForgeApp.dashboardID)
        LabForgeAppDelegate.focusDashboardAfterOpen()
    }
}
