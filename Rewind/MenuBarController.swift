import AppKit
import Carbon.HIToolbox
import SwiftUI
import Combine
import UserNotifications
import os.log

// MARK: - Menu Bar Controller

/// The menu bar status item, its menu, and the presentation of save results.
/// Left-click saves a clip, right-click opens the menu.
@MainActor
final class MenuBarController: NSObject, ObservableObject {

    private enum Tag {
        static let status = 100
        static let fps = 101
        static let buffer = 102
        static let saveClip = 200
        static let startRecording = 201
        static let cancelExport = 202
    }

    // MARK: - Properties

    private var statusItem: NSStatusItem?
    private var menu: NSMenu?
    private var settingsWindow: NSWindow?

    private let recorder: ScreenRecorder
    private let exporter: VideoExporter
    private let store: FrameStore
    private let clipSaver: ClipSaver
    private let shortcuts: KeyboardShortcutManager
    private let settings: RewindSettings
    private var cancellables = Set<AnyCancellable>()

    private let logger = Logger(subsystem: "com.rewind.app", category: "MenuBar")

    // MARK: - Initialization

    init(
        recorder: ScreenRecorder,
        exporter: VideoExporter,
        store: FrameStore,
        clipSaver: ClipSaver,
        shortcuts: KeyboardShortcutManager,
        settings: RewindSettings
    ) {
        self.recorder = recorder
        self.exporter = exporter
        self.store = store
        self.clipSaver = clipSaver
        self.shortcuts = shortcuts
        self.settings = settings

        super.init()

        setupNotifications()
        setupStatusItem()
        observeChanges()
    }

    // MARK: - Notifications Setup

    private func setupNotifications() {
        let logger = self.logger
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, error in
            if let error {
                logger.error("Notification authorization failed: \(error.localizedDescription)")
            }
        }
        UNUserNotificationCenter.current().delegate = self
    }

    // MARK: - Status Item Setup

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        if let button = statusItem?.button {
            updateButtonAppearance(button, isRecording: false)
            button.action = #selector(statusItemClicked)
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        buildMenu()
        updateRecordingMenuItems()
    }

    private func updateButtonAppearance(_ button: NSStatusBarButton, isRecording: Bool) {
        // The Rewind arrow, with a dot in the middle while recording
        button.image = RewindGlyph.templateImage(pointSize: 18, center: isRecording ? .dot : .none)
    }

    /// SF Symbol sized for a menu item.
    private static func menuSymbol(_ name: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .regular))
    }

    /// Small coloured status dot for the menu.
    private static func statusDot(_ color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 4, dy: 4)).fill()
            return true
        }
    }

    private func buildMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false

        // Title/branding
        let titleItem = NSMenuItem(title: "Rewind", action: nil, keyEquivalent: "")
        titleItem.isEnabled = false
        titleItem.attributedTitle = NSAttributedString(
            string: "Rewind",
            attributes: [.font: NSFont.boldSystemFont(ofSize: 13)]
        )
        titleItem.image = RewindGlyph.templateImage(pointSize: 16, center: .rewind)
        menu.addItem(titleItem)

        menu.addItem(.separator())

        let saveItem = NSMenuItem(title: saveItemTitle, action: #selector(saveClipAction), keyEquivalent: "")
        saveItem.target = self
        saveItem.tag = Tag.saveClip
        saveItem.image = Self.menuSymbol("square.and.arrow.down")
        menu.addItem(saveItem)

        // Shown only while an export is running
        let cancelItem = NSMenuItem(title: "Cancel Saving", action: #selector(cancelExportAction), keyEquivalent: "")
        cancelItem.target = self
        cancelItem.tag = Tag.cancelExport
        cancelItem.image = Self.menuSymbol("xmark.circle")
        cancelItem.isHidden = true
        menu.addItem(cancelItem)

        // Shown only while not recording
        let startItem = NSMenuItem(title: "Start Recording", action: #selector(startRecordingAction), keyEquivalent: "")
        startItem.target = self
        startItem.tag = Tag.startRecording
        startItem.image = Self.menuSymbol("record.circle")
        startItem.isHidden = true
        menu.addItem(startItem)

        menu.addItem(.separator())

        let infoItems: [(title: String, tag: Int, symbol: String?)] = [
            ("Starting…", Tag.status, nil),
            ("-- fps", Tag.fps, "speedometer"),
            ("Buffer empty", Tag.buffer, "memorychip")
        ]
        for info in infoItems {
            let item = NSMenuItem(title: info.title, action: nil, keyEquivalent: "")
            item.isEnabled = false
            item.tag = info.tag
            item.image = info.symbol.flatMap(Self.menuSymbol) ?? Self.statusDot(.systemOrange)
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        settingsItem.image = Self.menuSymbol("gearshape")
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit Rewind", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        quitItem.image = Self.menuSymbol("power")
        menu.addItem(quitItem)

        self.menu = menu
        updateSaveMenuItem()
    }

    private var saveItemTitle: String {
        "Save Last \(Int(settings.clipDuration))s"
    }

    /// Shows the global shortcut as the item's key equivalent, so it lines up with
    /// the other shortcuts in the menu. Keys AppKit cannot display that way
    /// (keypad keys) are appended to the title instead.
    private func updateSaveMenuItem() {
        guard let item = menu?.item(withTag: Tag.saveClip) else { return }

        item.title = saveItemTitle
        item.keyEquivalent = ""
        item.keyEquivalentModifierMask = []

        guard settings.keyboardShortcutEnabled else { return }

        if let key = Self.keyEquivalent(forKeyCode: settings.shortcutKeyCode) {
            item.keyEquivalent = key
            item.keyEquivalentModifierMask = Self.modifierFlags(forCarbonModifiers: settings.shortcutModifiers)
        } else {
            item.title = "\(saveItemTitle)  \(settings.shortcutMenuString)"
        }
    }

    private static func modifierFlags(forCarbonModifiers modifiers: Int) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers & cmdKey != 0 { flags.insert(.command) }
        if modifiers & shiftKey != 0 { flags.insert(.shift) }
        if modifiers & optionKey != 0 { flags.insert(.option) }
        if modifiers & controlKey != 0 { flags.insert(.control) }
        return flags
    }

    /// The menu key-equivalent string for a virtual key code, or nil if there is none.
    private static func keyEquivalent(forKeyCode keyCode: Int) -> String? {
        let functionKeys = [
            kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
            kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20
        ]
        if let index = functionKeys.firstIndex(of: keyCode) {
            return character(NSF1FunctionKey + index)
        }

        switch keyCode {
        case kVK_Space: return " "
        case kVK_Return: return "\r"
        case kVK_Tab: return "\t"
        case kVK_Delete: return "\u{8}"
        case kVK_Escape: return "\u{1B}"
        case kVK_ForwardDelete: return character(NSDeleteFunctionKey)
        case kVK_LeftArrow: return character(NSLeftArrowFunctionKey)
        case kVK_RightArrow: return character(NSRightArrowFunctionKey)
        case kVK_UpArrow: return character(NSUpArrowFunctionKey)
        case kVK_DownArrow: return character(NSDownArrowFunctionKey)
        case kVK_Home: return character(NSHomeFunctionKey)
        case kVK_End: return character(NSEndFunctionKey)
        case kVK_PageUp: return character(NSPageUpFunctionKey)
        case kVK_PageDown: return character(NSPageDownFunctionKey)
        default:
            // Letters, digits and punctuation: a single printable character
            let name = RewindSettings.keyCodeToString(keyCode)
            return name.count == 1 ? name.lowercased() : nil
        }
    }

    private static func character(_ code: Int) -> String? {
        UnicodeScalar(code).map { String(Character($0)) }
    }

    private func observeChanges() {
        recorder.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                if let button = self.statusItem?.button {
                    self.updateButtonAppearance(button, isRecording: self.recorder.isRecording)
                }
                self.updateStatusMenuItem()
                self.updateRecordingMenuItems()
            }
            .store(in: &cancellables)

        recorder.$hasPermission
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateStatusMenuItem()
                self?.updateRecordingMenuItems()
            }
            .store(in: &cancellables)

        recorder.$frameRate
            .receive(on: DispatchQueue.main)
            .sink { [weak self] fps in
                self?.menu?.item(withTag: Tag.fps)?.title = String(format: "%.1f fps", fps)
            }
            .store(in: &cancellables)

        exporter.$isExporting
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isExporting in
                self?.menu?.item(withTag: Tag.cancelExport)?.isHidden = !isExporting
                self?.updateStatusMenuItem()
            }
            .store(in: &cancellables)

        exporter.$progress
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateStatusMenuItem()
            }
            .store(in: &cancellables)

        // Buffer stats, once a second
        Timer.publish(every: 1.0, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                self?.updateBufferMenuItem()
            }
            .store(in: &cancellables)

        // The save item shows the clip duration and the shortcut
        Publishers.CombineLatest3(settings.$clipDuration, settings.$shortcutKeyCode, settings.$shortcutModifiers)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.updateSaveMenuItem()
            }
            .store(in: &cancellables)

        settings.$keyboardShortcutEnabled
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateSaveMenuItem()
            }
            .store(in: &cancellables)
    }

    private func updateStatusMenuItem() {
        guard let item = menu?.item(withTag: Tag.status) else { return }

        let title: String
        let color: NSColor
        if exporter.isExporting {
            let count = exporter.activeExports.count
            let what = count > 1 ? "\(count) clips" : "clip"
            title = "Saving \(what) — \(Int(exporter.progress * 100))%"
            color = .systemBlue
        } else if recorder.isRecording {
            title = "Recording"
            color = .systemGreen
        } else if !recorder.hasPermission {
            title = "Permission needed"
            color = .systemRed
        } else if recorder.state == .starting {
            title = "Starting…"
            color = .systemOrange
        } else {
            title = "Not recording"
            color = .systemRed
        }
        item.title = title
        item.image = Self.statusDot(color)
    }

    private func updateBufferMenuItem() {
        guard let item = menu?.item(withTag: Tag.buffer) else { return }
        let megabytes = Double(store.estimatedMemoryUsage) / 1_000_000
        item.title = String(format: "%.0f s buffered · %.0f MB", store.currentDuration, megabytes)
    }

    private func updateRecordingMenuItems() {
        guard let startItem = menu?.item(withTag: Tag.startRecording),
              let saveItem = menu?.item(withTag: Tag.saveClip) else { return }

        saveItem.isEnabled = recorder.isRecording
        startItem.isHidden = recorder.state != .idle
        startItem.title = recorder.hasPermission ? "Start Recording" : "Grant Permission & Start Recording"
    }

    // MARK: - Actions

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else { return }

        if event.type == .rightMouseUp {
            showMenu()
        } else {
            saveClip()
        }
    }

    private func showMenu() {
        statusItem?.menu = menu
        statusItem?.button?.performClick(nil)
        statusItem?.menu = nil
    }

    @objc private func saveClipAction() {
        saveClip()
    }

    @objc private func cancelExportAction() {
        exporter.cancelExport()
    }

    @objc private func startRecordingAction() {
        Task {
            // Starts recording if permission is (or becomes) granted
            await recorder.requestPermission()
        }
    }

    /// Saves the last few seconds and reports the outcome to the user.
    func saveClip() {
        Task {
            let result = await clipSaver.saveClip { duration in
                showNotification(title: "Saving Clip...", body: "Exporting last \(Int(duration)) seconds.")
                flashStatusIcon()
            }

            switch result {
            case .success(let exportResult):
                showNotification(
                    title: "Clip Saved!",
                    body: "\(exportResult.url.lastPathComponent) (\(exportResult.fileSize / 1024) KB)"
                )
                NSWorkspace.shared.selectFile(
                    exportResult.url.path,
                    inFileViewerRootedAtPath: exportResult.url.deletingLastPathComponent().path
                )

            case .failure(.cancelled):
                showNotification(title: "Export Cancelled", body: "The clip was not saved.")

            case .failure(let failure):
                showAlert(title: failure.title, body: failure.message)
            }
        }
    }

    /// Brief visual flash on the menu bar icon to confirm the save action was received
    private func flashStatusIcon() {
        guard let button = statusItem?.button else { return }
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        if let flashImage = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "Saving") {
            button.image = flashImage.withSymbolConfiguration(config)
            button.image?.isTemplate = true
        }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard let self, let button = self.statusItem?.button else { return }
            self.updateButtonAppearance(button, isRecording: self.recorder.isRecording)
        }
    }

    /// Shows an alert dialog — guaranteed to be visible regardless of notification permissions
    private func showAlert(title: String, body: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = body
        alert.alertStyle = .informational
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    @objc func openSettings() {
        if settingsWindow == nil {
            let settingsView = SettingsView(
                settings: settings,
                recorder: recorder,
                store: store,
                exporter: exporter,
                shortcuts: shortcuts
            ) { [weak self] in
                self?.saveClip()
            }
            let hostingController = NSHostingController(rootView: settingsView)

            let window = SettingsWindow(contentViewController: hostingController)
            window.title = "Rewind Settings"
            window.styleMask = [.titled, .closable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isMovableByWindowBackground = true
            window.backgroundColor = .clear
            window.setContentSize(NSSize(width: SettingsView.size.width, height: SettingsView.size.height))
            window.center()
            window.isReleasedWhenClosed = false

            settingsWindow = window
        }

        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func quitApp() {
        NSApplication.shared.terminate(nil)
    }

    // MARK: - Notifications

    private func showNotification(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )

        let logger = self.logger
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                logger.error("Failed to show notification: \(error.localizedDescription)")
            }
        }
    }
}

// MARK: - UNUserNotificationCenterDelegate

extension MenuBarController: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        return [.banner, .sound]
    }
}
