import Foundation

/// Wide banner artwork for a series. Sources only give portrait covers, so banners are looked up on AniList by
/// title, and only used when one of AniList's titles matches. Answers (including "no banner") are remembered so each
/// series is looked up once; failed requests are retried next time.
enum BannerStore {
    private static let defaultsKey = "banners.anilist"
    private static let lock = NSLock()
    private static var cache: [String: String] =
        UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: String] ?? [:]

    /// The banner's URL, or nil when there's none (or AniList couldn't be reached).
    static func bannerURL(for title: String) async -> URL? {
        let key = TitleMatch.normalize(title)
        guard !key.isEmpty else { return nil }
        if let known = cached(key) { return known.isEmpty ? nil : URL(string: known) }
        switch await lookUp(title) {
        case .found(let url):
            remember(key, url.absoluteString)
            return url
        case .none:
            remember(key, "")
            return nil
        case .failed:
            return nil
        }
    }

    private static func cached(_ key: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return cache[key]
    }

    private static func remember(_ key: String, _ value: String) {
        lock.lock()
        cache[key] = value
        let snapshot = cache
        lock.unlock()
        UserDefaults.standard.set(snapshot, forKey: defaultsKey)
    }

    private enum Result {
        case found(URL)
        case none
        case failed
    }

    private struct Response: Decodable {
        struct Body: Decodable {
            let page: Page
            enum CodingKeys: String, CodingKey { case page = "Page" }
        }
        struct Page: Decodable { let media: [Media] }
        struct Media: Decodable {
            let bannerImage: String?
            let title: Titles
            let synonyms: [String]?
        }
        struct Titles: Decodable {
            let romaji: String?
            let english: String?
            let native: String?
        }
        let data: Body
    }

    private static func lookUp(_ title: String) async -> Result {
        guard let endpoint = URL(string: "https://graphql.anilist.co") else { return .failed }
        let query = """
        query ($search: String) { Page(perPage: 6) { media(search: $search, type: MANGA) { \
        bannerImage title { romaji english native } synonyms } } }
        """
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 12
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let payload: [String: Any] = ["query": query, "variables": ["search": title]]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return .failed }
        request.httpBody = body
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return .failed }
            let decoded = try JSONDecoder().decode(Response.self, from: data)
            for media in decoded.data.page.media {
                let names = [media.title.romaji, media.title.english, media.title.native].compactMap { $0 } + (media.synonyms ?? [])
                guard names.contains(where: { TitleMatch.score($0, title) >= 0.85 }) else { continue }
                if let banner = media.bannerImage, let url = URL(string: banner) { return .found(url) }
                // The matching entry has no banner; don't fall through to a different series that does.
                return .none
            }
            return .none
        } catch {
            return .failed
        }
    }
}
