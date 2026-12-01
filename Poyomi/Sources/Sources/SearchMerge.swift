import Foundation

/// One title as global search shows it: the same series found on several sources is a single row, and tapping it lets
/// the user pick which source to open.
struct MergedResult: Identifiable, Hashable {
    /// One source's copy of the title.
    struct Entry: Hashable {
        let source: InstalledSource
        let manga: SourceManga
    }

    /// The normalized title, or a per-source key for titles that normalize to nothing.
    let id: String
    let title: String
    /// One per source, in source priority order (the selected source first).
    let entries: [Entry]

    /// The entry whose cover the row shows: the first one that has a cover.
    var coverEntry: Entry {
        entries.first { !($0.manga.cover ?? "").isEmpty } ?? entries[0]
    }

    /// Authors and artists from the first entry that lists any.
    var creators: [String] {
        entries.first { !$0.manga.creators.isEmpty }?.manga.creators ?? []
    }

    /// Publication status from the first entry that states one.
    var statusLabel: String? {
        entries.first { $0.manga.statusLabel != nil }?.manga.statusLabel
    }
}

enum SearchMerge {
    /// Groups every source's results by normalized title. `perSource` comes in source priority order, each list in that
    /// source's own ranking. A source counts once per group, with its best-ranked entry. Rows: an exact match for the
    /// query first, then the best rank any source gave the title, then titles found on more sources, then by title.
    static func merge(_ perSource: [(InstalledSource, [SourceManga])], query: String) -> [MergedResult] {
        struct Group {
            var title: String
            var entries: [MergedResult.Entry]
            var bestRank: Int
        }

        var groups: [String: Group] = [:]
        var order: [String] = []
        for (source, results) in perSource {
            for (rank, manga) in results.enumerated() {
                let normalized = TitleMatch.normalize(manga.title)
                // A title of only punctuation can't be compared, so it stays on its own.
                let key = normalized.isEmpty ? "\(source.key)|\(manga.key)" : normalized
                if var group = groups[key] {
                    guard !group.entries.contains(where: { $0.source.key == source.key }) else { continue }
                    group.entries.append(MergedResult.Entry(source: source, manga: manga))
                    group.bestRank = min(group.bestRank, rank)
                    groups[key] = group
                } else {
                    groups[key] = Group(title: manga.title, entries: [MergedResult.Entry(source: source, manga: manga)], bestRank: rank)
                    order.append(key)
                }
            }
        }

        let target = TitleMatch.normalize(query)
        let ranked = order.compactMap { key in groups[key].map { (key: key, group: $0) } }
        return ranked.sorted { a, b in
            let aExact = !target.isEmpty && a.key == target
            let bExact = !target.isEmpty && b.key == target
            if aExact != bExact { return aExact }
            if a.group.bestRank != b.group.bestRank { return a.group.bestRank < b.group.bestRank }
            if a.group.entries.count != b.group.entries.count { return a.group.entries.count > b.group.entries.count }
            return a.key < b.key
        }
        .map { MergedResult(id: $0.key, title: $0.group.title, entries: $0.group.entries) }
    }
}
