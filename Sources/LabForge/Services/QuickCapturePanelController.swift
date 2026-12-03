import AppKit
import SwiftUI

/// Two calm, Claude-editorial floating panels used during focus sessions:
/// 1. the `⌃⌥⌘N` Quick Spark Note capture card (key-capable, takes keyboard focus), and
/// 2. the Gentle Focus Guard banner (non-activating, top-right, auto-dismisses after 12 s).
///
/// Neither panel needs Accessibility permission. Call `shutdown()` on app termination.
@MainActor
final class QuickCapturePanelController {

    static let bannerAutoDismissSeconds: Double = 12

    private var capturePanel: FloatingPanel?
    private var captureResignObserver: NSObjectProtocol?
    private var previousApp: NSRunningApplication?

    private var bannerPanel: FloatingPanel?
    private var bannerDismissTask: Task<Void, Never>?

    // MARK: - Quick Spark Note

    /// Shows (or re-focuses without clearing the draft) the capture card near the upper-center of
    /// the active screen. `onSubmit` receives trimmed, non-empty text and returns `nil` on success
    /// or a Chinese error message when saving failed (keeping the draft open).
    func showQuickCapture(preferredColorScheme: ColorScheme?, onSubmit: @escaping @MainActor (String) -> String?) {
        if let existing = capturePanel {
            existing.applyAppearance(preferredColorScheme)
            NSApp.activate()
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let frontmost = NSWorkspace.shared.frontmostApplication
        if frontmost?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previousApp = frontmost
        }

        let root = QuickCaptureCardView(
            onSubmit: { [weak self] text in
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else {
                    self?.dismissQuickCapture()
                    return nil
                }
                if let error = onSubmit(trimmed) { return error }
                self?.dismissQuickCapture()
                return nil
            },
            onCancel: { [weak self] in self?.dismissQuickCapture() }
        )
        .preferredColorScheme(preferredColorScheme)

        let panel = FloatingPanel(styleMask: [.borderless], canBecomeKey: true)
        panel.onCancel = { [weak self] in self?.dismissQuickCapture() }
        let size = panel.install(root, colorScheme: preferredColorScheme)
        panel.setFrameOrigin(Self.upperCenterOrigin(for: size, on: Self.activeScreen()))

        captureResignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: panel, queue: .main
        ) { [weak self] _ in
            // Delivered on the main queue.
            MainActor.assumeIsolated { self?.dismissQuickCapture() }
        }

        capturePanel = panel
        NSApp.activate()
        panel.fadeIn(makeKey: true)
    }

    /// Closes the capture card and, if LabForge is still frontmost, hands focus back to the app
    /// the user was in before. Safe to call repeatedly.
    func dismissQuickCapture() {
        guard capturePanel != nil else { return }
        closeQuickCapture()
        restorePreviousApp()
    }

    private func closeQuickCapture() {
        if let captureResignObserver {
            NotificationCenter.default.removeObserver(captureResignObserver)
            self.captureResignObserver = nil
        }
        capturePanel?.teardown()
        capturePanel = nil
    }

    private func restorePreviousApp() {
        defer { previousApp = nil }
        guard let previousApp, !previousApp.isTerminated,
              previousApp.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier
        else { return }
        NSApp.yieldActivation(to: previousApp)
        previousApp.activate(options: [])
    }

    // MARK: - Gentle Focus Guard banner

    /// Shows (or replaces) the top-right reminder banner without stealing focus.
    /// `onDismiss` fires for the `×` button and for the 12 s auto-dismiss, not for programmatic
    /// `dismissFocusGuardBanner()` / `shutdown()`.
    func showFocusGuardBanner(appName: String,
                              remainingText: String,
                              preferredColorScheme: ColorScheme?,
                              onReturnToWork: @escaping @MainActor () -> Void,
                              onPauseFocus: @escaping @MainActor () -> Void,
                              onDismiss: @escaping @MainActor () -> Void) {
        dismissFocusGuardBanner()

        let root = FocusGuardBannerView(
            appName: appName,
            remainingText: remainingText,
            onReturnToWork: { [weak self] in
                self?.dismissFocusGuardBanner()
                onReturnToWork()
            },
            onPauseFocus: { [weak self] in
                self?.dismissFocusGuardBanner()
                onPauseFocus()
            },
            onDismiss: { [weak self] in
                self?.dismissFocusGuardBanner()
                onDismiss()
            }
        )
        .preferredColorScheme(preferredColorScheme)

        let panel = FloatingPanel(styleMask: [.borderless, .nonactivatingPanel], canBecomeKey: false)
        panel.becomesKeyOnlyIfNeeded = true
        let size = panel.install(root, colorScheme: preferredColorScheme)
        panel.setFrameOrigin(Self.topRightOrigin(for: size, on: Self.activeScreen()))
        bannerPanel = panel
        panel.fadeIn(makeKey: false)

        bannerDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.bannerAutoDismissSeconds))
            guard !Task.isCancelled, let self else { return }
            self.bannerDismissTask = nil
            self.dismissFocusGuardBanner()
            onDismiss()
        }
    }

    /// Closes the banner and cancels its auto-dismiss timer. Safe to call repeatedly.
    func dismissFocusGuardBanner() {
        bannerDismissTask?.cancel()
        bannerDismissTask = nil
        bannerPanel?.teardown()
        bannerPanel = nil
    }

    func shutdown() {
        closeQuickCapture()
        previousApp = nil
        dismissFocusGuardBanner()
    }

    // MARK: - Geometry

    private static func activeScreen() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens.first
    }

    private static func upperCenterOrigin(for size: NSSize, on screen: NSScreen?) -> NSPoint {
        guard let visible = screen?.visibleFrame else { return .zero }
        return NSPoint(x: visible.midX - size.width / 2,
                       y: visible.maxY - visible.height * 0.2 - size.height)
    }

    private static func topRightOrigin(for size: NSSize, on screen: NSScreen?) -> NSPoint {
        guard let visible = screen?.visibleFrame else { return .zero }
        // The SwiftUI root already carries `FloatingPanel.shadowInset` of transparent margin.
        let margin = max(0, 16 - FloatingPanel.shadowInset)
        return NSPoint(x: visible.maxX - size.width - margin,
                       y: visible.maxY - size.height - margin)
    }
}

// MARK: - Panel

/// Borderless, transparent floating panel hosting a SwiftUI card.
private final class FloatingPanel: NSPanel {

    /// Transparent margin around the card so the whisper-subtle SwiftUI shadow is not clipped.
    static let shadowInset: CGFloat = 12

    var onCancel: (@MainActor () -> Void)?
    private let allowsKey: Bool

    init(styleMask: NSWindow.StyleMask, canBecomeKey: Bool) {
        allowsKey = canBecomeKey
        super.init(contentRect: .zero, styleMask: styleMask, backing: .buffered, defer: true)
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isFloatingPanel = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovableByWindowBackground = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    func applyAppearance(_ colorScheme: ColorScheme?) {
        switch colorScheme {
        case .light: appearance = NSAppearance(named: .aqua)
        case .dark: appearance = NSAppearance(named: .darkAqua)
        default: appearance = nil
        }
    }

    /// Hosts `root`, applies the explicit appearance (so adaptive `ClaudePalette` colors resolve to
    /// the chosen theme) and returns the fitted panel size.
    func install<Root: View>(_ root: Root, colorScheme: ColorScheme?) -> NSSize {
        applyAppearance(colorScheme)
        let hosting = FirstMouseHostingView(rootView: AnyView(root.padding(Self.shadowInset)))
        let size = hosting.fittingSize
        hosting.frame = NSRect(origin: .zero, size: size)
        contentView = hosting
        setContentSize(size)
        return size
    }

    func fadeIn(makeKey: Bool) {
        alphaValue = 0
        if makeKey { makeKeyAndOrderFront(nil) } else { orderFrontRegardless() }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = 1
        }
    }

    func teardown() {
        onCancel = nil
        orderOut(nil)
        contentView = nil
    }
}

/// Lets the first click on a non-key (non-activating) panel hit the SwiftUI buttons directly.
private final class FirstMouseHostingView: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// MARK: - Shared chrome

/// Warm card surface, 1px hairline, 16pt radius, whisper-subtle shadow.
private struct PanelCardChrome: ViewModifier {
    var fill: Color = ClaudePalette.surfaceCard

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: ClaudeRadius.xl, style: .continuous)
        return content
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(ClaudePalette.hairline, lineWidth: 1))
            .clipShape(shape)
            .shadow(color: Color.black.opacity(0.08), radius: 10, x: 0, y: 4)
    }
}

private struct CompactPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(ClaudeTypography.caption)
            .foregroundStyle(isEnabled ? ClaudePalette.onPrimary : ClaudePalette.muted)
            .padding(.horizontal, 14)
            .frame(minHeight: 30)
            .background(
                RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous)
                    .fill(isEnabled
                          ? (configuration.isPressed ? ClaudePalette.primaryActive : ClaudePalette.primary)
                          : ClaudePalette.primaryDisabled)
            )
            .contentShape(RoundedRectangle(cornerRadius: ClaudeRadius.md, style: .continuous))
    }
}

// MARK: - Quick capture card

private struct QuickCaptureCardView: View {
    let onSubmit: @MainActor (String) -> String?
    let onCancel: @MainActor () -> Void

    @State private var text = ""
    @State private var errorMessage: String?
    @FocusState private var focused: Bool

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: ClaudeSpacing.sm) {
            HStack(spacing: 6) {
                LabForgeMarkView(size: 12)
                Text("闪念便条 · \(GlobalHotKeyService.quickCaptureShortcutLabel)")
                    .claudeEyebrow(ClaudePalette.accentForeground)
            }

            HStack(spacing: ClaudeSpacing.xs) {
                TextField("", text: $text, prompt: Text("先记下来，等这轮专注结束再处理……")
                    .foregroundStyle(ClaudePalette.mutedSoft))
                    .textFieldStyle(.plain)
                    .font(ClaudeTypography.serif(17))
                    .tracking(-0.2)
                    .foregroundStyle(ClaudePalette.ink)
                    .focused($focused)
                    .onSubmit(submit)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 42)
                    .modifier(ClaudeFieldChrome(isFocused: focused))

                Button("存入", action: submit)
                    .buttonStyle(CompactPrimaryButtonStyle())
                    .disabled(trimmed.isEmpty)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(ClaudeTypography.caption)
                    .foregroundStyle(ClaudePalette.error)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else {
                Text("↩ 存入并继续专注 · Esc 关闭")
                    .font(ClaudeTypography.caption)
                    .foregroundStyle(ClaudePalette.mutedSoft)
            }
        }
        .padding(ClaudeSpacing.lg)
        .frame(width: 480, alignment: .leading)
        .modifier(PanelCardChrome())
        .onChange(of: text) { _, _ in errorMessage = nil }
        .onExitCommand { onCancel() }
        .onAppear {
            Task { @MainActor in focused = true }
        }
    }

    private func submit() {
        errorMessage = onSubmit(text)
    }
}

// MARK: - Focus guard banner

private struct FocusGuardBannerView: View {
    let appName: String
    let remainingText: String
    let onReturnToWork: @MainActor () -> Void
    let onPauseFocus: @MainActor () -> Void
    let onDismiss: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: ClaudeSpacing.sm) {
            HStack(alignment: .center, spacing: 6) {
                Circle()
                    .fill(ClaudePalette.primary)
                    .frame(width: 6, height: 6)
                Text("正在专注 · 还剩 \(remainingText)")
                    .font(ClaudeTypography.caption.monospacedDigit())
                    .foregroundStyle(ClaudePalette.muted)
                Spacer(minLength: ClaudeSpacing.xs)
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .medium))
                        .frame(width: 22, height: 22)
                        .contentShape(Circle())
                }
                .buttonStyle(ClaudeTextButtonStyle(color: ClaudePalette.mutedSoft))
                .accessibilityLabel("关闭")
            }

            Text("刚切到 \(appName)，要回到正事吗？")
                .claudeDisplay(17, tracking: -0.3)
                .foregroundStyle(ClaudePalette.ink)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: ClaudeSpacing.xs) {
                Button("回到正事", action: onReturnToWork)
                    .buttonStyle(CompactPrimaryButtonStyle())
                Button("暂停休息", action: onPauseFocus)
                    .buttonStyle(ClaudeSecondaryButtonStyle(compact: true))
            }
        }
        .padding(.horizontal, ClaudeSpacing.md + 2)
        .padding(.vertical, ClaudeSpacing.md)
        .frame(width: 320, alignment: .leading)
        .modifier(PanelCardChrome())
    }
}
