import Foundation
import Observation
import SwiftUI

struct MonthChapters: Identifiable, Hashable {
    let month: Int
    let chapters: Int
    var id: Int { month }

    var label: String { Calendar.current.veryShortMonthSymbols[month - 1] }
}

struct DayActivity: Identifiable, Hashable {
    let date: Date
    let chapters: Int
    let minutes: Int
    var id: Date { date }
}

@MainActor
@Observable
final class LibraryStore {
    private(set) var books: [Book] = []
    private(set) var shelves: [Shelf] = []
    private(set) var yearlyGoal: Int = 24
    /// New chapters found by update checks, newest first.
    private(set) var updates: [UpdateEntry] = []

    /// Books (entries without a series) dropped when this library was loaded; shown once, then cleared.
    private(set) var removedBooksNotice = 0

    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private let fileURL: URL

    init(fileName: String = "library.json") {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        fileURL = base.appendingPathComponent(fileName)
        load()
    }

    // MARK: Persistence

    var snapshot: LibrarySnapshot {
        LibrarySnapshot(books: books, shelves: shelves, yearlyGoal: yearlyGoal, updates: updates)
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        do {
            let decoded = try JSONDecoder.poyomi.decode(LibrarySnapshot.self, from: data)
            let kept = Self.seriesOnly(decoded.books)
            books = kept.series
            shelves = decoded.shelves
            yearlyGoal = decoded.yearlyGoal
            updates = decoded.updates ?? []
            if !kept.removed.isEmpty {
                // Poyomi only follows series now. Plain books from older versions are removed once, with their covers.
                for book in kept.removed { CoverStore.delete(named: book.coverFile) }
                removedBooksNotice = kept.removed.count
                saveNow()
            }
        } catch {
            // Keep the unreadable file aside instead of overwriting the user's data.
            let backup = fileURL.deletingPathExtension().appendingPathExtension("corrupt-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.copyItem(at: fileURL, to: backup)
        }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        let snapshot = self.snapshot
        let url = fileURL
        saveTask = Task.detached(priority: .utility) {
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            if let data = try? JSONEncoder.poyomi.encode(snapshot) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    /// Splits entries into series (kept) and plain books (no longer supported).
    nonisolated static func seriesOnly(_ entries: [Book]) -> (series: [Book], removed: [Book]) {
        (entries.filter(\.isSeries), entries.filter { !$0.isSeries })
    }

    func dismissRemovedBooksNotice() { removedBooksNotice = 0 }

    func saveNow() {
        saveTask?.cancel()
        if let data = try? JSONEncoder.poyomi.encode(snapshot) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    // MARK: Lookup

    func book(_ id: UUID) -> Book? { books.first { $0.id == id } }

    var reading: [Book] {
        books.filter { $0.status == .reading }.sorted { $0.lastActivity > $1.lastActivity }
    }

    var upNext: [Book] {
        books.filter { $0.status == .wantToRead }.sorted { $0.dateAdded > $1.dateAdded }
    }

    func books(on shelf: Shelf) -> [Book] { books.filter { $0.shelfIDs.contains(shelf.id) } }

    // MARK: Mutations

    func add(_ book: Book) {
        books.insert(book, at: 0)
        scheduleSave()
    }

    func update(_ id: UUID, _ change: (inout Book) -> Void) {
        guard let index = books.firstIndex(where: { $0.id == id }) else { return }
        change(&books[index])
        scheduleSave()
    }

    func delete(_ id: UUID) {
        guard let index = books.firstIndex(where: { $0.id == id }) else { return }
        CoverStore.delete(named: books[index].coverFile)
        books.remove(at: index)
        updates.removeAll { $0.bookID == id }
        scheduleSave()
    }

    func setGoal(_ goal: Int) {
        yearlyGoal = min(365, max(1, goal))
        scheduleSave()
    }

    /// Changes status, keeping dates and progress consistent. Returns true when the book was just finished.
    @discardableResult
    func setStatus(_ id: UUID, _ status: ReadingStatus) -> Bool {
        guard let current = book(id), current.status != status else { return false }
        update(id) { book in
            book.status = status
            switch status {
            case .reading:
                if book.dateStarted == nil || current.status == .finished { book.dateStarted = Date() }
                if current.status == .finished { book.dateFinished = nil }
            case .finished:
                if book.dateStarted == nil { book.dateStarted = Date() }
                book.dateFinished = Date()
            case .wantToRead:
                book.dateFinished = nil
            case .abandoned:
                break
            }
        }
        return status == .finished
    }

    func setCover(_ data: Data, for bookID: UUID) {
        guard let saved = CoverStore.save(data) else { return }
        let old = book(bookID)?.coverFile
        update(bookID) { book in
            book.coverFile = saved.file
            book.coverTint = saved.tint
        }
        CoverStore.delete(named: old)
    }

    // MARK: Series (Aidoku sources)

    func book(forSeries sourceKey: String, mangaKey: String) -> Book? {
        books.first { $0.series?.sourceKey == sourceKey && $0.series?.manga.key == mangaKey }
    }

    /// Adds a manga / manhwa from a source to the library and returns its id.
    @discardableResult
    func addSeries(_ manga: SourceManga, source: InstalledSource, coverData: Data?, status: ReadingStatus = .wantToRead) -> UUID {
        if let existing = book(forSeries: source.key, mangaKey: manga.key) { return existing.id }
        var book = Book(title: manga.title, authors: manga.creators, status: status)
        book.summary = manga.description
        book.subjects = Array((manga.tags ?? []).prefix(10))
        var link = SeriesLink(sourceKey: source.key, sourceName: source.name, manga: manga.withoutChapters,
                              chapterCount: manga.chapters?.count ?? 0)
        if let chapters = manga.chapters {
            link.chapters = chapters
            link.knownChapterKeys = UpdateDiff.baseline(known: nil, fetched: chapters)
            link.lastChecked = Date()
        }
        book.series = link
        if status == .reading { book.dateStarted = Date() }
        if let coverData, let saved = CoverStore.save(coverData) {
            book.coverFile = saved.file
            book.coverTint = saved.tint
        }
        add(book)
        return book.id
    }

    /// Stores freshly fetched details for a library series. When the details carry a chapter list, chapters
    /// missing from the series' baseline are added to the updates feed and returned; the first fetch only records a baseline.
    /// With `sourceKey`, details are ignored once the series has moved to another source, so a fetch that was in
    /// flight during a migration can't put the old source's chapters back.
    @discardableResult
    func refreshSeries(_ bookID: UUID, with manga: SourceManga, sourceKey: String? = nil, at date: Date = Date()) -> [UpdateEntry] {
        var found: [UpdateEntry] = []
        guard let current = book(bookID)?.series, sourceKey == nil || current.sourceKey == sourceKey else { return [] }
        update(bookID) { book in
            guard var series = book.series else { return }
            series.manga = manga.withoutChapters
            if let chapters = manga.chapters {
                series.chapterCount = chapters.count
                series.chapters = chapters
                if let fresh = UpdateDiff.newChapters(known: series.knownChapterKeys, fetched: chapters) {
                    let unread = fresh.filter { !series.readChapters.contains($0.key) }
                    found = UpdateDiff.entries(for: unread, bookID: book.id, at: date)
                }
                series.knownChapterKeys = UpdateDiff.baseline(known: series.knownChapterKeys, fetched: chapters)
                series.lastChecked = date
            }
            book.series = series
            if let description = manga.description, !description.isEmpty { book.summary = description }
            if book.subjects.isEmpty, let tags = manga.tags { book.subjects = Array(tags.prefix(10)) }
        }
        if !found.isEmpty {
            updates = UpdateDiff.merge(updates, adding: found)
            scheduleSave()
        }
        return found
    }

    /// Points a library series at another source (see `Migration.plan`). The book keeps its id, status, sessions,
    /// notes and shelves. Its update entries are dropped: their chapter keys belong to the old source, and the new
    /// baseline already counts every chapter as known.
    func migrateSeries(_ bookID: UUID, to link: SeriesLink, coverData: Data?) {
        guard book(bookID)?.series != nil else { return }
        update(bookID) { book in
            book.series = link
            if let description = link.manga.description, !description.isEmpty { book.summary = description }
        }
        if let coverData { setCover(coverData, for: bookID) }
        updates.removeAll { $0.bookID == bookID }
        scheduleSave()
    }

    /// Records that a series was checked without a usable chapter list (e.g. the source failed), so checks rotate fairly.
    func markChecked(_ bookID: UUID, at date: Date = Date()) {
        update(bookID) { $0.series?.lastChecked = date }
    }

    // MARK: Updates feed

    var unseenUpdateCount: Int { updates.filter { !$0.seen }.count }

    func markUpdatesSeen(_ ids: Set<UUID>? = nil) {
        var changed = false
        for index in updates.indices where !updates[index].seen && (ids?.contains(updates[index].id) ?? true) {
            updates[index].seen = true
            changed = true
        }
        if changed { scheduleSave() }
    }

    func markUpdatesSeen(for bookID: UUID) {
        markUpdatesSeen(Set(updates.filter { $0.bookID == bookID }.map(\.id)))
    }

    func clearUpdates() {
        guard !updates.isEmpty else { return }
        updates = []
        scheduleSave()
    }

    // MARK: Per-series reader preferences

    func setFitMode(_ fit: ReaderFit?, for bookID: UUID) {
        update(bookID) { $0.series?.fitMode = fit }
    }

    func setCropBorders(_ crop: Bool?, for bookID: UUID) {
        update(bookID) { $0.series?.cropBorders = crop }
    }

    /// Series that remember their own fit or cropping instead of following the global reader defaults.
    var readerOverrideCount: Int {
        books.filter { $0.series?.fitMode != nil || $0.series?.cropBorders != nil }.count
    }

    /// Makes every series follow the global fit and cropping again, with a single save.
    func resetReaderOverrides() {
        var changed = false
        for index in books.indices where books[index].series?.fitMode != nil || books[index].series?.cropBorders != nil {
            books[index].series?.fitMode = nil
            books[index].series?.cropBorders = nil
            changed = true
        }
        if changed { scheduleSave() }
    }

    func setAutoDownload(_ enabled: Bool, for bookID: UUID) {
        update(bookID) { $0.series?.autoDownload = enabled }
    }

    func setReadingMode(_ mode: ReaderMode, for bookID: UUID) {
        update(bookID) { $0.series?.readingMode = mode }
    }

    func updatePosition(_ bookID: UUID, chapter: SourceChapter, page: Int) {
        guard let index = books.firstIndex(where: { $0.id == bookID }), books[index].series != nil else { return }
        books[index].series?.lastChapterKey = chapter.key
        books[index].series?.lastChapterTitle = chapter.displayTitle
        books[index].series?.lastPage = page
        if books[index].status == .wantToRead || books[index].status == .abandoned {
            books[index].status = .reading
            books[index].dateStarted = books[index].dateStarted ?? Date()
        }
        scheduleSave()
    }

    /// Marks a chapter finished and logs it as a reading session so stats and streaks include comics.
    func recordChapter(_ bookID: UUID, chapter: SourceChapter, pages: Int, duration: TimeInterval) {
        markUpdatesSeen(Set(updates.filter { $0.bookID == bookID && $0.chapterKey == chapter.key }.map(\.id)))
        update(bookID) { book in
            guard var series = book.series, !series.readChapters.contains(chapter.key) else { return }
            series.readChapters.append(chapter.key)
            book.series = series
            book.sessions.append(ReadingSession(date: Date(), startPage: 0, endPage: max(1, pages), duration: duration,
                                                chapterKey: chapter.key, chapterTitle: chapter.displayTitle))
            if book.status != .reading && book.status != .finished {
                book.status = .reading
                book.dateStarted = book.dateStarted ?? Date()
            }
        }
    }

    func setChapters(_ keys: [String], read: Bool, for bookID: UUID) {
        update(bookID) { book in
            guard var series = book.series else { return }
            if read {
                for key in keys where !series.readChapters.contains(key) { series.readChapters.append(key) }
            } else {
                series.readChapters.removeAll { keys.contains($0) }
            }
            book.series = series
        }
    }

    // MARK: Shelves

    @discardableResult
    func addShelf(named name: String, symbol: String? = nil) -> Shelf {
        let shelf = Shelf(name: name, symbol: symbol ?? Shelf.symbols.randomElement() ?? "sparkles",
                          hue: Double.random(in: 0...1))
        shelves.append(shelf)
        scheduleSave()
        return shelf
    }

    func renameShelf(_ id: UUID, to name: String) {
        guard let index = shelves.firstIndex(where: { $0.id == id }) else { return }
        shelves[index].name = name
        scheduleSave()
    }

    func deleteShelf(_ id: UUID) {
        shelves.removeAll { $0.id == id }
        for index in books.indices { books[index].shelfIDs.removeAll { $0 == id } }
        scheduleSave()
    }

    func toggle(_ shelfID: UUID, for bookID: UUID) {
        update(bookID) { book in
            if let i = book.shelfIDs.firstIndex(of: shelfID) { book.shelfIDs.remove(at: i) } else { book.shelfIDs.append(shelfID) }
        }
    }

    // MARK: Statistics

    private var calendar: Calendar { Calendar.current }

    func finishedSeries(in year: Int) -> [Book] {
        books.filter { book in
            guard book.status == .finished, let date = book.dateFinished else { return false }
            return calendar.component(.year, from: date) == year
        }.sorted { ($0.dateFinished ?? .distantPast) > ($1.dateFinished ?? .distantPast) }
    }

    func sessions(in year: Int) -> [ReadingSession] {
        books.flatMap(\.sessions).filter { calendar.component(.year, from: $0.date) == year }
    }

    /// Chapters finished per month: every session is one chapter.
    func chaptersByMonth(in year: Int) -> [MonthChapters] {
        var totals = [Int](repeating: 0, count: 12)
        for session in sessions(in: year) {
            totals[calendar.component(.month, from: session.date) - 1] += 1
        }
        return totals.enumerated().map { MonthChapters(month: $0.offset + 1, chapters: $0.element) }
    }

    func recentActivity(days: Int = 7) -> [DayActivity] {
        let today = calendar.startOfDay(for: Date())
        let all = books.flatMap(\.sessions)
        return (0..<days).reversed().compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { return nil }
            let matching = all.filter { calendar.isDate($0.date, inSameDayAs: day) }
            return DayActivity(date: day, chapters: matching.count,
                               minutes: Int(matching.reduce(0) { $0 + $1.duration } / 60))
        }
    }

    var currentStreak: Int {
        let days = Set(books.flatMap(\.sessions).map { calendar.startOfDay(for: $0.date) })
        var day = calendar.startOfDay(for: Date())
        if !days.contains(day) {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: day), days.contains(yesterday) else { return 0 }
            day = yesterday
        }
        var streak = 0
        while days.contains(day) {
            streak += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = previous
        }
        return streak
    }

    func topAuthors(limit: Int = 4) -> [(name: String, count: Int)] {
        var counts: [String: Int] = [:]
        for book in books { for author in book.authors { counts[author, default: 0] += 1 } }
        return counts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .prefix(limit).map { (name: $0.key, count: $0.value) }
    }

    /// Sources ranked by how many chapters were read from them.
    func topSources(limit: Int = 4) -> [(name: String, chapters: Int)] {
        var counts: [String: Int] = [:]
        for book in books {
            guard let name = book.series?.sourceName, !book.sessions.isEmpty else { continue }
            counts[name, default: 0] += book.sessions.count
        }
        return counts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .prefix(limit).map { (name: $0.key, chapters: $0.value) }
    }

    func count(_ status: ReadingStatus) -> Int { books.filter { $0.status == status }.count }

    // MARK: Backup

    /// Merges a backup (any version, or a bare library file) into the library. Books already here, by id or as the
    /// same series on the same source, are merged so progress from both sides is kept (see `LibraryMerge`).
    /// The result carries the backup's repositories, sources and settings; reinstalling sources is up to `SourceManager`,
    /// applying settings up to the caller.
    @discardableResult
    func importBackup(_ data: Data) throws -> BackupImportResult {
        let backup = try LibraryBackup.decode(data)
        // Backups from the book-tracking days may hold plain books; only series come across.
        var incoming = backup.library
        incoming.books = Self.seriesOnly(incoming.books).series
        let outcome = LibraryMerge.merge(books: books, shelves: shelves, updates: updates, with: incoming)
        // Only write covers a book still uses: a merged book keeps its own cover, so the backup's copy would be an orphan.
        let used = Set(outcome.books.compactMap(\.coverFile))
        for (name, cover) in backup.covers where used.contains(name) { CoverStore.write(cover, named: name) }
        books = outcome.books
        shelves = outcome.shelves
        updates = outcome.updates
        scheduleSave()
        return BackupImportResult(added: outcome.added, updated: outcome.updated,
                                  repositories: backup.repositories ?? [], sources: backup.sources ?? [],
                                  preferences: backup.preferences)
    }

    func eraseEverything() {
        for book in books { CoverStore.delete(named: book.coverFile) }
        books = []
        shelves = []
        updates = []
        yearlyGoal = 24
        saveNow()
    }

    // MARK: Demo

    /// Fills an empty library with made-up series for the `-PoyomiDemo` screenshots. Not offered to people:
    /// the series point at no real source.
    func loadDemoLibrary() {
        let sample = SampleLibrary.make()
        let existing = Set(shelves.map(\.name))
        shelves.append(contentsOf: sample.shelves.filter { !existing.contains($0.name) })
        books.append(contentsOf: sample.books)
        books.sort { $0.lastActivity > $1.lastActivity }
        scheduleSave()
    }
}

extension JSONEncoder {
    static var poyomi: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}

extension JSONDecoder {
    static var poyomi: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
