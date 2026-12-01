import XCTest
@testable import Poyomi

final class ReaderWindowTests: XCTestCase {
    func testLoadsNearestPagesAheadFirst() {
        // At page 10: 11 is one ahead, 9 is one behind (weighted ×4), so 11 then 12, 13… come before 9.
        XCTAssertEqual(ReaderWindow.next(waiting: [9, 11, 12], around: 10), 11)
        XCTAssertEqual(ReaderWindow.next(waiting: [9, 14], around: 10), 9 /* 4×1 = 4 == 14-10 → tie goes to the lower page */)
        XCTAssertEqual(ReaderWindow.next(waiting: [10, 11], around: 10), 10)
    }

    func testNothingOutsideTheLoadWindowIsLoaded() {
        let anchor = 50
        let far = [anchor - ReaderWindow.loadBehind - 1, anchor + ReaderWindow.loadAhead + 1, 0, 400]
        XCTAssertNil(ReaderWindow.next(waiting: far, around: anchor))
        XCTAssertEqual(ReaderWindow.next(waiting: far + [anchor + ReaderWindow.loadAhead], around: anchor),
                       anchor + ReaderWindow.loadAhead)
    }

    func testEvictsOnlyPagesOutsideTheKeepWindow() {
        let anchor = 40
        let loaded = Array(0...80)
        let evicted = ReaderWindow.evictable(loaded: loaded, around: anchor)
        XCTAssertEqual(evicted.first, 0)
        XCTAssertFalse(evicted.contains(anchor))
        XCTAssertFalse(evicted.contains(anchor - ReaderWindow.keepBehind))
        XCTAssertFalse(evicted.contains(anchor + ReaderWindow.keepAhead))
        XCTAssertTrue(evicted.contains(anchor - ReaderWindow.keepBehind - 1))
        XCTAssertTrue(evicted.contains(anchor + ReaderWindow.keepAhead + 1))
        // Memory stays bounded however long the chapter is.
        XCTAssertEqual(loaded.count - evicted.count, ReaderWindow.keepBehind + ReaderWindow.keepAhead + 1)
    }

    func testKeepWindowCoversTheLoadWindow() {
        // Otherwise a page could be loaded and evicted straight away, over and over.
        XCTAssertGreaterThanOrEqual(ReaderWindow.keepAhead, ReaderWindow.loadAhead)
        XCTAssertGreaterThanOrEqual(ReaderWindow.keepBehind, ReaderWindow.loadBehind)
        for offset in -ReaderWindow.loadBehind...ReaderWindow.loadAhead {
            XCTAssertTrue(ReaderWindow.keeps(30 + offset, around: 30))
        }
    }

    func testPrefetchStartsNearTheEnd() {
        XCTAssertFalse(ReaderWindow.shouldPrefetch(page: 0, pageCount: 0))
        XCTAssertFalse(ReaderWindow.shouldPrefetch(page: 10, pageCount: 40))
        XCTAssertTrue(ReaderWindow.shouldPrefetch(page: 40 - ReaderWindow.prefetchFromEnd, pageCount: 40))
        XCTAssertTrue(ReaderWindow.shouldPrefetch(page: 39, pageCount: 40))
        // Short chapters prefetch right away.
        XCTAssertTrue(ReaderWindow.shouldPrefetch(page: 0, pageCount: 3))
    }

    func testContinuousChaptersSetting() {
        let suite = "ReaderWindowTests.continuous"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(ReaderSettings.load(from: defaults).continuousChapters)
        var settings = ReaderSettings()
        settings.continuousChapters = false
        settings.save(to: defaults)
        XCTAssertFalse(ReaderSettings.load(from: defaults).continuousChapters)
    }
}
