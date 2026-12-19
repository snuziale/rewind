import SwiftUI
import AppKit
import Combine
import os.log

// MARK: - App Entry Point

@main
struct RewindApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        // SwiftUI needs a scene. This one is never shown: the real settings window
        // belongs to MenuBarController, and ⌘, is pointed at it below so the empty
        // scene cannot be opened.
        Settings {
            EmptyView()
        }
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    appDelegate.showSettings()
                }
                .keyboardShortcut(",", modifiers: .command)
            }
        }
    }
}

// MARK: - App Delegate

/// Composition root: creates the components, wires them together and owns the
/// app lifecycle (launch, permission flow, termination).
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {

    // MARK: - Properties

    private let settings = RewindSettings.shared

    private var frameStore: FrameStore!
    private var screenRecorder: ScreenRecorder!
    private var videoExporter: VideoExporter!
    private var clipSaver: ClipSaver!
    private var menuBarController: MenuBarController!
    private var keyboardShortcutManager: KeyboardShortcutManager!

    private var permissionPollTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()

    private let logger = Logger(subsystem: "com.rewind.app", category: "AppDelegate")

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        logger.info("Rewind starting...")

        // Hide from Dock
        NSApp.setActivationPolicy(.accessory)

        setupComponents()

        Task {
            await startRecording()
        }
    }

    /// Synchronous cleanup only. Nothing here may wait on the main actor: this runs
    /// on the main thread, so awaiting main-actor work from it can never finish.
    /// Capture itself needs no teardown; it ends with the process.
    func applicationWillTerminate(_ notification: Notification) {
        logger.info("Rewind shutting down...")
        permissionPollTask?.cancel()
        keyboardShortcutManager?.invalidate()
        // Don't leave a half-written clip behind
        videoExporter?.cancelExportAndWait()
    }

    /// Opens (or brings forward) the settings window.
    func showSettings() {
        menuBarController?.openSettings()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }

    // MARK: - Setup

    private func setupComponents() {
        frameStore = FrameStore(maxDuration: settings.bufferDuration)
        screenRecorder = ScreenRecorder(store: frameStore, settings: settings)
        videoExporter = VideoExporter()

        clipSaver = ClipSaver(
            recorder: screenRecorder,
            store: frameStore,
            exporter: videoExporter,
            settings: settings
        )

        keyboardShortcutManager = KeyboardShortcutManager(settings: settings) { [weak self] in
            self?.menuBarController.saveClip()
        }

        menuBarController = MenuBarController(
            recorder: screenRecorder,
            exporter: videoExporter,
            store: frameStore,
            clipSaver: clipSaver,
            shortcuts: keyboardShortcutManager,
            settings: settings
        )

        // The buffer holds the clip duration plus some headroom
        settings.$clipDuration
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] duration in
                self?.frameStore.maxDuration = duration + RewindSettings.bufferHeadroom
            }
            .store(in: &cancellables)
    }

    private func startRecording() async {
        // Check permission without triggering a system dialog
        screenRecorder.refreshPermission()

        if screenRecorder.hasPermission {
            await screenRecorder.start()
            return
        }

        // Shows the system dialog (once per process) and starts recording if granted
        await screenRecorder.requestPermission()

        if !screenRecorder.hasPermission {
            // Dismissed or denied: explain, then wait for the user to grant it
            startPermissionPolling()
            showPermissionAlert()
        }
    }

    /// Checks every 2 s (without triggering a dialog) whether permission has been
    /// granted, and starts recording as soon as it is.
    private func startPermissionPolling() {
        permissionPollTask?.cancel()
        permissionPollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled, let self else { return }

                self.screenRecorder.refreshPermission()
                if self.screenRecorder.hasPermission {
                    self.logger.info("Permission detected via polling — starting recording")
                    await self.screenRecorder.start()
                    return
                }
            }
        }
    }

    // MARK: - Permission Alert

    private func showPermissionAlert() {
        let alert = NSAlert()
        alert.messageText = "Screen Recording Permission Required"
        alert.informativeText = """
        Rewind needs screen recording permission to capture your screen.

        1. Click "Open System Settings"
        2. Enable Rewind in the list

        Recording will start automatically once permission is granted.
        """
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Later")

        if alert.runModal() == .alertFirstButtonReturn {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                NSWorkspace.shared.open(url)
            }
        }
        // Don't quit - the app stays in the menu bar
    }
}
