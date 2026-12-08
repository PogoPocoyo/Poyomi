import XCTest
@testable import Poyomi

/// Behaviour kept the same by the faster versions of library helpers.
@MainActor
final class PerformancePassTests: XCTestCase {
    private var fileName = ""

    override func setUp() async throws {
        fileName = "library-perf-\(UUID().uuidString).json"
    }

    override func tearDown() async throws {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.removeItem(at: base.appendingPathComponent(fileName))
    }

    func testUnreadCountMatchesUnreadChapters() {
        var link = SeriesLink(sourceKey: "src", sourceName: "Source", manga: SourceManga(key: "m", title: "Series"))
        link.chapters = (1...6).reversed().map { SourceChapter(key: "\($0)", chapterNumber: Double($0)) }
        link.chapterCount = 6
        XCTAssertEqual(link.unreadCount, 6)
        link.readChapters = ["1", "3", "gone"]
        XCTAssertEqual(link.unreadCount, link.unreadChapters.count)
        XCTAssertEqual(link.unreadCount, 4)
        link.chapters = nil
        link.chapterCount = 10
        XCTAssertEqual(link.unreadCount, 7)
    }

    func testRecentActivityTotalsEachDay() {
        let store = LibraryStore(fileName: fileName)
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)!
        let longAgo = calendar.date(byAdding: .day, value: -30, to: today)!
        var book = Book(title: "Book", authors: [], status: .reading)
        book.sessions = [
            ReadingSession(date: today.addingTimeInterval(3600), startPage: 0, endPage: 10, duration: 600),
            ReadingSession(date: today.addingTimeInterval(7200), startPage: 10, endPage: 15, duration: 300),
            ReadingSession(date: yesterday.addingTimeInterval(60), startPage: 0, endPage: 4, duration: 120),
            ReadingSession(date: longAgo, startPage: 0, endPage: 99, duration: 6000),
        ]
        store.add(book)
        let week = store.recentActivity(days: 7)
        XCTAssertEqual(week.count, 7)
        XCTAssertEqual(week.last?.date, today)
        XCTAssertEqual(week.last?.pages, 15)
        XCTAssertEqual(week.last?.minutes, 15)
        XCTAssertEqual(week[5].pages, 4)
        XCTAssertEqual(week[5].minutes, 2)
        XCTAssertEqual(week.prefix(5).map(\.pages), [0, 0, 0, 0, 0])
    }

    func testReadingIsNewestActivityFirst() {
        let store = LibraryStore(fileName: fileName)
        var older = Book(title: "Older", authors: [], status: .reading)
        older.dateAdded = Date(timeIntervalSinceNow: -5000)
        older.sessions = [ReadingSession(date: Date(timeIntervalSinceNow: -4000), startPage: 0, endPage: 1, duration: 0)]
        var newer = Book(title: "Newer", authors: [], status: .reading)
        newer.dateAdded = Date(timeIntervalSinceNow: -5000)
        newer.sessions = [ReadingSession(date: Date(timeIntervalSinceNow: -10), startPage: 0, endPage: 1, duration: 0)]
        store.add(older)
        store.add(newer)
        store.add(Book(title: "Finished", authors: [], status: .finished))
        XCTAssertEqual(store.reading.map(\.title), ["Newer", "Older"])
    }

    func testCoverThumbnailFitsTheLongestSide() throws {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 1800), format: {
            let format = UIGraphicsImageRendererFormat.default()
            format.scale = 1
            return format
        }())
        let data = try XCTUnwrap(renderer.pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1200, height: 1800))
        })
        let thumb = try XCTUnwrap(CoverStore.thumbnail(data, maxDimension: 900))
        XCTAssertEqual(max(thumb.size.width, thumb.size.height), 900, accuracy: 1)
        XCTAssertNil(CoverStore.thumbnail(Data("not an image".utf8), maxDimension: 900))
    }
}
