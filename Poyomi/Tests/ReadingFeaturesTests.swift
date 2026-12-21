import XCTest
@testable import Poyomi

final class ReadingFeaturesTests: XCTestCase {
    let first = SourceChapter(key: "a", chapterNumber: 1, scanlators: ["Alpha"], language: "en")
    let alternate = SourceChapter(key: "b", chapterNumber: 1, scanlators: ["Joint", "Beta"], language: "EN")
    let next = SourceChapter(key: "c", chapterNumber: 2)
    let preferences = ChapterPreferences(preferredGroups: [" beta ", "Alpha"])

    func testRankingAndProgressAcrossReleases() {
        let selection = ChapterSelection([first, alternate, next], preferences: preferences)
        XCTAssertEqual(selection.chapters.map(\.key), ["b", "c"])
        XCTAssertEqual(selection.key("a"), "b")
        XCTAssertEqual(selection.readKeys(["a"]), ["b"])
        XCTAssertEqual(selection.releases(of: ["b"]), ["a", "b"])
        XCTAssertEqual(selection.newReleases(known: ["a"], read: []), [next])
        XCTAssertEqual(selection.newReleases(known: [], read: ["a"]), [next])
        XCTAssertTrue(selection.newReleases(known: nil, read: []).isEmpty)
    }

    func testLockedAndOfflineFallback() {
        var locked = alternate
        locked.locked = true
        XCTAssertEqual(ChapterSelection([locked, first], preferences: preferences).chapters, [first])
        XCTAssertEqual(ChapterSelection([alternate, first], preferences: preferences, local: ["a"]).chapters, [first])
        XCTAssertEqual(ChapterSelection([alternate, first], preferences: preferences, pinned: "a").chapters, [first])
    }

    func testPreserveDistinctReleasesAndSpecials() {
        let list = [first, SourceChapter(key: "fr", chapterNumber: 1, language: "fr"),
                    SourceChapter(key: "v2", chapterNumber: 1, volumeNumber: 2, language: "en"),
                    SourceChapter(key: "extra", chapterNumber: 1.5, language: "en"),
                    SourceChapter(key: "x"), SourceChapter(key: "y")]
        XCTAssertEqual(ChapterSelection(list + [first], preferences: preferences).chapters, list)
        let all = ChapterPreferences(hideDuplicates: false)
        XCTAssertEqual(ChapterSelection([first, alternate], preferences: all).chapters.count, 2)
    }

    func testSmartShelfTracksLogicalUnreadAndRoundTrips() throws {
        var book = Book(title: "Test", authors: [], status: .reading)
        book.isFavorite = true
        book.series = SeriesLink(sourceKey: "s", sourceName: "Source", manga: SourceManga(key: "m", title: "Test", tags: ["Sci-Fi"]),
                                 chapters: [next, alternate, first], chapterPreferences: preferences)
        let rule = ShelfRule(status: .reading, favouritesOnly: true, tag: "sci fi", minimumUnread: 2, maximumUnread: 3)
        let shelf = Shelf(name: "Binge", symbol: "sparkles", hue: 0.5, rule: rule)
        XCTAssertTrue(shelf.contains(book))
        book.series?.readChapters = ["a"]
        XCTAssertFalse(shelf.contains(book))
        XCTAssertEqual(book.progress, 0.5)
        XCTAssertEqual(book.series?.unreadChapters, [next])
        let snapshot = LibrarySnapshot(books: [book], shelves: [shelf], yearlyGoal: 1)
        let restored = try JSONDecoder().decode(LibrarySnapshot.self, from: JSONEncoder().encode(snapshot))
        XCTAssertEqual(restored.shelves.first?.rule, rule)
        XCTAssertEqual(restored.books.first?.series?.chapterPreferences, preferences)
    }

    func testManualAndInactiveShelves() {
        let shelf = Shelf(name: "Test", symbol: "heart", hue: 0)
        var book = Book(title: "Test", authors: [])
        book.shelfIDs = [shelf.id]
        XCTAssertTrue(shelf.contains(book))
        let rule = ShelfRule(inactiveDays: 30, minimumRating: 4)
        book.rating = 4
        XCTAssertFalse(rule.matches(book))
        XCTAssertTrue(rule.matches(book, now: book.dateAdded.addingTimeInterval(32 * 86400)))
        XCTAssertFalse(ShelfRule(minimumUnread: 5, maximumUnread: 2).valid)
        XCTAssertFalse(ShelfRule().valid)
    }

    func testContinuousReadingBoundaries() {
        let start = ReadingLocation(chapter: 0, page: 0)
        let end = ReadingLocation(chapter: 0, page: 9)
        XCTAssertNotEqual(start, ReadingLocation(chapter: 1, page: 0))
        XCTAssertNil(start.nextToLoad(in: [first, next], pageCount: 10, enabled: true))
        XCTAssertEqual(end.nextToLoad(in: [first, next], pageCount: 10, enabled: true), 1)
        XCTAssertNil(end.nextToLoad(in: [first], pageCount: 10, enabled: true))
        XCTAssertNil(end.nextToLoad(in: [first, next], pageCount: 10, enabled: false))
        var locked = next
        locked.locked = true
        XCTAssertNil(end.nextToLoad(in: [first, locked], pageCount: 10, enabled: true))
    }

    func testContinuousSettingPersists() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var settings = ReaderSettings.load(from: defaults)
        XCTAssertTrue(settings.continuous)
        settings.continuous = false
        settings.save(to: defaults)
        XCTAssertFalse(ReaderSettings.load(from: defaults).continuous)
    }
}
