import LabForgeCore
import SwiftUI

/// Root of the iOS app: five tabs, the global toast, the spark celebration and app-wide sheets.
struct IOSRootTabView: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel

    var body: some View {
        @Bindable var vm = viewModel
        TabView(selection: $vm.selectedTab) {
            tab(.today) { IOSTodayView() }
            tab(.plan) { IOSPlanView() }
            tab(.insights) { IOSHeatmapAndRanksView() }
            tab(.history) { IOSHistoryView() }
            tab(.settings) { IOSSettingsView() }
        }
        .background(IOSClaudePalette.canvas.ignoresSafeArea())
        .overlay {
            IOSSparkCelebrationView(trigger: viewModel.celebration)
                .ignoresSafeArea()
        }
        .overlay(alignment: .top) {
            if let toast = viewModel.toast {
                IOSToastBanner(message: toast) { viewModel.dismissToast() }
                    .padding(.top, 6)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .id(toast.id)
            }
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.86), value: viewModel.toast)
        .sheet(isPresented: $vm.isReportSheetPresented) {
            IOSReportCardSheet().environment(viewModel)
        }
        .sheet(isPresented: $vm.isShutdownSheetPresented) {
            IOSShutdownRitualSheet().environment(viewModel)
        }
        .sheet(isPresented: $vm.isSparkCapturePresented) {
            IOSQuickSparkSheet().environment(viewModel)
        }
    }

    private func tab<Content: View>(_ tab: IOSTab, @ViewBuilder content: () -> Content) -> some View {
        content()
            .tabItem { Label(tab.title, systemImage: tab.symbol) }
            .tag(tab)
            .toolbarBackground(IOSClaudePalette.canvas, for: .tabBar)
            .toolbarBackground(.visible, for: .tabBar)
    }
}

// MARK: - Shared view helpers (iOS views)

/// Warm text input: canvas fill, 1pt hairline, 8pt radius (`text-input`).
struct IOSClaudeInputModifier: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: IOSClaudeRadius.md, style: .continuous)
        return content
            .font(IOSClaudeTypography.bodyMD)
            .foregroundStyle(IOSClaudePalette.ink)
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .background(shape.fill(IOSClaudePalette.canvas))
            .overlay(shape.strokeBorder(IOSClaudePalette.hairline, lineWidth: 1))
    }
}

extension View {
    func claudeInput() -> some View { modifier(IOSClaudeInputModifier()) }

    /// Warm navigation bar for every `NavigationStack` (tabs and sheets).
    func claudeNavigationChrome() -> some View {
        self
            .toolbarBackground(IOSClaudePalette.canvas, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
    }

    /// Standard sheet surface.
    func claudeSheetChrome() -> some View {
        self
            .presentationBackground(IOSClaudePalette.canvas)
            .presentationDragIndicator(.visible)
    }
}

/// Uppercase eyebrow above a group of cards.
struct IOSSectionLabel: View {
    let text: String
    var body: some View {
        Text(text)
            .claudeEyebrow()
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Toggle row with a title and an optional muted explanation.
struct IOSClaudeToggleRow: View {
    let title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            IOSRowLabel(title: title, subtitle: subtitle)
        }
        .tint(IOSClaudePalette.primary)
    }
}

/// Title + optional subtitle used by settings / editor rows.
struct IOSRowLabel: View {
    let title: String
    var subtitle: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(IOSClaudeTypography.bodyMD)
                .foregroundStyle(IOSClaudePalette.ink)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(IOSClaudeTypography.bodySM)
                    .foregroundStyle(IOSClaudePalette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Field caption above an input.
struct IOSFieldCaption: View {
    let text: String
    var body: some View {
        Text(text)
            .font(IOSClaudeTypography.caption)
            .foregroundStyle(IOSClaudePalette.muted)
    }
}

/// Inline error line (sheets).
struct IOSInlineError: View {
    let message: String
    var body: some View {
        Label(message, systemImage: "exclamationmark.triangle")
            .font(IOSClaudeTypography.bodySM)
            .foregroundStyle(IOSClaudePalette.error)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Small source badge for a hard event (manual / Apple Calendar / ICS timetable).
struct IOSHardEventSourceBadge: View {
    let event: HardEvent

    var body: some View {
        switch event.source {
        case .manual:
            IOSClaudeBadgePill(text: "手动", systemImage: "square.and.pencil", style: .outline)
        case .systemCalendar:
            IOSClaudeBadgePill(text: event.calendarTitle.isEmpty ? "Apple 日历" : event.calendarTitle,
                               systemImage: "calendar", style: .neutral)
        case .icsSubscription:
            IOSClaudeBadgePill(text: event.calendarTitle.isEmpty ? "课表" : event.calendarTitle,
                               systemImage: "link", style: .amber)
        }
    }
}

/// One hard-event row: time column, title, location and source badge.
struct IOSHardEventRow: View {
    let event: HardEvent
    let now: Date

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                if event.isAllDay {
                    Text("全天").font(IOSClaudeTypography.number(14, weight: .medium))
                } else {
                    Text(LabForgeIOSViewModel.timeString(event.startTime))
                        .font(IOSClaudeTypography.number(14, weight: .medium))
                    Text(LabForgeIOSViewModel.timeString(event.endTime))
                        .font(IOSClaudeTypography.number(12))
                        .foregroundStyle(IOSClaudePalette.mutedSoft)
                }
            }
            .foregroundStyle(IOSClaudePalette.ink)
            .frame(width: 48, alignment: .leading)

            RoundedRectangle(cornerRadius: 1)
                .fill(event.isOngoing(at: now) ? IOSClaudePalette.primary : IOSClaudePalette.hairline)
                .frame(width: 2)

            VStack(alignment: .leading, spacing: 5) {
                Text(event.trimmedTitle.isEmpty ? "（无标题）" : event.trimmedTitle)
                    .font(IOSClaudeTypography.titleSM)
                    .foregroundStyle(event.isPast(at: now) ? IOSClaudePalette.muted : IOSClaudePalette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                if !event.location.isEmpty {
                    Label(event.location, systemImage: "mappin.and.ellipse")
                        .font(IOSClaudeTypography.bodySM)
                        .foregroundStyle(IOSClaudePalette.muted)
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    IOSHardEventSourceBadge(event: event)
                    if event.isOngoing(at: now) {
                        IOSClaudeBadgePill(text: "进行中", style: .success)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(Rectangle())
    }
}

extension LabForgeIOSViewModel {
    /// "09:30–10:15".
    static func timeRange(_ start: Date, _ end: Date) -> String {
        "\(timeString(start))–\(timeString(end))"
    }
}
