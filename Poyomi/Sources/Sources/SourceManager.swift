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

    @ObservationIgnored private var metadataCache: [String: SourceMetadata] = [:]
    @ObservationIgnored private var detailsCache: [String: SourceManga] = [:]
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
        installed.removeAll { $0.key == record.key }
        installed.append(record)
        installed.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        selectedSourceKey = record.key
        persist()
    }

    func remove(_ source: InstalledSource) {
        try? FileManager.default.removeItem(at: directory(for: source))
        installed.removeAll { $0.key == source.key }
        metadataCache[source.key] = nil
        if selectedSourceKey == source.key { selectedSourceKey = installed.first?.key }
        persist()
    }

    // MARK: Source operations

    private func runRequest(_ source: InstalledSource, _ fields: [String: Any]) -> [String: Any] {
        var request = fields
        request["op"] = "run"
        request["directory"] = directory(for: source).path
        return request
    }

    func metadata(for source: InstalledSource) async throws -> SourceMetadata {
        if let cached = metadataCache[source.key] { return cached }
        let metadata = try await SourceEngine.shared.run(runRequest(source, ["operation": "metadata"]), as: SourceMetadata.self)
        metadataCache[source.key] = metadata
        return metadata
    }

    func list(_ source: InstalledSource, listing: SourceListing?, page: Int) async throws -> MangaPageResult {
        var fields: [String: Any] = ["operation": "list", "page": page]
        if let listing { fields["listing"] = SourceEngine.jsonObject(listing) }
        return try await SourceEngine.shared.run(runRequest(source, fields), as: MangaPageResult.self)
    }

    func search(_ source: InstalledSource, query: String, page: Int) async throws -> MangaPageResult {
        try await SourceEngine.shared.run(runRequest(source, ["operation": "search", "query": query, "page": page, "filters": [Any]()]),
                                          as: MangaPageResult.self)
    }

    func cachedDetails(_ source: String, _ manga: SourceManga) -> SourceManga? {
        detailsCache[source + "|" + manga.key]
    }

    func details(_ source: InstalledSource, manga: SourceManga, refresh: Bool = false) async throws -> SourceManga {
        let cacheKey = source.key + "|" + manga.key
        if !refresh, let cached = detailsCache[cacheKey] { return cached }
        var result = try await SourceEngine.shared.run(
            runRequest(source, ["operation": "details", "manga": SourceEngine.jsonObject(manga.withoutChapters)]), as: SourceManga.self)
        if result.title.isEmpty { result.title = manga.title }
        if result.cover == nil { result.cover = manga.cover }
        detailsCache[cacheKey] = result
        return result
    }

    func pages(_ source: InstalledSource, manga: SourceManga, chapter: SourceChapter) async throws -> [SourcePage] {
        try await SourceEngine.shared.run(runRequest(source, [
            "operation": "pages",
            "manga": SourceEngine.jsonObject(manga.withoutChapters),
            "chapter": SourceEngine.jsonObject(chapter),
        ]), as: [SourcePage].self)
    }

    /// Image bytes for a page or cover, using the source's own request headers and image processors.
    func imageData(_ source: InstalledSource, page: SourcePage, kind: String = "page") async throws -> Data {
        let cacheKey = [source.key, page.url ?? "", page.zip ?? "", page.path ?? "", page.imageId.map { String($0) } ?? "",
                        (page.context ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "&"), kind]
            .joined(separator: "|")
        if let cached = SourceImageCache.data(for: cacheKey) { return cached }
        var fields: [String: Any] = ["operation": "image", "kind": kind]
        if let url = page.url { fields["url"] = url }
        if let context = page.context { fields["context"] = context }
        if let imageID = page.imageId { fields["imageId"] = imageID }
        if let zip = page.zip { fields["zip"] = zip }
        if let path = page.path { fields["path"] = path }
        let image = try await SourceEngine.shared.run(runRequest(source, fields), as: EngineImage.self)
        guard image.mime.hasPrefix("image/"), let data = Data(base64Encoded: image.data) else {
            throw SourceError.engine("The site returned something other than an image. Open the website to pass its check, then retry.")
        }
        SourceImageCache.store(data, for: cacheKey)
        return data
    }

    /// Cover art: tries a plain request first (fast, parallel), then falls back to the source's image pipeline.
    func coverData(_ sourceKey: String, url: String) async -> Data? {
        let cacheKey = "cover|" + url
        if let cached = SourceImageCache.data(for: cacheKey) { return cached }
        let source = self.source(sourceKey)
        if let requestURL = URL(string: url) {
            var request = URLRequest(url: requestURL, timeoutInterval: 20)
            request.setValue(SourceHost.userAgent, forHTTPHeaderField: "User-Agent")
            if let base = source?.baseURL { request.setValue(base.hasSuffix("/") ? base : base + "/", forHTTPHeaderField: "Referer") }
            if let result = try? await SourceEngine.shared.host.session.data(for: request),
               (result.1 as? HTTPURLResponse)?.statusCode == 200, UIImage(data: result.0) != nil {
                SourceImageCache.store(result.0, for: cacheKey)
                return result.0
            }
        }
        guard let source, !Task.isCancelled,
              let data = try? await imageData(source, page: SourcePage(url: url), kind: "cover") else { return nil }
        SourceImageCache.store(data, for: cacheKey)
        return data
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

    static func data(for key: String) -> Data? { try? Data(contentsOf: fileURL(for: key)) }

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
