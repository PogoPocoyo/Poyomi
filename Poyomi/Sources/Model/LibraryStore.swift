import Foundation
import Observation
import SwiftUI

struct MonthPages: Identifiable, Hashable {
    let month: Int
    let pages: Int
    var id: Int { month }

    var label: String { Calendar.current.veryShortMonthSymbols[month - 1] }
}

struct DayActivity: Identifiable, Hashable {
    let date: Date
    let pages: Int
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

    @ObservationIgnored private var saveTask: Task<Void, Never>?
    /// The page reached in each series' current chapter, kept aside while reading so a page turn neither redraws
    /// every view that reads `books` nor re-encodes the library. Applied to `books` by `flushPositions()`, which runs
    /// before any other change, when the reader closes and when saving; included in every save.
    @ObservationIgnored private var pendingPages: [UUID: Int] = [:]
    /// Saves run one after another, so an older snapshot can never land after a newer one.
    @ObservationIgnored private let saveCounter = SaveCounter()
    @ObservationIgnored private let saveQueue = DispatchQueue(label: "Poyomi.LibraryStore.save", qos: .utility)
    @ObservationIgnored private let fileURL: URL

    init(fileName: String = "library.json") {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        fileURL = base.appendingPathComponent(fileName)
        load()
    }

    // MARK: Persistence

    var snapshot: LibrarySnapshot {
        var books = self.books
        for (id, page) in pendingPages {
            if let index = books.firstIndex(where: { $0.id == id }) { books[index].series?.lastPage = page }
        }
        return LibrarySnapshot(books: books, shelves: shelves, yearlyGoal: yearlyGoal, updates: updates)
    }

    /// Puts page positions noted while reading into `books`.
    func flushPositions() {
        guard !pendingPages.isEmpty else { return }
        let pending = pendingPages
        pendingPages = [:]
        for (id, page) in pending {
            if let index = books.firstIndex(where: { $0.id == id }), books[index].series?.lastPage != page {
                books[index].series?.lastPage = page
            }
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        do {
            let decoded = try JSONDecoder.poyomi.decode(LibrarySnapshot.self, from: data)
            books = decoded.books
            shelves = decoded.shelves
            yearlyGoal = decoded.yearlyGoal
            updates = decoded.updates ?? []
        } catch {
            // Keep the unreadable file aside instead of overwriting the user's data.
            let backup = fileURL.deletingPathExtension().appendingPathExtension("corrupt-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.copyItem(at: fileURL, to: backup)
        }
    }

    private func scheduleSave(after delay: Duration = .milliseconds(350)) {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.write(self.snapshot, wait: false)
        }
    }

    func saveNow() {
        saveTask?.cancel()
        flushPositions()
        write(snapshot, wait: true)
    }

    /// Encodes and writes a snapshot on the save queue. Each write is numbered, and one that a newer write has
    /// overtaken is skipped, so an older snapshot never replaces a newer file.
    private func write(_ snapshot: LibrarySnapshot, wait: Bool) {
        let generation = saveCounter.next()
        let counter = saveCounter
        let url = fileURL
        let work = {
            guard counter.isLatest(generation) else { return }
            if let data = try? JSONEncoder.poyomi.encode(snapshot) { try? data.write(to: url, options: .atomic) }
        }
        // Leaving the app: finish the write before returning.
        if wait { saveQueue.sync(execute: work) } else { saveQueue.async(execute: work) }
    }

    // MARK: Lookup

    func book(_ id: UUID) -> Book? { books.first { $0.id == id } }

    var reading: [Book] {
        // Each book's last activity walks its sessions, so it's worked out once per book rather than per comparison.
        books.filter { $0.status == .reading }.map { ($0, $0.lastActivity) }.sorted { $0.1 > $1.1 }.map(\.0)
    }

    var upNext: [Book] {
        books.filter { $0.status == .wantToRead }.sorted { $0.dateAdded > $1.dateAdded }
    }

    func books(on shelf: Shelf) -> [Book] { books.filter { shelf.contains($0) } }

    // MARK: Mutations

    func add(_ book: Book) {
        books.insert(book, at: 0)
        scheduleSave()
    }

    func update(_ id: UUID, _ change: (inout Book) -> Void) {
        flushPositions()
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
                if current.status == .finished { book.currentPage = 0; book.dateFinished = nil }
            case .finished:
                if book.dateStarted == nil { book.dateStarted = Date() }
                book.dateFinished = Date()
                if let total = book.pageCount, book.currentPage < total {
                    book.sessions.append(ReadingSession(date: Date(), startPage: book.currentPage, endPage: total, duration: 0))
                    book.currentPage = total
                }
            case .wantToRead:
                book.dateFinished = nil
            case .abandoned:
                break
            }
        }
        return status == .finished
    }

    /// Records progress up to `page`. Returns true if this completed the book.
    @discardableResult
    func logProgress(_ id: UUID, toPage page: Int, duration: TimeInterval = 0) -> Bool {
        guard let current = book(id) else { return false }
        let target = max(0, min(page, current.pageCount ?? Int.max))
        let reachedEnd = current.pageCount.map { target >= $0 && $0 > 0 } ?? false
        update(id) { book in
            if target != book.currentPage || duration > 0 {
                book.sessions.append(ReadingSession(date: Date(), startPage: book.currentPage, endPage: max(target, book.currentPage), duration: duration))
            }
            book.currentPage = target
            if book.status != .reading && !reachedEnd {
                book.status = .reading
                book.dateStarted = book.dateStarted ?? Date()
            }
            if reachedEnd && book.status != .finished {
                book.status = .finished
                book.dateFinished = Date()
            }
        }
        return reachedEnd && current.status != .finished
    }

    func deleteSession(_ sessionID: UUID, from bookID: UUID) {
        update(bookID) { $0.sessions.removeAll { $0.id == sessionID } }
    }

    func addNote(_ note: BookNote, to bookID: UUID) {
        update(bookID) { $0.notes.insert(note, at: 0) }
    }

    func deleteNote(_ noteID: UUID, from bookID: UUID) {
        update(bookID) { $0.notes.removeAll { $0.id == noteID } }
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
        book.publisher = source.name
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
                let selection = ChapterSelection(chapters.readingOrder, preferences: series.preferences)
                var keys = Set(selection.newReleases(known: series.knownChapterKeys, read: series.readChapters).map(\.key))
                let fresh = chapters.filter { keys.remove($0.key) != nil }
                found = UpdateDiff.entries(for: fresh, bookID: book.id, at: date)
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
            book.publisher = link.sourceName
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

    func setUpscale(_ upscale: Bool?, for bookID: UUID) {
        update(bookID) { $0.series?.upscale = upscale }
    }

    /// Series that remember their own fit, cropping or sharpening instead of following the global reader defaults.
    var readerOverrideCount: Int {
        books.filter { Self.hasReaderOverrides($0.series) }.count
    }

    private static func hasReaderOverrides(_ series: SeriesLink?) -> Bool {
        series?.fitMode != nil || series?.cropBorders != nil || series?.upscale != nil
    }

    /// Makes every series follow the global fit, cropping and sharpening again, with a single save.
    func resetReaderOverrides() {
        var changed = false
        for index in books.indices where Self.hasReaderOverrides(books[index].series) {
            books[index].series?.fitMode = nil
            books[index].series?.cropBorders = nil
            books[index].series?.upscale = nil
            changed = true
        }
        if changed { scheduleSave() }
    }

    func setChapterPreferences(_ preferences: ChapterPreferences, for bookID: UUID) {
        update(bookID) { $0.series?.chapterPreferences = preferences }
    }

    func setAutoDownload(_ enabled: Bool, for bookID: UUID) {
        update(bookID) { $0.series?.autoDownload = enabled }
    }

    func setReadingMode(_ mode: ReaderMode, for bookID: UUID) {
        update(bookID) { $0.series?.readingMode = mode }
    }

    func updatePosition(_ bookID: UUID, chapter: SourceChapter, page: Int) {
        guard let index = books.firstIndex(where: { $0.id == bookID }), let series = books[index].series else { return }
        // A page turn within the chapter already recorded: note it aside and save a little later.
        if series.lastChapterKey == chapter.key, books[index].status == .reading {
            if pendingPages[bookID] == nil && series.lastPage == page { return }
            pendingPages[bookID] = page
            scheduleSave(after: .seconds(2))
            return
        }
        pendingPages[bookID] = nil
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
        guard let link = book(bookID)?.series else { return }
        let releases = ChapterSelection(link.chapters ?? [], preferences: link.preferences).releases(of: [chapter.key])
        markUpdatesSeen(Set(updates.filter { $0.bookID == bookID && releases.contains($0.chapterKey) }.map(\.id)))
        update(bookID) { book in
            guard var series = book.series, releases.isDisjoint(with: series.readChapters) else { return }
            series.readChapters.append(chapter.key)
            book.series = series
            let pageCount = max(1, pages)
            book.sessions.append(ReadingSession(date: Date(), startPage: book.currentPage, endPage: book.currentPage + pageCount, duration: duration))
            book.currentPage += pageCount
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
                let releases = ChapterSelection(series.chapters ?? [], preferences: series.preferences).releases(of: keys)
                series.readChapters.removeAll { releases.contains($0) }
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

    func saveSmartShelf(_ shelf: Shelf) {
        guard shelf.rule?.valid == true else { return }
        if let index = shelves.firstIndex(where: { $0.id == shelf.id }) {
            shelves[index] = shelf
        } else {
            shelves.append(shelf)
        }
        scheduleSave()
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
        guard shelves.first(where: { $0.id == shelfID })?.rule == nil else { return }
        update(bookID) { book in
            if let i = book.shelfIDs.firstIndex(of: shelfID) { book.shelfIDs.remove(at: i) } else { book.shelfIDs.append(shelfID) }
        }
    }

    // MARK: Statistics

    private var calendar: Calendar { Calendar.current }

    func finishedBooks(in year: Int) -> [Book] {
        books.filter { book in
            guard book.status == .finished, let date = book.dateFinished else { return false }
            return calendar.component(.year, from: date) == year
        }.sorted { ($0.dateFinished ?? .distantPast) > ($1.dateFinished ?? .distantPast) }
    }

    func sessions(in year: Int) -> [ReadingSession] {
        books.flatMap(\.sessions).filter { calendar.component(.year, from: $0.date) == year }
    }

    func pagesByMonth(in year: Int) -> [MonthPages] {
        var totals = [Int](repeating: 0, count: 12)
        for session in sessions(in: year) {
            totals[calendar.component(.month, from: session.date) - 1] += session.pages
        }
        return totals.enumerated().map { MonthPages(month: $0.offset + 1, pages: $0.element) }
    }

    func recentActivity(days: Int = 7) -> [DayActivity] {
        let calendar = self.calendar
        let today = calendar.startOfDay(for: Date())
        guard let first = calendar.date(byAdding: .day, value: -(days - 1), to: today) else { return [] }
        // One pass over every session, totalled by day, instead of one pass per day.
        var totals: [Date: (pages: Int, duration: TimeInterval)] = [:]
        for book in books {
            for session in book.sessions where session.date >= first {
                let day = calendar.startOfDay(for: session.date)
                totals[day, default: (0, 0)].pages += session.pages
                totals[day, default: (0, 0)].duration += session.duration
            }
        }
        return (0..<days).reversed().compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { return nil }
            let total = totals[day] ?? (0, 0)
            return DayActivity(date: day, pages: total.pages, minutes: Int(total.duration / 60))
        }
    }

    var currentStreak: Int {
        let days = Set(books.flatMap(\.sessions).filter { $0.pages > 0 || $0.duration > 0 }.map { calendar.startOfDay(for: $0.date) })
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

    func count(_ status: ReadingStatus) -> Int { books.filter { $0.status == status }.count }

    // MARK: Backup

    /// Merges a backup (any version, or a bare library file) into the library. Books already here, by id or as the
    /// same series on the same source, are merged so progress from both sides is kept (see `LibraryMerge`).
    /// The result carries the backup's repositories, sources and settings; reinstalling sources is up to `SourceManager`,
    /// applying settings up to the caller.
    @discardableResult
    func importBackup(_ data: Data) throws -> BackupImportResult {
        let backup = try LibraryBackup.decode(data)
        let outcome = LibraryMerge.merge(books: books, shelves: shelves, updates: updates, with: backup.library)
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

    // MARK: Samples

    func loadSamples() {
        let sample = SampleLibrary.make()
        let existing = Set(shelves.map(\.name))
        shelves.append(contentsOf: sample.shelves.filter { !existing.contains($0.name) })
        books.append(contentsOf: sample.books)
        books.sort { $0.lastActivity > $1.lastActivity }
        scheduleSave()
        Task { await fetchMissingCovers() }
    }

    /// Looks up artwork for books that don't have a cover yet (e.g. samples, or books from older versions or backups).
    func fetchMissingCovers() async {
        let targets = books.filter { $0.coverFile == nil && $0.series == nil }.map { ($0.id, $0.title, $0.authors.first ?? "", $0.isbn) }
        await withTaskGroup(of: (UUID, Data?).self) { group in
            for (id, title, author, isbn) in targets {
                group.addTask {
                    var result: CatalogBook?
                    if let isbn { result = try? await OpenLibrary.lookup(isbn: isbn) }
                    if result?.coverID == nil {
                        result = (try? await OpenLibrary.search("\(title) \(author)", limit: 3))?.first { $0.coverID != nil }
                    }
                    guard let coverID = result?.coverID else { return (id, nil) }
                    return (id, await OpenLibrary.coverData(id: coverID))
                }
            }
            for await (id, data) in group {
                if let data, book(id)?.coverFile == nil { setCover(data, for: id) }
            }
        }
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

/// Numbers saves, so a save queue can skip a write that a newer one has overtaken.
final class SaveCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var latest = 0

    func next() -> Int {
        lock.lock(); defer { lock.unlock() }
        latest += 1
        return latest
    }

    func isLatest(_ generation: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return generation == latest
    }
}
