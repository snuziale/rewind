import Foundation
import AVFoundation
import CoreMedia
import VideoToolbox
import os.log

// MARK: - Export Result

struct ExportResult: Sendable {
    let url: URL
    let duration: TimeInterval
    /// Frames written to the file.
    let frameCount: Int
    /// Frames that could not be decoded or appended.
    let droppedFrameCount: Int
    let fileSize: Int64
}

// MARK: - Export Errors

enum ExportError: LocalizedError {
    case noFrames
    case noFormatDescription
    case configurationFailed(String)
    case decompressionFailed(String)
    case noFramesWritten
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .noFrames:
            return "No frames available to export"
        case .noFormatDescription:
            return "No video format description available"
        case .configurationFailed(let reason):
            return "Export configuration failed: \(reason)"
        case .decompressionFailed(let reason):
            return "Frame decompression failed: \(reason)"
        case .noFramesWritten:
            return "None of the captured frames could be written to the clip"
        case .writeFailed(let reason):
            return "Failed to write video: \(reason)"
        }
    }
}

// MARK: - Clip Export Job

/// Writes one snapshot to an MP4, either by copying the buffered HEVC video
/// (fast, lossless) or by re-encoding it to H.264 (slow, plays everywhere). `run` is synchronous and blocking: call it
/// from a dedicated queue, never from the main thread or a Swift concurrency thread.
/// On any failure or cancellation the partial file is removed.
final class ClipExportJob: @unchecked Sendable {

    private let snapshot: FrameSnapshot
    private let outputURL: URL

    private let format: ClipFormat
    private let bitsPerPixel: Double
    private let lock = NSLock()
    private var cancelled = false

    private let logger = Logger(subsystem: "com.rewind.app", category: "ClipExportJob")

    /// - Parameter bitsPerPixel: bits per pixel per second for the H.264 output.
    /// - Parameter format: `.hevc` copies the buffered video into the file as is;
    ///   `.h264` decodes and re-encodes every frame.
    init(snapshot: FrameSnapshot, outputURL: URL, format: ClipFormat = .h264, bitsPerPixel: Double = 4.0) {
        self.snapshot = snapshot
        self.outputURL = outputURL
        self.format = format
        self.bitsPerPixel = bitsPerPixel
    }

    /// Requests cancellation. `run` throws `CancellationError` at the next frame.
    func cancel() {
        lock.withLock { cancelled = true }
    }

    private var isCancelled: Bool {
        lock.withLock { cancelled }
    }

    // MARK: - Run

    /// Decodes and writes every frame. `progress` is called on the calling thread
    /// with values in 0...1, at most once per percent.
    func run(progress: (Double) -> Void = { _ in }) throws -> ExportResult {
        let frames = snapshot.frames
        guard let firstFrame = frames.first else {
            throw ExportError.noFrames
        }
        guard let formatDescription = snapshot.formatDescription else {
            throw ExportError.noFormatDescription
        }

        if format == .hevc {
            return try copyFrames(frames, formatDescription: formatDescription, progress: progress)
        }

        let dimensions = CMVideoFormatDescriptionGetDimensions(formatDescription)
        let width = Int(dimensions.width)
        let height = Int(dimensions.height)

        let fileManager = FileManager.default
        try fileManager.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? fileManager.removeItem(at: outputURL)

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)

        // H.264 output for wide compatibility
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: Int(Double(width * height) * bitsPerPixel),
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoMaxKeyFrameIntervalKey: 30,
                AVVideoExpectedSourceFrameRateKey: 30
            ] as [String: Any]
        ]

        let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        input.expectsMediaDataInRealTime = false

        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()
            ]
        )

        guard writer.canAdd(input) else {
            throw ExportError.configurationFailed("Cannot add video input to asset writer")
        }
        writer.add(input)

        guard writer.startWriting() else {
            try? fileManager.removeItem(at: outputURL)
            throw writer.error ?? ExportError.configurationFailed("Failed to start writing")
        }
        writer.startSession(atSourceTime: .zero)

        var succeeded = false
        defer {
            if !succeeded {
                if writer.status == .writing {
                    writer.cancelWriting()
                }
                try? fileManager.removeItem(at: outputURL)
            }
        }

        let decoder = FrameDecoder(width: width, height: height)
        defer { decoder.invalidate() }

        let baseTime = firstFrame.timestamp
        var lastWrittenTime: CMTime?
        var writtenFrames = 0
        var droppedFrames = 0
        var lastReportedPercent = -1

        logger.info("Exporting \(frames.count) frames, \(width)x\(height)")

        for (index, frame) in frames.enumerated() {
            if isCancelled {
                throw CancellationError()
            }

            try autoreleasepool {
                guard let pixelBuffer = decoder.decode(frame) else {
                    droppedFrames += 1
                    return
                }

                let presentationTime = CMTimeSubtract(frame.timestamp, baseTime)
                if let lastWrittenTime, CMTimeCompare(presentationTime, lastWrittenTime) <= 0 {
                    droppedFrames += 1
                    return
                }

                while !input.isReadyForMoreMediaData {
                    guard writer.status == .writing else {
                        throw writer.error ?? ExportError.writeFailed("Asset writer stopped unexpectedly")
                    }
                    if isCancelled {
                        throw CancellationError()
                    }
                    Thread.sleep(forTimeInterval: 0.002)
                }

                if adaptor.append(pixelBuffer, withPresentationTime: presentationTime) {
                    writtenFrames += 1
                    lastWrittenTime = presentationTime
                } else if writer.status != .writing {
                    throw writer.error ?? ExportError.writeFailed("Asset writer rejected a frame")
                } else {
                    droppedFrames += 1
                }
            }

            let percent = (index + 1) * 100 / frames.count
            if percent != lastReportedPercent {
                lastReportedPercent = percent
                progress(Double(percent) / 100)
            }
        }

        guard writtenFrames > 0, let lastWrittenTime else {
            logger.error("Export produced no frames (\(droppedFrames) dropped)")
            throw ExportError.noFramesWritten
        }

        // Give the last frame a visible duration instead of ending on it
        let endTime = CMTimeAdd(lastWrittenTime, CMTime(value: 1, timescale: 30))
        input.markAsFinished()
        writer.endSession(atSourceTime: endTime)

        let finished = DispatchSemaphore(value: 0)
        writer.finishWriting {
            finished.signal()
        }
        finished.wait()

        guard writer.status == .completed else {
            throw writer.error ?? ExportError.writeFailed("Asset writer did not complete")
        }

        succeeded = true

        let attributes = try? fileManager.attributesOfItem(atPath: outputURL.path)
        let fileSize = (attributes?[.size] as? NSNumber)?.int64Value ?? 0

        if droppedFrames > 0 {
            logger.warning("Export dropped \(droppedFrames) of \(frames.count) frames")
        }

        return ExportResult(
            url: outputURL,
            duration: CMTimeGetSeconds(endTime),
            frameCount: writtenFrames,
            droppedFrameCount: droppedFrames,
            fileSize: fileSize
        )
    }
}

// MARK: - Copy Without Re-encoding

extension ClipExportJob {

    /// Writes the compressed frames straight into the file. No decoding or
    /// encoding happens, so this takes a fraction of a second and loses nothing.
    fileprivate func copyFrames(
        _ frames: [CompressedFrame],
        formatDescription: CMFormatDescription,
        progress: (Double) -> Void
    ) throws -> ExportResult {
        let fileManager = FileManager.default
        try fileManager.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? fileManager.removeItem(at: outputURL)

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: formatDescription)
        input.expectsMediaDataInRealTime = false

        guard writer.canAdd(input) else {
            throw ExportError.configurationFailed("Cannot add video input to asset writer")
        }
        writer.add(input)

        guard writer.startWriting() else {
            try? fileManager.removeItem(at: outputURL)
            throw writer.error ?? ExportError.configurationFailed("Failed to start writing")
        }
        writer.startSession(atSourceTime: .zero)

        var succeeded = false
        defer {
            if !succeeded {
                if writer.status == .writing {
                    writer.cancelWriting()
                }
                try? fileManager.removeItem(at: outputURL)
            }
        }

        // The buffer can span an encoder reconfiguration (a frame-rate or quality
        // change). Each frame is written with the format it was encoded with, and
        // the writer starts a new sample description where the format changes.
        var currentFormat = formatDescription

        let baseTime = frames[0].timestamp
        let fallbackDuration = CMTime(value: 1, timescale: 30)
        var endTime = CMTime.zero
        var lastReportedPercent = -1

        logger.info("Copying \(frames.count) frames")

        for (index, frame) in frames.enumerated() {
            if isCancelled {
                throw CancellationError()
            }

            let presentationTime = CMTimeSubtract(frame.timestamp, baseTime)
            let duration = index + 1 < frames.count
                ? CMTimeSubtract(frames[index + 1].timestamp, frame.timestamp)
                : fallbackDuration

            if let frameFormat = frame.formatDescription {
                currentFormat = frameFormat
            }

            guard let sampleBuffer = makeCompressedSampleBuffer(
                for: frame,
                format: currentFormat,
                presentationTime: presentationTime,
                duration: duration
            ) else {
                throw ExportError.writeFailed("Could not package frame \(index)")
            }

            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing else {
                    throw writer.error ?? ExportError.writeFailed("Asset writer stopped unexpectedly")
                }
                if isCancelled {
                    throw CancellationError()
                }
                Thread.sleep(forTimeInterval: 0.002)
            }

            guard input.append(sampleBuffer) else {
                throw writer.error ?? ExportError.writeFailed("Asset writer rejected a frame")
            }
            endTime = CMTimeAdd(presentationTime, duration)

            let percent = (index + 1) * 100 / frames.count
            if percent != lastReportedPercent {
                lastReportedPercent = percent
                progress(Double(percent) / 100)
            }
        }

        input.markAsFinished()
        writer.endSession(atSourceTime: endTime)

        let finished = DispatchSemaphore(value: 0)
        writer.finishWriting {
            finished.signal()
        }
        finished.wait()

        guard writer.status == .completed else {
            throw writer.error ?? ExportError.writeFailed("Asset writer did not complete")
        }

        succeeded = true

        let attributes = try? fileManager.attributesOfItem(atPath: outputURL.path)
        let fileSize = (attributes?[.size] as? NSNumber)?.int64Value ?? 0

        return ExportResult(
            url: outputURL,
            duration: CMTimeGetSeconds(endTime),
            frameCount: frames.count,
            droppedFrameCount: 0,
            fileSize: fileSize
        )
    }
}

// MARK: - Frame Decoder

/// Carries the decoded buffer out of the (synchronously invoked) decode handler.
private final class DecodedFrame: @unchecked Sendable {
    var pixelBuffer: CVPixelBuffer?
}

/// Synchronous HEVC decoder. Rebuilds its session whenever a frame arrives with a
/// format description the current session cannot accept (e.g. after the encoder
/// was reconfigured mid-buffer).
private final class FrameDecoder {

    private let width: Int
    private let height: Int
    private var session: VTDecompressionSession?
    private var formatDescription: CMFormatDescription?

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    func invalidate() {
        if let session {
            VTDecompressionSessionInvalidate(session)
        }
        session = nil
        formatDescription = nil
    }

    func decode(_ frame: CompressedFrame) -> CVPixelBuffer? {
        guard let format = frame.formatDescription ?? formatDescription,
              let session = session(for: format),
              let sampleBuffer = makeSampleBuffer(for: frame, format: format) else {
            return nil
        }

        // No async flag: the handler runs before DecodeFrame returns
        let result = DecodedFrame()
        let status = VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sampleBuffer,
            flags: [],
            infoFlagsOut: nil
        ) { decodeStatus, _, imageBuffer, _, _ in
            if decodeStatus == noErr {
                result.pixelBuffer = imageBuffer
            }
        }

        return status == noErr ? result.pixelBuffer : nil
    }

    private func session(for format: CMFormatDescription) -> VTDecompressionSession? {
        if let session, VTDecompressionSessionCanAcceptFormatDescription(session, formatDescription: format) {
            formatDescription = format
            return session
        }

        invalidate()

        let destinationAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()
        ]

        var newSession: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: format,
            decoderSpecification: nil,
            imageBufferAttributes: destinationAttributes as CFDictionary,
            outputCallback: nil,
            decompressionSessionOut: &newSession
        )

        guard status == noErr, let newSession else { return nil }

        session = newSession
        formatDescription = format
        return newSession
    }

    private func makeSampleBuffer(for frame: CompressedFrame, format: CMFormatDescription) -> CMSampleBuffer? {
        makeCompressedSampleBuffer(for: frame, format: format, presentationTime: frame.timestamp, duration: .invalid)
    }
}

/// Wraps one compressed frame in a sample buffer with the given timing.
private func makeCompressedSampleBuffer(
    for frame: CompressedFrame,
    format: CMFormatDescription,
    presentationTime: CMTime,
    duration: CMTime
) -> CMSampleBuffer? {
    do {
        let dataCount = frame.data.count

        var blockBuffer: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: dataCount,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: dataCount,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr, let blockBuffer else { return nil }

        status = frame.data.withUnsafeBytes { bytes -> OSStatus in
            guard let baseAddress = bytes.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(
                with: baseAddress,
                blockBuffer: blockBuffer,
                offsetIntoDestination: 0,
                dataLength: dataCount
            )
        }
        guard status == noErr else { return nil }

        var timing = CMSampleTimingInfo(
            duration: duration,
            presentationTimeStamp: presentationTime,
            decodeTimeStamp: .invalid
        )
        var sampleSize = dataCount
        var sampleBuffer: CMSampleBuffer?

        status = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: format,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )

        guard status == noErr, let sampleBuffer else { return nil }

        // Players need to know which samples they can start decoding from
        if !frame.isKeyFrame,
           let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dictionary,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }

        return sampleBuffer
    }
}
