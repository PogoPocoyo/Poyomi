import XCTest
@testable import Poyomi

final class ReaderAutoScrollTests: XCTestCase {
    func testSpeedUsesElapsedTimeWithoutWholePointRounding() {
        let slow = (0..<120).reduce(CGFloat.zero) { y, _ in
            ReaderAutoScrollStep.next(offset: y, maximum: 1_000, speed: 15, elapsed: 1.0 / 120)
        }
        let fast = (0..<60).reduce(CGFloat.zero) { y, _ in
            ReaderAutoScrollStep.next(offset: y, maximum: 1_000, speed: 120, elapsed: 1.0 / 60)
        }
        XCTAssertEqual(slow, 15, accuracy: 0.001)
        XCTAssertEqual(fast, 120, accuracy: 0.001)
    }

    func testClampsAtEndWithoutMovingBackwards() {
        XCTAssertEqual(ReaderAutoScrollStep.next(offset: 999, maximum: 1_000, speed: 120, elapsed: 0.016), 1_000)
        XCTAssertEqual(ReaderAutoScrollStep.next(offset: 1_005, maximum: 1_000, speed: 60, elapsed: 0.016), 1_005)
    }

    func testStallAndInvalidValuesDoNotCauseJumps() {
        XCTAssertEqual(ReaderAutoScrollStep.next(offset: 0, maximum: 1_000, speed: 60, elapsed: 5), 3)
        XCTAssertEqual(ReaderAutoScrollStep.next(offset: 100, maximum: 1_000, speed: .infinity, elapsed: 0.03), 100)
        XCTAssertEqual(ReaderAutoScrollStep.next(offset: 100, maximum: 1_000, speed: 60, elapsed: 0), 100)
    }
}
