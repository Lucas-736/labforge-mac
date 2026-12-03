import LabForgeCore
import SwiftUI

/// Reason-aware "是不是忘了点结束？" banner, shared by the dashboard and the menu bar popover.
struct SessionRecoveryBanner: View {
    @Environment(LabForgeViewModel.self) private var viewModel
    let prompt: SleepRecoveryPrompt
    var compact = false

    var body: some View {
        let endLabel = "按 \(LabForgeViewModel.timeString(prompt.sleepStart)) 收工"
        let away = LabForgeViewModel.awayText(max(prompt.awaySeconds, viewModel.now.timeIntervalSince(prompt.sleepStart)))
        HStack(alignment: .top, spacing: compact ? 10 : 16) {
            if !compact { GuardBannerIcon(symbol: LabForgeViewModel.recoverySymbol(prompt.reason)) }
            VStack(alignment: .leading, spacing: compact ? 6 : 4) {
                HStack(spacing: 6) {
                    if compact {
                        Image(systemName: LabForgeViewModel.recoverySymbol(prompt.reason))
                            .font(.system(size: 13, weight: .regular))
                            .foregroundStyle(ClaudePalette.accentForeground)
                    }
                    Text(LabForgeViewModel.recoveryTitle(prompt.reason))
                        .font(ClaudeTypography.serif(compact ? 16 : 18))
                        .tracking(-0.3)
                        .foregroundStyle(ClaudePalette.ink)
                }
                Text(LabForgeViewModel.recoveryDetail(prompt.reason, awayText: away, since: prompt.sleepStart))
                    .font(ClaudeTypography.bodySM)
                    .foregroundStyle(ClaudePalette.body)
                    .lineLimit(compact ? 3 : nil)
                    .fixedSize(horizontal: false, vertical: true)
                if compact {
                    VStack(spacing: 6) {
                        Button(endLabel, action: endAtSuggested)
                            .buttonStyle(ClaudePrimaryButtonStyle(fullWidth: true, height: 32))
                        HStack(spacing: 6) {
                            Button("保留全部计时", action: viewModel.keepSleepTime)
                                .buttonStyle(ClaudeSecondaryButtonStyle(fullWidth: true, height: 30, compact: true))
                            Button("手动改时间", action: viewModel.endSessionAndEditFromRecovery)
                                .buttonStyle(ClaudeSecondaryButtonStyle(fullWidth: true, height: 30, compact: true))
                        }
                    }
                    .padding(.top, 2)
                } else {
                    HStack(spacing: 8) {
                        Button(endLabel, action: endAtSuggested)
                            .buttonStyle(ClaudePrimaryButtonStyle(height: 30))
                        Button("保留全部计时", action: viewModel.keepSleepTime)
                            .buttonStyle(ClaudeSecondaryButtonStyle(compact: true))
                        Button("手动改时间", action: viewModel.endSessionAndEditFromRecovery)
                            .buttonStyle(ClaudeTextButtonStyle())
                            .padding(.leading, 6)
                    }
                    .padding(.top, 6)
                }
            }
            Spacer(minLength: 0)
        }
        .claudeCard(.soft, padding: compact ? 14 : 18)
    }

    private func endAtSuggested() {
        viewModel.endSessionAtSleepStart()
    }
}

/// Calm "已自动帮你收工" notice after the runaway guard closed a forgotten session.
struct AutoClosedNoticeBanner: View {
    @Environment(LabForgeViewModel.self) private var viewModel
    let notice: AutoClosedSessionNotice
    var compact = false

    var body: some View {
        HStack(alignment: .top, spacing: compact ? 10 : 16) {
            if !compact { GuardBannerIcon(symbol: "checkmark.seal") }
            VStack(alignment: .leading, spacing: compact ? 6 : 4) {
                HStack(spacing: 6) {
                    if compact {
                        Image(systemName: "checkmark.seal")
                            .font(.system(size: 13, weight: .regular))
                            .foregroundStyle(ClaudePalette.accentForeground)
                    }
                    Text("已自动帮你收工")
                        .font(ClaudeTypography.serif(compact ? 16 : 18))
                        .tracking(-0.3)
                        .foregroundStyle(ClaudePalette.ink)
                }
                Text("\(rangeText) · 记录 \(DurationFormatter.humanReadable(notice.endTime.timeIntervalSince(notice.startTime)))")
                    .font(ClaudeTypography.number(12.5, weight: .medium))
                    .foregroundStyle(ClaudePalette.ink)
                Text("\(LabForgeViewModel.autoCloseReasonText(notice.reason))，已按最后在场的时刻收工，多出来的时间没有算进去。")
                    .font(ClaudeTypography.bodySM)
                    .foregroundStyle(ClaudePalette.body)
                    .lineLimit(compact ? 3 : nil)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("微调结束时间", action: viewModel.adjustAutoClosedSession)
                        .buttonStyle(ClaudeSecondaryButtonStyle(compact: true))
                    Button("知道了", action: viewModel.dismissAutoClosedNotice)
                        .buttonStyle(ClaudeTextButtonStyle())
                        .padding(.leading, 6)
                }
                .padding(.top, compact ? 2 : 6)
            }
            Spacer(minLength: 0)
        }
        .claudeCard(.soft, padding: compact ? 14 : 18)
    }

    private var rangeText: String {
        let cal = viewModel.calendar
        func stamp(_ date: Date) -> String {
            let time = LabForgeViewModel.timeString(date)
            return cal.isDate(date, inSameDayAs: viewModel.now) ? time : "\(LabForgeViewModel.shortDate(date)) \(time)"
        }
        return "\(stamp(notice.startTime))–\(stamp(notice.endTime))"
    }
}

private struct GuardBannerIcon: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 18, weight: .regular))
            .foregroundStyle(ClaudePalette.accentForeground)
            .frame(width: 36, height: 36)
            .background(Circle().fill(ClaudePalette.canvas))
            .overlay(Circle().strokeBorder(ClaudePalette.hairline, lineWidth: 1))
    }
}
