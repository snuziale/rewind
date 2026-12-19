import Foundation
import CoreMedia
import CoreVideo
import VideoToolbox
import os.log

// MARK: - Configuration

struct EncoderConfiguration: Equatable, Sendable {
    let width: Int
    let height: Int
    /// Capture rate in frames per second.
    let frameRate: Int
    /// Bits per pixel per second the encoder aims for.
    var bitsPerPixel: Double = 2.5

    /// Target average bitrate in bits per second.
    var averageBitRate: Int {
        Int(Double(width * height) * bitsPerPixel)
    }

    var frameDuration: CMTime {
        CMTime(value: 1, timescale: CMTimeScale(max(frameRate, 1)))
    }
}

enum EncoderError: LocalizedError {
    case sessionCreationFailed(OSStatus)

    var errorDescription: String? {
        switch self {
        case .sessionCreationFailed(let status):
            return "Could not create the video encoder (error \(status))"
        }
    }
}

// MARK: - Frame Encoder

/// Real-time HEVC encoder. Takes raw pixel buffers and hands compressed frames to
/// `output`, in order, on a VideoToolbox thread.
final class FrameEncoder: @unchecked Sendable {

    typealias Output = @Sendable (CompressedFrame) -> Void

    private let lock = NSLock()
    private var session: VTCompressionSession?
    private var _configuration: EncoderConfiguration?
    private let output: Output

    private let logger = Logger(subsystem: "com.rewind.app", category: "FrameEncoder")

    init(output: @escaping Output) {
        self.output = output
    }

    deinit {
        invalidate()
    }

    /// The configuration of the live session, if any.
    var configuration: EncoderConfiguration? {
        lock.withLock { _configuration }
    }

    // MARK: - Session Lifecycle

    /// Creates the compression session, replacing any existing one. Pending frames
    /// of the old session are flushed to `output` first. No-op if nothing changed.
    func configure(_ configuration: EncoderConfiguration) throws {
        lock.lock()
        defer { lock.unlock() }

        if session != nil, _configuration == configuration {
            return
        }

        invalidateLocked()

        // Prefer hardware encoding, allow software fallback
        let encoderSpecification: [String: Any] = [
            kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder as String: true,
            kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder as String: false
        ]

        var newSession: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(configuration.width),
            height: Int32(configuration.height),
            codecType: kCMVideoCodecType_HEVC,
            encoderSpecification: encoderSpecification as CFDictionary,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &newSession
        )

        guard status == noErr, let newSession else {
            logger.error("Failed to create compression session: \(status)")
            throw EncoderError.sessionCreationFailed(status)
        }

        // Real-time, low latency, one keyframe per second so the store can trim
        // and snapshot on one-second boundaries.
        let frameRate = configuration.frameRate
        VTSessionSetProperty(newSession, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(newSession, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(newSession, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: frameRate as CFNumber)
        VTSessionSetProperty(newSession, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: 1.0 as CFNumber)
        VTSessionSetProperty(newSession, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: frameRate as CFNumber)
        VTSessionSetProperty(newSession, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_HEVC_Main_AutoLevel)

        let bitRate = configuration.averageBitRate
        VTSessionSetProperty(newSession, key: kVTCompressionPropertyKey_AverageBitRate, value: bitRate as CFNumber)

        // Hard ceiling as [bytes, seconds]. Note this is in bytes, so it sits at
        // 12x the average bitrate: a guard against runaway output, not a tight cap.
        let limits: [Double] = [Double(bitRate) * 1.5, 1.0]
        VTSessionSetProperty(newSession, key: kVTCompressionPropertyKey_DataRateLimits, value: limits as CFArray)

        VTCompressionSessionPrepareToEncodeFrames(newSession)

        session = newSession
        _configuration = configuration
        logger.info("Compression session created: \(configuration.width)x\(configuration.height) @ \(frameRate)fps, \(bitRate / 1000)kbps")
    }

    /// Blocks until every frame submitted so far has been delivered to `output`.
    func finish() {
        lock.withLock {
            if let session {
                VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
            }
        }
    }

    /// Flushes pending frames and tears the session down.
    func invalidate() {
        lock.withLock { invalidateLocked() }
    }

    private func invalidateLocked() {
        guard let session else { return }
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
        VTCompressionSessionInvalidate(session)
        self.session = nil
        _configuration = nil
    }

    // MARK: - Encoding

    /// Submits a frame for encoding. Safe to call from any thread; frames submitted
    /// while no session exists are dropped.
    func encode(_ pixelBuffer: CVPixelBuffer, timestamp: CMTime) {
        let (currentSession, frameDuration) = lock.withLock { (session, _configuration?.frameDuration) }
        guard let currentSession, let frameDuration else { return }

        let status = VTCompressionSessionEncodeFrame(
            currentSession,
            imageBuffer: pixelBuffer,
            presentationTimeStamp: timestamp,
            duration: frameDuration,
            frameProperties: nil,
            infoFlagsOut: nil
        ) { [weak self] status, infoFlags, sampleBuffer in
            guard let self else { return }
            if infoFlags.contains(.frameDropped) {
                self.logger.error("Encoder dropped a frame")
                return
            }
            guard status == noErr, let sampleBuffer else {
                self.logger.error("Compression failed: \(status)")
                return
            }
            if let frame = Self.makeFrame(from: sampleBuffer) {
                self.output(frame)
            }
        }

        if status != noErr {
            logger.error("Failed to encode frame: \(status)")
        }
    }

    private static func makeFrame(from sampleBuffer: CMSampleBuffer) -> CompressedFrame? {
        guard let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return nil }

        let length = CMBlockBufferGetDataLength(dataBuffer)
        guard length > 0 else { return nil }

        var data = Data(count: length)
        let copyStatus = data.withUnsafeMutableBytes { bytes -> OSStatus in
            guard let baseAddress = bytes.baseAddress else { return -1 }
            return CMBlockBufferCopyDataBytes(dataBuffer, atOffset: 0, dataLength: length, destination: baseAddress)
        }
        guard copyStatus == noErr else { return nil }

        // A sample is a keyframe unless it carries the NotSync attachment
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]]
        let isKeyFrame = !(attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)

        return CompressedFrame(
            data: data,
            timestamp: CMSampleBufferGetPresentationTimeStamp(sampleBuffer),
            isKeyFrame: isKeyFrame,
            formatDescription: CMSampleBufferGetFormatDescription(sampleBuffer)
        )
    }
}
