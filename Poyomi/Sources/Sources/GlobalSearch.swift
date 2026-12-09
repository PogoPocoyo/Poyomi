import Foundation
import Observation

/// Searches every eligible installed source for one query, optionally narrowed to tags. The engine runs one job at a time, so each source gets its
/// own task: results arrive source by source as each search finishes instead of all at once at the end.
@MainActor
@Observable
final class GlobalSearchModel {
    enum SourceState: Equatable {
        case searching
        case results([SourceManga])
        case empty
        case failed(String)
        /// A bot check; the URL is the site to open so the user can pass it.
        case challenge(URL)
        /// The source can't search for the chosen tags (it doesn't have one of them, or can't leave one out).
        case unsupported

        var needsRetry: Bool {
            switch self {
            case .failed, .challenge: true
            case .searching, .results, .empty, .unsupported: false
            }
        }
    }

    /// The trimmed query the current states belong to; empty when cleared.
    private(set) var query = ""
    /// The tags searches are narrowed to. Changing them with `setTags` searches again.
    private(set) var tags: TagSelection
    /// The tags the current states belong to.
    @ObservationIgnored private var searchedTags = TagSelection()
    /// Every tag the searched sources offer, for the tag picker; filled by `loadTagCatalog`.
    private(set) var tagCatalog: [TagOption] = []
    private(set) var tagCatalogLoaded = false
    /// Per source key. A missing key means not searched yet (or interrupted by leaving the screen).
    private(set) var states: [String: SourceState] = [:]
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var debounce: Task<Void, Never>?
    /// Sources never searched, e.g. the one a series is being migrated away from.
    let excludedSourceKeys: Set<String>

    init(excluding excludedSourceKeys: Set<String> = [], tags: TagSelection = TagSelection()) {
        self.excludedSourceKeys = excludedSourceKeys
        self.tags = tags
    }

    /// Nothing to search for: no text and no tags.
    var isIdle: Bool { query.isEmpty && searchedTags.isEmpty }

    /// Narrows the search to new tags and searches again with the text currently in the field.
    func setTags(_ selection: TagSelection, text: String, sources: SourceManager) {
        guard selection != tags else { return }
        tags = selection
        run(query: text, sources: sources)
    }

    /// Gathers the tags every searched source offers. Metadata is usually cached already, so this is quick.
    func loadTagCatalog(sources: SourceManager) async {
        var perSource: [[TagFilter]] = []
        for source in searchedSources(sources) {
            let filters = await sources.tagFilters(for: source)
            if Task.isCancelled { return }
            perSource.append(filters)
        }
        tagCatalog = SourceTags.catalog(perSource)
        tagCatalogLoaded = true
    }

    /// Sources global search covers: the selected source first, then install order. 18+ sources only when the user
    /// enabled them, matching the source catalog's filter.
    static func eligibleSources(_ sources: SourceManager) -> [InstalledSource] {
        var visible = sources.installed.filter { sources.showAdultSources || $0.contentRating < 2 }
        if let selected = sources.selectedSourceKey, let index = visible.firstIndex(where: { $0.key == selected }) {
            visible.insert(visible.remove(at: index), at: 0)
        }
        return visible
    }

    /// The sources this model searches: the eligible ones minus the excluded ones.
    func searchedSources(_ sources: SourceManager) -> [InstalledSource] {
        Self.eligibleSources(sources).filter { !excludedSourceKeys.contains($0.key) }
    }

    /// Searches once typing pauses; clearing the text clears results at once.
    func schedule(query text: String, sources: SourceManager) {
        debounce?.cancel()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !tags.isEmpty else {
            clear()
            return
        }
        // Back to the current query (e.g. a space typed and removed): resume any source paused meanwhile instead of
        // leaving it on a placeholder with no search behind it.
        // Text cleared with tags still chosen: browse the tags right away.
        guard trimmed != query, !trimmed.isEmpty else {
            run(query: trimmed, sources: sources)
            return
        }
        debounce = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.run(query: trimmed, sources: sources)
        }
    }

    /// Searches every eligible source. A new query cancels everything in flight. The same query again only starts the
    /// sources without an answer (and, with `retryFailures`, the ones that failed), so returning to the screen or
    /// pressing Search twice doesn't queue the same work on the engine again.
    func run(query text: String, sources: SourceManager, retryFailures: Bool = false) {
        debounce?.cancel()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !tags.isEmpty else {
            clear()
            return
        }
        if trimmed != query || tags != searchedTags {
            cancelTasks()
            query = trimmed
            searchedTags = tags
            states = [:]
        }
        let eligible = searchedSources(sources)
        // Forget sources removed (or hidden as 18+) since the last run.
        let keys = Set(eligible.map(\.key))
        states = states.filter { keys.contains($0.key) }
        for source in eligible {
            if let state = states[source.key] {
                if retryFailures && state.needsRetry { start(source, sources: sources) }
            } else {
                start(source, sources: sources)
            }
        }
    }

    /// Whether any source is still answering, for the search field's pulsing glyph.
    var isSearching: Bool { states.values.contains(.searching) }

    /// The search button or a tapped suggestion: search now, retry failures, and remember the query.
    func submit(_ text: String, sources: SourceManager) {
        run(query: text, sources: sources, retryFailures: true)
        AppSettings.rememberSourceSearch(text)
    }

    func retry(_ source: InstalledSource, sources: SourceManager) {
        guard !isIdle else { return }
        start(source, sources: sources)
    }

    /// Stops in-flight searches so the engine is free for the screen pushed on top; `run` with the same query resumes
    /// the sources that hadn't answered. Swift tasks only: queued engine jobs are skipped, other screens' jobs untouched.
    func suspend() {
        debounce?.cancel()
        cancelTasks()
        states = states.filter { $0.value != .searching }
    }

    func clear() {
        debounce?.cancel()
        cancelTasks()
        query = ""
        searchedTags = TagSelection()
        states = [:]
    }

    private func cancelTasks() {
        for task in tasks.values { task.cancel() }
        tasks = [:]
    }

    private func start(_ source: InstalledSource, sources: SourceManager) {
        let key = source.key
        let query = self.query
        let tags = searchedTags
        tasks[key]?.cancel()
        states[key] = .searching
        tasks[key] = Task { [weak self] in
            let state: SourceState
            do {
                var filters: [JSONValue] = []
                if !tags.isEmpty {
                    guard let values = SourceTags.values(for: tags, in: await sources.tagFilters(for: source)) else {
                        guard let self, !Task.isCancelled, self.query == query, self.searchedTags == tags else { return }
                        self.states[key] = .unsupported
                        self.tasks[key] = nil
                        return
                    }
                    filters = values
                }
                let page = try await sources.search(source, query: query, filters: filters, page: 1)
                let entries = TitleMatch.exactMatchesFirst(page.entries, query: query, title: { $0.title })
                state = entries.isEmpty ? .empty : .results(entries)
            } catch is CancellationError {
                return
            } catch {
                if let site = (error as? SourceError)?.challengeSite {
                    state = .challenge(site)
                } else {
                    state = .failed(error.localizedDescription)
                }
            }
            // A cancelled task must not overwrite the state of the search that replaced it.
            guard let self, !Task.isCancelled, self.query == query, self.searchedTags == tags else { return }
            self.states[key] = state
            self.tasks[key] = nil
        }
    }
}
