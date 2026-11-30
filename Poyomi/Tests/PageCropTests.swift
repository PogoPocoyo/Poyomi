import CoreGraphics
import UIKit
import XCTest
@testable import Poyomi

final class PageCropTests: XCTestCase {
    /// A `width`×`height` page filled with `background` grey, with a mid-grey block at `content` (top-left origin).
    private func page(width: Int, height: Int, background: CGFloat, content: CGRect?) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: background, green: background, blue: background, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if let content {
            context.setFillColor(red: 0.5, green: 0.45, blue: 0.4, alpha: 1)
            // CoreGraphics draws with a bottom-left origin.
            context.fill(CGRect(x: content.minX, y: CGFloat(height) - content.maxY, width: content.width, height: content.height))
        }
        return try XCTUnwrap(context.makeImage())
    }

    private func assertClose(_ rect: CGRect?, _ expected: CGRect, tolerance: CGFloat = 6, file: StaticString = #filePath, line: UInt = #line) {
        guard let rect else { return XCTFail("expected a crop", file: file, line: line) }
        XCTAssertEqual(rect.minX, expected.minX, accuracy: tolerance, "minX", file: file, line: line)
        XCTAssertEqual(rect.minY, expected.minY, accuracy: tolerance, "minY", file: file, line: line)
        XCTAssertEqual(rect.maxX, expected.maxX, accuracy: tolerance, "maxX", file: file, line: line)
        XCTAssertEqual(rect.maxY, expected.maxY, accuracy: tolerance, "maxY", file: file, line: line)
    }

    func testWhiteMarginsAreFoundOnEachSide() throws {
        // Uneven margins so a flipped axis would show.
        let content = CGRect(x: 40, y: 30, width: 330, height: 480)
        let image = try page(width: 400, height: 600, background: 1, content: content)
        assertClose(PageCrop.contentRect(of: image), content)
    }

    func testBlackMarginsAreFound() throws {
        let content = CGRect(x: 20, y: 60, width: 360, height: 500)
        let image = try page(width: 400, height: 600, background: 0, content: content)
        assertClose(PageCrop.contentRect(of: image), content)
    }

    func testFullBleedPageIsLeftAlone() throws {
        let image = try page(width: 400, height: 600, background: 1, content: CGRect(x: 0, y: 0, width: 400, height: 600))
        XCTAssertNil(PageCrop.contentRect(of: image))
    }

    func testCropIsCappedAtAQuarterPerSide() throws {
        // A small drawing in the middle of a blank page: margins are much wider than the cap.
        let image = try page(width: 400, height: 600, background: 1, content: CGRect(x: 180, y: 280, width: 40, height: 40))
        let rect = try XCTUnwrap(PageCrop.contentRect(of: image))
        XCTAssertGreaterThanOrEqual(rect.minX, 0)
        XCTAssertLessThanOrEqual(rect.minX, 400 * 0.25 + 2)
        XCTAssertLessThanOrEqual(rect.minY, 600 * 0.25 + 2)
        XCTAssertGreaterThanOrEqual(rect.maxX, 400 * 0.75 - 2)
        XCTAssertGreaterThanOrEqual(rect.maxY, 600 * 0.75 - 2)
    }

    func testCroppedImageHasContentSize() throws {
        let content = CGRect(x: 40, y: 30, width: 330, height: 480)
        let image = UIImage(cgImage: try page(width: 400, height: 600, background: 1, content: content))
        let trimmed = PageCrop.cropped(image)
        XCTAssertEqual(trimmed.size.width, content.width, accuracy: 12)
        XCTAssertEqual(trimmed.size.height, content.height, accuracy: 12)
    }
}
