import Foundation
import os.log

// MARK: - Clip Saver

/// The "save the last N seconds" use case: checks that a clip can be saved,
/// snapshots the buffer and exports it. Has no UI of its own; callers decide how
/// to present the outcome. Saves can overlap: each takes its own snapshot of the
/// rolling buffer, which keeps recording throughout.
@MainActor
final class ClipSaver {

    enum Failure: Error {
        case permissionRequired
        case notRecording
        case bufferNotReady
        case noFrames
        case cancelled
        case exportFailed(Error)

        var title: String {
            switch self {
            case .permissionRequired: return "Screen Recording Permission Required"
            case .notRecording: return "Not Recording"
            case .bufferNotReady: return "Buffer Not Ready"
            case .noFrames: return "No Frames"
            case .cancelled: return "Export Cancelled"
            case .exportFailed: return "Export Failed"
            }
        }

        var message: String {
            switch self {
            case .permissionRequired:
                return "Grant permission in System Settings > Privacy & Security > Screen Recording, then click \"Start Recording\" from the menu bar."
            case .notRecording:
                return "Screen recording is not active. Right-click the menu bar icon and click \"Start Recording\"."
            case .bufferNotReady:
                return "Recording just started — please wait a moment for the buffer to fill."
            case .noFrames:
                return "Not enough video captured yet. Wait a few seconds and try again."
            case .cancelled:
                return "The clip was not saved."
            case .exportFailed(let error):
                return error.localizedDescription
            }
        }
    }

    private let recorder: ScreenRecorder
    private let store: FrameStore
    private let exporter: VideoExporter
    private let settings: RewindSettings

    private let logger = Logger(subsystem: "com.rewind.app", category: "ClipSaver")

    init(recorder: ScreenRecorder, store: FrameStore, exporter: VideoExporter, settings: RewindSettings) {
        self.recorder = recorder
        self.store = store
        self.exporter = exporter
        self.settings = settings
    }

    /// Saves the last `settings.clipDuration` seconds. `willExport` is called once
    /// the checks have passed and the export is about to begin.
    func saveClip(willExport: (_ duration: TimeInterval) -> Void = { _ in }) async -> Result<ExportResult, Failure> {
        guard recorder.isRecording else {
            logger.warning("Save clip failed: not recording")
            return .failure(recorder.hasPermission ? .notRecording : .permissionRequired)
        }

        guard store.isReady else {
            return .failure(.bufferNotReady)
        }

        let duration = settings.clipDuration
        let snapshot = store.snapshot(duration: duration)

        guard !snapshot.isEmpty else {
            return .failure(.noFrames)
        }

        logger.info("Saving clip: \(snapshot.frames.count) frames, \(duration)s requested")
        willExport(duration)

        switch await exporter.export(
            snapshot: snapshot,
            to: settings.saveURL,
            format: settings.clipFormat,
            bitsPerPixel: settings.captureQuality.exportBitsPerPixel
        ) {
        case .success(let result):
            return .success(result)
        case .failure(let error) where error is CancellationError:
            return .failure(.cancelled)
        case .failure(let error):
            return .failure(.exportFailed(error))
        }
    }
}
