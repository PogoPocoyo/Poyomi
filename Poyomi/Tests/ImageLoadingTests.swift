import XCTest
@testable import Poyomi

final class ImageLoadingTests: XCTestCase {
    func testSourceHeadersAreKeptAndUserAgentAdded() throws {
        let spec = ImageRequestSpec(url: "https://uploads.mangadex.org/covers/a.jpg", method: "GET",
                                    headers: ["Referer": "https://mangadex.org/"], body: nil)
        var request = try XCTUnwrap(ImageRequestBuilder.request(for: spec))
        ImageRequestBuilder.applyDefaults(&request, userAgent: "UA", storedCookies: [])
        XCTAssertEqual(request.value(forHTTPHeaderField: "Referer"), "https://mangadex.org/")
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "UA")
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
    }

    func testStoredCookiesAreMergedWithoutOverridingTheSources() throws {
        let spec = ImageRequestSpec(url: "https://comix.to/images/a.jpg", method: nil, headers: ["Cookie": "waf_pass=source"], body: nil)
        var request = try XCTUnwrap(ImageRequestBuilder.request(for: spec))
        let cookies = [
            HTTPCookie(properties: [.name: "waf_pass", .value: "stored", .domain: "comix.to", .path: "/"])!,
            HTTPCookie(properties: [.name: "cf_clearance", .value: "abc", .domain: "comix.to", .path: "/"])!,
        ]
        ImageRequestBuilder.applyDefaults(&request, userAgent: "UA", storedCookies: cookies)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "waf_pass=source; cf_clearance=abc")
        XCTAssertFalse(request.httpShouldHandleCookies)
    }

    func testRelativeOrNonWebURLsAreRejected() {
        // The engine resolves relative covers; anything still relative here would be a bug, not a request.
        XCTAssertNil(ImageRequestBuilder.request(for: ImageRequestSpec(url: "/images/covers/a.jpg", method: nil, headers: nil, body: nil)))
        XCTAssertNil(ImageRequestBuilder.request(for: ImageRequestSpec(url: "file:///etc/hosts", method: nil, headers: nil, body: nil)))
    }

    func testChallengeDetection() {
        XCTAssertTrue(ChallengeDetector.isChallenge(status: 403, headers: ["Content-Type": "text/html", "Server": "cloudflare"], body: Data()))
        XCTAssertTrue(ChallengeDetector.isChallenge(status: 403, headers: ["Content-Type": "application/json"],
                                                    body: Data(#"{"error":"captcha_required","challenge":"/@waf/challenge"}"#.utf8)))
        XCTAssertTrue(ChallengeDetector.isChallenge(status: 200, headers: ["cf-mitigated": "challenge"], body: Data()))
        XCTAssertFalse(ChallengeDetector.isChallenge(status: 404, headers: ["Content-Type": "text/html"], body: Data("Just a moment".utf8)))
        XCTAssertFalse(ChallengeDetector.isChallenge(status: 403, headers: ["Content-Type": "application/json", "Server": "cloudflare"],
                                                     body: Data(#"{"error":"forbidden"}"#.utf8)))
    }

    func testChapterReadingOrder() {
        let newestFirst = [SourceChapter(key: "3", chapterNumber: 3), SourceChapter(key: "2", chapterNumber: 2), SourceChapter(key: "1", chapterNumber: 1)]
        XCTAssertEqual(newestFirst.readingOrder.map(\.key), ["1", "2", "3"])
        XCTAssertEqual(Array(newestFirst.reversed()).readingOrder.map(\.key), ["1", "2", "3"])
    }
}
