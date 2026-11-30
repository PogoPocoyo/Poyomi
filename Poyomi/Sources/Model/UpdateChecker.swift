import Foundation
import Observation
import UserNotifications
import os

/// Checks library series for new chapters: on launch / foreground (throttled), on pull-to-refresh and from background refresh.
@MainActor
@Observable
final class UpdateChecker {
    private(set) var isChecking = false
    /// Series checked so far in the current run, out of `total`.
    private(set) var checked = 0
    private(set) var total = 0
    private(set) var lastRun: Date?

    @ObservationIgnored let library: LibraryStore
    @ObservationIgnored private let sources: SourceManager
    @ObservationIgnored private let downloads: DownloadStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var running: Task<[UpdateEntry], Never>?

    static let lastRunKey = "updatesLastRun"

    init(library: LibraryStore, sources: SourceManager, downloads: DownloadStore, defaults: UserDefaults = .standard) {
        self.library = library
        self.sources = sources
        self.downloads = downloads
        self.defaults = defaults
        lastRun = defaults.object(forKey: Self.lastRunKey) as? Date
    }

    var progress: Double { total > 0 ? Double(checked) / Double(total) : 0 }

    // MARK: Selection (pure, unit tested)

    /// Library series worth checking, least recently checked first. Finished and set-aside series are skipped.
    nonisolated static func dueSeries(_ books: [Book]) -> [UUID] {
        books
            .filter { $0.series != nil && $0.status != .finished && $0.status != .abandoned }
            .sorted { a, b in
                let left = a.series?.lastChecked ?? .distantPast
                let right = b.series?.lastChecked ?? .distantPast
                if left != right { return left < right }
                return a.dateAdded < b.dateAdded
            }
            .map(\.id)
    }

    /// Whether enough time has passed since the last run for a foreground check.
    nonisolated static func isDue(lastRun: Date?, now: Date, minInterval: TimeInterval) -> Bool {
        guard let lastRun else { return true }
        // A clock moved backwards shouldn't block checks forever.
        return now.timeIntervalSince(lastRun) >= minInterval || lastRun > now
    }

    // MARK: Checks

    /// Fetches one series' chapters and records new ones. Failures are soft: the series is marked checked so the
    /// rotation moves on, and nothing is reported.
    @discardableResult
    func check(_ bookID: UUID) async -> [UpdateEntry] {
        guard let series = library.book(bookID)?.series else { return [] }
        guard let source = sources.source(series.sourceKey) else {
            library.markChecked(bookID)
            return []
        }
        do {
            let manga = try await sources.details(source, manga: series.manga, refresh: true)
            let found = library.refreshSeries(bookID, with: manga, sourceKey: series.sourceKey)
            // refreshSeries only stamps the check when the source sent a chapter list.
            if manga.chapters == nil { library.markChecked(bookID) }
            if !found.isEmpty, library.book(bookID)?.series?.autoDownload == true {
                let keys = Set(found.map(\.chapterKey))
                let chapters = (manga.chapters ?? []).readingOrder.filter { keys.contains($0.key) }
                downloads.enqueue(chapters, source: source, manga: manga)
            }
            return found
        } catch {
            // Cancelled checks stay due so they go first next time.
            if error is CancellationError || Task.isCancelled { return [] }
            SourceLog.logger.notice("\(source.sourceID, privacy: .public) update check failed: \(error.localizedDescription, privacy: .public)")
            library.markChecked(bookID)
            return []
        }
    }

    /// Checks every due series one at a time (the source engine runs one job at a time anyway). Stops when the
    /// calling task is cancelled or `budget` seconds have passed. If a run is already going, waits for it and
    /// returns nothing: the caller that started it reports its results.
    @discardableResult
    func checkAll(budget: TimeInterval? = nil) async -> [UpdateEntry] {
        if let running {
            // A cancelled waiter (e.g. background time ran out) stops the shared run instead of waiting it out.
            _ = await withTaskCancellationHandler {
                await running.value
            } onCancel: {
                running.cancel()
            }
            return []
        }
        let task = Task { await self.run(budget: budget) }
        running = task
        let found = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        running = nil
        return found
    }

    /// Runs `checkAll` when the last run is older than `minInterval` and nothing is running.
    @discardableResult
    func checkIfDue(minInterval: TimeInterval = 30 * 60) async -> [UpdateEntry] {
        guard running == nil, Self.isDue(lastRun: lastRun, now: Date(), minInterval: minInterval),
              !Self.dueSeries(library.books).isEmpty else { return [] }
        return await checkAll(budget: nil)
    }

    private func run(budget: TimeInterval?) async -> [UpdateEntry] {
        let start = Date()
        let due = Self.dueSeries(library.books)
        isChecking = true
        checked = 0
        total = due.count
        var found: [UpdateEntry] = []
        for id in due {
            if Task.isCancelled { break }
            if let budget, Date().timeIntervalSince(start) >= budget { break }
            let entries = await check(id)
            found += entries
            checked += 1
        }
        isChecking = false
        let now = Date()
        lastRun = now
        defaults.set(now, forKey: Self.lastRunKey)
        library.saveNow()
        return found
    }
}

// MARK: - Notifications

/// Local notifications about new chapters. Opt-in: nothing is asked or posted until the user turns it on.
enum UpdateNotifications {
    static let enabledKey = "notifyNewChapters"
    static let bookIDKey = "bookID"

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    /// Asks for permission. Returns false when the user declined (or declined earlier).
    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound])) ?? false
    }

    struct Summary: Equatable {
        var title: String
        var body: String
        /// Set when every entry belongs to one series, so tapping the notification can open it.
        var bookID: UUID?
    }

    /// One notification's text for a run's findings, e.g. "3 new chapters" / "Berserk, Vinland Saga".
    static func summary(_ entries: [UpdateEntry], titles: [UUID: String]) -> Summary? {
        guard !entries.isEmpty else { return nil }
        var order: [UUID] = []
        for entry in entries where !order.contains(entry.bookID) { order.append(entry.bookID) }
        let names = order.map { titles[$0] ?? "A series" }
        let title = entries.count == 1 ? "New chapter" : "\(entries.count) new chapters"
        if order.count == 1 {
            let chapters = entries.prefix(3).map(\.chapterTitle).joined(separator: ", ")
            let more = entries.count > 3 ? " and \(entries.count - 3) more" : ""
            return Summary(title: title, body: "\(names[0]): \(chapters)\(more)", bookID: order[0])
        }
        let shown = names.prefix(3).joined(separator: ", ")
        let more = names.count > 3 ? " and \(names.count - 3) more" : ""
        return Summary(title: title, body: shown + more, bookID: nil)
    }

    /// Posts one notification summarising `entries`, if the user opted in and allowed notifications.
    @MainActor
    static func post(_ entries: [UpdateEntry], library: LibraryStore) async {
        guard isEnabled else { return }
        var titles: [UUID: String] = [:]
        for entry in entries { titles[entry.bookID] = library.book(entry.bookID)?.title }
        guard let summary = summary(entries, titles: titles) else { return }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
        let content = UNMutableNotificationContent()
        content.title = summary.title
        content.body = summary.body
        content.sound = .default
        content.threadIdentifier = "updates"
        if let bookID = summary.bookID { content.userInfo = [bookIDKey: bookID.uuidString] }
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        do {
            try await center.add(request)
        } catch {
            SourceLog.logger.error("Couldn't post update notification: \(error.localizedDescription, privacy: .public)")
        }
    }
}
