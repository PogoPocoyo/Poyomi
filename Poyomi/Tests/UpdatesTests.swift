import XCTest
@testable import Poyomi

final class UpdateDiffTests: XCTestCase {
    private func chapters(_ keys: String...) -> [SourceChapter] { keys.map { SourceChapter(key: $0) } }

    func testNoBaselineReportsNothing() {
        XCTAssertNil(UpdateDiff.newChapters(known: nil, fetched: chapters("a", "b")))
    }

    func testReportsOnlyUnknownChaptersInSourceOrder() {
        let fresh = UpdateDiff.newChapters(known: ["a", "b"], fetched: chapters("d", "c", "b", "a"))
        XCTAssertEqual(fresh?.map(\.key), ["d", "c"])
    }

    func testDuplicateKeysFromSourceAreReportedOnce() {
        let fresh = UpdateDiff.newChapters(known: [], fetched: chapters("x", "x"))
        XCTAssertEqual(fresh?.map(\.key), ["x"])
    }

    func testBaselineKeepsRemovedChapters() {
        let keys = UpdateDiff.baseline(known: ["a", "b"], fetched: chapters("c", "a"))
        XCTAssertEqual(keys, ["a", "b", "c"])
        XCTAssertNil(UpdateDiff.newChapters(known: nil, fetched: []))
        XCTAssertEqual(UpdateDiff.newChapters(known: keys, fetched: chapters("b"))?.count, 0)
    }

    func testMergeDedupesSortsAndCaps() {
        let book = UUID()
        let now = Date()
        let old = UpdateEntry(bookID: book, chapterKey: "1", chapterTitle: "Ch. 1", found: now.addingTimeInterval(-60))
        let repeatOfOld = UpdateEntry(bookID: book, chapterKey: "1", chapterTitle: "Ch. 1", found: now)
        let other = UpdateEntry(bookID: book, chapterKey: "2", chapterTitle: "Ch. 2", found: now.addingTimeInterval(-30))
        let merged = UpdateDiff.merge([old], adding: [repeatOfOld, other])
        XCTAssertEqual(merged.map(\.chapterKey), ["1", "2"])
        XCTAssertEqual(merged.first?.found, now)

        let many = (0..<10).map { UpdateEntry(bookID: book, chapterKey: "\($0)", chapterTitle: "", found: now.addingTimeInterval(Double($0))) }
        let capped = UpdateDiff.merge([], adding: many, limit: 3)
        XCTAssertEqual(capped.map(\.chapterKey), ["9", "8", "7"])
    }

    func testEntriesKeepSourceOrder() {
        let entries = UpdateDiff.entries(for: chapters("new", "older"), bookID: UUID(), at: Date())
        XCTAssertEqual(UpdateDiff.merge([], adding: entries).map(\.chapterKey), ["new", "older"])
    }
}

@MainActor
final class LibraryUpdatesTests: XCTestCase {
    private var fileName = ""

    override func setUp() async throws {
        fileName = "library-test-\(UUID().uuidString).json"
    }

    override func tearDown() async throws {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.removeItem(at: base.appendingPathComponent(fileName))
    }

    private func seriesBook(known: [String]?) -> Book {
        var book = Book(title: "Series", authors: [])
        var link = SeriesLink(sourceKey: "src", sourceName: "Source", manga: SourceManga(key: "m", title: "Series"))
        link.knownChapterKeys = known
        book.series = link
        return book
    }

    private func manga(_ keys: String...) -> SourceManga {
        var manga = SourceManga(key: "m", title: "Series")
        manga.chapters = keys.map { SourceChapter(key: $0, chapterNumber: Double($0)) }
        return manga
    }

    func testFirstRefreshOnlyRecordsBaseline() {
        let store = LibraryStore(fileName: fileName)
        let book = seriesBook(known: nil)
        store.add(book)
        XCTAssertTrue(store.refreshSeries(book.id, with: manga("2", "1")).isEmpty)
        XCTAssertTrue(store.updates.isEmpty)
        XCTAssertEqual(store.book(book.id)?.series?.knownChapterKeys, ["2", "1"])
        XCTAssertEqual(store.book(book.id)?.series?.chapters?.count, 2)
        XCTAssertNotNil(store.book(book.id)?.series?.lastChecked)
    }

    func testLaterRefreshReportsNewUnreadChaptersAndReadingMarksThemSeen() {
        let store = LibraryStore(fileName: fileName)
        let book = seriesBook(known: ["1"])
        store.add(book)
        let found = store.refreshSeries(book.id, with: manga("3", "2", "1"))
        XCTAssertEqual(found.map(\.chapterKey), ["3", "2"])
        XCTAssertEqual(store.unseenUpdateCount, 2)
        XCTAssertEqual(store.book(book.id)?.series?.unreadCount, 3)

        // Refreshing again reports nothing new.
        XCTAssertTrue(store.refreshSeries(book.id, with: manga("3", "2", "1")).isEmpty)

        store.recordChapter(book.id, chapter: SourceChapter(key: "2"), pages: 10, duration: 60)
        XCTAssertEqual(store.unseenUpdateCount, 1)
        XCTAssertEqual(store.book(book.id)?.series?.unreadCount, 2)

        store.markUpdatesSeen(for: book.id)
        XCTAssertEqual(store.unseenUpdateCount, 0)
        XCTAssertEqual(store.updates.count, 2)
    }

    func testAlreadyReadChaptersAreNotReported() {
        let store = LibraryStore(fileName: fileName)
        var book = seriesBook(known: ["1"])
        book.series?.readChapters = ["2"]
        store.add(book)
        XCTAssertEqual(store.refreshSeries(book.id, with: manga("2", "1")).count, 0)
    }

    func testDeletingABookRemovesItsUpdates() {
        let store = LibraryStore(fileName: fileName)
        let book = seriesBook(known: [])
        store.add(book)
        store.refreshSeries(book.id, with: manga("1"))
        XCTAssertEqual(store.updates.count, 1)
        store.delete(book.id)
        XCTAssertTrue(store.updates.isEmpty)
    }

    func testFeedSurvivesSaveAndReload() {
        let store = LibraryStore(fileName: fileName)
        let book = seriesBook(known: [])
        store.add(book)
        store.refreshSeries(book.id, with: manga("1"))
        store.saveNow()
        let reloaded = LibraryStore(fileName: fileName)
        XCTAssertEqual(reloaded.updates.map(\.chapterKey), ["1"])
        XCTAssertEqual(reloaded.book(book.id)?.series?.knownChapterKeys, ["1"])
    }
}

final class LibraryCompatibilityTests: XCTestCase {
    /// A library file written before chapter lists, baselines, the updates feed and reader preferences existed.
    private let legacyJSON = #"""
    {"books":[{"authors":[],"coverHue":0.5,"currentPage":3,"dateAdded":"2026-01-02T03:04:05Z","id":"6F9619FF-8B86-D011-B42D-00C04FC964FF",
      "isFavorite":false,"notes":[],"rating":0,"sessions":[],"shelfIDs":[],"status":"reading","subjects":[],"title":"Old",
      "series":{"chapterCount":4,"lastPage":2,"manga":{"key":"m","title":"Old"},"readChapters":["c1"],"sourceKey":"s","sourceName":"S"}}],
     "shelves":[],"yearlyGoal":12}
    """#

    func testLegacyLibraryStillDecodes() throws {
        let snapshot = try JSONDecoder.poyomi.decode(LibrarySnapshot.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(snapshot.updates)
        let series = try XCTUnwrap(snapshot.books.first?.series)
        XCTAssertNil(series.chapters)
        XCTAssertNil(series.knownChapterKeys)
        XCTAssertNil(series.fitMode)
        XCTAssertEqual(series.unreadCount, 3)
    }

    func testLegacyV1BackupStillDecodes() throws {
        let backup = #"{"version":1,"exported":"2026-01-02T03:04:05Z","covers":{},"library":"# + legacyJSON + "}"
        let decoded = try JSONDecoder.poyomi.decode(LibraryBackup.self, from: Data(backup.utf8))
        XCTAssertEqual(decoded.version, 1)
        XCTAssertEqual(decoded.library.books.count, 1)
    }

    func testUpdateEntryToleratesMissingOptionalKeys() throws {
        let json = #"{"bookID":"6F9619FF-8B86-D011-B42D-00C04FC964FF","chapterKey":"c","found":"2026-01-02T03:04:05Z"}"#
        let entry = try JSONDecoder.poyomi.decode(UpdateEntry.self, from: Data(json.utf8))
        XCTAssertFalse(entry.seen)
        XCTAssertEqual(entry.chapterTitle, "Chapter")
    }
}

final class ReaderSettingsTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "ReaderSettingsTests"

    override func setUp() {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    func testDefaultsWhenNothingStored() {
        XCTAssertEqual(ReaderSettings.load(from: defaults), ReaderSettings())
    }

    func testRoundTripAndClamping() {
        var settings = ReaderSettings()
        settings.fit = .smart
        settings.filter = .sepia
        settings.tapZones = false
        settings.brightness = 0.5
        settings.deleteAfterReading = true
        settings.spreads = .always
        settings.save(to: defaults)
        XCTAssertEqual(ReaderSettings.load(from: defaults), settings)

        defaults.set(0.0, forKey: "reader.brightness")
        defaults.set(9999.0, forKey: "reader.autoScrollSpeed")
        let clamped = ReaderSettings.load(from: defaults)
        XCTAssertEqual(clamped.brightness, ReaderSettings.brightnessRange.lowerBound)
        XCTAssertEqual(clamped.autoScrollSpeed, ReaderSettings.autoScrollRange.upperBound)
    }

    func testSpreadsDefaultAndUnknownValue() {
        XCTAssertEqual(ReaderSettings.load(from: defaults).spreads, .landscape)
        defaults.set("sideways", forKey: "reader.spreads")
        XCTAssertEqual(ReaderSettings.load(from: defaults).spreads, .landscape)
        defaults.set("off", forKey: "reader.spreads")
        XCTAssertEqual(ReaderSettings.load(from: defaults).spreads, .off)
    }

    func testSpreadsFollowViewportShape() {
        XCTAssertFalse(ReaderSpreads.off.isActive(wideViewport: true))
        XCTAssertTrue(ReaderSpreads.landscape.isActive(wideViewport: true))
        XCTAssertFalse(ReaderSpreads.landscape.isActive(wideViewport: false))
        XCTAssertTrue(ReaderSpreads.always.isActive(wideViewport: false))
    }

    func testSeriesOverrides() {
        var link = SeriesLink(sourceKey: "s", sourceName: "S", manga: SourceManga(key: "m", title: "M"))
        XCTAssertEqual(ReaderSettings().applying(link), ReaderSettings())
        link.fitMode = .height
        link.cropBorders = true
        let applied = ReaderSettings().applying(link)
        XCTAssertEqual(applied.fit, .height)
        XCTAssertTrue(applied.cropBorders)
    }

    func testTapZones() {
        var settings = ReaderSettings()
        XCTAssertEqual(settings.tapAction(at: 0.1), .previous)
        XCTAssertEqual(settings.tapAction(at: 0.5), .toggleControls)
        XCTAssertEqual(settings.tapAction(at: 0.9), .next)
        XCTAssertEqual(settings.tapAction(at: 0.1, rightToLeft: true), .next)
        settings.invertTaps = true
        XCTAssertEqual(settings.tapAction(at: 0.1), .next)
        XCTAssertEqual(settings.tapAction(at: 0.1, rightToLeft: true), .previous)
        settings.tapZones = false
        XCTAssertEqual(settings.tapAction(at: 0.1), .toggleControls)
    }
}
