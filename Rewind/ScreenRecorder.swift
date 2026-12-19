import AppKit
import ScreenCaptureKit
import CoreMedia
import CoreGraphics
import Combine
import os.log

// MARK: - Screen Recorder

/// Continuously captures one display with ScreenCaptureKit and feeds the frames
/// through a `FrameEncoder` into the `FrameStore`.
///
/// Start, stop and restart are serialised: each runs to completion before the next
/// begins, so overlapping requests (a settings change during a retry, a quit during
/// start-up) cannot interleave.
@MainActor
final class ScreenRecorder: NSObject, ObservableObject {

    enum State: Equatable {
        case idle
        case starting
        case recording
        case stopping
    }

    // MARK: - Published Properties

    @Published private(set) var state: State = .idle
    @Published private(set) var hasPermission = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var captureSize: CGSize = .zero
    /// Measured capture rate, in frames per second.
    @Published private(set) var frameRate: Double = 0
    @Published private(set) var availableDisplays: [SCDisplay] = []

    var isRecording: Bool { state == .recording }

    // MARK: - Private Properties

    private let store: FrameStore
    private let settings: RewindSettings
    private let encoder: FrameEncoder
    private let streamOutput: CaptureStreamOutput

    private var stream: SCStream?
    private var lastDisplayID: CGDirectDisplayID?
    private var operationTail: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var retryCount = 0
    private let maxRetries = 5
    private var cancellables = Set<AnyCancellable>()

    private let captureQueue = DispatchQueue(
        label: "com.rewind.capture",
        qos: .userInteractive,
        autoreleaseFrequency: .workItem
    )

    private let logger = Logger(subsystem: "com.rewind.app", category: "ScreenRecorder")

    // MARK: - Initialization

    init(store: FrameStore, settings: RewindSettings) {
        self.store = store
        self.settings = settings

        let encoder = FrameEncoder { [store] frame in
            store.append(frame)
        }
        self.encoder = encoder
        self.streamOutput = CaptureStreamOutput(encoder: encoder)

        super.init()

        streamOutput.onFrameRateUpdate = { [weak self] fps in
            Task { @MainActor in
                guard let self, self.isRecording else { return }
                self.frameRate = fps
            }
        }

        observeSettings()
    }

    /// Capture rate, quality and display changes take effect by restarting the
    /// stream, which clears the buffered video.
    private func observeSettings() {
        Publishers.Merge3(
            settings.$captureFrameRate.removeDuplicates().dropFirst().map { _ in () },
            settings.$selectedDisplayID.removeDuplicates().dropFirst().map { _ in () },
            settings.$captureQuality.removeDuplicates().dropFirst().map { _ in () }
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] in
            Task { @MainActor in
                await self?.restart()
            }
        }
        .store(in: &cancellables)
    }

    // MARK: - Permission Handling

    /// Updates `hasPermission` WITHOUT triggering a system dialog.
    func refreshPermission() {
        let granted = CGPreflightScreenCaptureAccess()
        hasPermission = granted
        if granted {
            if errorMessage == Self.permissionMessage {
                errorMessage = nil
            }
        } else {
            errorMessage = Self.permissionMessage
        }
    }

    /// Requests permission (the system shows its dialog at most once per process)
    /// and starts recording if it is granted.
    func requestPermission() async {
        // Also registers the app in the Screen Recording list in System Settings;
        // CGPreflightScreenCaptureAccess alone does not create that entry.
        let granted = CGRequestScreenCaptureAccess()
        hasPermission = granted

        if granted {
            logger.info("Screen recording permission granted")
            await start()
        } else {
            errorMessage = Self.permissionMessage
            logger.info("Screen recording permission denied or pending")
        }
    }

    private static let permissionMessage = "Screen recording permission required"

    // MARK: - Recording Control

    func start() async {
        await enqueue { await self.performStart() }
    }

    func stop() async {
        await enqueue { await self.performStop() }
    }

    /// Restarts capture with the current settings. No-op unless recording.
    func restart() async {
        await enqueue {
            guard self.state == .recording else { return }
            await self.performStop()
            await self.performStart()
        }
    }

    /// Runs `operation` after every previously enqueued operation has finished.
    private func enqueue(_ operation: @escaping @MainActor () async -> Void) async {
        let previous = operationTail
        let task = Task { @MainActor in
            await previous?.value
            await operation()
        }
        operationTail = task
        await task.value
    }

    private func performStart() async {
        guard state == .idle else { return }

        retryTask?.cancel()
        retryTask = nil

        refreshPermission()
        guard hasPermission else {
            logger.warning("No permission to record")
            return
        }

        state = .starting
        do {
            try await startCapture()
            state = .recording
            retryCount = 0
            errorMessage = nil
        } catch {
            logger.error("Start recording failed: \(error.localizedDescription)")
            stream = nil
            state = .idle
            errorMessage = "Failed to start recording: \(error.localizedDescription)"
            scheduleRetry()
        }
    }

    private func performStop() async {
        retryTask?.cancel()
        retryTask = nil

        guard let stream else { return }

        state = .stopping
        do {
            try await stream.stopCapture()
            logger.info("Recording stopped")
        } catch {
            logger.error("Error stopping capture: \(error.localizedDescription)")
        }

        finishStream()
    }

    /// Common teardown once a stream has stopped, however it stopped.
    private func finishStream() {
        stream = nil
        // Deliver frames still inside the encoder before anything else is captured
        encoder.finish()
        state = .idle
        frameRate = 0
    }

    private func scheduleRetry() {
        retryCount += 1

        guard retryCount <= maxRetries else {
            logger.error("Max retries (\(self.maxRetries)) reached, giving up on recording")
            errorMessage = "Recording failed after \(maxRetries) retries"
            return
        }

        let delaySeconds = 2.0 * pow(2.0, Double(retryCount - 1))
        logger.info("Scheduling retry \(self.retryCount)/\(self.maxRetries) in \(delaySeconds)s")

        retryTask?.cancel()
        retryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.retryTask = nil
            await self.start()
        }
    }

    // MARK: - Capture Setup

    private func startCapture() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        availableDisplays = content.displays

        let display = try selectDisplay(from: content.displays)
        let quality = settings.captureQuality
        let size = Self.captureSize(for: display, nativeResolution: quality.usesNativeResolution)
        let configuration = EncoderConfiguration(
            width: size.width,
            height: size.height,
            frameRate: settings.captureFrameRate,
            bitsPerPixel: quality.bufferBitsPerPixel
        )

        // The buffer only ever holds video from one display and one encoder setup
        // (size, frame rate, bitrate), so a clip is always a plain copy of it.
        // A restart with unchanged settings, e.g. after an error, keeps the buffer.
        let encodingChanged = encoder.configuration.map { $0 != configuration } ?? false
        let displayChanged = lastDisplayID.map { $0 != display.displayID } ?? false
        if encodingChanged || displayChanged {
            store.clear()
            logger.info("Capture settings changed, buffer cleared")
        }
        lastDisplayID = display.displayID
        try encoder.configure(configuration)

        let streamConfiguration = SCStreamConfiguration()
        streamConfiguration.width = configuration.width
        streamConfiguration.height = configuration.height
        streamConfiguration.minimumFrameInterval = configuration.frameDuration
        streamConfiguration.queueDepth = 8
        streamConfiguration.showsCursor = true
        streamConfiguration.pixelFormat = kCVPixelFormatType_32BGRA

        let filter = SCContentFilter(display: display, excludingWindows: [])
        let stream = SCStream(filter: filter, configuration: streamConfiguration, delegate: self)
        try stream.addStreamOutput(streamOutput, type: .screen, sampleHandlerQueue: captureQueue)

        self.stream = stream
        try await stream.startCapture()

        captureSize = CGSize(width: configuration.width, height: configuration.height)
        logger.info("Recording display \(display.displayID): \(configuration.width)x\(configuration.height) @ \(configuration.frameRate)fps")
    }

    /// Capture dimensions for a display. `SCDisplay` reports points; at native
    /// resolution the pixel size of the current display mode is used instead, which
    /// on a Retina display is twice as large in each direction.
    private static func captureSize(for display: SCDisplay, nativeResolution: Bool) -> (width: Int, height: Int) {
        var width = display.width
        var height = display.height
        if nativeResolution, let mode = CGDisplayCopyDisplayMode(display.displayID) {
            width = max(width, mode.pixelWidth)
            height = max(height, mode.pixelHeight)
        }
        // Video encoders want even dimensions
        return (width - width % 2, height - height % 2)
    }

    /// The display chosen in settings, or the primary display.
    private func selectDisplay(from displays: [SCDisplay]) throws -> SCDisplay {
        guard let primary = displays.first else {
            throw ScreenRecorderError.noDisplays
        }
        let selectedID = settings.selectedDisplayID
        if selectedID != 0, let match = displays.first(where: { Int($0.displayID) == selectedID }) {
            return match
        }
        return primary
    }

    // MARK: - Display Management

    /// Refreshes the list of available displays (requires permission)
    func refreshDisplayList() async {
        guard hasPermission else { return }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            availableDisplays = content.displays
        } catch {
            logger.error("Failed to refresh display list: \(error.localizedDescription)")
        }
    }

    /// Returns a human-readable name for a display by matching against NSScreen
    static func displayName(for display: SCDisplay) -> String {
        for screen in NSScreen.screens {
            if let screenNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
               screenNumber == display.displayID {
                return screen.localizedName
            }
        }
        return "Display \(display.displayID)"
    }
}

// MARK: - SCStreamDelegate

extension ScreenRecorder: SCStreamDelegate {
    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        let stoppedStream = ObjectIdentifier(stream)
        let description = error.localizedDescription

        Task { @MainActor in
            await self.enqueue {
                // Ignore a stream that has already been replaced or stopped
                guard let current = self.stream, ObjectIdentifier(current) == stoppedStream else { return }

                self.logger.error("Stream stopped with error: \(description)")
                self.finishStream()
                self.errorMessage = "Recording stopped: \(description)"

                // Only retry transient errors, not a revoked permission
                self.refreshPermission()
                if self.hasPermission {
                    self.scheduleRetry()
                }
            }
        }
    }
}

// MARK: - Capture Stream Output

/// Receives frames on the capture queue, places them on the capture timeline and
/// hands them to the encoder. One instance serves every stream the recorder creates,
/// which is what keeps the timeline continuous across restarts.
private final class CaptureStreamOutput: NSObject, SCStreamOutput, @unchecked Sendable {

    private let encoder: FrameEncoder
    private let lock = NSLock()

    private var timeline = CaptureTimeline()
    private var framesInWindow = 0
    private var windowStart: TimeInterval?

    /// Called on the capture queue about once per second.
    var onFrameRateUpdate: (@Sendable (Double) -> Void)?

    init(encoder: FrameEncoder) {
        self.encoder = encoder
        super.init()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              sampleBuffer.isValid,
              CMSampleBufferDataIsReady(sampleBuffer),
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return
        }

        let sourceTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let seconds = CMTimeGetSeconds(sourceTime)

        lock.lock()
        let timestamp = timeline.rebase(sourceTime)

        var measuredRate: Double?
        if let start = windowStart, seconds >= start {
            framesInWindow += 1
            let elapsed = seconds - start
            if elapsed >= 1.0 {
                measuredRate = Double(framesInWindow) / elapsed
                framesInWindow = 0
                windowStart = seconds
            }
        } else {
            framesInWindow = 0
            windowStart = seconds
        }
        lock.unlock()

        encoder.encode(pixelBuffer, timestamp: timestamp)

        if let measuredRate {
            onFrameRateUpdate?(measuredRate)
        }
    }
}

// MARK: - Errors

enum ScreenRecorderError: LocalizedError {
    case noDisplays

    var errorDescription: String? {
        switch self {
        case .noDisplays:
            return "No displays found for capture"
        }
    }
}
