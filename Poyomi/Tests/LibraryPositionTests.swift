import XCTest
@testable import Poyomi

@MainActor
final class LibraryPositionTests: XCTestCase {
    private var fileName = ""

    override func setUp() async throws {
        fileName = "library-position-\(UUID().uuidString).json"
    }

    override func tearDown() async throws {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.removeItem(at: base.appendingPathComponent(fileName))
    }

    private func readingSeries() -> Book {
        var book = Book(title: "Series", authors: [], status: .reading)
        book.series = SeriesLink(sourceKey: "src", sourceName: "Source", manga: SourceManga(key: "m", title: "Series"))
        return book
    }

    func testPageTurnsWithinAChapterAreNotedAsideUntilFlushed() {
        let store = LibraryStore(fileName: fileName)
        let book = readingSeries()
        store.add(book)
        let chapter = SourceChapter(key: "1")
        store.updatePosition(book.id, chapter: chapter, page: 0)
        XCTAssertEqual(store.book(book.id)?.series?.lastChapterKey, "1")

        store.updatePosition(book.id, chapter: chapter, page: 7)
        // Not yet in `books`, but already in what a save writes.
        XCTAssertEqual(store.book(book.id)?.series?.lastPage, 0)
        XCTAssertEqual(store.snapshot.books.first?.series?.lastPage, 7)

        store.flushPositions()
        XCTAssertEqual(store.book(book.id)?.series?.lastPage, 7)
    }

    func testAnotherChangeAppliesTheNotedPageFirst() {
        let store = LibraryStore(fileName: fileName)
        let book = readingSeries()
        store.add(book)
        let chapter = SourceChapter(key: "1")
        store.updatePosition(book.id, chapter: chapter, page: 0)
        store.updatePosition(book.id, chapter: chapter, page: 12)
        store.setFitMode(.width, for: book.id)
        XCTAssertEqual(store.book(book.id)?.series?.lastPage, 12)
    }

    func testANewChapterIsRecordedStraightAway() {
        let store = LibraryStore(fileName: fileName)
        let book = readingSeries()
        store.add(book)
        store.updatePosition(book.id, chapter: SourceChapter(key: "1"), page: 5)
        store.updatePosition(book.id, chapter: SourceChapter(key: "2"), page: 0)
        XCTAssertEqual(store.book(book.id)?.series?.lastChapterKey, "2")
        XCTAssertEqual(store.book(book.id)?.series?.lastPage, 0)
    }

    func testSaveNowWritesTheNotedPage() throws {
        let store = LibraryStore(fileName: fileName)
        let book = readingSeries()
        store.add(book)
        let chapter = SourceChapter(key: "1")
        store.updatePosition(book.id, chapter: chapter, page: 0)
        store.updatePosition(book.id, chapter: chapter, page: 3)
        store.saveNow()
        let reopened = LibraryStore(fileName: fileName)
        XCTAssertEqual(reopened.book(book.id)?.series?.lastPage, 3)
    }
}
