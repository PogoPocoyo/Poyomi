import XCTest
@testable import Poyomi

final class HistoryTests: XCTestCase {
    private func entry(_ manga: String, chapter: String = "c1", page: Int = 0, pageCount: Int? = 20,
                       source: String = "repo#src", date: Date = Date()) -> HistoryEntry {
        HistoryEntry(sourceKey: source, manga: SourceManga(key: manga, title: manga.uppercased()),
                     chapter: SourceChapter(key: chapter), page: page, pageCount: pageCount, date: date)
    }

    func testRecordingMovesSeriesToFrontAndReplacesOlderEntry() {
        let list = [entry("a"), entry("b"), entry("c")]
        let updated = HistoryLog.recording(entry("b", chapter: "c2", page: 4), into: list)
        XCTAssertEqual(updated.map(\.manga.key), ["b", "a", "c"])
        XCTAssertEqual(updated.first?.chapter.key, "c2")
        XCTAssertEqual(updated.first?.page, 4)
    }

    func testSameMangaOnAnotherSourceIsSeparate() {
        let list = [entry("a", source: "one")]
        let updated = HistoryLog.recording(entry("a", source: "two"), into: list)
        XCTAssertEqual(updated.count, 2)
    }

    func testRecordingKeepsTheNewestUpToTheLimit() {
        let list = (0..<5).map { entry("m\($0)") }
        let updated = HistoryLog.recording(entry("new"), into: list, limit: 3)
        XCTAssertEqual(updated.map(\.manga.key), ["new", "m0", "m1"])
    }

    func testResumeOpensSavedPage() {
        let chapters = [SourceChapter(key: "c1"), SourceChapter(key: "c2")]
        let point = HistoryLog.resumePoint(for: entry("a", chapter: "c1", page: 7), in: chapters)
        XCTAssertEqual(point?.index, 0)
        XCTAssertEqual(point?.page, 7)
    }

    func testResumeAfterFinishedChapterOpensTheNextOne() {
        let chapters = [SourceChapter(key: "c1"), SourceChapter(key: "c2")]
        let finished = entry("a", chapter: "c1", page: 19, pageCount: 20)
        XCTAssertTrue(finished.finishedChapter)
        let point = HistoryLog.resumePoint(for: finished, in: chapters)
        XCTAssertEqual(point?.index, 1)
        XCTAssertEqual(point?.page, 0)
    }

    func testResumeOnTheLastFinishedChapterStartsItAgain() {
        let chapters = [SourceChapter(key: "c1")]
        let point = HistoryLog.resumePoint(for: entry("a", chapter: "c1", page: 19, pageCount: 20), in: chapters)
        XCTAssertEqual(point?.index, 0)
        XCTAssertEqual(point?.page, 0)
    }

    func testResumeIsNilWhenTheChapterIsGone() {
        XCTAssertNil(HistoryLog.resumePoint(for: entry("a", chapter: "gone"), in: [SourceChapter(key: "c1")]))
    }

    func testPositionLabel() {
        XCTAssertEqual(entry("a", page: 4, pageCount: 20).positionLabel, "Chapter · Page 5 of 20")
        XCTAssertEqual(entry("a", page: 19, pageCount: 20).positionLabel, "Chapter · Finished")
        XCTAssertEqual(entry("a", pageCount: nil).positionLabel, "Chapter")
    }

    func testEntriesRoundTripThroughJSON() throws {
        let original = [entry("a", page: 3)]
        let data = try JSONEncoder.poyomi.encode(original)
        let decoded = try JSONDecoder.poyomi.decode([HistoryEntry].self, from: data)
        XCTAssertEqual(decoded.first?.id, original.first?.id)
        XCTAssertEqual(decoded.first?.page, 3)
    }
}
