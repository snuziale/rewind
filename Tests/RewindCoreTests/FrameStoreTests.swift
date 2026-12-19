import XCTest
import CoreMedia
@testable import RewindCore

final class FrameStoreTests: XCTestCase {

    /// A frame at `time` seconds carrying `size` bytes.
    private func frame(_ time: Double, key: Bool = false, size: Int = 10) -> CompressedFrame {
        CompressedFrame(
            data: Data(count: size),
            timestamp: CMTime(seconds: time, preferredTimescale: 600),
            isKeyFrame: key,
            formatDescription: nil
        )
    }

    /// Fills the store at `fps` with a keyframe every second, from `start` for `seconds`.
    private func fill(_ store: FrameStore, from start: Double = 0, seconds: Int, fps: Int = 10) {
        for index in 0..<(seconds * fps) {
            store.append(frame(start + Double(index) / Double(fps), key: index % fps == 0))
        }
    }

    func testRejectsNonKeyframeIntoEmptyStore() {
        let store = FrameStore(maxDuration: 10)
        XCTAssertFalse(store.append(frame(0)))
        XCTAssertEqual(store.frameCount, 0)
        XCTAssertTrue(store.append(frame(0.1, key: true)))
        XCTAssertEqual(store.frameCount, 1)
    }

    func testRejectsTimestampsThatDoNotAdvance() {
        let store = FrameStore(maxDuration: 10)
        XCTAssertTrue(store.append(frame(5, key: true)))
        XCTAssertFalse(store.append(frame(5)))
        XCTAssertFalse(store.append(frame(0, key: true)), "a restarted timeline must not be mixed in")
        XCTAssertTrue(store.append(frame(5.1)))
        XCTAssertEqual(store.frameCount, 2)
    }

    func testTrimsToMaxDurationOnKeyframeBoundary() {
        let store = FrameStore(maxDuration: 3)
        fill(store, seconds: 10)

        let snapshot = store.snapshot(duration: 100)
        XCTAssertEqual(snapshot.frames.first?.isKeyFrame, true)
        // Last frame is at 9.9, cutoff 6.9: the covering keyframe is at 6.0
        XCTAssertEqual(snapshot.frames.first?.presentationTime ?? -1, 6.0, accuracy: 0.001)
        XCTAssertEqual(store.currentDuration, 3.9, accuracy: 0.001)
    }

    func testDurationNeverExceedsMaxPlusOneKeyframeInterval() {
        let store = FrameStore(maxDuration: 5)
        fill(store, seconds: 120)
        XCTAssertLessThanOrEqual(store.currentDuration, 6.0)
        XCTAssertGreaterThanOrEqual(store.currentDuration, 5.0)
    }

    func testSnapshotCoversRequestedWindowFromAKeyframe() {
        let store = FrameStore(maxDuration: 30)
        fill(store, seconds: 20)

        let snapshot = store.snapshot(duration: 5)
        // Last frame at 19.9, cutoff 14.9: keyframe at 14.0
        XCTAssertEqual(snapshot.frames.first?.isKeyFrame, true)
        XCTAssertEqual(snapshot.frames.first?.presentationTime ?? -1, 14.0, accuracy: 0.001)
        XCTAssertEqual(snapshot.frames.last?.presentationTime ?? -1, 19.9, accuracy: 0.001)
        XCTAssertEqual(snapshot.duration, 5.9, accuracy: 0.001)
    }

    func testSnapshotLongerThanBufferReturnsEverything() {
        let store = FrameStore(maxDuration: 30)
        fill(store, seconds: 4)
        XCTAssertEqual(store.snapshot(duration: 60).frames.count, 40)
    }

    func testSnapshotOfEmptyStoreIsEmpty() {
        let store = FrameStore(maxDuration: 10)
        XCTAssertTrue(store.snapshot(duration: 5).isEmpty)
        XCTAssertFalse(store.isReady)
    }

    func testSnapshotIsUnaffectedByLaterAppends() {
        let store = FrameStore(maxDuration: 2)
        fill(store, seconds: 3)
        let snapshot = store.snapshot(duration: 2)
        let count = snapshot.frames.count
        fill(store, from: 3, seconds: 10)
        XCTAssertEqual(snapshot.frames.count, count)
    }

    func testMemoryAccountingFollowsAppendTrimAndClear() {
        let store = FrameStore(maxDuration: 2)
        fill(store, seconds: 10)
        XCTAssertEqual(store.estimatedMemoryUsage, store.frameCount * 10)

        store.clear()
        XCTAssertEqual(store.estimatedMemoryUsage, 0)
        XCTAssertEqual(store.frameCount, 0)
        XCTAssertEqual(store.currentDuration, 0)
    }

    func testLoweringMaxDurationTrimsImmediately() {
        let store = FrameStore(maxDuration: 30)
        fill(store, seconds: 20)
        store.maxDuration = 5
        XCTAssertLessThanOrEqual(store.currentDuration, 6.0)
        XCTAssertEqual(store.snapshot(duration: 100).frames.first?.isKeyFrame, true)
    }

    func testIsReadyAfterOneSecond() {
        let store = FrameStore(maxDuration: 10)
        store.append(frame(0, key: true))
        store.append(frame(0.5))
        XCTAssertFalse(store.isReady)
        store.append(frame(1.0))
        XCTAssertTrue(store.isReady)
    }

    func testConcurrentAppendAndSnapshot() {
        let store = FrameStore(maxDuration: 2)
        let writer = expectation(description: "writer")
        let reader = expectation(description: "reader")

        DispatchQueue.global().async {
            for index in 0..<5_000 {
                store.append(self.frame(Double(index) / 100, key: index % 100 == 0))
            }
            writer.fulfill()
        }
        DispatchQueue.global().async {
            for _ in 0..<2_000 {
                let snapshot = store.snapshot(duration: 1)
                if let first = snapshot.frames.first {
                    XCTAssertTrue(first.isKeyFrame)
                }
                _ = store.estimatedMemoryUsage
            }
            reader.fulfill()
        }

        wait(for: [writer, reader], timeout: 30)
        XCTAssertEqual(store.estimatedMemoryUsage, store.frameCount * 10)
    }
}
