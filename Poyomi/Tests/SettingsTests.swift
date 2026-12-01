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
        XCTAssertEqual(reloaded.books.count, 4)
    }
}
