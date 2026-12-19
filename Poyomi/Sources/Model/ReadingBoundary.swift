import Foundation

/// Page IDs include the chapter so that appending a release doesn't reuse the previous one's image state.
struct ReadingLocation: Hashable {
    let chapter: Int
    let page: Int

    func nextToLoad(in chapters: [SourceChapter], pageCount: Int, enabled: Bool) -> Int? {
        guard enabled, pageCount > 0, page >= pageCount - 5,
              chapters.indices.contains(chapter), chapter < chapters.count - 1,
              chapters[chapter + 1].locked != true else { return nil }
        return chapter + 1
    }
}
