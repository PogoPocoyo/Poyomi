import XCTest
@testable import Poyomi

final class AutoBackupTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_796_117_400) // 2026-12-01 09:30 UTC
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("AutoBackupTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    func testIsDue() {
        let hour: TimeInterval = 60 * 60
        let cases: [(last: Date?, frequency: AutoBackupFrequency, due: Bool)] = [
            (nil, .off, false),
            (now.addingTimeInterval(-30 * 24 * hour), .off, false),
            (nil, .daily, true),
            (nil, .weekly, true),
            (now.addingTimeInterval(-hour), .daily, false),
            (now.addingTimeInterval(-19 * hour), .daily, false),
            (now.addingTimeInterval(-23 * hour), .daily, true),
            (now.addingTimeInterval(-25 * hour), .daily, true),
            (now.addingTimeInterval(-25 * hour), .weekly, false),
            (now.addingTimeInterval(-6 * 24 * hour), .weekly, false),
            (now.addingTimeInterval(-7 * 24 * hour + hour), .weekly, true),
            (now.addingTimeInterval(-8 * 24 * hour), .weekly, true),
            // The clock went back: the last backup looks like it's in the future.
            (now.addingTimeInterval(2 * hour), .daily, true),
        ]
        for (index, test) in cases.enumerated() {
            XCTAssertEqual(AutoBackup.isDue(last: test.last, now: now, frequency: test.frequency), test.due, "case \(index)")
        }
    }

    func testFileNaming() throws {
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        XCTAssertEqual(AutoBackup.fileName(for: now, timeZone: utc), "Poyomi-2026-12-01-0930.json")
        XCTAssertEqual(AutoBackup.fileName(for: Date(timeIntervalSince1970: 0), timeZone: utc), "Poyomi-1970-01-01-0000.json")
        XCTAssertTrue(AutoBackup.isBackupFile(AutoBackup.fileName(for: now)))
        XCTAssertFalse(AutoBackup.isBackupFile("Poyomi-mine.json"))
        XCTAssertFalse(AutoBackup.isBackupFile("Poyomi-2026-12-01-0930 copy.json"))
        XCTAssertFalse(AutoBackup.isBackupFile("Poyomi Backup 2026-12-01.json"))
        XCTAssertFalse(AutoBackup.isBackupFile("Poyomi-2026-12-01-0930.json.tmp"))
    }

    func testPruneSelectionKeepsNewestAndIgnoresOtherFiles() {
        let names = [
            "Poyomi-2026-11-28-2100.json",
            "notes.txt",
            "Poyomi-2026-12-01-0930.json",
            "Poyomi-2025-01-01-0000.json",
            "Poyomi-mine.json",
            "Poyomi-2026-11-30-0815.json",
            "Poyomi Backup 2026-01-01.json",
        ]
        XCTAssertEqual(AutoBackup.filesToPrune(names, keep: 2), ["Poyomi-2026-11-28-2100.json", "Poyomi-2025-01-01-0000.json"])
        XCTAssertEqual(AutoBackup.filesToPrune(names, keep: 7), [])
        XCTAssertEqual(AutoBackup.filesToPrune(names, keep: 0).count, 4)
    }

    func testWriteNamesFileAndPrunesOnlyBackups() throws {
        let others = ["Poyomi-mine.json", "readme.txt"]
        for name in others { try Data([1]).write(to: folder.appendingPathComponent(name)) }
        let old = ["Poyomi-2026-11-01-0900.json", "Poyomi-2026-11-02-0900.json", "Poyomi-2026-11-03-0900.json"]
        for name in old { try Data([2]).write(to: folder.appendingPathComponent(name)) }

        let contents = BackupContents(snapshot: LibrarySnapshot(books: [Book(title: "T", authors: [])], shelves: [], yearlyGoal: 9),
                                      repositories: ["https://example.com/index.min.json"], sources: [],
                                      preferences: BackupPreferences(fit: "height"))
        let url = try AutoBackup.write(contents, date: now, keep: 2, to: folder)
        XCTAssertEqual(url.lastPathComponent, AutoBackup.fileName(for: now))

        let remaining = Set(try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)))
        XCTAssertEqual(remaining, Set(others + ["Poyomi-2026-11-03-0900.json", url.lastPathComponent]))

        // Same format as a manual export.
        let backup = try LibraryBackup.decode(Data(contentsOf: url))
        XCTAssertEqual(backup.version, 4)
        XCTAssertEqual(backup.library.yearlyGoal, 9)
        XCTAssertEqual(backup.repositories, ["https://example.com/index.min.json"])
        XCTAssertEqual(backup.preferences?.fit, "height")
    }

    func testWriteKeepsTheNewFileWhenTheClockWentBack() throws {
        let later = ["Poyomi-2027-01-01-0900.json", "Poyomi-2027-01-02-0900.json", "Poyomi-2027-01-03-0900.json"]
        for name in later { try Data([2]).write(to: folder.appendingPathComponent(name)) }
        let contents = BackupContents(snapshot: LibrarySnapshot(books: [], shelves: [], yearlyGoal: 1),
                                      repositories: [], sources: [], preferences: nil)
        let url = try AutoBackup.write(contents, date: now, keep: 2, to: folder)
        let remaining = Set(try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)))
        XCTAssertEqual(remaining, [url.lastPathComponent, "Poyomi-2027-01-03-0900.json"])
    }
}

final class BackupPreferencesTests: XCTestCase {
    private let sourceSuite = "BackupPreferencesTests.source"
    private let targetSuite = "BackupPreferencesTests.target"
    private var source: UserDefaults!
    private var target: UserDefaults!

    override func setUp() {
        source = UserDefaults(suiteName: sourceSuite)
        target = UserDefaults(suiteName: targetSuite)
        source.removePersistentDomain(forName: sourceSuite)
        target.removePersistentDomain(forName: targetSuite)
    }

    override func tearDown() {
        source.removePersistentDomain(forName: sourceSuite)
        target.removePersistentDomain(forName: targetSuite)
    }

    func testCollectApplyRoundTrip() throws {
        var reader = ReaderSettings()
        reader.fit = .height
        reader.cropBorders = true
        reader.tapZones = false
        reader.invertTaps = true
        reader.brightness = 0.6
        reader.filter = .sepia
        reader.keepScreenOn = false
        reader.autoScrollSpeed = 120
        reader.spreads = .always
        reader.deleteAfterReading = true
        reader.save(to: source)
        source.set(true, forKey: AppSettings.downloadsWifiOnlyKey)
        source.set(ImageCacheLimit.mb250.rawValue, forKey: AppSettings.imageCacheLimitKey)
        source.set(ReduceMotionSetting.on.rawValue, forKey: AppSettings.reduceMotionKey)
        source.set(false, forKey: AppSettings.libraryGridKey)
        source.set(LibrarySort.author.rawValue, forKey: AppSettings.librarySortKey)

        let collected = BackupPreferences.collect(from: source)
        let decoded = try JSONDecoder.poyomi.decode(BackupPreferences.self, from: JSONEncoder.poyomi.encode(collected))
        XCTAssertEqual(decoded, collected)
        decoded.apply(to: target)

        XCTAssertEqual(ReaderSettings.load(from: target), reader)
        XCTAssertTrue(target.bool(forKey: AppSettings.downloadsWifiOnlyKey))
        XCTAssertEqual(AppSettings.imageCacheLimit(in: target), .mb250)
        XCTAssertEqual(AppSettings.reduceMotion(in: target), .on)
        XCTAssertFalse(AppSettings.libraryGrid(in: target))
        XCTAssertEqual(AppSettings.librarySort(in: target), .author)
        XCTAssertEqual(BackupPreferences.collect(from: target), collected)
    }

    func testDefaultsCollectBuiltInValues() {
        let collected = BackupPreferences.collect(from: source)
        XCTAssertEqual(collected.spreads, ReaderSpreads.landscape.rawValue)
        XCTAssertEqual(collected.imageCacheLimit, ImageCacheLimit.default.rawValue)
        XCTAssertEqual(collected.reduceMotion, ReduceMotionSetting.system.rawValue)
        XCTAssertEqual(collected.libraryGrid, true)
        XCTAssertEqual(collected.librarySort, LibrarySort.recent.rawValue)
        XCTAssertEqual(collected.downloadsWifiOnly, false)
    }

    func testUnknownRawValuesAndMissingFieldsAreIgnored() throws {
        target.set(ReaderFit.smart.rawValue, forKey: "reader.fit")
        target.set(ImageCacheLimit.gb2.rawValue, forKey: AppSettings.imageCacheLimitKey)
        target.set(ReduceMotionSetting.off.rawValue, forKey: AppSettings.reduceMotionKey)
        target.set(LibrarySort.title.rawValue, forKey: AppSettings.librarySortKey)
        target.set(true, forKey: AppSettings.downloadsWifiOnlyKey)

        // A newer version's values, plus a key this version doesn't have.
        let json = #"""
        {"fit":"diagonal","filter":"rainbow","spreads":"sideways","imageCacheLimit":123,"reduceMotion":"maybe",
         "librarySort":"colour","cropBorders":true,"brightness":5,"somethingNew":1}
        """#
        let preferences = try JSONDecoder.poyomi.decode(BackupPreferences.self, from: Data(json.utf8))
        preferences.apply(to: target)

        let reader = ReaderSettings.load(from: target)
        XCTAssertEqual(reader.fit, .smart)
        XCTAssertEqual(reader.filter, .none)
        XCTAssertEqual(reader.spreads, .landscape)
        XCTAssertTrue(reader.cropBorders)
        XCTAssertEqual(reader.brightness, ReaderSettings.brightnessRange.upperBound)
        XCTAssertEqual(AppSettings.imageCacheLimit(in: target), .gb2)
        XCTAssertEqual(AppSettings.reduceMotion(in: target), .off)
        XCTAssertEqual(AppSettings.librarySort(in: target), .title)
        XCTAssertTrue(target.bool(forKey: AppSettings.downloadsWifiOnlyKey))
    }

    func testV3BackupWithoutPreferencesDecodes() throws {
        let json = #"""
        {"version":3,"exported":"2026-03-04T05:06:07Z","covers":{},"library":{"books":[],"shelves":[],"yearlyGoal":5},
         "repositories":["https://example.com/index.min.json"],"sources":[]}
        """#
        let backup = try LibraryBackup.decode(Data(json.utf8))
        XCTAssertEqual(backup.version, 3)
        XCTAssertNil(backup.preferences)
        XCTAssertEqual(backup.repositories, ["https://example.com/index.min.json"])
        XCTAssertEqual(backup.library.yearlyGoal, 5)
    }

    func testBackupWithUnknownPreferenceValuesStillDecodes() throws {
        let json = #"""
        {"version":5,"exported":"2026-03-04T05:06:07Z","covers":{},"library":{"books":[],"shelves":[],"yearlyGoal":5},
         "preferences":{"fit":"diagonal","imageCacheLimit":7}}
        """#
        let backup = try LibraryBackup.decode(Data(json.utf8))
        XCTAssertEqual(backup.preferences?.fit, "diagonal")
        XCTAssertEqual(backup.preferences?.imageCacheLimit, 7)
    }

    func testPreferenceOfTheWrongTypeIsDroppedNotFatal() throws {
        let json = #"""
        {"version":4,"exported":"2026-03-04T05:06:07Z","covers":{},"library":{"books":[],"shelves":[],"yearlyGoal":5},
         "preferences":{"fit":"height","cropBorders":"yes","imageCacheLimit":"big","brightness":0.5}}
        """#
        let backup = try LibraryBackup.decode(Data(json.utf8))
        XCTAssertEqual(backup.version, 4)
        XCTAssertEqual(backup.preferences, BackupPreferences(fit: "height", brightness: 0.5))
    }

    func testSummaryMentionsRestoredSettings() {
        let plain = BackupImportResult(added: 1, updated: 0, repositories: [], sources: [])
        XCTAssertEqual(plain.summary(reinstalling: 0), "Added 1 series.")
        let withSettings = BackupImportResult(added: 1, updated: 0, repositories: [], sources: [], preferences: BackupPreferences())
        XCTAssertEqual(withSettings.summary(reinstalling: 0), "Added 1 series. Restored your settings.")
        let nothingNew = BackupImportResult(added: 0, updated: 0, repositories: [], sources: [], preferences: BackupPreferences())
        XCTAssertEqual(nothingNew.summary(reinstalling: 0), "Everything in that backup is already in your library. Restored your settings.")
    }
}
