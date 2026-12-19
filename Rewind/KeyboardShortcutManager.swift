import AppKit
import Carbon
import Combine
import os.log

// MARK: - Keyboard Shortcut Manager

/// Registers the global "save clip" hotkey using the Carbon Events API and keeps
/// it in sync with the shortcut settings.
///
/// The Carbon handler holds an unretained pointer to this object, so the object
/// must stay alive until `invalidate()` has been called.
@MainActor
final class KeyboardShortcutManager: ObservableObject {

    // MARK: - Properties

    private let settings: RewindSettings
    private let onHotKey: () -> Void

    /// True when the enabled shortcut could not be registered with the system.
    @Published private(set) var registrationFailed = false

    /// While true the hotkey is unregistered, so the settings panel can record a
    /// new shortcut (including the current one) without triggering a save.
    var isSuspended = false {
        didSet {
            guard isSuspended != oldValue else { return }
            applyRegistration()
        }
    }

    private var requested: (enabled: Bool, keyCode: Int, modifiers: Int)?

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private var cancellables = Set<AnyCancellable>()

    private let logger = Logger(subsystem: "com.rewind.app", category: "KeyboardShortcut")

    private static let hotKeyID = EventHotKeyID(
        signature: OSType(0x5257_4E44), // "RWND"
        id: 1
    )

    // MARK: - Initialization

    init(settings: RewindSettings, onHotKey: @escaping () -> Void) {
        self.settings = settings
        self.onHotKey = onHotKey

        installEventHandler()

        // Re-register only when one of the three shortcut settings changes
        Publishers.CombineLatest3(
            settings.$keyboardShortcutEnabled,
            settings.$shortcutKeyCode,
            settings.$shortcutModifiers
        )
        .removeDuplicates { $0 == $1 }
        .sink { [weak self] enabled, keyCode, modifiers in
            self?.requested = (enabled, keyCode, modifiers)
            self?.applyRegistration()
        }
        .store(in: &cancellables)
    }

    /// Unregisters the hotkey and removes the event handler. Call before releasing.
    func invalidate() {
        cancellables.removeAll()
        unregisterHotKey()

        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
    }

    // MARK: - Registration

    private func installEventHandler() {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            hotKeyHandler,
            1,
            &eventType,
            Unmanaged.passUnretained(self).toOpaque(),
            &eventHandlerRef
        )

        if status != noErr {
            logger.error("Failed to install event handler: \(status)")
        }
    }

    private func applyRegistration() {
        unregisterHotKey()

        guard let requested, requested.enabled, !isSuspended else {
            registrationFailed = false
            return
        }

        let status = RegisterEventHotKey(
            UInt32(requested.keyCode),
            UInt32(requested.modifiers),
            Self.hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )

        registrationFailed = status != noErr
        if status == noErr {
            logger.info("Keyboard shortcut registered")
        } else {
            logger.error("Failed to register hotkey: \(status)")
        }
    }

    private func unregisterHotKey() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
    }

    // MARK: - Handler

    fileprivate func handleHotKeyPressed() {
        guard settings.keyboardShortcutEnabled, !isSuspended else { return }
        logger.debug("Hotkey pressed")
        onHotKey()
    }
}

// MARK: - C Callback Function

/// Carbon hotkey callback. `userData` is the unretained `KeyboardShortcutManager`.
private func hotKeyHandler(
    nextHandler: EventHandlerCallRef?,
    event: EventRef?,
    userData: UnsafeMutableRawPointer?
) -> OSStatus {
    var receivedID = EventHotKeyID()
    let status = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &receivedID
    )

    guard status == noErr, receivedID.id == 1, let userData else {
        return OSStatus(eventNotHandledErr)
    }

    let manager = Unmanaged<KeyboardShortcutManager>.fromOpaque(userData).takeUnretainedValue()
    Task { @MainActor in
        manager.handleHotKeyPressed()
    }

    return noErr
}
