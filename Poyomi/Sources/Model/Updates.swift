import Foundation

/// Pure logic behind new-chapter detection and the updates feed, kept free of UI and networking so it can be unit tested.
enum UpdateDiff {
    /// The most entries the updates feed keeps.
    static let feedLimit = 200

    /// Chapters in `fetched` that aren't in the baseline, in the order the source listed them.
    /// Returns `nil` when there's no baseline yet: the caller records one and reports nothing,
    /// so adding a series (or upgrading from a build without baselines) never floods the feed.
    static func newChapters(known: [String]?, fetched: [SourceChapter]) -> [SourceChapter]? {
        guard let known else { return nil }
        let set = Set(known)
        var seen = Set<String>()
        return fetched.filter { set.contains($0.key) == false && seen.insert($0.key).inserted }
    }

    /// The baseline to store after a check: everything known before plus everything fetched now.
    /// Keys that disappeared from the source are kept, so a chapter that is pulled and re-uploaded isn't reported twice.
    static func baseline(known: [String]?, fetched: [SourceChapter]) -> [String] {
        var keys = known ?? []
        var set = Set(keys)
        for chapter in fetched where set.insert(chapter.key).inserted { keys.append(chapter.key) }
        return keys
    }

    /// Adds entries to the feed, newest first, dropping duplicates of the same chapter and trimming to `limit`.
    static func merge(_ existing: [UpdateEntry], adding new: [UpdateEntry], limit: Int = feedLimit) -> [UpdateEntry] {
        var seen = Set<String>()
        let combined = (new + existing).sorted { $0.found > $1.found }
        var result: [UpdateEntry] = []
        for entry in combined where seen.insert("\(entry.bookID.uuidString)|\(entry.chapterKey)").inserted {
            result.append(entry)
            if result.count == limit { break }
        }
        return result
    }

    /// Builds feed entries for newly found chapters. Entries within one check share a timestamp but keep
    /// the source's order by being nudged apart by a millisecond each.
    static func entries(for chapters: [SourceChapter], bookID: UUID, at date: Date) -> [UpdateEntry] {
        chapters.enumerated().map { offset, chapter in
            UpdateEntry(bookID: bookID, chapterKey: chapter.key, chapterTitle: chapter.displayTitle,
                        found: date.addingTimeInterval(-Double(offset) / 1000))
        }
    }
}
