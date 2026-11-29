import XCTest
@testable import Poyomi

/// Regression tests for "Unknown listing" / "Invalid listing" / "Unimplemented": a source must only ever receive
/// one of its own listings, and sources without listings are browsed by an empty search.
final class BrowsePlanTests: XCTestCase {
    private let mangaDex = [SourceListing(id: "popular", name: "Popular"), SourceListing(id: "recent", name: "Recently Added")]
    private let weebCentral = [SourceListing(id: "hot", name: "Hot Updates")]

    func testDefaultsToTheSourcesFirstListing() {
        XCTAssertEqual(BrowsePlan.make(query: "", selectedListingID: nil, listings: mangaDex), .listing(mangaDex[0]))
    }

    func testUsesTheSelectedListingWhenItBelongsToTheSource() {
        XCTAssertEqual(BrowsePlan.make(query: "", selectedListingID: "recent", listings: mangaDex), .listing(mangaDex[1]))
    }

    func testAListingFromAnotherSourceIsNeverSent() {
        // Previously the last source's "Trending Webtoon" (Comix) or "hot" (Weeb Central) was sent to MangaDex.
        XCTAssertEqual(BrowsePlan.make(query: "", selectedListingID: "Trending Webtoon", listings: mangaDex), .listing(mangaDex[0]))
        XCTAssertEqual(BrowsePlan.make(query: "", selectedListingID: "popular", listings: weebCentral), .listing(weebCentral[0]))
    }

    func testSourcesWithoutListingsAreBrowsedWithAnEmptySearch() {
        XCTAssertEqual(BrowsePlan.make(query: "", selectedListingID: nil, listings: []), .search(""))
        XCTAssertEqual(BrowsePlan.make(query: "", selectedListingID: "popular", listings: []), .search(""))
    }

    func testAQuerySearchesRegardlessOfListing() {
        XCTAssertEqual(BrowsePlan.make(query: "  solo  ", selectedListingID: "recent", listings: mangaDex), .search("solo"))
    }

    func testContextsDifferPerSource() {
        let comix = BrowseContext(sourceKey: "repo#en.comix", listingID: nil, query: "")
        let dex = BrowseContext(sourceKey: "repo#multi.mangadex", listingID: nil, query: "")
        XCTAssertNotEqual(comix, dex)
        XCTAssertEqual(comix, BrowseContext(sourceKey: "repo#en.comix", listingID: nil, query: ""))
    }
}
