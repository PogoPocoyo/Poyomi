import XCTest
@testable import Poyomi

final class UpdateCheckerTests: XCTestCase {
    private func series(_ title: String, status: ReadingStatus = .reading, checked: Date?) -> Book {
        var book = Book(title: title, authors: [], status: status)
        var link = SeriesLink(sourceKey: "src", sourceName: "Source", manga: SourceManga(key: title, title: title))
        link.lastChecked = checked
        book.series = link
        return book
    }

    func testDueSeriesSkipsPlainBooksAndFinishedOrSetAside() {
        let now = Date()
        let reading = series("Reading", checked: now)
        let later = series("Later", status: .wantToRead, checked: now)
        let finished = series("Finished", status: .finished, checked: nil)
        let paused = series("Paused", status: .abandoned, checked: nil)
        let novel = Book(title: "Novel", authors: ["A"], status: .reading)
        let due = UpdateChecker.dueSeries([reading, later, finished, paused, novel])
        XCTAssertEqual(Set(due), [reading.id, later.id])
    }

    func testDueSeriesOrdersNeverCheckedThenOldestFirst() {
        let now = Date()
        let recent = series("Recent", checked: now)
        let old = series("Old", checked: now.addingTimeInterval(-86_400))
        let never = series("Never", checked: nil)
        XCTAssertEqual(UpdateChecker.dueSeries([recent, old, never]), [never.id, old.id, recent.id])
    }

    func testIsDueRespectsInterval() {
        let now = Date()
        XCTAssertTrue(UpdateChecker.isDue(lastRun: nil, now: now, minInterval: 1800))
        XCTAssertFalse(UpdateChecker.isDue(lastRun: now.addingTimeInterval(-60), now: now, minInterval: 1800))
        XCTAssertTrue(UpdateChecker.isDue(lastRun: now.addingTimeInterval(-1800), now: now, minInterval: 1800))
        // A last run in the future (clock change) doesn't block checks.
        XCTAssertTrue(UpdateChecker.isDue(lastRun: now.addingTimeInterval(3600), now: now, minInterval: 1800))
    }

    func testSummaryForOneSeriesCarriesItsID() {
        let book = UUID()
        let entries = [
            UpdateEntry(bookID: book, chapterKey: "2", chapterTitle: "Ch. 2", found: Date()),
            UpdateEntry(bookID: book, chapterKey: "1", chapterTitle: "Ch. 1", found: Date()),
        ]
        let summary = UpdateNotifications.summary(entries, titles: [book: "Berserk"])
        XCTAssertEqual(summary, UpdateNotifications.Summary(title: "2 new chapters", body: "Berserk: Ch. 2, Ch. 1", bookID: book))
    }

    func testSummaryForSeveralSeriesListsNamesWithoutID() {
        let ids = (0..<5).map { _ in UUID() }
        let entries = ids.map { UpdateEntry(bookID: $0, chapterKey: "1", chapterTitle: "Ch. 1", found: Date()) }
        let titles = Dictionary(uniqueKeysWithValues: zip(ids, ["A", "B", "C", "D", "E"]))
        let summary = UpdateNotifications.summary(entries, titles: titles)
        XCTAssertEqual(summary?.title, "5 new chapters")
        XCTAssertEqual(summary?.body, "A, B, C and 2 more")
        XCTAssertNil(summary?.bookID)
        XCTAssertNil(UpdateNotifications.summary([], titles: [:]))
    }

    func testSingleChapterTitle() {
        let book = UUID()
        let summary = UpdateNotifications.summary([UpdateEntry(bookID: book, chapterKey: "9", chapterTitle: "Ch. 9", found: Date())],
                                                  titles: [:])
        XCTAssertEqual(summary?.title, "New chapter")
        XCTAssertEqual(summary?.body, "A series: Ch. 9")
    }
}
