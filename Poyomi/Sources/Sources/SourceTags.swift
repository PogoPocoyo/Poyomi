import Foundation

/// A source's genre or tag filter, read from the filters the engine reports in the source's metadata (its filters.json
/// plus any dynamic ones). Only filters that pick from a list of names count: multi-selects, and single selects.
struct TagFilter: Equatable, Hashable {
    enum Kind: Equatable, Hashable { case multiSelect, select }

    struct Option: Equatable, Hashable {
        /// The name the source shows, e.g. "Romance".
        var name: String
        /// What the source expects back in its search filters: its id for the option, else the name.
        var value: String
    }

    var id: String
    var title: String?
    var kind: Kind
    /// Whether the source can search for titles without a tag (multi-selects only).
    var canExclude: Bool
    var options: [Option]
}

/// The tags a search is narrowed to. Names are kept as the user picked them; matching ignores case, accents and
/// punctuation, so "Sci-Fi" from one source matches "Sci fi" from another.
struct TagSelection: Equatable, Hashable {
    var included: [String] = []
    var excluded: [String] = []

    var isEmpty: Bool { included.isEmpty && excluded.isEmpty }
    var count: Int { included.count + excluded.count }

    enum State { case off, included, excluded }

    func state(of tag: String) -> State {
        let key = SourceTags.normalize(tag)
        if included.contains(where: { SourceTags.normalize($0) == key }) { return .included }
        if excluded.contains(where: { SourceTags.normalize($0) == key }) { return .excluded }
        return .off
    }

    /// Off becomes included; included or excluded becomes off.
    mutating func toggle(_ tag: String) {
        let wasOff = state(of: tag) == .off
        remove(tag)
        if wasOff { included.append(tag) }
    }

    mutating func exclude(_ tag: String) {
        remove(tag)
        excluded.append(tag)
    }

    mutating func remove(_ tag: String) {
        let key = SourceTags.normalize(tag)
        included.removeAll { SourceTags.normalize($0) == key }
        excluded.removeAll { SourceTags.normalize($0) == key }
    }

    /// "Romance, Comedy, not Horror", for titles and accessibility.
    var summary: String {
        ListFormatter.localizedString(byJoining: included + excluded.map { "not \($0)" })
    }
}

/// One tag offered in the tag picker, gathered from every searched source.
struct TagOption: Identifiable, Equatable, Hashable {
    var name: String
    /// How many searched sources offer the tag; the most widely offered tags are suggested first.
    var sourceCount: Int
    var canExclude: Bool
    var id: String { SourceTags.normalize(name) }
}

enum SourceTags {
    /// Case, accents, width and everything but letters and digits are ignored: "Sci-Fi", "sci fi" and "SCI·FI" match.
    static func normalize(_ tag: String) -> String {
        let folded = tag.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).lowercased()
        return String(String.UnicodeScalarView(folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }))
    }

    /// Option names that mean "no filter" in a single select ("All", "Any") rather than a tag.
    private static let placeholders: Set<String> = ["", "all", "any", "none", "allgenres", "alltags", "everything"]
    /// Words that mark an unflagged multi-select as a list of tags, for sources that don't set `is_genre`.
    private static let tagWords = ["genre", "tag", "theme", "categor", "demographic"]

    /// The genre filters among a source's filters. Filters the source marks as genres win; without any, multi-selects
    /// whose id or title reads like a list of tags are used instead.
    static func filters(from raw: [JSONValue]) -> [TagFilter] {
        var flagged: [TagFilter] = []
        var guessed: [TagFilter] = []
        for value in raw {
            guard case .object(let object) = value,
                  let type = object["type"]?.stringValue?.lowercased().replacingOccurrences(of: "_", with: "-"),
                  let names = object["options"]?.stringArray, !names.isEmpty else { continue }
            // Aidoku sources may leave out a filter's id; the app then sends its title as the id.
            let id = [object["id"]?.stringValue, object["title"]?.stringValue].compactMap { $0 }.first { !$0.isEmpty } ?? ""
            let kind: TagFilter.Kind
            switch type {
            case "multi-select", "multiselect": kind = .multiSelect
            case "select": kind = .select
            default: continue
            }
            let ids = (object["ids"] ?? object["option_ids"])?.stringArray
            let values = (ids?.count == names.count) ? ids! : names
            var options: [TagFilter.Option] = []
            var seen = Set<String>()
            for (name, value) in zip(names, values) {
                let key = normalize(name)
                guard !placeholders.contains(key), seen.insert(key).inserted else { continue }
                options.append(TagFilter.Option(name: name.trimmingCharacters(in: .whitespacesAndNewlines), value: value))
            }
            guard !options.isEmpty else { continue }
            let title = object["title"]?.stringValue
            let canExclude = kind == .multiSelect && (object["can_exclude"]?.boolValue ?? object["canExclude"]?.boolValue ?? false)
            let filter = TagFilter(id: id, title: title, kind: kind, canExclude: canExclude, options: options)
            if object["is_genre"]?.boolValue ?? object["isGenre"]?.boolValue ?? false {
                flagged.append(filter)
            } else if kind == .multiSelect {
                let label = (id + " " + (title ?? "")).lowercased()
                if tagWords.contains(where: label.contains) { guessed.append(filter) }
            }
        }
        return flagged.isEmpty ? guessed : flagged
    }

    /// Every tag the filters offer, once each, in the source's order.
    static func tags(in filters: [TagFilter]) -> [String] {
        var seen = Set<String>()
        return filters.flatMap(\.options).map(\.name).filter { seen.insert(normalize($0)).inserted }
    }

    /// Whether the filters can search for every tag in the selection.
    static func supports(_ selection: TagSelection, in filters: [TagFilter]) -> Bool {
        values(for: selection, in: filters) != nil
    }

    /// The search filter values for a selection, in the engine's `FilterValue` JSON. Empty for an empty selection; nil
    /// when the source has no way to ask for one of the tags (missing, two tags in one single select, or an exclusion
    /// the source can't do).
    static func values(for selection: TagSelection, in filters: [TagFilter]) -> [JSONValue]? {
        if selection.isEmpty { return [] }
        // Per filter index: the values included and excluded (multi-selects) or the one value chosen (selects).
        var included: [Int: [String]] = [:]
        var excluded: [Int: [String]] = [:]
        var chosen: [Int: String] = [:]

        func find(_ tag: String, where allowed: (TagFilter) -> Bool) -> (Int, TagFilter.Option)? {
            let key = normalize(tag)
            // Multi-selects first, so a tag both kinds offer leaves the single select free for another tag.
            let order = filters.indices.sorted { (filters[$0].kind == .multiSelect ? 0 : 1) < (filters[$1].kind == .multiSelect ? 0 : 1) }
            for index in order where allowed(filters[index]) {
                if let option = filters[index].options.first(where: { normalize($0.name) == key }) { return (index, option) }
            }
            return nil
        }

        for tag in selection.included {
            guard let match = find(tag, where: { _ in true }) else { return nil }
            let (index, option) = match
            switch filters[index].kind {
            case .multiSelect:
                included[index, default: []].append(option.value)
            case .select:
                if let already = chosen[index], already != option.value { return nil }
                chosen[index] = option.value
            }
        }
        for tag in selection.excluded {
            guard let match = find(tag, where: { $0.kind == .multiSelect && $0.canExclude }) else { return nil }
            excluded[match.0, default: []].append(match.1.value)
        }

        var result: [JSONValue] = []
        for index in filters.indices {
            let filter = filters[index]
            switch filter.kind {
            case .multiSelect:
                let inc = included[index] ?? [], exc = excluded[index] ?? []
                guard !inc.isEmpty || !exc.isEmpty else { continue }
                result.append(.object(["MultiSelect": .object([
                    "id": .string(filter.id),
                    "included": .array(inc.map { JSONValue.string($0) }),
                    "excluded": .array(exc.map { JSONValue.string($0) }),
                ])]))
            case .select:
                guard let value = chosen[index] else { continue }
                result.append(.object(["Select": .object(["id": .string(filter.id), "value": .string(value)])]))
            }
        }
        return result
    }

    /// The union of several sources' tags, most widely offered first, then alphabetical. The first source to offer a
    /// tag (sources come in priority order) decides its spelling.
    static func catalog(_ perSource: [[TagFilter]]) -> [TagOption] {
        var options: [String: TagOption] = [:]
        var order: [String] = []
        for filters in perSource {
            var seenHere = Set<String>()
            for filter in filters {
                for option in filter.options {
                    let key = normalize(option.name)
                    guard !key.isEmpty, seenHere.insert(key).inserted else {
                        if filter.canExclude { options[key]?.canExclude = true }
                        continue
                    }
                    if var existing = options[key] {
                        existing.sourceCount += 1
                        existing.canExclude = existing.canExclude || filter.canExclude
                        options[key] = existing
                    } else {
                        options[key] = TagOption(name: option.name, sourceCount: 1, canExclude: filter.canExclude)
                        order.append(key)
                    }
                }
            }
        }
        return order.compactMap { options[$0] }.sorted { a, b in
            if a.sourceCount != b.sourceCount { return a.sourceCount > b.sourceCount }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }
}

extension JSONValue {
    var stringValue: String? {
        switch self {
        case .string(let value): value
        case .number(let value): value.rounded() == value && abs(value) < 9_007_199_254_740_992 ? String(Int64(value)) : String(value)
        default: nil
        }
    }

    var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    var stringArray: [String]? {
        guard case .array(let values) = self else { return nil }
        return values.compactMap(\.stringValue)
    }
}
