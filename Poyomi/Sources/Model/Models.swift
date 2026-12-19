import Foundation
import SwiftUI

// MARK: - Reading status

enum ReadingStatus: String, Codable, CaseIterable, Identifiable {
    case wantToRead
    case reading
    case finished
    case abandoned

    var id: String { rawValue }

    var title: String {
        switch self {
        case .wantToRead: "Want to Read"
        case .reading: "Reading"
        case .finished: "Finished"
        case .abandoned: "Set Aside"
        }
    }

    var shortTitle: String {
        switch self {
        case .wantToRead: "Later"
        case .reading: "Reading"
        case .finished: "Read"
        case .abandoned: "Paused"
        }
    }

    var symbol: String {
        switch self {
        case .wantToRead: "bookmark.fill"
        case .reading: "book.fill"
        case .finished: "checkmark.seal.fill"
        case .abandoned: "pause.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .wantToRead: Theme.mist
        case .reading: Theme.amber
        case .finished: Theme.sage
        case .abandoned: Theme.ember
        }
    }
}

// MARK: - Value types

struct RGB: Codable, Hashable {
    var r: Double
    var g: Double
    var b: Double

    var color: Color { Color(red: r, green: g, blue: b) }
}

struct ReadingSession: Codable, Identifiable, Hashable {
    var id = UUID()
    var date: Date
    var startPage: Int
    var endPage: Int
    var duration: TimeInterval

    var pages: Int { max(0, endPage - startPage) }
}

struct BookNote: Codable, Identifiable, Hashable {
    var id = UUID()
    var text: String
    var page: Int?
    var isQuote: Bool
    var date = Date()
}

struct Shelf: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var symbol: String
    var hue: Double
    var rule: ShelfRule? = nil

    var color: Color { Color(hue: hue, saturation: 0.45, brightness: 0.92) }

    static let symbols = ["sparkles", "moon.stars.fill", "leaf.fill", "flame.fill", "cup.and.saucer.fill",
                          "globe.europe.africa.fill", "brain.head.profile", "heart.fill", "theatermasks.fill",
                          "mountain.2.fill", "graduationcap.fill", "wand.and.stars"]
}

// MARK: - Book

struct Book: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var authors: [String]
    var isbn: String?
    var openLibraryKey: String?
    var pageCount: Int?
    var publishYear: Int?
    var publisher: String?
    var subjects: [String] = []
    var summary: String?
    var coverFile: String?
    var coverTint: RGB?
    var coverHue: Double
    var status: ReadingStatus
    var currentPage: Int = 0
    var rating: Int = 0
    var isFavorite = false
    var dateAdded = Date()
    var dateStarted: Date?
    var dateFinished: Date?
    var notes: [BookNote] = []
    var sessions: [ReadingSession] = []
    var shelfIDs: [UUID] = []
    /// Set for manga / manhwa / manhua followed through an Aidoku source.
    var series: SeriesLink?

    init(title: String, authors: [String], status: ReadingStatus = .wantToRead) {
        self.title = title
        self.authors = authors
        self.status = status
        self.coverHue = Book.stableHue(for: title + authors.joined())
    }

    static func stableHue(for text: String) -> Double {
        let sum = text.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return Double(sum % 360) / 360
    }

    var authorLine: String {
        authors.isEmpty ? "Unknown author" : authors.joined(separator: ", ")
    }

    var isSeries: Bool { series != nil }

    var progress: Double {
        if status == .finished { return 1 }
        if let series {
            let counts = series.chapterTotals
            guard counts.total > 0 else { return 0 }
            return min(1, Double(counts.read) / Double(counts.total))
        }
        guard let total = pageCount, total > 0 else { return 0 }
        return min(1, max(0, Double(currentPage) / Double(total)))
    }

    var pagesRemaining: Int? {
        if series != nil { return nil }
        guard let total = pageCount else { return nil }
        return max(0, total - currentPage)
    }

    var tint: Color {
        coverTint?.color ?? Color(hue: coverHue, saturation: 0.5, brightness: 0.85)
    }

    var lastActivity: Date {
        let sessionDate = sessions.map(\.date).max() ?? .distantPast
        return max(sessionDate, dateStarted ?? .distantPast, dateAdded)
    }

    var totalReadingTime: TimeInterval { sessions.reduce(0) { $0 + $1.duration } }

    /// Average pages per minute across timed sessions, used to estimate time left.
    var minutesRemainingEstimate: Int? {
        let timed = sessions.filter { $0.duration > 60 && $0.pages > 0 }
        guard let remaining = pagesRemaining, remaining > 0, !timed.isEmpty else { return nil }
        let pages = timed.reduce(0) { $0 + $1.pages }
        let minutes = timed.reduce(0) { $0 + $1.duration } / 60
        guard pages > 0 else { return nil }
        return Int((Double(remaining) * minutes / Double(pages)).rounded())
    }
}

// MARK: - Persistence snapshot

struct LibrarySnapshot: Codable {
    var books: [Book]
    var shelves: [Shelf]
    var yearlyGoal: Int
    /// New chapters found by update checks, newest first. Optional so older files decode.
    var updates: [UpdateEntry]? = nil
}

struct LibraryBackup: Codable {
    /// 2 adds series chapter lists, update baselines, the updates feed and reader preferences.
    /// 3 adds source repositories and installed sources, so a fresh install can reinstall them.
    /// 4 adds app and reader settings.
    var version = 4
    var exported = Date()
    var library: LibrarySnapshot
    var covers: [String: Data]
    // Optional so older backups still decode.
    var repositories: [String]? = nil
    var sources: [BackupSource]? = nil
    var preferences: BackupPreferences? = nil
}

extension LibraryBackup {
    /// Reads a backup of any version, or a bare library file (which carries no covers or sources).
    static func decode(_ data: Data) throws -> LibraryBackup {
        if let full = try? JSONDecoder.poyomi.decode(LibraryBackup.self, from: data) { return full }
        return LibraryBackup(library: try JSONDecoder.poyomi.decode(LibrarySnapshot.self, from: data), covers: [:])
    }
}

/// What a backup needs to reinstall a source: the package itself is fetched again from its repository's index.
struct BackupSource: Codable, Hashable {
    var repository: String
    var sourceID: String
    /// The installed source's key (`repository#sourceID`); series and downloads refer to sources by it.
    var key: String
    var name: String
    var version: Int
}

extension BackupSource {
    init(_ source: InstalledSource) {
        self.init(repository: source.repository, sourceID: source.sourceID, key: source.key, name: source.name, version: source.version)
    }
}

/// App and reader settings carried in a backup. Every field is optional and enums travel as raw values, so a backup
/// from another version still decodes; a missing or unrecognised value leaves that setting as it is.
/// Notification permission and the new-chapter alerts switch are left out: they depend on this device's permission.
struct BackupPreferences: Codable, Equatable {
    // Reader defaults (`ReaderSettings`).
    var fit: String? = nil
    var cropBorders: Bool? = nil
    var upscale: Bool? = nil
    var tapZones: Bool? = nil
    var invertTaps: Bool? = nil
    var brightness: Double? = nil
    var filter: String? = nil
    var continuous: Bool? = nil
    var keepScreenOn: Bool? = nil
    var autoScrollSpeed: Double? = nil
    var spreads: String? = nil
    var deleteAfterReading: Bool? = nil
    // App settings (`AppSettings`).
    var downloadsWifiOnly: Bool? = nil
    var imageCacheLimit: Int? = nil
    var reduceMotion: String? = nil
    var libraryGrid: Bool? = nil
    var librarySort: String? = nil
}

extension BackupPreferences {
    /// Lenient: a value of an unexpected type (another version's) is dropped rather than failing the whole backup.
    /// In an extension, so the memberwise initialiser stays.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys) -> T? {
            try? container.decodeIfPresent(T.self, forKey: key)
        }
        self.init(fit: value(.fit), cropBorders: value(.cropBorders), upscale: value(.upscale), tapZones: value(.tapZones), invertTaps: value(.invertTaps),
                  brightness: value(.brightness), filter: value(.filter), continuous: value(.continuous), keepScreenOn: value(.keepScreenOn),
                  autoScrollSpeed: value(.autoScrollSpeed), spreads: value(.spreads), deleteAfterReading: value(.deleteAfterReading),
                  downloadsWifiOnly: value(.downloadsWifiOnly), imageCacheLimit: value(.imageCacheLimit),
                  reduceMotion: value(.reduceMotion), libraryGrid: value(.libraryGrid), librarySort: value(.librarySort))
    }

    /// The settings currently in effect in `defaults`, built-in defaults included.
    static func collect(from defaults: UserDefaults = .standard) -> BackupPreferences {
        let reader = ReaderSettings.load(from: defaults)
        return BackupPreferences(
            fit: reader.fit.rawValue, cropBorders: reader.cropBorders, upscale: reader.upscale, tapZones: reader.tapZones, invertTaps: reader.invertTaps,
            brightness: reader.brightness, filter: reader.filter.rawValue, continuous: reader.continuous, keepScreenOn: reader.keepScreenOn,
            autoScrollSpeed: reader.autoScrollSpeed, spreads: reader.spreads.rawValue, deleteAfterReading: reader.deleteAfterReading,
            downloadsWifiOnly: defaults.bool(forKey: AppSettings.downloadsWifiOnlyKey),
            imageCacheLimit: AppSettings.imageCacheLimit(in: defaults).rawValue,
            reduceMotion: AppSettings.reduceMotion(in: defaults).rawValue,
            libraryGrid: AppSettings.libraryGrid(in: defaults),
            librarySort: AppSettings.librarySort(in: defaults).rawValue)
    }

    /// Writes the values present here into `defaults`, skipping raw values this version doesn't know.
    func apply(to defaults: UserDefaults = .standard) {
        var reader = ReaderSettings.load(from: defaults)
        if let fit = fit.flatMap(ReaderFit.init(rawValue:)) { reader.fit = fit }
        if let cropBorders { reader.cropBorders = cropBorders }
        if let upscale { reader.upscale = upscale }
        if let tapZones { reader.tapZones = tapZones }
        if let invertTaps { reader.invertTaps = invertTaps }
        if let brightness, brightness.isFinite {
            reader.brightness = min(max(brightness, ReaderSettings.brightnessRange.lowerBound), ReaderSettings.brightnessRange.upperBound)
        }
        if let filter = filter.flatMap(ReaderFilter.init(rawValue:)) { reader.filter = filter }
        if let continuous { reader.continuous = continuous }
        if let keepScreenOn { reader.keepScreenOn = keepScreenOn }
        if let autoScrollSpeed, autoScrollSpeed.isFinite {
            reader.autoScrollSpeed = min(max(autoScrollSpeed, ReaderSettings.autoScrollRange.lowerBound), ReaderSettings.autoScrollRange.upperBound)
        }
        if let spreads = spreads.flatMap(ReaderSpreads.init(rawValue:)) { reader.spreads = spreads }
        if let deleteAfterReading { reader.deleteAfterReading = deleteAfterReading }
        reader.save(to: defaults)

        if let downloadsWifiOnly { defaults.set(downloadsWifiOnly, forKey: AppSettings.downloadsWifiOnlyKey) }
        if let limit = imageCacheLimit.flatMap(ImageCacheLimit.init(rawValue:)) {
            defaults.set(limit.rawValue, forKey: AppSettings.imageCacheLimitKey)
        }
        if let motion = reduceMotion.flatMap(ReduceMotionSetting.init(rawValue:)) {
            defaults.set(motion.rawValue, forKey: AppSettings.reduceMotionKey)
        }
        if let libraryGrid { defaults.set(libraryGrid, forKey: AppSettings.libraryGridKey) }
        if let sort = librarySort.flatMap(LibrarySort.init(rawValue:)) { defaults.set(sort.rawValue, forKey: AppSettings.librarySortKey) }
    }
}

// MARK: - Formatting helpers

enum Format {
    static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        if hours > 0 { return "\(hours)h \(minutes)m" }
        if minutes > 0 { return "\(minutes)m" }
        return total > 0 ? "<1m" : "—"
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }

    static let shortDate: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        return f
    }()

    static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return f
    }()

    static func relativeDay(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "Today" }
        if cal.isDateInYesterday(date) { return "Yesterday" }
        return shortDate.string(from: date)
    }
}
