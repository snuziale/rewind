import AppKit
import Carbon.HIToolbox
import Combine

/// How sharp the recording is, traded against CPU, memory and file size.
enum CaptureQuality: String, CaseIterable, Sendable {
    /// One pixel per point: half the linear resolution of a Retina display.
    case standard
    /// Every pixel the display renders.
    case high
    /// Every pixel, at twice the bitrate.
    case maximum

    /// Whether to capture the display's backing pixels rather than its points.
    var usesNativeResolution: Bool {
        self != .standard
    }

    /// Bits per pixel per second for the HEVC buffer.
    var bufferBitsPerPixel: Double {
        self == .maximum ? 5.0 : 2.5
    }

    /// Bits per pixel per second for the exported H.264 clip.
    var exportBitsPerPixel: Double {
        self == .maximum ? 8.0 : 4.0
    }
}

/// Video codec of saved clips.
enum ClipFormat: String, CaseIterable, Sendable {
    /// The buffered video copied as is: near-instant and lossless.
    case hevc
    /// Re-encoded for players that cannot read HEVC: slow at high resolutions.
    case h264
}

/// User settings for Rewind, persisted in UserDefaults.
///
/// Every setting is `@Published`, so components subscribe to exactly the keys they
/// care about (`settings.$clipDuration`, ...) rather than to all defaults changes.
@MainActor
final class RewindSettings: ObservableObject {

    static let shared = RewindSettings()

    // MARK: - Constants

    static let minDuration: Double = 5.0
    static let maxDuration: Double = 60.0
    static let supportedFrameRates = [10, 15, 24, 30]
    /// Extra seconds kept in the buffer beyond the clip duration.
    static let bufferHeadroom: Double = 5.0

    private enum Key {
        static let clipDuration = "clipDuration"
        static let keyboardShortcutEnabled = "keyboardShortcutEnabled"
        static let saveLocation = "saveLocation"
        static let customSavePath = "customSavePath"
        static let selectedDisplayID = "selectedDisplayID"
        static let captureFrameRate = "captureFrameRate"
        static let captureQuality = "captureQuality"
        static let clipFormat = "clipFormat"
        static let shortcutKeyCode = "shortcutKeyCode"
        static let shortcutModifiers = "shortcutModifiers"
    }

    private let defaults: UserDefaults

    // MARK: - Settings

    /// Length of a saved clip in seconds.
    @Published var clipDuration: Double {
        didSet { defaults.set(clipDuration, forKey: Key.clipDuration) }
    }

    @Published var keyboardShortcutEnabled: Bool {
        didSet { defaults.set(keyboardShortcutEnabled, forKey: Key.keyboardShortcutEnabled) }
    }

    /// "Desktop", "Documents", "Downloads" or "Custom".
    @Published var saveLocation: String {
        didSet { defaults.set(saveLocation, forKey: Key.saveLocation) }
    }

    @Published var customSavePath: String {
        didSet { defaults.set(customSavePath, forKey: Key.customSavePath) }
    }

    /// CGDirectDisplayID of the display to record; 0 = automatic (primary display).
    @Published var selectedDisplayID: Int {
        didSet { defaults.set(selectedDisplayID, forKey: Key.selectedDisplayID) }
    }

    /// Capture rate in frames per second; one of `supportedFrameRates`.
    @Published var captureFrameRate: Int {
        didSet { defaults.set(captureFrameRate, forKey: Key.captureFrameRate) }
    }

    @Published var captureQuality: CaptureQuality {
        didSet { defaults.set(captureQuality.rawValue, forKey: Key.captureQuality) }
    }

    @Published var clipFormat: ClipFormat {
        didSet { defaults.set(clipFormat.rawValue, forKey: Key.clipFormat) }
    }

    /// Carbon virtual key code of the global shortcut.
    @Published var shortcutKeyCode: Int {
        didSet { defaults.set(shortcutKeyCode, forKey: Key.shortcutKeyCode) }
    }

    /// Carbon modifier mask of the global shortcut.
    @Published var shortcutModifiers: Int {
        didSet { defaults.set(shortcutModifiers, forKey: Key.shortcutModifiers) }
    }

    // MARK: - Initialization

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        let storedDuration = defaults.object(forKey: Key.clipDuration) as? Double ?? 10.0
        clipDuration = min(max(storedDuration, Self.minDuration), Self.maxDuration)

        keyboardShortcutEnabled = defaults.object(forKey: Key.keyboardShortcutEnabled) as? Bool ?? true
        saveLocation = defaults.string(forKey: Key.saveLocation) ?? "Desktop"
        customSavePath = defaults.string(forKey: Key.customSavePath) ?? ""
        selectedDisplayID = max(defaults.object(forKey: Key.selectedDisplayID) as? Int ?? 0, 0)

        let storedFrameRate = defaults.object(forKey: Key.captureFrameRate) as? Int ?? 30
        captureFrameRate = Self.supportedFrameRates.contains(storedFrameRate) ? storedFrameRate : 30

        captureQuality = defaults.string(forKey: Key.captureQuality).flatMap(CaptureQuality.init) ?? .high

        clipFormat = defaults.string(forKey: Key.clipFormat).flatMap(ClipFormat.init) ?? .hevc

        shortcutKeyCode = defaults.object(forKey: Key.shortcutKeyCode) as? Int ?? kVK_ANSI_R
        shortcutModifiers = defaults.object(forKey: Key.shortcutModifiers) as? Int ?? (cmdKey | shiftKey)
    }

    // MARK: - Derived Values

    /// How much video the frame store should keep for the current clip duration.
    var bufferDuration: Double {
        clipDuration + Self.bufferHeadroom
    }

    /// Directory clips are saved to.
    var saveURL: URL {
        switch saveLocation {
        case "Documents":
            return Self.directory(.documentDirectory)
        case "Downloads":
            return Self.directory(.downloadsDirectory)
        case "Custom" where !customSavePath.isEmpty:
            return URL(fileURLWithPath: customSavePath)
        default:
            return Self.directory(.desktopDirectory)
        }
    }

    private static func directory(_ directory: FileManager.SearchPathDirectory) -> URL {
        FileManager.default.urls(for: directory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
    }

    // MARK: - Shortcut Display

    /// Display keys for the shortcut badge, e.g. ["⇧", "⌘", "R"]
    var shortcutDisplayKeys: [String] {
        var keys: [String] = []
        let mods = shortcutModifiers
        if mods & controlKey != 0 { keys.append("⌃") }
        if mods & optionKey != 0 { keys.append("⌥") }
        if mods & shiftKey != 0 { keys.append("⇧") }
        if mods & cmdKey != 0 { keys.append("⌘") }
        keys.append(Self.keyCodeToString(shortcutKeyCode))
        return keys
    }

    /// Compact string for menu items, e.g. "⇧⌘R"
    var shortcutMenuString: String {
        shortcutDisplayKeys.joined()
    }

    /// Convert NSEvent modifier flags to a Carbon modifier mask
    nonisolated static func nsModifiersToCarbonModifiers(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var carbon: UInt32 = 0
        if flags.contains(.command) { carbon |= UInt32(cmdKey) }
        if flags.contains(.shift) { carbon |= UInt32(shiftKey) }
        if flags.contains(.option) { carbon |= UInt32(optionKey) }
        if flags.contains(.control) { carbon |= UInt32(controlKey) }
        return carbon
    }

    /// Convert a Carbon virtual key code to a display string
    nonisolated static func keyCodeToString(_ keyCode: Int) -> String {
        keyNames[keyCode] ?? layoutCharacter(for: keyCode) ?? "Key \(keyCode)"
    }

    /// Whether a key can be used as the global shortcut. Function keys work on
    /// their own; every other key needs ⌘, ⌃ or ⌥ so it doesn't hijack typing.
    nonisolated static func isValidShortcut(keyCode: Int, modifiers: Int) -> Bool {
        if functionKeyCodes.contains(keyCode) { return true }
        return modifiers & (cmdKey | controlKey | optionKey) != 0
    }

    private nonisolated static let functionKeyCodes: Set<Int> = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
        kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20
    ]

    /// Character a key produces on the current keyboard layout, for keys that are
    /// not in `keyNames`.
    private nonisolated static func layoutCharacter(for keyCode: Int) -> String? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return nil
        }
        let layoutData = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data

        var deadKeyState: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = layoutData.withUnsafeBytes { bytes -> OSStatus in
            guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else {
                return OSStatus(paramErr)
            }
            return UCKeyTranslate(
                layout,
                UInt16(keyCode),
                UInt16(kUCKeyActionDisplay),
                0,
                UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysBit),
                &deadKeyState,
                characters.count,
                &length,
                &characters
            )
        }
        guard status == noErr, length > 0 else { return nil }

        let string = String(utf16CodeUnits: characters, count: length).uppercased()
        let printable = string.unicodeScalars.allSatisfy {
            !CharacterSet.controlCharacters.contains($0) && !CharacterSet.whitespacesAndNewlines.contains($0)
        }
        return printable ? string : nil
    }

    private nonisolated static let keyNames: [Int: String] = [
        // Letters
        kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D",
        kVK_ANSI_E: "E", kVK_ANSI_F: "F", kVK_ANSI_G: "G", kVK_ANSI_H: "H",
        kVK_ANSI_I: "I", kVK_ANSI_J: "J", kVK_ANSI_K: "K", kVK_ANSI_L: "L",
        kVK_ANSI_M: "M", kVK_ANSI_N: "N", kVK_ANSI_O: "O", kVK_ANSI_P: "P",
        kVK_ANSI_Q: "Q", kVK_ANSI_R: "R", kVK_ANSI_S: "S", kVK_ANSI_T: "T",
        kVK_ANSI_U: "U", kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X",
        kVK_ANSI_Y: "Y", kVK_ANSI_Z: "Z",
        // Numbers
        kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3",
        kVK_ANSI_4: "4", kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7",
        kVK_ANSI_8: "8", kVK_ANSI_9: "9",
        // Function keys
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4",
        kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8",
        kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16",
        kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
        // Keypad
        kVK_ANSI_Keypad0: "Num 0", kVK_ANSI_Keypad1: "Num 1", kVK_ANSI_Keypad2: "Num 2",
        kVK_ANSI_Keypad3: "Num 3", kVK_ANSI_Keypad4: "Num 4", kVK_ANSI_Keypad5: "Num 5",
        kVK_ANSI_Keypad6: "Num 6", kVK_ANSI_Keypad7: "Num 7", kVK_ANSI_Keypad8: "Num 8",
        kVK_ANSI_Keypad9: "Num 9", kVK_ANSI_KeypadDecimal: "Num .", kVK_ANSI_KeypadPlus: "Num +",
        kVK_ANSI_KeypadMinus: "Num -", kVK_ANSI_KeypadMultiply: "Num *", kVK_ANSI_KeypadDivide: "Num /",
        kVK_ANSI_KeypadEquals: "Num =", kVK_ANSI_KeypadEnter: "Num ↩", kVK_ANSI_KeypadClear: "Clear",
        // Special keys
        kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥",
        kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_Escape: "⎋",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        // Punctuation
        kVK_ANSI_Minus: "-", kVK_ANSI_Equal: "=",
        kVK_ANSI_LeftBracket: "[", kVK_ANSI_RightBracket: "]",
        kVK_ANSI_Backslash: "\\", kVK_ANSI_Semicolon: ";", kVK_ANSI_Quote: "'",
        kVK_ANSI_Comma: ",", kVK_ANSI_Period: ".", kVK_ANSI_Slash: "/",
        kVK_ANSI_Grave: "`"
    ]
}
