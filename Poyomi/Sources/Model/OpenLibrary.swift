import Foundation

/// A book found in the Open Library catalogue.
struct CatalogBook: Identifiable, Hashable {
    let id: String
    let title: String
    let authors: [String]
    let year: Int?
    let coverID: Int?
    let pages: Int?
    let isbn: String?
    let subjects: [String]
    let publisher: String?

    func coverURL(_ size: String = "M") -> URL? {
        guard let coverID else { return nil }
        return URL(string: "https://covers.openlibrary.org/b/id/\(coverID)-\(size).jpg?default=false")
    }

    var authorLine: String { authors.isEmpty ? "Unknown author" : authors.prefix(2).joined(separator: ", ") }
}

enum CatalogError: LocalizedError {
    case badResponse
    var errorDescription: String? { "The catalogue didn't respond. Check your connection and try again." }
}

/// Minimal client for the public Open Library APIs (no key required).
enum OpenLibrary {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.httpAdditionalHeaders = ["User-Agent": "Poyomi-iOS/1.0"]
        return URLSession(configuration: config)
    }()

    private static let fields = "key,title,author_name,first_publish_year,cover_i,number_of_pages_median,isbn,subject,publisher"

    private struct SearchResponse: Decodable {
        let docs: [Doc]
    }

    private struct Doc: Decodable {
        let key: String
        let title: String?
        let author_name: [String]?
        let first_publish_year: Int?
        let cover_i: Int?
        let number_of_pages_median: Int?
        let isbn: [String]?
        let subject: [String]?
        let publisher: [String]?

        var catalogBook: CatalogBook? {
            guard let title, !title.isEmpty else { return nil }
            let preferredISBN = isbn?.first(where: { $0.count == 13 && ($0.hasPrefix("978") || $0.hasPrefix("979")) }) ?? isbn?.first
            let cleanSubjects = (subject ?? [])
                .filter { $0.count <= 28 && !$0.contains(":") && !$0.lowercased().contains("fiction, ") }
                .prefix(8)
            return CatalogBook(id: key, title: title, authors: author_name ?? [], year: first_publish_year,
                               coverID: cover_i, pages: number_of_pages_median, isbn: preferredISBN,
                               subjects: Array(cleanSubjects), publisher: publisher?.first)
        }
    }

    static func search(_ query: String, limit: Int = 30) async throws -> [CatalogBook] {
        var components = URLComponents(string: "https://openlibrary.org/search.json")!
        components.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "fields", value: fields),
        ]
        guard let url = components.url else { throw CatalogError.badResponse }
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw CatalogError.badResponse }
        let decoded = try JSONDecoder().decode(SearchResponse.self, from: data)
        var seen = Set<String>()
        return decoded.docs.compactMap(\.catalogBook).filter { seen.insert($0.id).inserted }
    }

    static func lookup(isbn: String) async throws -> CatalogBook? {
        let results = try await search("isbn:\(isbn)", limit: 1)
        if let first = results.first {
            return CatalogBook(id: first.id, title: first.title, authors: first.authors, year: first.year,
                               coverID: first.coverID, pages: first.pages, isbn: isbn,
                               subjects: first.subjects, publisher: first.publisher)
        }
        return try await editionLookup(isbn: isbn)
    }

    // Fallback for ISBNs the search index doesn't know yet.
    private struct Edition: Decodable {
        struct Ref: Decodable { let key: String }
        let title: String?
        let number_of_pages: Int?
        let covers: [Int]?
        let publishers: [String]?
        let publish_date: String?
        let authors: [Ref]?
        let works: [Ref]?
    }

    private struct Author: Decodable { let name: String? }

    private static func editionLookup(isbn: String) async throws -> CatalogBook? {
        guard let url = URL(string: "https://openlibrary.org/isbn/\(isbn).json") else { return nil }
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        let edition = try JSONDecoder().decode(Edition.self, from: data)
        guard let title = edition.title else { return nil }
        var names: [String] = []
        for ref in (edition.authors ?? []).prefix(3) {
            if let authorURL = URL(string: "https://openlibrary.org\(ref.key).json"),
               let authorResult = try? await session.data(from: authorURL),
               let author = try? JSONDecoder().decode(Author.self, from: authorResult.0),
               let name = author.name {
                names.append(name)
            }
        }
        let year = edition.publish_date.flatMap { date in
            date.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }.first(where: { $0 > 1000 })
        }
        return CatalogBook(id: edition.works?.first?.key ?? "isbn:\(isbn)", title: title, authors: names,
                           year: year, coverID: edition.covers?.first(where: { $0 > 0 }),
                           pages: edition.number_of_pages, isbn: isbn, subjects: [],
                           publisher: edition.publishers?.first)
    }

    private struct Work: Decodable {
        let description: Description?

        struct Description: Decodable {
            let text: String
            init(from decoder: Decoder) throws {
                let container = try decoder.singleValueContainer()
                if let string = try? container.decode(String.self) {
                    text = string
                } else {
                    let object = try container.decode([String: String].self)
                    text = object["value"] ?? ""
                }
            }
        }
    }

    /// Fetches the long-form description for a work key such as `/works/OL45883W`.
    static func summary(for key: String) async -> String? {
        guard key.hasPrefix("/works/"), let url = URL(string: "https://openlibrary.org\(key).json") else { return nil }
        guard let result = try? await session.data(from: url),
              let work = try? JSONDecoder().decode(Work.self, from: result.0),
              let text = work.description?.text else { return nil }
        let cleaned = text
            .components(separatedBy: "\n----------").first?
            .components(separatedBy: "([source]").first?
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (cleaned?.isEmpty ?? true) ? nil : cleaned
    }

    static func coverData(id: Int) async -> Data? {
        guard let url = URL(string: "https://covers.openlibrary.org/b/id/\(id)-L.jpg?default=false") else { return nil }
        guard let result = try? await session.data(from: url),
              (result.1 as? HTTPURLResponse)?.statusCode == 200, result.0.count > 1000 else { return nil }
        return result.0
    }
}
