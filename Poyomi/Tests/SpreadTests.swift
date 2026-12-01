import UIKit
import XCTest
@testable import Poyomi

final class SpreadLayoutTests: XCTestCase {
    private func layout(_ count: Int, wide: Set<Int> = [], coverAlone: Bool = true) -> SpreadLayout {
        SpreadLayout(pageCount: count, isWide: { wide.contains($0) }, coverAlone: coverAlone)
    }

    func testCoverAloneThenPairs() {
        XCTAssertEqual(layout(6).spreads, [[0], [1, 2], [3, 4], [5]])
        XCTAssertEqual(layout(5).spreads, [[0], [1, 2], [3, 4]])
    }

    func testOddCountsLeaveTheLastPageAlone() {
        XCTAssertEqual(layout(4).spreads, [[0], [1, 2], [3]])
        XCTAssertEqual(layout(1).spreads, [[0]])
        XCTAssertEqual(layout(2).spreads, [[0], [1]])
        XCTAssertEqual(layout(0).spreads, [])
    }

    func testWidePagesStandAloneAndShiftPairing() {
        // Page 3 is already a double page, so 2 can't pair with it and pairing restarts at 4.
        XCTAssertEqual(layout(8, wide: [3]).spreads, [[0], [1, 2], [3], [4, 5], [6, 7]])
        XCTAssertEqual(layout(7, wide: [2]).spreads, [[0], [1], [2], [3, 4], [5, 6]])
        XCTAssertEqual(layout(4, wide: [0, 1, 2, 3]).spreads, [[0], [1], [2], [3]])
    }

    func testWithoutCoverAlone() {
        XCTAssertEqual(layout(5, coverAlone: false).spreads, [[0, 1], [2, 3], [4]])
        XCTAssertEqual(layout(4, wide: [1], coverAlone: false).spreads, [[0], [1], [2, 3]])
    }

    func testLookups() {
        let spreads = layout(6)  // [0] [1,2] [3,4] [5]
        XCTAssertEqual(spreads.pageCount, 6)
        XCTAssertEqual((0..<6).map { spreads.spreadIndex(containing: $0) }, [0, 1, 1, 2, 2, 3])
        XCTAssertEqual((0..<4).map { spreads.firstPage(of: $0) }, [0, 1, 3, 5])
        XCTAssertEqual((0..<4).map { spreads.lastPage(of: $0) }, [0, 2, 4, 5])
    }

    func testChapterEndSlotAndOutOfRange() {
        let spreads = layout(6)
        // The chapter end sits right after the last spread, and maps back to the page count.
        XCTAssertEqual(spreads.spreadIndex(containing: 6), 4)
        XCTAssertEqual(spreads.spreadIndex(containing: 99), 4)
        XCTAssertEqual(spreads.firstPage(of: 4), 6)
        XCTAssertEqual(spreads.lastPage(of: 4), 6)
        XCTAssertEqual(spreads.spreadIndex(containing: -3), 0)
        XCTAssertEqual(spreads.firstPage(of: -1), 0)

        let empty = layout(0)
        XCTAssertEqual(empty.spreadIndex(containing: 0), 0)
        XCTAssertEqual(empty.spreadIndex(containing: -1), 0)
        XCTAssertEqual(empty.firstPage(of: 0), 0)
        XCTAssertEqual(empty.lastPage(of: 0), 0)
    }

    func testCurrentPageSurvivesRecompute() {
        // Reading page 5 ([5, 6]) when page 2 turns out to be wide: the spread index changes, the page stays on screen.
        let before = layout(10)
        let after = layout(10, wide: [2])
        XCTAssertEqual(before.spreads[before.spreadIndex(containing: 5)], [5, 6])
        XCTAssertEqual(after.spreads, [[0], [1], [2], [3, 4], [5, 6], [7, 8], [9]])
        let page = before.firstPage(of: before.spreadIndex(containing: 5))
        XCTAssertTrue(after.spreads[after.spreadIndex(containing: page)].contains(5))

        // Page 4 moves from [3, 4] to a spread with a different index but still shows.
        let shifted = layout(10, wide: [1])
        XCTAssertEqual(shifted.spreads, [[0], [1], [2, 3], [4, 5], [6, 7], [8, 9]])
        XCTAssertEqual(before.spreadIndex(containing: 4), 2)
        XCTAssertEqual(shifted.spreadIndex(containing: 4), 3)
        XCTAssertTrue(shifted.spreads[shifted.spreadIndex(containing: 4)].contains(4))
    }

    func testRotatingBackToSinglePagesKeepsThePage() {
        // In spreads the reader's page is the spread's first page; single-page mode shows that same page.
        let spreads = layout(10)
        let page = spreads.firstPage(of: spreads.spreadIndex(containing: 8))
        XCTAssertEqual(page, 7)
        XCTAssertEqual(spreads.spreadIndex(containing: page), spreads.spreadIndex(containing: 8))
    }

    func testWideSize() {
        XCTAssertTrue(SpreadLayout.isWide(CGSize(width: 2000, height: 1400)))
        XCTAssertFalse(SpreadLayout.isWide(CGSize(width: 1000, height: 1400)))
        XCTAssertFalse(SpreadLayout.isWide(CGSize(width: 1000, height: 1000)))
        XCTAssertFalse(SpreadLayout.isWide(.zero))
    }

    func testPixelSizeFromImageData() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 30, height: 20), format: format).image { context in
            UIColor.gray.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 30, height: 20))
        }
        let data = try XCTUnwrap(image.pngData())
        XCTAssertEqual(SpreadLayout.pixelSize(of: data), CGSize(width: 30, height: 20))
        XCTAssertNil(SpreadLayout.pixelSize(of: Data("not an image".utf8)))
    }

    func testComposeSharesTheShorterHeight() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let tall = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 200), format: format).image { _ in }
        let short = UIGraphicsImageRenderer(size: CGSize(width: 70, height: 100), format: format).image { _ in }
        let spread = try XCTUnwrap(SpreadLayout.compose([tall, short]))
        XCTAssertEqual(spread.size.height * spread.scale, 100)
        XCTAssertEqual(spread.size.width * spread.scale, 120)
        XCTAssertNil(SpreadLayout.compose([]))
    }
}
