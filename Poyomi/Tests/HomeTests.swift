import XCTest
@testable import Poyomi

final class HomeTests: XCTestCase {
    /// Shapes produced by the engine's `home` operation for MangaDex and Comix (serde, externally tagged enums).
    private let layoutJSON = #"""
    {"components":[
      {"title":"Popular New Titles","subtitle":null,"value":{"BigScroller":{"entries":[
        {"key":"a","title":"Alpha","cover":"https://uploads.mangadex.org/covers/a/1.jpg","status":"Ongoing","content_rating":"Safe","viewer":"Unknown","authors":["Ann"],"description":"First."}],
        "auto_scroll_interval":10.0}}},
      {"title":"Latest Updates","subtitle":null,"value":{"MangaChapterList":{"page_size":6,"entries":[
        {"manga":{"key":"b","title":"Beta","cover":"https://comix.to/images/covers/b.jpg"},
         "chapter":{"key":"b1","chapter_number":12.0,"date_uploaded":1795490150,"locked":false}}],
        "listing":{"id":"latest","name":"Latest Updates","kind":"Default"}}}},
      {"title":"Most Recent Popular","subtitle":null,"value":{"Scroller":{"entries":[
        {"title":"Gamma","subtitle":null,"image_url":"https://comix.to/images/covers/g.jpg","value":{"Manga":{"key":"g","title":"Gamma"}}},
        {"title":"News","subtitle":"Site news","image_url":null,"value":{"Url":"https://comix.to/news"}},
        {"title":"More","subtitle":null,"image_url":null,"value":{"Listing":{"id":"Recently Added","name":"Recently Added","kind":"Default"}}}],
        "listing":{"id":"Most Recent Popular","name":"Most Recent Popular","kind":"Default"}}}},
      {"title":"Genres","subtitle":null,"value":{"Filters":[{"title":"Action","values":[{"MultiSelect":{"id":"genre","included":["action"],"excluded":[]}}]}]}},
      {"title":"Top","subtitle":null,"value":{"MangaList":{"ranking":true,"page_size":5,"entries":[],"listing":null}}},
      {"title":"Future","subtitle":null,"value":{"SomethingNew":{}}}
    ]}
    """#

    func testDecodesEveryComponentKind() throws {
        let layout = try JSONDecoder().decode(HomeLayout.self, from: Data(layoutJSON.utf8))
        XCTAssertEqual(layout.components.count, 6)

        guard case .bigScroller(let featured, let interval) = layout.components[0].value else { return XCTFail("BigScroller") }
        XCTAssertEqual(featured.first?.title, "Alpha")
        XCTAssertEqual(interval, 10)

        guard case .mangaChapterList(let pageSize, let updates, let listing) = layout.components[1].value else { return XCTFail("MangaChapterList") }
        XCTAssertEqual(pageSize, 6)
        XCTAssertEqual(updates.first?.chapter.chapterNumber, 12)
        XCTAssertEqual(listing?.id, "latest")

        guard case .scroller(let links, let seeAll) = layout.components[2].value else { return XCTFail("Scroller") }
        XCTAssertEqual(seeAll?.id, "Most Recent Popular")
        XCTAssertEqual(links[0].image, "https://comix.to/images/covers/g.jpg")
        XCTAssertEqual(links[1].value, .url("https://comix.to/news"))
        XCTAssertEqual(links[2].value, .listing(SourceListing(id: "Recently Added", name: "Recently Added", kind: "Default")))
        if case .manga(let manga) = links[0].value { XCTAssertEqual(manga.key, "g") } else { XCTFail("Manga link") }

        guard case .filters(let filters) = layout.components[3].value else { return XCTFail("Filters") }
        XCTAssertEqual(filters.first?.title, "Action")
        XCTAssertNotNil(filters.first?.values)

        XCTAssertTrue(layout.components[4].value.isEmpty)
        guard case .unsupported(let kind) = layout.components[5].value else { return XCTFail("Unknown kinds must not break decoding") }
        XCTAssertEqual(kind, "SomethingNew")
        XCTAssertFalse(layout.isEmpty)
    }

    func testAHomeOfEmptySectionsIsEmpty() throws {
        // What Weeb Central returns when Cloudflare blocks every request.
        let json = #"{"components":[{"title":"Hot Updates","subtitle":null,"value":{"MangaChapterList":{"page_size":3,"entries":[],"listing":{"id":"hot","name":"Hot Updates","kind":"Default"}}}},{"title":"Recommendations","subtitle":null,"value":{"Scroller":{"entries":[],"listing":null}}}]}"#
        XCTAssertTrue(try JSONDecoder().decode(HomeLayout.self, from: Data(json.utf8)).isEmpty)
    }

    func testLinksFallBackToTheMangaCover() throws {
        let json = #"{"title":"Delta","subtitle":null,"image_url":null,"value":{"Manga":{"key":"d","title":"Delta","cover":"https://x/d.jpg"}}}"#
        XCTAssertEqual(try JSONDecoder().decode(HomeLink.self, from: Data(json.utf8)).image, "https://x/d.jpg")
    }

    func testFilterValuesRoundTripUnchanged() throws {
        let raw = #"[{"Sort":{"id":"sort","index":2,"ascending":false}},{"Text":{"id":"q","value":"x"}}]"#
        let values = try JSONDecoder().decode([JSONValue].self, from: Data(raw.utf8))
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(values)) as? [[String: [String: Any]]]
        XCTAssertEqual(encoded?[0]["Sort"]?["index"] as? Int, 2)
        XCTAssertEqual(encoded?[0]["Sort"]?["ascending"] as? Bool, false)
        XCTAssertEqual(encoded?[1]["Text"]?["value"] as? String, "x")
    }

    func testHomeIsTheDefaultWhenTheSourceProvidesOne() {
        let listings = [SourceListing(id: "popular", name: "Popular")]
        XCTAssertEqual(BrowsePlan.make(query: "", selectedListingID: nil, listings: listings, providesHome: true), .home)
        XCTAssertEqual(BrowsePlan.make(query: "", selectedListingID: BrowsePlan.homeID, listings: listings, providesHome: true), .home)
        XCTAssertEqual(BrowsePlan.make(query: "", selectedListingID: "popular", listings: listings, providesHome: true), .listing(listings[0]))
        XCTAssertEqual(BrowsePlan.make(query: "one", selectedListingID: BrowsePlan.homeID, listings: listings, providesHome: true), .search("one"))
        // Without a home page the home tab id is meaningless and falls back to the first listing.
        XCTAssertEqual(BrowsePlan.make(query: "", selectedListingID: BrowsePlan.homeID, listings: listings, providesHome: false), .listing(listings[0]))
        // Another source's listing never reaches this one; with a home page it shows the home.
        XCTAssertEqual(BrowsePlan.make(query: "", selectedListingID: "hot", listings: listings, providesHome: true), .home)
    }
}
