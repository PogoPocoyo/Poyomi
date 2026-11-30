import XCTest
@testable import Poyomi

final class MigrationTests: XCTestCase {
    private func ch(_ key: String, _ number: Double?, volume: Double? = nil, title: String? = nil) -> SourceChapter {
        SourceChapter(key: key, title: title, chapterNumber: number, volumeNumber: volume)
    }

    private func source(_ id: String = "new", name: String = "New Source") throws -> InstalledSource {
        let json = #"{"id":"\#(id)","name":"\#(name)","downloadURL":"\#(id).aix"}"#
        let entry = try JSONDecoder().decode(RepositoryEntry.self, from: Data(json.utf8))
        let available = try XCTUnwrap(AvailableSource(entry: entry, repository: "https://example.com/index.min.json"))
        return InstalledSource(available)
    }

    private func series(_ chapters: [SourceChapter], read: [String] = []) -> SeriesLink {
        var link = SeriesLink(sourceKey: "old#src", sourceName: "Old Source", manga: SourceManga(key: "old-manga", title: "Series"))
        link.chapters = chapters
        link.chapterCount = chapters.count
        link.readChapters = read
        return link
    }

    private func manga(_ chapters: [SourceChapter]) -> SourceManga {
        var manga = SourceManga(key: "new-manga", title: "Series")
        manga.chapters = chapters
        return manga
    }

    // MARK: Mapping

    func testMapsByChapterNumberRegardlessOfOrder() {
        let mapping = Migration.mapChapters(from: [ch("o1", 1), ch("o2", 2), ch("o3", 3)],
                                            to: [ch("n3", 3), ch("n2", 2), ch("n1", 1)])
        XCTAssertEqual(mapping, ["o1": "n1", "o2": "n2", "o3": "n3"])
    }

    func testVolumesMustAgreeOnlyWhenBothSidesHaveOne() {
        // Numbering restarts per volume: the volume decides.
        let restarting = Migration.mapChapters(from: [ch("v1c1", 1, volume: 1), ch("v2c1", 1, volume: 2)],
                                               to: [ch("n-v2c1", 1, volume: 2), ch("n-v1c1", 1, volume: 1)])
        XCTAssertEqual(restarting, ["v1c1": "n-v1c1", "v2c1": "n-v2c1"])

        // One side without volumes: the volume is ignored.
        XCTAssertEqual(Migration.mapChapters(from: [ch("o5", 5, volume: 1)], to: [ch("n5", 5)]), ["o5": "n5"])
        XCTAssertEqual(Migration.mapChapters(from: [ch("o5", 5)], to: [ch("n5", 5, volume: 3)]), ["o5": "n5"])

        // Both sides state different volumes: no match.
        XCTAssertTrue(Migration.mapChapters(from: [ch("o5", 5, volume: 1)], to: [ch("n5", 5, volume: 2)]).isEmpty)
    }

    func testDuplicateNumbersPairUpWithoutSharingATarget() {
        let pairs = Migration.mapChapters(from: [ch("a", 5), ch("b", 5)], to: [ch("x", 5), ch("y", 5)])
        XCTAssertEqual(pairs, ["a": "x", "b": "y"])

        let crowded = Migration.mapChapters(from: [ch("a", 5), ch("b", 5)], to: [ch("x", 5)])
        XCTAssertEqual(crowded.count, 1)
        XCTAssertEqual(crowded["a"], "x")
    }

    func testPreferredChaptersWinACrowdedNumber() {
        let mapping = Migration.mapChapters(from: [ch("unread", 5), ch("read", 5)], to: [ch("x", 5)], preferring: ["read"])
        XCTAssertEqual(mapping, ["read": "x"])
    }

    func testDuplicateTitleBreaksANumberTie() {
        let mapping = Migration.mapChapters(from: [ch("o", 5, title: "The Duel")],
                                            to: [ch("x", 5, title: "Recap"), ch("y", 5, title: "The duel!")])
        XCTAssertEqual(mapping, ["o": "y"])
    }

    func testTitleFallbackOnlyWhereANumberIsMissing() {
        let mapping = Migration.mapChapters(from: [ch("prologue", nil, title: "Prologue"), ch("special", 5, title: "Special")],
                                            to: [ch("p", nil, title: "PROLOGUE"), ch("s", 6, title: "Special")])
        XCTAssertEqual(mapping, ["prologue": "p"])

        // A numbered old chapter can still find an unnumbered new one by title.
        XCTAssertEqual(Migration.mapChapters(from: [ch("o", 3, title: "Side Story")], to: [ch("n", nil, title: "Side story")]),
                       ["o": "n"])
    }

    func testNoNewChapterIsUsedTwiceAcrossPasses() {
        let mapping = Migration.mapChapters(from: [ch("numbered", 1, title: "Extra"), ch("unnumbered", nil, title: "Extra")],
                                            to: [ch("n", 1, title: "Extra")])
        XCTAssertEqual(mapping, ["numbered": "n"])
        XCTAssertEqual(Set(mapping.values).count, mapping.count)
    }

    // MARK: Plan

    func testReadChaptersMapAndSummaryCountsThem() throws {
        let old = series([ch("o1", 1), ch("o2", 2), ch("o3", 3), ch("gone", 4)], read: ["o1", "o2", "gone", "stale-key"])
        let plan = Migration.plan(old, to: try source(), manga: manga([ch("n1", 1), ch("n2", 2), ch("n3", 3)]))
        // o1 and o2 map; "gone" (ch. 4) has no counterpart; "stale-key" isn't in the old list at all.
        XCTAssertEqual(plan.mappedRead, 2)
        XCTAssertEqual(plan.unmappedRead, 2)
        XCTAssertEqual(plan.newChapters, 0)
        // Ch. 3 is below the highest read chapter (4), but the reader left it unread, so it stays unread.
        XCTAssertEqual(plan.link.readChapters, ["n1", "n2"])
    }

    func testHighestReadChapterCarriesProgressButKeepsDeliberatelyUnreadChapters() throws {
        let old = series([ch("o1", 1), ch("o2", 2), ch("side", nil, title: "Side Story"), ch("o3", 3)],
                         read: ["o1", "o3", "side"])
        let new = [ch("n1", 1), ch("n2", 2), ch("n2.5", 2.5), ch("n3", 3), ch("n4", 4), ch("bonus", nil, title: "Bonus")]
        let plan = Migration.plan(old, to: try source(), manga: manga(new))
        // n2 is the counterpart of a chapter left unread, so it stays unread; n2.5 is new and below ch. 3, so it's read.
        XCTAssertEqual(plan.link.readChapters, ["n1", "n2.5", "n3"])
        XCTAssertEqual(plan.mappedRead, 2)
        XCTAssertEqual(plan.unmappedRead, 1)
        XCTAssertEqual(plan.newChapters, 3)
    }

    func testUnmappedReadChapterCountsAsCarriedWhenItsNumberIsRead() throws {
        // Two scanlations of ch. 2 were read; only one can map, but ch. 2 is read on the new source either way.
        let old = series([ch("o1", 1), ch("o2a", 2), ch("o2b", 2)], read: ["o1", "o2a", "o2b"])
        let plan = Migration.plan(old, to: try source(), manga: manga([ch("n1", 1), ch("n2", 2)]))
        XCTAssertEqual(plan.mappedRead, 3)
        XCTAssertEqual(plan.unmappedRead, 0)
    }

    func testKnownChapterKeysCoverEveryNewChapter() throws {
        var old = series([ch("o1", 1)], read: ["o1"])
        old.knownChapterKeys = ["o1"]
        let new = [ch("n3", 3), ch("n2", 2), ch("n1", 1)]
        let before = Date()
        let plan = Migration.plan(old, to: try source(), manga: manga(new))
        XCTAssertEqual(plan.link.knownChapterKeys, ["n3", "n2", "n1"])
        XCTAssertEqual(UpdateDiff.newChapters(known: plan.link.knownChapterKeys, fetched: new)?.count, 0)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(plan.link.lastChecked), before)
        XCTAssertEqual(plan.link.chapters?.map(\.key), ["n3", "n2", "n1"])
        XCTAssertEqual(plan.link.chapterCount, 3)
    }

    func testLastPageKeptOnlyForAnExactCounterpart() throws {
        var mapped = series([ch("o1", 1), ch("o2", 2)])
        mapped.lastChapterKey = "o2"
        mapped.lastChapterTitle = "Ch. 2"
        mapped.lastPage = 14
        let exact = Migration.plan(mapped, to: try source(), manga: manga([ch("n1", 1), ch("n2", 2)])).link
        XCTAssertEqual(exact.lastChapterKey, "n2")
        XCTAssertEqual(exact.lastChapterTitle, "Ch. 2")
        XCTAssertEqual(exact.lastPage, 14)

        var unmatched = series([ch("o7", 7), ch("o7.5", 7.5)])
        unmatched.lastChapterKey = "o7.5"
        unmatched.lastPage = 9
        let nearest = Migration.plan(unmatched, to: try source(), manga: manga([ch("n8", 8), ch("n7", 7)])).link
        // 7 and 8 are equally close; the lower one wins so nothing is skipped.
        XCTAssertEqual(nearest.lastChapterKey, "n7")
        XCTAssertEqual(nearest.lastPage, 0)
    }

    func testSourceAndPreferencesAfterMigration() throws {
        var old = series([ch("o1", 1)])
        old.readingMode = .webtoon
        old.fitMode = .height
        old.cropBorders = true
        old.autoDownload = true
        let target = try source("fresh", name: "Fresh Scans")
        let link = Migration.migrated(old, to: target, manga: manga([ch("n1", 1)]))
        XCTAssertEqual(link.sourceKey, target.key)
        XCTAssertEqual(link.sourceName, "Fresh Scans")
        XCTAssertEqual(link.manga.key, "new-manga")
        XCTAssertNil(link.manga.chapters)
        XCTAssertEqual(link.readingMode, .webtoon)
        XCTAssertEqual(link.fitMode, .height)
        XCTAssertEqual(link.cropBorders, true)
        XCTAssertEqual(link.autoDownload, true)
        XCTAssertNil(link.lastChapterKey)
    }

    func testRangeLabel() {
        XCTAssertEqual(Migration.rangeLabel([ch("b", 245), ch("a", 1)]), "Ch. 1–245")
        XCTAssertEqual(Migration.rangeLabel([ch("a", 10.5)]), "Ch. 10.5")
        XCTAssertEqual(Migration.rangeLabel([ch("a", nil), ch("b", nil)]), "2 chapters")
    }
}

@MainActor
final class LibraryMigrationTests: XCTestCase {
    private var fileName = ""

    override func setUp() async throws {
        fileName = "library-test-\(UUID().uuidString).json"
    }

    override func tearDown() async throws {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.removeItem(at: base.appendingPathComponent(fileName))
    }

    private func seriesBook(_ title: String, mangaKey: String) -> Book {
        var book = Book(title: title, authors: [], status: .reading)
        var link = SeriesLink(sourceKey: "old#src", sourceName: "Old Source", manga: SourceManga(key: mangaKey, title: title))
        link.knownChapterKeys = ["1"]
        link.chapters = [SourceChapter(key: "1", chapterNumber: 1)]
        link.readChapters = ["1"]
        book.series = link
        book.publisher = "Old Source"
        return book
    }

    private func fetched(_ mangaKey: String, _ keys: String...) -> SourceManga {
        var manga = SourceManga(key: mangaKey, title: "Series")
        manga.chapters = keys.map { SourceChapter(key: $0, chapterNumber: Double($0)) }
        return manga
    }

    func testMigrateSeriesKeepsTheBookAndDropsItsUpdates() {
        let store = LibraryStore(fileName: fileName)
        let shelf = store.addShelf(named: "Favourites")
        var book = seriesBook("Series", mangaKey: "m")
        book.sessions = [ReadingSession(date: Date(), startPage: 0, endPage: 20, duration: 600)]
        book.notes = [BookNote(text: "Great arc", page: nil, isQuote: false)]
        book.shelfIDs = [shelf.id]
        store.add(book)
        let other = seriesBook("Other", mangaKey: "other")
        store.add(other)
        store.refreshSeries(book.id, with: fetched("m", "1", "2"))
        store.refreshSeries(other.id, with: fetched("other", "1", "2"))
        XCTAssertEqual(store.updates.count, 2)

        var link = SeriesLink(sourceKey: "new#src", sourceName: "New Source", manga: SourceManga(key: "n", title: "Series"))
        link.chapters = [SourceChapter(key: "n1", chapterNumber: 1)]
        link.readChapters = ["n1"]
        store.migrateSeries(book.id, to: link, coverData: nil)

        let migrated = store.book(book.id)
        XCTAssertEqual(migrated?.series?.sourceKey, "new#src")
        XCTAssertEqual(migrated?.series?.readChapters, ["n1"])
        XCTAssertEqual(migrated?.publisher, "New Source")
        XCTAssertEqual(migrated?.status, .reading)
        XCTAssertEqual(migrated?.sessions.count, 1)
        XCTAssertEqual(migrated?.notes.map(\.text), ["Great arc"])
        XCTAssertEqual(migrated?.shelfIDs, [shelf.id])
        XCTAssertEqual(store.books.count, 2)
        XCTAssertNotNil(store.book(forSeries: "new#src", mangaKey: "n"))
        XCTAssertNil(store.book(forSeries: "old#src", mangaKey: "m"))
        // Only the migrated book's update entries go.
        XCTAssertEqual(store.updates.map(\.bookID), [other.id])
        store.saveNow()
    }

    func testRefreshFromTheOldSourceIsIgnoredAfterMigration() {
        let store = LibraryStore(fileName: fileName)
        let book = seriesBook("Series", mangaKey: "m")
        store.add(book)
        var link = SeriesLink(sourceKey: "new#src", sourceName: "New Source", manga: SourceManga(key: "n", title: "Series"))
        link.chapters = [SourceChapter(key: "n1", chapterNumber: 1)]
        link.knownChapterKeys = ["n1"]
        store.migrateSeries(book.id, to: link, coverData: nil)

        // A details fetch for the old source that finishes after the migration.
        XCTAssertTrue(store.refreshSeries(book.id, with: fetched("m", "1", "2"), sourceKey: "old#src").isEmpty)
        XCTAssertEqual(store.book(book.id)?.series?.sourceKey, "new#src")
        XCTAssertEqual(store.book(book.id)?.series?.chapters?.map(\.key), ["n1"])
        XCTAssertTrue(store.updates.isEmpty)
        store.saveNow()
    }
}
