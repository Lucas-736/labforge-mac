import LabForgeCore
import SwiftUI

// MARK: - Formatting helpers

@MainActor
enum HardEventFormat {
    /// "09:00–10:30" / "全天".
    static func timeRange(_ event: HardEvent) -> String {
        if event.isAllDay { return "全天" }
        let start = LabForgeViewModel.timeString(event.startTime)
        guard event.endTime > event.startTime else { return start }
        return "\(start)–\(LabForgeViewModel.timeString(event.endTime))"
    }

    /// "35 分钟" / "1 小时 20 分钟" (rounded down to the minute, at least 1).
    static func gapText(_ seconds: TimeInterval) -> String {
        let minutes = seconds.isFinite ? max(1, Int(seconds / 60)) : 1
        let h = minutes / 60, m = minutes % 60
        if h == 0 { return "\(minutes) 分钟" }
        return m == 0 ? "\(h) 小时" : "\(h) 小时 \(m) 分钟"
    }

    static func displayTitle(_ event: HardEvent) -> String {
        let title = event.trimmedTitle
        return title.isEmpty ? "未命名日程" : title
    }
}

// MARK: - Next hard event strip

/// Ultra-slim calm anchor: what fixed appointment comes next, and how much focus fits before it.
struct NextHardEventStrip: View {
    @Environment(LabForgeViewModel.self) private var viewModel
    let insight: CalendarGapEngine.NextEventInsight
    var compact = false

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(insight.isOngoing ? ClaudePalette.accentTeal : ClaudePalette.primary.opacity(0.7))
                .frame(width: 6, height: 6)
            Text(text)
                .font(compact ? ClaudeTypography.caption : ClaudeTypography.bodySM)
                .monospacedDigit()
                .foregroundStyle(ClaudePalette.body)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let minutes = insight.suggestedFocusMinutes, !insight.isOngoing, !viewModel.isActive {
                Button {
                    viewModel.refreshNow()
                    if let fresh = viewModel.nextHardEventInsight {
                        if fresh.isOngoing {
                            viewModel.show("「\(HardEventFormat.displayTitle(fresh.event))」已经开始了。", .info)
                        } else if let freshMinutes = fresh.suggestedFocusMinutes {
                            viewModel.startFocus(mode: .countdown(clamping: freshMinutes))
                        } else {
                            viewModel.show("下一场日程快开始了，先稍微准备一下吧。", .info)
                        }
                    } else {
                        viewModel.startFocus(mode: .countdown(clamping: minutes))
                    }
                } label: {
                    Text("开 \(minutes)m")
                        .font(ClaudeTypography.number(compact ? 11 : 12, weight: .medium))
                        .foregroundStyle(ClaudePalette.onPrimary)
                        .padding(.horizontal, 9)
                        .frame(height: compact ? 20 : 24)
                        .background(Capsule().fill(ClaudePalette.primary))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help("赶在「\(HardEventFormat.displayTitle(insight.event))」前专注 \(minutes) 分钟")
            }
        }
        .padding(.horizontal, compact ? 10 : 12)
        .frame(minHeight: compact ? 30 : 36)
        .background(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous).fill(ClaudePalette.surfaceSoft))
        .overlay(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous)
            .strokeBorder(ClaudePalette.hairlineSoft, lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    private var text: String {
        let event = insight.event
        let title = HardEventFormat.displayTitle(event)
        if insight.isOngoing { return "正在进行 · \(HardEventFormat.timeRange(event)) \(title)" }
        let head = "下一场 \(LabForgeViewModel.timeString(event.startTime)) \(title)（还有 \(HardEventFormat.gapText(insight.secondsUntilStart))）"
        if let minutes = insight.suggestedFocusMinutes { return "\(head) · 刚好推 \(minutes)m" }
        return "\(head) · 先准备一下"
    }
}

// MARK: - Hard events card

/// 「今日硬日程」: only immovable time anchors. Deliberately no checkbox and no focus button,
/// so it never reads like a to-do list.
struct HardEventsCard: View {
    @Environment(LabForgeViewModel.self) private var viewModel
    var compact = false
    @State private var isAdding = false

    var body: some View {
        let events = viewModel.todayHardEvents
        let gaps = viewModel.remainingFreeGaps
        VStack(alignment: .leading, spacing: compact ? 12 : 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("CALENDAR · 固定时间锚点").claudeEyebrow(ClaudePalette.primary)
                    Text("今日硬日程")
                        .claudeDisplay(compact ? 18 : 22)
                        .foregroundStyle(ClaudePalette.ink)
                    Text(subtitle(events: events, gapCount: gaps.count))
                        .font(ClaudeTypography.bodySM)
                        .foregroundStyle(ClaudePalette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button {
                    isAdding.toggle()
                } label: {
                    Text(isAdding ? "收起" : "+ 添加硬日程")
                }
                .buttonStyle(ClaudeTextButtonStyle(color: ClaudePalette.accentForeground))
            }

            if !events.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(events.enumerated()), id: \.element.id) { index, event in
                        if index > 0 { ClaudeDivider(color: ClaudePalette.hairlineSoft) }
                        HardEventRow(event: event, compact: compact)
                    }
                }
            }

            if !compact, !events.isEmpty, !gaps.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("剩余可用空档")
                        .font(ClaudeTypography.caption)
                        .foregroundStyle(ClaudePalette.mutedSoft)
                    ClaudeFlowLayout(spacing: 6, lineSpacing: 6) {
                        ForEach(gaps.prefix(5)) { gap in
                            Text("\(LabForgeViewModel.timeString(gap.start))–\(LabForgeViewModel.timeString(gap.end)) · 推 \(gap.recommendedMinutes)m")
                                .font(ClaudeTypography.number(11.5, weight: .medium))
                                .foregroundStyle(ClaudePalette.body)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(ClaudePalette.surfaceCard))
                        }
                    }
                }
            }

            if isAdding {
                HardEventAddForm(compact: compact) { isAdding = false }
                    .transition(.opacity)
            }

            if !viewModel.calendarIntegrationEnabled && !compact {
                Button("连接 Apple 日历 →") { viewModel.selectedTab = .settings }
                    .buttonStyle(ClaudeTextButtonStyle())
            }
        }
        .claudeCard(compact ? .soft : .canvas, padding: compact ? 20 : 24)
        .animation(.easeOut(duration: 0.18), value: isAdding)
    }

    private func subtitle(events: [HardEvent], gapCount: Int) -> String {
        if events.isEmpty { return "今天暂无固定日程，全天都可自由推进正事" }
        return "只放不可挪动的时间锚点 · 剩余 \(gapCount) 段可用空档"
    }
}

private struct HardEventRow: View {
    @Environment(LabForgeViewModel.self) private var viewModel
    let event: HardEvent
    var compact = false

    var body: some View {
        let now = viewModel.now
        let ongoing = event.isOngoing(at: now)
        let past = event.isPast(at: now)
        HStack(alignment: .top, spacing: 10) {
            Text(HardEventFormat.timeRange(event))
                .font(ClaudeTypography.number(compact ? 11.5 : 12.5, weight: .medium))
                .foregroundStyle(ongoing ? ClaudePalette.accentForeground : ClaudePalette.body)
                .lineLimit(1)
                .frame(width: compact ? 78 : 92, alignment: .leading)
            Rectangle()
                .fill(ongoing ? ClaudePalette.primary.opacity(0.7) : ClaudePalette.hairline)
                .frame(width: 1)
                .frame(minHeight: compact ? 16 : 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(HardEventFormat.displayTitle(event))
                    .font(compact ? ClaudeTypography.bodySM : ClaudeTypography.bodyMD)
                    .foregroundStyle(ClaudePalette.ink)
                    .lineLimit(compact ? 1 : 2)
                if let detail {
                    Text(detail)
                        .font(ClaudeTypography.caption)
                        .foregroundStyle(ClaudePalette.mutedSoft)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(event.source == .systemCalendar ? "Apple 日历" : "手动")
                .font(ClaudeTypography.captionUppercase)
                .foregroundStyle(ClaudePalette.mutedSoft)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .overlay(Capsule().strokeBorder(ClaudePalette.hairlineSoft, lineWidth: 1))
                .lineLimit(1)
                .fixedSize()
            if event.source == .manual {
                Button {
                    viewModel.deleteManualHardEvent(id: event.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(ClaudePalette.mutedSoft)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help("删除这条手动硬日程")
                .accessibilityLabel("删除 \(HardEventFormat.displayTitle(event))")
            }
        }
        .padding(.vertical, compact ? 7 : 9)
        .opacity(past ? 0.5 : 1)
    }

    private var detail: String? {
        let parts = [event.location, event.source == .systemCalendar ? event.calendarTitle : ""]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Three fields only: title, start, end (defaults: next half-hour, 1 hour long).
private struct HardEventAddForm: View {
    @Environment(LabForgeViewModel.self) private var viewModel
    var compact = false
    let onDone: () -> Void
    @State private var title = ""
    @State private var start: Date
    @State private var end: Date

    init(compact: Bool = false, onDone: @escaping () -> Void) {
        self.compact = compact
        self.onDone = onDone
        let defaults = Self.defaultRange(from: Date())
        _start = State(initialValue: defaults.start)
        _end = State(initialValue: defaults.end)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("例如：组会 / 共聚焦预约 / 上课", text: $title)
                .claudeTextField(height: compact ? 32 : 36)
                .onSubmit(save)
            HStack(spacing: 10) {
                timeField("开始", selection: $start)
                timeField("结束", selection: $end)
                if !compact { Spacer(minLength: 0) }
                Button("保存", action: save)
                    .buttonStyle(ClaudePrimaryButtonStyle(height: compact ? 30 : 32))
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous).fill(ClaudePalette.canvas))
        .overlay(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous)
            .strokeBorder(ClaudePalette.hairline, lineWidth: 1))
        .onChange(of: start) { oldValue, newValue in
            // Keep the event's length when the start moves (at least 15 minutes, default 1 hour).
            let length = end.timeIntervalSince(oldValue)
            end = newValue.addingTimeInterval(length >= 15 * 60 ? length : 3600)
        }
    }

    private func timeField(_ label: String, selection: Binding<Date>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(ClaudeTypography.caption)
                .foregroundStyle(ClaudePalette.mutedSoft)
            DatePicker("", selection: selection, displayedComponents: .hourAndMinute)
                .labelsHidden()
                .datePickerStyle(.field)
                .frame(width: 78)
        }
    }

    private func save() {
        guard viewModel.addManualHardEvent(title: title, startTime: start, endTime: end) else { return }
        title = ""
        let next = Self.defaultRange(from: Date())
        start = next.start
        end = next.end
        onDone()
    }

    /// The next half-hour boundary (same day when possible) and one hour after it.
    static func defaultRange(from now: Date, calendar: Calendar = .current) -> (start: Date, end: Date) {
        var c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: now)
        let minute = c.minute ?? 0
        c.minute = minute < 30 ? 30 : 0
        let base = calendar.date(from: c) ?? now
        let start = minute < 30 ? base : base.addingTimeInterval(3600)
        return (start, start.addingTimeInterval(3600))
    }
}

// MARK: - Shutdown due banner

/// Calm warm-dusk callout once today's shutdown time has passed.
struct ShutdownDueBanner: View {
    @Environment(LabForgeViewModel.self) private var viewModel
    var compact = false

    var body: some View {
        HStack(alignment: .top, spacing: compact ? 10 : 16) {
            Image(systemName: "moon.stars")
                .font(.system(size: compact ? 12 : 16, weight: .regular))
                .foregroundStyle(ClaudePalette.accentAmber)
                .frame(width: compact ? 26 : 36, height: compact ? 26 : 36)
                .background(Circle().fill(ClaudePalette.canvas))
                .overlay(Circle().strokeBorder(ClaudePalette.hairline, lineWidth: 1))
            VStack(alignment: .leading, spacing: compact ? 3 : 4) {
                Text("已到强制关机时间（\(viewModel.shutdownTimeLabel)）")
                    .font(ClaudeTypography.serif(compact ? 14.5 : 18))
                    .tracking(-0.3)
                    .monospacedDigit()
                    .foregroundStyle(ClaudePalette.ink)
                    .lineLimit(1)
                Text("天大的事明天再说，用 20 秒完成今日收工仪式？")
                    .font(compact ? ClaudeTypography.caption : ClaudeTypography.bodySM)
                    .foregroundStyle(ClaudePalette.body)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("开启收工仪式", action: viewModel.openShutdownRitual)
                        .buttonStyle(ClaudePrimaryButtonStyle(height: compact ? 28 : 32))
                    Button("今晚略过", action: viewModel.dismissShutdownForToday)
                        .buttonStyle(ClaudeTextButtonStyle())
                        .padding(.leading, 4)
                }
                .padding(.top, compact ? 4 : 6)
            }
            Spacer(minLength: 0)
        }
        .padding(compact ? 12 : 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: compact ? ClaudeRadius.md : ClaudeRadius.lg, style: .continuous)
            .fill(ClaudePalette.surfaceCard))
        .overlay(RoundedRectangle(cornerRadius: compact ? ClaudeRadius.md : ClaudeRadius.lg, style: .continuous)
            .strokeBorder(ClaudePalette.accentAmber.opacity(0.35), lineWidth: 1))
    }
}

/// Quiet status once today's ritual is done.
struct ShutdownCompletedNote: View {
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "moon.zzz")
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(ClaudePalette.muted)
            Text("今日已正式关机下班，安心去放松和睡觉")
                .font(ClaudeTypography.serif(15))
                .tracking(-0.2)
                .foregroundStyle(ClaudePalette.body)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 44)
        .background(RoundedRectangle(cornerRadius: ClaudeRadius.lg, style: .continuous).fill(ClaudePalette.surfaceSoft))
        .overlay(RoundedRectangle(cornerRadius: ClaudeRadius.lg, style: .continuous)
            .strokeBorder(ClaudePalette.hairline, lineWidth: 1))
    }
}

// MARK: - Shutdown ritual sheet

struct ShutdownRitualSheet: View {
    @Environment(LabForgeViewModel.self) private var viewModel
    @Environment(\.dismiss) private var dismiss
    @State private var deferTasks = true
    @State private var endSession = true
    @State private var firstStep = ""
    @State private var didLoad = false

    var body: some View {
        let unfinished = viewModel.unfinishedDailyFocusTasks
        let core = viewModel.dailyFocusTasks
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                Text("SHUTDOWN RITUAL").claudeEyebrow(ClaudePalette.primary)
                Text("今日收工，正式下班")
                    .claudeDisplay(30)
                    .foregroundStyle(ClaudePalette.ink)
                Text("把没做完的交给明天，把大脑还给自己。")
                    .font(ClaudeTypography.bodyMD)
                    .foregroundStyle(ClaudePalette.muted)
            }

            HStack(spacing: 0) {
                recap(label: "今日专注", value: DurationFormatter.humanReadable(viewModel.todayTotalSeconds))
                Rectangle().fill(ClaudePalette.hairline).frame(width: 1, height: 36)
                recap(label: "完成核心正事", value: "\(core.filter(\.isCompleted).count) / \(core.count) 件")
            }
            .padding(.vertical, 12)
            .background(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous).fill(ClaudePalette.surfaceSoft))
            .overlay(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous)
                .strokeBorder(ClaudePalette.hairline, lineWidth: 1))

            if !unfinished.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(unfinished) { task in
                            HStack(spacing: 8) {
                                Circle().fill(ClaudePalette.mutedSoft).frame(width: 5, height: 5)
                                Text(task.trimmedTitle)
                                    .font(ClaudeTypography.bodySM)
                                    .foregroundStyle(ClaudePalette.body)
                                    .lineLimit(1)
                            }
                        }
                    }
                    Toggle("将未完成的 \(unfinished.count) 件核心正事顺延到明天", isOn: $deferTasks)
                        .toggleStyle(.checkbox)
                        .font(ClaudeTypography.bodySM)
                        .foregroundStyle(ClaudePalette.ink)
                }
            }

            if viewModel.isActive {
                Toggle("同时结束当前进行中的计时", isOn: $endSession)
                    .toggleStyle(.checkbox)
                    .font(ClaudeTypography.bodySM)
                    .foregroundStyle(ClaudePalette.ink)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("明天醒来第一件 15 分钟小事")
                    .font(ClaudeTypography.caption)
                    .foregroundStyle(ClaudePalette.muted)
                TextField("例如：先读完 Fig.3 的方法部分", text: $firstStep)
                    .claudeTextField()
                    .onSubmit(complete)
            }

            HStack {
                Spacer()
                Button("取消") {
                    viewModel.isShutdownSheetPresented = false
                    dismiss()
                }
                .buttonStyle(ClaudeSecondaryButtonStyle())
                .keyboardShortcut(.cancelAction)
                Button(action: complete) {
                    Label("正式关机下班", systemImage: "moon.stars")
                }
                .buttonStyle(ClaudePrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(28)
        .frame(width: 520)
        .background(ClaudePalette.canvas)
        .onAppear {
            guard !didLoad else { return }
            didLoad = true
            firstStep = viewModel.todayTomorrowFirstStep
        }
    }

    private func recap(label: String, value: String) -> some View {
        VStack(spacing: 3) {
            Text(label)
                .font(ClaudeTypography.caption)
                .foregroundStyle(ClaudePalette.mutedSoft)
            Text(value)
                .font(ClaudeTypography.number(18))
                .foregroundStyle(ClaudePalette.ink)
        }
        .frame(maxWidth: .infinity)
    }

    private func complete() {
        viewModel.completeShutdownRitual(
            deferUnfinishedTasks: deferTasks && !viewModel.unfinishedDailyFocusTasks.isEmpty,
            endRunningSession: endSession && viewModel.isActive,
            tomorrowFirstStep: firstStep)
    }
}

// MARK: - Single-task wall

/// 「四堵墙」: while focusing, only the one thing in front of you is visible.
struct SingleTaskWallCard: View {
    @Environment(LabForgeViewModel.self) private var viewModel
    var compact = false

    var body: some View {
        let notes = viewModel.unresolvedSparkNotes.count
        VStack(alignment: .leading, spacing: compact ? 10 : 14) {
            Text("SINGLE TASK · 四堵墙").claudeEyebrow(ClaudePalette.primary)
            VStack(alignment: .leading, spacing: 4) {
                Text(primaryTitle)
                    .claudeDisplay(compact ? 19 : 26)
                    .foregroundStyle(ClaudePalette.ink)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if let round = roundTitle {
                    Text(round)
                        .font(compact ? ClaudeTypography.caption : ClaudeTypography.bodySM)
                        .foregroundStyle(ClaudePalette.muted)
                        .lineLimit(1)
                }
            }
            Text("一次只攻一件事 · 隔离其他干扰")
                .font(ClaudeTypography.serif(compact ? 13 : 15))
                .tracking(-0.2)
                .foregroundStyle(ClaudePalette.body)

            HStack(spacing: 10) {
                Button(action: viewModel.openQuickCapture) {
                    Label("到时候再说 · \(GlobalHotKeyService.quickCaptureShortcutLabel)", systemImage: "square.and.pencil")
                }
                .buttonStyle(ClaudeSecondaryButtonStyle(fullWidth: compact, height: compact ? 32 : 36))
                .help("杂念先存进闪念便条，专注结束后再处理")
                if notes > 0 && !compact {
                    Text("已存 \(notes) 条闪念")
                        .font(ClaudeTypography.number(12))
                        .foregroundStyle(ClaudePalette.mutedSoft)
                }
                if !compact { Spacer(minLength: 0) }
            }
            HStack {
                if notes > 0 && compact {
                    Text("已存 \(notes) 条闪念")
                        .font(ClaudeTypography.number(11.5))
                        .foregroundStyle(ClaudePalette.mutedSoft)
                }
                Spacer(minLength: 0)
                Button("暂时展开其他事项") { viewModel.isWallModeTemporarilyExpanded = true }
                    .buttonStyle(ClaudeTextButtonStyle())
            }
        }
        .padding(compact ? 14 : 24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: compact ? ClaudeRadius.md : ClaudeRadius.lg, style: .continuous)
            .fill(ClaudePalette.surfaceSoft))
        .overlay(RoundedRectangle(cornerRadius: compact ? ClaudeRadius.md : ClaudeRadius.lg, style: .continuous)
            .strokeBorder(ClaudePalette.primary.opacity(0.22), lineWidth: 1))
    }

    private var primaryTitle: String {
        if let title = viewModel.activeFocusTask?.trimmedTitle, !title.isEmpty { return title }
        let goal = viewModel.activeSession?.goal.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return goal.isEmpty ? "自由专注中" : goal
    }

    private var roundTitle: String? {
        guard let step = viewModel.activeFocusSubstep else { return nil }
        return "本轮 · \(step.title)"
    }
}
