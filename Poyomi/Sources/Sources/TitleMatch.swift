import Foundation

/// Fuzzy title comparison shared by global search and source migration. Sources spell the same series differently
/// ("One Piece (Official)", "ONE PIECE", "One Piece [Colored]"), so titles are compared in a normalized form.
enum TitleMatch {
    /// Bonus for one title being the other plus more words ("One Piece" vs "One Piece: Film Red").
    static let prefixBonus = 0.1

    private static let brackets: [Character: Character] = ["(": ")", "[": "]", "{": "}", "【": "】", "「": "」"]

    /// Lowercased, diacritics and full-width forms folded, bracketed asides dropped, punctuation turned into spaces
    /// and runs of spaces collapsed: "Pokémon Adventures (Official)" → "pokemon adventures".
    static func normalize(_ title: String) -> String {
        let folded = title.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).lowercased()
        let stripped = removingBracketed(folded)
        // A title that is entirely bracketed ("[Oshi no Ko]") keeps its words.
        let base = stripped.contains(where: { $0.isLetter || $0.isNumber }) ? stripped : folded
        var output = ""
        for character in base {
            // "Journey's" and "Journeys" should match, so apostrophes vanish instead of splitting the word.
            if character == "'" || character == "’" { continue }
            output.append(character.isLetter || character.isNumber ? character : " ")
        }
        return output.split(separator: " ").joined(separator: " ")
    }

    /// Similarity in 0...1: 1 only for equal normalized titles, otherwise word-set Jaccard plus a small bonus when one
    /// title starts with the other, capped below 1.
    static func score(_ a: String, _ b: String) -> Double {
        let left = normalize(a)
        let right = normalize(b)
        guard !left.isEmpty, !right.isEmpty else { return 0 }
        if left == right { return 1 }
        let leftWords = Set(left.split(separator: " "))
        let rightWords = Set(right.split(separator: " "))
        let union = leftWords.union(rightWords).count
        let jaccard = union == 0 ? 0 : Double(leftWords.intersection(rightWords).count) / Double(union)
        // Whole-word prefix only, so "one" doesn't count as a prefix of "onepunch man".
        let prefix = left.hasPrefix(right + " ") || right.hasPrefix(left + " ") ? prefixBonus : 0
        return min(0.99, jaccard + prefix)
    }

    /// Keeps the source's own order but moves exact normalized matches for `query` to the front.
    static func exactMatchesFirst<T>(_ items: [T], query: String, title: (T) -> String) -> [T] {
        let target = normalize(query)
        guard !target.isEmpty else { return items }
        var exact: [T] = []
        var rest: [T] = []
        for item in items {
            if normalize(title(item)) == target { exact.append(item) } else { rest.append(item) }
        }
        return exact + rest
    }

    /// Drops text inside matching brackets. An unclosed bracket leaves the text as it was rather than eating the rest.
    private static func removingBracketed(_ text: String) -> String {
        var output = ""
        var closers: [Character] = []
        for character in text {
            if let closer = brackets[character] {
                closers.append(closer)
                output.append(" ")
            } else if let expected = closers.last, character == expected {
                closers.removeLast()
            } else if closers.isEmpty {
                output.append(character)
            }
        }
        return closers.isEmpty ? output : text
    }
}
