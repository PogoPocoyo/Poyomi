import XCTest
@testable import Poyomi

final class SearchMergeTests: XCTestCase {
    private func source(_ id: String, name: String) throws -> InstalledSource {
        let json = #"{"id":"\#(id)","name":"\#(name)","downloadURL":"\#(id).aix"}"#
        let entry = try JSONDecoder().decode(RepositoryEntry.self, from: Data(json.utf8))
        let available = try XCTUnwrap(AvailableSource(entry: entry, repository: "https://example.com/index.min.json"))
        return InstalledSource(available)
    }

    private func manga(_ key: String, _ title: String, cover: String? = nil, authors: [String]? = nil,
                       status: String? = nil) -> SourceManga {
        SourceManga(key: key, title: title, cover: cover, authors: authors, status: status)
    }

    func testEmptyInput() {
        XCTAssertTrue(SearchMerge.merge([], query: "anything").isEmpty)
    }

    func testGroupsByNormalizedTitleAcrossSources() throws {
        let dex = try source("dex", name: "MangaDex")
        let comix = try source("comix", name: "Comix")
        let merged = SearchMerge.merge([
            (dex, [manga("d1", "Frieren: Beyond Journey's End"), manga("d2", "Other")]),
            (comix, [manga("c1", "FRIEREN - Beyond Journeys End (Official)")]),
        ], query: "frieren")

        XCTAssertEqual(merged.count, 2)
        let frieren = try XCTUnwrap(merged.first { $0.id == TitleMatch.normalize("Frieren: Beyond Journey's End") })
        XCTAssertEqual(frieren.entries.map(\.source.key), [dex.key, comix.key])
        XCTAssertEqual(frieren.entries.map(\.manga.key), ["d1", "c1"])
        // The title comes from the first (highest priority) source.
        XCTAssertEqual(frieren.title, "Frieren: Beyond Journey's End")
    }

    func testEntriesFollowSourceOrder() throws {
        let first = try source("first", name: "First")
        let second = try source("second", name: "Second")
        let merged = SearchMerge.merge([
            (first, [manga("a", "Other"), manga("b", "Shared")]),
            (second, [manga("c", "Shared")]),
        ], query: "x")
        let shared = try XCTUnwrap(merged.first { $0.id == "shared" })
        XCTAssertEqual(shared.entries.map(\.source.key), [first.key, second.key])
    }

    func testOneEntryPerSourceKeepsTheBestRanked() throws {
        let dex = try source("dex", name: "MangaDex")
        let merged = SearchMerge.merge([
            (dex, [manga("best", "One Piece"), manga("colored", "One Piece [Colored]")]),
        ], query: "one piece")
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].entries.count, 1)
        XCTAssertEqual(merged[0].entries[0].manga.key, "best")
    }

    func testExactMatchComesFirst() throws {
        let dex = try source("dex", name: "MangaDex")
        let merged = SearchMerge.merge([
            (dex, [manga("1", "One Piece: Film Red"), manga("2", "One Piece Party"), manga("3", "One Piece")]),
        ], query: "ONE PIECE")
        XCTAssertEqual(merged.map(\.title), ["One Piece", "One Piece: Film Red", "One Piece Party"])
    }

    func testOrdersByBestRankAnySourceGave() throws {
        let first = try source("first", name: "First")
        let second = try source("second", name: "Second")
        // "Beta" is third on the first source but first on the second: it ties Alpha at rank 0 and wins on two sources.
        let merged = SearchMerge.merge([
            (first, [manga("a", "Alpha"), manga("g", "Gamma"), manga("b", "Beta")]),
            (second, [manga("b2", "Beta")]),
        ], query: "zzz")
        XCTAssertEqual(merged.map(\.title), ["Beta", "Alpha", "Gamma"])
    }

    func testMoreSourcesBreakARankTie() throws {
        let first = try source("first", name: "First")
        let second = try source("second", name: "Second")
        let third = try source("third", name: "Third")
        let merged = SearchMerge.merge([
            (first, [manga("a", "Alone")]),
            (second, [manga("s", "Shared")]),
            (third, [manga("s3", "Shared")]),
        ], query: "zzz")
        XCTAssertEqual(merged.map(\.title), ["Shared", "Alone"])
        XCTAssertEqual(merged[0].entries.count, 2)
    }

    func testTitleBreaksTheLastTie() throws {
        let first = try source("first", name: "First")
        let second = try source("second", name: "Second")
        let merged = SearchMerge.merge([
            (first, [manga("z", "Zeta")]),
            (second, [manga("a", "Alpha")]),
        ], query: "zzz")
        XCTAssertEqual(merged.map(\.title), ["Alpha", "Zeta"])
    }

    func testDisplayFallsBackToLaterEntries() throws {
        let first = try source("first", name: "First")
        let second = try source("second", name: "Second")
        let merged = SearchMerge.merge([
            (first, [manga("a", "Series")]),
            (second, [manga("b", "Series", cover: "https://example.com/b.jpg", authors: ["Author"], status: "Ongoing")]),
        ], query: "series")
        let row = try XCTUnwrap(merged.first)
        XCTAssertEqual(row.coverEntry.manga.key, "b")
        XCTAssertEqual(row.coverEntry.source.key, second.key)
        XCTAssertEqual(row.creators, ["Author"])
        XCTAssertEqual(row.statusLabel, "Ongoing")
    }

    func testMissingDisplayDataStaysEmpty() throws {
        let only = try source("only", name: "Only")
        let row = try XCTUnwrap(SearchMerge.merge([(only, [manga("a", "Bare")])], query: "bare").first)
        XCTAssertEqual(row.coverEntry.manga.key, "a")
        XCTAssertTrue(row.creators.isEmpty)
        XCTAssertNil(row.statusLabel)
    }

    func testPunctuationOnlyTitlesStaySeparate() throws {
        let first = try source("first", name: "First")
        let second = try source("second", name: "Second")
        let merged = SearchMerge.merge([
            (first, [manga("a", "???")]),
            (second, [manga("b", "???")]),
        ], query: "?")
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(Set(merged.map(\.id)).count, 2)
    }
}
