import XCTest
import AVFoundation
import CoreMedia
import CoreVideo
@testable import RewindCore

/// End-to-end tests of the real pipeline without screen capture: synthetic pixel
/// buffers → FrameEncoder (HEVC) → FrameStore → ClipExportJob (H.264 MP4) → read back.
final class PipelineTests: XCTestCase {

    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("RewindPipelineTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - Helpers

    private func makePixelBuffer(width: Int, height: Int, shade: UInt8) throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        let attributes: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault, width, height,
            kCVPixelFormatType_32BGRA, attributes as CFDictionary, &pixelBuffer
        )
        guard status == kCVReturnSuccess, let pixelBuffer else {
            throw XCTSkip("Could not allocate a \(width)x\(height) pixel buffer")
        }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        if let base = CVPixelBufferGetBaseAddress(pixelBuffer) {
            memset(base, Int32(shade), CVPixelBufferGetDataSize(pixelBuffer))
        }
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
        return pixelBuffer
    }

    /// Encodes `count` frames at `fps` starting at source time `start`.
    private func capture(
        into encoder: FrameEncoder,
        timeline: inout CaptureTimeline,
        width: Int,
        height: Int,
        fps: Int,
        count: Int,
        start: Double
    ) throws {
        try encoder.configure(EncoderConfiguration(width: width, height: height, frameRate: fps))
        for index in 0..<count {
            let source = CMTime(seconds: start + Double(index) / Double(fps), preferredTimescale: 1_000_000_000)
            let buffer = try makePixelBuffer(width: width, height: height, shade: UInt8((index * 7) % 255))
            encoder.encode(buffer, timestamp: timeline.rebase(source))
        }
        encoder.finish()
    }

    private func readBack(_ url: URL) async throws -> (duration: Double, size: CGSize, frames: Int) {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let size = try await track.load(.naturalSize)

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        reader.startReading()
        var frames = 0
        while let sample = output.copyNextSampleBuffer() {
            frames += CMSampleBufferGetNumSamples(sample)
        }
        return (CMTimeGetSeconds(duration), size, frames)
    }

    // MARK: - Tests

    func testEncodeStoreExportRoundTrip() async throws {
        let store = FrameStore(maxDuration: 30)
        let encoder = FrameEncoder { store.append($0) }
        var timeline = CaptureTimeline()

        try capture(into: encoder, timeline: &timeline, width: 640, height: 360, fps: 30, count: 90, start: 500)

        XCTAssertEqual(store.frameCount, 90)
        let snapshot = store.snapshot(duration: 2)
        XCTAssertEqual(snapshot.frames.first?.isKeyFrame, true)
        XCTAssertNotNil(snapshot.formatDescription)

        let url = directory.appendingPathComponent("roundtrip.mp4")
        var progressValues: [Double] = []
        let result = try ClipExportJob(snapshot: snapshot, outputURL: url).run { progressValues.append($0) }

        XCTAssertEqual(result.frameCount, snapshot.frames.count)
        XCTAssertEqual(result.droppedFrameCount, 0)
        XCTAssertGreaterThan(result.fileSize, 0)
        XCTAssertEqual(progressValues.last, 1.0)
        XCTAssertEqual(progressValues, progressValues.sorted())

        let file = try await readBack(url)
        XCTAssertEqual(file.frames, snapshot.frames.count)
        XCTAssertEqual(file.size, CGSize(width: 640, height: 360))
        XCTAssertEqual(file.duration, snapshot.duration + 1.0 / 30, accuracy: 0.05)
    }

    func testKeyframesArriveAboutOncePerSecondAtEveryFrameRate() throws {
        for fps in [10, 15, 24, 30] {
            let store = FrameStore(maxDuration: 60)
            let encoder = FrameEncoder { store.append($0) }
            var timeline = CaptureTimeline()

            try capture(into: encoder, timeline: &timeline, width: 320, height: 240, fps: fps, count: fps * 3, start: 0)

            let frames = store.snapshot(duration: 60).frames
            XCTAssertEqual(frames.count, fps * 3, "fps \(fps)")
            let keyTimes = frames.filter(\.isKeyFrame).map(\.presentationTime)
            XCTAssertGreaterThanOrEqual(keyTimes.count, 3, "fps \(fps)")
            for (previous, next) in zip(keyTimes, keyTimes.dropFirst()) {
                XCTAssertLessThanOrEqual(next - previous, 1.05, "fps \(fps)")
            }
        }
    }

    func testExportAcrossAStreamRestartWithANewFrameRate() async throws {
        // A frame-rate change restarts the stream and the encoder session but keeps
        // the buffer. The clip must span both segments.
        let store = FrameStore(maxDuration: 30)
        let encoder = FrameEncoder { store.append($0) }
        var timeline = CaptureTimeline()

        try capture(into: encoder, timeline: &timeline, width: 640, height: 360, fps: 30, count: 60, start: 9000)
        // Restarted stream: lower rate, and a source clock that starts over
        try capture(into: encoder, timeline: &timeline, width: 640, height: 360, fps: 10, count: 20, start: 0)

        XCTAssertEqual(store.frameCount, 80)
        XCTAssertTrue(store.isReady)

        let snapshot = store.snapshot(duration: 10)
        XCTAssertEqual(snapshot.frames.count, 80)

        let url = directory.appendingPathComponent("restart.mp4")
        let result = try ClipExportJob(snapshot: snapshot, outputURL: url).run()
        XCTAssertEqual(result.frameCount, 80)
        XCTAssertEqual(result.droppedFrameCount, 0)

        let file = try await readBack(url)
        XCTAssertEqual(file.frames, 80)
        XCTAssertEqual(file.duration, snapshot.duration + 1.0 / 30, accuracy: 0.05)
    }

    func testParallelExportsWhileRecordingContinues() async throws {
        let store = FrameStore(maxDuration: 30)
        let encoder = FrameEncoder { store.append($0) }
        var timeline = CaptureTimeline()
        try capture(into: encoder, timeline: &timeline, width: 640, height: 360, fps: 30, count: 60, start: 0)

        let snapshot = store.snapshot(duration: 10)
        XCTAssertEqual(snapshot.frames.count, 60)

        // Three exports of the same window run at once...
        let urls = (1...3).map { directory.appendingPathComponent("parallel-\($0).mp4") }
        let results = LockedBox<[Int: ExportResult]>([:])
        let group = DispatchGroup()
        for (index, url) in urls.enumerated() {
            DispatchQueue.global(qos: .utility).async(group: group) {
                if let result = try? ClipExportJob(snapshot: snapshot, outputURL: url).run() {
                    results.mutate { $0[index] = result }
                }
            }
        }

        // ...while the recording keeps filling the buffer
        try capture(into: encoder, timeline: &timeline, width: 640, height: 360, fps: 30, count: 30, start: 2)
        XCTAssertEqual(store.frameCount, 90)

        await withCheckedContinuation { continuation in
            group.notify(queue: .global()) { continuation.resume() }
        }

        let finished = results.value
        XCTAssertEqual(finished.count, 3)
        for (index, url) in urls.enumerated() {
            let result = try XCTUnwrap(finished[index])
            XCTAssertEqual(result.frameCount, 60)
            XCTAssertEqual(result.droppedFrameCount, 0)
            let file = try await readBack(url)
            XCTAssertEqual(file.frames, 60)
        }
    }

    func testHEVCExportCopiesFramesWithoutReencoding() async throws {
        let store = FrameStore(maxDuration: 30)
        let encoder = FrameEncoder { store.append($0) }
        var timeline = CaptureTimeline()
        try capture(into: encoder, timeline: &timeline, width: 1280, height: 720, fps: 30, count: 90, start: 0)

        let snapshot = store.snapshot(duration: 10)
        let url = directory.appendingPathComponent("copy.mp4")
        let result = try ClipExportJob(snapshot: snapshot, outputURL: url, format: .hevc).run()

        XCTAssertEqual(result.frameCount, 90)
        XCTAssertEqual(result.droppedFrameCount, 0)
        XCTAssertEqual(result.duration, 3.0, accuracy: 0.05)

        // The file holds the very bytes that were in the buffer
        let payload = snapshot.frames.reduce(0) { $0 + $1.data.count }
        XCTAssertGreaterThanOrEqual(Int(result.fileSize), payload)
        XCTAssertLessThan(Int(result.fileSize), payload + 100_000)

        let file = try await readBack(url)
        XCTAssertEqual(file.frames, 90)
        XCTAssertEqual(file.size, CGSize(width: 1280, height: 720))
        XCTAssertEqual(file.duration, 3.0, accuracy: 0.05)

        // Every frame of the copied clip decodes
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let codec = try await track.load(.formatDescriptions).first.map { CMFormatDescriptionGetMediaSubType($0) }
        XCTAssertEqual(codec, kCMVideoCodecType_HEVC)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        )
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var decoded = 0
        while let sample = output.copyNextSampleBuffer() {
            if CMSampleBufferGetImageBuffer(sample) != nil { decoded += 1 }
        }
        XCTAssertEqual(reader.status, .completed)
        XCTAssertEqual(decoded, 90)
    }

    func testHEVCExportAcrossEncoderChangesCopiesEveryFrame() async throws {
        let store = FrameStore(maxDuration: 30)
        let encoder = FrameEncoder { store.append($0) }
        var timeline = CaptureTimeline()
        // A frame-rate change, then a bitrate (quality) change, all in one buffer
        try capture(into: encoder, timeline: &timeline, width: 640, height: 360, fps: 30, count: 30, start: 0)
        try capture(into: encoder, timeline: &timeline, width: 640, height: 360, fps: 15, count: 15, start: 2)
        try encoder.configure(EncoderConfiguration(width: 640, height: 360, frameRate: 15, bitsPerPixel: 5.0))
        for index in 0..<15 {
            let source = CMTime(seconds: 4 + Double(index) / 15, preferredTimescale: 1_000_000_000)
            let buffer = try makePixelBuffer(width: 640, height: 360, shade: UInt8(index * 9))
            encoder.encode(buffer, timestamp: timeline.rebase(source))
        }
        encoder.finish()

        let snapshot = store.snapshot(duration: 30)
        XCTAssertEqual(snapshot.frames.count, 60)

        let url = directory.appendingPathComponent("mixed.mp4")
        let started = Date()
        let result = try ClipExportJob(snapshot: snapshot, outputURL: url, format: .hevc).run()
        XCTAssertEqual(result.frameCount, 60)
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.0)

        // Copied, not re-encoded: the file is the buffered bytes plus a little overhead
        let payload = snapshot.frames.reduce(0) { $0 + $1.data.count }
        XCTAssertLessThan(Int(result.fileSize), payload + 100_000)

        // Every frame decodes, across the format changes
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        )
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var decoded = 0
        while let sample = output.copyNextSampleBuffer() {
            if CMSampleBufferGetImageBuffer(sample) != nil { decoded += 1 }
        }
        XCTAssertEqual(reader.status, .completed)
        XCTAssertEqual(decoded, 60)
    }

    func testCancelledExportThrowsAndLeavesNoFile() throws {
        let store = FrameStore(maxDuration: 30)
        let encoder = FrameEncoder { store.append($0) }
        var timeline = CaptureTimeline()
        try capture(into: encoder, timeline: &timeline, width: 320, height: 240, fps: 30, count: 30, start: 0)

        let url = directory.appendingPathComponent("cancelled.mp4")
        let job = ClipExportJob(snapshot: store.snapshot(duration: 10), outputURL: url)
        job.cancel()

        XCTAssertThrowsError(try job.run()) { error in
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testExportWithUndecodableFramesFailsAndLeavesNoFile() throws {
        // Real format description, garbage payloads: nothing can be decoded
        let store = FrameStore(maxDuration: 30)
        let encoder = FrameEncoder { store.append($0) }
        var timeline = CaptureTimeline()
        try capture(into: encoder, timeline: &timeline, width: 320, height: 240, fps: 30, count: 5, start: 0)
        let format = try XCTUnwrap(store.snapshot(duration: 10).formatDescription)

        let garbage = (0..<10).map { index in
            CompressedFrame(
                data: Data(repeating: 0xAB, count: 256),
                timestamp: CMTime(value: CMTimeValue(index), timescale: 30),
                isKeyFrame: index == 0,
                formatDescription: format
            )
        }

        let url = directory.appendingPathComponent("garbage.mp4")
        let job = ClipExportJob(snapshot: FrameSnapshot(frames: garbage), outputURL: url)

        XCTAssertThrowsError(try job.run()) { error in
            guard case ExportError.noFramesWritten = error else {
                return XCTFail("unexpected error \(error)")
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testEmptySnapshotFails() {
        let url = directory.appendingPathComponent("empty.mp4")
        XCTAssertThrowsError(try ClipExportJob(snapshot: FrameSnapshot(frames: []), outputURL: url).run()) { error in
            guard case ExportError.noFrames = error else {
                return XCTFail("unexpected error \(error)")
            }
        }
    }

    func testExportAtHighResolutions() async throws {
        // Display-sized frames, including 5K and 6K, to check the H.264 writer copes
        for (width, height) in [(3024, 1964), (5120, 2880), (6016, 3384)] {
            let store = FrameStore(maxDuration: 30)
            let encoder = FrameEncoder { store.append($0) }
            var timeline = CaptureTimeline()
            try capture(into: encoder, timeline: &timeline, width: width, height: height, fps: 30, count: 12, start: 0)
            XCTAssertEqual(store.frameCount, 12, "\(width)x\(height)")

            let url = directory.appendingPathComponent("hires-\(width).mp4")
            let result = try ClipExportJob(snapshot: store.snapshot(duration: 10), outputURL: url).run()
            XCTAssertEqual(result.frameCount, 12, "\(width)x\(height)")

            let file = try await readBack(url)
            XCTAssertEqual(file.frames, 12, "\(width)x\(height)")
            XCTAssertEqual(file.size, CGSize(width: width, height: height))
        }
    }
}

/// Minimal lock-guarded value for collecting results from concurrent work.
private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) {
        stored = value
    }

    var value: Value {
        lock.withLock { stored }
    }

    func mutate(_ body: (inout Value) -> Void) {
        lock.withLock { body(&stored) }
    }
}
