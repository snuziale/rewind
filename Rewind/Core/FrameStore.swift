import Foundation
import CoreMedia

// MARK: - Compressed Frame

/// One encoded video frame, as produced by `FrameEncoder`.
struct CompressedFrame: @unchecked Sendable {
    /// Encoded sample data (length-prefixed NAL units).
    let data: Data
    /// Position on the capture timeline.
    let timestamp: CMTime
    let isKeyFrame: Bool
    /// The encoder's format description (carries the HEVC parameter sets).
    let formatDescription: CMFormatDescription?
    /// `timestamp` in seconds.
    let presentationTime: TimeInterval

    init(data: Data, timestamp: CMTime, isKeyFrame: Bool, formatDescription: CMFormatDescription?) {
        self.data = data
        self.timestamp = timestamp
        self.isKeyFrame = isKeyFrame
        self.formatDescription = formatDescription
        self.presentationTime = CMTimeGetSeconds(timestamp)
    }
}

// MARK: - Snapshot

/// An immutable, decodable run of frames taken from a `FrameStore`.
/// Always starts on a keyframe (or is empty).
struct FrameSnapshot: @unchecked Sendable {
    let frames: [CompressedFrame]

    var isEmpty: Bool { frames.isEmpty }

    var formatDescription: CMFormatDescription? { frames.first?.formatDescription }

    var duration: TimeInterval {
        guard let first = frames.first, let last = frames.last else { return 0 }
        return last.presentationTime - first.presentationTime
    }
}

// MARK: - Frame Store

/// Thread-safe rolling store of compressed frames.
///
/// Invariants:
/// - the first stored frame is always a keyframe, so the contents are decodable;
/// - timestamps are strictly increasing;
/// - frames older than `maxDuration` are evicted, but only up to a keyframe.
final class FrameStore: @unchecked Sendable {

    private let lock = NSLock()
    private var frames: [CompressedFrame] = []
    private var byteCount = 0
    private var _maxDuration: TimeInterval

    init(maxDuration: TimeInterval) {
        self._maxDuration = maxDuration
    }

    // MARK: - Stats

    /// Maximum duration of video to keep.
    var maxDuration: TimeInterval {
        get { lock.withLock { _maxDuration } }
        set {
            lock.withLock {
                _maxDuration = newValue
                trimLocked()
            }
        }
    }

    /// Time span covered by the stored frames.
    var currentDuration: TimeInterval {
        lock.withLock {
            guard let first = frames.first, let last = frames.last else { return 0 }
            return last.presentationTime - first.presentationTime
        }
    }

    var frameCount: Int {
        lock.withLock { frames.count }
    }

    /// Bytes of encoded data currently held.
    var estimatedMemoryUsage: Int {
        lock.withLock { byteCount }
    }

    /// Whether there is enough video to be worth exporting.
    var isReady: Bool {
        currentDuration >= 1.0
    }

    // MARK: - Mutation

    /// Appends a frame and evicts old ones.
    /// Returns false if the frame was rejected because it would break an invariant:
    /// a non-keyframe into an empty store, or a timestamp that does not advance.
    @discardableResult
    func append(_ frame: CompressedFrame) -> Bool {
        lock.withLock {
            if let last = frames.last {
                guard frame.presentationTime > last.presentationTime else { return false }
            } else {
                guard frame.isKeyFrame else { return false }
            }
            frames.append(frame)
            byteCount += frame.data.count
            trimLocked()
            return true
        }
    }

    func clear() {
        lock.withLock {
            frames.removeAll(keepingCapacity: true)
            byteCount = 0
        }
    }

    // MARK: - Snapshot

    /// Returns the frames covering the last `duration` seconds, extended back to the
    /// nearest keyframe so the result is decodable from its first frame.
    func snapshot(duration: TimeInterval) -> FrameSnapshot {
        lock.withLock {
            guard let last = frames.last else { return FrameSnapshot(frames: []) }
            let start = Self.windowStart(in: frames, cutoff: last.presentationTime - duration)
            return FrameSnapshot(frames: Array(frames[start...]))
        }
    }

    // MARK: - Private

    private func trimLocked() {
        guard let last = frames.last else { return }
        let start = Self.windowStart(in: frames, cutoff: last.presentationTime - _maxDuration)
        guard start > 0 else { return }
        for frame in frames[..<start] {
            byteCount -= frame.data.count
        }
        frames.removeFirst(start)
    }

    /// Index of the last keyframe at or before the first frame with time >= `cutoff`.
    /// Relies on `frames[0]` being a keyframe.
    private static func windowStart(in frames: [CompressedFrame], cutoff: TimeInterval) -> Int {
        var keyIndex = 0
        for (index, frame) in frames.enumerated() {
            if frame.isKeyFrame { keyIndex = index }
            if frame.presentationTime >= cutoff { break }
        }
        return keyIndex
    }
}
