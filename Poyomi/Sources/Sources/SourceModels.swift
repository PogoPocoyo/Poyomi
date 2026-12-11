import CryptoKit
import Foundation

// MARK: - Aidoku data (mirrors the JSON produced by engine)

/// A manga / manhwa / manhua series as returned by an Aidoku source.
struct SourceManga: Codable, Hashable, Identifiable {
    var key: String
    var title: String
    var cover: String?
    var artists: [String]?
    var authors: [String]?
    var description: String?
    var url: String?
    var tags: [String]?
    var status: String?
    var contentRating: String?
    var viewer: String?
    var chapters: [SourceChapter]?

    var id: String { key }

    enum CodingKeys: String, CodingKey {
        case key, title, cover, artists, authors, description, url, tags, status, viewer, chapters
        case contentRating = "content_rating"
    }

    var withoutChapters: SourceManga {
        var copy = self
        copy.chapters = nil
        return copy
    }

    var creators: [String] {
        var names = authors ?? []
        for artist in artists ?? [] where !names.contains(artist) { names.append(artist) }
        return names
    }

    var statusLabel: String? {
        switch status {
        case "Ongoing": "Ongoing"
        case "Completed": "Completed"
        case "Cancelled": "Cancelled"
        case "Hiatus": "On hiatus"
        default: nil
        }
    }

    var isAdult: Bool { contentRating == "NSFW" }

    /// Best reading mode for this series when the user hasn't picked one.
    var suggestedMode: ReaderMode {
        switch viewer {
        case "Webtoon", "Vertical": return .webtoon
        case "RightToLeft": return .rightToLeft
        case "LeftToRight": return .leftToRight
        default:
            let lowered = (tags ?? []).map { $0.lowercased() }
            if lowered.contains(where: { $0.contains("manhwa") || $0.contains("manhua") || $0.contains("webtoon") || $0.contains("long strip") || $0.contains("full color") }) {
                return .webtoon
            }
            return .rightToLeft
        }
    }
}

struct SourceChapter: Codable, Hashable, Identifiable {
    var key: String
    var title: String?
    var chapterNumber: Double?
    var volumeNumber: Double?
    var dateUploaded: Int64?
    var scanlators: [String]?
    var url: String?
    var language: String?
    var thumbnail: String?
    var locked: Bool?

    var id: String { key }

    enum CodingKeys: String, CodingKey {
        case key, title, scanlators, url, language, thumbnail, locked
        case chapterNumber = "chapter_number"
        case volumeNumber = "volume_number"
        case dateUploaded = "date_uploaded"
    }

    private static func number(_ value: Double) -> String {
        value.rounded() == value ? String(Int(value)) : String(format: "%.1f", value)
    }

    var shortTitle: String {
        if let chapterNumber { return "Ch. \(Self.number(chapterNumber))" }
        if let title, !title.isEmpty { return title }
        return "Chapter"
    }

    var displayTitle: String {
        var head: [String] = []
        if let volumeNumber { head.append("Vol. \(Self.number(volumeNumber))") }
        if let chapterNumber { head.append("Ch. \(Self.number(chapterNumber))") }
        let prefix = head.joined(separator: " ")
        if let title, !title.isEmpty, title != prefix {
            return prefix.isEmpty ? title : "\(prefix) · \(title)"
        }
        return prefix.isEmpty ? "Chapter" : prefix
    }

    var uploadDate: Date? {
        guard let dateUploaded, dateUploaded > 0 else { return nil }
        // Some sources report milliseconds.
        let seconds = dateUploaded > 100_000_000_000 ? Double(dateUploaded) / 1000 : Double(dateUploaded)
        return Date(timeIntervalSince1970: seconds)
    }
}

struct SourcePage: Decodable, Hashable {
    var url: String?
    var context: [String: String]?
    var text: String?
    var imageId: Int?
    var zip: String?
    var path: String?
}

struct SourceListing: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    var kind: String?

    init(id: String, name: String? = nil, kind: String? = nil) {
        self.id = id
        self.name = name ?? id
        self.kind = kind
    }

    /// Sources may declare listings with only an id (Comix: `{"id": "Trending Webtoon"}`); the name then defaults to it.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        kind = try c.decodeIfPresent(String.self, forKey: .kind)
    }
}

struct MangaPageResult: Decodable {
    var entries: [SourceManga]
    var hasNextPage: Bool

    enum CodingKeys: String, CodingKey {
        case entries
        case hasNextPage = "has_next_page"
    }
}

struct SourceMetadata: Decodable {
    struct Info: Decodable {
        var id: String?
        var name: String?
        var languages: [String]?
        var url: String?
        var urls: [String]?
    }

    var info: Info?
    var listings: [SourceListing]?
    var capabilities: SourceCapabilities?
    var baseUrl: String?
    /// The source's search filters (filters.json plus dynamic ones), kept as raw JSON: Poyomi only reads the genre ones.
    var filters: [JSONValue]?

    var baseURL: String? { baseUrl ?? info?.url ?? info?.urls?.first }
}

/// Optional SDK features a source implements, as reported by the engine from its wasm exports.
struct SourceCapabilities: Decodable, Equatable {
    var providesListings = false
    var dynamicListings = false
    var providesHome = false
    var providesImageRequests = false
    var processesPages = false
    var processesCovers = false
    var providesBaseUrl = false

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func flag(_ key: CodingKeys) -> Bool { (try? c.decodeIfPresent(Bool.self, forKey: key)) ?? false }
        providesListings = flag(.providesListings)
        dynamicListings = flag(.dynamicListings)
        providesHome = flag(.providesHome)
        providesImageRequests = flag(.providesImageRequests)
        processesPages = flag(.processesPages)
        processesCovers = flag(.processesCovers)
        providesBaseUrl = flag(.providesBaseUrl)
    }

    enum CodingKeys: String, CodingKey {
        case providesListings, dynamicListings, providesHome, providesImageRequests, processesPages, processesCovers, providesBaseUrl
    }
}

/// An image request built by the source (`get_image_request`) or a plain GET, with the URL already absolute.
struct ImageRequestSpec: Decodable, Equatable {
    var url: String
    var method: String?
    var headers: [String: String]?
    var body: String?
}

/// What Discover should load for a source. Aidoku's rule: a non-empty query searches; otherwise the selected tab
/// (home, or a listing that belongs to this source); with nothing selected, the home page when the source provides
/// one, else its first listing; a source with neither is browsed by an empty search. A listing id from another
/// source can never be sent.
enum BrowsePlan: Equatable {
    case home
    case listing(SourceListing)
    case search(String)

    /// Tab id used for a source's home page in Discover.
    static let homeID = "poyomi.home"

    static func make(query: String, selectedListingID: String?, listings: [SourceListing], providesHome: Bool = false) -> BrowsePlan {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return .search(trimmed) }
        if providesHome && selectedListingID == homeID { return .home }
        if let selectedListingID, let selected = listings.first(where: { $0.id == selectedListingID }) { return .listing(selected) }
        if providesHome { return .home }
        if let first = listings.first { return .listing(first) }
        return .search("")
    }
}

/// Identifies one Discover request. Responses are only applied while the screen still shows the same context.
struct BrowseContext: Hashable {
    var sourceKey: String
    var listingID: String?
    var query: String
    /// The source's own tags the results are narrowed to, alongside any typed query.
    var tags = TagSelection()
}

struct EngineImage: Decodable {
    var mime: String
    var data: String
}

// MARK: - Repositories

struct RepositoryEntry: Decodable {
    var id: String
    var name: String
    var version: Int?
    var iconURL: String?
    var icon: String?
    var downloadURL: String?
    var file: String?
    var languages: [String]?
    var lang: String?
    var contentRating: Int?
    var baseURL: String?
}

struct RepositoryIndex: Decodable {
    var name: String?
    var sources: [RepositoryEntry]

    init(from decoder: Decoder) throws {
        if let list = try? decoder.singleValueContainer().decode([LenientEntry].self) {
            name = nil
            sources = list.compactMap(\.entry)
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        sources = try container.decode([LenientEntry].self, forKey: .sources).compactMap(\.entry)
    }

    enum CodingKeys: String, CodingKey { case name, sources }

    /// Skips malformed entries instead of failing the whole repository.
    private struct LenientEntry: Decodable {
        let entry: RepositoryEntry?
        init(from decoder: Decoder) throws { entry = try? RepositoryEntry(from: decoder) }
    }
}

/// A source offered by a repository, with absolute URLs.
struct AvailableSource: Codable, Hashable, Identifiable {
    var key: String
    var sourceID: String
    var name: String
    var version: Int
    var iconURL: String?
    var downloadURL: String
    var languages: [String]
    var contentRating: Int
    var baseURL: String?
    var repository: String

    var id: String { key }
    var isAdult: Bool { contentRating >= 2 }
    var languageLabel: String { languages.map { Locale.current.localizedString(forLanguageCode: $0) ?? $0 }.prefix(2).joined(separator: ", ") }

    init?(entry: RepositoryEntry, repository: String) {
        guard let base = URL(string: repository) else { return nil }
        let download = entry.downloadURL ?? entry.file.map { "sources/" + $0 }
        guard let download, let downloadURL = URL(string: download, relativeTo: base)?.absoluteURL else { return nil }
        key = repository + "#" + entry.id
        sourceID = entry.id
        name = entry.name
        version = max(1, entry.version ?? 1)
        if let icon = entry.iconURL ?? entry.icon.map({ "icons/" + $0 }) {
            iconURL = URL(string: icon, relativeTo: base)?.absoluteURL.absoluteString
        }
        self.downloadURL = downloadURL.absoluteString
        languages = entry.languages ?? [entry.lang ?? "und"]
        contentRating = entry.contentRating ?? 0
        baseURL = entry.baseURL
        self.repository = repository
    }
}

struct InstalledSource: Codable, Hashable, Identifiable {
    var key: String
    var sourceID: String
    var name: String
    var version: Int
    var iconURL: String?
    var languages: [String]
    var contentRating: Int
    var baseURL: String?
    var repository: String
    var installedAt = Date()

    var id: String { key }
    var directoryName: String { SourceHash.hex(key) }
    var languageLabel: String { languages.map { Locale.current.localizedString(forLanguageCode: $0) ?? $0 }.prefix(2).joined(separator: ", ") }

    init(_ source: AvailableSource) {
        key = source.key
        sourceID = source.sourceID
        name = source.name
        version = source.version
        iconURL = source.iconURL
        languages = source.languages
        contentRating = source.contentRating
        baseURL = source.baseURL
        repository = source.repository
    }
}

// MARK: - Library link

/// Connects a library entry to a series on an installed source and stores reading position.
struct SeriesLink: Codable, Hashable {
    var sourceKey: String
    var sourceName: String
    var manga: SourceManga
    var chapterCount: Int = 0
    var readChapters: [String] = []
    var lastChapterKey: String?
    var lastChapterTitle: String?
    var lastPage: Int = 0
    var readingMode: ReaderMode?
    // Everything below is optional so library files written by older builds still decode.
    /// The last chapter list fetched for this series, so it can be browsed offline.
    var chapters: [SourceChapter]?
    /// Chapter keys already known when the series was last checked; chapters outside this set are "new".
    /// `nil` means no baseline yet: the next check records one without reporting anything.
    var knownChapterKeys: [String]?
    var lastChecked: Date?
    /// Download newly found chapters automatically.
    var autoDownload: Bool?
    var fitMode: ReaderFit?
    var cropBorders: Bool?
    /// Sharpen pages with the upscaling model; nil follows the global reader setting.
    var upscale: Bool?

    var mode: ReaderMode { readingMode ?? manga.suggestedMode }

    /// Chapters (in reading order) the reader hasn't finished.
    var unreadChapters: [SourceChapter] {
        guard let chapters else { return [] }
        let read = Set(readChapters)
        return chapters.readingOrder.filter { !read.contains($0.key) }
    }

    /// Unread count: exact when the chapter list is stored, estimated from counts otherwise.
    var unreadCount: Int {
        if let chapters {
            // Counted without putting the list in reading order: tiles and the unread sort ask for this often.
            guard !readChapters.isEmpty else { return chapters.count }
            let read = Set(readChapters)
            return chapters.reduce(0) { read.contains($1.key) ? $0 : $0 + 1 }
        }
        return max(0, chapterCount - readChapters.count)
    }

    /// Keys of chapters found by update checks that the reader hasn't opened yet.
    func isNew(_ chapter: SourceChapter, in updates: [UpdateEntry], bookID: UUID) -> Bool {
        !readChapters.contains(chapter.key)
            && updates.contains { $0.bookID == bookID && $0.chapterKey == chapter.key }
    }
}

/// How a page is sized in the reader.
enum ReaderFit: String, Codable, CaseIterable, Identifiable {
    case width, height, smart
    var id: String { rawValue }

    var title: String {
        switch self {
        case .width: "Fit width"
        case .height: "Fit height"
        case .smart: "Smart fit"
        }
    }

    var symbol: String {
        switch self {
        case .width: "arrow.left.and.right"
        case .height: "arrow.up.and.down"
        case .smart: "sparkles"
        }
    }
}

/// A chapter found by an update check.
struct UpdateEntry: Codable, Hashable, Identifiable {
    var id = UUID()
    var bookID: UUID
    var chapterKey: String
    var chapterTitle: String
    var found: Date
    var seen = false

    enum CodingKeys: String, CodingKey { case id, bookID, chapterKey, chapterTitle, found, seen }

    init(bookID: UUID, chapterKey: String, chapterTitle: String, found: Date, seen: Bool = false) {
        self.bookID = bookID
        self.chapterKey = chapterKey
        self.chapterTitle = chapterTitle
        self.found = found
        self.seen = seen
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        bookID = try c.decode(UUID.self, forKey: .bookID)
        chapterKey = try c.decode(String.self, forKey: .chapterKey)
        chapterTitle = try c.decodeIfPresent(String.self, forKey: .chapterTitle) ?? "Chapter"
        found = try c.decode(Date.self, forKey: .found)
        seen = try c.decodeIfPresent(Bool.self, forKey: .seen) ?? false
    }
}

enum ReaderMode: String, Codable, CaseIterable, Identifiable {
    case webtoon, rightToLeft, leftToRight
    var id: String { rawValue }

    var title: String {
        switch self {
        case .webtoon: "Vertical scroll"
        case .rightToLeft: "Right to left"
        case .leftToRight: "Left to right"
        }
    }

    var symbol: String {
        switch self {
        case .webtoon: "arrow.down.doc"
        case .rightToLeft: "arrow.left.square"
        case .leftToRight: "arrow.right.square"
        }
    }
}

struct SeriesRoute: Hashable {
    var sourceKey: String
    var manga: SourceManga
}

enum SourceHash {
    static func hex(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

extension Array where Element == SourceChapter {
    /// Chapters in reading order (first chapter first). Aidoku sources usually list newest first.
    var readingOrder: [SourceChapter] {
        guard count > 1 else { return self }
        if let first = first?.chapterNumber, let last = last?.chapterNumber, first != last {
            return first > last ? reversed() : self
        }
        return reversed()
    }
}
