import SwiftUI
import Carbon
import ScreenCaptureKit

// MARK: - Panes

enum SettingsPane: String, CaseIterable, Identifiable {
    case general
    case capture
    case shortcut

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .capture: return "Capture"
        case .shortcut: return "Shortcut"
        }
    }

    var systemImage: String {
        switch self {
        case .general: return "gearshape.fill"
        case .capture: return "display"
        case .shortcut: return "command"
        }
    }

    var tint: Color {
        switch self {
        case .general: return .gray
        case .capture: return .blue
        case .shortcut: return .purple
        }
    }
}

// MARK: - Settings View

struct SettingsView: View {
    static let size = CGSize(width: 700, height: 480)

    @ObservedObject var settings: RewindSettings
    @ObservedObject var recorder: ScreenRecorder
    let store: FrameStore
    @ObservedObject var exporter: VideoExporter
    @ObservedObject var shortcuts: KeyboardShortcutManager
    let onSaveClip: () -> Void

    @State private var pane: SettingsPane = .general
    @StateObject private var shortcutRecorder = ShortcutRecorder()
    @StateObject private var loginItem = LoginItem()

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 200)
                .padding(8)

            VStack(alignment: .leading, spacing: 0) {
                Text(pane.title)
                    .font(.title3)
                    .fontWeight(.semibold)
                    .padding(.horizontal, 28)
                    .frame(height: 52)

                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        switch pane {
                        case .general: generalPane
                        case .capture: capturePane
                        case .shortcut: shortcutPane
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.trailing, 8)
                    .padding(.bottom, 20)
                }
            }
        }
        .frame(width: Self.size.width)
        .frame(minHeight: Self.size.height, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .ignoresSafeArea()
        .task {
            await recorder.refreshDisplayList()
        }
        .onChange(of: shortcutRecorder.isRecording) { isRecording in
            // Keep the global hotkey out of the way while a new one is typed
            shortcuts.isSuspended = isRecording
        }
        .onChange(of: pane) { _ in
            shortcutRecorder.stop()
        }
        .onDisappear {
            shortcutRecorder.stop()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // The user may have changed it in System Settings
            loginItem.refresh()
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            // Room for the window's close button
            Color.clear.frame(height: 34)

            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(TileGradient.make(statusColor))
                    Image(systemName: recorder.isRecording ? "record.circle" : "pause.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .frame(width: 32, height: 32)

                VStack(alignment: .leading, spacing: 1) {
                    Text("Rewind")
                        .fontWeight(.medium)
                    Text(statusWord)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 14)

            ForEach(SettingsPane.allCases) { item in
                SidebarItem(pane: item, isSelected: pane == item) {
                    pane = item
                }
            }

            Spacer()

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "power")
                        .frame(width: 22)
                    Text("Quit Rewind")
                    Spacer()
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Text(Self.versionText)
                .font(.caption)
                .foregroundStyle(.tertiary)
                .textSelection(.enabled)
                .padding(.horizontal, 8)
                .padding(.top, 2)
                .padding(.bottom, 4)
        }
        .padding(8)
        .frame(maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.primary.opacity(0.04))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                )
        }
    }

    /// "Version 1.2.0 (34)": the release tag and the build number stamped in by
    /// `scripts/package-release.sh`. Local builds show the project defaults.
    static var versionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "–"
        guard let build = info?["CFBundleVersion"] as? String else {
            return "Version \(version)"
        }
        return "Version \(version) (\(build))"
    }

    // MARK: - Status

    private var statusColor: Color {
        switch recorder.state {
        case .recording: return .green
        case .starting, .stopping: return .orange
        case .idle: return .red
        }
    }

    private var statusWord: String {
        switch recorder.state {
        case .recording: return "Recording"
        case .starting: return "Starting…"
        case .stopping: return "Stopping…"
        case .idle: return recorder.hasPermission ? "Not recording" : "Needs permission"
        }
    }

    private var statusTitle: String {
        switch recorder.state {
        case .recording: return "Rewind is recording"
        case .starting: return "Rewind is starting…"
        case .stopping: return "Rewind is stopping…"
        case .idle: return recorder.hasPermission ? "Rewind is not recording" : "Permission needed"
        }
    }

    private var statusSubtitle: String {
        if let error = recorder.errorMessage {
            return error
        }
        if recorder.isRecording {
            var parts = [activeDisplayName]
            if recorder.captureSize != .zero {
                parts.append("\(Int(recorder.captureSize.width))×\(Int(recorder.captureSize.height))")
            }
            parts.append(String(format: "%.0f fps", recorder.frameRate))
            return parts.joined(separator: " · ")
        }
        return recorder.hasPermission
            ? "Recording starts automatically"
            : "Allow Rewind under Screen Recording in System Settings"
    }

    private var activeDisplayName: String {
        let selectedID = settings.selectedDisplayID
        if let display = recorder.availableDisplays.first(where: { Int($0.displayID) == selectedID }) {
            return ScreenRecorder.displayName(for: display)
        }
        return "Primary display"
    }

    // MARK: - General Pane

    @ViewBuilder
    private var generalPane: some View {
        SettingsCard {
            HStack(spacing: 12) {
                ZStack(alignment: .bottomTrailing) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 44, height: 44)

                    Image(systemName: recorder.isRecording ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .font(.system(size: 14))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, statusColor)
                        .offset(x: 4, y: 4)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(statusTitle)
                        .fontWeight(.semibold)
                    Text(statusSubtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 12)

                if !recorder.hasPermission {
                    Button("Open Settings") {
                        openScreenRecordingPreferences()
                    }
                    .buttonStyle(PillButtonStyle())
                } else if recorder.isRecording {
                    Button("Save Clip") {
                        onSaveClip()
                    }
                    .buttonStyle(PillButtonStyle())
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            if recorder.isRecording {
                RowDivider()
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    bufferRow
                }
            }

            ForEach(exporter.activeExports) { export in
                RowDivider()
                SettingsRow("Saving clip…", subtitle: export.filename) {
                    ProgressView(value: export.progress)
                        .progressViewStyle(.linear)
                        .frame(width: 140)

                    Text("\(Int(export.progress * 100))%")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 56, alignment: .trailing)
                }
            }
        }

        SettingsSection("Clips") {
            SettingsRow("Clip length", subtitle: "How far back a save reaches") {
                Slider(
                    value: $settings.clipDuration,
                    in: RewindSettings.minDuration...RewindSettings.maxDuration,
                    step: 5
                )
                .labelsHidden()
                .frame(width: 180)

                Text("\(Int(settings.clipDuration)) s")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 36, alignment: .trailing)
            }

            RowDivider()

            SettingsRow("Save to", subtitle: displayedSavePath) {
                Picker("Save to", selection: saveLocationBinding) {
                    Text("Desktop").tag("Desktop")
                    Text("Documents").tag("Documents")
                    Text("Downloads").tag("Downloads")
                    Divider()
                    Text("Custom folder…").tag("Custom")
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }

            RowDivider()

            SettingsRow("Format", subtitle: settings.clipFormat == .hevc
                ? "Saves instantly at full quality"
                : "Plays everywhere, but saving re-encodes and is slow") {
                Picker("Format", selection: $settings.clipFormat) {
                    Text("HEVC").tag(ClipFormat.hevc)
                    Text("H.264").tag(ClipFormat.h264)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
            }

            RowDivider()

            SettingsRow("Saved clips", subtitle: "Named Rewind_YYYY-MM-DD_HH-mm-ss.mp4") {
                if settings.saveLocation == "Custom" {
                    Button("Choose…") {
                        chooseSaveFolder()
                    }
                    .buttonStyle(PillButtonStyle())
                }

                Button("Show in Finder") {
                    showSaveFolderInFinder()
                }
                .buttonStyle(PillButtonStyle())
            }
        }

        if LoginItem.isSupported {
            SettingsSection("Startup") {
                SettingsRow("Open at login", subtitle: loginItemNote.text, isWarning: loginItemNote.isWarning) {
                    Toggle("Open at login", isOn: Binding(
                        get: { loginItem.isEnabled },
                        set: { loginItem.setEnabled($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
            }
        }
    }

    private var loginItemNote: (text: String, isWarning: Bool) {
        if let error = loginItem.errorMessage {
            return (error, true)
        }
        if loginItem.needsApproval {
            return ("Turned off in System Settings › General › Login Items", true)
        }
        return ("Start recording when you log in to your Mac", false)
    }

    /// How much of the next clip is already in the buffer.
    private var bufferRow: some View {
        let clip = settings.clipDuration
        let buffered = min(store.currentDuration, clip)
        let megabytes = Double(store.estimatedMemoryUsage) / 1_000_000
        let isFull = buffered >= clip - 0.5

        return SettingsRow(
            "Buffer",
            subtitle: isFull
                ? "Last \(Int(clip)) seconds ready to save"
                : "Buffered \(Int(buffered)) of \(Int(clip)) seconds"
        ) {
            ProgressView(value: buffered, total: clip)
                .progressViewStyle(.linear)
                .frame(width: 140)

            Text(String(format: "%.0f MB", megabytes))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 56, alignment: .trailing)
        }
    }

    /// Picking "Custom folder…" without a folder on record opens the chooser
    /// straight away, and falls back to the previous location if it is cancelled.
    private var saveLocationBinding: Binding<String> {
        Binding(
            get: { settings.saveLocation },
            set: { newValue in
                guard newValue == "Custom", settings.customSavePath.isEmpty else {
                    settings.saveLocation = newValue
                    return
                }
                if chooseSaveFolder() {
                    settings.saveLocation = newValue
                }
            }
        )
    }

    private var displayedSavePath: String {
        (settings.saveURL.path as NSString).abbreviatingWithTildeInPath
    }

    @discardableResult
    private func chooseSaveFolder() -> Bool {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Select a folder to save clips in"
        if !settings.customSavePath.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: settings.customSavePath)
        }

        guard panel.runModal() == .OK, let url = panel.url else { return false }
        settings.customSavePath = url.path
        return true
    }

    private func showSaveFolderInFinder() {
        let url = settings.saveURL
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.open(url)
        } else {
            // Not created yet: reveal the closest existing parent instead
            NSWorkspace.shared.activateFileViewerSelecting([url.deletingLastPathComponent()])
        }
    }

    // MARK: - Capture Pane

    @ViewBuilder
    private var capturePane: some View {
        SettingsSection("Source") {
            SettingsRow("Display") {
                if recorder.availableDisplays.isEmpty {
                    Text(recorder.hasPermission ? "No displays found" : "Needs permission")
                        .foregroundStyle(.secondary)

                    Button("Refresh") {
                        Task { await recorder.refreshDisplayList() }
                    }
                    .buttonStyle(PillButtonStyle())
                    .disabled(!recorder.hasPermission)
                } else {
                    Picker("Display", selection: $settings.selectedDisplayID) {
                        Text("Automatic (primary)").tag(0)

                        ForEach(recorder.availableDisplays, id: \.displayID) { display in
                            Text("\(ScreenRecorder.displayName(for: display)) — \(display.width)×\(display.height)")
                                .tag(Int(display.displayID))
                        }

                        if selectedDisplayIsMissing {
                            Text("Disconnected display (using primary)")
                                .tag(settings.selectedDisplayID)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(maxWidth: 240, alignment: .trailing)
                }
            }
        }

        SettingsSection("Quality", subtitle: "Changing the display, resolution or frame rate restarts the buffer") {
            SettingsRow("Resolution", subtitle: qualityDescription) {
                Picker("Resolution", selection: $settings.captureQuality) {
                    Text("Standard").tag(CaptureQuality.standard)
                    Text("High").tag(CaptureQuality.high)
                    Text("Maximum").tag(CaptureQuality.maximum)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
            }

            RowDivider()

            SettingsRow("Frame rate", subtitle: "Frames per second") {
                Picker("Frame rate", selection: $settings.captureFrameRate) {
                    ForEach(RewindSettings.supportedFrameRates, id: \.self) { rate in
                        Text("\(rate)").tag(rate)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
            }
        }
    }

    private var qualityDescription: String {
        switch settings.captureQuality {
        case .standard: return "Half resolution on Retina displays. Lightest, but soft."
        case .high: return "Full display resolution. Sharp text."
        case .maximum: return "Full resolution at double the bitrate. Largest clips."
        }
    }

    private var selectedDisplayIsMissing: Bool {
        let selectedID = settings.selectedDisplayID
        return selectedID != 0 && !recorder.availableDisplays.contains { Int($0.displayID) == selectedID }
    }

    // MARK: - Shortcut Pane

    @ViewBuilder
    private var shortcutPane: some View {
        SettingsSection("Global Shortcut", subtitle: "Save a clip from any app without opening the menu") {
            SettingsRow("Save with a keyboard shortcut") {
                Toggle("Save with a keyboard shortcut", isOn: $settings.keyboardShortcutEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .onChange(of: settings.keyboardShortcutEnabled) { enabled in
                        if !enabled { shortcutRecorder.stop() }
                    }
            }

            RowDivider()

            SettingsRow("Shortcut", subtitle: shortcutNote.text, isWarning: shortcutNote.isWarning) {
                ShortcutField(
                    keys: settings.shortcutDisplayKeys,
                    recorder: shortcutRecorder
                ) { keyCode, modifiers in
                    settings.shortcutKeyCode = keyCode
                    settings.shortcutModifiers = modifiers
                }
            }
            .disabled(!settings.keyboardShortcutEnabled)
            .opacity(settings.keyboardShortcutEnabled ? 1 : 0.5)
        }

        SettingsSection("Menu Bar") {
            SettingsRow("Click the menu bar icon", subtitle: "Saves a clip. Right-click for the menu.") {
                Image(systemName: "cursorarrow.click")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var shortcutNote: (text: String, isWarning: Bool) {
        if let hint = shortcutRecorder.hint {
            return (hint, true)
        }
        if shortcuts.registrationFailed {
            return ("macOS refused this shortcut. Another app may be using it.", true)
        }
        if shortcutRecorder.isRecording {
            return ("Press the new shortcut. Esc cancels.", false)
        }
        return ("Click to record a new one", false)
    }

    // MARK: - Helpers

    private func openScreenRecordingPreferences() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}

// MARK: - Styling

/// Subtle top-to-bottom shading for coloured icon tiles.
enum TileGradient {
    static func make(_ color: Color) -> LinearGradient {
        LinearGradient(colors: [color.opacity(0.75), color], startPoint: .top, endPoint: .bottom)
    }
}

// MARK: - Window

/// Settings window. Handles ⌘W itself rather than relying on a menu item.
final class SettingsWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.type == .keyDown, modifiers == .command, event.keyCode == UInt16(kVK_ANSI_W) {
            close()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

// MARK: - Layout Building Blocks

/// One entry in the sidebar: a coloured icon tile and a title.
struct SidebarItem: View {
    let pane: SettingsPane
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(TileGradient.make(pane.tint))
                    .frame(width: 22, height: 22)
                    .overlay {
                        Image(systemName: pane.systemImage)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                    }

                Text(pane.title)
                    .fontWeight(isSelected ? .semibold : .regular)

                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(isSelected ? 0.08 : 0))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A header above a card of rows.
struct SettingsSection<Content: View>: View {
    let title: String
    let subtitle: String?
    @ViewBuilder var content: Content

    init(_ title: String, subtitle: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)

                if let subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)

            SettingsCard {
                content
            }
        }
    }
}

/// A rounded group of rows.
struct SettingsCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        }
    }
}

/// Title and optional subtitle on the left, controls on the right.
struct SettingsRow<Control: View>: View {
    let title: String
    let subtitle: String?
    let isWarning: Bool
    @ViewBuilder var control: Control

    init(_ title: String, subtitle: String? = nil, isWarning: Bool = false, @ViewBuilder control: () -> Control) {
        self.title = title
        self.subtitle = subtitle
        self.isWarning = isWarning
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)

                if let subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(isWarning ? Color.orange : Color.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 12)

            control
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .frame(minHeight: 44)
    }
}

struct RowDivider: View {
    var body: some View {
        Divider()
            .padding(.horizontal, 16)
    }
}

/// Soft capsule button used inside cards.
struct PillButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background {
                Capsule()
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.18 : 0.1))
            }
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(Capsule())
    }
}

struct ShortcutBadge: View {
    let keys: [String]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
                Text(key)
                    .font(.system(.caption, design: .rounded))
                    .fontWeight(.medium)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.2))
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            }
        }
    }
}

// MARK: - Shortcut Field

/// Shows the current shortcut; click it to record a new one.
struct ShortcutField: View {
    let keys: [String]
    @ObservedObject var recorder: ShortcutRecorder
    let onRecord: (_ keyCode: Int, _ modifiers: Int) -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button {
                if recorder.isRecording {
                    recorder.stop()
                } else {
                    recorder.start(onRecord: onRecord)
                }
            } label: {
                HStack(spacing: 6) {
                    if !recorder.isRecording {
                        ShortcutBadge(keys: keys)
                    } else if recorder.heldModifiers.isEmpty {
                        Text("Type shortcut…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        ShortcutBadge(keys: recorder.heldModifiers)
                    }
                }
                .frame(minWidth: 110, minHeight: 22)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background {
                    RoundedRectangle(cornerRadius: 7)
                        .fill(Color.primary.opacity(0.06))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(
                            recorder.isRecording ? Color.accentColor : Color.primary.opacity(0.12),
                            lineWidth: recorder.isRecording ? 2 : 0.5
                        )
                }
                .contentShape(RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
            .help(recorder.isRecording ? "Press a shortcut, or Esc to cancel" : "Click to record a new shortcut")
            .accessibilityLabel("Shortcut: \(keys.joined(separator: " "))")
            .accessibilityHint("Click to record a new shortcut")

            if recorder.isRecording {
                Button {
                    recorder.stop()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Cancel")
            }
        }
    }
}

// MARK: - Shortcut Recorder

/// Captures the next key press in this app as a shortcut.
///
/// Uses a local event monitor rather than a first-responder view, so recording
/// does not depend on keyboard focus and sees ⌘-combinations before buttons and
/// menus get to treat them as key equivalents.
@MainActor
final class ShortcutRecorder: ObservableObject {
    @Published private(set) var isRecording = false
    /// Modifier symbols currently held down, shown as feedback while recording.
    @Published private(set) var heldModifiers: [String] = []
    /// Why the last key press was not accepted.
    @Published private(set) var hint: String?

    private var monitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var onRecord: ((Int, Int) -> Void)?

    func start(onRecord: @escaping (_ keyCode: Int, _ modifiers: Int) -> Void) {
        guard !isRecording else { return }
        self.onRecord = onRecord
        hint = nil
        heldModifiers = []
        isRecording = true

        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            let isKeyDown = event.type == .keyDown
            let keyCode = Int(event.keyCode)
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).rawValue

            // Local monitors are always called on the main thread
            let handled = MainActor.assumeIsolated {
                self?.handle(isKeyDown: isKeyDown, keyCode: keyCode, flags: NSEvent.ModifierFlags(rawValue: flags)) ?? false
            }
            return handled ? nil : event
        }

        // Switching to another window or app abandons the recording
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.stop()
            }
        }
    }

    func stop() {
        guard isRecording else { return }
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
        }
        monitor = nil
        resignObserver = nil
        onRecord = nil
        heldModifiers = []
        isRecording = false
    }

    /// Returns true when the event was consumed.
    private func handle(isKeyDown: Bool, keyCode: Int, flags: NSEvent.ModifierFlags) -> Bool {
        guard isRecording else { return false }

        let modifiers = Int(RewindSettings.nsModifiersToCarbonModifiers(flags))

        guard isKeyDown else {
            heldModifiers = Self.symbols(for: modifiers)
            return false
        }

        if keyCode == kVK_Escape && modifiers == 0 {
            hint = nil
            stop()
            return true
        }

        guard RewindSettings.isValidShortcut(keyCode: keyCode, modifiers: modifiers) else {
            hint = "Add ⌘, ⌃ or ⌥ to \(RewindSettings.keyCodeToString(keyCode)). Function keys work on their own."
            return true
        }

        let record = onRecord
        hint = nil
        stop()
        record?(keyCode, modifiers)
        return true
    }

    private static func symbols(for modifiers: Int) -> [String] {
        var symbols: [String] = []
        if modifiers & controlKey != 0 { symbols.append("⌃") }
        if modifiers & optionKey != 0 { symbols.append("⌥") }
        if modifiers & shiftKey != 0 { symbols.append("⇧") }
        if modifiers & cmdKey != 0 { symbols.append("⌘") }
        return symbols
    }
}

// MARK: - Preview

#Preview {
    let settings = RewindSettings.shared
    let store = FrameStore(maxDuration: 10)
    let recorder = ScreenRecorder(store: store, settings: settings)
    let shortcuts = KeyboardShortcutManager(settings: settings) {}
    return SettingsView(settings: settings, recorder: recorder, store: store, exporter: VideoExporter(), shortcuts: shortcuts) {}
}
