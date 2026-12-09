import XCTest
@testable import Poyomi

final class SourceTagsTests: XCTestCase {
    private func json(_ text: String) throws -> [JSONValue] {
        try JSONDecoder().decode([JSONValue].self, from: Data(text.utf8))
    }

    /// Shaped like real Aidoku filters.json files: camelCase keys, genre filters with and without ids.
    private func mangadexLike() throws -> [TagFilter] {
        SourceTags.filters(from: try json("""
        [
          {"type": "text", "id": "author", "title": "Author"},
          {"type": "sort", "title": "Sort", "options": ["Latest", "Title"]},
          {"type": "multi-select", "id": "status", "title": "Status", "options": ["Ongoing", "Completed"]},
          {"type": "multi-select", "title": "Genre", "isGenre": true, "canExclude": true,
           "options": ["Action", "Romance", "Sci-Fi"], "ids": ["a-1", "r-2", "s-3"]},
          {"type": "multi-select", "title": "Theme", "isGenre": true, "canExclude": true,
           "options": ["Isekai"], "ids": ["i-4"]}
        ]
        """))
    }

    func testReadsOnlyGenreFilters() throws {
        let filters = try mangadexLike()
        XCTAssertEqual(filters.map(\.title), ["Genre", "Theme"])
        // A filter without an id goes by its title, as the Aidoku app does.
        XCTAssertEqual(filters.map(\.id), ["Genre", "Theme"])
        XCTAssertEqual(SourceTags.tags(in: filters), ["Action", "Romance", "Sci-Fi", "Isekai"])
        XCTAssertTrue(filters.allSatisfy(\.canExclude))
    }

    func testSnakeCaseFromDynamicFilters() throws {
        let filters = SourceTags.filters(from: try json("""
        [{"type": "multi-select", "id": "genre", "title": "Tags", "is_genre": true, "can_exclude": false,
          "options": ["Comedy", "Drama"], "ids": null}]
        """))
        XCTAssertEqual(filters.count, 1)
        XCTAssertEqual(filters[0].options.map(\.value), ["Comedy", "Drama"])
        XCTAssertFalse(filters[0].canExclude)
    }

    func testGuessesUnflaggedTagLists() throws {
        let filters = SourceTags.filters(from: try json("""
        [
          {"type": "multi-select", "id": "type", "title": "Type", "options": ["Manga", "Manhwa"]},
          {"type": "multi-select", "id": "genres[]", "title": "Genres", "options": ["Horror"]}
        ]
        """))
        XCTAssertEqual(filters.map(\.id), ["genres[]"])
    }

    func testSelectDropsAllPlaceholder() throws {
        let filters = SourceTags.filters(from: try json("""
        [{"type": "select", "id": "genre", "isGenre": true, "options": ["All", "Action", "Drama"], "ids": ["", "1", "2"]}]
        """))
        XCTAssertEqual(filters.first?.options.map(\.name), ["Action", "Drama"])
        XCTAssertEqual(filters.first?.kind, .select)
    }

    func testValuesUseIdsAndMatchLoosely() throws {
        let filters = try mangadexLike()
        let selection = TagSelection(included: ["romance", "sci fi", "ISEKAI"], excluded: ["Action"])
        let values = try XCTUnwrap(SourceTags.values(for: selection, in: filters))
        let encoded = String(decoding: try JSONEncoder().encode(values), as: UTF8.self)
        let decoded = try JSONSerialization.jsonObject(with: Data(encoded.utf8)) as? [[String: [String: Any]]]
        let genre = try XCTUnwrap(decoded?[0]["MultiSelect"])
        XCTAssertEqual(genre["id"] as? String, "Genre")
        XCTAssertEqual(genre["included"] as? [String], ["r-2", "s-3"])
        XCTAssertEqual(genre["excluded"] as? [String], ["a-1"])
        let theme = try XCTUnwrap(decoded?[1]["MultiSelect"])
        XCTAssertEqual(theme["included"] as? [String], ["i-4"])
        XCTAssertEqual(theme["excluded"] as? [String], [])
    }

    func testMissingTagIsUnsupported() throws {
        let filters = try mangadexLike()
        XCTAssertNil(SourceTags.values(for: TagSelection(included: ["Cooking"]), in: filters))
        XCTAssertNil(SourceTags.values(for: TagSelection(included: ["Action"]), in: []))
        XCTAssertEqual(SourceTags.values(for: TagSelection(), in: []), [])
    }

    func testExclusionNeedsCanExclude() throws {
        let filters = SourceTags.filters(from: try json("""
        [{"type": "multi-select", "id": "genre", "isGenre": true, "options": ["Action"]}]
        """))
        XCTAssertNotNil(SourceTags.values(for: TagSelection(included: ["Action"]), in: filters))
        XCTAssertNil(SourceTags.values(for: TagSelection(excluded: ["Action"]), in: filters))
    }

    func testSingleSelectTakesOneTag() throws {
        let filters = SourceTags.filters(from: try json("""
        [{"type": "select", "id": "genre", "isGenre": true, "options": ["Action", "Drama"], "ids": ["1", "2"]}]
        """))
        let one = try XCTUnwrap(SourceTags.values(for: TagSelection(included: ["Drama"]), in: filters))
        XCTAssertEqual(one, [.object(["Select": .object(["id": .string("genre"), "value": .string("2")])])])
        XCTAssertNil(SourceTags.values(for: TagSelection(included: ["Action", "Drama"]), in: filters))
    }

    func testCatalogMergesSourcesMostCommonFirst() throws {
        let a = [TagFilter(id: "g", title: nil, kind: .multiSelect, canExclude: false,
                           options: [.init(name: "Sci-Fi", value: "1"), .init(name: "Yuri", value: "2")])]
        let b = [TagFilter(id: "g", title: nil, kind: .multiSelect, canExclude: true,
                           options: [.init(name: "Action", value: "x"), .init(name: "sci fi", value: "y")])]
        let catalog = SourceTags.catalog([a, b])
        XCTAssertEqual(catalog.map(\.name), ["Sci-Fi", "Action", "Yuri"])
        XCTAssertEqual(catalog.first?.sourceCount, 2)
        XCTAssertEqual(catalog.first?.canExclude, true)
    }

    func testSelectionToggle() {
        var selection = TagSelection()
        selection.toggle("Romance")
        XCTAssertEqual(selection.state(of: "romance"), .included)
        selection.exclude("Romance")
        XCTAssertEqual(selection.included, [])
        XCTAssertEqual(selection.excluded, ["Romance"])
        selection.toggle("ROMANCE")
        XCTAssertTrue(selection.isEmpty)
    }
}
