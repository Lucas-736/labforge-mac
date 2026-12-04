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

    /// Detailed summary for confirmations and conflict notices: includes cross-day dates, multi-day
    /// all-day range, location, and calendar name so external changes are immediately identifiable.
    static func detailedSummary(_ event: HardEvent, now: Date, calendar: Calendar) -> String {
        let schedule: String
        if event.isAllDay {
            let range = CalendarGapEngine.inclusiveAllDayRange(startTime: event.startTime, endTime: event.endTime,
                                                               calendar: calendar)
            if calendar.isDate(range.startDay, inSameDayAs: range.endDay) {
                let dayLabel = calendar.isDate(range.startDay, inSameDayAs: now)
                    ? "今日" : LabForgeViewModel.shortDate(range.startDay)
                schedule = "\(dayLabel) 全天"
            } else {
                schedule = "\(LabForgeViewModel.shortDate(range.startDay))–\(LabForgeViewModel.shortDate(range.endDay)) 全天"
            }
        } else {
            let sameAsToday = calendar.isDate(event.startTime, inSameDayAs: now)
                && calendar.isDate(event.endTime, inSameDayAs: now)
            if sameAsToday {
                schedule = timeRange(event)
            } else if calendar.isDate(event.startTime, inSameDayAs: event.endTime) {
                schedule = "\(LabForgeViewModel.shortDate(event.startTime)) \(timeRange(event))"
            } else {
                schedule = "\(LabForgeViewModel.shortDate(event.startTime)) \(LabForgeViewModel.timeString(event.startTime)) – \(LabForgeViewModel.shortDate(event.endTime)) \(LabForgeViewModel.timeString(event.endTime))"
            }
        }
        var parts = ["「\(displayTitle(event))」\(schedule)"]
        let loc = event.location.trimmingCharacters(in: .whitespacesAndNewlines)
        if !loc.isEmpty { parts.append("地点：\(loc)") }
        let calName = event.calendarTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if (event.source == .systemCalendar || event.source == .icsSubscription) && !calName.isEmpty {
            parts.append("日历：\(calName)")
        }
        return parts.joined(separator: " · ")
    }

    /// "明天 · 12月5日 周六" / "12月7日 周一" for an upcoming day header.
    static func upcomingDayLabel(_ day: Date, now: Date, calendar: Calendar) -> String {
        let weekday = day.formatted(Date.FormatStyle(locale: Locale(identifier: "zh_CN")).weekday(.abbreviated))
        let date = "\(LabForgeViewModel.shortDate(day)) \(weekday)"
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)),
           calendar.isDate(day, inSameDayAs: tomorrow) { return "明天 · \(date)" }
        return date
    }

    /// Location + calendar name (Apple Calendar / ICS) + recurrence hints.
    static func rowDetail(_ event: HardEvent) -> String? {
        let showsCalendar = event.source == .systemCalendar || event.source == .icsSubscription
        var parts = [event.location, showsCalendar ? event.calendarTitle : ""]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if event.isDetached {
            parts.append("重复 · 单独场次")
        } else if event.isRecurring {
            parts.append("重复")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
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
    /// Optional parent-owned add-form binding so compact cards stay mounted while a draft is open.
    var externalIsAdding: Binding<Bool>?
    @State private var localIsAdding = false
    @State private var showUpcoming = true

    private var isAdding: Bool {
        externalIsAdding?.wrappedValue ?? localIsAdding
    }

    private func setIsAdding(_ value: Bool) {
        if let externalIsAdding {
            externalIsAdding.wrappedValue = value
        } else {
            localIsAdding = value
        }
    }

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
                if !viewModel.enabledICSSubscriptions.isEmpty {
                    Button {
                        viewModel.syncAllICSSubscriptions(userInitiated: true)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(ClaudeTextButtonStyle(color: ClaudePalette.mutedSoft))
                    .disabled(viewModel.isAnyICSSubscriptionSyncing)
                    .help("立即刷新课表订阅")
                    .accessibilityLabel("立即刷新课表订阅")
                }
                Button {
                    setIsAdding(!isAdding)
                } label: {
                    Text(isAdding ? "收起" : "+ 添加硬日程")
                }
                .buttonStyle(ClaudeTextButtonStyle(color: ClaudePalette.accentForeground))
            }

            if let hiddenPrompt = viewModel.hiddenWrittenCalendarPrompt {
                HStack(spacing: 8) {
                    Image(systemName: "eye.slash")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(ClaudePalette.accentAmber)
                    Text("「\(hiddenPrompt.title)」暂未勾选读取，刚写入的日程不会在今日列表显示。")
                        .font(ClaudeTypography.caption)
                        .foregroundStyle(ClaudePalette.body)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button("加入读取", action: viewModel.includeHiddenWrittenCalendar)
                        .buttonStyle(ClaudeTextButtonStyle(color: ClaudePalette.accentForeground))
                    Button("忽略", action: viewModel.dismissHiddenWrittenCalendarPrompt)
                        .buttonStyle(ClaudeTextButtonStyle(color: ClaudePalette.mutedSoft))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous).fill(ClaudePalette.surfaceCard))
                .overlay(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous)
                    .strokeBorder(ClaudePalette.accentAmber.opacity(0.3), lineWidth: 1))
            }

            if !events.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(events.enumerated()), id: \.element.id) { index, event in
                        if index > 0 { ClaudeDivider(color: ClaudePalette.hairlineSoft) }
                        HardEventRow(event: event, compact: compact,
                                     onEdit: { viewModel.editingHardEvent = event },
                                     onRequestDelete: { viewModel.requestDeleteHardEvent(event) })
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
                HardEventAddForm(compact: compact) { setIsAdding(false) }
                    .transition(.opacity)
            }

            if !compact {
                let upcoming = viewModel.upcomingHardEventDays
                if !upcoming.isEmpty {
                    UpcomingHardEventsSection(days: upcoming, isExpanded: $showUpcoming)
                }
            }

            if !compact && !viewModel.calendarIntegrationEnabled {
                Button(viewModel.enabledICSSubscriptions.isEmpty ? "连接 Apple 日历或添加 ICS 课表订阅 →"
                                                                  : "连接 Apple 日历（双向同步）→") {
                    viewModel.selectedTab = .settings
                }
                .buttonStyle(ClaudeTextButtonStyle())
            }
        }
        .claudeCard(compact ? .soft : .canvas, padding: compact ? 20 : 24)
        .animation(.easeOut(duration: 0.18), value: isAdding)
        .animation(.easeOut(duration: 0.18), value: showUpcoming)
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
    let onEdit: () -> Void
    let onRequestDelete: () -> Void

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
            switch event.source {
            case .manual:
                pill("手动")
            case .systemCalendar:
                pill("Apple 日历")
                if event.isReadOnly {
                    pill("只读")
                        .help("此日程来自只读或订阅日历，无法修改")
                }
            case .icsSubscription:
                pill("课表订阅")
                    .help("来自只读 ICS 订阅，请在「设置」中管理订阅")
            }
            if event.canEdit {
                iconButton("pencil", help: "编辑这条硬日程", label: "编辑 \(HardEventFormat.displayTitle(event))",
                           action: onEdit)
                iconButton("xmark",
                           help: event.source == .systemCalendar ? "从 Apple 日历删除" : "删除这条手动硬日程",
                           label: "删除 \(HardEventFormat.displayTitle(event))") {
                    if event.source == .manual {
                        _ = viewModel.deleteHardEvent(event)
                    } else {
                        onRequestDelete()
                    }
                }
            }
        }
        .padding(.vertical, compact ? 7 : 9)
        .opacity(past ? 0.5 : 1)
    }

    private func pill(_ text: String) -> some View {
        Text(text)
            .font(ClaudeTypography.captionUppercase)
            .foregroundStyle(ClaudePalette.mutedSoft)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .overlay(Capsule().strokeBorder(ClaudePalette.hairlineSoft, lineWidth: 1))
            .lineLimit(1)
            .fixedSize()
    }

    private func iconButton(_ systemImage: String, help: String, label: String,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(ClaudePalette.mutedSoft)
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help(help)
        .accessibilityLabel(label)
    }

    private var detail: String? { HardEventFormat.rowDetail(event) }
}

// MARK: - Upcoming 7 days (read-only preview)

/// Collapsible read-only preview of the next 7 days' fixed anchors (no actions, no checkboxes).
private struct UpcomingHardEventsSection: View {
    @Environment(LabForgeViewModel.self) private var viewModel
    let days: [CalendarGapEngine.DaySchedule]
    @Binding var isExpanded: Bool

    var body: some View {
        let total = days.reduce(0) { $0 + $1.events.count }
        VStack(alignment: .leading, spacing: 10) {
            ClaudeDivider(color: ClaudePalette.hairlineSoft)
            Button {
                isExpanded.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .foregroundStyle(ClaudePalette.mutedSoft)
                    Text("近期安排（未来 \(LabForgeViewModel.upcomingDayCount) 天）")
                        .font(ClaudeTypography.titleSM)
                        .foregroundStyle(ClaudePalette.ink)
                    Spacer(minLength: 8)
                    Text("\(days.count) 天 · \(total) 场")
                        .font(ClaudeTypography.caption)
                        .monospacedDigit()
                        .foregroundStyle(ClaudePalette.mutedSoft)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isExpanded ? "收起近期安排" : "展开近期安排")

            if isExpanded {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(days) { day in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(HardEventFormat.upcomingDayLabel(day.date, now: viewModel.now, calendar: viewModel.calendar))
                                .font(ClaudeTypography.caption)
                                .foregroundStyle(ClaudePalette.muted)
                            VStack(spacing: 0) {
                                ForEach(Array(day.events.enumerated()), id: \.element.id) { index, event in
                                    if index > 0 { ClaudeDivider(color: ClaudePalette.hairlineSoft) }
                                    row(event, on: day.date)
                                }
                            }
                            .padding(.horizontal, 12)
                            .background(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous)
                                .fill(ClaudePalette.surfaceSoft))
                            .overlay(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous)
                                .strokeBorder(ClaudePalette.hairline, lineWidth: 1))
                        }
                    }
                }
                .transition(.opacity)
            }
        }
    }

    private func row(_ event: HardEvent, on day: Date) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(timeLabel(event, on: day))
                .font(ClaudeTypography.number(12, weight: .medium))
                .foregroundStyle(ClaudePalette.body)
                .lineLimit(1)
                .frame(width: 92, alignment: .leading)
            Text(HardEventFormat.displayTitle(event))
                .font(ClaudeTypography.bodySM)
                .foregroundStyle(ClaudePalette.ink)
                .lineLimit(1)
                .layoutPriority(1)
            if let detail = HardEventFormat.rowDetail(event) {
                Text(detail)
                    .font(ClaudeTypography.caption)
                    .foregroundStyle(ClaudePalette.mutedSoft)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 7)
        .help(HardEventFormat.detailedSummary(event, now: viewModel.now, calendar: viewModel.calendar))
    }

    /// Cross-day timed events show "起 08:00" / "至 10:00" on the days they continue across.
    private func timeLabel(_ event: HardEvent, on day: Date) -> String {
        let calendar = viewModel.calendar
        guard !event.isAllDay else { return "全天" }
        let startsToday = calendar.isDate(event.startTime, inSameDayAs: day)
        let endsToday = calendar.isDate(event.endTime, inSameDayAs: day)
            || calendar.startOfDay(for: event.endTime) == calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: day))
                && event.endTime == calendar.startOfDay(for: event.endTime)
        if startsToday && endsToday { return HardEventFormat.timeRange(event) }
        if startsToday { return "\(LabForgeViewModel.timeString(event.startTime)) 起" }
        if endsToday { return "至 \(LabForgeViewModel.timeString(event.endTime))" }
        return "进行中"
    }
}

// MARK: - Delete confirmation (Apple Calendar events)

/// Confirms before deleting an Apple Calendar event; recurring non-detached events choose the span.
/// Re-prompts with refreshed details if the event changed externally while the dialog was open.
private struct HardEventDeleteConfirmation: ViewModifier {
    @Environment(LabForgeViewModel.self) private var viewModel
    @Binding var pending: HardEvent?
    @Binding var notice: String?
    var onDeleted: () -> Void = {}
    var onFailed: (String) -> Void = { _ in }

    func body(content: Content) -> some View {
        content.confirmationDialog(
            pending?.supportsFutureRecurrenceSpan == true ? "删除这条重复日程？" : "从 Apple 日历删除这条日程？",
            isPresented: Binding(
                get: { pending != nil },
                set: {
                    if !$0 {
                        pending = nil
                        notice = nil
                    }
                }
            ),
            titleVisibility: .visible,
            presenting: pending
        ) { event in
            if event.supportsFutureRecurrenceSpan {
                Button("仅删除这一次", role: .destructive) { delete(event, span: .thisEvent) }
                Button("删除本次及以后", role: .destructive) { delete(event, span: .futureEvents) }
            } else {
                Button("删除", role: .destructive) { delete(event, span: .thisEvent) }
            }
            Button("取消", role: .cancel) {}
        } message: { event in
            Text(messageText(for: event))
        }
    }

    private func messageText(for event: HardEvent) -> String {
        let summary = HardEventFormat.detailedSummary(event, now: viewModel.now, calendar: viewModel.calendar)
        let base = "\(summary) 会同时从 Apple 日历中删除，所有同步设备都会生效。"
        let detachedNote = event.isDetached ? "（此为重复日程中的单独场次，仅删除这一次。）" : ""
        if let notice, !notice.isEmpty {
            return "\(notice)\n\(base)\(detachedNote)"
        }
        return base + detachedNote
    }

    private func delete(_ event: HardEvent, span: CalendarSyncService.RecurrenceEditSpan) {
        pending = nil
        notice = nil
        switch viewModel.deleteHardEvent(event, span: span) {
        case .deleted:
            onDeleted()
        case .stale(let message, let latest):
            // Re-present on the next run-loop turn so SwiftUI shows the refreshed event before deleting.
            Task { @MainActor in
                notice = message
                pending = latest
            }
        case .failed(let message):
            onFailed(message)
        }
    }
}

extension View {
    func hardEventDeleteConfirmation(_ pending: Binding<HardEvent?>,
                                     notice: Binding<String?>,
                                     onDeleted: @escaping () -> Void = {},
                                     onFailed: @escaping (String) -> Void = { _ in }) -> some View {
        modifier(HardEventDeleteConfirmation(pending: pending, notice: notice,
                                             onDeleted: onDeleted, onFailed: onFailed))
    }
}

// MARK: - Add form

/// Title, optional location, all-day toggle (with explicit inclusive days) and start/end times;
/// preserves explicit destination intent and never silently reroutes or downgrades on failure.
private struct HardEventAddForm: View {
    @Environment(LabForgeViewModel.self) private var viewModel
    var compact = false
    let onDone: () -> Void
    @State private var title = ""
    @State private var location = ""
    @State private var isAllDay = false
    @State private var start: Date
    @State private var end: Date
    @State private var allDayStartDay: Date
    @State private var allDayEndDay: Date
    @State private var destination: LabForgeViewModel.HardEventWriteDestination = .automatic
    @State private var didInitializeDestination = false
    @State private var inlineError: String?

    init(compact: Bool = false, onDone: @escaping () -> Void) {
        self.compact = compact
        self.onDone = onDone
        let now = Date()
        let defaults = Self.defaultRange(from: now)
        let todayStart = Calendar.current.startOfDay(for: now)
        _start = State(initialValue: defaults.start)
        _end = State(initialValue: defaults.end)
        _allDayStartDay = State(initialValue: todayStart)
        _allDayEndDay = State(initialValue: todayStart)
    }

    var body: some View {
        let writable = viewModel.writableSystemCalendars
        let autoTarget = viewModel.resolvedWriteCalendar
        let cal = viewModel.calendar
        VStack(alignment: .leading, spacing: 10) {
            TextField("例如：组会 / 共聚焦预约 / 上课", text: $title)
                .claudeTextField(height: compact ? 32 : 36)
                .onSubmit(save)
            TextField("地点（可选）", text: $location)
                .claudeTextField(height: compact ? 30 : 32)
                .onSubmit(save)
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .bottom, spacing: 10) {
                    Toggle("全天", isOn: $isAllDay)
                        .toggleStyle(.checkbox)
                        .tint(ClaudePalette.primary)
                        .font(ClaudeTypography.bodySM)
                        .foregroundStyle(ClaudePalette.ink)
                        .padding(.bottom, 4)
                    if !isAllDay {
                        timeField(startFieldLabel(calendar: cal), selection: startTimeBinding)
                        timeField(endFieldLabel(calendar: cal), selection: endTimeBinding)
                    }
                    Spacer(minLength: 0)
                }
                if isAllDay {
                    HStack(spacing: 10) {
                        dayField("开始日期", selection: allDayStartBinding)
                        dayField("结束日期", selection: allDayEndBinding)
                        Spacer(minLength: 0)
                    }
                } else if !cal.isDate(start, inSameDayAs: viewModel.now) || !cal.isDate(end, inSameDayAs: start) {
                    Text(crossDayHint(calendar: cal))
                        .font(ClaudeTypography.caption)
                        .foregroundStyle(ClaudePalette.muted)
                }
            }

            if let inlineError {
                inlineErrorBanner(inlineError)
            }

            HStack(spacing: 10) {
                if viewModel.canWriteToAppleCalendar || destination != .localOnly {
                    destinationMenu(writable: writable, autoTarget: autoTarget)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text("仅保存在 LabForge")
                        .font(ClaudeTypography.caption)
                        .foregroundStyle(ClaudePalette.mutedSoft)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Button("保存", action: save)
                    .buttonStyle(ClaudePrimaryButtonStyle(height: compact ? 30 : 32))
                    .fixedSize()
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous).fill(ClaudePalette.canvas))
        .overlay(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous)
            .strokeBorder(ClaudePalette.hairline, lineWidth: 1))
        .onAppear {
            guard !didInitializeDestination else { return }
            didInitializeDestination = true
            destination = viewModel.canWriteToAppleCalendar ? .automatic : .localOnly
        }
        .onChange(of: destination) { _, _ in inlineError = nil }
    }

    private var startTimeBinding: Binding<Date> {
        Binding(
            get: { start },
            set: { newValue in
                let length = end.timeIntervalSince(start)
                start = newValue
                end = newValue.addingTimeInterval(length >= 15 * 60 ? length : 3600)
                inlineError = nil
            }
        )
    }

    private var endTimeBinding: Binding<Date> {
        Binding(
            get: { end },
            set: { newValue in
                end = newValue
                inlineError = nil
            }
        )
    }

    private var allDayStartBinding: Binding<Date> {
        Binding(
            get: { allDayStartDay },
            set: { newValue in
                allDayStartDay = newValue
                if viewModel.calendar.startOfDay(for: allDayEndDay) < viewModel.calendar.startOfDay(for: newValue) {
                    allDayEndDay = newValue
                }
                inlineError = nil
            }
        )
    }

    private var allDayEndBinding: Binding<Date> {
        Binding(
            get: { allDayEndDay },
            set: { newValue in
                allDayEndDay = newValue
                inlineError = nil
            }
        )
    }

    private func startFieldLabel(calendar: Calendar) -> String {
        calendar.isDate(start, inSameDayAs: viewModel.now)
            ? "开始"
            : "开始（\(LabForgeViewModel.shortDate(start))）"
    }

    private func endFieldLabel(calendar: Calendar) -> String {
        calendar.isDate(end, inSameDayAs: viewModel.now)
            ? "结束"
            : "结束（\(LabForgeViewModel.shortDate(end))）"
    }

    private func crossDayHint(calendar: Calendar) -> String {
        "\(LabForgeViewModel.shortDate(start)) \(LabForgeViewModel.timeString(start)) – \(LabForgeViewModel.shortDate(end)) \(LabForgeViewModel.timeString(end))"
    }

    private func destinationLabel(writable: [CalendarSyncService.SystemCalendarInfo],
                                  autoTarget: CalendarSyncService.SystemCalendarInfo?) -> (icon: String, text: String, isWarning: Bool) {
        switch destination {
        case .localOnly:
            return ("tray", "仅保存在 LabForge", false)
        case .automatic:
            if let autoTarget {
                return ("calendar", "自动写入「\(autoTarget.title)」", false)
            }
            return ("exclamationmark.triangle", "Apple 日历暂不可写入", true)
        case .calendar(let id, let savedTitle):
            if let live = writable.first(where: { $0.id == id }) {
                return ("calendar", "写入「\(live.title)」", false)
            }
            let name = savedTitle.isEmpty ? "已选日历" : "「\(savedTitle)」"
            return ("exclamationmark.triangle", "\(name)不可用，请重选", true)
        }
    }

    private func destinationMenu(writable: [CalendarSyncService.SystemCalendarInfo],
                                 autoTarget: CalendarSyncService.SystemCalendarInfo?) -> some View {
        let display = destinationLabel(writable: writable, autoTarget: autoTarget)
        return Menu {
            if let autoTarget {
                Button {
                    destination = .automatic
                } label: {
                    if destination == .automatic {
                        Label("自动（\(autoTarget.title)）", systemImage: "checkmark")
                    } else {
                        Text("自动（\(autoTarget.title)）")
                    }
                }
                Divider()
            }
            ForEach(writable) { info in
                Button {
                    destination = .calendar(id: info.id, title: info.title)
                } label: {
                    if case .calendar(let id, _) = destination, id == info.id {
                        Label(menuTitle(info), systemImage: "checkmark")
                    } else {
                        Text(menuTitle(info))
                    }
                }
            }
            if !writable.isEmpty { Divider() }
            Button {
                destination = .localOnly
            } label: {
                if destination == .localOnly {
                    Label("仅保存在 LabForge", systemImage: "checkmark")
                } else {
                    Text("仅保存在 LabForge")
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: display.icon)
                    .font(.system(size: 10.5, weight: .medium))
                Text(display.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .font(ClaudeTypography.caption)
            .foregroundStyle(display.isWarning ? ClaudePalette.error : ClaudePalette.accentForeground)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .help("选择这条硬日程保存到哪里")
    }

    private func menuTitle(_ info: CalendarSyncService.SystemCalendarInfo) -> String {
        info.sourceTitle.isEmpty ? info.title : "\(info.title)（\(info.sourceTitle)）"
    }

    private func timeField(_ label: String, selection: Binding<Date>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(ClaudeTypography.caption)
                .foregroundStyle(ClaudePalette.mutedSoft)
                .lineLimit(1)
            DatePicker("", selection: selection, displayedComponents: .hourAndMinute)
                .labelsHidden()
                .datePickerStyle(.field)
                .frame(width: 78)
        }
    }

    private func dayField(_ label: String, selection: Binding<Date>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(ClaudeTypography.caption)
                .foregroundStyle(ClaudePalette.mutedSoft)
                .lineLimit(1)
            DatePicker("", selection: selection, displayedComponents: .date)
                .labelsHidden()
                .datePickerStyle(.field)
        }
    }

    private func save() {
        inlineError = nil
        let cal = viewModel.calendar
        let schedule: CalendarSyncService.ScheduleInput
        if isAllDay {
            guard let range = CalendarGapEngine.validatedAllDayRange(start: allDayStartDay, end: allDayEndDay, calendar: cal) else {
                inlineError = "结束日期不能早于开始日期。"
                return
            }
            schedule = .allDay(range)
        } else {
            guard end >= start else {
                inlineError = "结束时间不能早于开始时间。"
                return
            }
            schedule = .timed(start: start, end: end)
        }
        switch viewModel.addHardEvent(title: title, location: location, schedule: schedule, destination: destination) {
        case .saved:
            title = ""
            location = ""
            isAllDay = false
            let now = Date()
            let next = Self.defaultRange(from: now)
            let todayStart = cal.startOfDay(for: now)
            start = next.start
            end = next.end
            allDayStartDay = todayStart
            allDayEndDay = todayStart
            onDone()
        case .failed(let message), .conflict(let message, _):
            inlineError = message
        }
    }

    /// The next half-hour boundary and one hour after it.
    static func defaultRange(from now: Date, calendar: Calendar = .current) -> (start: Date, end: Date) {
        var c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: now)
        let minute = c.minute ?? 0
        c.minute = minute < 30 ? 30 : 0
        let base = calendar.date(from: c) ?? now
        let start = minute < 30 ? base : base.addingTimeInterval(3600)
        return (start, start.addingTimeInterval(3600))
    }
}

// MARK: - Editor sheet

/// Edit a manual or writable Apple Calendar hard event; Apple Calendar changes patch only modified fields
/// and surface external conflicts or mutation errors inline without losing the draft.
struct HardEventEditorSheet: View {
    @Environment(LabForgeViewModel.self) private var viewModel
    @Environment(\.dismiss) private var dismiss
    @State private var originEvent: HardEvent
    @State private var title: String
    @State private var location: String
    @State private var isAllDay: Bool
    @State private var timedStart: Date
    @State private var timedEnd: Date
    @State private var allDayStartDay: Date
    @State private var allDayEndDay: Date
    @State private var targetCalendarID: String
    @State private var span: CalendarSyncService.RecurrenceEditSpan = .thisEvent
    @State private var pendingDelete: HardEvent?
    @State private var pendingDeleteNotice: String?
    @State private var inlineError: String?
    @State private var conflictLatest: HardEvent?

    init(event: HardEvent, calendar: Calendar = .current) {
        let dayRange = CalendarGapEngine.inclusiveAllDayRange(startTime: event.startTime, endTime: event.endTime,
                                                              calendar: calendar)
        let fallbackTimedStart = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: dayRange.startDay)
            ?? dayRange.startDay
        let initialTimedStart = event.isAllDay ? fallbackTimedStart : event.startTime
        let initialTimedEnd = event.isAllDay
            ? fallbackTimedStart.addingTimeInterval(3600)
            : max(event.startTime, event.endTime)

        _originEvent = State(initialValue: event)
        _title = State(initialValue: event.title)
        _location = State(initialValue: event.location)
        _isAllDay = State(initialValue: event.isAllDay)
        _timedStart = State(initialValue: initialTimedStart)
        _timedEnd = State(initialValue: initialTimedEnd)
        _allDayStartDay = State(initialValue: dayRange.startDay)
        _allDayEndDay = State(initialValue: dayRange.endDay)
        _targetCalendarID = State(initialValue: event.calendarID)
    }

    private var isSystem: Bool { originEvent.source == .systemCalendar }

    var body: some View {
        let writable = viewModel.writableSystemCalendars
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                Text(isSystem ? "APPLE CALENDAR · 硬日程" : "LABFORGE · 硬日程").claudeEyebrow(ClaudePalette.primary)
                Text("修改硬日程")
                    .claudeDisplay(30)
                    .foregroundStyle(ClaudePalette.ink)
                Text(subtitle)
                    .font(ClaudeTypography.bodyMD)
                    .foregroundStyle(ClaudePalette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let conflictLatest {
                conflictBanner(latest: conflictLatest)
            } else if let inlineError {
                inlineErrorBanner(inlineError)
            }

            field("名称") {
                TextField("例如：组会 / 共聚焦预约 / 上课", text: $title)
                    .claudeTextField()
                    .onSubmit { save(allowOverwrite: false) }
            }
            field("地点（可选）") {
                TextField("例如：B302 / 腾讯会议", text: $location)
                    .claudeTextField()
            }

            VStack(alignment: .leading, spacing: 10) {
                Toggle("全天", isOn: isAllDayBinding)
                    .toggleStyle(.checkbox)
                    .tint(ClaudePalette.primary)
                    .font(ClaudeTypography.bodySM)
                    .foregroundStyle(ClaudePalette.ink)
                HStack(spacing: 16) {
                    if isAllDay {
                        dayPicker("开始日期", selection: allDayStartBinding)
                        dayPicker("结束日期", selection: allDayEndBinding)
                    } else {
                        timedPicker("开始", selection: timedStartBinding)
                        timedPicker("结束", selection: timedEndBinding)
                    }
                    Spacer(minLength: 0)
                }
            }

            if originEvent.canMoveCalendar && writable.count > 1 {
                field("所在日历") {
                    Picker("", selection: $targetCalendarID) {
                        if !targetCalendarID.isEmpty, !writable.contains(where: { $0.id == targetCalendarID }) {
                            Text(originEvent.calendarTitle.isEmpty ? "原日历（不可用）" : "\(originEvent.calendarTitle)（不可用）")
                                .tag(targetCalendarID)
                        }
                        ForEach(writable) { info in
                            Text(info.sourceTitle.isEmpty ? info.title : "\(info.title)（\(info.sourceTitle)）")
                                .tag(info.id)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(maxWidth: 300, alignment: .leading)
                }
            }

            if originEvent.supportsFutureRecurrenceSpan {
                field("修改范围") {
                    Picker("", selection: $span) {
                        ForEach(CalendarSyncService.RecurrenceEditSpan.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 260)
                }
            } else if isSystem && originEvent.isDetached {
                Text("这是重复日程中被单独调整过的场次，修改与删除仅影响这一次。")
                    .font(ClaudeTypography.caption)
                    .foregroundStyle(ClaudePalette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                Button("删除", role: .destructive) {
                    inlineError = nil
                    conflictLatest = nil
                    if isSystem {
                        pendingDeleteNotice = nil
                        pendingDelete = originEvent
                    } else {
                        switch viewModel.deleteHardEvent(originEvent) {
                        case .deleted:
                            dismiss()
                        case .failed(let msg), .stale(let msg, _):
                            inlineError = msg
                        }
                    }
                }
                .buttonStyle(ClaudeTextButtonStyle(color: ClaudePalette.error))
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(ClaudeSecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button(isSystem ? "同步修改到日历" : "保存修改") { save(allowOverwrite: false) }
                    .buttonStyle(ClaudePrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(28)
        .frame(width: 520)
        .background(ClaudePalette.canvas)
        .hardEventDeleteConfirmation($pendingDelete, notice: $pendingDeleteNotice,
                                     onDeleted: { dismiss() },
                                     onFailed: { inlineError = $0 })
    }

    private var isAllDayBinding: Binding<Bool> {
        Binding(
            get: { isAllDay },
            set: { allDay in
                isAllDay = allDay
                inlineError = nil
                if !allDay && timedEnd <= timedStart {
                    timedEnd = timedStart.addingTimeInterval(3600)
                }
            }
        )
    }

    private var timedStartBinding: Binding<Date> {
        Binding(
            get: { timedStart },
            set: { newValue in
                let length = timedEnd.timeIntervalSince(timedStart)
                timedStart = newValue
                timedEnd = newValue.addingTimeInterval(max(0, length))
                inlineError = nil
            }
        )
    }

    private var timedEndBinding: Binding<Date> {
        Binding(
            get: { timedEnd },
            set: { newValue in
                timedEnd = newValue
                inlineError = nil
            }
        )
    }

    private var allDayStartBinding: Binding<Date> {
        Binding(
            get: { allDayStartDay },
            set: { newValue in
                allDayStartDay = newValue
                if viewModel.calendar.startOfDay(for: allDayEndDay) < viewModel.calendar.startOfDay(for: newValue) {
                    allDayEndDay = newValue
                }
                inlineError = nil
            }
        )
    }

    private var allDayEndBinding: Binding<Date> {
        Binding(
            get: { allDayEndDay },
            set: { newValue in
                allDayEndDay = newValue
                inlineError = nil
            }
        )
    }

    private var subtitle: String {
        guard isSystem else { return "仅保存在 LabForge 本地，不会写入 Apple 日历。" }
        let name = originEvent.calendarTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let from = name.isEmpty ? "来自 Apple 日历" : "来自 Apple 日历「\(name)」"
        if originEvent.isDetached { return "\(from) · 重复日程中的单独场次。" }
        return originEvent.isRecurring ? "\(from) · 重复日程，可选择修改范围。" : "\(from) · 保存后立即同步。"
    }

    private func conflictBanner(latest: HardEvent) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ClaudePalette.warning)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 4) {
                    Text(inlineError ?? "这条日程刚才在 Apple 日历中被修改过，草稿已保留。")
                        .font(ClaudeTypography.bodySM)
                        .foregroundStyle(ClaudePalette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("当前日历内容：\(HardEventFormat.detailedSummary(latest, now: viewModel.now, calendar: viewModel.calendar))")
                        .font(ClaudeTypography.caption)
                        .foregroundStyle(ClaudePalette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 10) {
                Button("载入最新内容") { loadLatest(latest) }
                    .buttonStyle(ClaudeSecondaryButtonStyle(height: 28, compact: true))
                Button("仍以我的修改覆盖") { save(allowOverwrite: true, locateHint: latest) }
                    .buttonStyle(ClaudePrimaryButtonStyle(height: 28))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous).fill(ClaudePalette.surfaceCard))
        .overlay(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous)
            .strokeBorder(ClaudePalette.warning.opacity(0.45), lineWidth: 1))
    }

    private func loadLatest(_ latest: HardEvent) {
        let cal = viewModel.calendar
        let dayRange = CalendarGapEngine.inclusiveAllDayRange(startTime: latest.startTime, endTime: latest.endTime,
                                                              calendar: cal)
        originEvent = latest
        title = latest.title
        location = latest.location
        isAllDay = latest.isAllDay
        allDayStartDay = dayRange.startDay
        allDayEndDay = dayRange.endDay
        if !latest.isAllDay {
            timedStart = latest.startTime
            timedEnd = max(latest.startTime, latest.endTime)
        }
        targetCalendarID = latest.calendarID
        conflictLatest = nil
        inlineError = nil
    }

    private func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(ClaudeTypography.caption)
                .foregroundStyle(ClaudePalette.muted)
            content()
        }
    }

    private func dayPicker(_ label: String, selection: Binding<Date>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(ClaudeTypography.caption)
                .foregroundStyle(ClaudePalette.mutedSoft)
            DatePicker("", selection: selection, displayedComponents: [.date])
                .labelsHidden()
                .datePickerStyle(.field)
        }
    }

    private func timedPicker(_ label: String, selection: Binding<Date>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(ClaudeTypography.caption)
                .foregroundStyle(ClaudePalette.mutedSoft)
            DatePicker("", selection: selection, displayedComponents: [.date, .hourAndMinute])
                .labelsHidden()
                .datePickerStyle(.field)
        }
    }

    private func save(allowOverwrite: Bool, locateHint: HardEvent? = nil) {
        inlineError = nil
        let cal = viewModel.calendar
        let schedule: CalendarSyncService.ScheduleInput
        if isAllDay {
            guard let range = CalendarGapEngine.validatedAllDayRange(start: allDayStartDay, end: allDayEndDay, calendar: cal) else {
                inlineError = "结束日期不能早于开始日期。"
                return
            }
            schedule = .allDay(range)
        } else {
            guard timedEnd >= timedStart else {
                inlineError = "结束时间不能早于开始时间。"
                return
            }
            schedule = .timed(start: timedStart, end: timedEnd)
        }
        let targetForCapabilities = locateHint ?? originEvent
        switch viewModel.updateHardEvent(
            originEvent,
            title: title,
            location: location,
            schedule: schedule,
            targetCalendarID: targetForCapabilities.canMoveCalendar && !targetCalendarID.isEmpty ? targetCalendarID : nil,
            span: span,
            locateHint: locateHint,
            allowOverwriteExternalChanges: allowOverwrite
        ) {
        case .saved:
            dismiss()
        case .conflict(let message, let latest):
            inlineError = message
            conflictLatest = latest
        case .failed(let message):
            conflictLatest = nil
            inlineError = message
        }
    }
}

private func inlineErrorBanner(_ message: String) -> some View {
    HStack(alignment: .top, spacing: 8) {
        Image(systemName: "exclamationmark.triangle.fill")
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(ClaudePalette.error)
            .padding(.top, 1)
        Text(message)
            .font(ClaudeTypography.caption)
            .foregroundStyle(ClaudePalette.error)
            .fixedSize(horizontal: false, vertical: true)
    }
    .padding(10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous).fill(ClaudePalette.surfaceSoft))
    .overlay(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous)
        .strokeBorder(ClaudePalette.error.opacity(0.35), lineWidth: 1))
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
