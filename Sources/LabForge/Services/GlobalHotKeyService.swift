import Carbon
import Foundation

/// Permissionless system-wide hotkeys via Carbon `RegisterEventHotKey`:
/// - `⌃⌥⌘L` (id 1) — check in / check out
/// - `⌃⌥⌘N` (id 2) — Quick Capture spark note
///
/// Carbon hotkeys are delivered through the application event target on the main thread and do
/// not require Accessibility permission (unlike `NSEvent.addGlobalMonitorForEvents`).
///
/// Both hotkeys share one `EventHandlerRef` installed on `GetApplicationEventTarget()`, which
/// dispatches by `EventHotKeyID.id`. The handler is installed lazily on the first registration and
/// removed only once both hotkeys are unregistered (or in `shutdown()`).
///
/// The C callback is a non-capturing closure; the service is handed over as an unretained
/// `userData` pointer. Because the pointer is unretained, the owner must call `shutdown()` before
/// releasing the service — the view model does this in `shutdown()`.
@MainActor
final class GlobalHotKeyService {

    static let shortcutLabel = "⌃⌥⌘L"
    static let quickCaptureShortcutLabel = "⌃⌥⌘N"

    /// `'LBFG'`
    nonisolated private static let signature: OSType = 0x4C42_4647
    nonisolated private static let checkInIdentifier: UInt32 = 1
    nonisolated private static let quickCaptureIdentifier: UInt32 = 2

    private(set) var isRegistered = false
    private(set) var isQuickCaptureRegistered = false

    private var checkInHotKeyRef: EventHotKeyRef?
    private var quickCaptureHotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private var checkInHandler: (@MainActor () -> Void)?
    private var quickCaptureHandler: (@MainActor () -> Void)?

    // MARK: - Check-in hotkey (⌃⌥⌘L)

    /// Registers `⌃⌥⌘L`. Calling again while registered just swaps the handler.
    /// Returns `false` if the shortcut could not be registered (e.g. taken by another app).
    @discardableResult
    func register(handler: @escaping @MainActor () -> Void) -> Bool {
        checkInHandler = handler
        if isRegistered { return true }
        guard let ref = registerHotKey(keyCode: kVK_ANSI_L, identifier: Self.checkInIdentifier) else {
            checkInHandler = nil
            return false
        }
        checkInHotKeyRef = ref
        isRegistered = true
        return true
    }

    /// Unregisters `⌃⌥⌘L`. Leaves `⌃⌥⌘N` untouched. Safe to call repeatedly.
    func unregister() {
        if let checkInHotKeyRef {
            UnregisterEventHotKey(checkInHotKeyRef)
            self.checkInHotKeyRef = nil
        }
        checkInHandler = nil
        isRegistered = false
        removeEventHandlerIfIdle()
    }

    // MARK: - Quick Capture hotkey (⌃⌥⌘N)

    /// Registers `⌃⌥⌘N`. Calling again while registered just swaps the handler.
    /// Returns `false` if the shortcut could not be registered (e.g. taken by another app).
    @discardableResult
    func registerQuickCapture(handler: @escaping @MainActor () -> Void) -> Bool {
        quickCaptureHandler = handler
        if isQuickCaptureRegistered { return true }
        guard let ref = registerHotKey(keyCode: kVK_ANSI_N, identifier: Self.quickCaptureIdentifier) else {
            quickCaptureHandler = nil
            return false
        }
        quickCaptureHotKeyRef = ref
        isQuickCaptureRegistered = true
        return true
    }

    /// Unregisters `⌃⌥⌘N`. Leaves `⌃⌥⌘L` untouched. Safe to call repeatedly.
    func unregisterQuickCapture() {
        if let quickCaptureHotKeyRef {
            UnregisterEventHotKey(quickCaptureHotKeyRef)
            self.quickCaptureHotKeyRef = nil
        }
        quickCaptureHandler = nil
        isQuickCaptureRegistered = false
        removeEventHandlerIfIdle()
    }

    /// Unregisters both hotkeys and removes the shared event handler.
    func shutdown() {
        unregister()
        unregisterQuickCapture()
    }

    // MARK: - Shared Carbon plumbing

    private func registerHotKey(keyCode: Int, identifier: UInt32) -> EventHotKeyRef? {
        guard installEventHandlerIfNeeded() else { return nil }
        var registeredRef: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(keyCode),
                                         UInt32(controlKey | optionKey | cmdKey),
                                         EventHotKeyID(signature: Self.signature, id: identifier),
                                         GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &registeredRef)
        guard status == noErr, let registeredRef else {
            removeEventHandlerIfIdle()
            return nil
        }
        return registeredRef
    }

    private func installEventHandlerIfNeeded() -> Bool {
        if eventHandlerRef != nil { return true }
        var installedHandler: EventHandlerRef?
        let userData = Unmanaged.passUnretained(self).toOpaque()
        let status = Self.installHandler(on: GetApplicationEventTarget(), userData: userData,
                                         installedHandler: &installedHandler)
        guard status == noErr, let installedHandler else { return false }
        eventHandlerRef = installedHandler
        return true
    }

    /// Removes the shared handler only when neither hotkey is registered any more.
    private func removeEventHandlerIfIdle() {
        guard checkInHotKeyRef == nil, quickCaptureHotKeyRef == nil, let eventHandlerRef else { return }
        RemoveEventHandler(eventHandlerRef)
        self.eventHandlerRef = nil
    }

    nonisolated private static func installHandler(on target: EventTargetRef?, userData: UnsafeMutableRawPointer,
                                                   installedHandler: inout EventHandlerRef?) -> OSStatus {
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        return InstallEventHandler(target, { _, event, userData -> OSStatus in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(event,
                                           EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID),
                                           nil,
                                           MemoryLayout<EventHotKeyID>.size,
                                           nil,
                                           &hotKeyID)
            guard status == noErr,
                  hotKeyID.signature == GlobalHotKeyService.signature,
                  hotKeyID.id == GlobalHotKeyService.checkInIdentifier
                    || hotKeyID.id == GlobalHotKeyService.quickCaptureIdentifier else {
                return OSStatus(eventNotHandledErr)
            }
            // Carbon dispatches application-target events on the main thread.
            let address = UInt(bitPattern: userData)
            let identifier = hotKeyID.id
            MainActor.assumeIsolated {
                guard let pointer = UnsafeMutableRawPointer(bitPattern: address) else { return }
                Unmanaged<GlobalHotKeyService>.fromOpaque(pointer).takeUnretainedValue().fire(identifier: identifier)
            }
            return noErr
        }, 1, &eventType, userData, &installedHandler)
    }

    private func fire(identifier: UInt32) {
        switch identifier {
        case Self.checkInIdentifier: checkInHandler?()
        case Self.quickCaptureIdentifier: quickCaptureHandler?()
        default: break
        }
    }
}
