import LabForgeCore
import SwiftUI

// MARK: - Evening shutdown ritual

/// Calm evening shutdown: today's summary, win / reflection, tomorrow's first small step, carry-over.
struct IOSShutdownRitualSheet: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel

    @State private var loaded = false
    @State private var win = ""
    @State private var note = ""
    @State private var tomorrowFirstStep = ""
    @State private var carryOver = true
    @State private var endRunningSession = true

    var body: some View {
        let core = viewModel.dailyFocusTasks
        let unfinished = viewModel.unfinishedDailyFocusTasks
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: IOSClaudeSpacing.lg) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Shutdown · \(viewModel.shutdownTimeLabel)").claudeEyebrow(IOSClaudePalette.accentForeground)
                        Text("今天辛苦了，正式下班吧")
                            .claudeDisplay(30)
                            .foregroundStyle(IOSClaudePalette.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("花两分钟把今天收个尾，天大的事明天再说。")
                            .font(IOSClaudeTypography.bodySM)
                            .foregroundStyle(IOSClaudePalette.muted)
                    }

                    summaryCard(core: core)

                    let intention = viewModel.todayMorningIntention.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !intention.isEmpty {
                        IOSNoticeBanner(systemImage: "sunrise", title: "今早的意图", detail: intention)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        IOSFieldCaption(text: "今天的一个小胜利")
                        TextField("哪怕很小：跑通了一个 Western、读完一篇文献…", text: $win, axis: .vertical)
                            .lineLimit(1...4)
                            .claudeInput()
                        IOSFieldCaption(text: "复盘与感受（可选）").padding(.top, 6)
                        TextField("卡在哪里？明天想换个什么方法？", text: $note, axis: .vertical)
                            .lineLimit(2...6)
                            .claudeInput()
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("明天醒来第一件小事")
                            .claudeDisplay(20, tracking: -0.3)
                            .foregroundStyle(IOSClaudePalette.ink)
                        Text("写得越具体越好，明早打开 LabForge 会第一时间提醒你。")
                            .font(IOSClaudeTypography.bodySM)
                            .foregroundStyle(IOSClaudePalette.muted)
                        TextField("例如：把昨天的 qPCR 数据导进 Prism", text: $tomorrowFirstStep, axis: .vertical)
                            .lineLimit(1...3)
                            .claudeInput()
                    }
                    .claudeCard(.card)

                    if !unfinished.isEmpty || viewModel.isActive {
                        VStack(alignment: .leading, spacing: 14) {
                            if !unfinished.isEmpty {
                                IOSClaudeToggleRow(title: "把 \(unfinished.count) 件未完正事顺延到明天",
                                                   subtitle: unfinished.map(\.trimmedTitle).joined(separator: "、"),
                                                   isOn: $carryOver)
                            }
                            if viewModel.isActive {
                                if !unfinished.isEmpty { IOSClaudeDivider(color: IOSClaudePalette.hairlineSoft) }
                                IOSClaudeToggleRow(title: "结束正在进行的专注",
                                                   subtitle: "已计时 \(DurationFormatter.humanReadable(viewModel.activeElapsedSeconds))",
                                                   isOn: $endRunningSession)
                            }
                        }
                        .claudeCard(.canvas)
                    }

                    VStack(spacing: 10) {
                        Button {
                            viewModel.saveShutdownReflection(win: win, note: note, tomorrowFirstStep: tomorrowFirstStep,
                                                             carryOverTasks: carryOver && !unfinished.isEmpty,
                                                             endRunningSession: endRunningSession)
                        } label: {
                            Label("完成今日收工", systemImage: "moon.stars")
                        }
                        .buttonStyle(IOSClaudePrimaryButtonStyle(height: 52))
                        Button("今天先跳过") { viewModel.skipShutdownForToday() }
                            .buttonStyle(IOSClaudeTextButtonStyle(color: IOSClaudePalette.muted))
                    }
                }
                .padding(IOSClaudeSpacing.page)
            }
            .scrollDismissesKeyboard(.interactively)
            .claudePageBackground()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("稍后") { viewModel.isShutdownSheetPresented = false }
                }
            }
            .claudeNavigationChrome()
        }
        .claudeSheetChrome()
        .onAppear(perform: load)
    }

    private func summaryCard(core: [TaskItem]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("今日专注").font(IOSClaudeTypography.caption).foregroundStyle(IOSClaudePalette.muted)
                    Text(DurationFormatter.humanReadable(viewModel.todayTotalSeconds))
                        .font(IOSClaudeTypography.statValue)
                        .foregroundStyle(IOSClaudePalette.ink)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text("专注段数").font(IOSClaudeTypography.caption).foregroundStyle(IOSClaudePalette.muted)
                    Text("\(viewModel.todaySessions.count)")
                        .font(IOSClaudeTypography.statValue)
                        .foregroundStyle(IOSClaudePalette.ink)
                }
            }
            IOSPeakHoursBlocksBar(fractions: viewModel.peakBlockFractions)
            if !core.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("今日正事 · \(core.filter(\.isCompleted).count)/\(core.count)").claudeEyebrow()
                    ForEach(core) { task in
                        HStack(spacing: 10) {
                            IOSClaudeCheckCircle(isOn: task.isCompleted, size: 18)
                            Text(task.trimmedTitle)
                                .font(IOSClaudeTypography.bodySM)
                                .foregroundStyle(task.isCompleted ? IOSClaudePalette.muted : IOSClaudePalette.ink)
                        }
                    }
                }
            }
        }
        .claudeCard(.soft)
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        note = viewModel.todayEveningReview
        tomorrowFirstStep = viewModel.todayTomorrowFirstStep
        carryOver = !viewModel.unfinishedDailyFocusTasks.isEmpty
        endRunningSession = viewModel.isActive
    }
}

// MARK: - Report card

/// Live preview of the editorial report card + native share of the @2x PNG.
struct IOSReportCardSheet: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel
    @Environment(\.dismiss) private var dismiss
    @State private var variant: IOSReportCardVariant = .light
    @State private var rendered: IOSReportCardExporter.RenderedReport?
    @State private var loaded = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: IOSClaudeSpacing.lg) {
                    Picker("风格", selection: $variant) {
                        Text("Claude 暖浅色").tag(IOSReportCardVariant.light)
                        Text("暖炭黑").tag(IOSReportCardVariant.dark)
                    }
                    .pickerStyle(.segmented)

                    preview

                    if let rendered {
                        ShareLink(item: rendered.png,
                                  preview: SharePreview("LabForge 科研战报", image: Image(uiImage: rendered.preview))) {
                            Label("分享 / 保存到相册", systemImage: "square.and.arrow.up")
                        }
                        .buttonStyle(IOSClaudePrimaryButtonStyle(height: 52))
                    } else {
                        Button {
                            render()
                        } label: {
                            Label("重新生成图片", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(IOSClaudeSecondaryButtonStyle(fullWidth: true))
                    }
                    Text("1080 × 1440 PNG · 可直接存入相册、发到微信或隔空投送。")
                        .font(IOSClaudeTypography.bodySM)
                        .foregroundStyle(IOSClaudePalette.muted)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                .padding(IOSClaudeSpacing.page)
            }
            .claudePageBackground()
            .navigationTitle("今日科研战报")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .claudeNavigationChrome()
        }
        .claudeSheetChrome()
        .onAppear {
            guard !loaded else { return }
            loaded = true
            variant = viewModel.appearanceMode == .dark ? .dark : .light
            render()
        }
        .onChange(of: variant) { _, _ in render() }
    }

    private var preview: some View {
        let size = IOSReportCardContent.size
        return GeometryReader { geo in
            let scale = min(geo.size.width / size.width, geo.size.height / size.height)
            IOSReportCardContent(snapshot: viewModel.reportCardSnapshot(), variant: variant)
                .environment(\.colorScheme, variant == .dark ? .dark : .light)
                .frame(width: size.width, height: size.height)
                .scaleEffect(scale)
                .frame(width: geo.size.width, height: geo.size.height)
        }
        .aspectRatio(size.width / size.height, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: IOSClaudeRadius.lg, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: IOSClaudeRadius.lg, style: .continuous)
            .strokeBorder(IOSClaudePalette.hairline, lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("战报预览")
    }

    private func render() {
        rendered = viewModel.renderReportCard(variant: variant)
    }
}

// MARK: - Quick spark capture

/// Compact sheet to park a distracting thought during focus and get straight back.
struct IOSQuickSparkSheet: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: IOSClaudeSpacing.md) {
            VStack(alignment: .leading, spacing: 6) {
                Text("闪念便条").claudeEyebrow(IOSClaudePalette.accentForeground)
                Text("先记下来，马上回去")
                    .claudeDisplay(24)
                    .foregroundStyle(IOSClaudePalette.ink)
                Text(contextLine)
                    .font(IOSClaudeTypography.bodySM)
                    .foregroundStyle(IOSClaudePalette.muted)
                    .lineLimit(2)
            }
            TextField("刚冒出来的念头、待办或灵感…", text: $text, axis: .vertical)
                .lineLimit(2...5)
                .focused($focused)
                .submitLabel(.done)
                .claudeInput()
            HStack(spacing: 10) {
                Button("取消") { dismiss() }
                    .buttonStyle(IOSClaudeSecondaryButtonStyle(fullWidth: true, height: 48))
                Button {
                    if viewModel.addSparkNote(text) { dismiss() }
                } label: {
                    Label("存入闪念箱", systemImage: "tray.and.arrow.down")
                }
                .buttonStyle(IOSClaudePrimaryButtonStyle())
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, IOSClaudeSpacing.page)
        .padding(.top, IOSClaudeSpacing.lg)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(IOSClaudePalette.canvas.ignoresSafeArea())
        .presentationDetents([.medium])
        .claudeSheetChrome()
        .onAppear { focused = true }
    }

    private var contextLine: String {
        if let step = viewModel.activeFocusSubstep { return "正在推进「\(step.title)」· 收工后再去闪念箱处理。" }
        if let task = viewModel.activeFocusTask { return "正在专注「\(task.trimmedTitle)」· 收工后再去闪念箱处理。" }
        let pending = viewModel.unresolvedSparkNotes.count
        return pending > 0 ? "闪念箱里还有 \(pending) 条待处理。" : "存进闪念箱，在「计划 → 闪念箱」统一处理。"
    }
}
