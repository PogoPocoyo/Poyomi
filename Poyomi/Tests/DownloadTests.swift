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
