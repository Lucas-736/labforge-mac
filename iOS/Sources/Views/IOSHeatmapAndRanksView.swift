import LabForgeCore
import SwiftUI

/// 「洞察」: 365-day heatmap, streak & weekly progress, calm observations, rank and badges.
struct IOSHeatmapAndRanksView: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: IOSClaudeSpacing.lg) {
                    IOSClaudePageHeader(eyebrow: "Insights · 洞察", title: "慢慢累积的科研年轮",
                                        subtitle: "每一格都是你认真对待过的一天。")
                    IOSHeatmapCard()
                    IOSInsightsStatsCard()
                    IOSCalmObservationsCard()
                    IOSRankHeroCard()
                    IOSBadgesGrid()
                    Button {
                        viewModel.isReportSheetPresented = true
                    } label: {
                        Label("生成今日科研战报海报", systemImage: "photo.on.rectangle.angled")
                    }
                    .buttonStyle(IOSClaudePrimaryButtonStyle(height: 52))
                }
                .padding(.horizontal, IOSClaudeSpacing.page)
                .padding(.top, IOSClaudeSpacing.xs)
                .padding(.bottom, IOSClaudeSpacing.xxl)
            }
            .refreshable { await viewModel.pullToRefreshSync() }
            .claudePageBackground()
            .navigationBarTitleDisplayMode(.inline)
            .claudeNavigationChrome()
        }
    }
}

// MARK: - Heatmap

private struct IOSHeatmapCard: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel
    @State private var selectedID: String?

    private let cell: CGFloat = 13
    private let gap: CGFloat = 3
    private static let weekdayLabels = ["一", "", "三", "", "五", "", "日"]

    var body: some View {
        let days = viewModel.heatmapDays
        let grid = HeatmapBuilder.buildWeeksGrid(days: days, calendar: viewModel.weekCalendar)
        let selected = days.first { $0.id == selectedID } ?? days.last
        VStack(alignment: .leading, spacing: 14) {
            IOSClaudeCardHeader(title: "365 天科研热力图",
                                subtitle: "近一年 \(days.filter { $0.totalSeconds > 0 }.count) 天有专注 · 左右滑动查看",
                                systemImage: "square.grid.3x3.fill")
            HStack(alignment: .top, spacing: gap) {
                VStack(spacing: gap) {
                    Color.clear.frame(width: 12, height: 12)
                    ForEach(0..<7, id: \.self) { row in
                        Text(Self.weekdayLabels[row])
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(IOSClaudePalette.mutedSoft)
                            .frame(width: 12, height: cell)
                    }
                }
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: gap) {
                            ForEach(grid.indices, id: \.self) { column in
                                weekColumn(grid[column], highlightedID: selected?.id)
                                    .id(column)
                            }
                        }
                        .padding(.trailing, 2)
                    }
                    .onAppear { proxy.scrollTo(grid.count - 1, anchor: .trailing) }
                }
            }
            legend
            if let selected { detail(selected) }
        }
        .claudeCard(.canvas)
    }

    private func weekColumn(_ week: [HeatmapDay?], highlightedID: String?) -> some View {
        VStack(spacing: gap) {
            Text(monthLabel(week))
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(IOSClaudePalette.mutedSoft)
                .fixedSize()
                .frame(width: cell, height: 12, alignment: .leading)
            ForEach(0..<7, id: \.self) { row in
                if let day = week[row] {
                    let isSelected = day.id == highlightedID
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(IOSClaudePalette.heatmap(level: day.intensityLevel))
                        .frame(width: cell, height: cell)
                        .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .strokeBorder(isSelected ? IOSClaudePalette.ink : Color.clear, lineWidth: 1.2))
                        .contentShape(Rectangle())
                        .onTapGesture {
                            selectedID = day.id
                            viewModel.play(.selection)
                        }
                        .accessibilityLabel("\(LabForgeIOSViewModel.shortDate(day.date)) \(DurationFormatter.humanReadable(day.totalSeconds))")
                } else {
                    Color.clear.frame(width: cell, height: cell)
                }
            }
        }
    }

    /// Month label on the first column that contains the 1st–7th of a month.
    private func monthLabel(_ week: [HeatmapDay?]) -> String {
        guard let first = week.compactMap({ $0 }).first else { return "" }
        let calendar = viewModel.calendar
        let day = calendar.component(.day, from: first.date)
        guard day <= 7 else { return "" }
        return "\(calendar.component(.month, from: first.date))月"
    }

    private var legend: some View {
        HStack(spacing: 4) {
            Text("少").font(IOSClaudeTypography.captionUppercase).foregroundStyle(IOSClaudePalette.mutedSoft)
            ForEach(0...4, id: \.self) { level in
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(IOSClaudePalette.heatmap(level: level))
                    .frame(width: 11, height: 11)
            }
            Text("多").font(IOSClaudeTypography.captionUppercase).foregroundStyle(IOSClaudePalette.mutedSoft)
            Spacer()
            Text("满格 = 达成每日目标")
                .font(IOSClaudeTypography.captionUppercase)
                .foregroundStyle(IOSClaudePalette.mutedSoft)
        }
    }

    private func detail(_ day: HeatmapDay) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(LabForgeIOSViewModel.chineseDate(day.date))
                    .font(IOSClaudeTypography.caption)
                    .foregroundStyle(IOSClaudePalette.muted)
                Text(day.totalSeconds > 0 ? "\(DurationFormatter.humanReadable(day.totalSeconds)) · \(day.sessionCount) 段"
                                          : "这一天还没有记录")
                    .font(IOSClaudeTypography.number(15, weight: .medium))
                    .foregroundStyle(IOSClaudePalette.ink)
                if !day.goalSummary.isEmpty {
                    Text("目标：\(day.goalSummary)")
                        .font(IOSClaudeTypography.bodySM)
                        .foregroundStyle(IOSClaudePalette.body)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            Button("补录这一天") { viewModel.requestBackfill(on: day.date) }
                .buttonStyle(IOSClaudeSecondaryButtonStyle(compact: true))
        }
        .claudeCard(.soft, padding: 14, radius: IOSClaudeRadius.lg)
    }
}

// MARK: - Stats & weekly

private struct IOSInsightsStatsCard: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel

    var body: some View {
        let streak = viewModel.streak
        let rank = viewModel.rankProgress
        let week = viewModel.weeklyProgress
        let breakdown = viewModel.categoryBreakdown
        VStack(alignment: .leading, spacing: IOSClaudeSpacing.md) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                IOSClaudeStatTile(label: "当前连续", value: "\(streak.currentStreak) 天",
                                  caption: streak.isCheckedInToday ? "今天已打卡" : "今天还没开始", systemImage: "flame")
                IOSClaudeStatTile(label: "最长连续", value: "\(streak.longestStreak) 天", systemImage: "trophy")
                IOSClaudeStatTile(label: "累计科研", value: String(format: "%.1f h", rank.totalHours), systemImage: "hourglass")
                IOSClaudeStatTile(label: "活跃天数", value: "\(streak.totalActiveDays) 天", systemImage: "calendar")
            }

            VStack(alignment: .leading, spacing: 14) {
                IOSClaudeCardHeader(title: "本周进度", subtitle: weekSubtitle(week), systemImage: "chart.bar")
                progressRow(title: "专注时长",
                            value: "\(DurationFormatter.shortHours(week.totalSeconds)) / \(DurationFormatter.shortHours(week.targetSeconds))",
                            progress: week.progress)
                progressRow(title: "专注天数", value: "\(week.activeDays) / \(week.weeklyFocusDaysTarget) 天",
                            progress: week.focusDaysProgress, fill: IOSClaudePalette.accentAmber)
            }
            .claudeCard(.canvas)

            VStack(alignment: .leading, spacing: 12) {
                IOSClaudeCardHeader(title: "近 \(InsightsEngine.observationWindowDays) 天投入分布", systemImage: "circle.grid.cross")
                if breakdown.isEmpty {
                    Text("开始专注后，这里会显示时间都花在了哪里。")
                        .font(IOSClaudeTypography.bodySM)
                        .foregroundStyle(IOSClaudePalette.muted)
                }
                ForEach(breakdown) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Circle().fill(IOSClaudePalette.category(item.category)).frame(width: 7, height: 7)
                            Text(item.category.title)
                                .font(IOSClaudeTypography.bodySM)
                                .foregroundStyle(IOSClaudePalette.body)
                            Spacer()
                            Text("\(DurationFormatter.humanReadable(item.totalSeconds)) · \(Int((item.percentage * 100).rounded()))%")
                                .font(IOSClaudeTypography.number(12.5, weight: .medium))
                                .foregroundStyle(IOSClaudePalette.muted)
                        }
                        IOSClaudeProgressBar(value: item.percentage, height: 6, fill: IOSClaudePalette.category(item.category))
                    }
                }
            }
            .claudeCard(.canvas)
        }
    }

    private func weekSubtitle(_ week: InsightsEngine.WeeklyProgress) -> String {
        if week.remainingSeconds <= 0 { return "本周目标已达成，节奏很稳。" }
        return "离本周目标还差 \(DurationFormatter.humanReadable(week.remainingSeconds))，还需 \(week.remainingFocusDays) 个专注日。"
    }

    private func progressRow(title: String, value: String, progress: Double,
                             fill: Color = IOSClaudePalette.primary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(IOSClaudeTypography.bodySM).foregroundStyle(IOSClaudePalette.body)
                Spacer()
                Text(value).font(IOSClaudeTypography.number(13, weight: .medium)).foregroundStyle(IOSClaudePalette.ink)
            }
            IOSClaudeProgressBar(value: progress, fill: fill)
        }
    }
}

// MARK: - Calm observations

private struct IOSCalmObservationsCard: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel

    var body: some View {
        let observations = viewModel.calmObservations
        if !observations.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                IOSClaudeCardHeader(title: "温和观察", subtitle: "只是描述，不做评判。", systemImage: "leaf")
                ForEach(observations) { item in
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: item.symbolName)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(IOSClaudePalette.accentForeground)
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(IOSClaudePalette.canvas))
                            .overlay(Circle().strokeBorder(IOSClaudePalette.hairline, lineWidth: 1))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title)
                                .font(IOSClaudeTypography.titleSM)
                                .foregroundStyle(IOSClaudePalette.ink)
                            Text(item.detail)
                                .font(IOSClaudeTypography.bodySM)
                                .foregroundStyle(IOSClaudePalette.body)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .claudeCard(.soft)
        }
    }
}

// MARK: - Rank

private struct IOSRankHeroCard: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel

    var body: some View {
        let progress = viewModel.rankProgress
        let rank = progress.currentRank
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: rank.symbolName)
                    .font(.system(size: 22, weight: .regular))
                    .foregroundStyle(IOSClaudePalette.primary)
                    .frame(width: 52, height: 52)
                    .background(Circle().fill(IOSClaudePalette.surfaceDarkElevated))
                VStack(alignment: .leading, spacing: 4) {
                    Text("科研段位 · \(rank.englishSubtitle)").claudeEyebrow(IOSClaudePalette.onDarkSoft)
                    Text(rank.title)
                        .claudeDisplay(28)
                        .foregroundStyle(IOSClaudePalette.onDark)
                }
            }
            Text(rank.motto)
                .font(IOSClaudeTypography.quote)
                .italic()
                .foregroundStyle(IOSClaudePalette.onDark.opacity(0.9))
                .fixedSize(horizontal: false, vertical: true)
            if let next = progress.nextRank {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("距「\(next.title)」")
                            .font(IOSClaudeTypography.bodySM)
                            .foregroundStyle(IOSClaudePalette.onDarkSoft)
                        Spacer()
                        Text(String(format: "还差 %.1f h", progress.hoursToNextRank))
                            .font(IOSClaudeTypography.number(13, weight: .medium))
                            .foregroundStyle(IOSClaudePalette.onDark)
                    }
                    IOSClaudeProgressBar(value: progress.progressToNext, track: IOSClaudePalette.surfaceDarkElevated)
                }
            } else {
                Text("已到达最高段位，继续保持你的节奏。")
                    .font(IOSClaudeTypography.bodySM)
                    .foregroundStyle(IOSClaudePalette.onDarkSoft)
            }
        }
        .claudeCard(.dark, padding: 22, radius: IOSClaudeRadius.xl)
    }
}

// MARK: - Badges

private struct IOSBadgesGrid: View {
    @Environment(LabForgeIOSViewModel.self) private var viewModel

    var body: some View {
        let badges = viewModel.badges
        VStack(alignment: .leading, spacing: 12) {
            IOSClaudeCardHeader(title: "成就徽章",
                                subtitle: "已解锁 \(badges.filter(\.isUnlocked).count) / \(badges.count)",
                                systemImage: "rosette")
                .padding(.horizontal, 4)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(badges) { badge in
                    IOSBadgeTile(badge: badge)
                }
            }
        }
    }
}

private struct IOSBadgeTile: View {
    let badge: AchievementBadge

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: badge.symbolName)
                .font(.system(size: 17, weight: .regular))
                .foregroundStyle(badge.isUnlocked ? IOSClaudePalette.onPrimary : IOSClaudePalette.mutedSoft)
                .frame(width: 40, height: 40)
                .background(Circle().fill(badge.isUnlocked ? IOSClaudePalette.primary : IOSClaudePalette.surfaceCreamStrong))
            VStack(alignment: .leading, spacing: 3) {
                Text(badge.title)
                    .font(IOSClaudeTypography.titleSM)
                    .foregroundStyle(badge.isUnlocked ? IOSClaudePalette.ink : IOSClaudePalette.body)
                    .lineLimit(1)
                Text(badge.isUnlocked ? badge.subtitle : badge.requirement)
                    .font(IOSClaudeTypography.bodySM)
                    .foregroundStyle(IOSClaudePalette.muted)
                    .lineLimit(2, reservesSpace: true)
            }
            if badge.isUnlocked {
                Text(badge.unlockedDate.map { "解锁于 \(LabForgeIOSViewModel.shortDate($0))" } ?? "已解锁")
                    .font(IOSClaudeTypography.captionUppercase)
                    .foregroundStyle(IOSClaudePalette.accentForeground)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    IOSClaudeProgressBar(value: badge.progress, height: 5)
                    Text(badge.progressText)
                        .font(IOSClaudeTypography.number(11.5))
                        .foregroundStyle(IOSClaudePalette.mutedSoft)
                        .lineLimit(1)
                }
            }
        }
        .claudeCard(badge.isUnlocked ? .card : .canvas, padding: 14)
        .accessibilityElement(children: .combine)
    }
}
