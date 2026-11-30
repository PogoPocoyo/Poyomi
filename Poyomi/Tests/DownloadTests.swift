import XCTest
@testable import Poyomi

final class DownloadManifestTests: XCTestCase {
    private func manifest() -> DownloadedChapter {
        DownloadedChapter(sourceKey: "repo#en.example", mangaKey: "series-1", mangaTitle: "Example",
                          chapter: SourceChapter(key: "ch-2", title: "Two", chapterNumber: 2),
                          pages: [DownloadedPage(index: 0, file: "000.img"), DownloadedPage(index: 1, text: "Author's note")],
                          bytes: 2048, date: Date(timeIntervalSince1970: 1_700_000_000))
    }

    func testManifestRoundTrip() throws {
        let original = manifest()
        let data = try JSONEncoder.poyomi.encode(original)
        let decoded = try JSONDecoder.poyomi.decode(DownloadedChapter.self, from: data)
        XCTAssertEqual(decoded, original)
        XCTAssertEqual(decoded.id, ChapterID(sourceKey: "repo#en.example", mangaKey: "series-1", chapterKey: "ch-2"))
    }

    func testManifestPagesMayOmitFileAndText() throws {
        let json = """
        {"sourceKey":"s","mangaKey":"m","mangaTitle":"T","chapter":{"key":"c"},
         "pages":[{"index":0},{"index":1,"file":"001.img"}],"bytes":10,"date":"2024-01-01T00:00:00Z"}
        """
        let decoded = try JSONDecoder.poyomi.decode(DownloadedChapter.self, from: Data(json.utf8))
        XCTAssertNil(decoded.pages[0].file)
        XCTAssertNil(decoded.pages[0].text)
        XCTAssertEqual(decoded.pages[1].file, "001.img")
    }

    func testLocalChapterResolvesImageFilesOnly() {
        let folder = URL(fileURLWithPath: "/tmp/chapter", isDirectory: true)
        let local = LocalChapter(manifest: manifest(), directory: folder)
        XCTAssertEqual(local.fileURL(forPage: 0), folder.appendingPathComponent("000.img"))
        XCTAssertNil(local.fileURL(forPage: 1))
        XCTAssertNil(local.fileURL(forPage: 7))
    }

    func testPageFileNamesSortInPageOrder() {
        XCTAssertEqual(DownloadPaths.pageFileName(0), "000.img")
        XCTAssertEqual(DownloadPaths.pageFileName(42), "042.img")
        XCTAssertEqual(DownloadPaths.pageFileName(1234), "1234.img")
    }

    func testChapterDirectoryUsesHashedKeys() {
        let root = URL(fileURLWithPath: "/tmp/Downloads", isDirectory: true)
        let id = ChapterID(sourceKey: "repo#en.example", mangaKey: "series/1", chapterKey: "ch?2")
        let folder = DownloadPaths.directory(root: root, id: id)
        XCTAssertEqual(Array(folder.pathComponents.suffix(3)),
                       [SourceHash.hex("repo#en.example"), SourceHash.hex("series/1"), SourceHash.hex("ch?2")])
        XCTAssertEqual(folder.deletingLastPathComponent().path,
                       DownloadPaths.seriesDirectory(root: root, sourceKey: id.sourceKey, mangaKey: id.mangaKey).path)
    }

    func testDownloadedChaptersAreListedNewestFirst() {
        let chapters = [SourceChapter(key: "a", chapterNumber: 1), SourceChapter(key: "c", chapterNumber: 3),
                        SourceChapter(key: "x"), SourceChapter(key: "b", chapterNumber: 2)]
        XCTAssertEqual(DownloadedChapter.newestFirst(chapters).map(\.key), ["c", "b", "a", "x"])
    }

    func testStateActivity() {
        XCTAssertTrue(DownloadState.queued.isActive)
        XCTAssertTrue(DownloadState.downloading(0.5).isActive)
        XCTAssertFalse(DownloadState.downloaded.isActive)
        XCTAssertFalse(DownloadState.failed("x").isActive)
    }
}

final class DownloadPlanTests: XCTestCase {
    /// Reading order: 1 ... 6, with 4 locked.
    private let chapters = (1...6).map { number in
        SourceChapter(key: "\(number)", chapterNumber: Double(number), locked: number == 4 ? true : nil)
    }

    func testNextChaptersStartAtCurrentAndSkipReadLockedAndQueued() {
        let picked = DownloadPlan.chapters(toDownload: chapters, read: ["1", "2"], skipping: ["5"], from: "2", limit: 5)
        XCTAssertEqual(picked.map(\.key), ["3", "6"])
    }

    func testLimitCountsOnlyChaptersToDownload() {
        let picked = DownloadPlan.chapters(toDownload: chapters, read: ["1"], skipping: [], from: nil, limit: 2)
        XCTAssertEqual(picked.map(\.key), ["2", "3"])
    }

    func testAllUnreadIgnoresPosition() {
        let picked = DownloadPlan.chapters(toDownload: chapters, read: ["3"], skipping: [], from: nil, limit: nil)
        XCTAssertEqual(picked.map(\.key), ["1", "2", "5", "6"])
    }

    func testUnknownCurrentChapterStartsAtBeginning() {
        let picked = DownloadPlan.chapters(toDownload: chapters, read: [], skipping: [], from: "missing", limit: 1)
        XCTAssertEqual(picked.map(\.key), ["1"])
        XCTAssertTrue(DownloadPlan.chapters(toDownload: [], read: [], skipping: [], from: nil, limit: 5).isEmpty)
    }
}

final class DownloadQueueFileTests: XCTestCase {
    private func item(_ source: String, _ manga: String, _ chapter: String, locked: Bool? = nil) -> QueuedDownload {
        QueuedDownload(sourceKey: source,
                       manga: SourceManga(key: manga, title: "Series \(manga)", cover: "https://example.com/\(manga).jpg"),
                       chapter: SourceChapter(key: chapter, title: "Chapter \(chapter)", chapterNumber: Double(chapter.count),
                                              locked: locked))
    }

    func testQueueRoundTripKeepsOrderAndStoresEachSeriesOnce() throws {
        let queue = [item("a", "m1", "c1"), item("b", "m2", "c1"), item("a", "m1", "c2")]
        let data = try DownloadQueueFile.encode(queue)
        XCTAssertEqual(try DownloadQueueFile.decode(data), queue)
        let file = try JSONDecoder.poyomi.decode(DownloadQueueFile.self, from: data)
        XCTAssertEqual(file.series.count, 2)
        XCTAssertEqual(file.entries.count, 3)
    }

    func testQueueFileDropsChapterLists() throws {
        var entry = item("a", "m1", "c1")
        entry.manga.chapters = [SourceChapter(key: "c1"), SourceChapter(key: "c2")]
        let decoded = try DownloadQueueFile.decode(DownloadQueueFile.encode([entry]))
        XCTAssertNil(decoded.first?.manga.chapters)
        XCTAssertEqual(decoded.first?.chapter, entry.chapter)
    }

    func testEmptyQueueRoundTrip() throws {
        XCTAssertEqual(try DownloadQueueFile.decode(DownloadQueueFile.encode([])), [])
    }

    func testReadingMissingOrCorruptFileGivesEmptyQueue() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(DownloadPaths.queueName)
        XCTAssertTrue(DownloadQueueFile.read(url).isEmpty)
        try Data("not json".utf8).write(to: url)
        XCTAssertTrue(DownloadQueueFile.read(url).isEmpty)
    }

    func testWriteAndReadBackThenEmptyRemovesFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(DownloadPaths.queueName)
        let queue = [item("a", "m1", "c1"), item("a", "m1", "c2")]
        DownloadQueueFile.write(queue, to: url)
        XCTAssertEqual(DownloadQueueFile.read(url), queue)
        DownloadQueueFile.write([], to: url)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testRestoreDropsMissingSourcesDownloadedLockedAndRepeats() {
        let saved = [item("gone", "m1", "c1"), item("a", "m1", "c1"), item("a", "m1", "done"),
                     item("a", "m1", "locked", locked: true), item("b", "m2", "c1"), item("a", "m1", "c1")]
        let downloaded: Set<ChapterID> = [ChapterID(sourceKey: "a", mangaKey: "m1", chapterKey: "done")]
        let restored = DownloadQueueFile.restorable(saved, installed: ["a", "b"], downloaded: downloaded)
        XCTAssertEqual(restored.map(\.id), [ChapterID(sourceKey: "a", mangaKey: "m1", chapterKey: "c1"),
                                            ChapterID(sourceKey: "b", mangaKey: "m2", chapterKey: "c1")])
    }

    func testRestoreWithNoSourcesInstalledDropsEverything() {
        let saved = [item("a", "m1", "c1"), item("b", "m2", "c1")]
        XCTAssertTrue(DownloadQueueFile.restorable(saved, installed: [], downloaded: []).isEmpty)
    }

    func testUsageLabel() {
        XCTAssertTrue(DownloadUsage(chapters: 1, bytes: 1024).label.hasPrefix("1 downloaded chapter ("))
        XCTAssertTrue(DownloadUsage(chapters: 3, bytes: 0).label.hasPrefix("3 downloaded chapters ("))
        XCTAssertEqual(DownloadUsage.none, DownloadUsage(chapters: 0, bytes: 0))
    }
}
