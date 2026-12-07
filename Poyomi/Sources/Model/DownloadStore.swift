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

/// How much is downloaded for a source, a series or a library book.
struct DownloadUsage: Equatable {
    var chapters: Int
    var bytes: Int64

    static let none = DownloadUsage(chapters: 0, bytes: 0)

    /// "3 downloaded chapters (12 MB)", for confirmation messages.
    var label: String {
        "\(chapters) downloaded \(chapters == 1 ? "chapter" : "chapters") (\(Format.bytes(bytes)))"
    }
}

/// A chapter waiting to download, with what's needed to resume it after a relaunch.
struct QueuedDownload: Hashable {
    var sourceKey: String
    /// Without chapters.
    var manga: SourceManga
    var chapter: SourceChapter

    var id: ChapterID { ChapterID(sourceKey: sourceKey, mangaKey: manga.key, chapterKey: chapter.key) }
}

/// `Downloads/.queue.json`: the pending queue in order. Each series is stored once, since a queue of hundreds of
/// chapters usually covers a handful of series and the file is rewritten whenever the queue changes.
struct DownloadQueueFile: Codable, Equatable {
    struct Series: Codable, Equatable {
        var sourceKey: String
        var manga: SourceManga
    }

    struct Entry: Codable, Equatable {
        var sourceKey: String
        var mangaKey: String
        var chapter: SourceChapter
    }

    var series: [Series]
    var entries: [Entry]

    init(_ downloads: [QueuedDownload]) {
        var series: [Series] = []
        var seen = Set<String>()
        for item in downloads where seen.insert(item.sourceKey + "|" + item.manga.key).inserted {
            series.append(Series(sourceKey: item.sourceKey, manga: item.manga.withoutChapters))
        }
        self.series = series
        entries = downloads.map { Entry(sourceKey: $0.sourceKey, mangaKey: $0.manga.key, chapter: $0.chapter) }
    }

    /// The queue in order; entries whose series record is missing are skipped.
    var downloads: [QueuedDownload] {
        var manga: [String: SourceManga] = [:]
        for item in series { manga[item.sourceKey + "|" + item.manga.key] = item.manga }
        return entries.compactMap { entry in
            manga[entry.sourceKey + "|" + entry.mangaKey].map {
                QueuedDownload(sourceKey: entry.sourceKey, manga: $0, chapter: entry.chapter)
            }
        }
    }

    static func encode(_ downloads: [QueuedDownload]) throws -> Data {
        try JSONEncoder.poyomi.encode(DownloadQueueFile(downloads))
    }

    static func decode(_ data: Data) throws -> [QueuedDownload] {
        try JSONDecoder.poyomi.decode(DownloadQueueFile.self, from: data).downloads
    }

    /// The saved queue, or nothing when there's no file or it can't be read (a lost queue is only an inconvenience).
    static func read(_ url: URL) -> [QueuedDownload] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? decode(data)) ?? []
    }

    /// Replaces the file atomically; an empty queue removes it.
    static func write(_ downloads: [QueuedDownload], to url: URL) {
        guard !downloads.isEmpty else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        if let data = try? encode(downloads) { try? data.write(to: url, options: .atomic) }
    }

    /// What can be queued again at launch, in order: drops chapters whose source is no longer installed, ones that
    /// finished downloading, locked ones and repeats.
    static func restorable(_ downloads: [QueuedDownload], installed: Set<String>, downloaded: Set<ChapterID>) -> [QueuedDownload] {
        var seen = Set<ChapterID>()
        return downloads.filter { item in
            installed.contains(item.sourceKey) && item.chapter.locked != true
                && !downloaded.contains(item.id) && seen.insert(item.id).inserted
        }
    }
}

enum DownloadPaths {
    static let manifestName = "manifest.json"
    /// Hidden so the manifest scan, which skips hidden files, never treats it as a source folder.
    static let queueName = ".queue.json"
    /// Prefix of a downloads folder renamed aside by "delete all" while it's removed.
    static let deletingPrefix = "Downloads-deleting-"

    static func pageFileName(_ index: Int) -> String { String(format: "%03d.img", index) }

    static func sourceDirectory(root: URL, sourceKey: String) -> URL {
        root.appendingPathComponent(SourceHash.hex(sourceKey), isDirectory: true)
    }

    static func seriesDirectory(root: URL, sourceKey: String, mangaKey: String) -> URL {
        sourceDirectory(root: root, sourceKey: sourceKey)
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
    /// Online, but only over mobile data (or a metered hotspot) while downloads are set to Wi-Fi only.
    private(set) var isWaitingForWifi = false
    /// Mirrors `AppSettings.downloadsWifiOnly`; change it with `setWifiOnly(_:)` so the queue reacts.
    private(set) var wifiOnly = AppSettings.downloadsWifiOnly

    let root: URL
    @ObservationIgnored private let queueURL: URL
    @ObservationIgnored private let sources: SourceManager
    @ObservationIgnored private var queue: [Job] = []
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var activeJob: Job?
    /// What the queue file holds, so it's only rewritten when the pending set changes.
    @ObservationIgnored private var savedQueue: [QueuedDownload] = []
    @ObservationIgnored private var activeTask: Task<Outcome, Never>?
    /// Set when the active chapter is interrupted by the app (offline, background time over) rather than the user.
    @ObservationIgnored private var requeueActive = false
    /// The app ran out of background time; wait until it's active again.
    @ObservationIgnored private var suspended = false
    @ObservationIgnored private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private let monitor = NWPathMonitor()
    /// The latest network path. Until the first update arrives, assume a connection that isn't Wi-Fi, so a
    /// Wi-Fi-only queue doesn't start a chapter on mobile data at launch.
    @ObservationIgnored private var pathSatisfied = true
    @ObservationIgnored private var pathWifiLike = false
    @ObservationIgnored private var pathExpensive = false
    @ObservationIgnored private var activeObserver: NSObjectProtocol?
    /// Downloads on disk have been scanned and the saved queue restored.
    @ObservationIgnored private var isLoaded = false

    private static let concurrentPages = 3

    private struct Job {
        var id: ChapterID
        var chapter: SourceChapter
        var source: InstalledSource
        var manga: SourceManga

        var entry: QueuedDownload { QueuedDownload(sourceKey: id.sourceKey, manga: manga, chapter: chapter) }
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
        queueURL = root.appendingPathComponent(DownloadPaths.queueName)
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
        // Reading every manifest can take a while with many chapters downloaded, so it happens off the main thread;
        // the queue waits for it (it needs to know what's already on disk).
        let scanRoot = root
        Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) { Self.scan(scanRoot) }.value
            self?.finishLoading(found)
        }

        isWaitingForWifi = !Self.canDownload(satisfied: pathSatisfied, wifiLike: pathWifiLike,
                                             expensive: pathExpensive, wifiOnly: wifiOnly)
        // Path updates and the notification are delivered on the main queue.
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let satisfied = path.status == .satisfied
            let wifiLike = path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)
            // A phone's hotspot reaches us over Wi-Fi but is metered, and Low Data Mode asks apps to hold back:
            // neither counts as Wi-Fi.
            let expensive = path.isExpensive || path.isConstrained
            MainActor.assumeIsolated { self.networkChanged(satisfied: satisfied, wifiLike: wifiLike, expensive: expensive) }
        }
        monitor.start(queue: .main)
        activeObserver = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated { self.resume() }
        }
        startIfNeeded()
    }

    /// Publishes the scanned downloads, then restores the saved queue and starts it.
    private func finishLoading(_ found: [ChapterID: DownloadedChapter]) {
        // A chapter that finished while scanning keeps its fresh manifest; one queued meanwhile is already on disk.
        for (id, manifest) in found where manifests[id] == nil && (states[id] == nil || states[id] == .queued) {
            manifests[id] = manifest
            states[id] = .downloaded
        }
        isLoaded = true
        restoreQueue()
        startIfNeeded()
    }

    /// Queues again what was waiting (or in flight: it never finished) when the app last quit. Sources are loaded
    /// synchronously by `SourceManager.init`, so a source missing now is uninstalled and its chapters are dropped.
    private func restoreQueue() {
        let saved = DownloadQueueFile.read(queueURL)
        savedQueue = saved
        let restored = DownloadQueueFile.restorable(saved, installed: Set(sources.installed.map(\.key)),
                                                   downloaded: Set(manifests.keys))
        // Chapters queued while the scan ran stay queued, after the restored ones.
        var restoredJobs: [Job] = []
        for item in restored where states[item.id] == nil {
            guard let source = sources.source(item.sourceKey) else { continue }
            states[item.id] = .queued
            restoredJobs.append(Job(id: item.id, chapter: item.chapter, source: source, manga: item.manga.withoutChapters))
        }
        queue = restoredJobs + queue.filter { manifests[$0.id] == nil }
        persistQueue()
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
    nonisolated private static func scan(_ root: URL) -> [ChapterID: DownloadedChapter] {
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

    /// Downloaded chapters of a source, or of one series when `mangaKey` is given.
    func usage(sourceKey: String, mangaKey: String? = nil) -> DownloadUsage {
        manifests.values.reduce(into: DownloadUsage.none) { usage, manifest in
            guard manifest.sourceKey == sourceKey, mangaKey == nil || manifest.mangaKey == mangaKey else { return }
            usage.chapters += 1
            usage.bytes += manifest.bytes
        }
    }

    /// Downloaded chapters of a library book; none for books that aren't series.
    func usage(for book: Book) -> DownloadUsage {
        guard let series = book.series else { return .none }
        return usage(sourceKey: series.sourceKey, mangaKey: series.manga.key)
    }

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
        persistQueue()
        startIfNeeded()
    }

    private static func isFailed(_ state: DownloadState) -> Bool {
        if case .failed = state { return true }
        return false
    }

    func cancel(sourceKey: String, mangaKey: String, chapterKey: String) {
        cancel(ChapterID(sourceKey: sourceKey, mangaKey: mangaKey, chapterKey: chapterKey))
        persistQueue()
    }

    /// Stops every queued and in-flight chapter, keeping what's already downloaded.
    func cancelAll() {
        for job in pendingJobs { cancel(job.id) }
        persistQueue()
    }

    /// Stops a source's queued and in-flight chapters and forgets its failed ones, e.g. because the source is
    /// being removed and couldn't fetch them anyway. Downloaded chapters are kept. With `mangaKey`, only that series'.
    func cancelDownloads(sourceKey: String, mangaKey: String? = nil) {
        func matches(_ id: ChapterID) -> Bool { id.sourceKey == sourceKey && (mangaKey == nil || id.mangaKey == mangaKey) }
        let pending = pendingJobs.map(\.id).filter(matches)
        let notDownloaded = states.keys.filter { matches($0) && manifests[$0] == nil }
        for id in Set(pending).union(notDownloaded) { cancel(id) }
        persistQueue()
    }

    /// The chapter in flight, then the queue: everything that hasn't finished.
    private var pendingJobs: [Job] { (activeJob.map { [$0] } ?? []) + queue }

    private var activeID: ChapterID? { activeJob?.id }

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
        persistQueue()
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
        persistQueue()
        discard(DownloadPaths.seriesDirectory(root: root, sourceKey: sourceKey, mangaKey: mangaKey))
    }

    /// Removes a library book's downloads (and stops its pending ones); nothing for books that aren't series.
    func deleteDownloads(for book: Book) {
        guard let series = book.series else { return }
        deleteSeries(sourceKey: series.sourceKey, mangaKey: series.manga.key)
    }

    /// Everything downloaded or pending for a source.
    func deleteSource(sourceKey: String) {
        cancelDownloads(sourceKey: sourceKey)
        let ids = Set(states.keys).union(manifests.keys).filter { $0.sourceKey == sourceKey }
        for id in ids {
            states[id] = nil
            manifests[id] = nil
        }
        discard(DownloadPaths.sourceDirectory(root: root, sourceKey: sourceKey))
    }

    func deleteAll() {
        queue.removeAll()
        requeueActive = false
        activeTask?.cancel()
        states = [:]
        manifests = [:]
        persistQueue()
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

    // MARK: Persistence

    /// Saves the chapters still to download, in order, so they resume after a relaunch. The chapter in flight is
    /// included: if the app quits before it finishes, it starts over. Cancelled ones (state cleared) are left out.
    private func persistQueue() {
        // Until the saved queue is restored, rewriting the file would drop what it holds.
        guard isLoaded else { return }
        let pending = pendingJobs.filter { states[$0.id]?.isActive == true }.map(\.entry)
        guard pending != savedQueue else { return }
        savedQueue = pending
        DownloadQueueFile.write(pending, to: queueURL)
    }

    // MARK: Worker

    private var canRun: Bool { !isOffline && !isWaitingForWifi && !suspended }

    /// Whether the queue may fetch over the current connection. Pure so the rules can be tested.
    /// `wifiLike` is Wi-Fi or wired; `expensive` covers metered and Low Data Mode connections.
    nonisolated static func canDownload(satisfied: Bool, wifiLike: Bool, expensive: Bool, wifiOnly: Bool) -> Bool {
        guard satisfied else { return false }
        guard wifiOnly else { return true }
        return wifiLike && !expensive
    }

    /// Turns the Wi-Fi-only rule on or off. Turning it off resumes a waiting queue straight away.
    func setWifiOnly(_ enabled: Bool) {
        guard enabled != wifiOnly else { return }
        wifiOnly = enabled
        AppSettings.downloadsWifiOnly = enabled
        applyNetworkRules()
    }

    private func networkChanged(satisfied: Bool, wifiLike: Bool, expensive: Bool) {
        pathSatisfied = satisfied
        pathWifiLike = wifiLike
        pathExpensive = expensive
        applyNetworkRules()
    }

    /// Pauses (re-queuing the chapter in flight) or resumes the queue for the current connection and setting.
    private func applyNetworkRules() {
        let wasRunnable = canRun
        let offline = !pathSatisfied
        let waiting = !offline && !Self.canDownload(satisfied: pathSatisfied, wifiLike: pathWifiLike,
                                                    expensive: pathExpensive, wifiOnly: wifiOnly)
        if offline != isOffline { isOffline = offline }
        if waiting != isWaitingForWifi { isWaitingForWifi = waiting }
        if canRun {
            startIfNeeded()
        } else if wasRunnable {
            interruptActive()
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
        guard isLoaded, worker == nil, canRun, !queue.isEmpty else { return }
        worker = Task { [weak self] in await self?.drain() }
    }

    /// Downloads queued chapters one at a time until the queue is empty or the store has to wait.
    private func drain() async {
        while canRun, !queue.isEmpty {
            var job = queue.removeFirst()
            // Use the source as installed now: it may have been updated or removed since the chapter was queued.
            guard let source = sources.source(job.id.sourceKey) else {
                if states[job.id]?.isActive == true { states[job.id] = nil }
                persistQueue()
                continue
            }
            job.source = source
            await run(job)
        }
        worker = nil
    }

    private func run(_ job: Job) async {
        activeJob = job
        requeueActive = false
        states[job.id] = .downloading(0)
        beginBackgroundTask()
        let task = Task { await self.download(job) }
        activeTask = task
        let outcome = await task.value
        activeTask = nil
        activeJob = nil
        endBackgroundTask()

        // Cancelled and queued again while this run was winding down: the new queue entry owns the chapter's state,
        // so this run must neither clear it nor queue a second copy.
        let queuedAgain = queue.contains { $0.id == job.id }
        switch outcome {
        case .finished(let manifest):
            if states[job.id] == nil {
                // Cancelled by the user just as it finished.
                discard(DownloadPaths.directory(root: root, id: job.id))
            } else {
                manifests[job.id] = manifest
                states[job.id] = .downloaded
                // It's on disk, so a repeat entry would only fetch it again.
                queue.removeAll { $0.id == job.id }
            }
        case .failed(let message):
            if queuedAgain {
                // Left to the new entry.
            } else if canRun && !requeueActive {
                states[job.id] = .failed(message)
            } else {
                requeue(job)
            }
        case .cancelled:
            if queuedAgain {
                // Left to the new entry.
            } else if requeueActive {
                requeue(job)
            } else if states[job.id]?.isActive == true {
                states[job.id] = nil
            }
        }
        requeueActive = false
        persistQueue()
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
            // Progress is observed by every chapter list on screen, so it's published a few times a second at most.
            var lastReport = Date.distantPast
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
                    if !Task.isCancelled, done == total || Date().timeIntervalSince(lastReport) >= 0.25 {
                        lastReport = Date()
                        states[job.id] = .downloading(Double(done) / Double(total))
                    }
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
        // Not written to the image cache: the chapter folder is this page's copy.
        let data = try await sources.imageData(source, page: page, cache: false)
        try Task.checkCancellation()
        let url = folder.appendingPathComponent(DownloadPaths.pageFileName(index))
        try await Task.detached(priority: .utility) { try data.write(to: url) }.value
        return (index, Int64(data.count))
    }
}

extension DownloadStore {
    /// Confirmation copy for removing a library book. Mentions its downloads, if any, so they're never deleted
    /// or left behind without the user knowing.
    func removalMessage(for book: Book, base: String) -> String {
        let downloaded = usage(for: book)
        guard downloaded.chapters > 0 else { return base }
        return base + " Its \(downloaded.label) can be deleted too, or kept for offline reading."
    }
}
