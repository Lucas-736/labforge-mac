import AppKit
import LabForgeCore
import SwiftUI

struct SettingsView: View {
    @Environment(LabForgeViewModel.self) private var viewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                ClaudePageHeader(eyebrow: "Preferences", title: "设置",
                                 subtitle: "档案、外观、目标、提醒与数据，都在这里。")
                ResearcherProfileSection()
                AppearanceSection()
                HStack(alignment: .top, spacing: 20) {
                    DailyTargetSection()
                    ReminderSection()
                }
                MenuBarShortcutSoundSection()
                FocusGuardAndCaptureSection()
                CalendarWallShutdownSection()
                LaunchAtLoginSection()
                CloudSyncSection()
                DataSection()
                AboutSection()
            }
            .padding(.horizontal, 36)
            .padding(.vertical, 32)
            .frame(maxWidth: 1100, alignment: .leading)
        }
    }
}

// MARK: - Researcher profile

private struct ResearcherProfileSection: View {
    @Environment(LabForgeViewModel.self) private var viewModel

    var body: some View {
        @Bindable var vm = viewModel
        HStack(alignment: .top, spacing: 24) {
            VStack(alignment: .leading, spacing: 12) {
                ResearcherMonogram(name: viewModel.effectiveResearcherName, size: 56)
                Text(viewModel.effectiveResearcherName)
                    .claudeDisplay(22)
                    .foregroundStyle(ClaudePalette.ink)
                    .lineLimit(2)
                if !viewModel.trimmedLabName.isEmpty {
                    Text(viewModel.trimmedLabName)
                        .font(ClaudeTypography.bodySM)
                        .foregroundStyle(ClaudePalette.muted)
                        .lineLimit(2)
                }
                ClaudeBadgePill(text: viewModel.rankProgress.currentRank.title,
                                systemImage: viewModel.rankProgress.currentRank.symbolName)
            }
            .frame(width: 180, alignment: .leading)

            VStack(alignment: .leading, spacing: 16) {
                ClaudeCardHeader(title: "研究者档案", subtitle: "用于每日问候、侧边栏与战报署名，修改后自动保存。")
                QuickProfileEditorForm(researcherName: $vm.researcherName, labName: $vm.labName,
                                       researchFocus: $vm.researchFocus)
            }
        }
        .claudeCard(.canvas)
    }
}

// MARK: - Appearance

private struct AppearanceSection: View {
    @Environment(LabForgeViewModel.self) private var viewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ClaudeCardHeader(title: "外观", subtitle: "默认 Claude 暖浅色；暖炭黑适合深夜实验。")
            HStack(spacing: 14) {
                ForEach(AppearanceMode.allCases) { mode in
                    AppearanceCard(mode: mode, isSelected: viewModel.appearanceMode == mode) {
                        viewModel.setAppearance(mode)
                    }
                }
            }
        }
        .claudeCard(.canvas)
    }
}

private struct AppearanceCard: View {
    let mode: AppearanceMode
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 12) {
                preview
                    .frame(height: 92)
                    .clipShape(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous)
                        .strokeBorder(ClaudePalette.hairline, lineWidth: 1))
                HStack {
                    Text(mode.displayName)
                        .font(ClaudeTypography.titleSM)
                        .foregroundStyle(ClaudePalette.ink)
                    Spacer()
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(isSelected ? ClaudePalette.primary : ClaudePalette.mutedSoft)
                }
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: ClaudeRadius.lg, style: .continuous)
                .fill(isSelected ? ClaudePalette.surfaceCard : ClaudePalette.canvas))
            .overlay(RoundedRectangle(cornerRadius: ClaudeRadius.lg, style: .continuous)
                .strokeBorder(isSelected ? ClaudePalette.primary : ClaudePalette.hairline, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var preview: some View {
        switch mode {
        case .light: MiniPalettePreview(palette: .light)
        case .dark: MiniPalettePreview(palette: .dark)
        case .system:
            HStack(spacing: 0) {
                MiniPalettePreview(palette: .light)
                MiniPalettePreview(palette: .dark)
            }
        }
    }
}

/// Tiny mock of the workbench in a fixed palette.
private struct MiniPalettePreview: View {
    let palette: FixedPalette

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                Circle().fill(palette.primary).frame(width: 8, height: 8)
                RoundedRectangle(cornerRadius: 2).fill(palette.surfaceCard).frame(width: 26, height: 6)
                RoundedRectangle(cornerRadius: 2).fill(palette.hairline).frame(width: 20, height: 4)
                RoundedRectangle(cornerRadius: 2).fill(palette.hairline).frame(width: 22, height: 4)
                Spacer()
            }
            .padding(8)
            .frame(maxHeight: .infinity)
            .background(palette.surfaceSoft)
            VStack(alignment: .leading, spacing: 6) {
                Text("Aa")
                    .font(.system(size: 15, weight: .regular, design: .serif))
                    .foregroundStyle(palette.ink)
                RoundedRectangle(cornerRadius: 2).fill(palette.muted.opacity(0.5)).frame(width: 46, height: 4)
                HStack(spacing: 3) {
                    ForEach(0..<5, id: \.self) { level in
                        RoundedRectangle(cornerRadius: 1.5).fill(palette.heatmap(level)).frame(width: 8, height: 8)
                    }
                }
                Spacer()
                RoundedRectangle(cornerRadius: 3).fill(palette.primary).frame(width: 44, height: 12)
            }
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(palette.canvas)
        }
    }
}

// MARK: - Target

private struct DailyTargetSection: View {
    @Environment(LabForgeViewModel.self) private var viewModel

    var body: some View {
        @Bindable var vm = viewModel
        VStack(alignment: .leading, spacing: 16) {
            ClaudeCardHeader(title: "目标时长", subtitle: "推荐「巅峰 4 小时」：一天真正专注 4 小时，就已经很好。")
            target(label: "每日目标时长（推荐 4h）", value: viewModel.dailyTargetHours, unit: "小时 / 天",
                   binding: $vm.dailyTargetHours, range: LabSettings.dailyTargetRange, step: 0.5)
            ClaudeDivider(color: ClaudePalette.hairline)
            target(label: "每周目标时长", value: viewModel.weeklyTargetHours, unit: "小时 / 周",
                   binding: $vm.weeklyTargetHours, range: LabSettings.weeklyTargetRange, step: 1.0)
            ClaudeDivider(color: ClaudePalette.hairline)
            VStack(alignment: .leading, spacing: 8) {
                Text("每周专注天数")
                    .font(ClaudeTypography.caption)
                    .foregroundStyle(ClaudePalette.muted)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(viewModel.weeklyFocusDaysTarget)")
                        .font(.system(size: 34, weight: .light).monospacedDigit())
                        .foregroundStyle(ClaudePalette.ink)
                    Text("天 / 周 · 其余日子允许无愧疚休息")
                        .font(ClaudeTypography.bodySM)
                        .foregroundStyle(ClaudePalette.muted)
                    Spacer()
                    Stepper("", value: $vm.weeklyFocusDaysTarget, in: LabSettings.weeklyFocusDaysRange)
                        .labelsHidden()
                }
            }
            ClaudeDivider(color: ClaudePalette.hairline)
            VStack(alignment: .leading, spacing: 8) {
                Text("默认专注起步时长")
                    .font(ClaudeTypography.caption)
                    .foregroundStyle(ClaudePalette.muted)
                FocusModeStrip(selection: $vm.defaultFocusModeSetting)
                Text("不想开始的时候，只做 15 分钟就好——开始本身就是胜利。")
                    .font(ClaudeTypography.bodySM)
                    .foregroundStyle(ClaudePalette.mutedSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .claudeCard(.card)
    }

    private func target(label: String, value: Double, unit: String, binding: Binding<Double>,
                        range: ClosedRange<Double>, step: Double) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label)
                .font(ClaudeTypography.caption)
                .foregroundStyle(ClaudePalette.muted)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(String(format: step < 1 ? "%.1f" : "%.0f", value))
                    .font(.system(size: 34, weight: .light).monospacedDigit())
                    .foregroundStyle(ClaudePalette.ink)
                Text(unit)
                    .font(ClaudeTypography.bodySM)
                    .foregroundStyle(ClaudePalette.muted)
                Spacer()
                Stepper("", value: binding, in: range, step: step)
                    .labelsHidden()
            }
            Slider(value: binding, in: range, step: step)
                .tint(ClaudePalette.primary)
            HStack {
                Text(String(format: step < 1 ? "%.1fh" : "%.0fh", range.lowerBound))
                    .font(ClaudeTypography.number(11)).foregroundStyle(ClaudePalette.mutedSoft)
                Spacer()
                Text(String(format: step < 1 ? "%.1fh" : "%.0fh", range.upperBound))
                    .font(ClaudeTypography.number(11)).foregroundStyle(ClaudePalette.mutedSoft)
            }
        }
    }
}

// MARK: - Menu bar, shortcut & sound

private struct MenuBarShortcutSoundSection: View {
    @Environment(LabForgeViewModel.self) private var viewModel

    private static let maxSessionOptions: [(hours: Int, title: String)] = [(0, "关闭"), (4, "4 小时"), (6, "6 小时"), (8, "8 小时"), (12, "12 小时")]
    private static let sleepThresholds: [(minutes: Int, title: String)] = [(0, "关闭"), (15, "15 分钟"), (30, "30 分钟"), (60, "60 分钟")]

    var body: some View {
        @Bindable var vm = viewModel
        VStack(alignment: .leading, spacing: 18) {
            ClaudeCardHeader(title: "菜单栏、快捷键与提示音", subtitle: "安静地待在菜单栏，需要时一键打卡。")

            row(icon: "menubar.rectangle", title: "菜单栏显示", detail: "选择菜单栏图标旁显示的信息量") {
                Picker("", selection: $vm.menuBarStyle) {
                    Text("完整").tag(MenuBarDisplayStyle.full)
                    Text("极简").tag(MenuBarDisplayStyle.compact)
                    Text("纯图标").tag(MenuBarDisplayStyle.iconOnly)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 220)
            }
            ClaudeDivider(color: ClaudePalette.hairlineSoft)

            row(icon: "dock.rectangle", title: "隐藏程序坞（Dock）图标",
                detail: "仅在顶部菜单栏常驻，不在底部程序坞显示；随时可点菜单栏打开主仪表盘") {
                Toggle("", isOn: Binding(get: { viewModel.hideDockIcon }, set: { viewModel.setHideDockIcon($0) }))
                    .toggleStyle(.switch)
                    .tint(ClaudePalette.primary)
                    .labelsHidden()
            }
            ClaudeDivider(color: ClaudePalette.hairlineSoft)

            row(icon: "command", title: "全局快捷键 \(GlobalHotKeyService.shortcutLabel)",
                detail: viewModel.globalShortcutStatusText,
                detailColor: viewModel.globalShortcutEnabled && !viewModel.isGlobalShortcutRegistered ? ClaudePalette.error : ClaudePalette.muted) {
                HStack(spacing: 10) {
                    ClaudeBadgePill(text: "无需辅助功能权限", style: .outline)
                    Toggle("", isOn: $vm.globalShortcutEnabled)
                        .toggleStyle(.switch)
                        .tint(ClaudePalette.primary)
                        .labelsHidden()
                }
            }
            ClaudeDivider(color: ClaudePalette.hairlineSoft)

            row(icon: "speaker.wave.1", title: "打卡 / 收工提示音", detail: "柔和的系统音效，音量约 45%") {
                HStack(spacing: 10) {
                    Picker("", selection: $vm.soundName) {
                        ForEach(LabSettings.availableSoundNames, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 120)
                    .disabled(!viewModel.soundEnabled)
                    Button {
                        viewModel.previewSound()
                    } label: {
                        Label("试听", systemImage: "play.fill")
                    }
                    .buttonStyle(ClaudeSecondaryButtonStyle(compact: true))
                    Toggle("", isOn: $vm.soundEnabled)
                        .toggleStyle(.switch)
                        .tint(ClaudePalette.primary)
                        .labelsHidden()
                }
            }
            ClaudeDivider(color: ClaudePalette.hairlineSoft)

            row(icon: "moon.zzz", title: "离开 / 休眠防忘关检测",
                detail: "计时中电脑休眠、熄屏或无键鼠操作超过设定时长后询问是否保留（无需系统权限）；设为「关闭」仅停用普通离开提示，若下方自动收工仍开启，倒计时 15 分钟无人操作及跨午夜 / 超长无操作（30 分钟空闲）仍会自动兜底") {
                Picker("", selection: $vm.sleepPromptThresholdMinutes) {
                    ForEach(Self.sleepThresholds, id: \.minutes) { Text($0.title).tag($0.minutes) }
                    if !Self.sleepThresholds.contains(where: { $0.minutes == viewModel.sleepPromptThresholdMinutes }) {
                        Text("\(viewModel.sleepPromptThresholdMinutes) 分钟").tag(viewModel.sleepPromptThresholdMinutes)
                    }
                }
                .labelsHidden()
                .frame(width: 120)
            }
            ClaudeDivider(color: ClaudePalette.hairlineSoft)

            row(icon: "stop.circle", title: "忘关自动收工保护",
                detail: "倒计时到点 15 分钟无人操作、或离开电脑后跨午夜 / 超长未关时，自动按最后活跃时刻收工；可随时微调") {
                Toggle("", isOn: $vm.autoStopUnattendedEnabled)
                    .toggleStyle(.switch)
                    .tint(ClaudePalette.primary)
                    .labelsHidden()
            }
            ClaudeDivider(color: ClaudePalette.hairlineSoft)

            row(icon: "hourglass", title: "单段最长防忘关上限",
                detail: "单段连续计时超过上限时：人不在就自动收工，人还在就轻轻问一句") {
                Picker("", selection: $vm.maxSessionHours) {
                    ForEach(Self.maxSessionOptions, id: \.hours) { Text($0.title).tag($0.hours) }
                    if !Self.maxSessionOptions.contains(where: { $0.hours == viewModel.maxSessionHours }) {
                        Text("\(viewModel.maxSessionHours) 小时").tag(viewModel.maxSessionHours)
                    }
                }
                .labelsHidden()
                .frame(width: 120)
            }
        }
        .claudeCard(.canvas)
    }

    private func row<Control: View>(icon: String, title: String, detail: String,
                                    detailColor: Color = ClaudePalette.muted,
                                    @ViewBuilder control: () -> Control) -> some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(ClaudePalette.primary)
                .frame(width: 30, height: 30)
                .background(Circle().fill(ClaudePalette.surfaceSoft))
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(ClaudeTypography.titleSM)
                    .foregroundStyle(ClaudePalette.ink)
                Text(detail)
                    .font(ClaudeTypography.bodySM)
                    .foregroundStyle(detailColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            control()
        }
    }
}

// MARK: - Reminder

private struct ReminderSection: View {
    @Environment(LabForgeViewModel.self) private var viewModel

    var body: some View {
        @Bindable var vm = viewModel
        VStack(alignment: .leading, spacing: 16) {
            ClaudeCardHeader(title: "每日打卡提醒", subtitle: "系统通知，温和地叫你进实验室") {
                Toggle("", isOn: Binding(get: { viewModel.reminderEnabled }, set: { viewModel.setReminderEnabled($0) }))
                    .toggleStyle(.switch)
                    .tint(ClaudePalette.primary)
                    .labelsHidden()
                    .disabled(!viewModel.isNotificationAvailable)
            }
            HStack {
                Text("提醒时间")
                    .font(ClaudeTypography.caption)
                    .foregroundStyle(ClaudePalette.muted)
                Spacer()
                DatePicker("", selection: $vm.reminderTime, displayedComponents: .hourAndMinute)
                    .labelsHidden()
                    .datePickerStyle(.field)
                    .frame(width: 90)
            }
            StatusBanner(text: viewModel.notificationStatusText, tone: tone)
        }
        .claudeCard(.card)
    }

    private var tone: StatusBanner.Tone {
        switch viewModel.notificationStatus {
        case .authorized(scheduled: true) where viewModel.reminderEnabled: return .ok
        case .unavailable, .denied, .error: return .warn
        default: return .neutral
        }
    }
}

// MARK: - Launch at login

private struct LaunchAtLoginSection: View {
    @Environment(LabForgeViewModel.self) private var viewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ClaudeCardHeader(title: "开机自启动", subtitle: "登录 macOS 后自动出现在菜单栏") {
                Toggle("", isOn: Binding(get: { viewModel.launchAtLoginEnabled }, set: { viewModel.setLaunchAtLogin($0) }))
                    .toggleStyle(.switch)
                    .tint(ClaudePalette.primary)
                    .labelsHidden()
                    .disabled(!viewModel.isLaunchAtLoginAvailable)
            }
            HStack(alignment: .center, spacing: 12) {
                StatusBanner(text: viewModel.launchStatusText, tone: tone)
                if viewModel.launchStatus == .requiresApproval || isErrorStatus {
                    Button("打开登录项设置", action: viewModel.openLoginItemsSettings)
                        .buttonStyle(ClaudeSecondaryButtonStyle(compact: true))
                }
            }
        }
        .claudeCard(.canvas)
    }

    private var isErrorStatus: Bool {
        if case .error = viewModel.launchStatus { return true }
        return false
    }

    private var tone: StatusBanner.Tone {
        switch viewModel.launchStatus {
        case .enabled: return .ok
        case .requiresApproval, .unavailable, .notFound, .error: return .warn
        case .disabled: return .neutral
        }
    }
}

// MARK: - iCloud Drive sync

private struct CloudSyncSection: View {
    @Environment(LabForgeViewModel.self) private var viewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ClaudeCardHeader(title: "iCloud Drive 双端同步",
                             subtitle: "与 iPhone 原生版通过 iCloud 云盘共享文件夹自动互通（0 元免开发者账号，支持离线冲突合并）") {
                if viewModel.isSyncEnabled { SyncStatusPill(status: viewModel.syncStatus, now: viewModel.now) }
            }
            if viewModel.isSyncEnabled {
                enabledContent
            } else {
                disabledContent
            }
            SyncScopeCallout()
        }
        .claudeCard(.canvas)
    }

    @ViewBuilder private var disabledContent: some View {
        if viewModel.isICloudDriveAvailable {
            ClaudeFlowLayout(spacing: 10, lineSpacing: 10) {
                Button { viewModel.enableDefaultICloudDriveSync() } label: {
                    Label("一键开启 iCloud 云盘同步", systemImage: "icloud")
                }
                .buttonStyle(ClaudePrimaryButtonStyle())
                Button { viewModel.chooseCustomSyncFolder() } label: {
                    Label("选择自定义同步文件夹…", systemImage: "folder.badge.plus")
                }
                .buttonStyle(ClaudeSecondaryButtonStyle())
            }
            Text("将在「iCloud 云盘 / LabForge」中保存每台设备各自的同步快照，不会改动本机原始数据文件。")
                .font(ClaudeTypography.caption)
                .foregroundStyle(ClaudePalette.mutedSoft)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            StatusBanner(text: "未检测到 iCloud 云盘。可在「系统设置 → Apple 账户 → iCloud」中打开 iCloud 云盘，或选择任意一个 iPhone 版也能访问的文件夹。",
                         tone: .neutral)
            Button { viewModel.chooseCustomSyncFolder() } label: {
                Label("选择同步文件夹…", systemImage: "folder.badge.plus")
            }
            .buttonStyle(ClaudeSecondaryButtonStyle())
        }
    }

    @ViewBuilder private var enabledContent: some View {
        HStack(spacing: 10) {
            Image(systemName: "icloud")
                .foregroundStyle(ClaudePalette.primary)
            Text(viewModel.syncFolderPath)
                .font(.system(size: 12.5, design: .monospaced))
                .foregroundStyle(ClaudePalette.body)
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Text("本机 · \(viewModel.localDeviceName)")
                .font(ClaudeTypography.caption)
                .foregroundStyle(ClaudePalette.muted)
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
        .background(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous).fill(ClaudePalette.surfaceSoft))
        .overlay(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous).strokeBorder(ClaudePalette.hairline, lineWidth: 1))

        if let error = viewModel.syncLastError {
            SyncErrorBanner(text: error)
        }

        SyncPeersList()

        if viewModel.syncSkippedCorruptFiles > 0 {
            Text("有 \(viewModel.syncSkippedCorruptFiles) 份设备文件暂时无法读取，已跳过，不影响本机数据。")
                .font(ClaudeTypography.caption)
                .foregroundStyle(ClaudePalette.mutedSoft)
        }

        ClaudeFlowLayout(spacing: 10, lineSpacing: 10) {
            Button { viewModel.syncNow() } label: { Label("立即同步", systemImage: "arrow.triangle.2.circlepath") }
                .buttonStyle(ClaudePrimaryButtonStyle())
                .disabled(viewModel.syncStatus == .syncing)
            Button { viewModel.revealSyncFolderInFinder() } label: { Label("在访达中显示", systemImage: "folder") }
                .buttonStyle(ClaudeSecondaryButtonStyle())
            Button { viewModel.chooseCustomSyncFolder() } label: { Label("更换文件夹", systemImage: "arrow.left.arrow.right") }
                .buttonStyle(ClaudeSecondaryButtonStyle())
            Button { viewModel.disableSync() } label: { Label("关闭同步", systemImage: "icloud.slash") }
                .buttonStyle(ClaudeSecondaryButtonStyle())
        }
    }
}

private struct SyncStatusPill: View {
    let status: LabForgeViewModel.FolderSyncStatus
    let now: Date

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text)
                .font(ClaudeTypography.caption)
                .monospacedDigit()
                .foregroundStyle(ClaudePalette.ink)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(ClaudePalette.surfaceCard))
        .overlay(Capsule().strokeBorder(ClaudePalette.hairline, lineWidth: 1))
        .fixedSize()
    }

    private var text: String {
        switch status {
        case .disabled: return "未开启"
        case .idle: return "等待同步"
        case .syncing: return "同步中…"
        case .downloading: return "正在等待 iCloud 下载…"
        case .synced(let date): return "已同步 · \(SyncTimeText.relative(date, now: now))"
        case .error: return "同步出错"
        }
    }

    private var color: Color {
        switch status {
        case .disabled, .idle: return ClaudePalette.mutedSoft
        case .syncing, .downloading: return ClaudePalette.accentAmber
        case .synced: return ClaudePalette.success
        case .error: return ClaudePalette.error
        }
    }
}

@MainActor
private enum SyncTimeText {
    static func relative(_ date: Date, now: Date) -> String {
        let age = now.timeIntervalSince(date)
        if age < 60 { return "刚刚" }
        if age < 3600 { return "\(Int(age / 60)) 分钟前" }
        let time = LabForgeViewModel.timeString(date)
        if Calendar.current.isDate(date, inSameDayAs: now) { return "今天 \(time)" }
        return "\(LabForgeViewModel.shortDate(date)) \(time)"
    }
}

private struct SyncPeersList: View {
    @Environment(LabForgeViewModel.self) private var viewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("已连接设备")
                .font(ClaudeTypography.titleSM)
                .foregroundStyle(ClaudePalette.ink)
            let peers = viewModel.syncPeers
            VStack(alignment: .leading, spacing: 0) {
                if peers.isEmpty {
                    HStack(spacing: 10) {
                        Image(systemName: "iphone.radiowaves.left.and.right")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(ClaudePalette.mutedSoft)
                            .frame(width: 22)
                        Text("尚未检测到其他设备 · 在 iPhone 版设置中选择同一个 LabForge 文件夹即可互通")
                            .font(ClaudeTypography.bodySM)
                            .foregroundStyle(ClaudePalette.muted)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 10)
                } else {
                    ForEach(Array(peers.enumerated()), id: \.element.id) { index, peer in
                        if index > 0 { ClaudeDivider(color: ClaudePalette.hairlineSoft) }
                        HStack(spacing: 10) {
                            Image(systemName: peer.device.platform == .iOS ? "iphone" : "desktopcomputer")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(ClaudePalette.primary)
                                .frame(width: 22)
                            Text(peer.device.deviceName.isEmpty ? "未命名设备" : peer.device.deviceName)
                                .font(ClaudeTypography.bodySM)
                                .foregroundStyle(ClaudePalette.ink)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Text("\(SyncTimeText.relative(peer.lastExportedAt, now: viewModel.now))更新")
                                .font(ClaudeTypography.caption)
                                .monospacedDigit()
                                .foregroundStyle(ClaudePalette.mutedSoft)
                        }
                        .padding(.vertical, 9)
                    }
                }
            }
            .padding(.horizontal, 12)
            .background(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous).fill(ClaudePalette.surfaceSoft))
            .overlay(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous).strokeBorder(ClaudePalette.hairline, lineWidth: 1))
        }
    }
}

private struct SyncScopeCallout: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            scopeRow(icon: "arrow.triangle.2.circlepath", tint: ClaudePalette.primary, title: "双端同步",
                     detail: "专注记录、任务规划与四象限、闪念、复盘、手动硬日程、ICS 课表、研究者档案与目标")
            scopeRow(icon: "lock", tint: ClaudePalette.muted, title: "仅本机",
                     detail: "外观、菜单栏、快捷键、本机系统日历 ID、开机自启")
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous).fill(ClaudePalette.surfaceSoft))
        .overlay(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous).strokeBorder(ClaudePalette.hairlineSoft, lineWidth: 1))
    }

    private func scopeRow(icon: String, tint: Color, title: String, detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 14)
            Text(title)
                .font(ClaudeTypography.caption)
                .foregroundStyle(ClaudePalette.ink)
                .fixedSize()
            Text(detail)
                .font(ClaudeTypography.bodySM)
                .foregroundStyle(ClaudePalette.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct SyncErrorBanner: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(ClaudePalette.error)
                .padding(.top, 1)
            Text(text)
                .font(ClaudeTypography.bodySM)
                .foregroundStyle(ClaudePalette.body)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous).fill(ClaudePalette.error.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous).strokeBorder(ClaudePalette.error.opacity(0.35), lineWidth: 1))
    }
}

// MARK: - Data

private struct DataSection: View {
    @Environment(LabForgeViewModel.self) private var viewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ClaudeCardHeader(title: "数据备份与恢复", subtitle: "默认仅保存在本机（开启双端同步后，会在你选定的 iCloud 云盘文件夹写入共享副本），JSON 格式原子写入；CSV 便于在 Excel / Numbers 中分析。")
            HStack(spacing: 10) {
                Image(systemName: "doc.text")
                    .foregroundStyle(ClaudePalette.primary)
                Text(viewModel.dataFilePath)
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundStyle(ClaudePalette.body)
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Text("\(viewModel.data.sessions.count) 条记录")
                    .font(ClaudeTypography.number(12))
                    .foregroundStyle(ClaudePalette.muted)
            }
            .padding(.horizontal, 14)
            .frame(height: 40)
            .background(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous).fill(ClaudePalette.surfaceSoft))
            .overlay(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous).strokeBorder(ClaudePalette.hairline, lineWidth: 1))

            ClaudeFlowLayout(spacing: 10, lineSpacing: 10) {
                Button { viewModel.revealDataFileInFinder() } label: { Label("在 Finder 中显示", systemImage: "folder") }
                    .buttonStyle(ClaudeSecondaryButtonStyle())
                Button { viewModel.exportJSONBackup() } label: { Label("导出 JSON 备份", systemImage: "square.and.arrow.up") }
                    .buttonStyle(ClaudeSecondaryButtonStyle())
                Button { viewModel.exportCSVBackup() } label: { Label("导出 CSV 表格", systemImage: "tablecells") }
                    .buttonStyle(ClaudeSecondaryButtonStyle())
                Button { viewModel.importJSONBackup() } label: { Label("导入恢复 JSON（支持合并或覆盖）", systemImage: "square.and.arrow.down") }
                    .buttonStyle(ClaudeSecondaryButtonStyle())
            }
        }
        .claudeCard(.canvas)
    }
}

// MARK: - About

private struct AboutSection: View {
    var body: some View {
        HStack(alignment: .center, spacing: 20) {
            LabForgeMarkView(size: 44)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("LabForge").claudeDisplay(24).foregroundStyle(ClaudePalette.ink)
                    ClaudeBadgePill(text: "v\(version)", style: .neutral)
                }
                Text("把每一次进出实验室，铸成看得见的积累。原生 SwiftUI + AppKit，数据完全本地。")
                    .font(ClaudeTypography.bodySM)
                    .foregroundStyle(ClaudePalette.muted)
                Text("com.labforge.app · macOS 14+")
                    .font(ClaudeTypography.number(11))
                    .foregroundStyle(ClaudePalette.mutedSoft)
            }
            Spacer()
        }
        .claudeCard(.card)
    }

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }
}

// MARK: - Banner

private struct StatusBanner: View {
    enum Tone { case ok, warn, neutral }
    let text: String
    let tone: Tone

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(color)
                .padding(.top, 1)
            Text(text)
                .font(ClaudeTypography.bodySM)
                .foregroundStyle(ClaudePalette.body)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous).fill(ClaudePalette.canvas))
        .overlay(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous).strokeBorder(ClaudePalette.hairline, lineWidth: 1))
    }

    private var icon: String {
        switch tone {
        case .ok: return "checkmark.circle.fill"
        case .warn: return "exclamationmark.triangle.fill"
        case .neutral: return "info.circle"
        }
    }

    private var color: Color {
        switch tone {
        case .ok: return ClaudePalette.success
        case .warn: return ClaudePalette.warning
        case .neutral: return ClaudePalette.muted
        }
    }
}

// MARK: - Quick capture, focus guard & gentle prompts

private struct FocusGuardAndCaptureSection: View {
    @Environment(LabForgeViewModel.self) private var viewModel

    var body: some View {
        @Bindable var vm = viewModel
        VStack(alignment: .leading, spacing: 18) {
            ClaudeCardHeader(title: "闪念速记与专注守卫", subtitle: "温和地保护专注，从不强制关闭任何应用。")

            SettingsRow(icon: "square.and.pencil", title: "全局闪念速记 \(GlobalHotKeyService.quickCaptureShortcutLabel)",
                        detail: viewModel.quickCaptureShortcutStatusText,
                        detailColor: viewModel.quickCaptureShortcutEnabled && !viewModel.isQuickCaptureShortcutRegistered
                            ? ClaudePalette.error : ClaudePalette.muted) {
                Toggle("", isOn: $vm.quickCaptureShortcutEnabled)
                    .toggleStyle(.switch)
                    .tint(ClaudePalette.primary)
                    .labelsHidden()
            }
            ClaudeDivider(color: ClaudePalette.hairlineSoft)

            SettingsRow(icon: "shield.lefthalf.filled", title: "专注守卫（分心 App 温和提醒）",
                        detail: guardDetail) {
                Toggle("", isOn: $vm.focusGuardEnabled)
                    .toggleStyle(.switch)
                    .tint(ClaudePalette.primary)
                    .labelsHidden()
            }
            if viewModel.focusGuardEnabled {
                DistractionAppPicker()
                    .padding(.leading, 44)
            }
            ClaudeDivider(color: ClaudePalette.hairlineSoft)

            SettingsRow(icon: "moon.circle", title: "专注时自动开启 macOS 专注模式",
                        detail: "开始专注自动开启系统「勿扰模式」屏蔽通知，收工自动恢复；基于 Apple 官方「快捷指令」，无需辅助功能权限") {
                Toggle("", isOn: $vm.autoSystemFocusEnabled)
                    .toggleStyle(.switch)
                    .tint(ClaudePalette.primary)
                    .labelsHidden()
                    .disabled(!viewModel.isSystemFocusAvailable)
            }
            if viewModel.autoSystemFocusEnabled {
                SystemFocusSetupPanel()
                    .padding(.leading, 44)
            } else if let pendingOff = viewModel.pendingSystemFocusCleanupOffShortcut {
                PendingFocusCleanupBanner(shortcutName: pendingOff)
                    .padding(.leading, 44)
            }
            ClaudeDivider(color: ClaudePalette.hairlineSoft)

            SettingsRow(icon: "sunrise", title: "温和开机首单提示",
                        detail: "每天第一次打开时，邀请你先专注 15 分钟（并带上昨晚写下的第一步）") {
                Toggle("", isOn: $vm.gentleWakePromptEnabled)
                    .toggleStyle(.switch)
                    .tint(ClaudePalette.primary)
                    .labelsHidden()
            }
            ClaudeDivider(color: ClaudePalette.hairlineSoft)

            GapMicroActionsEditor()
        }
        .claudeCard(.canvas)
    }

    private var guardDetail: String {
        let count = viewModel.distractionAppBundleIDs.count
        if !viewModel.focusGuardEnabled { return "倒计时专注中切到分心应用时，右上角轻声提醒一次；无需任何系统权限" }
        return count == 0 ? "请在下方勾选需要提醒的应用" : "已选 \(count) 个应用 · 仅在倒计时专注时生效，同一应用 60 秒内只提醒一次"
    }
}

/// Status + the two ON / OFF shortcuts LabForge runs through `/usr/bin/shortcuts`.
private struct SystemFocusSetupPanel: View {
    @Environment(LabForgeViewModel.self) private var viewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StatusBanner(text: statusText, tone: tone)
            if let pendingOff = viewModel.pendingSystemFocusCleanupOffShortcut {
                PendingFocusCleanupBanner(shortcutName: pendingOff)
            }

            VStack(alignment: .leading, spacing: 0) {
                ShortcutRow(kind: .turnOn, title: "开始专注时（开启勿扰）")
                ClaudeDivider(color: ClaudePalette.hairlineSoft)
                ShortcutRow(kind: .turnOff, title: "结束专注时（关闭勿扰）")
            }
            .padding(.horizontal, 14)
            .background(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous).fill(ClaudePalette.surfaceSoft))
            .overlay(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous)
                .strokeBorder(ClaudePalette.hairline, lineWidth: 1))

            HStack(spacing: 14) {
                Button {
                    viewModel.refreshInstalledShortcuts()
                } label: {
                    Label(viewModel.isRefreshingShortcuts ? "刷新中…" : "刷新列表", systemImage: "arrow.clockwise")
                }
                .buttonStyle(ClaudeTextButtonStyle(color: ClaudePalette.accentForeground))
                .disabled(viewModel.isRefreshingShortcuts)
                Button {
                    viewModel.openShortcutsApp()
                } label: {
                    Label("打开快捷指令 App", systemImage: "square.stack.3d.up")
                }
                .buttonStyle(ClaudeTextButtonStyle(color: ClaudePalette.accentForeground))
                Spacer(minLength: 0)
            }
            Text("想改用其他专注模式（如「工作」），在「快捷指令」App 里编辑对应指令即可。")
                .font(ClaudeTypography.caption)
                .foregroundStyle(ClaudePalette.mutedSoft)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { viewModel.refreshInstalledShortcuts() }
    }

    private var missingCount: Int {
        [viewModel.isFocusOnShortcutInstalled, viewModel.isFocusOffShortcutInstalled].filter { !$0 }.count
    }

    private var statusText: String {
        if !viewModel.isSystemFocusAvailable { return SystemFocusService.SystemFocusError.cliUnavailable.localizedDescription }
        if let error = viewModel.systemFocusLastError { return error }
        if !viewModel.hasLoadedShortcuts { return "正在读取「快捷指令」列表…" }
        if missingCount == 0 {
            return viewModel.showsSystemFocusPill ? "已就绪 · 当前专注中，系统勿扰已由 LabForge 开启" : "已就绪 · 下次开始专注将自动开启勿扰，收工自动关闭"
        }
        return "还差 \(missingCount) 个快捷指令：点「一键添加」，在「快捷指令」里确认添加后切回即可"
    }

    private var tone: StatusBanner.Tone {
        if !viewModel.isSystemFocusAvailable || viewModel.systemFocusLastError != nil
            || viewModel.pendingSystemFocusCleanupOffShortcut != nil { return .warn }
        if !viewModel.hasLoadedShortcuts { return .neutral }
        return missingCount == 0 ? .ok : .warn
    }
}

private struct PendingFocusCleanupBanner: View {
    @Environment(LabForgeViewModel.self) private var viewModel
    let shortcutName: String

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(ClaudePalette.warning)
            Text("上次收工未能自动运行「\(shortcutName)」关闭勿扰，系统勿扰可能仍处于开启状态。")
                .font(ClaudeTypography.caption)
                .foregroundStyle(ClaudePalette.body)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            Button("重试关闭勿扰", action: viewModel.retryPendingSystemFocusCleanup)
                .buttonStyle(ClaudeSecondaryButtonStyle(height: 26, compact: true))
                .fixedSize()
            Button("我已手动关闭", action: viewModel.dismissPendingSystemFocusCleanup)
                .buttonStyle(ClaudeTextButtonStyle(color: ClaudePalette.mutedSoft))
                .fixedSize()
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous).fill(ClaudePalette.surfaceCard))
        .overlay(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous)
            .strokeBorder(ClaudePalette.warning.opacity(0.4), lineWidth: 1))
    }
}

private struct ShortcutRow: View {
    @Environment(LabForgeViewModel.self) private var viewModel
    let kind: SystemFocusService.ShortcutKind
    let title: String

    var body: some View {
        let installed = viewModel.isShortcutInstalled(kind)
        HStack(spacing: 10) {
            Circle()
                .fill(installed ? ClaudePalette.success : ClaudePalette.accentAmber)
                .frame(width: 7, height: 7)
            Text(title)
                .font(ClaudeTypography.bodySM)
                .foregroundStyle(ClaudePalette.ink)
                .lineLimit(1)
                .fixedSize()
            Spacer(minLength: 8)
            Picker("", selection: selection) {
                ForEach(viewModel.shortcutPickerOptions(for: kind), id: \.self) { name in
                    Text(name).tag(name)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(maxWidth: 220)
            if installed {
                Button(viewModel.isTestingFocusShortcut == kind ? "运行中…" : "测试") {
                    viewModel.testSystemFocusShortcut(kind)
                }
                .buttonStyle(ClaudeSecondaryButtonStyle(compact: true))
                .disabled(viewModel.isTestingFocusShortcut != nil)
                .fixedSize()
            } else {
                Button(viewModel.isInstallingFocusShortcut == kind ? "生成中…" : "一键添加") {
                    viewModel.installSystemFocusShortcut(kind)
                }
                .buttonStyle(ClaudeSecondaryButtonStyle(compact: true))
                .disabled(viewModel.isInstallingFocusShortcut != nil || !viewModel.isSystemFocusAvailable)
                .fixedSize()
            }
        }
        .padding(.vertical, 9)
    }

    private var selection: Binding<String> {
        Binding(get: { viewModel.shortcutName(for: kind) },
                set: { name in
                    if kind == .turnOn { viewModel.focusOnShortcutName = name } else { viewModel.focusOffShortcutName = name }
                })
    }
}

// MARK: - Calendar anchors, single-task wall & shutdown ritual

private struct CalendarWallShutdownSection: View {
    @Environment(LabForgeViewModel.self) private var viewModel

    var body: some View {
        @Bindable var vm = viewModel
        VStack(alignment: .leading, spacing: 18) {
            ClaudeCardHeader(title: "日历锚点、单任务隔离与强制关机",
                             subtitle: "日历只放不可挪动的时间锚点；专注时只看一件事；到点就下班。")

            SettingsRow(icon: "calendar", title: "同步 Apple 日历（双向读写）",
                        detail: "读取今日固定日程来计算空档与「刚好推 N 分钟」，也可在 LabForge 里直接增删改硬日程并立即同步；只碰硬日程、不碰待办，数据只在本机读写、绝不上传") {
                Toggle("", isOn: Binding(get: { viewModel.calendarIntegrationEnabled },
                                         set: { viewModel.setCalendarIntegrationEnabled($0) }))
                    .toggleStyle(.switch)
                    .tint(ClaudePalette.primary)
                    .labelsHidden()
            }
            HStack(alignment: .center, spacing: 10) {
                StatusBanner(text: viewModel.calendarStatusText, tone: calendarTone)
                if viewModel.calendarAccessStatus == .denied || viewModel.calendarAccessStatus == .writeOnly {
                    Button("打开系统日历设置", action: viewModel.openCalendarPrivacySettings)
                        .buttonStyle(ClaudeSecondaryButtonStyle(height: 30, compact: true))
                        .fixedSize()
                }
            }
            .padding(.leading, 44)
            if viewModel.calendarIntegrationEnabled && viewModel.calendarAccessStatus == .authorized {
                DefaultWriteCalendarPicker()
                    .padding(.leading, 44)
                CalendarSelectorList()
                    .padding(.leading, 44)
            }
            ClaudeDivider(color: ClaudePalette.hairlineSoft)

            ICSSubscriptionsBlock()
            ClaudeDivider(color: ClaudePalette.hairlineSoft)

            SettingsRow(icon: "square.dashed", title: "单任务「四堵墙」隔离模式",
                        detail: "专注进行中只显示当前这一件事，杂念按 \(GlobalHotKeyService.quickCaptureShortcutLabel) 先存起来，可随时暂时展开") {
                Toggle("", isOn: $vm.singleTaskWallModeEnabled)
                    .toggleStyle(.switch)
                    .tint(ClaudePalette.primary)
                    .labelsHidden()
            }
            ClaudeDivider(color: ClaudePalette.hairlineSoft)

            SettingsRow(icon: "moon.stars", title: "强制关机时间（收工仪式）",
                        detail: viewModel.shutdownEnabled
                            ? "每晚 \(viewModel.shutdownTimeLabel) 温和提醒：顺延未完正事、写下明早第一步，然后安心下班"
                            : "到点后邀请你用 20 秒完成收工仪式，天大的事明天再说") {
                Toggle("", isOn: $vm.shutdownEnabled)
                    .toggleStyle(.switch)
                    .tint(ClaudePalette.primary)
                    .labelsHidden()
            }
            HStack(spacing: 12) {
                Text("关机时间")
                    .font(ClaudeTypography.caption)
                    .foregroundStyle(ClaudePalette.muted)
                DatePicker("", selection: $vm.shutdownTime, displayedComponents: .hourAndMinute)
                    .labelsHidden()
                    .datePickerStyle(.field)
                    .frame(width: 90)
                    .disabled(!viewModel.shutdownEnabled)
                Spacer()
                Button("立刻体验收工仪式", action: viewModel.openShutdownRitual)
                    .buttonStyle(ClaudeSecondaryButtonStyle(height: 30, compact: true))
            }
            .padding(.leading, 44)
        }
        .claudeCard(.canvas)
    }

    private var calendarTone: StatusBanner.Tone {
        switch viewModel.calendarAccessStatus {
        case .authorized where viewModel.calendarIntegrationEnabled: return .ok
        case .unavailable, .denied, .restricted, .writeOnly, .error: return .warn
        default: return .neutral
        }
    }
}

// MARK: - ICS / URL calendar subscriptions

/// Read-only ICS / webcal timetable subscriptions: list, enable, sync, remove and add.
private struct ICSSubscriptionsBlock: View {
    @Environment(LabForgeViewModel.self) private var viewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsRow(icon: "link.circle", title: "ICS / 课表订阅（只读自动同步）",
                        detail: "粘贴在线 .ics / webcal:// 课表链接（如 GitHub Pages、教务或 WakeUp 导出），不依赖 Apple 日历，自动同步为硬日程并本地缓存") {
                if !viewModel.enabledICSSubscriptions.isEmpty {
                    Button(viewModel.isAnyICSSubscriptionSyncing ? "同步中…" : "全部同步") {
                        viewModel.syncAllICSSubscriptions(userInitiated: true)
                    }
                    .buttonStyle(ClaudeSecondaryButtonStyle(compact: true))
                    .disabled(viewModel.isAnyICSSubscriptionSyncing)
                    .fixedSize()
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                let subscriptions = viewModel.icsSubscriptions
                if !subscriptions.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(subscriptions.enumerated()), id: \.element.id) { index, sub in
                            if index > 0 { ClaudeDivider(color: ClaudePalette.hairlineSoft) }
                            ICSSubscriptionRow(subscription: sub)
                        }
                    }
                    .padding(.horizontal, 12)
                    .background(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous).fill(ClaudePalette.surfaceSoft))
                    .overlay(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous)
                        .strokeBorder(ClaudePalette.hairline, lineWidth: 1))
                }
                if subscriptions.count < CalendarSubscription.maxSubscriptions {
                    ICSSubscriptionAddBox()
                }
                Text("订阅为只读：日程请在原课表 / 日历中修改；同步失败时保留上次缓存，离线也能看到课表。")
                    .font(ClaudeTypography.caption)
                    .foregroundStyle(ClaudePalette.mutedSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, 44)
        }
    }
}

private struct ICSSubscriptionRow: View {
    @Environment(LabForgeViewModel.self) private var viewModel
    let subscription: CalendarSubscription
    @State private var isRenaming = false
    @State private var renameText = ""

    var body: some View {
        let state = viewModel.icsSyncState(for: subscription.id)
        HStack(spacing: 10) {
            Circle()
                .fill(dotColor(state))
                .frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 2) {
                Text(viewModel.icsDisplayName(for: subscription))
                    .font(ClaudeTypography.bodySM)
                    .foregroundStyle(subscription.isEnabled ? ClaudePalette.ink : ClaudePalette.muted)
                    .lineLimit(1)
                Text(statusLine(state))
                    .font(ClaudeTypography.caption)
                    .monospacedDigit()
                    .foregroundStyle(isFailed(state) && subscription.isEnabled ? ClaudePalette.error : ClaudePalette.mutedSoft)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: Binding(get: { subscription.isEnabled },
                                     set: { viewModel.setICSSubscriptionEnabled(id: subscription.id, enabled: $0) }))
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(ClaudePalette.primary)
                .labelsHidden()
                .accessibilityLabel("启用订阅 \(viewModel.icsDisplayName(for: subscription))")
            iconButton("arrow.clockwise", help: "立即同步这个订阅", label: "同步 \(viewModel.icsDisplayName(for: subscription))") {
                viewModel.syncICSSubscription(id: subscription.id, userInitiated: true)
            }
            .disabled(!subscription.isEnabled || state == .syncing)
            iconButton("xmark", help: "移除这个订阅（不影响原日历）", label: "移除 \(viewModel.icsDisplayName(for: subscription))") {
                viewModel.removeICSSubscription(id: subscription.id)
            }
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .contextMenu {
            Button("重命名…") {
                renameText = subscription.name.isEmpty ? viewModel.icsDisplayName(for: subscription) : subscription.name
                isRenaming = true
            }
            Button("复制订阅链接") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(subscription.urlString, forType: .string)
            }
        }
        .alert("重命名订阅", isPresented: $isRenaming) {
            TextField("名称（留空自动读取日历名）", text: $renameText)
            Button("保存") { viewModel.renameICSSubscription(id: subscription.id, name: renameText) }
            Button("取消", role: .cancel) {}
        }
    }

    private func isFailed(_ state: LabForgeViewModel.ICSSyncState) -> Bool {
        if case .failed = state { return true }
        return false
    }

    private func dotColor(_ state: LabForgeViewModel.ICSSyncState) -> Color {
        guard subscription.isEnabled else { return ClaudePalette.mutedSoft }
        switch state {
        case .synced: return ClaudePalette.success
        case .syncing: return ClaudePalette.accentAmber
        case .failed: return ClaudePalette.error
        case .idle: return ClaudePalette.mutedSoft
        }
    }

    private func statusLine(_ state: LabForgeViewModel.ICSSyncState) -> String {
        let host = URLComponents(string: subscription.urlString)?.host ?? subscription.urlString
        guard subscription.isEnabled else { return "\(host) · 已暂停" }
        switch state {
        case .idle: return "\(host) · 尚未同步"
        case .syncing: return "\(host) · 同步中…"
        case .synced(let date, let count, let cached):
            return cached
                ? "\(host) · \(relative(date)) · \(count) 场"
                : "\(host) · \(relative(date)) · \(count) 场 · 离线缓存写入失败"
        case .failed(let message): return message
        }
    }

    private func relative(_ date: Date) -> String {
        let now = viewModel.now
        let age = now.timeIntervalSince(date)
        if age < 60 { return "刚刚同步" }
        if age < 3600 { return "\(Int(age / 60)) 分钟前同步" }
        let time = LabForgeViewModel.timeString(date)
        if viewModel.calendar.isDate(date, inSameDayAs: now) { return "今天 \(time) 同步" }
        return "\(LabForgeViewModel.shortDate(date)) \(time) 同步"
    }

    private func iconButton(_ systemImage: String, help: String, label: String,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(ClaudePalette.muted)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(label)
    }
}

private struct ICSSubscriptionAddBox: View {
    @Environment(LabForgeViewModel.self) private var viewModel
    @State private var urlText = ""
    @State private var nameText = ""
    @State private var errorText: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("添加订阅")
                .font(ClaudeTypography.caption)
                .foregroundStyle(ClaudePalette.muted)
            TextField("https://…/calendar.ics 或 webcal://…", text: $urlText)
                .claudeTextField(height: 36)
                .onSubmit(add)
            HStack(spacing: 8) {
                TextField("名称（可选，留空自动读取日历名）", text: $nameText)
                    .claudeTextField(height: 36)
                    .onSubmit(add)
                Button("添加并同步", action: add)
                    .buttonStyle(ClaudeSecondaryButtonStyle(height: 36, compact: true))
                    .disabled(urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .fixedSize()
            }
            if let errorText {
                Text(errorText)
                    .font(ClaudeTypography.caption)
                    .foregroundStyle(ClaudePalette.error)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous).fill(ClaudePalette.surfaceSoft))
        .overlay(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous)
            .strokeBorder(ClaudePalette.hairline, lineWidth: 1))
        .onChange(of: urlText) { _, _ in errorText = nil }
    }

    private func add() {
        if let error = viewModel.addICSSubscription(url: urlText, name: nameText) {
            errorText = error
        } else {
            urlText = ""
            nameText = ""
            errorText = nil
        }
    }
}

/// Which writable Apple calendar new hard events go to ("" = follow the system default).
private struct DefaultWriteCalendarPicker: View {
    @Environment(LabForgeViewModel.self) private var viewModel

    var body: some View {
        @Bindable var vm = viewModel
        let writable = viewModel.writableSystemCalendars
        HStack(spacing: 12) {
            Text("默认写入日历")
                .font(ClaudeTypography.caption)
                .foregroundStyle(ClaudePalette.muted)
            if writable.isEmpty {
                Text("暂无可写入的日历（当前日历均为只读或订阅），新建硬日程将仅保存在 LabForge。")
                    .font(ClaudeTypography.caption)
                    .foregroundStyle(ClaudePalette.mutedSoft)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Picker("", selection: $vm.defaultWriteCalendarID) {
                    Text("自动（优先读取范围内的默认/可写日历）").tag("")
                    // Keep a stale saved ID selectable so the picker never shows an invalid selection.
                    if !viewModel.defaultWriteCalendarID.isEmpty,
                       !writable.contains(where: { $0.id == viewModel.defaultWriteCalendarID }) {
                        Text("已不可用的日历（将自动选择）").tag(viewModel.defaultWriteCalendarID)
                    }
                    ForEach(writable) { info in
                        Text(info.sourceTitle.isEmpty ? info.title : "\(info.title)（\(info.sourceTitle)）")
                            .tag(info.id)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: 320, alignment: .leading)
                Spacer(minLength: 0)
            }
        }
    }
}

private struct CalendarSelectorList: View {
    @Environment(LabForgeViewModel.self) private var viewModel

    var body: some View {
        let calendars = viewModel.systemCalendars
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(viewModel.data.settings.selectedCalendarIDs.isEmpty
                     ? "默认全部个人日历（不含订阅与生日）· 勾选后只同步所选日历"
                     : "已选 \(viewModel.data.settings.selectedCalendarIDs.count) 个日历")
                    .font(ClaudeTypography.caption)
                    .foregroundStyle(ClaudePalette.muted)
                Spacer()
                Button {
                    viewModel.refreshCalendarSync()
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
                .buttonStyle(ClaudeTextButtonStyle(color: ClaudePalette.accentForeground))
            }
            if calendars.isEmpty {
                Text("没有找到可读取的日历。")
                    .font(ClaudeTypography.bodySM)
                    .foregroundStyle(ClaudePalette.mutedSoft)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(calendars.enumerated()), id: \.element.id) { index, info in
                            if index > 0 { ClaudeDivider(color: ClaudePalette.hairlineSoft) }
                            row(info)
                        }
                    }
                    .padding(.horizontal, 12)
                }
                .frame(maxHeight: 180)
                .fixedSize(horizontal: false, vertical: calendars.count <= 5)
                .background(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous).fill(ClaudePalette.surfaceSoft))
                .overlay(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous)
                    .strokeBorder(ClaudePalette.hairline, lineWidth: 1))
            }
        }
    }

    private func row(_ info: CalendarSyncService.SystemCalendarInfo) -> some View {
        HStack(spacing: 10) {
            Toggle("", isOn: Binding(get: { viewModel.isCalendarSelected(id: info.id) },
                                     set: { _ in viewModel.toggleSelectedCalendar(id: info.id) }))
                .toggleStyle(.checkbox)
                .labelsHidden()
            Text(info.title)
                .font(ClaudeTypography.bodySM)
                .foregroundStyle(ClaudePalette.ink)
                .lineLimit(1)
            if !info.sourceTitle.isEmpty {
                Text(info.sourceTitle)
                    .font(ClaudeTypography.caption)
                    .foregroundStyle(ClaudePalette.mutedSoft)
                    .lineLimit(1)
            }
            Spacer()
            if info.isSubscribed {
                Text("订阅")
                    .font(ClaudeTypography.caption)
                    .foregroundStyle(ClaudePalette.mutedSoft)
            } else if !info.allowsContentModifications {
                Text("只读")
                    .font(ClaudeTypography.caption)
                    .foregroundStyle(ClaudePalette.mutedSoft)
                    .help("此日历不允许修改，LabForge 只会读取其中的日程")
            }
        }
        .padding(.vertical, 7)
    }
}

private struct SettingsRow<Control: View>: View {
    let icon: String
    let title: String
    let detail: String
    var detailColor: Color = ClaudePalette.muted
    @ViewBuilder var control: () -> Control

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(ClaudePalette.primary)
                .frame(width: 30, height: 30)
                .background(Circle().fill(ClaudePalette.surfaceSoft))
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(ClaudeTypography.titleSM)
                    .foregroundStyle(ClaudePalette.ink)
                Text(detail)
                    .font(ClaudeTypography.bodySM)
                    .foregroundStyle(detailColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            control()
        }
    }
}

/// Searchable, scrollable list of candidate apps with icons and a running badge.
private struct DistractionAppPicker: View {
    @Environment(LabForgeViewModel.self) private var viewModel
    @State private var apps: [FocusGuardService.InstalledAppInfo] = []
    @State private var icons: [String: NSImage] = [:]
    @State private var query = ""
    @State private var loaded = false

    private var filtered: [FocusGuardService.InstalledAppInfo] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let list = q.isEmpty ? apps : apps.filter {
            $0.name.localizedCaseInsensitiveContains(q) || $0.bundleIdentifier.localizedCaseInsensitiveContains(q)
        }
        // Selected first, keeping discovery order otherwise.
        return list.filter { viewModel.isDistractionApp($0.bundleIdentifier) }
            + list.filter { !viewModel.isDistractionApp($0.bundleIdentifier) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                TextField("搜索应用…", text: $query)
                    .claudeTextField(height: 32)
                Button {
                    refresh()
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
                .buttonStyle(ClaudeSecondaryButtonStyle(compact: true))
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(filtered) { app in
                        row(app)
                        ClaudeDivider(color: ClaudePalette.hairlineSoft)
                    }
                    if loaded && filtered.isEmpty {
                        Text("没有匹配的应用。")
                            .font(ClaudeTypography.bodySM)
                            .foregroundStyle(ClaudePalette.mutedSoft)
                            .padding(12)
                    }
                }
            }
            .frame(height: 220)
            .background(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous).fill(ClaudePalette.surfaceSoft))
            .overlay(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous).strokeBorder(ClaudePalette.hairline, lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous))
        }
        .onAppear { if !loaded { refresh() } }
    }

    private func row(_ app: FocusGuardService.InstalledAppInfo) -> some View {
        let selected = viewModel.isDistractionApp(app.bundleIdentifier)
        return Button {
            viewModel.toggleDistractionApp(app.bundleIdentifier)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: selected ? "checkmark.square.fill" : "square")
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(selected ? ClaudePalette.primary : ClaudePalette.mutedSoft)
                Group {
                    if let icon = icons[app.bundleIdentifier] {
                        Image(nsImage: icon).resizable()
                    } else {
                        Image(systemName: "app").foregroundStyle(ClaudePalette.mutedSoft)
                    }
                }
                .frame(width: 20, height: 20)
                .onAppear {
                    if icons[app.bundleIdentifier] == nil, app.appPath != nil {
                        icons[app.bundleIdentifier] = app.loadIcon()
                    }
                }
                Text(app.name)
                    .font(ClaudeTypography.bodySM)
                    .foregroundStyle(ClaudePalette.ink)
                    .lineLimit(1)
                Text(app.bundleIdentifier)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(ClaudePalette.mutedSoft)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 6)
                if app.isRunning {
                    Text("运行中")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(ClaudePalette.accentForeground)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(ClaudePalette.primary.opacity(0.1)))
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
    }

    private func refresh() {
        Task { @MainActor in
            let discovered = await FocusGuardService.discoverCandidateAppsAsync()
            // Keep already-selected apps visible even if they are no longer installed.
            let known = Set(discovered.map(\.bundleIdentifier))
            let missing = viewModel.distractionAppBundleIDs.filter { !known.contains($0) }.map {
                FocusGuardService.InstalledAppInfo(bundleIdentifier: $0, name: $0, appPath: nil, isRunning: false)
            }
            apps = discovered + missing
            loaded = true
        }
    }
}

/// Up to 5 short "15m 空档微行动" suggestions.
private struct GapMicroActionsEditor: View {
    @Environment(LabForgeViewModel.self) private var viewModel

    var body: some View {
        let actions = viewModel.gapMicroActions
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("15m 空档微行动")
                        .font(ClaudeTypography.titleSM)
                        .foregroundStyle(ClaudePalette.ink)
                    Text("实验间隙的碎片时间，点一下就开始 15 分钟专注（最多 5 条）")
                        .font(ClaudeTypography.bodySM)
                        .foregroundStyle(ClaudePalette.muted)
                }
                Spacer()
                Button("恢复默认") { viewModel.gapMicroActions = LabSettings.defaultGapMicroActions }
                    .buttonStyle(ClaudeTextButtonStyle())
            }
            ForEach(actions.indices, id: \.self) { index in
                HStack(spacing: 8) {
                    Text("\(index + 1)")
                        .font(ClaudeTypography.number(11, weight: .medium))
                        .foregroundStyle(ClaudePalette.mutedSoft)
                        .frame(width: 14)
                    TextField("例如：精读 1 篇论文摘要", text: binding(index))
                        .claudeTextField(height: 32)
                    Button {
                        var list = viewModel.gapMicroActions
                        guard list.indices.contains(index) else { return }
                        list.remove(at: index)
                        viewModel.gapMicroActions = list
                    } label: {
                        Image(systemName: "minus")
                    }
                    .buttonStyle(ClaudeIconButtonStyle(size: 26))
                }
            }
            if actions.count < LabForgeViewModel.maxGapMicroActions {
                Button {
                    viewModel.gapMicroActions = actions + [""]
                } label: {
                    Label("添加一条", systemImage: "plus")
                }
                .buttonStyle(ClaudeSecondaryButtonStyle(compact: true))
            }
        }
    }

    private func binding(_ index: Int) -> Binding<String> {
        Binding(
            get: { viewModel.gapMicroActions.indices.contains(index) ? viewModel.gapMicroActions[index] : "" },
            set: { newValue in
                var list = viewModel.gapMicroActions
                guard list.indices.contains(index) else { return }
                list[index] = String(newValue.prefix(40))
                viewModel.gapMicroActions = list
            })
    }
}
