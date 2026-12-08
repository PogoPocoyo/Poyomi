import Foundation
import Observation
import UIKit

@MainActor
@Observable
final class SourceManager {
    static let defaultRepositories = [
        "https://aidoku-community.github.io/sources/index.min.json",
        "https://raw.githubusercontent.com/Nyora-Manga/nyora-aidoku/main/public/index.min.json",
    ]

    enum CatalogState: Equatable { case idle, loading, loaded, failed(String) }

    private(set) var repositories: [String] = SourceManager.defaultRepositories
    private(set) var repositoryNames: [String: String] = [:]
    private(set) var catalog: [AvailableSource] = []
    private(set) var catalogState: CatalogState = .idle
    private(set) var installed: [InstalledSource] = []
    private(set) var installing: Set<String> = []
    private(set) var showAdultSources = false
    private(set) var selectedSourceKey: String?

    /// Listings per installed source key, published so views never pair one source with another's listings.
    private(set) var listingsBySource: [String: [SourceListing]] = [:]
    /// Optional features per installed source key (home page, listings, image processing…).
    private(set) var capabilitiesBySource: [String: SourceCapabilities] = [:]
    @ObservationIgnored private var homeCache: [String: HomeLayout] = [:]
    @ObservationIgnored private var metadataCache: [String: SourceMetadata] = [:]
    @ObservationIgnored private var detailsCache: [String: SourceManga] = [:]
    /// Metadata requests in flight, so a screen full of covers asking at once shares one engine call.
    @ObservationIgnored private var metadataLoads: [String: Task<SourceMetadata, Error>] = [:]
    @ObservationIgnored private let stateURL: URL
    let sourcesDirectory: URL

    private struct State: Codable {
        var repositories: [String]
        var installed: [InstalledSource]
        var showAdultSources: Bool
        var selectedSourceKey: String?
    }

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        sourcesDirectory = base.appendingPathComponent("Sources", isDirectory: true)
        try? FileManager.default.createDirectory(at: sourcesDirectory, withIntermediateDirectories: true)
        stateURL = base.appendingPathComponent("sources.json")
        if let data = try? Data(contentsOf: stateURL), let state = try? JSONDecoder().decode(State.self, from: data) {
            repositories = state.repositories
            installed = state.installed.filter { FileManager.default.fileExists(atPath: directory(for: $0).path) }
            showAdultSources = state.showAdultSources
            selectedSourceKey = state.selectedSourceKey
        }
    }

    func setShowAdultSources(_ value: Bool) {
        showAdultSources = value
        persist()
    }

    func select(_ source: InstalledSource) {
        selectedSourceKey = source.key
        persist()
    }

    private func persist() {
        let state = State(repositories: repositories, installed: installed, showAdultSources: showAdultSources, selectedSourceKey: selectedSourceKey)
        if let data = try? JSONEncoder().encode(state) { try? data.write(to: stateURL, options: .atomic) }
    }

    func directory(for source: InstalledSource) -> URL {
        sourcesDirectory.appendingPathComponent(source.directoryName, isDirectory: true)
    }

    func source(_ key: String) -> InstalledSource? { installed.first { $0.key == key } }

    var selectedSource: InstalledSource? {
        selectedSourceKey.flatMap { self.source($0) } ?? installed.first
    }

    // MARK: Repositories

    func refreshCatalog() async {
        catalogState = .loading
        var sources: [AvailableSource] = []
        var failures: [String] = []
        await withTaskGroup(of: (String, Result<RepositoryIndex, Error>).self) { group in
            for repository in repositories {
                group.addTask {
                    do {
                        guard let url = URL(string: repository) else { throw SourceError.download("Invalid repository URL") }
                        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
                        request.setValue(SourceHost.userAgent, forHTTPHeaderField: "User-Agent")
                        let (data, response) = try await URLSession.shared.data(for: request)
                        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw SourceError.download("HTTP error") }
                        return (repository, .success(try JSONDecoder().decode(RepositoryIndex.self, from: data)))
                    } catch {
                        return (repository, .failure(error))
                    }
                }
            }
            for await (repository, result) in group {
                switch result {
                case .success(let index):
                    repositoryNames[repository] = index.name ?? URL(string: repository)?.host ?? repository
                    sources += index.sources.compactMap { AvailableSource(entry: $0, repository: repository) }
                case .failure:
                    failures.append(URL(string: repository)?.host ?? repository)
                }
            }
        }
        catalog = sources.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if catalog.isEmpty && !failures.isEmpty {
            catalogState = .failed("Couldn't reach \(failures.joined(separator: ", ")). Check your connection.")
        } else {
            catalogState = .loaded
        }
    }

    @discardableResult
    func addRepository(_ string: String) -> Bool {
        var text = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        if !text.hasPrefix("http") { text = "https://" + text }
        if !text.hasSuffix(".json") { text = text.hasSuffix("/") ? text + "index.min.json" : text + "/index.min.json" }
        guard URL(string: text) != nil, !repositories.contains(text) else { return false }
        repositories.append(text)
        persist()
        return true
    }

    func removeRepository(_ url: String) {
        repositories.removeAll { $0 == url }
        catalog.removeAll { $0.repository == url }
        persist()
    }

    func update(for source: InstalledSource) -> AvailableSource? {
        catalog.first { $0.key == source.key && $0.version > source.version }
    }

    // MARK: Install

    func install(_ source: AvailableSource) async throws {
        guard !installing.contains(source.key) else { return }
        installing.insert(source.key)
        defer { installing.remove(source.key) }
        guard let url = URL(string: source.downloadURL) else { throw SourceError.download("Invalid package URL") }
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.setValue(SourceHost.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw SourceError.download("The source package couldn't be downloaded.") }
        guard data.count < 16 * 1024 * 1024 else { throw SourceError.download("This source package is too large.") }
        let packageURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".aix")
        try data.write(to: packageURL)
        defer { try? FileManager.default.removeItem(at: packageURL) }

        let record = InstalledSource(source)
        _ = try await SourceEngine.shared.run([
            "op": "install",
            "directory": directory(for: record).path,
            "packagePath": packageURL.path,
            "sourceID": source.sourceID,
        ], as: AnyDecodable.self)
        metadataCache[record.key] = nil
        listingsBySource[record.key] = nil
        capabilitiesBySource[record.key] = nil
        homeCache[record.key] = nil
        detailsCache = detailsCache.filter { !$0.key.hasPrefix(record.key + "|") }
        installed.removeAll { $0.key == record.key }
        installed.append(record)
        installed.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        selectedSourceKey = record.key
        persist()
    }

    // MARK: Restore from backup

    struct RestoreResult: Equatable {
        var installed: [String] = []
        /// Names of sources that couldn't be found in their repository's index or failed to install.
        var failed: [String] = []
    }

    /// Backed-up sources that aren't installed, once each.
    func missingSources(_ sources: [BackupSource]) -> [BackupSource] {
        var seen = Set<String>()
        return sources.filter { source($0.key) == nil && seen.insert($0.key).inserted }
    }

    /// Adds a backup's repositories, then reinstalls its missing sources from each repository's current index
    /// (packages aren't in backups). Failures are collected per source; nothing here throws.
    func restore(repositories newRepositories: [String], sources: [BackupSource],
                 progress: (_ done: Int, _ total: Int) -> Void = { _, _ in }) async -> RestoreResult {
        var addedRepository = false
        // A source's own repository is needed to find its package even if the backup's list lacks it.
        for url in newRepositories + sources.map(\.repository) where !repositories.contains(url) && SourceRestorePlan.isRepositoryURL(url) {
            repositories.append(url)
            addedRepository = true
        }
        if addedRepository { persist() }

        let missing = missingSources(sources)
        var result = RestoreResult()
        guard !missing.isEmpty else { return result }
        // Installs need the catalog entry (package URL); on a fresh install the catalog hasn't been loaded yet.
        if addedRepository || missing.contains(where: { available(for: $0) == nil }) { await refreshCatalog() }

        let previousSelection = selectedSourceKey
        for (index, backup) in missing.enumerated() {
            progress(index, missing.count)
            guard let entry = available(for: backup) else {
                result.failed.append(backup.name)
                continue
            }
            do {
                try await install(entry)
                // install() returns without installing when the same source is already being installed elsewhere.
                if source(entry.key) != nil { result.installed.append(backup.name) } else { result.failed.append(backup.name) }
            } catch {
                result.failed.append(backup.name)
            }
        }
        progress(missing.count, missing.count)
        // install() selects each source it installs; keep the user's choice when there was one.
        if let previousSelection, let previous = source(previousSelection) { select(previous) }
        return result
    }

    private func available(for backup: BackupSource) -> AvailableSource? {
        catalog.first(where: { $0.key == backup.key })
            ?? catalog.first(where: { $0.repository == backup.repository && $0.sourceID == backup.sourceID })
    }

    func remove(_ source: InstalledSource) {
        try? FileManager.default.removeItem(at: directory(for: source))
        installed.removeAll { $0.key == source.key }
        metadataCache[source.key] = nil
        listingsBySource[source.key] = nil
        capabilitiesBySource[source.key] = nil
        homeCache[source.key] = nil
        if selectedSourceKey == source.key { selectedSourceKey = installed.first?.key }
        persist()
    }

    // MARK: Source operations

    /// Runs one engine operation for a source, logging what was asked, how long it took and how it ended.
    private func perform<T: Decodable>(_ source: InstalledSource, _ operation: String, _ fields: [String: Any] = [:],
                                       as type: T.Type, detail: String = "") async throws -> EngineReply<T> {
        var request = fields
        request["op"] = "run"
        request["operation"] = operation
        request["directory"] = directory(for: source).path
        let started = Date()
        let label = detail.isEmpty ? operation : "\(operation) \(detail)"
        do {
            let reply = try await SourceEngine.shared.runDetailed(request, as: type)
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            SourceLog.logger.debug("\(source.sourceID, privacy: .public) \(label, privacy: .public) ok in \(ms)ms")
            if let challenge = reply.challenge {
                SourceLog.logger.notice("\(source.sourceID, privacy: .public) \(label, privacy: .public) hit a bot check at \(challenge.absoluteString, privacy: .public)")
            }
            return reply
        } catch is CancellationError {
            SourceLog.logger.debug("\(source.sourceID, privacy: .public) \(label, privacy: .public) cancelled")
            throw CancellationError()
        } catch {
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            SourceLog.logger.error("\(source.sourceID, privacy: .public) \(label, privacy: .public) failed after \(ms)ms: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    func metadata(for source: InstalledSource) async throws -> SourceMetadata {
        if let cached = metadataCache[source.key] { return cached }
        let load: Task<SourceMetadata, Error>
        if let running = metadataLoads[source.key] {
            load = running
        } else {
            load = Task { try await self.perform(source, "metadata", as: SourceMetadata.self).value }
            metadataLoads[source.key] = load
        }
        let metadata: SourceMetadata
        do {
            metadata = try await load.value
        } catch {
            if metadataLoads[source.key] == load { metadataLoads[source.key] = nil }
            throw error
        }
        if metadataLoads[source.key] == load { metadataLoads[source.key] = nil }
        metadataCache[source.key] = metadata
        listingsBySource[source.key] = metadata.listings ?? []
        capabilitiesBySource[source.key] = metadata.capabilities ?? SourceCapabilities()
        return metadata
    }

    /// The source's listings: static ones from source.json followed by dynamic ones, exactly as the engine reports them.
    func listings(for source: InstalledSource) async throws -> [SourceListing] {
        try await metadata(for: source).listings ?? []
    }

    /// Loads one page for a browse plan. An empty result caused by a bot check is reported as a challenge.
    func browse(_ source: InstalledSource, plan: BrowsePlan, page: Int) async throws -> MangaPageResult {
        let reply: EngineReply<MangaPageResult>
        switch plan {
        case .home:
            // Home pages are loaded with home(_:); paging falls back to the source's own default listing.
            reply = try await perform(source, "list", ["page": page], as: MangaPageResult.self, detail: "default page=\(page)")
        case .listing(let listing):
            reply = try await perform(source, "list", ["listing": SourceEngine.jsonObject(listing), "page": page],
                                      as: MangaPageResult.self, detail: "listing=\(listing.id) page=\(page)")
        case .search(let query):
            reply = try await perform(source, "search", ["query": query, "page": page, "filters": [Any]()],
                                      as: MangaPageResult.self, detail: "query=\(query.isEmpty ? "<browse>" : query) page=\(page)")
        }
        if reply.value.entries.isEmpty, let challenge = reply.challenge { throw SourceError.challenge(challenge) }
        return reply.value
    }

    /// The source's home page, cached per source until refreshed. A page left empty by a bot check is a challenge.
    func home(_ source: InstalledSource, refresh: Bool = false) async throws -> HomeLayout {
        if !refresh, let cached = homeCache[source.key] { return cached }
        let reply = try await perform(source, "home", as: HomeLayout.self)
        if reply.value.isEmpty, let challenge = reply.challenge { throw SourceError.challenge(challenge) }
        homeCache[source.key] = reply.value
        return reply.value
    }

    /// One page of a "See all" listing or a home filter shortcut.
    func results(_ source: InstalledSource, for kind: SourceResultsRoute.Kind, page: Int) async throws -> MangaPageResult {
        switch kind {
        case .listing(let listing):
            return try await browse(source, plan: .listing(listing), page: page)
        case .filters(let values):
            let filters = SourceEngine.jsonObject(values)
            let reply = try await perform(source, "search", ["query": "", "page": page, "filters": filters],
                                          as: MangaPageResult.self, detail: "filters page=\(page)")
            if reply.value.entries.isEmpty, let challenge = reply.challenge { throw SourceError.challenge(challenge) }
            return reply.value
        case .search(let query):
            return try await search(source, query: query, page: page)
        }
    }

    /// Lists a source. Passing no listing lets the engine choose the source's own default (first listing, else browse).
    func list(_ source: InstalledSource, listing: SourceListing?, page: Int) async throws -> MangaPageResult {
        if let listing { return try await browse(source, plan: .listing(listing), page: page) }
        return try await perform(source, "list", ["page": page], as: MangaPageResult.self, detail: "default page=\(page)").value
    }

    func search(_ source: InstalledSource, query: String, page: Int) async throws -> MangaPageResult {
        try await browse(source, plan: .search(query), page: page)
    }

    /// A search narrowed by filter values (e.g. tags from `SourceTags.values`). No filters is a plain search.
    func search(_ source: InstalledSource, query: String, filters: [JSONValue], page: Int) async throws -> MangaPageResult {
        guard !filters.isEmpty else { return try await search(source, query: query, page: page) }
        let reply = try await perform(source, "search", ["query": query, "page": page, "filters": SourceEngine.jsonObject(filters)],
                                      as: MangaPageResult.self, detail: "query=\(query.isEmpty ? "<tags>" : query) tags page=\(page)")
        if reply.value.entries.isEmpty, let challenge = reply.challenge { throw SourceError.challenge(challenge) }
        return reply.value
    }

    /// The source's genre filters, for searching by tag. Empty when it has none or its metadata can't be loaded.
    func tagFilters(for source: InstalledSource) async -> [TagFilter] {
        guard let metadata = try? await metadata(for: source) else { return [] }
        return SourceTags.filters(from: metadata.filters ?? [])
    }

    func cachedDetails(_ source: String, _ manga: SourceManga) -> SourceManga? {
        detailsCache[source + "|" + manga.key]
    }

    func details(_ source: InstalledSource, manga: SourceManga, refresh: Bool = false) async throws -> SourceManga {
        let cacheKey = source.key + "|" + manga.key
        if !refresh, let cached = detailsCache[cacheKey] { return cached }
        let reply = try await perform(source, "details", ["manga": SourceEngine.jsonObject(manga.withoutChapters)],
                                      as: SourceManga.self, detail: manga.key)
        var result = reply.value
        if result.title.isEmpty { result.title = manga.title }
        if result.cover == nil { result.cover = manga.cover }
        if (result.chapters ?? []).isEmpty, let challenge = reply.challenge { throw SourceError.challenge(challenge) }
        detailsCache[cacheKey] = result
        return result
    }

    func pages(_ source: InstalledSource, manga: SourceManga, chapter: SourceChapter) async throws -> [SourcePage] {
        let reply = try await perform(source, "pages", [
            "manga": SourceEngine.jsonObject(manga.withoutChapters),
            "chapter": SourceEngine.jsonObject(chapter),
        ], as: [SourcePage].self, detail: chapter.key)
        if reply.value.isEmpty, let challenge = reply.challenge { throw SourceError.challenge(challenge) }
        return reply.value
    }

    /// Image bytes for a page or cover, loaded the way the Aidoku app does: the source builds the request
    /// (`get_image_request`, or a plain GET), Poyomi adds a user agent and stored cookies and fetches it concurrently.
    /// Images the source must process (or that only exist inside the engine) go through the engine pipeline instead.
    /// `cache: false` still reuses a cached copy but doesn't write one: downloads keep their own copy of each page.
    func imageData(_ source: InstalledSource, page: SourcePage, kind: String = "page", cache: Bool = true) async throws -> Data {
        let cacheKey = [source.key, page.url ?? "", page.zip ?? "", page.path ?? "", page.imageId.map { String($0) } ?? "",
                        (page.context ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "&"), kind]
            .joined(separator: "|")
        // Disk work and decoding stay off the main thread, which this manager runs on.
        if let cached = await Task.detached(priority: .userInitiated, operation: { SourceImageCache.data(for: cacheKey) }).value {
            return cached
        }

        let capabilities = (try? await metadata(for: source))?.capabilities ?? SourceCapabilities()
        let processes = kind == "page" ? capabilities.processesPages : capabilities.processesCovers
        let data: Data
        if let url = page.url, page.imageId == nil, page.zip == nil, !processes {
            var fields: [String: Any] = ["url": url]
            if let context = page.context { fields["context"] = context }
            let spec = try await perform(source, "imageRequest", fields, as: ImageRequestSpec.self, detail: kind).value
            data = try await fetchImage(spec, source: source)
        } else {
            var fields: [String: Any] = ["kind": kind]
            if let url = page.url { fields["url"] = url }
            if let context = page.context { fields["context"] = context }
            if let imageID = page.imageId { fields["imageId"] = imageID }
            if let zip = page.zip { fields["zip"] = zip }
            if let path = page.path { fields["path"] = path }
            let reply = try await perform(source, "image", fields, as: EngineImage.self, detail: kind)
            let encoded = reply.value.data
            var decodedData: Data?
            if reply.value.mime.hasPrefix("image/") {
                decodedData = await Task.detached(priority: .userInitiated, operation: { Data(base64Encoded: encoded) }).value
            }
            guard let decoded = decodedData else {
                if let challenge = reply.challenge { throw SourceError.challenge(challenge) }
                throw SourceError.engine("The site returned something other than an image.")
            }
            data = decoded
        }
        if cache {
            let bytes = data
            Task.detached(priority: .utility) { SourceImageCache.store(bytes, for: cacheKey) }
        }
        return data
    }

    private func fetchImage(_ spec: ImageRequestSpec, source: InstalledSource) async throws -> Data {
        guard var request = ImageRequestBuilder.request(for: spec) else {
            throw SourceError.engine("The source gave an invalid image address: \(spec.url)")
        }
        ImageRequestBuilder.applyDefaults(&request, userAgent: SourceHost.userAgent,
                                          storedCookies: request.url.flatMap { HTTPCookieStorage.shared.cookies(for: $0) } ?? [])
        let (data, response) = try await SourceEngine.shared.host.session.data(for: request)
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        if (200..<300).contains(status), await Task.detached(priority: .userInitiated, operation: { Self.isImage(data) }).value {
            return data
        }
        let finalURL = http?.url ?? request.url
        if ChallengeDetector.isChallenge(status: status, headers: http?.allHeaderFields ?? [:], body: data), let finalURL {
            SourceLog.logger.notice("\(source.sourceID, privacy: .public) image hit a bot check at \(finalURL.absoluteString, privacy: .public)")
            throw SourceError.challenge(finalURL)
        }
        SourceLog.logger.error("\(source.sourceID, privacy: .public) image \(spec.url, privacy: .public) returned HTTP \(status) (\(data.count) bytes, not an image)")
        throw SourceError.engine("The image couldn't be loaded (HTTP \(status)).")
    }

    /// Whether the bytes are an image, read from the header without decoding it.
    nonisolated static func isImage(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        return CGImageSourceGetCount(source) > 0 && CGImageSourceGetType(source) != nil
    }

    /// Cover art for a series on an installed source, cached on disk.
    func coverData(_ sourceKey: String, url: String) async -> Data? {
        guard let source = self.source(sourceKey), !url.isEmpty else { return nil }
        return try? await imageData(source, page: SourcePage(url: url), kind: "cover")
    }
}

/// Builds URLRequests for source images, mirroring the Aidoku app: keep the source's headers, add a user agent
/// when missing, and merge stored cookies (e.g. Cloudflare clearance) without overriding cookies the source set.
enum ImageRequestBuilder {
    static func request(for spec: ImageRequestSpec) -> URLRequest? {
        guard let url = URL(string: spec.url), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = spec.method ?? "GET"
        for (key, value) in spec.headers ?? [:] { request.setValue(value, forHTTPHeaderField: key) }
        if let body = spec.body { request.httpBody = Data(base64Encoded: body) }
        return request
    }

    static func applyDefaults(_ request: inout URLRequest, userAgent: String, storedCookies: [HTTPCookie]) {
        if request.value(forHTTPHeaderField: "User-Agent") == nil {
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        }
        request.httpShouldHandleCookies = false
        let existing = request.value(forHTTPHeaderField: "Cookie") ?? ""
        let existingNames = Set(existing.split(separator: ";").compactMap { $0.split(separator: "=").first?.trimmingCharacters(in: .whitespaces) })
        let extra = storedCookies.filter { !existingNames.contains($0.name) }.map { "\($0.name)=\($0.value)" }
        let merged = ([existing.trimmingCharacters(in: .whitespaces)].filter { !$0.isEmpty } + extra).joined(separator: "; ")
        if !merged.isEmpty { request.setValue(merged, forHTTPHeaderField: "Cookie") }
    }
}

/// Recognises bot-protection interstitials (same rules as the engine's `is_challenge`).
enum ChallengeDetector {
    static func isChallenge(status: Int, headers: [AnyHashable: Any], body: Data) -> Bool {
        func header(_ name: String) -> String {
            for (key, value) in headers where "\(key)".lowercased() == name { return "\(value)".lowercased() }
            return ""
        }
        if header("cf-mitigated") == "challenge" { return true }
        guard [403, 429, 503].contains(status) else { return false }
        let head = String(decoding: body.prefix(32 * 1024), as: UTF8.self).lowercased()
        if head.contains("captcha") { return true }
        guard header("content-type").contains("html") else { return false }
        let server = header("server")
        if server.contains("cloudflare") || server.contains("ddos-guard") { return true }
        return ["just a moment", "challenge-platform", "cf-browser-verification", "/cdn-cgi/challenge",
                "attention required! | cloudflare", "ddos-guard", "security check"].contains { head.contains($0) }
    }
}

/// Accepts any JSON result when only success matters.
struct AnyDecodable: Decodable {
    init(from decoder: Decoder) throws {}
}

// MARK: - Image cache

enum SourceImageCache {
    static let directory: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("SourceImages", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private static let memory: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 120 * 1024 * 1024
        return cache
    }()

    static func fileURL(for key: String) -> URL { directory.appendingPathComponent(SourceHash.hex(key)) }

    static func data(for key: String) -> Data? {
        let url = fileURL(for: key)
        guard let data = try? Data(contentsOf: url) else { return nil }
        // Marks the file as recently used for `trim`, which can't rely on access dates (often not updated).
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return data
    }

    static func store(_ data: Data, for key: String) {
        try? data.write(to: fileURL(for: key), options: .atomic)
    }

    static func cachedImage(_ key: String) -> UIImage? { memory.object(forKey: key as NSString) }

    static func remember(_ image: UIImage, _ key: String) {
        let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        memory.setObject(image, forKey: key as NSString, cost: cost)
    }

    static func clear() {
        memory.removeAllObjects()
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    static var diskUsage: Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    // MARK: Size limit

    /// A cached image file as seen by `trim`: its name in the cache folder, size and when it was last used.
    struct CachedFile: Equatable {
        var name: String
        var size: Int64
        var lastUsed: Date
    }

    /// Files to delete so the cache fits `limit`: nothing while the total is within it, otherwise the least recently
    /// used first (larger first on equal dates, then by name, so the choice is stable) until the rest is at most 80%
    /// of the limit. A nil limit keeps everything.
    static func filesToEvict(_ files: [CachedFile], limit: Int64?) -> [CachedFile] {
        guard let limit, limit > 0 else { return [] }
        var remaining = files.reduce(Int64(0)) { $0 + max(0, $1.size) }
        guard remaining > limit else { return [] }
        // Down to 80% of the limit, so the cache isn't trimmed again after every few images.
        let target = limit - limit / 5
        let ordered = files.sorted { lhs, rhs in
            if lhs.lastUsed != rhs.lastUsed { return lhs.lastUsed < rhs.lastUsed }
            if lhs.size != rhs.size { return lhs.size > rhs.size }
            return lhs.name < rhs.name
        }
        var evicted: [CachedFile] = []
        for file in ordered {
            guard remaining > target else { break }
            evicted.append(file)
            remaining -= max(0, file.size)
        }
        return evicted
    }

    /// Trims run one at a time, off the main thread.
    private static let trimQueue = DispatchQueue(label: "Poyomi.SourceImageCache.trim", qos: .utility)

    /// Removes the least recently used images while the cache is over `limit`. Blocking file I/O: never call it
    /// on the main thread; use `scheduleTrim` or `trimToLimit`. Only touches this cache's folder, never downloads.
    static func trim(limit: Int64?) {
        guard limit != nil else { return }
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentAccessDateKey, .contentModificationDateKey, .isRegularFileKey]
        let fm = FileManager.default
        let urls = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])) ?? []
        let files: [CachedFile] = urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { return nil }
            // Hits bump the modification date, so the later of the two is the last use even where access dates lag.
            let lastUsed = max(values.contentAccessDate ?? Date.distantPast, values.contentModificationDate ?? Date.distantPast)
            return CachedFile(name: url.lastPathComponent, size: Int64(values.fileSize ?? 0), lastUsed: lastUsed)
        }
        for file in filesToEvict(files, limit: limit) {
            try? fm.removeItem(at: directory.appendingPathComponent(file.name))
        }
    }

    /// Trims to the limit chosen in Settings, in the background, after `delay` seconds.
    static func scheduleTrim(after delay: TimeInterval = 0) {
        trimQueue.asyncAfter(deadline: .now() + delay) {
            SourceImageCache.trim(limit: AppSettings.imageCacheLimit.bytes)
        }
    }

    /// Trims to the limit chosen in Settings and waits for it, e.g. before measuring the cache again.
    static func trimToLimit() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            trimQueue.async {
                SourceImageCache.trim(limit: AppSettings.imageCacheLimit.bytes)
                continuation.resume()
            }
        }
    }

    /// Decodes an image at display size so tall webtoon strips don't exhaust memory.
    static func downsample(_ data: Data, maxWidth: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return UIImage(data: data)
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? Double(maxWidth)
        let height = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? Double(maxWidth)
        let scale = min(1, Double(maxWidth) / max(width, 1))
        let maxPixel = max(width, height) * scale
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return UIImage(data: data) }
        return UIImage(cgImage: image)
    }
}
