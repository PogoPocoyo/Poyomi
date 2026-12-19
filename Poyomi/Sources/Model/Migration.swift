import Foundation

/// The outcome of moving a library series to another source, worked out before anything changes so the user can see
/// what carries over.
struct MigrationPlan: Equatable {
    /// The series as it will be stored, pointing at the new source.
    var link: SeriesLink
    /// Read chapters whose read state carries over.
    var mappedRead: Int
    /// Read chapters with no counterpart on the new source: their read state is lost.
    var unmappedRead: Int
    /// Chapters on the new source with no counterpart in the old chapter list.
    var newChapters: Int
}

/// Pure logic behind source migration. Chapter keys are source-specific, so chapters are matched by number (and
/// volume), falling back to titles, to carry reading progress from one source to another.
enum Migration {
    /// Sources parse chapter numbers into decimals; values this close count as equal.
    private static let tolerance = 0.0001

    /// Old chapter key → new chapter key. Matches by chapter number, requiring equal volumes only when both sides
    /// have one; falls back to equal normalized titles where either side has no number. Each new chapter is used at
    /// most once.
    static func mapChapters(from old: [SourceChapter], to new: [SourceChapter]) -> [String: String] {
        mapChapters(from: old, to: new, preferring: [])
    }

    /// `preferring` keys are matched first, so when duplicates compete for one new chapter (two scanlations of
    /// chapter 5 against one), the read one wins and its read state isn't lost.
    static func mapChapters(from old: [SourceChapter], to new: [SourceChapter], preferring: Set<String>) -> [String: String] {
        var mapping: [String: String] = [:]
        var used = Set<String>()
        let ordered = old.filter { preferring.contains($0.key) } + old.filter { !preferring.contains($0.key) }

        for chapter in ordered where mapping[chapter.key] == nil {
            guard let number = chapter.chapterNumber else { continue }
            let candidates = new.filter { candidate in
                guard !used.contains(candidate.key), let other = candidate.chapterNumber, same(other, number) else { return false }
                // Volumes only disagree when both sides state one; many sources leave them out.
                if let volume = chapter.volumeNumber, let otherVolume = candidate.volumeNumber { return same(volume, otherVolume) }
                return true
            }
            guard let best = bestCandidate(for: chapter, among: candidates) else { continue }
            mapping[chapter.key] = best.key
            used.insert(best.key)
        }

        // Titles only stand in for numbers where a number is missing, so a renumbered "Ch. 5" never matches by name.
        for chapter in ordered where mapping[chapter.key] == nil {
            let title = normalizedTitle(chapter)
            guard !title.isEmpty else { continue }
            let match = new.first { candidate in
                !used.contains(candidate.key)
                    && (chapter.chapterNumber == nil || candidate.chapterNumber == nil)
                    && normalizedTitle(candidate) == title
            }
            if let match {
                mapping[chapter.key] = match.key
                used.insert(match.key)
            }
        }
        return mapping
    }

    /// The series moved to `source`. `manga` must carry the new chapter list.
    static func migrated(_ series: SeriesLink, to source: InstalledSource, manga: SourceManga) -> SeriesLink {
        plan(series, to: source, manga: manga).link
    }

    /// The migrated series plus how much reading progress carried over.
    ///
    /// Read chapters map to their counterparts. Beyond that, new chapters numbered up to the highest chapter read are
    /// marked read too, so progress survives when numbers line up but keys don't; a counterpart of a chapter the
    /// reader deliberately left unread stays unread. The update baseline becomes every new chapter, so the next
    /// check doesn't report the whole series as new.
    static func plan(_ series: SeriesLink, to source: InstalledSource, manga: SourceManga, now: Date = Date()) -> MigrationPlan {
        let newList = manga.chapters ?? []
        let oldList = series.chapters ?? []
        let read = Set(series.readChapters)
        let mapping = mapChapters(from: oldList, to: newList, preferring: read)
        var oldByKey: [String: SourceChapter] = [:]
        for chapter in oldList where oldByKey[chapter.key] == nil { oldByKey[chapter.key] = chapter }

        var newRead = Set<String>()
        for key in read {
            if let mapped = mapping[key] { newRead.insert(mapped) }
        }
        let unreadTargets = Set(mapping.filter { !read.contains($0.key) }.values)
        if let highest = read.compactMap({ oldByKey[$0]?.chapterNumber }).max() {
            for chapter in newList {
                guard let number = chapter.chapterNumber, number <= highest + tolerance, !unreadTargets.contains(chapter.key) else { continue }
                newRead.insert(chapter.key)
            }
        }

        // A read chapter carries over when its counterpart, or any new chapter with its number, ends up read.
        let readNumbers = newList.filter { newRead.contains($0.key) }.compactMap(\.chapterNumber)
        var mappedRead = 0
        var unmappedRead = 0
        for key in read {
            let carried: Bool
            if let mapped = mapping[key] {
                carried = newRead.contains(mapped)
            } else if let number = oldByKey[key]?.chapterNumber {
                carried = readNumbers.contains { same($0, number) }
            } else {
                carried = false
            }
            if carried { mappedRead += 1 } else { unmappedRead += 1 }
        }

        var link = SeriesLink(sourceKey: source.key, sourceName: source.name, manga: manga.withoutChapters)
        link.chapterPreferences = series.chapterPreferences
        link.chapters = newList
        link.chapterCount = newList.count
        var seen = Set<String>()
        link.readChapters = newList.map(\.key).filter { newRead.contains($0) && seen.insert($0).inserted }

        if let oldKey = series.lastChapterKey {
            if let mapped = mapping[oldKey], let chapter = newList.first(where: { $0.key == mapped }) {
                link.lastChapterKey = chapter.key
                link.lastChapterTitle = chapter.displayTitle
                // Page counts differ between scans of different chapters; only an exact counterpart keeps the page.
                link.lastPage = series.lastPage
            } else if let number = oldByKey[oldKey]?.chapterNumber, let chapter = nearest(to: number, in: newList) {
                link.lastChapterKey = chapter.key
                link.lastChapterTitle = chapter.displayTitle
            }
        }

        link.knownChapterKeys = UpdateDiff.baseline(known: nil, fetched: newList)
        link.lastChecked = now
        link.readingMode = series.readingMode
        link.fitMode = series.fitMode
        link.cropBorders = series.cropBorders
        link.upscale = series.upscale
        link.autoDownload = series.autoDownload

        let newCount = Set(newList.map(\.key)).subtracting(mapping.values).count
        return MigrationPlan(link: link, mappedRead: mappedRead, unmappedRead: unmappedRead, newChapters: newCount)
    }

    /// "Ch. 1–245", or a plain count when the source doesn't number its chapters.
    static func rangeLabel(_ chapters: [SourceChapter]) -> String {
        let numbers = chapters.compactMap(\.chapterNumber)
        guard let low = numbers.min(), let high = numbers.max() else {
            return "\(chapters.count) \(chapters.count == 1 ? "chapter" : "chapters")"
        }
        return same(low, high) ? "Ch. \(format(low))" : "Ch. \(format(low))–\(format(high))"
    }

    // MARK: Helpers

    private static func same(_ a: Double, _ b: Double) -> Bool { abs(a - b) < tolerance }

    private static func format(_ value: Double) -> String {
        value.rounded() == value ? String(Int(value)) : String(format: "%.1f", value)
    }

    private static func normalizedTitle(_ chapter: SourceChapter) -> String {
        TitleMatch.normalize(chapter.title ?? "")
    }

    /// Among same-number candidates: a stated matching volume first, then an equal title, then the source's order.
    private static func bestCandidate(for chapter: SourceChapter, among candidates: [SourceChapter]) -> SourceChapter? {
        guard candidates.count > 1 else { return candidates.first }
        let title = normalizedTitle(chapter)
        func rank(_ candidate: SourceChapter) -> Int {
            var rank = 0
            // Candidates were already filtered to equal volumes where both sides have one.
            if chapter.volumeNumber != nil && candidate.volumeNumber != nil { rank += 2 }
            if !title.isEmpty && normalizedTitle(candidate) == title { rank += 1 }
            return rank
        }
        let top = candidates.map(rank).max() ?? 0
        return candidates.first { rank($0) == top }
    }

    /// The numbered chapter closest to `number`, the lower one on a tie.
    private static func nearest(to number: Double, in chapters: [SourceChapter]) -> SourceChapter? {
        var best: (chapter: SourceChapter, distance: Double, number: Double)?
        for chapter in chapters {
            guard let value = chapter.chapterNumber else { continue }
            let distance = abs(value - number)
            if let current = best {
                let closer = distance < current.distance - tolerance
                let tieLower = same(distance, current.distance) && value < current.number
                guard closer || tieLower else { continue }
            }
            best = (chapter, distance, value)
        }
        return best?.chapter
    }
}
