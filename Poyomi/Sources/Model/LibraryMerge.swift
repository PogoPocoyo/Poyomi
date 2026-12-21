import Foundation

/// What importing a backup changed, and what it asks to restore on the sources side.
struct BackupImportResult: Equatable {
    var added: Int
    var updated: Int
    var repositories: [String]
    var sources: [BackupSource]
    /// The backup's settings, applied by the caller after the library merge. Nil for backups older than version 4.
    var preferences: BackupPreferences? = nil

    /// The short line shown after an import, e.g. "Added 3 books, updated 2, reinstalling 4 sources."
    func summary(reinstalling count: Int) -> String {
        var parts: [String] = []
        if added > 0 { parts.append("added \(added) \(added == 1 ? "book" : "books")") }
        if updated > 0 { parts.append(added > 0 ? "updated \(updated)" : "updated \(updated) \(updated == 1 ? "book" : "books")") }
        if count > 0 { parts.append("reinstalling \(count) \(count == 1 ? "source" : "sources")") }
        let settings = preferences == nil ? "" : " Restored your settings."
        guard !parts.isEmpty else { return "Everything in that backup is already in your library." + settings }
        let text = parts.joined(separator: ", ")
        return text.prefix(1).uppercased() + String(text.dropFirst()) + "." + settings
    }
}

/// What restoring a backup's sources would change. Installing a source runs code from its repository, so the
/// import asks before doing it instead of reinstalling silently.
struct SourceRestorePlan: Equatable {
    /// Sources in the backup that aren't installed here, once each.
    var sources: [BackupSource]
    /// Repositories that would be added, including the ones those sources come from.
    var newRepositories: [String]

    init(_ result: BackupImportResult, installedKeys: Set<String>, knownRepositories: [String]) {
        var seenKeys = Set<String>()
        sources = result.sources.filter { !installedKeys.contains($0.key) && seenKeys.insert($0.key).inserted }
        var seenRepos = Set(knownRepositories)
        newRepositories = (result.repositories + sources.map(\.repository)).filter {
            Self.isRepositoryURL($0) && seenRepos.insert($0).inserted
        }
    }

    /// An http(s) URL with a host. `URL(string:)` alone isn't enough: since iOS 17 it percent-encodes
    /// spaces and accepts almost any text.
    static func isRepositoryURL(_ text: String) -> Bool {
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), let host = url.host else { return false }
        return (scheme == "https" || scheme == "http") && !host.isEmpty
    }

    var isEmpty: Bool { sources.isEmpty && newRepositories.isEmpty }

    var title: String {
        sources.isEmpty ? "Add the backup's repositories?"
            : "Reinstall \(sources.count) \(sources.count == 1 ? "source" : "sources")?"
    }

    /// Hosts the packages come from, so the person can tell where the code is downloaded from.
    var hosts: [String] {
        var seen = Set<String>()
        return (newRepositories + sources.map(\.repository)).compactMap { URL(string: $0)?.host }
            .filter { seen.insert($0).inserted }
    }

    func message(summary: String) -> String {
        var lines = [summary]
        if !sources.isEmpty {
            let names = sources.prefix(5).map(\.name).joined(separator: ", ")
            let more = sources.count > 5 ? " and \(sources.count - 5) more" : ""
            lines.append("The backup lists \(names)\(more).")
        }
        if !hosts.isEmpty { lines.append("They're downloaded from \(hosts.joined(separator: ", ")) and run inside Poyomi.") }
        return lines.joined(separator: "\n\n")
    }
}

/// Pure rules for merging a backup into an existing library, kept out of the store so they can be unit tested.
/// Importing never loses progress from either side: books already in the library are merged, not skipped.
enum LibraryMerge {
    struct Outcome {
        var books: [Book]
        var shelves: [Shelf]
        var updates: [UpdateEntry]
        var added: Int
        var updated: Int
    }

    /// Merges `incoming` into the current library contents. An incoming book matches a library book with the same id,
    /// or, for series, the same series on the same source (a backup made on another install has different ids).
    static func merge(books: [Book], shelves: [Shelf], updates: [UpdateEntry], with incoming: LibrarySnapshot) -> Outcome {
        var result = books
        var addedIDs = Set<UUID>()
        var changedIDs = Set<UUID>()
        // Incoming book id → the library book it ended up as, so its feed entries follow it.
        var idMap: [UUID: UUID] = [:]
        for book in incoming.books {
            if let index = matchIndex(for: book, in: result) {
                let merged = Self.merged(existing: result[index], incoming: book)
                if merged != result[index] { changedIDs.insert(merged.id) }
                result[index] = merged
                idMap[book.id] = merged.id
            } else {
                result.append(book)
                addedIDs.insert(book.id)
                idMap[book.id] = book.id
            }
        }
        result.sort { $0.dateAdded > $1.dateAdded }

        var mergedShelves = shelves
        var shelfIDs = Set(shelves.map(\.id))
        for shelf in incoming.shelves where shelfIDs.insert(shelf.id).inserted { mergedShelves.append(shelf) }

        // The library's own entry for a chapter wins (keeping whether it was seen). Entries for books that were
        // already here arrive as seen: they're history from the other install, not news, so importing an older
        // backup of this same library doesn't light up the updates badge again.
        let existingKeys = Set(updates.map { "\($0.bookID.uuidString)|\($0.chapterKey)" })
        let remapped: [UpdateEntry] = (incoming.updates ?? []).compactMap { entry in
            guard let target = idMap[entry.bookID],
                  !existingKeys.contains("\(target.uuidString)|\(entry.chapterKey)") else { return nil }
            var copy = entry
            copy.bookID = target
            if !addedIDs.contains(target) { copy.seen = true }
            return copy
        }
        let mergedUpdates = remapped.isEmpty ? updates : UpdateDiff.merge(updates, adding: remapped)

        // A book added and then matched again by a duplicate in the same backup counts once, as added.
        return Outcome(books: result, shelves: mergedShelves, updates: mergedUpdates,
                       added: addedIDs.count, updated: changedIDs.subtracting(addedIDs).count)
    }

    static func matchIndex(for book: Book, in books: [Book]) -> Int? {
        if let index = books.firstIndex(where: { $0.id == book.id }) { return index }
        guard let series = book.series else { return nil }
        return books.firstIndex { $0.series?.sourceKey == series.sourceKey && $0.series?.manga.key == series.manga.key }
    }

    /// One book from both sides. The library's copy keeps its id, title and choices; progress is combined.
    static func merged(existing: Book, incoming: Book) -> Book {
        var book = existing
        let incomingIsNewer = incoming.lastActivity > existing.lastActivity

        book.currentPage = max(existing.currentPage, incoming.currentPage)
        let sessions = appendingNew(existing.sessions, incoming.sessions)
        if sessions.count != existing.sessions.count { book.sessions = sessions.sorted { $0.date < $1.date } }
        let notes = appendingNew(existing.notes, incoming.notes)
        if notes.count != existing.notes.count { book.notes = notes.sorted { $0.date > $1.date } }
        book.shelfIDs = existing.shelfIDs + incoming.shelfIDs.filter { !existing.shelfIDs.contains($0) }
        book.isFavorite = existing.isFavorite || incoming.isFavorite
        if book.rating == 0 { book.rating = incoming.rating }
        book.dateAdded = min(existing.dateAdded, incoming.dateAdded)

        // The library's status wins, except that a book only marked "want to read" here adopts real progress.
        if existing.status == .wantToRead && incoming.status != .wantToRead {
            book.status = incoming.status
            book.dateStarted = incoming.dateStarted ?? existing.dateStarted
            book.dateFinished = incoming.dateFinished
        } else {
            book.dateStarted = existing.dateStarted ?? incoming.dateStarted
            if book.status == .finished && book.dateFinished == nil { book.dateFinished = incoming.dateFinished }
        }

        // Fill in details the library copy is missing.
        book.isbn = existing.isbn ?? incoming.isbn
        book.openLibraryKey = existing.openLibraryKey ?? incoming.openLibraryKey
        book.pageCount = existing.pageCount ?? incoming.pageCount
        book.publishYear = existing.publishYear ?? incoming.publishYear
        book.publisher = existing.publisher ?? incoming.publisher
        book.summary = existing.summary ?? incoming.summary
        if book.subjects.isEmpty { book.subjects = incoming.subjects }
        if book.coverFile == nil, let file = incoming.coverFile {
            book.coverFile = file
            book.coverTint = incoming.coverTint
        }

        switch (existing.series, incoming.series) {
        case let (mine?, theirs?):
            book.series = mergedSeries(existing: mine, incoming: theirs, incomingIsNewer: incomingIsNewer)
        case (nil, let theirs?):
            book.series = theirs
        default:
            break
        }
        return book
    }

    /// Read chapters are unioned; the reading position comes from whichever side was read more recently;
    /// the chapter list comes from whichever was checked more recently, and baselines are unioned so the
    /// next update check doesn't report chapters either side already knew about.
    static func mergedSeries(existing: SeriesLink, incoming: SeriesLink, incomingIsNewer: Bool) -> SeriesLink {
        var link = existing
        var read = Set(existing.readChapters)
        link.readChapters = existing.readChapters + incoming.readChapters.filter { read.insert($0).inserted }

        if incoming.lastChapterKey != nil && (incomingIsNewer || existing.lastChapterKey == nil) {
            link.lastChapterKey = incoming.lastChapterKey
            link.lastChapterTitle = incoming.lastChapterTitle
            link.lastPage = incoming.lastPage
        }

        let incomingListIsNewer = (incoming.lastChecked ?? .distantPast) > (existing.lastChecked ?? .distantPast)
        if incoming.chapters != nil && (incomingListIsNewer || existing.chapters == nil) {
            link.chapters = incoming.chapters
            link.chapterCount = incoming.chapterCount
            link.manga = incoming.manga
        } else if existing.chapters == nil {
            link.chapterCount = max(existing.chapterCount, incoming.chapterCount)
        }
        link.knownChapterKeys = unionKeys(existing.knownChapterKeys, incoming.knownChapterKeys)
        if incomingListIsNewer { link.lastChecked = incoming.lastChecked }

        link.chapterPreferences = existing.chapterPreferences ?? incoming.chapterPreferences
        link.readingMode = existing.readingMode ?? incoming.readingMode
        link.autoDownload = existing.autoDownload ?? incoming.autoDownload
        link.fitMode = existing.fitMode ?? incoming.fitMode
        link.cropBorders = existing.cropBorders ?? incoming.cropBorders
        link.upscale = existing.upscale ?? incoming.upscale
        return link
    }

    /// `nil` means "no baseline yet", so it only wins when both sides lack one.
    static func unionKeys(_ a: [String]?, _ b: [String]?) -> [String]? {
        guard let a else { return b }
        guard let b else { return a }
        var seen = Set(a)
        return a + b.filter { seen.insert($0).inserted }
    }

    private static func appendingNew<T: Identifiable>(_ base: [T], _ extra: [T]) -> [T] {
        var ids = Set(base.map(\.id))
        return base + extra.filter { ids.insert($0.id).inserted }
    }
}
