import XCTest
import CoreMedia
@testable import RewindCore

final class CaptureTimelineTests: XCTestCase {

    private func time(_ seconds: Double) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: 1_000_000)
    }

    func testFirstFrameIsZero() {
        var timeline = CaptureTimeline()
        XCTAssertEqual(CMTimeGetSeconds(timeline.rebase(time(123_456.5))), 0, accuracy: 1e-6)
    }

    func testPreservesSpacingAndGapsOnTheSameClock() {
        var timeline = CaptureTimeline()
        _ = timeline.rebase(time(1000))
        XCTAssertEqual(CMTimeGetSeconds(timeline.rebase(time(1000.1))), 0.1, accuracy: 1e-6)
        // A stream restart on the same host clock shows up as a real gap
        XCTAssertEqual(CMTimeGetSeconds(timeline.rebase(time(1003))), 3.0, accuracy: 1e-6)
        XCTAssertEqual(CMTimeGetSeconds(timeline.rebase(time(1003.1))), 3.1, accuracy: 1e-6)
    }

    func testSplicesWhenTheSourceClockRestarts() {
        var timeline = CaptureTimeline()
        _ = timeline.rebase(time(1000))
        let last = timeline.rebase(time(1010))

        // New stream whose clock starts over
        let spliced = timeline.rebase(time(5))
        XCTAssertEqual(CMTimeCompare(spliced, last), 1)
        XCTAssertEqual(
            CMTimeGetSeconds(spliced) - CMTimeGetSeconds(last),
            CMTimeGetSeconds(CaptureTimeline.spliceGap),
            accuracy: 1e-6
        )

        // Spacing on the new clock is preserved after the splice
        let next = timeline.rebase(time(5.5))
        XCTAssertEqual(CMTimeGetSeconds(next) - CMTimeGetSeconds(spliced), 0.5, accuracy: 1e-6)
    }

    func testOutputIsStrictlyIncreasingForArbitraryInput() {
        var timeline = CaptureTimeline()
        let sources: [Double] = [50, 50.1, 50.1, 49, 49.2, 0, 0, 700, 3, 3.03, 3.03]
        var previous: CMTime?
        for source in sources {
            let output = timeline.rebase(time(source))
            if let previous {
                XCTAssertEqual(CMTimeCompare(output, previous), 1, "not increasing at source \(source)")
            }
            previous = output
        }
    }

    func testRestartedStreamFramesAreAcceptedByTheStore() {
        // The bug this guards against: a restarted stream rebased to zero while the
        // store still held frames from the previous stream.
        var timeline = CaptureTimeline()
        let store = FrameStore(maxDuration: 10)

        func capture(from start: Double, seconds: Int) {
            for index in 0..<(seconds * 10) {
                let timestamp = timeline.rebase(time(start + Double(index) / 10))
                let accepted = store.append(CompressedFrame(
                    data: Data(count: 1),
                    timestamp: timestamp,
                    isKeyFrame: index % 10 == 0,
                    formatDescription: nil
                ))
                XCTAssertTrue(accepted)
            }
        }

        capture(from: 9000, seconds: 8)
        capture(from: 0, seconds: 8)

        XCTAssertGreaterThan(store.currentDuration, 10)
        XCTAssertLessThanOrEqual(store.currentDuration, 11.1)
        XCTAssertTrue(store.isReady)
    }
}
