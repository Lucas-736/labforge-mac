import LabForgeCore
import SwiftUI

/// What the session editor sheet is editing.
struct IOSSessionEditorRequest: Identifiable {
    enum Mode {
        /// Manual backfill on a day.
        case add(day: Date)
        /// Edit an existing session; a non-nil `suggestedEnd` closes a running session on save.
        case edit(sessionID: UUID, suggestedEnd: Date?)
    }

    let id = UUID()
    let mode: Mode
}

/// 「历史」: daily summaries with session rows, edit / delete, and manual backfill.
struct IOSHistoryView: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel
    @State private var editor: IOSSessionEditorRequest?
    @State private var pendingDelete: LabSession?

    var body: some View {
        let summaries = viewModel.dailySummaries.sorted { $0.date > $1.date }
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: IOSClaudeSpacing.md) {
                    IOSClaudePageHeader(eyebrow: "History · 历史", title: "每一段专注都算数",
                                        subtitle: summaries.isEmpty ? nil
                                            : "共 \(viewModel.data.sessions.count) 段 · \(DurationFormatter.humanReadable(viewModel.totalSeconds))")
                        .padding(.bottom, IOSClaudeSpacing.xs)
                    if summaries.isEmpty {
                        IOSNoticeBanner(systemImage: "clock.arrow.circlepath", title: "还没有记录",
                                        detail: "在「今日」开始第一轮专注，或点右上角「补录」补上之前的实验时间。")
                    }
                    ForEach(summaries) { summary in
                        IOSDaySummaryCard(summary: summary,
                                          onEdit: { editor = IOSSessionEditorRequest(mode: .edit(sessionID: $0.id, suggestedEnd: nil)) },
                                          onDelete: { pendingDelete = $0 },
                                          onBackfill: { editor = IOSSessionEditorRequest(mode: .add(day: summary.date)) })
                    }
                }
                .padding(.horizontal, IOSClaudeSpacing.page)
                .padding(.top, IOSClaudeSpacing.xs)
                .padding(.bottom, IOSClaudeSpacing.xxl)
            }
            .claudePageBackground()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        editor = IOSSessionEditorRequest(mode: .add(day: viewModel.now))
                    } label: {
                        Label("补录", systemImage: "plus.circle")
                            .labelStyle(.titleAndIcon)
                    }
                }
            }
            .claudeNavigationChrome()
            .sheet(item: $editor) { request in
                IOSSessionEditorSheet(request: request).environment(viewModel)
            }
            .confirmationDialog("删除这条记录？", isPresented: deleteDialogBinding, titleVisibility: .visible,
                                presenting: pendingDelete) { session in
                Button("删除", role: .destructive) { viewModel.deleteSession(id: session.id) }
            } message: { session in
                Text("\(LabForgeIOSViewModel.shortDate(session.startTime)) · \(DurationFormatter.humanReadable(session.duration(asOf: viewModel.now)))，删除后无法恢复。")
            }
        }
        .onAppear(perform: consumePendingRequests)
        .onChange(of: viewModel.pendingBackfillDate) { _, _ in consumePendingRequests() }
        .onChange(of: viewModel.pendingSessionEdit) { _, _ in consumePendingRequests() }
    }

    private var deleteDialogBinding: Binding<Bool> {
        Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })
    }

    private func consumePendingRequests() {
        if let edit = viewModel.consumePendingSessionEdit() {
            editor = IOSSessionEditorRequest(mode: .edit(sessionID: edit.sessionID, suggestedEnd: edit.suggestedEnd))
        } else if let day = viewModel.consumePendingBackfill() {
            editor = IOSSessionEditorRequest(mode: .add(day: day))
        }
    }
}

// MARK: - Day card

private struct IOSDaySummaryCard: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel
    let summary: DailySummary
    let onEdit: (LabSession) -> Void
    let onDelete: (LabSession) -> Void
    let onBackfill: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(LabForgeIOSViewModel.chineseDate(summary.date))
                        .claudeDisplay(19, tracking: -0.3)
                        .foregroundStyle(IOSClaudePalette.ink)
                    if !summary.goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("目标：\(summary.goal)")
                            .font(IOSClaudeTypography.bodySM)
                            .foregroundStyle(IOSClaudePalette.body)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(DurationFormatter.humanReadable(summary.totalSeconds))
                        .font(IOSClaudeTypography.number(15, weight: .medium))
                        .foregroundStyle(IOSClaudePalette.ink)
                    Text("\(summary.sessionCount) 段")
                        .font(IOSClaudeTypography.caption)
                        .foregroundStyle(IOSClaudePalette.mutedSoft)
                }
            }
            IOSClaudeDivider(color: IOSClaudePalette.hairlineSoft)
            ForEach(summary.sessions.sorted { $0.startTime < $1.startTime }) { session in
                Button {
                    onEdit(session)
                } label: {
                    IOSSessionRow(session: session)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button { onEdit(session) } label: { Label("编辑", systemImage: "square.and.pencil") }
                    Button(role: .destructive) { onDelete(session) } label: { Label("删除", systemImage: "trash") }
                }
            }
            Button(action: onBackfill) {
                Label("补录这一天", systemImage: "plus")
            }
            .buttonStyle(IOSClaudeTextButtonStyle(color: IOSClaudePalette.muted))
            .font(IOSClaudeTypography.caption)
        }
        .claudeCard(.canvas, padding: 18)
    }
}

private struct IOSSessionRow: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel
    let session: LabSession

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(LabForgeIOSViewModel.timeString(session.startTime))
                    .font(IOSClaudeTypography.number(14, weight: .medium))
                    .foregroundStyle(IOSClaudePalette.ink)
                Text(session.endTime.map(LabForgeIOSViewModel.timeString) ?? "进行中")
                    .font(IOSClaudeTypography.number(12))
                    .foregroundStyle(session.isActive ? IOSClaudePalette.accentForeground : IOSClaudePalette.mutedSoft)
            }
            .frame(width: 52, alignment: .leading)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    IOSCategoryChip(category: session.category, compact: true)
                    if session.isManualEntry { IOSClaudeBadgePill(text: "补录", style: .outline) }
                    if session.isActive { IOSClaudeBadgePill(text: "专注中", style: .success) }
                }
                if !session.goal.isEmpty {
                    Text(session.goal)
                        .font(IOSClaudeTypography.bodySM)
                        .foregroundStyle(IOSClaudePalette.ink)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                let note = session.notes.trimmingCharacters(in: .whitespacesAndNewlines)
                if !note.isEmpty {
                    Text(note)
                        .font(IOSClaudeTypography.bodySM)
                        .foregroundStyle(IOSClaudePalette.muted)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            Spacer(minLength: 6)
            Text(DurationFormatter.humanReadable(session.duration(asOf: viewModel.now)))
                .font(IOSClaudeTypography.number(13, weight: .medium))
                .foregroundStyle(IOSClaudePalette.body)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}

// MARK: - Session editor sheet

/// Manual backfill / edit of a session with inline validation errors.
struct IOSSessionEditorSheet: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel
    @Environment(\.dismiss) private var dismiss
    let request: IOSSessionEditorRequest

    @State private var loaded = false
    @State private var start = Date()
    @State private var end = Date()
    @State private var category: SessionCategory = .default
    @State private var goal = ""
    @State private var note = ""
    @State private var closesRunningSession = false
    @State private var errorMessage: String?
    @State private var confirmDelete = false

    private var editingID: UUID? {
        if case .edit(let id, _) = request.mode { return id }
        return nil
    }

    private var session: LabSession? { editingID.flatMap { id in viewModel.data.sessions.first { $0.id == id } } }
    private var isRunning: Bool { session?.isActive ?? false }
    private var showsEnd: Bool { !isRunning || closesRunningSession }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: IOSClaudeSpacing.lg) {
                    if isRunning {
                        IOSNoticeBanner(systemImage: "timer", title: "这段专注仍在计时",
                                        detail: "可以只改开始时间和内容；打开下方开关即可按指定时刻收工。")
                    }
                    VStack(alignment: .leading, spacing: 14) {
                        DatePicker("开始", selection: $start, in: ...Date(), displayedComponents: [.date, .hourAndMinute])
                        if isRunning {
                            IOSClaudeDivider(color: IOSClaudePalette.hairlineSoft)
                            IOSClaudeToggleRow(title: "同时收工", subtitle: "按下方结束时间结束这段计时", isOn: $closesRunningSession)
                        }
                        if showsEnd {
                            DatePicker("结束", selection: $end, in: start...max(start, Date()), displayedComponents: [.date, .hourAndMinute])
                            HStack {
                                Text("时长").font(IOSClaudeTypography.caption).foregroundStyle(IOSClaudePalette.muted)
                                Spacer()
                                Text(end > start ? DurationFormatter.humanReadable(end.timeIntervalSince(start)) : "—")
                                    .font(IOSClaudeTypography.number(14, weight: .medium))
                                    .foregroundStyle(IOSClaudePalette.ink)
                            }
                        }
                    }
                    .font(IOSClaudeTypography.bodyMD)
                    .foregroundStyle(IOSClaudePalette.ink)
                    .claudeCard(.canvas)

                    VStack(alignment: .leading, spacing: 8) {
                        IOSFieldCaption(text: "分类")
                        IOSCategoryStrip(selection: $category)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        IOSFieldCaption(text: "目标")
                        TextField("这段时间在推进什么", text: $goal, axis: .vertical)
                            .lineLimit(1...3)
                            .claudeInput()
                        IOSFieldCaption(text: "日志 / 备注").padding(.top, 6)
                        TextField("进展、卡点或灵感（可选）", text: $note, axis: .vertical)
                            .lineLimit(3...8)
                            .claudeInput()
                    }

                    if let errorMessage { IOSInlineError(message: errorMessage) }

                    if editingID != nil {
                        Button(role: .destructive) {
                            confirmDelete = true
                        } label: {
                            Label("删除这条记录", systemImage: "trash")
                                .foregroundStyle(IOSClaudePalette.error)
                        }
                        .buttonStyle(IOSClaudeSecondaryButtonStyle(fullWidth: true))
                    }
                }
                .padding(IOSClaudeSpacing.page)
            }
            .scrollDismissesKeyboard(.interactively)
            .claudePageBackground()
            .navigationTitle(editingID == nil ? "补录专注" : "编辑记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存", action: save) }
            }
            .claudeNavigationChrome()
            .confirmationDialog("删除这条记录？", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("删除", role: .destructive) {
                    if let id = editingID { viewModel.deleteSession(id: id) }
                    dismiss()
                }
            } message: {
                Text("删除后无法恢复。")
            }
        }
        .claudeSheetChrome()
        .onAppear(perform: load)
        .onChange(of: start) { _, new in
            if end <= new { end = min(new.addingTimeInterval(3600), max(new, Date())) }
        }
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        let now = Date()
        switch request.mode {
        case .add(let day):
            let calendar = viewModel.calendar
            let isToday = calendar.isDate(day, inSameDayAs: now)
            let proposed = isToday ? now.addingTimeInterval(-3600)
                : (calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day) ?? day)
            start = min(proposed, now.addingTimeInterval(-60))
            end = min(start.addingTimeInterval(3600), now)
            category = viewModel.activeCategory
            goal = viewModel.data.dailyGoals[CalendarDayHelper.dateKey(for: day, calendar: calendar)] ?? ""
        case .edit(_, let suggestedEnd):
            guard let session else {
                errorMessage = IOSSessionEditError.notFound.localizedDescription
                return
            }
            start = session.startTime
            end = suggestedEnd ?? session.endTime ?? now
            category = session.category
            goal = session.goal
            note = session.notes
            closesRunningSession = session.isActive && suggestedEnd != nil
        }
    }

    private func save() {
        errorMessage = nil
        do {
            switch request.mode {
            case .add:
                try viewModel.addManualSession(startTime: start, endTime: end, category: category, note: note, goal: goal)
            case .edit(let id, _):
                if isRunning && closesRunningSession {
                    try viewModel.closeAndUpdateSession(id: id, startTime: start, endTime: end, category: category,
                                                        note: note, goal: goal)
                } else {
                    try viewModel.updateSession(id: id, startTime: start, endTime: isRunning ? nil : end,
                                                category: category, note: note, goal: goal)
                }
            }
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
