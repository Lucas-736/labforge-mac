import LabForgeCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 「设置」: DESIGN.md cards on the warm canvas (no default grouped-list chrome).
struct IOSSettingsView: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: IOSClaudeSpacing.lg) {
                    IOSClaudePageHeader(eyebrow: "Settings · 设置", title: "让 LabForge 贴合你的节奏")
                    IOSSettingsSyncCard()
                    IOSSettingsProfileCard()
                    IOSSettingsAppearanceCard()
                    IOSSettingsFocusCard()
                    IOSSettingsRemindersCard()
                    IOSSettingsCalendarCard()
                    IOSSettingsBackupCard()
                    IOSSettingsAboutCard()
                }
                .padding(.horizontal, IOSClaudeSpacing.page)
                .padding(.top, IOSClaudeSpacing.xs)
                .padding(.bottom, IOSClaudeSpacing.xxl)
            }
            .scrollDismissesKeyboard(.interactively)
            .claudePageBackground()
            .navigationBarTitleDisplayMode(.inline)
            .claudeNavigationChrome()
        }
    }
}

// MARK: - iCloud Drive sync

private struct IOSSettingsSyncCard: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel
    @State private var showingFolderPicker = false
    @State private var confirmDisconnect = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "laptopcomputer.and.iphone")
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(IOSClaudePalette.accentForeground)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(IOSClaudePalette.canvas))
                    .overlay(Circle().strokeBorder(IOSClaudePalette.hairline, lineWidth: 1))
                VStack(alignment: .leading, spacing: 4) {
                    Text("iCloud Drive 双端同步")
                        .claudeDisplay(22, tracking: -0.3)
                        .foregroundStyle(IOSClaudePalette.ink)
                    Text("与 Mac 版共用一个 iCloud 云盘文件夹，打卡、任务与设置自动双向合并。零服务器、零费用。")
                        .font(IOSClaudeTypography.bodySM)
                        .foregroundStyle(IOSClaudePalette.body)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack(spacing: 8) {
                IOSClaudeBadgePill(text: statusBadge.text, systemImage: statusBadge.symbol, style: statusBadge.style)
                if viewModel.isSyncEnabled && !viewModel.syncFolderName.isEmpty {
                    Label(viewModel.syncFolderName, systemImage: "folder")
                        .font(IOSClaudeTypography.caption)
                        .foregroundStyle(IOSClaudePalette.muted)
                        .lineLimit(1)
                }
            }
            Text(viewModel.syncStatusText)
                .font(IOSClaudeTypography.bodySM)
                .foregroundStyle(IOSClaudePalette.muted)
                .fixedSize(horizontal: false, vertical: true)

            if viewModel.isSyncEnabled { configured } else { unconfigured }
        }
        .claudeCard(.card, padding: 22, radius: IOSClaudeRadius.xl)
        .fileImporter(isPresented: $showingFolderPicker, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url): viewModel.configureSyncFolder(from: url)
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled {
                    viewModel.show("无法打开文件夹：\(error.localizedDescription)", .error)
                }
            }
        }
        .confirmationDialog("断开同步？", isPresented: $confirmDisconnect, titleVisibility: .visible) {
            Button("断开同步", role: .destructive) { viewModel.disconnectSyncFolder() }
        } message: {
            Text("本机数据与 iCloud 文件夹中的文件都会保留，之后可随时重新连接。")
        }
    }

    private var unconfigured: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                step(1, "先在 Mac 版「设置 → iCloud Drive 双端同步」一键开启（自动创建 iCloud 云盘/LabForge）")
                step(2, "点击下方按钮")
                step(3, "在系统「文件」中选择 iCloud 云盘里的 LabForge 文件夹并点「打开」")
            }
            Button {
                showingFolderPicker = true
            } label: {
                Label("选择 iCloud 云盘同步文件夹", systemImage: "folder.badge.plus")
            }
            .buttonStyle(IOSClaudePrimaryButtonStyle())
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(number)")
                .font(IOSClaudeTypography.number(12, weight: .medium))
                .foregroundStyle(IOSClaudePalette.onPrimary)
                .frame(width: 22, height: 22)
                .background(Circle().fill(IOSClaudePalette.primary))
            Text(text)
                .font(IOSClaudeTypography.bodySM)
                .foregroundStyle(IOSClaudePalette.body)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var configured: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let error = viewModel.syncLastError {
                IOSInlineError(message: error)
            }
            if viewModel.syncSkippedCorruptFiles > 0 {
                Text("有 \(viewModel.syncSkippedCorruptFiles) 份设备文件无法读取，已跳过。")
                    .font(IOSClaudeTypography.bodySM)
                    .foregroundStyle(IOSClaudePalette.accentForeground)
            }
            Button {
                viewModel.syncNow()
            } label: {
                Label(viewModel.isSyncing ? "正在同步…" : "立即同步", systemImage: "arrow.triangle.2.circlepath")
            }
            .buttonStyle(IOSClaudePrimaryButtonStyle())
            .disabled(viewModel.isSyncing)
            HStack(spacing: 8) {
                Button("更换文件夹") { showingFolderPicker = true }
                    .buttonStyle(IOSClaudeSecondaryButtonStyle(fullWidth: true, height: 42))
                Button("断开同步") { confirmDisconnect = true }
                    .buttonStyle(IOSClaudeSecondaryButtonStyle(fullWidth: true, height: 42))
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("已连接的设备").claudeEyebrow()
                peerRow(symbol: "iphone", name: viewModel.localDeviceName.isEmpty ? "本机" : viewModel.localDeviceName,
                        detail: viewModel.lastSyncedAt.map { "本机 · 上次同步 \(Self.relative($0))" } ?? "本机")
                if viewModel.syncPeers.isEmpty {
                    Text("尚未检测到其他设备。请确认 Mac 版已开启同步，并选择了同一个文件夹。")
                        .font(IOSClaudeTypography.bodySM)
                        .foregroundStyle(IOSClaudePalette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(viewModel.syncPeers) { peer in
                    peerRow(symbol: Self.symbol(for: peer.device.platform), name: peer.device.deviceName,
                            detail: "上次更新 \(Self.relative(peer.lastExportedAt))")
                }
            }
            .claudeCard(.canvas, padding: 14)
        }
    }

    private func peerRow(symbol: String, name: String, detail: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .regular))
                .foregroundStyle(IOSClaudePalette.body)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(IOSClaudeTypography.titleSM).foregroundStyle(IOSClaudePalette.ink).lineLimit(1)
                Text(detail).font(IOSClaudeTypography.bodySM).foregroundStyle(IOSClaudePalette.muted).lineLimit(1)
            }
        }
    }

    private var statusBadge: (text: String, symbol: String, style: IOSClaudeBadgePill.Style) {
        switch viewModel.syncStatus {
        case .disabled: return ("未开启", "icloud.slash", .outline)
        case .idle: return ("已连接", "icloud", .neutral)
        case .syncing: return ("同步中", "arrow.triangle.2.circlepath", .amber)
        case .downloading: return ("下载中", "icloud.and.arrow.down", .amber)
        case .synced: return ("已同步", "checkmark.icloud", .success)
        case .error: return ("出错", "exclamationmark.icloud", .error)
        }
    }

    static func symbol(for platform: SyncPlatform) -> String {
        switch platform {
        case .macOS: return "laptopcomputer"
        case .iOS: return "iphone"
        case .other: return "desktopcomputer"
        }
    }

    static func relative(_ date: Date) -> String {
        date.formatted(Date.RelativeFormatStyle(presentation: .named, locale: Locale(identifier: "zh_CN")))
    }
}

// MARK: - Researcher profile

private struct IOSSettingsProfileCard: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel

    var body: some View {
        @Bindable var vm = viewModel
        VStack(alignment: .leading, spacing: 14) {
            IOSClaudeCardHeader(title: "研究者档案", subtitle: "会出现在问候语和科研战报海报上。", systemImage: "person.text.rectangle")
            field("称呼", placeholder: LabForgeIOSViewModel.defaultResearcherPlaceholder, text: $vm.researcherName)
            field("实验室 / 课题组", placeholder: "例如：张元课题组", text: $vm.labName)
            field("研究方向", placeholder: "例如：肿瘤免疫 · LNP 递送", text: $vm.researchFocus)
        }
        .claudeCard(.canvas)
    }

    private func field(_ title: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            IOSFieldCaption(text: title)
            TextField(placeholder, text: text)
                .textInputAutocapitalization(.never)
                .claudeInput()
        }
    }
}

extension LabForgeIOSViewModel {
    static var defaultResearcherPlaceholder: String { LabSettings.defaultResearcherName }
}

// MARK: - Appearance

private struct IOSSettingsAppearanceCard: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            IOSClaudeCardHeader(title: "外观", subtitle: "暖奶油纸或暖炭黑，一键切换。", systemImage: "paintpalette")
            HStack(spacing: 10) {
                ForEach(AppearanceMode.allCases) { mode in
                    Button {
                        viewModel.setAppearance(mode)
                    } label: {
                        tile(mode)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(viewModel.appearanceMode == mode ? .isSelected : [])
                }
            }
        }
        .claudeCard(.canvas)
    }

    private func tile(_ mode: AppearanceMode) -> some View {
        let selected = viewModel.appearanceMode == mode
        return VStack(spacing: 8) {
            Group {
                switch mode {
                case .light: preview(.light)
                case .dark: preview(.dark)
                case .system:
                    HStack(spacing: 0) {
                        preview(.light)
                        preview(.dark)
                    }
                }
            }
            .frame(height: 74)
            .clipShape(RoundedRectangle(cornerRadius: IOSClaudeRadius.md, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: IOSClaudeRadius.md, style: .continuous)
                .strokeBorder(selected ? IOSClaudePalette.primary : IOSClaudePalette.hairline, lineWidth: selected ? 2 : 1))
            Text(mode.displayName)
                .font(IOSClaudeTypography.caption)
                .foregroundStyle(selected ? IOSClaudePalette.ink : IOSClaudePalette.muted)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
    }

    private func preview(_ p: IOSFixedPalette) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Capsule().fill(p.ink.opacity(0.85)).frame(width: 30, height: 4)
            RoundedRectangle(cornerRadius: 3).fill(p.surfaceCard).frame(height: 18)
                .overlay(alignment: .leading) {
                    Circle().fill(p.primary).frame(width: 7, height: 7).padding(.leading, 5)
                }
            Capsule().fill(p.muted.opacity(0.6)).frame(width: 22, height: 3)
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(p.canvas)
    }
}

// MARK: - Focus targets & guards

private struct IOSSettingsFocusCard: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel

    var body: some View {
        @Bindable var vm = viewModel
        VStack(alignment: .leading, spacing: 14) {
            IOSClaudeCardHeader(title: "专注目标与防呆", systemImage: "scope")
            Stepper(value: $vm.dailyTargetHours, in: LabSettings.dailyTargetRange, step: 0.5) {
                IOSRowLabel(title: String(format: "每日目标 %.1f 小时", viewModel.dailyTargetHours),
                            subtitle: "默认「巅峰 4 小时」，热力图满格即达成。")
            }
            divider
            Stepper(value: $vm.weeklyTargetHours, in: LabSettings.weeklyTargetRange, step: 1) {
                IOSRowLabel(title: String(format: "每周目标 %.0f 小时", viewModel.weeklyTargetHours))
            }
            divider
            Stepper(value: $vm.weeklyFocusDaysTarget, in: LabSettings.weeklyFocusDaysRange) {
                IOSRowLabel(title: "每周专注 \(viewModel.weeklyFocusDaysTarget) 天", subtitle: "给自己留出完整的休息日。")
            }
            divider
            VStack(alignment: .leading, spacing: 8) {
                IOSRowLabel(title: "默认专注模式", subtitle: "「今日」一键开始时使用。")
                IOSFocusModeStrip(selection: $vm.defaultFocusModeSetting)
            }
            divider
            IOSClaudeToggleRow(title: "单任务「四堵墙」", subtitle: "专注时只显示眼前这一件事。",
                               isOn: $vm.singleTaskWallModeEnabled)
            divider
            IOSClaudeToggleRow(title: "温和起床提示", subtitle: "当天还没开始时，提醒你先做一件小事。",
                               isOn: $vm.gentleWakePromptEnabled)
            divider
            IOSClaudeToggleRow(title: "自动收工防呆", subtitle: "忘记结束时（倒计时到点后久未回来、跨午夜或超时），按离开时刻自动收工。",
                               isOn: $vm.autoStopUnattendedEnabled)
            divider
            Stepper(value: $vm.maxSessionHours, in: LabSettings.maxSessionHoursRange) {
                IOSRowLabel(title: viewModel.maxSessionHours == 0 ? "单段上限：不限制" : "单段上限 \(viewModel.maxSessionHours) 小时",
                            subtitle: "连续计时超过上限时提醒确认。")
            }
        }
        .font(IOSClaudeTypography.bodyMD)
        .claudeCard(.canvas)
    }

    private var divider: some View { IOSClaudeDivider(color: IOSClaudePalette.hairlineSoft) }
}

// MARK: - Reminders & feedback

private struct IOSSettingsRemindersCard: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel
    @Environment(\.openURL) private var openURL

    var body: some View {
        @Bindable var vm = viewModel
        VStack(alignment: .leading, spacing: 14) {
            IOSClaudeCardHeader(title: "提醒与反馈", systemImage: "bell")
            IOSClaudeToggleRow(title: "每日打卡提醒",
                               isOn: Binding(get: { viewModel.reminderEnabled }, set: { viewModel.setReminderEnabled($0) }))
            if viewModel.reminderEnabled {
                DatePicker("提醒时间", selection: $vm.reminderTime, displayedComponents: .hourAndMinute)
                    .font(IOSClaudeTypography.bodyMD)
                    .foregroundStyle(IOSClaudePalette.ink)
            }
            Text(viewModel.notificationStatusText)
                .font(IOSClaudeTypography.bodySM)
                .foregroundStyle(IOSClaudePalette.muted)
                .fixedSize(horizontal: false, vertical: true)
            switch viewModel.notificationStatus {
            case .notDetermined:
                Button("允许通知（倒计时到点锁屏提醒）") { viewModel.requestNotificationPermission() }
                    .buttonStyle(IOSClaudeSecondaryButtonStyle(compact: true))
            case .denied:
                Button("前往系统设置开启通知") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .buttonStyle(IOSClaudeSecondaryButtonStyle(compact: true))
            default:
                EmptyView()
            }
            divider
            IOSClaudeToggleRow(title: "晚间收工仪式", subtitle: "到点温和提醒你记下小胜利和明天的第一件小事。",
                               isOn: Binding(get: { viewModel.shutdownEnabled }, set: { viewModel.setShutdownEnabled($0) }))
            if viewModel.shutdownEnabled {
                DatePicker("收工时间", selection: $vm.shutdownTime, displayedComponents: .hourAndMinute)
                    .font(IOSClaudeTypography.bodyMD)
                    .foregroundStyle(IOSClaudePalette.ink)
            }
            divider
            IOSClaudeToggleRow(title: "触感反馈",
                               isOn: Binding(get: { viewModel.hapticsEnabled }, set: { viewModel.setHapticsEnabled($0) }))
            IOSClaudeToggleRow(title: "提示音", subtitle: "开始、到点与收工时的轻柔提示音。", isOn: $vm.soundEnabled)
        }
        .claudeCard(.canvas)
    }

    private var divider: some View { IOSClaudeDivider(color: IOSClaudePalette.hairlineSoft) }
}

// MARK: - Apple Calendar & ICS

private struct IOSSettingsCalendarCard: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel
    @Environment(\.openURL) private var openURL
    @State private var showingAddICS = false
    @State private var pendingRemoval: CalendarSubscription?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            IOSClaudeCardHeader(title: "Apple 日历与 ICS 课表订阅",
                                subtitle: "固定日程只读进来计算专注空档，不会变成待办。", systemImage: "calendar")
            IOSClaudeToggleRow(title: "读取 Apple 日历",
                               isOn: Binding(get: { viewModel.calendarIntegrationEnabled },
                                             set: { viewModel.setCalendarIntegrationEnabled($0) }))
            Text(viewModel.calendarStatusText)
                .font(IOSClaudeTypography.bodySM)
                .foregroundStyle(IOSClaudePalette.muted)
                .fixedSize(horizontal: false, vertical: true)
            if viewModel.calendarIntegrationEnabled { calendarAccess }

            IOSClaudeDivider(color: IOSClaudePalette.hairlineSoft)
            HStack {
                Text("ICS 课表订阅").font(IOSClaudeTypography.titleSM).foregroundStyle(IOSClaudePalette.ink)
                Spacer()
                if !viewModel.enabledICSSubscriptions.isEmpty {
                    Button("全部同步") { viewModel.syncAllICSSubscriptions(userInitiated: true) }
                        .buttonStyle(IOSClaudeTextButtonStyle())
                        .disabled(viewModel.isAnyICSSubscriptionSyncing)
                }
            }
            if viewModel.icsSubscriptions.isEmpty {
                Text("粘贴教务系统或课程表 App 导出的 .ics / webcal 订阅链接，课表会自动出现在「计划 → 日程课表」。")
                    .font(IOSClaudeTypography.bodySM)
                    .foregroundStyle(IOSClaudePalette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(viewModel.icsSubscriptions) { sub in
                IOSICSSubscriptionRow(subscription: sub) { pendingRemoval = sub }
            }
            Button {
                showingAddICS = true
            } label: {
                Label("添加订阅链接", systemImage: "link.badge.plus")
            }
            .buttonStyle(IOSClaudeSecondaryButtonStyle(fullWidth: true))
            .disabled(viewModel.icsSubscriptions.count >= CalendarSubscription.maxSubscriptions)
        }
        .claudeCard(.canvas)
        .sheet(isPresented: $showingAddICS) {
            IOSAddICSSubscriptionSheet().environment(viewModel)
        }
        .confirmationDialog("移除这个课表订阅？", isPresented: removalBinding, titleVisibility: .visible,
                            presenting: pendingRemoval) { sub in
            Button("移除", role: .destructive) { viewModel.removeICSSubscription(id: sub.id) }
        } message: { sub in
            Text("「\(viewModel.icsDisplayName(for: sub))」的日程会从 LabForge 中消失，原日历不受影响。")
        }
    }

    private var removalBinding: Binding<Bool> {
        Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } })
    }

    @ViewBuilder
    private var calendarAccess: some View {
        switch viewModel.calendarAccessStatus {
        case .authorized:
            calendarList
        case .denied, .writeOnly, .restricted:
            Button("前往系统设置授权日历") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
            .buttonStyle(IOSClaudeSecondaryButtonStyle(compact: true))
        case .notDetermined, .error:
            Button("请求日历权限") { viewModel.requestCalendarAccess() }
                .buttonStyle(IOSClaudeSecondaryButtonStyle(compact: true))
        }
    }

    private var calendarList: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("读取哪些日历（都不选 = 全部）").claudeEyebrow()
            ForEach(viewModel.systemCalendars) { cal in
                Button {
                    viewModel.toggleSelectedCalendar(id: cal.id)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: viewModel.isCalendarSelected(id: cal.id) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(viewModel.isCalendarSelected(id: cal.id) ? IOSClaudePalette.primary : IOSClaudePalette.mutedSoft)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(cal.title).font(IOSClaudeTypography.bodyMD).foregroundStyle(IOSClaudePalette.ink)
                            Text(cal.sourceTitle + (cal.isSubscribed ? " · 订阅" : "") + (cal.allowsContentModifications ? "" : " · 只读"))
                                .font(IOSClaudeTypography.bodySM)
                                .foregroundStyle(IOSClaudePalette.muted)
                        }
                        Spacer()
                    }
                    .frame(minHeight: 40)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if !viewModel.writableSystemCalendars.isEmpty {
                HStack {
                    IOSRowLabel(title: "新日程默认写入")
                    Spacer()
                    Picker("新日程默认写入", selection: defaultCalendarBinding) {
                        Text("系统默认").tag("")
                        ForEach(viewModel.writableSystemCalendars) { cal in
                            Text(cal.title).tag(cal.id)
                        }
                    }
                    .pickerStyle(.menu)
                }
            }
        }
        .claudeCard(.soft, padding: 14)
    }

    private var defaultCalendarBinding: Binding<String> {
        Binding(get: { viewModel.defaultWriteCalendarID }, set: { viewModel.defaultWriteCalendarID = $0 })
    }
}

private struct IOSICSSubscriptionRow: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel
    let subscription: CalendarSubscription
    let onRemove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(get: { subscription.isEnabled },
                                 set: { viewModel.setICSSubscriptionEnabled(id: subscription.id, enabled: $0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(viewModel.icsDisplayName(for: subscription))
                        .font(IOSClaudeTypography.titleSM)
                        .foregroundStyle(IOSClaudePalette.ink)
                    Text(subscription.url?.host() ?? subscription.urlString)
                        .font(IOSClaudeTypography.bodySM)
                        .foregroundStyle(IOSClaudePalette.mutedSoft)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .tint(IOSClaudePalette.primary)
            HStack(spacing: 8) {
                status
                Spacer(minLength: 4)
                Button {
                    viewModel.syncICSSubscription(id: subscription.id, userInitiated: true)
                } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 32, height: 32)
                }
                .buttonStyle(IOSClaudeTextButtonStyle())
                .disabled(!subscription.isEnabled || viewModel.icsSyncState(for: subscription.id) == .syncing)
                .accessibilityLabel("立即同步")
                Button(action: onRemove) {
                    Image(systemName: "trash").frame(width: 32, height: 32)
                }
                .buttonStyle(IOSClaudeTextButtonStyle(color: IOSClaudePalette.error))
                .accessibilityLabel("移除订阅")
            }
        }
        .claudeCard(.soft, padding: 14)
    }

    @ViewBuilder
    private var status: some View {
        switch viewModel.icsSyncState(for: subscription.id) {
        case .idle:
            statusText(subscription.isEnabled ? "等待同步" : "已停用", color: IOSClaudePalette.muted)
        case .syncing:
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                statusText("同步中…", color: IOSClaudePalette.muted)
            }
        case let .synced(date, count, cached):
            statusText("\(LabForgeIOSViewModel.timeString(date)) 已同步 · \(count) 场" + (cached ? "" : " · 离线缓存未写入"),
                       color: IOSClaudePalette.muted)
        case .failed(let message):
            statusText("同步失败：\(message)", color: IOSClaudePalette.error)
        }
    }

    private func statusText(_ text: String, color: Color) -> some View {
        Text(text)
            .font(IOSClaudeTypography.bodySM)
            .foregroundStyle(color)
            .lineLimit(2)
    }
}

private struct IOSAddICSSubscriptionSheet: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel
    @Environment(\.dismiss) private var dismiss
    @State private var url = ""
    @State private var name = ""
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: IOSClaudeSpacing.md) {
                VStack(alignment: .leading, spacing: 6) {
                    IOSFieldCaption(text: "订阅链接")
                    TextField("https:// 或 webcal:// 开头的 .ics 链接", text: $url, axis: .vertical)
                        .lineLimit(1...3)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .claudeInput()
                    IOSFieldCaption(text: "名称（可选）").padding(.top, 6)
                    TextField("例如：研一课表", text: $name)
                        .claudeInput()
                }
                if let errorMessage { IOSInlineError(message: errorMessage) }
                Button("添加并同步") {
                    if let error = viewModel.addICSSubscription(url: url, name: name) {
                        errorMessage = error
                    } else {
                        dismiss()
                    }
                }
                .buttonStyle(IOSClaudePrimaryButtonStyle())
                .disabled(url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Spacer(minLength: 0)
            }
            .padding(IOSClaudeSpacing.page)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(IOSClaudePalette.canvas.ignoresSafeArea())
            .navigationTitle("添加课表订阅")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("粘贴") {
                        if let text = UIPasteboard.general.string { url = text }
                    }
                }
            }
            .claudeNavigationChrome()
        }
        .presentationDetents([.medium, .large])
        .claudeSheetChrome()
    }
}

// MARK: - Backup & export

private struct IOSSettingsBackupCard: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel
    @State private var jsonDocument: IOSJSONBackupDocument?
    @State private var showingJSONExporter = false
    @State private var csvDocument: IOSCSVDocument?
    @State private var showingCSVExporter = false
    @State private var showingImporter = false
    @State private var pendingImport: PendingImport?

    private struct PendingImport: Identifiable {
        let id = UUID()
        let url: URL
        let summary: String
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            IOSClaudeCardHeader(title: "数据备份与导出",
                                subtitle: "默认保存在本机；开启双端同步后，会在你选定的 iCloud 云盘文件夹写入共享副本。随时可导出完整备份或表格。",
                                systemImage: "externaldrive")
            Button {
                if let document = viewModel.makeJSONBackupDocument() {
                    jsonDocument = document
                    showingJSONExporter = true
                }
            } label: {
                Label("导出 JSON 完整备份", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(IOSClaudeSecondaryButtonStyle(fullWidth: true))
            .fileExporter(isPresented: $showingJSONExporter, document: jsonDocument, contentType: .json,
                          defaultFilename: viewModel.jsonBackupFileName) { result in
                viewModel.handleExportResult(result)
            }

            Button {
                showingImporter = true
            } label: {
                Label("从 JSON 备份导入", systemImage: "square.and.arrow.down")
            }
            .buttonStyle(IOSClaudeSecondaryButtonStyle(fullWidth: true))
            .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.json]) { result in
                switch result {
                case .success(let url):
                    if let summary = viewModel.describeJSONBackup(at: url) {
                        pendingImport = PendingImport(url: url, summary: summary)
                    }
                case .failure(let error):
                    if (error as? CocoaError)?.code != .userCancelled {
                        viewModel.show("无法打开备份：\(error.localizedDescription)", .error)
                    }
                }
            }

            Button {
                csvDocument = viewModel.makeCSVDocument()
                showingCSVExporter = true
            } label: {
                Label("导出 CSV 表格", systemImage: "tablecells")
            }
            .buttonStyle(IOSClaudeSecondaryButtonStyle(fullWidth: true))
            .fileExporter(isPresented: $showingCSVExporter, document: csvDocument, contentType: .commaSeparatedText,
                          defaultFilename: viewModel.csvFileName) { result in
                viewModel.handleExportResult(result)
            }
        }
        .claudeCard(.canvas)
        .confirmationDialog("导入备份", isPresented: importBinding, titleVisibility: .visible, presenting: pendingImport) { item in
            Button("合并导入") { viewModel.importJSONBackup(from: item.url, replace: false) }
            Button("覆盖导入", role: .destructive) { viewModel.importJSONBackup(from: item.url, replace: true) }
            Button("取消", role: .cancel) {}
        } message: { item in
            Text(item.summary)
        }
    }

    private var importBinding: Binding<Bool> {
        Binding(get: { pendingImport != nil }, set: { if !$0 { pendingImport = nil } })
    }
}

// MARK: - About

private struct IOSSettingsAboutCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                IOSLabForgeMarkView(size: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text("LabForge 研铸").claudeDisplay(20, tracking: -0.3).foregroundStyle(IOSClaudePalette.ink)
                    Text("版本 \(Self.version)")
                        .font(IOSClaudeTypography.number(12.5))
                        .foregroundStyle(IOSClaudePalette.muted)
                }
            }
            note(symbol: "lock.shield", title: "本地优先，隐私安心",
                 detail: "所有记录只保存在本机与你自己的 iCloud 云盘文件夹中，没有账号、没有服务器、没有追踪。")
            note(symbol: "arrow.clockwise.circle", title: "SideStore / AltStore 零成本续签",
                 detail: "使用免费 Apple ID 侧载时，应用每 7 天需要在 SideStore / AltStore 中刷新一次；续签不会影响本机数据。")
        }
        .claudeCard(.soft)
    }

    private func note(symbol: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(IOSClaudePalette.accentForeground)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(IOSClaudeTypography.titleSM).foregroundStyle(IOSClaudePalette.ink)
                Text(detail)
                    .font(IOSClaudeTypography.bodySM)
                    .foregroundStyle(IOSClaudePalette.body)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String
        return build.map { "\(short) (\($0))" } ?? short
    }
}
