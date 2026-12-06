import SwiftUI

/// Typography tokens from `DESIGN.md`, tuned for iPhone / iPad reading distance.
///
/// - Display (headlines, page titles, quotes): native serif at weight 400 — never bold — with subtle
///   negative tracking (see `IOSClaudeTracking`).
/// - UI (headings, labels, body, buttons): humanist system sans at `.regular` / `.medium`.
/// - Numbers (live timers, stats): `.monospacedDigit()`.
enum IOSClaudeTypography {

    // MARK: Display — serif, weight 400

    static func serif(_ size: CGFloat) -> Font {
        .system(size: size, weight: .regular, design: .serif)
    }

    static let displayXL = serif(40)
    static let displayLG = serif(34)
    static let displayMD = serif(28)
    static let displaySM = serif(24)
    /// Serif for quotes inside cards.
    static let quote = serif(18)

    // MARK: UI — humanist sans

    static let titleLG = Font.system(size: 20, weight: .medium)
    static let titleMD = Font.system(size: 17, weight: .medium)
    static let titleSM = Font.system(size: 15, weight: .medium)
    static let bodyMD = Font.system(size: 15, weight: .regular)
    static let bodySM = Font.system(size: 13.5, weight: .regular)
    static let caption = Font.system(size: 12.5, weight: .medium)
    static let captionUppercase = Font.system(size: 11, weight: .medium)
    static let button = Font.system(size: 16, weight: .medium)

    // MARK: Numbers — monospaced digits

    static func number(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight).monospacedDigit()
    }

    /// Hero live timer: light sans with tabular figures.
    static let heroTimer = Font.system(size: 60, weight: .light).monospacedDigit()
    static let statValue = Font.system(size: 24, weight: .regular).monospacedDigit()
}

/// Negative letter-spacing paired with display sizes (DESIGN.md: -0.3 to -1.5).
enum IOSClaudeTracking {
    static let displayXL: CGFloat = -1.2
    static let displayLG: CGFloat = -0.9
    static let displayMD: CGFloat = -0.6
    static let displaySM: CGFloat = -0.3
    static let quote: CGFloat = -0.3
    static let captionUppercase: CGFloat = 1.5
}

extension View {
    /// Serif display text at weight 400 with the matching negative tracking.
    func claudeDisplay(_ size: CGFloat, tracking: CGFloat? = nil) -> some View {
        let resolved: CGFloat
        if let tracking {
            resolved = tracking
        } else if size >= 38 {
            resolved = IOSClaudeTracking.displayXL
        } else if size >= 32 {
            resolved = IOSClaudeTracking.displayLG
        } else if size >= 26 {
            resolved = IOSClaudeTracking.displayMD
        } else {
            resolved = IOSClaudeTracking.displaySM
        }
        return self.font(IOSClaudeTypography.serif(size)).tracking(resolved)
    }

    /// Uppercase caption (eyebrows, section tags).
    func claudeEyebrow(_ color: Color = IOSClaudePalette.muted) -> some View {
        self.font(IOSClaudeTypography.captionUppercase)
            .tracking(IOSClaudeTracking.captionUppercase)
            .textCase(.uppercase)
            .foregroundStyle(color)
    }
}
