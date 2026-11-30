import Foundation
import Network
import Observation
import UIKit

// MARK: - Model

/// One chapter of one series on one source.
struct ChapterID: Hashable {
    var sourceKey: String
    var mangaKey: String
    var chapterKey: String
}

enum DownloadState: Equatable {
    case queued
    case downloading(Double)
    case downloaded
    case failed(String)

    /// Waiting in the queue or in flight.
    var isActive: Bool {
        switch self {
        case .queued, .downloading: true
        case .downloaded, .failed: false
        }
    }
}

/// A page of a downloaded chapter: an image file in the chapter folder, or inline text.
struct DownloadedPage: Codable, Hashable {
    var index: Int
    var file: String?
    var text: String?
}

/// `manifest.json` of a downloaded chapter.
struct DownloadedChapter: Codable, Hashable {
    var sourceKey: String
    var mangaKey: String
    var mangaTitle: String
    var chapter: SourceChapter
    var pages: [DownloadedPage]
    var bytes: Int64
    var date: Date

    var id: ChapterID { ChapterID(sourceKey: sourceKey, mangaKey: mangaKey, chapterKey: chapter.key) }

    /// Newest chapter first, the order sources list chapters in, so `readingOrder` works on the result.
    static func newestFirst(_ chapters: [SourceChapter]) -> [SourceChapter] {
        chapters.sorted { lhs, rhs in
            switch (lhs.chapterNumber, rhs.chapterNumber) {
            case let (l?, r?) where l != r: return l > r
            case (.some, nil): return true
            case (nil, .some): return false
            default: return (lhs.dateUploaded ?? 0) > (rhs.dateUploaded ?? 0)
            }
        }
    }
}

/// A downloaded chapter ready for the reader.
struct LocalChapter {
    let manifest: DownloadedChapter
    let directory: URL

    /// The image file for a page; nil for text pages and pages that aren't in the manifest.
    func fileURL(forPage index: Int) -> URL? {
        guard let file = manifest.pages.first(where: { $0.index == index })?.file else { return nil }
        return directory.appendingPathComponent(file)
    }
}

/// Downloads grouped by series, for the storage screen.
struct DownloadSeriesSummary: Identifiable, Hashable {
    var sourceKey: String
    var mangaKey: String
    var title: String
    var chapterCount: Int
    var bytes: Int64

    var id: String { sourceKey + "|" + mangaKey }
}

enum DownloadPaths {
    static let manifestName = "manifest.json"
    /// Prefix of a downloads folder renamed aside by "delete all" while it's removed.
    static let deletingPrefix = "Downloads-deleting-"

    static func pageFileName(_ index: Int) -> String { String(format: "%03d.img", index) }

    static func seriesDirectory(root: URL, sourceKey: String, mangaKey: String) -> URL {
        root.appendingPathComponent(SourceHash.hex(sourceKey), isDirectory: true)
            .appendingPathComponent(SourceHash.hex(mangaKey), isDirectory: true)
    }

    static func directory(root: URL, id: ChapterID) -> URL {
        seriesDirectory(root: root, sourceKey: id.sourceKey, mangaKey: id.mangaKey)
            .appendingPathComponent(SourceHash.hex(id.chapterKey), isDirectory: true)
    }
}

enum DownloadPlan {
    /// Unread, unlocked chapters to download, in reading order. Starts at `currentKey` (the chapter being read)
    /// when given, skips keys already downloaded or queued, and stops after `limit` chapters.
    static func chapters(toDownload chapters: [SourceChapter], read: Set<String>, skipping: Set<String>,
                         from currentKey: String?, limit: Int?) -> [SourceChapter] {
        let start = currentKey.flatMap { key in chapters.firstIndex { $0.key == key } } ?? 0
        let picked = Array(chapters[start...].filter { chapter in
            !read.contains(chapter.key) && chapter.locked != true && !skipping.contains(chapter.key)
        })
        if let limit { return Array(picked.prefix(max(0, limit))) }
        return picked
    }
}

extension Format {
    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }
}

// MARK: - Store

/// Offline chapter downloads: a queue that saves page bytes under Application Support, and an index of what's on disk.
@MainActor
@Observable
final class DownloadStore {
    private(set) var states: [ChapterID: DownloadState] = [:]
    private(set) var manifests: [ChapterID: DownloadedChapter] = [:]
    /// No network: the queue waits and resumes when the connection is back.
    private(set) var isOffline = false

    let root: URL
    @ObservationIgnored private let sources: SourceManager
    @ObservationIgnored private var queue: [Job] = []
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var activeID: ChapterID?
    @ObservationIgnored private var activeTask: Task<Outcome, Never>?
    /// Set when the active chapter is interrupted by the app (offline, background time over) rather than the user.
    @ObservationIgnored private var requeueActive = false
    /// The app ran out of background time; wait until it's active again.
    @ObservationIgnored private var suspended = false
    @ObservationIgnored private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private var activeObserver: NSObjectProtocol?

    private static let concurrentPages = 3

    private struct Job {
        var id: ChapterID
        var chapter: SourceChapter
        var source: InstalledSource
        var manga: SourceManga
    }

    private enum Outcome {
        case finished(DownloadedChapter)
        case failed(String)
        case cancelled
    }

    init(sources: SourceManager) {
        self.sources = sources
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        root = base.appendingPathComponent("Downloads", isDirectory: true)
        Self.prepare(root)
        // Leftovers from an interrupted download (removed now, before new downloads use the folder) or delete.
        try? FileManager.default.removeItem(at: root.appendingPathComponent(".partial", isDirectory: true))
        let trash = root.appendingPathComponent(".trash", isDirectory: true)
        Task.detached(priority: .background) {
            let fm = FileManager.default
            try? fm.removeItem(at: trash)
            let siblings = (try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)) ?? []
            for url in siblings where url.lastPathComponent.hasPrefix(DownloadPaths.deletingPrefix) { try? fm.removeItem(at: url) }
        }
        manifests = Self.scan(root)
        for id in manifests.keys { states[id] = .downloaded }

        // Path updates and the notification are delivered on the main queue.
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let offline = path.status != .satisfied
            MainActor.assumeIsolated { self.setOffline(offline) }
        }
        monitor.start(queue: .main)
        activeObserver = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated { self.resume() }
        }
    }

    /// Creates the downloads folder and keeps it out of iCloud backups (it can be re-downloaded).
    private static func prepare(_ root: URL) {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var url = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    /// Reads every `<source>/<series>/<chapter>/manifest.json`. Only manifests are opened, not page files.
    private static func scan(_ root: URL) -> [ChapterID: DownloadedChapter] {
        let fm = FileManager.default
        func folders(_ url: URL) -> [URL] {
            (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        }
        let decoder = JSONDecoder.poyomi
        var result: [ChapterID: DownloadedChapter] = [:]
        for source in folders(root) {
            for series in folders(source) {
                for chapter in folders(series) {
                    let url = chapter.appendingPathComponent(DownloadPaths.manifestName)
                    guard let data = try? Data(contentsOf: url),
                          let manifest = try? decoder.decode(DownloadedChapter.self, from: data) else { continue }
                    result[manifest.id] = manifest
                }
            }
        }
        return result
    }

    // MARK: Queries

    func state(sourceKey: String, mangaKey: String, chapterKey: String) -> DownloadState? {
        states[ChapterID(sourceKey: sourceKey, mangaKey: mangaKey, chapterKey: chapterKey)]
    }

    /// The downloaded copy of a chapter, if there is one.
    func localChapter(sourceKey: String, mangaKey: String, chapterKey: String) -> LocalChapter? {
        let id = ChapterID(sourceKey: sourceKey, mangaKey: mangaKey, chapterKey: chapterKey)
        guard let manifest = manifests[id] else { return nil }
        return LocalChapter(manifest: manifest, directory: DownloadPaths.directory(root: root, id: id))
    }

    /// Keys of a series' downloaded chapters.
    func downloadedKeys(sourceKey: String, mangaKey: String) -> Set<String> {
        Set(manifests.keys.filter { $0.sourceKey == sourceKey && $0.mangaKey == mangaKey }.map(\.chapterKey))
    }

    /// A series' downloaded chapters, newest first (the order sources use).
    func downloadedChapters(sourceKey: String, mangaKey: String) -> [SourceChapter] {
        DownloadedChapter.newestFirst(manifests.values.filter { $0.sourceKey == sourceKey && $0.mangaKey == mangaKey }.map(\.chapter))
    }

    var totalBytes: Int64 { manifests.values.reduce(0) { $0 + $1.bytes } }

    /// Chapters waiting or downloading.
    var pendingCount: Int { states.values.filter(\.isActive).count }

    var seriesSummaries: [DownloadSeriesSummary] {
        var byID: [String: DownloadSeriesSummary] = [:]
        for manifest in manifests.values {
            let key = manifest.sourceKey + "|" + manifest.mangaKey
            var summary = byID[key] ?? DownloadSeriesSummary(sourceKey: manifest.sourceKey, mangaKey: manifest.mangaKey,
                                                             title: manifest.mangaTitle, chapterCount: 0, bytes: 0)
            summary.chapterCount += 1
            summary.bytes += manifest.bytes
            byID[key] = summary
        }
        return byID.values.sorted { $0.bytes == $1.bytes ? $0.title < $1.title : $0.bytes > $1.bytes }
    }

    // MARK: Queue

    /// Queues chapters (in the given order). Locked chapters and ones already downloaded or queued are skipped;
    /// failed ones are retried.
    func enqueue(_ chapters: [SourceChapter], source: InstalledSource, manga: SourceManga) {
        let base = manga.withoutChapters
        for chapter in chapters where chapter.locked != true {
            let id = ChapterID(sourceKey: source.key, mangaKey: manga.key, chapterKey: chapter.key)
            if let state = states[id], !Self.isFailed(state) { continue }
            states[id] = .queued
            queue.append(Job(id: id, chapter: chapter, source: source, manga: base))
        }
        startIfNeeded()
    }

    private static func isFailed(_ state: DownloadState) -> Bool {
        if case .failed = state { return true }
        return false
    }

    func cancel(sourceKey: String, mangaKey: String, chapterKey: String) {
        cancel(ChapterID(sourceKey: sourceKey, mangaKey: mangaKey, chapterKey: chapterKey))
    }

    private func cancel(_ id: ChapterID) {
        queue.removeAll { $0.id == id }
        if activeID == id {
            requeueActive = false
            activeTask?.cancel()
        }
        if states[id]?.isActive == true || manifests[id] == nil { states[id] = nil }
    }

    /// Cancels a download in progress and removes the chapter's files.
    func delete(sourceKey: String, mangaKey: String, chapterKey: String) {
        let id = ChapterID(sourceKey: sourceKey, mangaKey: mangaKey, chapterKey: chapterKey)
        cancel(id)
        states[id] = nil
        guard manifests.removeValue(forKey: id) != nil else { return }
        discard(DownloadPaths.directory(root: root, id: id))
    }

    func deleteChapters(_ chapterKeys: [String], sourceKey: String, mangaKey: String) {
        for key in chapterKeys { delete(sourceKey: sourceKey, mangaKey: mangaKey, chapterKey: key) }
    }

    func deleteSeries(sourceKey: String, mangaKey: String) {
        let ids = Set(states.keys).union(manifests.keys).filter { $0.sourceKey == sourceKey && $0.mangaKey == mangaKey }
        for id in ids {
            cancel(id)
            states[id] = nil
            manifests[id] = nil
        }
        discard(DownloadPaths.seriesDirectory(root: root, sourceKey: sourceKey, mangaKey: mangaKey))
    }

    func deleteAll() {
        queue.removeAll()
        requeueActive = false
        activeTask?.cancel()
        states = [:]
        manifests = [:]
        // Rename first so a new download can't land in a folder that's being removed.
        let fm = FileManager.default
        let trash = root.deletingLastPathComponent().appendingPathComponent(DownloadPaths.deletingPrefix + UUID().uuidString, isDirectory: true)
        if (try? fm.moveItem(at: root, to: trash)) != nil {
            Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: trash) }
        } else {
            try? fm.removeItem(at: root)
        }
        Self.prepare(root)
    }

    /// Moves a folder aside synchronously and removes it in the background.
    private func discard(_ folder: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: folder.path) else { return }
        let trashRoot = root.appendingPathComponent(".trash", isDirectory: true)
        try? fm.createDirectory(at: trashRoot, withIntermediateDirectories: true)
        let trash = trashRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        if (try? fm.moveItem(at: folder, to: trash)) != nil {
            Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: trash) }
        } else {
            try? fm.removeItem(at: folder)
        }
    }

    // MARK: Worker

    private var canRun: Bool { !isOffline && !suspended }

    private func setOffline(_ offline: Bool) {
        guard offline != isOffline else { return }
        isOffline = offline
        if offline {
            interruptActive()
        } else {
            startIfNeeded()
        }
    }

    private func resume() {
        guard suspended else { return }
        suspended = false
        startIfNeeded()
    }

    /// Stops the chapter in flight and puts it back at the front of the queue.
    private func interruptActive() {
        guard let activeTask else { return }
        requeueActive = true
        activeTask.cancel()
    }

    private func startIfNeeded() {
        guard worker == nil, canRun, !queue.isEmpty else { return }
        worker = Task { [weak self] in await self?.drain() }
    }

    /// Downloads queued chapters one at a time until the queue is empty or the store has to wait.
    private func drain() async {
        while canRun, !queue.isEmpty {
            let job = queue.removeFirst()
            await run(job)
        }
        worker = nil
    }

    private func run(_ job: Job) async {
        activeID = job.id
        requeueActive = false
        states[job.id] = .downloading(0)
        beginBackgroundTask()
        let task = Task { await self.download(job) }
        activeTask = task
        let outcome = await task.value
        activeTask = nil
        activeID = nil
        endBackgroundTask()

        switch outcome {
        case .finished(let manifest):
            if states[job.id] == nil {
                // Cancelled by the user just as it finished.
                discard(DownloadPaths.directory(root: root, id: job.id))
            } else {
                manifests[job.id] = manifest
                states[job.id] = .downloaded
            }
        case .failed(let message):
            if canRun && !requeueActive {
                states[job.id] = .failed(message)
            } else {
                requeue(job)
            }
        case .cancelled:
            if requeueActive {
                requeue(job)
            } else if states[job.id]?.isActive == true {
                states[job.id] = nil
            }
        }
        requeueActive = false
    }

    private func requeue(_ job: Job) {
        queue.insert(job, at: 0)
        states[job.id] = .queued
    }

    private func beginBackgroundTask() {
        endBackgroundTask()
        // Lets a chapter finish when the user switches apps; sources need the engine, so there's no true background session.
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Chapter download") { [weak self] in
            guard let self else { return }
            MainActor.assumeIsolated { self.backgroundTimeExpired() }
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    private func backgroundTimeExpired() {
        suspended = true
        interruptActive()
        endBackgroundTask()
    }

    /// Fetches one chapter into a temporary folder and moves it into place only once every page is saved.
    private func download(_ job: Job) async -> Outcome {
        let fm = FileManager.default
        let temp = root.appendingPathComponent(".partial", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            let pages = try await sources.pages(job.source, manga: job.manga, chapter: job.chapter)
            try Task.checkCancellation()
            guard !pages.isEmpty else { return .failed("This chapter has no pages.") }
            try fm.createDirectory(at: temp, withIntermediateDirectories: true)

            var entries = pages.indices.map { DownloadedPage(index: $0, file: nil, text: pages[$0].text) }
            let imageIndices = pages.indices.filter { pages[$0].text == nil }
            let total = max(1, imageIndices.count)
            let source = job.source
            var bytes: Int64 = 0
            var done = 0
            try await withThrowingTaskGroup(of: (Int, Int64).self) { group in
                var remaining = imageIndices.makeIterator()
                for _ in 0..<Self.concurrentPages {
                    guard let index = remaining.next() else { break }
                    let page = pages[index]
                    group.addTask { try await self.savePage(page, index: index, source: source, to: temp) }
                }
                while let result = try await group.next() {
                    let (index, size) = result
                    entries[index].file = DownloadPaths.pageFileName(index)
                    bytes += size
                    done += 1
                    // A cancelled chapter must not reappear as in progress.
                    if !Task.isCancelled { states[job.id] = .downloading(Double(done) / Double(total)) }
                    if let next = remaining.next() {
                        let page = pages[next]
                        group.addTask { try await self.savePage(page, index: next, source: source, to: temp) }
                    }
                }
            }
            try Task.checkCancellation()

            let manifest = DownloadedChapter(sourceKey: job.id.sourceKey, mangaKey: job.id.mangaKey, mangaTitle: job.manga.title,
                                             chapter: job.chapter, pages: entries, bytes: bytes, date: Date())
            let data = try JSONEncoder.poyomi.encode(manifest)
            try data.write(to: temp.appendingPathComponent(DownloadPaths.manifestName), options: .atomic)
            let destination = DownloadPaths.directory(root: root, id: job.id)
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
            try fm.moveItem(at: temp, to: destination)
            return .finished(manifest)
        } catch {
            try? fm.removeItem(at: temp)
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled { return .cancelled }
            if let sourceError = error as? SourceError, case .challenge = sourceError {
                return .failed("Needs verification in the website view")
            }
            return .failed(error.localizedDescription)
        }
    }

    private func savePage(_ page: SourcePage, index: Int, source: InstalledSource, to folder: URL) async throws -> (Int, Int64) {
        let data = try await sources.imageData(source, page: page)
        try Task.checkCancellation()
        let url = folder.appendingPathComponent(DownloadPaths.pageFileName(index))
        try await Task.detached(priority: .utility) { try data.write(to: url) }.value
        return (index, Int64(data.count))
    }
}
