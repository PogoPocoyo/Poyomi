import Foundation
import Observation

/// One series in the reading history: the chapter and page the reader was last on.
struct HistoryEntry: Codable, Identifiable, Hashable {
    var sourceKey: String
    /// Stored without its chapter list, which can be large; resuming fetches or reuses it.
    var manga: SourceManga
    var chapter: SourceChapter
    var page: Int
    /// Pages in the chapter, once they had loaded.
    var pageCount: Int?
    var date: Date

    var id: String { HistoryEntry.id(sourceKey: sourceKey, mangaKey: manga.key) }

    static func id(sourceKey: String, mangaKey: String) -> String { sourceKey + "|" + mangaKey }

    /// The reader got to the chapter's last page.
    var finishedChapter: Bool {
        guard let pageCount, pageCount > 0 else { return false }
        return page >= pageCount - 1
    }

    var positionLabel: String {
        if finishedChapter { return "\(chapter.shortTitle) · Finished" }
        guard let pageCount, pageCount > 0 else { return chapter.shortTitle }
        return "\(chapter.shortTitle) · Page \(min(page, pageCount - 1) + 1) of \(pageCount)"
    }
}

/// Pure list logic, kept apart from the store so it can be tested.
enum HistoryLog {
    static let limit = 300

    /// Puts `entry` at the front, replacing the series' older entry, and keeps the newest `limit`.
    static func recording(_ entry: HistoryEntry, into entries: [HistoryEntry], limit: Int = HistoryLog.limit) -> [HistoryEntry] {
        var list = entries.filter { $0.id != entry.id }
        list.insert(entry, at: 0)
        return Array(list.prefix(limit))
    }

    /// Where "Resume" opens: the saved page, or the next chapter's first page once the saved chapter was finished.
    /// `chapters` are in reading order; nil when the saved chapter isn't among them.
    static func resumePoint(for entry: HistoryEntry, in chapters: [SourceChapter]) -> (index: Int, page: Int)? {
        guard let index = chapters.firstIndex(where: { $0.key == entry.chapter.key }) else { return nil }
        if entry.finishedChapter, index + 1 < chapters.count { return (index + 1, 0) }
        return (index, entry.finishedChapter ? 0 : max(0, entry.page))
    }
}

/// What was read in the reader, newest first, for the History screen. Kept in its own file beside the library, so
/// clearing it never touches reading progress, and nothing is written while incognito mode is on (see `ReaderView`).
@MainActor
@Observable
final class HistoryStore {
    private(set) var entries: [HistoryEntry] = []

    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private let fileURL: URL
    /// Writes run one after another and an overtaken one is skipped, so an older list (say, from just before
    /// "Clear History") can never land on top of a newer one.
    @ObservationIgnored private let saveCounter = SaveCounter()
    @ObservationIgnored private let saveQueue = DispatchQueue(label: "Poyomi.HistoryStore.save", qos: .utility)

    init(fileName: String = "history.json") {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        fileURL = base.appendingPathComponent(fileName)
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder.poyomi.decode([HistoryEntry].self, from: data) {
            entries = decoded
        }
    }

    func record(sourceKey: String, manga: SourceManga, chapter: SourceChapter, page: Int, pageCount: Int?, at date: Date = Date()) {
        let entry = HistoryEntry(sourceKey: sourceKey, manga: manga.withoutChapters, chapter: chapter,
                                 page: max(0, page), pageCount: pageCount, date: date)
        // Page turns record often; only the front entry changes then, so skip identical writes.
        if let first = entries.first, first.id == entry.id, first.chapter.key == entry.chapter.key,
           first.page == entry.page, first.pageCount == entry.pageCount { return }
        entries = HistoryLog.recording(entry, into: entries)
        scheduleSave()
    }

    func remove(_ id: String) {
        entries.removeAll { $0.id == id }
        scheduleSave()
    }

    func clear() {
        guard !entries.isEmpty else { return }
        entries = []
        saveNow()
    }

    func saveNow() {
        saveTask?.cancel()
        write(entries, wait: true)
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled, let self else { return }
            self.write(self.entries, wait: false)
        }
    }

    private func write(_ snapshot: [HistoryEntry], wait: Bool) {
        let generation = saveCounter.next()
        let counter = saveCounter
        let url = fileURL
        let work = {
            guard counter.isLatest(generation) else { return }
            if let data = try? JSONEncoder.poyomi.encode(snapshot) { try? data.write(to: url, options: .atomic) }
        }
        if wait { saveQueue.sync(execute: work) } else { saveQueue.async(execute: work) }
    }
}
