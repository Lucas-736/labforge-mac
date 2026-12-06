import LabForgeCore
import SwiftUI

// MARK: - Spacing & radii (DESIGN.md)

enum IOSClaudeSpacing {
    static let xxs: CGFloat = 4
    static let xs: CGFloat = 8
    static let sm: CGFloat = 12
    static let md: CGFloat = 16
    static let lg: CGFloat = 24
    static let xl: CGFloat = 32
    static let xxl: CGFloat = 48
    /// Horizontal page gutter on iPhone.
    static let page: CGFloat = 20
}

enum IOSClaudeRadius {
    static let xs: CGFloat = 4
    static let sm: CGFloat = 6
    static let md: CGFloat = 8
    static let lg: CGFloat = 12
    static let xl: CGFloat = 16
}

// MARK: - Brand mark

/// LabForge mark: an editorial 8-spoke spark echoing Claude's radial spike glyph.
struct IOSSparkMarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let r = min(rect.width, rect.height) / 2
        var path = Path()
        for i in 0..<8 {
            let angle = Double(i) * .pi / 4 - .pi / 2
            let isLong = i % 2 == 0
            let length = r * (isLong ? 1.0 : 0.62)
            let halfWidth = r * (isLong ? 0.13 : 0.11)
            let dir = CGPoint(x: cos(angle), y: sin(angle))
            let normal = CGPoint(x: -dir.y, y: dir.x)
            let base = r * 0.10
            let tip = CGPoint(x: c.x + dir.x * length, y: c.y + dir.y * length)
            let b1 = CGPoint(x: c.x + dir.x * base + normal.x * halfWidth, y: c.y + dir.y * base + normal.y * halfWidth)
            let b2 = CGPoint(x: c.x + dir.x * base - normal.x * halfWidth, y: c.y + dir.y * base - normal.y * halfWidth)
            path.move(to: c)
            path.addLine(to: b1)
            path.addQuadCurve(to: tip, control: CGPoint(x: c.x + dir.x * length * 0.55 + normal.x * halfWidth * 0.55,
                                                        y: c.y + dir.y * length * 0.55 + normal.y * halfWidth * 0.55))
            path.addQuadCurve(to: b2, control: CGPoint(x: c.x + dir.x * length * 0.55 - normal.x * halfWidth * 0.55,
                                                       y: c.y + dir.y * length * 0.55 - normal.y * halfWidth * 0.55))
            path.closeSubpath()
        }
        path.addEllipse(in: CGRect(x: c.x - r * 0.16, y: c.y - r * 0.16, width: r * 0.32, height: r * 0.32))
        return path
    }
}

struct IOSLabForgeMarkView: View {
    var size: CGFloat = 22
    var color: Color = IOSClaudePalette.primary

    var body: some View {
        IOSSparkMarkShape()
            .fill(color)
            .frame(width: size, height: size)
            .accessibilityLabel("LabForge")
    }
}

// MARK: - Buttons

/// `button-primary`: coral fill, white text, 8pt radius; ≥ 48pt tall for comfortable thumb reach.
struct IOSClaudePrimaryButtonStyle: ButtonStyle {
    var fullWidth = true
    var height: CGFloat = 48
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: IOSClaudeRadius.md, style: .continuous)
        return configuration.label
            .font(IOSClaudeTypography.button)
            .foregroundStyle(isEnabled ? IOSClaudePalette.onPrimary : IOSClaudePalette.muted)
            .padding(.horizontal, 20)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: height)
            .background(shape.fill(isEnabled
                                   ? (configuration.isPressed ? IOSClaudePalette.primaryActive : IOSClaudePalette.primary)
                                   : IOSClaudePalette.primaryDisabled))
            .contentShape(shape)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// `button-secondary`: canvas fill, ink text, 1pt hairline border.
struct IOSClaudeSecondaryButtonStyle: ButtonStyle {
    var fullWidth = false
    var height: CGFloat = 44
    var compact = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: IOSClaudeRadius.md, style: .continuous)
        return configuration.label
            .font(compact ? IOSClaudeTypography.caption : IOSClaudeTypography.titleSM)
            .foregroundStyle(isEnabled ? IOSClaudePalette.ink : IOSClaudePalette.mutedSoft)
            .padding(.horizontal, compact ? 12 : 18)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: compact ? 34 : height)
            .background(shape.fill(configuration.isPressed ? IOSClaudePalette.surfaceCard : IOSClaudePalette.canvas))
            .overlay(shape.strokeBorder(IOSClaudePalette.hairline, lineWidth: 1))
            .contentShape(shape)
    }
}

/// Quiet text button (coral foreground).
struct IOSClaudeTextButtonStyle: ButtonStyle {
    var color: Color = IOSClaudePalette.accentForeground

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(IOSClaudeTypography.titleSM)
            .foregroundStyle(color.opacity(configuration.isPressed ? 0.6 : 1))
            .frame(minHeight: 36)
            .contentShape(Rectangle())
    }
}

// MARK: - Cards

enum IOSClaudeCardSurface {
    case card      // surface-card, soft border (feature-card)
    case canvas    // canvas + hairline
    case soft      // surface-soft + hairline
    case dark      // fixed surface-dark
}

struct IOSClaudeCardModifier: ViewModifier {
    var surface: IOSClaudeCardSurface = .canvas
    var padding: CGFloat = 20
    var radius: CGFloat = IOSClaudeRadius.lg

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(border, lineWidth: 1))
    }

    private var fill: Color {
        switch surface {
        case .card: return IOSClaudePalette.surfaceCard
        case .canvas: return IOSClaudePalette.canvas
        case .soft: return IOSClaudePalette.surfaceSoft
        case .dark: return IOSClaudePalette.surfaceDark
        }
    }

    private var border: Color {
        switch surface {
        case .card: return IOSClaudePalette.hairline.opacity(0.6)
        case .canvas, .soft: return IOSClaudePalette.hairline
        case .dark: return Color.clear
        }
    }
}

extension View {
    func claudeCard(_ surface: IOSClaudeCardSurface = .canvas, padding: CGFloat = 20,
                    radius: CGFloat = IOSClaudeRadius.lg) -> some View {
        modifier(IOSClaudeCardModifier(surface: surface, padding: padding, radius: radius))
    }

    /// Warm canvas page background that also extends under the bars.
    func claudePageBackground() -> some View {
        self
            .scrollContentBackground(.hidden)
            .background(IOSClaudePalette.canvas.ignoresSafeArea())
    }
}

/// Card title row: sans title + optional muted subtitle + trailing accessory.
struct IOSClaudeCardHeader<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    var systemImage: String? = nil
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(IOSClaudePalette.accentForeground)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(IOSClaudeTypography.titleMD)
                    .foregroundStyle(IOSClaudePalette.ink)
                if let subtitle {
                    Text(subtitle)
                        .font(IOSClaudeTypography.bodySM)
                        .foregroundStyle(IOSClaudePalette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            trailing()
        }
    }
}

extension IOSClaudeCardHeader where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil, systemImage: String? = nil) {
        self.init(title: title, subtitle: subtitle, systemImage: systemImage) { EmptyView() }
    }
}

/// Serif page header used at the top of each tab.
struct IOSClaudePageHeader<Trailing: View>: View {
    let eyebrow: String
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 6) {
                Text(eyebrow).claudeEyebrow(IOSClaudePalette.accentForeground)
                Text(title)
                    .claudeDisplay(30)
                    .foregroundStyle(IOSClaudePalette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle {
                    Text(subtitle)
                        .font(IOSClaudeTypography.bodySM)
                        .foregroundStyle(IOSClaudePalette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            trailing()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension IOSClaudePageHeader where Trailing == EmptyView {
    init(eyebrow: String, title: String, subtitle: String? = nil) {
        self.init(eyebrow: eyebrow, title: title, subtitle: subtitle) { EmptyView() }
    }
}

// MARK: - Badges

/// `badge-pill` (surface-card) or `badge-coral` (primary fill, uppercase caption).
struct IOSClaudeBadgePill: View {
    enum Style { case neutral, coral, amber, outline, success, error }

    let text: String
    var systemImage: String? = nil
    var style: Style = .neutral

    var body: some View {
        HStack(spacing: 5) {
            if let systemImage {
                Image(systemName: systemImage).font(.system(size: 11, weight: .medium))
            }
            Text(text)
                .font(style == .coral ? IOSClaudeTypography.captionUppercase : IOSClaudeTypography.caption)
                .tracking(style == .coral ? 1.0 : 0)
        }
        .lineLimit(1)
        .foregroundStyle(foreground)
        .padding(.horizontal, 11)
        .padding(.vertical, 5)
        .background(Capsule().fill(background))
        .overlay(Capsule().strokeBorder(style == .outline ? IOSClaudePalette.hairline : Color.clear, lineWidth: 1))
    }

    private var foreground: Color {
        switch style {
        case .neutral, .outline: return IOSClaudePalette.ink
        case .coral: return IOSClaudePalette.onPrimary
        case .amber: return IOSClaudePalette.adaptive(0x6B4513, 0xF3D09E)
        case .success: return IOSClaudePalette.adaptive(0x2F6B3C, 0xA8DDB4)
        case .error: return IOSClaudePalette.error
        }
    }

    private var background: Color {
        switch style {
        case .neutral: return IOSClaudePalette.surfaceCard
        case .coral: return IOSClaudePalette.primary
        case .amber: return IOSClaudePalette.accentAmber.opacity(0.28)
        case .outline: return Color.clear
        case .success: return IOSClaudePalette.success.opacity(0.18)
        case .error: return IOSClaudePalette.error.opacity(0.12)
        }
    }
}

/// Streak flame badge.
struct IOSStreakFlameBadge: View {
    let streak: Int
    var lit: Bool = true

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "flame.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(lit ? IOSClaudePalette.primary : IOSClaudePalette.mutedSoft)
            Text("\(streak) 天")
                .font(IOSClaudeTypography.number(13, weight: .medium))
                .foregroundStyle(IOSClaudePalette.ink)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(IOSClaudePalette.surfaceCard))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("连续打卡 \(streak) 天")
    }
}

// MARK: - Progress

struct IOSClaudeProgressBar: View {
    var value: Double
    var height: CGFloat = 8
    var fill: Color = IOSClaudePalette.primary
    var track: Color = IOSClaudePalette.surfaceCreamStrong

    var body: some View {
        let v = value.isFinite ? min(max(value, 0), 1) : 0
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(track)
                Capsule()
                    .fill(fill)
                    .frame(width: v > 0 ? max(height, geo.size.width * v) : 0)
            }
        }
        .frame(height: height)
        .animation(.easeOut(duration: 0.35), value: v)
        .accessibilityValue("\(Int(v * 100))%")
    }
}

/// Peak 4 Hours: the daily target split into 4 blocks that fill up in order.
struct IOSPeakHoursBlocksBar: View {
    var fractions: [Double]
    var height: CGFloat = 10

    var body: some View {
        let blocks = fractions.isEmpty ? [0, 0, 0, 0] : fractions
        HStack(spacing: 5) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, raw in
                let value = raw.isFinite ? min(max(raw, 0), 1) : 0
                GeometryReader { geo in
                    let shape = RoundedRectangle(cornerRadius: min(height / 2, IOSClaudeRadius.sm), style: .continuous)
                    ZStack(alignment: .leading) {
                        shape.fill(IOSClaudePalette.surfaceCreamStrong)
                        shape.fill(value >= 1 ? IOSClaudePalette.primary : IOSClaudePalette.primary.opacity(0.82))
                            .frame(width: value > 0 ? max(height * 0.8, geo.size.width * value) : 0)
                    }
                }
                .frame(height: height)
            }
        }
        .animation(.easeOut(duration: 0.35), value: blocks)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("巅峰 4 小时进度")
        .accessibilityValue("已点亮 \(blocks.filter { $0 >= 1 }.count) / \(blocks.count) 格")
    }
}

// MARK: - Misc

struct IOSClaudeDivider: View {
    var color: Color = IOSClaudePalette.hairline
    var body: some View {
        Rectangle().fill(color).frame(height: 1)
    }
}

/// KPI tile: muted label, monospaced value, optional caption.
struct IOSClaudeStatTile: View {
    let label: String
    let value: String
    var caption: String? = nil
    var systemImage: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(IOSClaudePalette.accentForeground)
                }
                Text(label)
                    .font(IOSClaudeTypography.caption)
                    .foregroundStyle(IOSClaudePalette.muted)
                    .lineLimit(1)
            }
            Text(value)
                .font(IOSClaudeTypography.statValue)
                .foregroundStyle(IOSClaudePalette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            if let caption {
                Text(caption)
                    .font(IOSClaudeTypography.bodySM)
                    .foregroundStyle(IOSClaudePalette.mutedSoft)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .claudeCard(.card, padding: 16)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Categories

/// Calm editorial category pill: 6pt warm dot + title on a soft surface with a hairline border.
struct IOSCategoryChip: View {
    let category: SessionCategory
    var isSelected: Bool = false
    var compact = false

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(IOSClaudePalette.category(category))
                .frame(width: 7, height: 7)
            if !compact {
                Image(systemName: category.symbolName)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(isSelected ? IOSClaudePalette.ink : IOSClaudePalette.muted)
            }
            Text(category.title)
                .font(compact ? .system(size: 11.5, weight: .medium) : IOSClaudeTypography.caption)
                .foregroundStyle(isSelected ? IOSClaudePalette.ink : IOSClaudePalette.body)
        }
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, compact ? 9 : 12)
        .padding(.vertical, compact ? 4 : 8)
        .background(Capsule().fill(isSelected ? IOSClaudePalette.surfaceCard : IOSClaudePalette.surfaceSoft))
        .overlay(Capsule().strokeBorder(isSelected ? IOSClaudePalette.primary.opacity(0.55) : IOSClaudePalette.hairline,
                                        lineWidth: 1))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("分类：\(category.title)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Horizontally scrollable strip of selectable categories.
struct IOSCategoryStrip: View {
    @Binding var selection: SessionCategory
    var onSelect: (() -> Void)? = nil

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(SessionCategory.allCases) { category in
                    Button {
                        selection = category
                        onSelect?()
                    } label: {
                        IOSCategoryChip(category: category, isSelected: selection == category)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 2)
        }
    }
}

/// Calm pill strip for `FocusTimerMode.presets` (15m · 25m · 45m · 自由), full-width and thumb friendly.
struct IOSFocusModeStrip: View {
    @Binding var selection: FocusTimerMode
    var onSelect: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 8) {
            ForEach(FocusTimerMode.presets, id: \.self) { mode in
                pill(mode)
            }
        }
    }

    private func pill(_ mode: FocusTimerMode) -> some View {
        let isSelected = selection == mode
        let shape = Capsule()
        return Button {
            selection = mode
            onSelect?()
        } label: {
            Text(mode.minutes.map { "\($0)m" } ?? "自由")
                .font(IOSClaudeTypography.titleSM.monospacedDigit())
                .foregroundStyle(isSelected ? IOSClaudePalette.ink : IOSClaudePalette.muted)
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 40)
                .background(shape.fill(isSelected ? IOSClaudePalette.surfaceCard : Color.clear))
                .overlay(shape.strokeBorder(isSelected ? IOSClaudePalette.primary.opacity(0.55) : IOSClaudePalette.hairline,
                                            lineWidth: 1))
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(mode.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .animation(.easeOut(duration: 0.15), value: isSelected)
    }
}

/// Muted quadrant pill: tiny tone dot + "Q2 巅峰主战场".
struct IOSQuadrantBadge: View {
    let quadrant: EisenhowerQuadrant

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(IOSClaudePalette.quadrant(quadrant)).frame(width: 6, height: 6)
            Text("Q\(quadrant.sortOrder + 1) \(quadrant.shortTitle)")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(IOSClaudePalette.muted)
        }
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(IOSClaudePalette.surfaceSoft))
    }
}

/// Round completion toggle.
struct IOSClaudeCheckCircle: View {
    let isOn: Bool
    var size: CGFloat = 22

    var body: some View {
        ZStack {
            Circle()
                .strokeBorder(isOn ? IOSClaudePalette.primary : IOSClaudePalette.mutedSoft, lineWidth: 1.5)
            if isOn {
                Circle().fill(IOSClaudePalette.primary).padding(3)
                Image(systemName: "checkmark")
                    .font(.system(size: size * 0.42, weight: .bold))
                    .foregroundStyle(IOSClaudePalette.onPrimary)
            }
        }
        .frame(width: size, height: size)
        .contentShape(Circle())
        .accessibilityLabel(isOn ? "已完成" : "未完成")
    }
}

/// Calm celebratory callout once today's core work (or Peak 4 Hours) is done.
struct IOSGuiltFreePlayBanner: View {
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "sparkles")
                .font(.system(size: 15, weight: .regular))
                .foregroundStyle(IOSClaudePalette.accentForeground)
                .frame(width: 34, height: 34)
                .background(Circle().fill(IOSClaudePalette.canvas))
                .overlay(Circle().strokeBorder(IOSClaudePalette.hairline, lineWidth: 1))
            VStack(alignment: .leading, spacing: 4) {
                Text("今日正事已赢")
                    .claudeDisplay(19, tracking: -0.3)
                    .foregroundStyle(IOSClaudePalette.ink)
                Text("剩下时间安心去打游戏或看小说，零负罪感。休息也是科研的一部分。")
                    .font(IOSClaudeTypography.bodySM)
                    .foregroundStyle(IOSClaudePalette.body)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: IOSClaudeRadius.lg, style: .continuous).fill(IOSClaudePalette.surfaceCard))
        .overlay(RoundedRectangle(cornerRadius: IOSClaudeRadius.lg, style: .continuous)
            .strokeBorder(IOSClaudePalette.primary.opacity(0.28), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }
}

/// Soft inline notice banner with an icon, title, detail and optional actions.
struct IOSNoticeBanner<Actions: View>: View {
    let systemImage: String
    let title: String
    var detail: String? = nil
    var tint: Color = IOSClaudePalette.accentForeground
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: systemImage)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(tint)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(IOSClaudePalette.canvas))
                    .overlay(Circle().strokeBorder(IOSClaudePalette.hairline, lineWidth: 1))
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(IOSClaudeTypography.titleSM)
                        .foregroundStyle(IOSClaudePalette.ink)
                    if let detail {
                        Text(detail)
                            .font(IOSClaudeTypography.bodySM)
                            .foregroundStyle(IOSClaudePalette.body)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            actions()
        }
        .claudeCard(.soft, padding: 16)
    }
}

extension IOSNoticeBanner where Actions == EmptyView {
    init(systemImage: String, title: String, detail: String? = nil, tint: Color = IOSClaudePalette.accentForeground) {
        self.init(systemImage: systemImage, title: title, detail: detail, tint: tint) { EmptyView() }
    }
}

// MARK: - Toast

/// Transient feedback message shown at the top of the screen.
struct IOSToastMessage: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable { case success, info, error }
    let id = UUID()
    let text: String
    let kind: Kind
}

struct IOSToastBanner: View {
    let message: IOSToastMessage
    var onDismiss: () -> Void = {}

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
                .padding(.top, 1)
            Text(message.text)
                .font(IOSClaudeTypography.bodySM)
                .foregroundStyle(IOSClaudePalette.ink)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: IOSClaudeRadius.lg, style: .continuous).fill(IOSClaudePalette.surfaceSoft))
        .overlay(RoundedRectangle(cornerRadius: IOSClaudeRadius.lg, style: .continuous)
            .strokeBorder(IOSClaudePalette.hairline, lineWidth: 1))
        .shadow(color: Color.black.opacity(0.06), radius: 12, x: 0, y: 4)
        .padding(.horizontal, 16)
        .contentShape(Rectangle())
        .onTapGesture(perform: onDismiss)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isStaticText)
    }

    private var symbol: String {
        switch message.kind {
        case .success: return "checkmark.circle.fill"
        case .info: return "info.circle.fill"
        case .error: return "exclamationmark.triangle.fill"
        }
    }

    private var tint: Color {
        switch message.kind {
        case .success: return IOSClaudePalette.primary
        case .info: return IOSClaudePalette.accentAmber
        case .error: return IOSClaudePalette.error
        }
    }
}

// MARK: - Form styling

extension View {
    /// Warm list row background used inside `Form` / `List`.
    func claudeRow() -> some View {
        self.listRowBackground(IOSClaudePalette.surfaceSoft)
    }
}
