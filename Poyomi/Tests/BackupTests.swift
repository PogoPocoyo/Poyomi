import XCTest
@testable import Poyomi

final class LibraryMergeTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    private func seriesBook(read: [String], lastChapter: String? = nil, lastPage: Int = 0,
                            activity: Date, status: ReadingStatus = .reading) -> Book {
        var book = Book(title: "Series", authors: ["A"], status: status)
        book.dateAdded = t0
        book.sessions = [ReadingSession(date: activity, startPage: 0, endPage: 10, duration: 60)]
        var link = SeriesLink(sourceKey: "repo#src", sourceName: "Source", manga: SourceManga(key: "m", title: "Series"))
        link.readChapters = read
        link.lastChapterKey = lastChapter
        link.lastChapterTitle = lastChapter.map { "Chapter \($0)" }
        link.lastPage = lastPage
        book.series = link
        return book
    }

    func testReadChaptersUnionAndPositionFromNewerSide() {
        let existing = seriesBook(read: ["1", "2"], lastChapter: "2", lastPage: 4, activity: t0.addingTimeInterval(100))
        var incoming = seriesBook(read: ["2", "3"], lastChapter: "3", lastPage: 7, activity: t0.addingTimeInterval(200))
        incoming.id = UUID()

        let merged = LibraryMerge.merged(existing: existing, incoming: incoming)
        XCTAssertEqual(merged.id, existing.id)
        XCTAssertEqual(merged.series?.readChapters, ["1", "2", "3"])
        XCTAssertEqual(merged.series?.lastChapterKey, "3")
        XCTAssertEqual(merged.series?.lastPage, 7)
    }

    func testOlderIncomingDoesNotMovePosition() {
        let existing = seriesBook(read: ["1", "2", "3"], lastChapter: "3", lastPage: 2, activity: t0.addingTimeInterval(500))
        let incoming = seriesBook(read: ["1"], lastChapter: "1", lastPage: 9, activity: t0.addingTimeInterval(100))

        let merged = LibraryMerge.merged(existing: existing, incoming: incoming)
        XCTAssertEqual(merged.series?.lastChapterKey, "3")
        XCTAssertEqual(merged.series?.lastPage, 2)
        XCTAssertEqual(merged.series?.readChapters, ["1", "2", "3"])
    }

    func testSessionsAreNotDuplicated() {
        let existing = seriesBook(read: [], activity: t0)
        var incoming = existing
        incoming.sessions.append(ReadingSession(date: t0.addingTimeInterval(60), startPage: 0, endPage: 20, duration: 30))

        let merged = LibraryMerge.merged(existing: existing, incoming: incoming)
        XCTAssertEqual(merged.sessions.count, existing.sessions.count + 1)
        XCTAssertEqual(Set(merged.sessions.map(\.id)).count, merged.sessions.count)

        // Merging the same data again changes nothing.
        XCTAssertEqual(LibraryMerge.merged(existing: merged, incoming: incoming), merged)
    }

    func testStatusRule() {
        let started = t0.addingTimeInterval(30)
        var wantToRead = seriesBook(read: [], activity: t0, status: .wantToRead)
        wantToRead.dateStarted = nil
        var reading = seriesBook(read: ["1"], activity: t0, status: .reading)
        reading.dateStarted = started
        var finished = seriesBook(read: ["1"], activity: t0, status: .finished)
        finished.dateFinished = t0

        let adopted = LibraryMerge.merged(existing: wantToRead, incoming: reading)
        XCTAssertEqual(adopted.status, .reading)
        XCTAssertEqual(adopted.dateStarted, started)

        XCTAssertEqual(LibraryMerge.merged(existing: reading, incoming: finished).status, .reading)
        XCTAssertEqual(LibraryMerge.merged(existing: finished, incoming: wantToRead).status, .finished)
        XCTAssertEqual(LibraryMerge.merged(existing: wantToRead, incoming: wantToRead).status, .wantToRead)
    }

    func testChapterListFromNewerCheckAndBaselinesUnion() {
        var existing = seriesBook(read: [], activity: t0)
        existing.series?.chapters = [SourceChapter(key: "1")]
        existing.series?.chapterCount = 1
        existing.series?.knownChapterKeys = ["1", "old"]
        existing.series?.lastChecked = t0
        existing.series?.fitMode = .width
        var incoming = seriesBook(read: [], activity: t0)
        incoming.series?.chapters = [SourceChapter(key: "2"), SourceChapter(key: "1")]
        incoming.series?.chapterCount = 2
        incoming.series?.knownChapterKeys = ["2", "1"]
        incoming.series?.lastChecked = t0.addingTimeInterval(60)
        incoming.series?.fitMode = .height
        incoming.series?.autoDownload = true

        let merged = LibraryMerge.merged(existing: existing, incoming: incoming).series
        XCTAssertEqual(merged?.chapters?.map(\.key), ["2", "1"])
        XCTAssertEqual(merged?.chapterCount, 2)
        XCTAssertEqual(merged?.knownChapterKeys, ["1", "old", "2"])
        XCTAssertEqual(merged?.lastChecked, t0.addingTimeInterval(60))
        XCTAssertEqual(merged?.fitMode, .width)
        XCTAssertEqual(merged?.autoDownload, true)

        XCTAssertNil(LibraryMerge.unionKeys(nil, nil))
        XCTAssertEqual(LibraryMerge.unionKeys(nil, ["a"]), ["a"])
    }

    func testSnapshotMergeMatchesSeriesAcrossInstallsAndRemapsUpdates() {
        let existing = seriesBook(read: ["1"], activity: t0)
        var sameSeries = seriesBook(read: ["2"], lastChapter: "2", activity: t0.addingTimeInterval(100))
        sameSeries.id = UUID()
        let shelf = Shelf(name: "Faves", symbol: "heart.fill", hue: 0.3)
        sameSeries.shelfIDs = [shelf.id]
        let newBook = Book(title: "Novel", authors: ["B"])
        let update = UpdateEntry(bookID: sameSeries.id, chapterKey: "3", chapterTitle: "Ch. 3", found: t0)
        let snapshot = LibrarySnapshot(books: [sameSeries, newBook], shelves: [shelf], yearlyGoal: 12, updates: [update])

        let outcome = LibraryMerge.merge(books: [existing], shelves: [], updates: [], with: snapshot)
        XCTAssertEqual(outcome.added, 1)
        XCTAssertEqual(outcome.updated, 1)
        XCTAssertEqual(outcome.books.count, 2)
        let merged = outcome.books.first { $0.id == existing.id }
        XCTAssertEqual(merged?.series?.readChapters, ["1", "2"])
        XCTAssertEqual(merged?.shelfIDs, [shelf.id])
        XCTAssertEqual(outcome.shelves.map(\.id), [shelf.id])
        XCTAssertEqual(outcome.updates.map(\.bookID), [existing.id])

        // Importing the same backup again adds and updates nothing.
        let again = LibraryMerge.merge(books: outcome.books, shelves: outcome.shelves, updates: outcome.updates, with: snapshot)
        XCTAssertEqual(again.added, 0)
        XCTAssertEqual(again.updated, 0)
        XCTAssertEqual(again.books.count, 2)
        XCTAssertEqual(again.shelves.count, 1)
        XCTAssertEqual(again.updates.count, 1)
    }

    func testImportDoesNotResurfaceSeenUpdates() {
        let existing = seriesBook(read: ["1"], activity: t0)
        var seenEntry = UpdateEntry(bookID: existing.id, chapterKey: "2", chapterTitle: "Ch. 2", found: t0)
        seenEntry.seen = true
        // An older backup of the same library: the same entry, still unseen, plus one this library never had.
        let stale = UpdateEntry(bookID: existing.id, chapterKey: "2", chapterTitle: "Ch. 2", found: t0.addingTimeInterval(10))
        let other = UpdateEntry(bookID: existing.id, chapterKey: "3", chapterTitle: "Ch. 3", found: t0)
        let snapshot = LibrarySnapshot(books: [existing], shelves: [], yearlyGoal: 12, updates: [stale, other])

        let outcome = LibraryMerge.merge(books: [existing], shelves: [], updates: [seenEntry], with: snapshot)
        XCTAssertEqual(outcome.updates.count, 2)
        XCTAssertTrue(outcome.updates.allSatisfy(\.seen))
        XCTAssertEqual(outcome.updates.first { $0.chapterKey == "2" }?.id, seenEntry.id)
    }

    func testImportSummary() {
        let result = BackupImportResult(added: 3, updated: 2, repositories: [], sources: [])
        XCTAssertEqual(result.summary(reinstalling: 4), "Added 3 series, updated 2, reinstalling 4 sources.")
        XCTAssertEqual(BackupImportResult(added: 0, updated: 1, repositories: [], sources: []).summary(reinstalling: 0),
                       "Updated 1 series.")
        XCTAssertEqual(BackupImportResult(added: 0, updated: 0, repositories: [], sources: []).summary(reinstalling: 0),
                       "Everything in that backup is already in your library.")
    }
}

final class BackupFormatTests: XCTestCase {
    private var v1JSON: String {
        #"""
        {"version":1,"exported":"2026-01-02T03:04:05Z","covers":{},
         "library":{"books":[{"authors":[],"coverHue":0.5,"currentPage":3,"dateAdded":"2026-01-02T03:04:05Z","id":"6F9619FF-8B86-D011-B42D-00C04FC964FF",
           "isFavorite":false,"notes":[],"rating":0,"sessions":[],"shelfIDs":[],"status":"reading","subjects":[],"title":"Old",
           "series":{"chapterCount":4,"lastPage":2,"manga":{"key":"m","title":"Old"},"readChapters":["c1"],"sourceKey":"s","sourceName":"S"}}],
          "shelves":[],"yearlyGoal":12}}
        """#
    }

    private var v2JSON: String {
        #"""
        {"version":2,"exported":"2026-03-04T05:06:07Z","covers":{"c.jpg":"AAEC"},
         "library":{"books":[{"authors":["A"],"coverFile":"c.jpg","coverHue":0.5,"currentPage":12,"dateAdded":"2026-01-02T03:04:05Z",
           "id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","isFavorite":true,
           "notes":[{"id":"1F9619FF-8B86-D011-B42D-00C04FC964FF","text":"Nice","isQuote":false,"date":"2026-02-01T00:00:00Z"}],
           "rating":4,
           "sessions":[{"id":"2F9619FF-8B86-D011-B42D-00C04FC964FF","date":"2026-02-01T00:00:00Z","startPage":0,"endPage":12,"duration":600}],
           "shelfIDs":["3F9619FF-8B86-D011-B42D-00C04FC964FF"],"status":"reading","subjects":["Action"],"title":"Newer",
           "series":{"chapterCount":2,"lastPage":5,"lastChapterKey":"c1","lastChapterTitle":"Chapter 1","manga":{"key":"m","title":"Newer"},
             "readChapters":["c1"],"sourceKey":"repo#s","sourceName":"S","readingMode":"webtoon",
             "chapters":[{"key":"c2","title":"Two","chapter_number":2},{"key":"c1","chapter_number":1}],
             "knownChapterKeys":["c2","c1"],"lastChecked":"2026-03-01T00:00:00Z","autoDownload":true,"fitMode":"width","cropBorders":false}}],
          "shelves":[{"id":"3F9619FF-8B86-D011-B42D-00C04FC964FF","name":"Faves","symbol":"heart.fill","hue":0.3}],
          "yearlyGoal":20,
          "updates":[{"id":"4F9619FF-8B86-D011-B42D-00C04FC964FF","bookID":"6F9619FF-8B86-D011-B42D-00C04FC964FF","chapterKey":"c2",
            "chapterTitle":"Ch. 2","found":"2026-03-01T00:00:00Z","seen":false}]}}
        """#
    }

    func testV1BackupDecodes() throws {
        let backup = try LibraryBackup.decode(Data(v1JSON.utf8))
        XCTAssertEqual(backup.version, 1)
        XCTAssertEqual(backup.library.books.first?.series?.readChapters, ["c1"])
        XCTAssertNil(backup.repositories)
        XCTAssertNil(backup.sources)
    }

    func testV2BackupDecodes() throws {
        let backup = try LibraryBackup.decode(Data(v2JSON.utf8))
        XCTAssertEqual(backup.version, 2)
        XCTAssertEqual(backup.covers["c.jpg"], Data([0, 1, 2]))
        XCTAssertEqual(backup.library.updates?.count, 1)
        let series = try XCTUnwrap(backup.library.books.first?.series)
        XCTAssertEqual(series.chapters?.count, 2)
        XCTAssertEqual(series.fitMode, .width)
        XCTAssertEqual(series.readingMode, .webtoon)
        XCTAssertNil(backup.sources)
    }

    func testBareLibraryFileDecodesAsBackup() throws {
        let snapshot = #"{"books":[],"shelves":[],"yearlyGoal":7}"#
        let backup = try LibraryBackup.decode(Data(snapshot.utf8))
        XCTAssertEqual(backup.library.yearlyGoal, 7)
        XCTAssertTrue(backup.covers.isEmpty)
    }

    func testGarbageIsRejected() {
        XCTAssertThrowsError(try LibraryBackup.decode(Data(#"{"hello":1}"#.utf8)))
    }

    func testRoundTripKeepsSourcesAndRepositories() throws {
        let source = BackupSource(repository: "https://example.com/index.min.json", sourceID: "en.example",
                                  key: "https://example.com/index.min.json#en.example", name: "Example", version: 3)
        let book = Book(title: "T", authors: [])
        let backup = LibraryBackup(library: LibrarySnapshot(books: [book], shelves: [], yearlyGoal: 5),
                                   covers: ["x.jpg": Data([9])],
                                   repositories: ["https://example.com/index.min.json"], sources: [source])
        XCTAssertEqual(backup.version, 4)
        let decoded = try LibraryBackup.decode(JSONEncoder.poyomi.encode(backup))
        XCTAssertEqual(decoded.version, 4)
        XCTAssertEqual(decoded.repositories, ["https://example.com/index.min.json"])
        XCTAssertEqual(decoded.sources, [source])
        XCTAssertEqual(decoded.covers, ["x.jpg": Data([9])])
        XCTAssertEqual(decoded.library.books.map(\.id), [book.id])
    }
}

@MainActor
final class LibraryImportTests: XCTestCase {
    private var fileName = ""

    override func setUp() async throws {
        fileName = "library-import-test-\(UUID().uuidString).json"
    }

    override func tearDown() async throws {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.removeItem(at: base.appendingPathComponent(fileName))
    }

    func testImportMergesExistingSeriesAndReportsSources() throws {
        let store = LibraryStore(fileName: fileName)
        var mine = Book(title: "Series", authors: [], status: .wantToRead)
        mine.series = SeriesLink(sourceKey: "repo#s", sourceName: "S", manga: SourceManga(key: "m", title: "Series"))
        store.add(mine)

        var theirs = Book(title: "Series", authors: [], status: .reading)
        var link = SeriesLink(sourceKey: "repo#s", sourceName: "S", manga: SourceManga(key: "m", title: "Series"))
        link.readChapters = ["c1"]
        theirs.series = link
        let source = BackupSource(repository: "repo", sourceID: "s", key: "repo#s", name: "S", version: 1)
        var other = Book(title: "Other", authors: [])
        other.series = SeriesLink(sourceKey: "repo#s", sourceName: "S", manga: SourceManga(key: "o", title: "Other"))
        // A plain book from the book-tracking days: imports skip it.
        let plainBook = Book(title: "A Novel", authors: ["Someone"])
        let backup = LibraryBackup(library: LibrarySnapshot(books: [theirs, other, plainBook], shelves: [], yearlyGoal: 3),
                                   covers: [:], repositories: ["repo"], sources: [source])

        let result = try store.importBackup(JSONEncoder.poyomi.encode(backup))
        XCTAssertEqual(result.added, 1)
        XCTAssertEqual(result.updated, 1)
        XCTAssertEqual(result.sources, [source])
        XCTAssertEqual(store.books.count, 2)
        XCTAssertNil(store.book(plainBook.id))
        XCTAssertEqual(store.book(mine.id)?.series?.readChapters, ["c1"])
        XCTAssertEqual(store.book(mine.id)?.status, .reading)
        // Writes now and cancels the delayed save, so tearDown's cleanup isn't undone by a late write.
        store.saveNow()
    }
}

final class SourceRestorePlanTests: XCTestCase {
    private func source(_ id: String, repo: String = "https://repo.example.com/index.min.json") -> BackupSource {
        BackupSource(repository: repo, sourceID: id, key: "\(repo)#\(id)", name: id.capitalized, version: 1)
    }

    func testOnlyMissingSourcesAndUnknownRepositoriesArePlanned() {
        let installed = source("a")
        let missing = source("b", repo: "https://other.example.org/index.json")
        let result = BackupImportResult(added: 1, updated: 0,
                                        repositories: ["https://repo.example.com/index.min.json", "not a url"],
                                        sources: [installed, missing, missing])
        let plan = SourceRestorePlan(result, installedKeys: [installed.key],
                                     knownRepositories: ["https://repo.example.com/index.min.json"])
        XCTAssertEqual(plan.sources, [missing])
        XCTAssertEqual(plan.newRepositories, ["https://other.example.org/index.json"])
        XCTAssertEqual(plan.hosts, ["other.example.org"])
        XCTAssertEqual(plan.title, "Reinstall 1 source?")
        XCTAssertFalse(plan.isEmpty)
        XCTAssertTrue(plan.message(summary: "Added 1 book.").contains("other.example.org"))
    }

    func testNothingToRestoreIsEmpty() {
        let installed = source("a")
        let result = BackupImportResult(added: 0, updated: 0, repositories: [installed.repository], sources: [installed])
        let plan = SourceRestorePlan(result, installedKeys: [installed.key], knownRepositories: [installed.repository])
        XCTAssertTrue(plan.isEmpty)
    }

    func testRepositoriesOnlyPlan() {
        let result = BackupImportResult(added: 0, updated: 0, repositories: ["https://new.example.net/i.json"], sources: [])
        let plan = SourceRestorePlan(result, installedKeys: [], knownRepositories: [])
        XCTAssertEqual(plan.title, "Add the backup's repositories?")
        XCTAssertEqual(plan.newRepositories, ["https://new.example.net/i.json"])
    }
}

final class RepositoryURLTests: XCTestCase {
    func testOnlyWebURLsWithHostsCount() {
        XCTAssertTrue(SourceRestorePlan.isRepositoryURL("https://repo.example.com/index.min.json"))
        XCTAssertTrue(SourceRestorePlan.isRepositoryURL("http://192.168.1.2:8000/index.json"))
        XCTAssertFalse(SourceRestorePlan.isRepositoryURL("not a url"))
        XCTAssertFalse(SourceRestorePlan.isRepositoryURL("file:///etc/hosts"))
        XCTAssertFalse(SourceRestorePlan.isRepositoryURL(""))
    }
}
