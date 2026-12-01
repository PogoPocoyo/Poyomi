import XCTest
@testable import Poyomi

@MainActor
final class ComicsOnlyTests: XCTestCase {
    private var fileName = ""

    override func setUp() async throws {
        fileName = "library-comics-test-\(UUID().uuidString).json"
    }

    override func tearDown() async throws {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.removeItem(at: base.appendingPathComponent(fileName))
    }

    private func series(_ title: String, key: String) -> Book {
        var book = Book(title: title, authors: [])
        book.series = SeriesLink(sourceKey: "repo#s", sourceName: "S", manga: SourceManga(key: key, title: title))
        return book
    }

    func testPlainBooksAreDroppedOnLoadWithANotice() {
        let store = LibraryStore(fileName: fileName)
        let kept = series("Kept", key: "k")
        store.add(kept)
        store.add(Book(title: "A Novel", authors: ["Someone"]))
        store.add(Book(title: "Another Novel", authors: []))
        store.saveNow()

        let reloaded = LibraryStore(fileName: fileName)
        XCTAssertEqual(reloaded.books.map(\.id), [kept.id])
        XCTAssertEqual(reloaded.removedBooksNotice, 2)
        reloaded.dismissRemovedBooksNotice()
        XCTAssertEqual(reloaded.removedBooksNotice, 0)

        // The removal was saved, so the notice doesn't come back.
        let again = LibraryStore(fileName: fileName)
        XCTAssertEqual(again.removedBooksNotice, 0)
        XCTAssertEqual(again.books.count, 1)
    }

    func testSeriesOnlySplit() {
        let split = LibraryStore.seriesOnly([series("A", key: "a"), Book(title: "B", authors: []), series("C", key: "c")])
        XCTAssertEqual(split.series.map(\.title), ["A", "C"])
        XCTAssertEqual(split.removed.map(\.title), ["B"])
    }

    func testDemoLibraryIsAllSeries() {
        let sample = SampleLibrary.make()
        XCTAssertFalse(sample.books.isEmpty)
        XCTAssertTrue(sample.books.allSatisfy(\.isSeries))
        for book in sample.books {
            guard let link = book.series else { return XCTFail("\(book.title) has no series") }
            XCTAssertEqual(link.chapterCount, link.chapters?.count ?? -1)
            XCTAssertLessThanOrEqual(link.readChapters.count, link.chapterCount)
            // One session per chapter read.
            XCTAssertEqual(book.sessions.count, link.readChapters.count)
        }
    }

    func testStatisticsCountChapters() {
        let store = LibraryStore(fileName: fileName)
        let book = series("Stats", key: "s")
        store.add(book)
        store.recordChapter(book.id, chapter: SourceChapter(key: "1"), pages: 30, duration: 300)
        store.recordChapter(book.id, chapter: SourceChapter(key: "2"), pages: 25, duration: 200)
        // Recording the same chapter again doesn't count twice.
        store.recordChapter(book.id, chapter: SourceChapter(key: "2"), pages: 25, duration: 200)

        let year = Calendar.current.component(.year, from: Date())
        let month = Calendar.current.component(.month, from: Date())
        XCTAssertEqual(store.chaptersByMonth(in: year)[month - 1].chapters, 2)
        XCTAssertEqual(store.recentActivity(days: 1).first?.chapters, 2)
        XCTAssertEqual(store.recentActivity(days: 1).first?.minutes, 8)
        XCTAssertEqual(store.currentStreak, 1)
        XCTAssertEqual(store.topSources().first?.name, "S")
        XCTAssertEqual(store.topSources().first?.chapters, 2)
        store.saveNow()
    }

    func testTimeLeftEstimateUsesUnreadChapters() {
        var book = series("Estimate", key: "e")
        book.series?.chapters = (1...10).map { SourceChapter(key: "\($0)", chapterNumber: Double($0)) }
        book.series?.chapterCount = 10
        book.series?.readChapters = ["1", "2"]
        book.sessions = [ReadingSession(date: Date(), startPage: 0, endPage: 20, duration: 120),
                         ReadingSession(date: Date(), startPage: 0, endPage: 20, duration: 240)]
        // 3 minutes per chapter on average, 8 unread.
        XCTAssertEqual(book.minutesRemainingEstimate, 24)
        XCTAssertEqual(book.progress, 0.2, accuracy: 0.0001)
    }
}
