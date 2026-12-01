import XCTest
@testable import Poyomi

@MainActor
final class ReaderOverrideTests: XCTestCase {
    private var fileName = ""

    override func setUp() async throws {
        fileName = "library-test-\(UUID().uuidString).json"
    }

    override func tearDown() async throws {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.removeItem(at: base.appendingPathComponent(fileName))
    }

    private func seriesBook(_ title: String) -> Book {
        var book = Book(title: title, authors: [], status: .reading)
        book.series = SeriesLink(sourceKey: "repo#src", sourceName: "Source", manga: SourceManga(key: title, title: title))
        return book
    }

    func testResetClearsFitAndCropOnEverySeries() {
        let store = LibraryStore(fileName: fileName)
        let fitted = seriesBook("Fitted")
        let cropped = seriesBook("Cropped")
        let plain = seriesBook("Plain")
        let novel = Book(title: "Novel", authors: ["Someone"])
        for book in [fitted, cropped, plain, novel] { store.add(book) }
        store.setFitMode(.height, for: fitted.id)
        store.setCropBorders(false, for: cropped.id)
        store.setReadingMode(.webtoon, for: plain.id)
        XCTAssertEqual(store.readerOverrideCount, 2)

        store.resetReaderOverrides()

        XCTAssertEqual(store.readerOverrideCount, 0)
        XCTAssertNil(store.book(fitted.id)?.series?.fitMode)
        XCTAssertNil(store.book(cropped.id)?.series?.cropBorders)
        // Other per-series choices are untouched.
        XCTAssertEqual(store.book(plain.id)?.series?.readingMode, .webtoon)
        XCTAssertNil(store.book(novel.id)?.series)
        store.saveNow()

        let reloaded = LibraryStore(fileName: fileName)
        XCTAssertEqual(reloaded.readerOverrideCount, 0)
        // The plain book doesn't survive a reload: Poyomi only keeps series.
        XCTAssertEqual(reloaded.books.count, 3)
    }
}

final class WifiOnlyDownloadTests: XCTestCase {
    private func can(_ satisfied: Bool, wifi: Bool, expensive: Bool = false, wifiOnly: Bool) -> Bool {
        DownloadStore.canDownload(satisfied: satisfied, wifiLike: wifi, expensive: expensive, wifiOnly: wifiOnly)
    }

    func testOfflineNeverDownloads() {
        XCTAssertFalse(can(false, wifi: true, wifiOnly: false))
        XCTAssertFalse(can(false, wifi: true, wifiOnly: true))
        XCTAssertFalse(can(false, wifi: false, wifiOnly: false))
    }

    func testAnyConnectionWhenWifiOnlyIsOff() {
        XCTAssertTrue(can(true, wifi: true, wifiOnly: false))
        XCTAssertTrue(can(true, wifi: false, wifiOnly: false))
        XCTAssertTrue(can(true, wifi: false, expensive: true, wifiOnly: false))
    }

    func testWifiOnlyNeedsAnUnmeteredWifiConnection() {
        XCTAssertTrue(can(true, wifi: true, wifiOnly: true))
        // Mobile data.
        XCTAssertFalse(can(true, wifi: false, expensive: true, wifiOnly: true))
        XCTAssertFalse(can(true, wifi: false, wifiOnly: true))
        // A phone's hotspot or Low Data Mode over Wi-Fi.
        XCTAssertFalse(can(true, wifi: true, expensive: true, wifiOnly: true))
    }
}

final class ImageCacheTrimTests: XCTestCase {
    private let mb: Int64 = 1_000_000

    private func file(_ name: String, _ size: Int64, _ age: TimeInterval) -> SourceImageCache.CachedFile {
        SourceImageCache.CachedFile(name: name, size: size, lastUsed: Date(timeIntervalSince1970: 1_700_000_000 - age))
    }

    func testUnderOrAtTheLimitKeepsEverything() {
        let files = [file("a", 40 * mb, 30), file("b", 60 * mb, 10)]
        XCTAssertEqual(SourceImageCache.filesToEvict(files, limit: 100 * mb), [])
        XCTAssertEqual(SourceImageCache.filesToEvict(files, limit: 200 * mb), [])
        XCTAssertEqual(SourceImageCache.filesToEvict([], limit: 100 * mb), [])
    }

    func testNoLimitKeepsEverything() {
        let files = [file("a", 900 * mb, 30), file("b", 900 * mb, 10)]
        XCTAssertEqual(SourceImageCache.filesToEvict(files, limit: nil), [])
        XCTAssertEqual(SourceImageCache.filesToEvict(files, limit: ImageCacheLimit.off.bytes), [])
        XCTAssertEqual(SourceImageCache.filesToEvict(files, limit: 0), [])
    }

    func testOverTheLimitRemovesOldestFirstDownToEightyPercent() {
        // 120 MB against a 100 MB limit: oldest go until at most 80 MB is left.
        let files = [file("new", 30 * mb, 1), file("oldest", 20 * mb, 300), file("mid", 40 * mb, 100), file("old", 30 * mb, 200)]
        let evicted = SourceImageCache.filesToEvict(files, limit: 100 * mb).map(\.name)
        XCTAssertEqual(evicted, ["oldest", "old"])
    }

    func testStopsAsSoonAsTheTargetIsReached() {
        // 101 MB: removing the 21 MB oldest file leaves exactly 80 MB, which is enough.
        let files = [file("oldest", 21 * mb, 50), file("next", 40 * mb, 40), file("newest", 40 * mb, 1)]
        XCTAssertEqual(SourceImageCache.filesToEvict(files, limit: 100 * mb).map(\.name), ["oldest"])
    }

    func testEqualDatesRemoveLargerFilesFirstThenByName() {
        let files = [file("b-small", 10 * mb, 100), file("c-big", 50 * mb, 100), file("a-small", 10 * mb, 100),
                     file("fresh", 40 * mb, 1)]
        // 110 MB: the big one goes first (60 left), so nothing else needs to.
        XCTAssertEqual(SourceImageCache.filesToEvict(files, limit: 100 * mb).map(\.name), ["c-big"])
        // 110 MB against 50 MB: target 40 MB, so all three equally old files go, larger then by name.
        XCTAssertEqual(SourceImageCache.filesToEvict(files, limit: 50 * mb).map(\.name), ["c-big", "a-small", "b-small"])
    }

    func testZeroSizeFilesNeverPushTheCacheOverTheLimit() {
        let empties = (0..<50).map { file("empty-\($0)", 0, 500) }
        XCTAssertEqual(SourceImageCache.filesToEvict(empties + [file("full", 100 * mb, 1)], limit: 100 * mb), [])
    }

    func testOldZeroSizeFilesAreSweptAlongWhenTrimming() {
        let files = [file("empty", 0, 500), file("old", 30 * mb, 300), file("new", 80 * mb, 1)]
        // 110 MB: the empty file is oldest, so it goes before "old" brings the total to 80 MB.
        XCTAssertEqual(SourceImageCache.filesToEvict(files, limit: 100 * mb).map(\.name), ["empty", "old"])
    }

    func testLimitOptions() {
        XCTAssertNil(ImageCacheLimit.off.bytes)
        XCTAssertEqual(ImageCacheLimit.gb1.bytes, 1_000_000_000)
        XCTAssertEqual(ImageCacheLimit.default, .gb1)
        // The menu lists them smallest first.
        let sizes = ImageCacheLimit.allCases.compactMap(\.bytes)
        XCTAssertEqual(sizes, sizes.sorted())
    }
}

final class ReduceMotionSettingTests: XCTestCase {
    func testFollowsSystemUnlessOverridden() {
        XCTAssertTrue(ReduceMotionSetting.system.isReduced(system: true))
        XCTAssertFalse(ReduceMotionSetting.system.isReduced(system: false))
        XCTAssertTrue(ReduceMotionSetting.on.isReduced(system: false))
        XCTAssertFalse(ReduceMotionSetting.off.isReduced(system: true))
    }
}
