import Foundation

/// Filtering, searching and sorting the library, and the reading history, kept pure so they can be unit tested.
enum LibraryQuery {
    static func apply(_ books: [Book], filter: LibraryFilter, query: String, sort: LibrarySort,
                      downloaded: Set<UUID> = [], updates: [UpdateEntry] = []) -> [Book] {
        var result = books
        switch filter {
        case .all: break
        case .status(let status): result = result.filter { $0.status == status }
        case .unread: result = result.filter { ($0.series?.unreadCount ?? 0) > 0 }
        case .downloaded: result = result.filter { downloaded.contains($0.id) }
        case .favorites: result = result.filter(\.isFavorite)
        case .shelf(let id): result = result.filter { $0.shelfIDs.contains(id) }
        }
        let trimmed = query.trimmingCharacters(in: .whitespaces).lowercased()
        if !trimmed.isEmpty {
            result = result.filter { book in
                book.title.lowercased().contains(trimmed)
                    || book.authors.contains { $0.lowercased().contains(trimmed) }
                    || book.subjects.contains { $0.lowercased().contains(trimmed) }
                    || (book.series?.sourceName.lowercased().contains(trimmed) ?? false)
            }
        }
        switch sort {
        case .recent: result.sort { $0.lastActivity > $1.lastActivity }
        case .title: result.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case .author: result.sort { $0.authorLine.localizedCaseInsensitiveCompare($1.authorLine) == .orderedAscending }
        case .rating: result.sort { ($0.rating, $0.lastActivity) > ($1.rating, $1.lastActivity) }
        case .progress: result.sort { $0.progress > $1.progress }
        case .unread: result.sort { ($0.series?.unreadCount ?? 0, $0.lastActivity) > ($1.series?.unreadCount ?? 0, $1.lastActivity) }
        case .lastRead: result.sort { (lastRead($0) ?? .distantPast, $0.lastActivity) > (lastRead($1) ?? .distantPast, $1.lastActivity) }
        case .latestChapter:
            let found = latestUpdate(updates)
            result.sort { (latestChapter($0, found: found) ?? .distantPast) > (latestChapter($1, found: found) ?? .distantPast) }
        }
        return result
    }

    /// When a chapter of this series was last finished.
    static func lastRead(_ book: Book) -> Date? { book.sessions.map(\.date).max() }

    /// The newest chapter's date: from the source's upload dates, or when an update check found one.
    static func latestChapter(_ book: Book, found: [UUID: Date]) -> Date? {
        let uploaded = book.series?.chapters?.compactMap(\.uploadDate).max()
        switch (uploaded, found[book.id]) {
        case let (a?, b?): return max(a, b)
        case let (a?, nil): return a
        case let (nil, b?): return b
        default: return nil
        }
    }

    static func latestUpdate(_ updates: [UpdateEntry]) -> [UUID: Date] {
        var result: [UUID: Date] = [:]
        for entry in updates where entry.found > (result[entry.bookID] ?? .distantPast) { result[entry.bookID] = entry.found }
        return result
    }

    // MARK: History

    struct HistoryItem: Identifiable, Hashable {
        var id: UUID { session.id }
        let bookID: UUID
        let title: String
        let session: ReadingSession
    }

    /// Finished chapters across the library, newest first.
    static func history(_ books: [Book], limit: Int = 300) -> [HistoryItem] {
        books.flatMap { book in book.sessions.map { HistoryItem(bookID: book.id, title: book.title, session: $0) } }
            .sorted { $0.session.date > $1.session.date }
            .prefix(limit)
            .map { $0 }
    }

    struct HistoryDay: Identifiable, Hashable {
        var id: Date { day }
        let day: Date
        let items: [HistoryItem]
    }

    /// History grouped by calendar day, newest day first.
    static func historyByDay(_ items: [HistoryItem], calendar: Calendar = .current) -> [HistoryDay] {
        var groups: [Date: [HistoryItem]] = [:]
        for item in items { groups[calendar.startOfDay(for: item.session.date), default: []].append(item) }
        return groups.keys.sorted(by: >).map { HistoryDay(day: $0, items: groups[$0] ?? []) }
    }

    struct ContinueItem: Identifiable, Hashable {
        var id: UUID { bookID }
        let bookID: UUID
        let title: String
        let next: SourceChapter
        let unread: Int
    }

    /// Series being read with an unread chapter after the last one read, most recently read first.
    static func continueQueue(_ books: [Book]) -> [ContinueItem] {
        books.filter { $0.status == .reading }
            .sorted { (lastRead($0) ?? $0.lastActivity) > (lastRead($1) ?? $1.lastActivity) }
            .compactMap { book in
                guard let series = book.series, let next = nextChapter(series) else { return nil }
                return ContinueItem(bookID: book.id, title: book.title, next: next, unread: series.unreadCount)
            }
    }

    /// The first unread chapter after the last one opened, else the first unread chapter.
    static func nextChapter(_ series: SeriesLink) -> SourceChapter? {
        guard let chapters = series.chapters?.readingOrder, !chapters.isEmpty else { return nil }
        let read = Set(series.readChapters)
        if let last = series.lastChapterKey, let index = chapters.firstIndex(where: { $0.key == last }) {
            if !read.contains(last) { return chapters[index] }
            if let after = chapters[(index + 1)...].first(where: { !read.contains($0.key) }) { return after }
        }
        return chapters.first { !read.contains($0.key) }
    }
}
