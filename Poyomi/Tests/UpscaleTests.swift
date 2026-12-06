import CoreGraphics
import UIKit
import XCTest
@testable import Poyomi

final class UpscalePlanTests: XCTestCase {
    func testSmallPagesAreUpscaledToTheScreenWidth() {
        let plan = UpscalePlan.make(sourceWidth: 600, sourceHeight: 900, targetWidth: 1179)
        XCTAssertEqual(plan, UpscalePlan(outputWidth: 1179, outputHeight: 1769))
    }

    func testTheModelsFactorIsTheMost() {
        let plan = UpscalePlan.make(sourceWidth: 200, sourceHeight: 300, targetWidth: 2000)
        XCTAssertEqual(plan, UpscalePlan(outputWidth: 800, outputHeight: 1200))
    }

    func testPagesAlreadyAsBigAsTheScreenAreLeftAlone() {
        XCTAssertNil(UpscalePlan.make(sourceWidth: 1200, sourceHeight: 1800, targetWidth: 1179))
        XCTAssertNil(UpscalePlan.make(sourceWidth: 1150, sourceHeight: 1700, targetWidth: 1179))
        XCTAssertNil(UpscalePlan.make(sourceWidth: 0, sourceHeight: 100, targetWidth: 1179))
    }

    func testTypicalScansJustUnderTheScreenWidthAreStillSharpened() {
        // A common source width on a 1179-pixel-wide iPhone: the model's clean-up is worth it even at a small factor.
        XCTAssertEqual(UpscalePlan.make(sourceWidth: 1000, sourceHeight: 1500, targetWidth: 1179),
                       UpscalePlan(outputWidth: 1179, outputHeight: 1769))
    }

    func testLongStripsGetASmallerFactorWithinTheOutputLimit() throws {
        let plan = try XCTUnwrap(UpscalePlan.make(sourceWidth: 690, sourceHeight: 9000, targetWidth: 1290))
        XCTAssertLessThanOrEqual(plan.outputWidth * plan.outputHeight, UpscalePlan.maxOutputPixels + 20_000)
        XCTAssertLessThan(plan.outputWidth, 1290)
        // Far too long to be worth it at all.
        XCTAssertNil(UpscalePlan.make(sourceWidth: 690, sourceHeight: 30000, targetWidth: 1290))
    }

    func testTilesCoverEveryPixelOnceWithWindowsInsideThePage() {
        for (width, height) in [(700, 1000), (256, 256), (100, 60), (233, 800), (1000, 240)] {
            let size = 256, overlap = 12
            let tiles = UpscalePlan.tiles(width: width, height: height, size: size, overlap: overlap)
            var covered = [Int](repeating: 0, count: width * height)
            for tile in tiles {
                let r = tile.region
                // The region sits inside the window the model sees.
                XCTAssertGreaterThanOrEqual(r.x, tile.windowX)
                XCTAssertGreaterThanOrEqual(r.y, tile.windowY)
                XCTAssertLessThanOrEqual(r.maxX, tile.windowX + size)
                XCTAssertLessThanOrEqual(r.maxY, tile.windowY + size)
                // The window stays on the page whenever the page is big enough.
                XCTAssertGreaterThanOrEqual(tile.windowX, 0)
                XCTAssertGreaterThanOrEqual(tile.windowY, 0)
                if width >= size { XCTAssertLessThanOrEqual(tile.windowX + size, width) }
                if height >= size { XCTAssertLessThanOrEqual(tile.windowY + size, height) }
                for y in r.y..<r.maxY { for x in r.x..<r.maxX { covered[y * width + x] += 1 } }
            }
            XCTAssertTrue(covered.allSatisfy { $0 == 1 }, "\(width)×\(height)")
        }
    }

    func testSeamsGetNeighbouringPixels() throws {
        let tiles = UpscalePlan.tiles(width: 1000, height: 1000, size: 256, overlap: 12)
        let inner = try XCTUnwrap(tiles.first { $0.region.x == 232 && $0.region.y == 232 })
        XCTAssertEqual(inner.windowX, 220)
        XCTAssertEqual(inner.windowY, 220)
    }
}

@MainActor
final class UpscaleSettingsTests: XCTestCase {
    func testASeriesCanTurnSharpeningOnOrOff() {
        var global = ReaderSettings()
        global.upscale = true
        var link = SeriesLink(sourceKey: "repo#src", sourceName: "Source", manga: SourceManga(key: "k", title: "T"))
        XCTAssertTrue(global.applying(link).upscale)
        link.upscale = false
        XCTAssertFalse(global.applying(link).upscale)
    }

    func testTheGlobalSettingRoundTripsThroughDefaultsAndBackups() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "upscale-test-\(UUID().uuidString)"))
        var settings = ReaderSettings.load(from: defaults)
        XCTAssertFalse(settings.upscale)
        settings.upscale = true
        settings.save(to: defaults)
        XCTAssertTrue(ReaderSettings.load(from: defaults).upscale)
        XCTAssertEqual(BackupPreferences.collect(from: defaults).upscale, true)

        let other = try XCTUnwrap(UserDefaults(suiteName: "upscale-test-\(UUID().uuidString)"))
        BackupPreferences(upscale: true).apply(to: other)
        XCTAssertTrue(ReaderSettings.load(from: other).upscale)
    }

    func testResettingOverridesClearsSharpening() {
        let fileName = "library-test-\(UUID().uuidString).json"
        defer {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            try? FileManager.default.removeItem(at: base.appendingPathComponent(fileName))
        }
        let store = LibraryStore(fileName: fileName)
        var book = Book(title: "Sharp", authors: [], status: .reading)
        book.series = SeriesLink(sourceKey: "repo#src", sourceName: "Source", manga: SourceManga(key: "Sharp", title: "Sharp"))
        store.add(book)
        store.setUpscale(true, for: book.id)
        XCTAssertEqual(store.readerOverrideCount, 1)
        store.resetReaderOverrides()
        XCTAssertEqual(store.readerOverrideCount, 0)
        XCTAssertNil(store.book(book.id)?.series?.upscale)
    }
}

/// Runs the bundled model for real (on the simulator's CPU), so a model Core ML can't load or run fails the build.
final class PageUpscalerTests: XCTestCase {
    /// White paper with a thick black diagonal stroke.
    private func lineArt(width: Int, height: Int) throws -> UIImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setStrokeColor(red: 0, green: 0, blue: 0, alpha: 1)
        context.setLineWidth(6)
        context.move(to: CGPoint(x: 0, y: 0))
        context.addLine(to: CGPoint(x: width, y: height))
        context.strokePath()
        return UIImage(cgImage: try XCTUnwrap(context.makeImage()))
    }

    /// Luminance 0...255 at (`x`, `y`) from the top left.
    private func brightness(_ image: CGImage, x: Int, y: Int) throws -> Double {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try XCTUnwrap(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
        return (Double(pixel[0]) + Double(pixel[1]) + Double(pixel[2])) / 3
    }

    func testTheBundledModelUpscalesAPage() async throws {
        try XCTSkipUnless(PageUpscaler.isAvailable, "The upscaling model isn't in this build.")
        let source = try lineArt(width: 300, height: 200)
        let upscaled = await PageUpscaler.shared.upscale(source, toWidth: 900)
        let image = try XCTUnwrap(upscaled?.cgImage)
        XCTAssertEqual(image.width, 900)
        XCTAssertEqual(image.height, 600)
        // The stroke runs from the bottom left to the top right. Paper stays white and the stroke stays black,
        // in both of the tiles a 300-pixel-wide page is cut into.
        XCTAssertGreaterThan(try brightness(image, x: 800, y: 500), 230)
        XCTAssertGreaterThan(try brightness(image, x: 60, y: 60), 230)
        XCTAssertLessThan(try brightness(image, x: 450, y: 300), 60)
        XCTAssertLessThan(try brightness(image, x: 810, y: 60), 60)
    }

    func testSharpPagesAreLeftAlone() async throws {
        let source = try lineArt(width: 1200, height: 1600)
        guard case .alreadySharp = await PageUpscaler.shared.sharpen(source, toWidth: 1179) else {
            return XCTFail("expected the page to be left alone")
        }
    }
}
