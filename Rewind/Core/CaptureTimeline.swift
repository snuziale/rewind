import CoreMedia

/// Maps capture-stream timestamps onto one strictly increasing timeline that starts
/// at zero and survives stream restarts.
///
/// The frame store outlives individual capture streams (a frame-rate change or an
/// error retry starts a new stream but keeps the buffered video), so timestamps must
/// never restart. While the source clock keeps advancing, gaps are preserved as-is;
/// if it ever goes backwards (a new stream with its own clock), the new frames are
/// spliced in directly after the last one.
struct CaptureTimeline {

    /// Spacing used when splicing frames from a clock that went backwards.
    static let spliceGap = CMTime(value: 1, timescale: 60)

    private var offset: CMTime?
    private var last: CMTime?

    /// Converts a source timestamp into a timeline timestamp.
    mutating func rebase(_ source: CMTime) -> CMTime {
        let currentOffset = offset ?? source
        var output = CMTimeSubtract(source, currentOffset)

        if let last, CMTimeCompare(output, last) <= 0 {
            output = CMTimeAdd(last, Self.spliceGap)
            offset = CMTimeSubtract(source, output)
        } else {
            offset = currentOffset
        }

        last = output
        return output
    }
}
