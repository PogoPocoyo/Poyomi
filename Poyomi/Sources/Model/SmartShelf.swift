import Foundation

/// A nil rule on Shelf denotes an ordinary, manually maintained shelf.
struct ShelfRule: Codable, Hashable {
    var status: ReadingStatus?
    var favouritesOnly = false
    var tag = ""
    var minimumUnread: Int?
    var maximumUnread: Int?
    var inactiveDays: Int?
    var minimumRating: Int?

    var valid: Bool {
        guard (minimumUnread ?? 0) <= (maximumUnread ?? Int.max) else { return false }
        return status != nil || favouritesOnly || !tag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || minimumUnread != nil || maximumUnread != nil || inactiveDays != nil || minimumRating != nil
    }

    func matches(_ book: Book, now: Date = Date()) -> Bool {
        if let status, book.status != status { return false }
        if favouritesOnly && !book.isFavorite { return false }
        if let minimumRating, book.rating < minimumRating { return false }
        if let inactiveDays {
            let days = Calendar.current.dateComponents([.day], from: book.lastActivity, to: now).day ?? 0
            if days < inactiveDays { return false }
        }
        let key = SourceTags.normalize(tag)
        if !key.isEmpty && !(book.series?.manga.tags ?? book.subjects).contains(where: { SourceTags.normalize($0) == key }) {
            return false
        }
        if minimumUnread != nil || maximumUnread != nil {
            guard let count = book.series?.unreadCount, count >= (minimumUnread ?? 0),
                  count <= (maximumUnread ?? Int.max) else { return false }
        }
        return true
    }
}

extension Shelf {
    func contains(_ book: Book) -> Bool {
        rule?.matches(book) ?? book.shelfIDs.contains(id)
    }
}
