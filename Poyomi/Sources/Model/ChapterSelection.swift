import Foundation

struct ChapterPreferences: Codable, Hashable {
    var hideDuplicates = true
    var preferredGroups: [String] = []

    static func normalized(_ group: String) -> String {
        group.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

/// Unnumbered specials stay separate. Never merge across languages, volumes or fractional numbers.
enum ChapterIdentity: Hashable {
    case numbered(Double?, Double, String)
    case individual(String)

    init(_ chapter: SourceChapter, grouping: Bool) {
        if grouping, let number = chapter.chapterNumber, number.isFinite {
            self = .numbered(chapter.volumeNumber, number, ChapterPreferences.normalized(chapter.language ?? ""))
        } else {
            self = .individual(chapter.key)
        }
    }
}

/// Choose a release in place of the first occurrence, keeping source order and the original keys for progress.
struct ChapterSelection {
    private(set) var chapters: [SourceChapter] = []
    private var aliases: [String: String] = [:]

    init(_ ordered: [SourceChapter], preferences: ChapterPreferences, local: Set<String> = [], pinned: String? = nil) {
        var ranks: [String: Int] = [:]
        for (index, name) in preferences.preferredGroups.enumerated().reversed() {
            ranks[ChapterPreferences.normalized(name)] = index
        }
        func score(_ c: SourceChapter) -> (Int, Int, Int, Int) {
            let rank = c.scanlators?.compactMap { ranks[ChapterPreferences.normalized($0)] }.min() ?? Int.max
            return (c.key == pinned ? 0 : 1, local.contains(c.key) ? 0 : 1, c.locked == true ? 1 : 0, rank)
        }
        var positions: [ChapterIdentity: Int] = [:]
        var seen = Set<String>()
        var members: [(String, Int)] = []
        for chapter in ordered where seen.insert(chapter.key).inserted {
            let identity = ChapterIdentity(chapter, grouping: preferences.hideDuplicates)
            if let index = positions[identity] {
                if score(chapter) < score(chapters[index]) { chapters[index] = chapter }
                members.append((chapter.key, index))
            } else {
                positions[identity] = chapters.count
                members.append((chapter.key, chapters.count))
                chapters.append(chapter)
            }
        }
        for (key, index) in members where key != chapters[index].key { aliases[key] = chapters[index].key }
    }

    func key(_ raw: String) -> String { aliases[raw] ?? raw }

    func readKeys(_ raw: [String]) -> Set<String> { Set(raw.map(key)) }

    func releases(of keys: [String]) -> Set<String> {
        let chosen = Set(keys.map(key))
        return chosen.union(aliases.compactMap { chosen.contains($0.value) ? $0.key : nil })
    }

    func newReleases(known: [String]?, read: [String]) -> [SourceChapter] {
        guard let known else { return [] }
        let excluded = readKeys(known).union(readKeys(read))
        return chapters.filter { !excluded.contains($0.key) }
    }
}

extension SeriesLink {
    var preferences: ChapterPreferences { chapterPreferences ?? ChapterPreferences() }

    var chapterTotals: (read: Int, total: Int) {
        guard let chapters else { return (readChapters.count, chapterCount) }
        var all = Set<ChapterIdentity>()
        var finished = Set<ChapterIdentity>()
        let read = Set(readChapters)
        let grouping = preferences.hideDuplicates
        for chapter in chapters {
            let id = ChapterIdentity(chapter, grouping: grouping)
            all.insert(id)
            if read.contains(chapter.key) { finished.insert(id) }
        }
        return (finished.count, all.count)
    }
}
