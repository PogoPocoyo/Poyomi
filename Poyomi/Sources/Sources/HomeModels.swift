import Foundation

/// A source's home page (Aidoku SDK `HomeLayout`), as returned by the engine's `home` operation.
struct HomeLayout: Decodable, Equatable {
    var components: [HomeComponent]

    /// True when no section has anything to show (e.g. every request hit a bot check).
    var isEmpty: Bool { components.allSatisfy(\.value.isEmpty) }
}

struct HomeComponent: Decodable, Equatable {
    var title: String?
    var subtitle: String?
    var value: HomeComponentValue
}

/// One home section. The engine serialises Rust enums externally tagged: `{"Scroller": {...}}`.
enum HomeComponentValue: Decodable, Equatable {
    case imageScroller(links: [HomeLink], autoScrollInterval: Double?, width: Int?, height: Int?)
    case bigScroller(entries: [SourceManga], autoScrollInterval: Double?)
    case scroller(entries: [HomeLink], listing: SourceListing?)
    case mangaList(ranking: Bool, pageSize: Int?, entries: [HomeLink], listing: SourceListing?)
    case mangaChapterList(pageSize: Int?, entries: [MangaWithChapter], listing: SourceListing?)
    case filters([HomeFilterItem])
    case links([HomeLink])
    case unsupported(String)

    var isEmpty: Bool {
        switch self {
        case .imageScroller(let links, _, _, _): links.isEmpty
        case .bigScroller(let entries, _): entries.isEmpty
        case .scroller(let entries, _): entries.isEmpty
        case .mangaList(_, _, let entries, _): entries.isEmpty
        case .mangaChapterList(_, let entries, _): entries.isEmpty
        case .filters(let items): items.isEmpty
        case .links(let links): links.isEmpty
        case .unsupported: true
        }
    }

    var listing: SourceListing? {
        switch self {
        case .scroller(_, let listing), .mangaList(_, _, _, let listing), .mangaChapterList(_, _, let listing): listing
        default: nil
        }
    }

    private struct ImageScroller: Decodable {
        var links: [HomeLink]
        var autoScrollInterval: Double?
        var width: Int?
        var height: Int?
        enum CodingKeys: String, CodingKey { case links, width, height, autoScrollInterval = "auto_scroll_interval" }
    }

    private struct BigScroller: Decodable {
        var entries: [SourceManga]
        var autoScrollInterval: Double?
        enum CodingKeys: String, CodingKey { case entries, autoScrollInterval = "auto_scroll_interval" }
    }

    private struct Scroller: Decodable {
        var entries: [HomeLink]
        var listing: SourceListing?
    }

    private struct MangaList: Decodable {
        var ranking: Bool?
        var pageSize: Int?
        var entries: [HomeLink]
        var listing: SourceListing?
        enum CodingKeys: String, CodingKey { case ranking, entries, listing, pageSize = "page_size" }
    }

    private struct MangaChapterList: Decodable {
        var pageSize: Int?
        var entries: [MangaWithChapter]
        var listing: SourceListing?
        enum CodingKeys: String, CodingKey { case entries, listing, pageSize = "page_size" }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: AnyCodingKey.self)
        guard let key = container.allKeys.first else { throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Empty home component")) }
        switch key.stringValue {
        case "ImageScroller":
            let v = try container.decode(ImageScroller.self, forKey: key)
            self = .imageScroller(links: v.links, autoScrollInterval: v.autoScrollInterval, width: v.width, height: v.height)
        case "BigScroller":
            let v = try container.decode(BigScroller.self, forKey: key)
            self = .bigScroller(entries: v.entries, autoScrollInterval: v.autoScrollInterval)
        case "Scroller":
            let v = try container.decode(Scroller.self, forKey: key)
            self = .scroller(entries: v.entries, listing: v.listing)
        case "MangaList":
            let v = try container.decode(MangaList.self, forKey: key)
            self = .mangaList(ranking: v.ranking ?? false, pageSize: v.pageSize, entries: v.entries, listing: v.listing)
        case "MangaChapterList":
            let v = try container.decode(MangaChapterList.self, forKey: key)
            self = .mangaChapterList(pageSize: v.pageSize, entries: v.entries, listing: v.listing)
        case "Filters":
            self = .filters(try container.decode([HomeFilterItem].self, forKey: key))
        case "Links":
            self = .links(try container.decode([HomeLink].self, forKey: key))
        default:
            self = .unsupported(key.stringValue)
        }
    }
}

/// A tappable entry in a home section (Aidoku SDK `Link`).
struct HomeLink: Decodable, Equatable, Hashable {
    var title: String
    var subtitle: String?
    var imageURL: String?
    var value: HomeLinkValue?

    enum CodingKeys: String, CodingKey { case title, subtitle, value, imageURL = "image_url" }

    /// The image to show: the link's own image, else the cover of the manga it points to.
    var image: String? {
        if let imageURL, !imageURL.isEmpty { return imageURL }
        if case .manga(let manga) = value { return manga.cover }
        return nil
    }
}

enum HomeLinkValue: Decodable, Equatable, Hashable {
    case url(String)
    case listing(SourceListing)
    case manga(SourceManga)

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: AnyCodingKey.self)
        guard let key = container.allKeys.first else { throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Empty link value")) }
        switch key.stringValue {
        case "Url": self = .url(try container.decode(String.self, forKey: key))
        case "Listing": self = .listing(try container.decode(SourceListing.self, forKey: key))
        case "Manga": self = .manga(try container.decode(SourceManga.self, forKey: key))
        default: throw DecodingError.dataCorruptedError(forKey: key, in: container, debugDescription: "Unknown link kind \(key.stringValue)")
        }
    }
}

struct MangaWithChapter: Decodable, Equatable, Hashable {
    var manga: SourceManga
    var chapter: SourceChapter
}

/// A filter shortcut on a home page; `values` are passed back to the source's search unchanged.
struct HomeFilterItem: Decodable, Equatable, Hashable {
    var title: String
    var values: [JSONValue]?
}

/// Arbitrary JSON, used to round-trip source-defined values (e.g. Aidoku `FilterValue`) without interpreting them.
enum JSONValue: Codable, Hashable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: JSONValue])
    case array([JSONValue])
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([JSONValue].self) { self = .array(value) }
        else { self = .object(try container.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .number(let value):
            // Keep integers integral so Rust deserialisers expecting i32 accept them.
            if value.rounded() == value, abs(value) < 9_007_199_254_740_992 { try container.encode(Int64(value)) } else { try container.encode(value) }
        case .bool(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }
}

struct AnyCodingKey: CodingKey {
    var stringValue: String
    var intValue: Int?
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { stringValue = String(intValue); self.intValue = intValue }
}

/// A grid of manga for one listing or filter shortcut, opened from a home page's "See all" or a filter chip.
struct SourceResultsRoute: Hashable {
    enum Kind: Hashable {
        case listing(SourceListing)
        case filters([JSONValue])
        /// Every page of one source's results for a query, from global search's "See all".
        case search(String)
    }

    var sourceKey: String
    var title: String
    var kind: Kind
}
