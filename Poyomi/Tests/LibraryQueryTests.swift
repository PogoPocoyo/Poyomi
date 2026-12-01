import XCTest
@testable import Poyomi

final class LibraryQueryTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_900_000_000)

    private func series(_ title: String, status: ReadingStatus = .reading, chapters: Int = 5, read: Int = 0,
                        sessionsAt: [TimeInterval] = [], uploadedAt: TimeInterval? = nil, source: String = "Src") -> Book {
        var book = Book(title: title, authors: ["\(title) Author"], status: status)
        book.dateAdded = t0
        var link = SeriesLink(sourceKey: "repo#\(source)", sourceName: source, manga: SourceManga(key: title, title: title))
        let list = (1...max(1, chapters)).map { number in
            SourceChapter(key: "\(title)-\(number)", chapterNumber: Double(number),
                          dateUploaded: uploadedAt.map { Int64(t0.addingTimeInterval($0).timeIntervalSince1970) + Int64(number) })
        }
        link.chapters = list
        link.chapterCount = list.count
        link.readChapters = list.prefix(read).map(\.key)
        book.series = link
        book.sessions = sessionsAt.enumerated().map { index, offset in
            ReadingSession(date: t0.addingTimeInterval(offset), startPage: 0, endPage: 20, duration: 60,
                           chapterKey: list[min(index, list.count - 1)].key, chapterTitle: "Ch. \(index + 1)")
        }
        return book
    }

    func testFilters() {
        let caughtUp = series("Caught Up", read: 5)
        let behind = series("Behind", read: 2)
        var favourite = series("Favourite", status: .finished, read: 5)
        favourite.isFavorite = true
        let books = [caughtUp, behind, favourite]

        XCTAssertEqual(LibraryQuery.apply(books, filter: .unread, query: "", sort: .title).map(\.title), ["Behind"])
        XCTAssertEqual(LibraryQuery.apply(books, filter: .favorites, query: "", sort: .title).map(\.title), ["Favourite"])
        XCTAssertEqual(LibraryQuery.apply(books, filter: .status(.finished), query: "", sort: .title).map(\.title), ["Favourite"])
        XCTAssertEqual(LibraryQuery.apply(books, filter: .downloaded, query: "", sort: .title, downloaded: [caughtUp.id]).map(\.title),
                       ["Caught Up"])
        XCTAssertEqual(LibraryQuery.apply(books, filter: .all, query: "", sort: .title).count, 3)
    }

    func testSearchMatchesTitleAuthorAndSource() {
        let books = [series("Alpha", source: "MangaDex"), series("Beta", source: "Comix")]
        XCTAssertEqual(LibraryQuery.apply(books, filter: .all, query: "comix", sort: .title).map(\.title), ["Beta"])
        XCTAssertEqual(LibraryQuery.apply(books, filter: .all, query: "alpha auth", sort: .title).map(\.title), ["Alpha"])
        XCTAssertEqual(LibraryQuery.apply(books, filter: .all, query: "  ", sort: .title).count, 2)
    }

    func testLastReadAndLatestChapterSorts() {
        let readLongAgo = series("Old Read", sessionsAt: [10], uploadedAt: 500)
        let readRecently = series("New Read", sessionsAt: [10, 300], uploadedAt: 100)
        let neverRead = series("Never", uploadedAt: 50)
        let books = [neverRead, readLongAgo, readRecently]

        XCTAssertEqual(LibraryQuery.apply(books, filter: .all, query: "", sort: .lastRead).map(\.title).prefix(2),
                       ["New Read", "Old Read"])
        XCTAssertEqual(LibraryQuery.apply(books, filter: .all, query: "", sort: .latestChapter).map(\.title),
                       ["Old Read", "New Read", "Never"])

        // A chapter found by an update check counts as the newest when it's later than the upload dates.
        let found = UpdateEntry(bookID: neverRead.id, chapterKey: "x", chapterTitle: "Ch. 9", found: t0.addingTimeInterval(10_000))
        XCTAssertEqual(LibraryQuery.apply(books, filter: .all, query: "", sort: .latestChapter, updates: [found]).first?.title, "Never")
    }

    func testHistoryIsNewestFirstAndGroupedByDay() {
        let a = series("A", sessionsAt: [0, 90_000])
        let b = series("B", sessionsAt: [3600])
        let history = LibraryQuery.history([a, b])
        XCTAssertEqual(history.map(\.title), ["A", "B", "A"])
        XCTAssertEqual(history.first?.session.chapterTitle, "Ch. 2")

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let days = LibraryQuery.historyByDay(history, calendar: calendar)
        XCTAssertEqual(days.count, 2)
        XCTAssertEqual(days[0].items.count, 1)
        XCTAssertEqual(days[1].items.map(\.title), ["B", "A"])
        XCTAssertEqual(LibraryQuery.history([a, b], limit: 2).count, 2)
    }

    func testContinueQueuePicksTheChapterAfterTheLastOneRead() {
        var reading = series("Reading", chapters: 5, read: 2, sessionsAt: [100])
        reading.series?.lastChapterKey = "Reading-2"
        var skipped = series("Skipped", chapters: 4, read: 0, sessionsAt: [200])
        // Read 1 and 3, last opened 3: the next is 4, not the skipped 2.
        skipped.series?.readChapters = ["Skipped-1", "Skipped-3"]
        skipped.series?.lastChapterKey = "Skipped-3"
        var midChapter = series("Mid", chapters: 3, read: 1, sessionsAt: [50])
        midChapter.series?.lastChapterKey = "Mid-2"
        let finished = series("Done", status: .reading, chapters: 2, read: 2, sessionsAt: [300])
        let later = series("Later", status: .wantToRead, chapters: 3)

        let queue = LibraryQuery.continueQueue([reading, skipped, midChapter, finished, later])
        XCTAssertEqual(queue.map(\.title), ["Skipped", "Reading", "Mid"])
        XCTAssertEqual(queue.map(\.next.key), ["Skipped-4", "Reading-3", "Mid-2"])
        XCTAssertEqual(queue.first?.unread, 2)
    }
}
