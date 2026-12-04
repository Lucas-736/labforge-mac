import Foundation
import LabForgeCore

/// Auto macOS Focus (Do Not Disturb) through two user-installed Apple Shortcuts. The service calls,
/// task handles and lifecycle hooks live in `LabForgeViewModel.swift` because they touch private state.
extension LabForgeViewModel {

    var isSystemFocusAvailable: Bool { SystemFocusService.isAvailable }

    var autoSystemFocusEnabled: Bool {
        get { data.settings.autoSystemFocusEnabled }
        set { applyAutoSystemFocusEnabled(newValue) }
    }

    var focusOnShortcutName: String {
        get { data.settings.focusOnShortcutName }
        set { applyFocusShortcutName(newValue, kind: .turnOn) }
    }

    var focusOffShortcutName: String {
        get { data.settings.focusOffShortcutName }
        set { applyFocusShortcutName(newValue, kind: .turnOff) }
    }

    var isFocusOnShortcutInstalled: Bool { installedShortcuts.contains(focusOnShortcutName) }

    var isFocusOffShortcutInstalled: Bool { installedShortcuts.contains(focusOffShortcutName) }

    var isSystemFocusReady: Bool { isFocusOnShortcutInstalled && isFocusOffShortcutInstalled }

    func shortcutName(for kind: SystemFocusService.ShortcutKind) -> String {
        kind == .turnOn ? focusOnShortcutName : focusOffShortcutName
    }

    func isShortcutInstalled(_ kind: SystemFocusService.ShortcutKind) -> Bool {
        kind == .turnOn ? isFocusOnShortcutInstalled : isFocusOffShortcutInstalled
    }

    /// Installed shortcuts with the current selection kept first even when it is not installed yet.
    func shortcutPickerOptions(for kind: SystemFocusService.ShortcutKind) -> [String] {
        let current = shortcutName(for: kind)
        return [current] + installedShortcuts.filter { $0 != current }
    }

    /// Show the calm "勿扰中" pill next to the running timer.
    var showsSystemFocusPill: Bool { isActive && isSystemFocusActiveByLabForge }
}
