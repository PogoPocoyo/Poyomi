import XCTest
@testable import Poyomi

final class SourceDecodingTests: XCTestCase {
    func testListingsWithOnlyAnIdDecode() throws {
        // Comix declares {"id": "Trending Webtoon"}; this used to fail and silently empty the listing tabs.
        let json = #"{"info":{"id":"en.comix","url":"https://comix.to"},"listings":[{"id":"Trending Webtoon"},{"id":"Trending Manga"}],"#
            + #""capabilities":{"providesListings":true,"providesHome":true},"baseUrl":"https://comix.to/"}"#
        let metadata = try JSONDecoder().decode(SourceMetadata.self, from: Data(json.utf8))
        XCTAssertEqual(metadata.listings?.map(\.id), ["Trending Webtoon", "Trending Manga"])
        XCTAssertEqual(metadata.listings?.first?.name, "Trending Webtoon")
        XCTAssertEqual(metadata.capabilities?.providesHome, true)
        XCTAssertEqual(metadata.capabilities?.providesImageRequests, false)
        XCTAssertEqual(metadata.baseURL, "https://comix.to/")
    }

    func testListingRoundTripKeepsTheId() throws {
        let listing = try JSONDecoder().decode(SourceListing.self, from: Data(#"{"id":"hot","name":"Hot Updates"}"#.utf8))
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(listing)) as? [String: Any]
        XCTAssertEqual(encoded?["id"] as? String, "hot")
        XCTAssertEqual(encoded?["name"] as? String, "Hot Updates")
    }

    func testRepositoryIndexAcceptsBothFormatsAndSkipsBadEntries() throws {
        let object = #"{"name":"Repo","sources":[{"id":"en.a","name":"A","version":2,"downloadURL":"sources/en.a-v2.aix"},{"broken":true}]}"#
        let index = try JSONDecoder().decode(RepositoryIndex.self, from: Data(object.utf8))
        XCTAssertEqual(index.name, "Repo")
        XCTAssertEqual(index.sources.map(\.id), ["en.a"])
        let array = #"[{"id":"en.b","name":"B","file":"en.b.aix"}]"#
        XCTAssertEqual(try JSONDecoder().decode(RepositoryIndex.self, from: Data(array.utf8)).sources.map(\.id), ["en.b"])
        let entry = index.sources[0]
        let available = AvailableSource(entry: entry, repository: "https://example.github.io/sources/index.min.json")
        XCTAssertEqual(available?.downloadURL, "https://example.github.io/sources/sources/en.a-v2.aix")
    }

    func testImageRequestSpecDecodes() throws {
        let json = #"{"url":"https://uploads.mangadex.org/covers/a.jpg","method":"GET","headers":{"referer":"https://mangadex.org/"},"body":null}"#
        let spec = try JSONDecoder().decode(ImageRequestSpec.self, from: Data(json.utf8))
        XCTAssertEqual(spec.headers?["referer"], "https://mangadex.org/")
        XCTAssertNil(spec.body)
    }

    func testChallengeErrorPointsAtTheSiteRoot() {
        let error = SourceError.challenge(URL(string: "https://weebcentral.com/search/data?limit=24")!)
        XCTAssertEqual(error.challengeSite, URL(string: "https://weebcentral.com/"))
        XCTAssertTrue(error.localizedDescription.contains("weebcentral.com"))
    }
}
