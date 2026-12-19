import Foundation
import Combine
import os.log

// MARK: - Video Exporter

/// Runs clip exports off the main thread and publishes their state for the UI.
/// Any number of exports can be requested; each works on its own immutable
/// snapshot, so they are independent of each other and of the recording. The
/// actual work is done by `ClipExportJob`.
@MainActor
final class VideoExporter: ObservableObject {

    /// One export that is waiting or running.
    struct ActiveExport: Identifiable, Equatable {
        let id: UUID
        let filename: String
        var progress: Double
    }

    // MARK: - Published Properties

    /// Exports in flight, oldest first.
    @Published private(set) var activeExports: [ActiveExport] = []
    @Published private(set) var isExporting = false
    /// Mean progress of the exports in flight, 0...1.
    @Published private(set) var progress: Double = 0

    // MARK: - Private Properties

    /// At most this many exports decode and encode at once; further ones queue.
    private static let maxConcurrentExports = 3

    private var jobs: [UUID: ClipExportJob] = [:]
    private var reservedURLs = Set<URL>()
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.rewind.export"
        queue.maxConcurrentOperationCount = VideoExporter.maxConcurrentExports
        // Below the capture and encode queues, so exporting never starves recording
        queue.qualityOfService = .utility
        return queue
    }()
    private let logger = Logger(subsystem: "com.rewind.app", category: "VideoExporter")

    // MARK: - Export

    /// Exports `snapshot` to a new MP4 in `directory`. A cancelled export fails
    /// with `CancellationError`.
    func export(
        snapshot: FrameSnapshot,
        to directory: URL,
        format: ClipFormat = .hevc,
        bitsPerPixel: Double = 4.0
    ) async -> Result<ExportResult, Error> {
        let id = UUID()
        let outputURL = reserveOutputURL(in: directory)
        let job = ClipExportJob(snapshot: snapshot, outputURL: outputURL, format: format, bitsPerPixel: bitsPerPixel)

        jobs[id] = job
        activeExports.append(ActiveExport(id: id, filename: outputURL.lastPathComponent, progress: 0))
        publishSummary()

        logger.info("Starting export: \(snapshot.frames.count) frames, \(self.activeExports.count) in flight")

        let result: Result<ExportResult, Error> = await withCheckedContinuation { continuation in
            queue.addOperation {
                let result = Result {
                    try job.run { value in
                        Task { @MainActor [weak self] in
                            self?.setProgress(value, for: id)
                        }
                    }
                }
                continuation.resume(returning: result)
            }
        }

        jobs[id] = nil
        reservedURLs.remove(outputURL)
        activeExports.removeAll { $0.id == id }
        publishSummary()

        switch result {
        case .success(let exportResult):
            logger.info("Export complete: \(exportResult.url.lastPathComponent), \(exportResult.duration, format: .fixed(precision: 1))s, \(exportResult.fileSize / 1024)KB")
        case .failure(let error):
            logger.error("Export failed: \(error.localizedDescription)")
        }

        return result
    }

    /// Cancels every export in flight. Partial files are removed.
    func cancelExport() {
        jobs.values.forEach { $0.cancel() }
    }

    /// Cancels every export and blocks until their partial files are gone.
    /// For app termination; each job stops within one frame's worth of work.
    func cancelExportAndWait() {
        guard !jobs.isEmpty else { return }
        cancelExport()
        queue.waitUntilAllOperationsAreFinished()
    }

    // MARK: - State

    private func setProgress(_ value: Double, for id: UUID) {
        guard let index = activeExports.firstIndex(where: { $0.id == id }) else { return }
        activeExports[index].progress = value
        publishSummary()
    }

    private func publishSummary() {
        let exporting = !activeExports.isEmpty
        if isExporting != exporting {
            isExporting = exporting
        }
        progress = exporting
            ? activeExports.map(\.progress).reduce(0, +) / Double(activeExports.count)
            : 0
    }

    // MARK: - File Names

    /// A file URL no other export is writing to and that does not exist yet.
    /// Clips saved within the same second get a numeric suffix.
    private func reserveOutputURL(in directory: URL) -> URL {
        let base = Self.filename(for: Date())
        var url = directory.appendingPathComponent("\(base).mp4")
        var suffix = 2
        while reservedURLs.contains(url) || FileManager.default.fileExists(atPath: url.path) {
            url = directory.appendingPathComponent("\(base)_\(suffix).mp4")
            suffix += 1
        }
        reservedURLs.insert(url)
        return url
    }

    private static func filename(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return "Rewind_\(formatter.string(from: date))"
    }
}
