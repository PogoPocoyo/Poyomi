import SwiftUI

/// The pushed "Search everywhere" screen (Discover's "Search in all sources" row, a series' "Find on another source").
/// The tab bar's search sheet shows the same `GlobalSearchResults` under its own field.
struct GlobalSearchView: View {
    @Environment(SourceManager.self) private var sources
    @State private var model = GlobalSearchModel()
    @State private var query: String
    @State private var didAppear = false
    @FocusState private var searchFocused: Bool

    init(query: String) {
        _query = State(initialValue: query)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ScreenHeader(eyebrow: "All sources", title: "Search everywhere", tint: Theme.ember)
                    .padding(.horizontal, 20)
                SearchField(prompt: "Search all sources", text: $query, tint: Theme.ember, isLoading: model.isSearching,
                            focus: $searchFocused, onSubmit: { model.submit(query, sources: sources) },
                            onClear: { searchFocused = true })
                    .padding(.horizontal, 20)
                GlobalSearchResults(model: model, query: $query)
                    .padding(.top, 8)
            }
            .padding(.bottom, 60)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .background(AmbientBackground(tint: Theme.ember))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .onAppear {
            guard !didAppear else { return }
            didAppear = true
            // Focus only when there's nothing to show yet; otherwise the keyboard would cover the results.
            if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { searchFocused = true }
        }
    }
}

/// Everything below a global search field: recent searches and library shortcuts while idle, then the user's own
/// matching books and one row of covers per source, filled in as each source answers. Owns the search lifecycle:
/// runs on appear, pauses on disappear (freeing the engine for the screen on top), follows `query` as it changes.
struct GlobalSearchResults: View {
    let model: GlobalSearchModel
    @Binding var query: String
    /// Opens a series or book. Nil pushes onto the app's navigation stack through the router.
    var onOpen: ((Route) -> Void)?

    @Environment(SourceManager.self) private var sources
    @Environment(LibraryStore.self) private var library
    @Environment(AppRouter.self) private var router
    @Environment(\.poyomiReduceMotion) private var reduceMotion
    @AppStorage(AppSettings.recentSourceSearchesKey) private var recentsRaw = ""
    @State private var websiteURL: URL?
    /// The source whose bot check the website sheet is open for, retried when the sheet closes.
    @State private var websiteSourceKey: String?
    @State private var showManager = false
    /// Section order once every source answered: results first, then failures. Kept until the query changes, so a
    /// retried source doesn't jump back to its install position mid-scroll.
    @State private var settledOrder: [String] = []
    @State private var settledQuery = ""

    private var searched: [InstalledSource] { model.searchedSources(sources) }

    var body: some View {
        // A stable container, so appearing and disappearing track the screen rather than each state's branch.
        VStack(alignment: .leading, spacing: 0) { content }
            .onAppear {
                // Also resumes the sources interrupted when a page was pushed on top.
                model.run(query: query, sources: sources)
            }
            .onDisappear { model.suspend() }
            .onChange(of: query) { _, text in model.schedule(query: text, sources: sources) }
            .onChange(of: model.query) { _, _ in
                settledOrder = []
                settledQuery = ""
            }
            .onChange(of: model.states) { _, _ in settleOrderIfDone() }
            .sheet(item: Binding(get: { websiteURL.map(IdentifiedURL.init) }, set: { websiteURL = $0?.url }),
                   onDismiss: { retryChallenged() }) { item in
                SourceWebsiteView(url: item.url)
            }
            .sheet(isPresented: $showManager) { SourceManagerView() }
    }

    @ViewBuilder
    private var content: some View {
        if searched.isEmpty {
            noSources
        } else if model.query.isEmpty {
            idle
                .padding(.horizontal, 20)
                .transition(.opacity)
        } else {
            results
        }
    }

    // MARK: Empty and idle

    private var noSources: some View {
        VStack(spacing: 14) {
            Image(systemName: "puzzlepiece.extension")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(Theme.ember)
            Text("No sources yet")
                .font(Theme.display(22, .bold))
                .foregroundStyle(Theme.paper)
            Text("Install a source to search manga, manhwa and manhua from here.")
                .font(Theme.ui(15))
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
            Button {
                Haptics.tap()
                showManager = true
            } label: { Label("Browse sources", systemImage: "puzzlepiece.extension.fill") }
                .buttonStyle(PrimaryButtonStyle(tint: Theme.ember))
                .frame(maxWidth: 280)
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 28)
        .padding(.vertical, 40)
    }

    private var recents: [String] { AppSettings.recentSourceSearches(from: recentsRaw) }

    private var librarySeries: [Book] { Array(library.books.filter(\.isSeries).prefix(10)) }

    private var idle: some View {
        VStack(alignment: .leading, spacing: 24) {
            if recents.isEmpty {
                Text("Type a title to search every source at once.")
                    .font(Theme.ui(15))
                    .foregroundStyle(Theme.secondaryText)
                    .staggered(0)
            } else {
                recentSection
                    .staggered(0)
            }
            if !librarySeries.isEmpty {
                librarySection
                    .staggered(1)
            }
            sourcesFooter
                .staggered(2)
        }
    }

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Recent").sectionTitle()
                Spacer()
                Button("Clear") {
                    Haptics.tap()
                    withAnimation(reduceMotion ? Theme.fade : Theme.spring) { AppSettings.clearSourceSearches() }
                }
                .font(Theme.ui(13, .semibold))
                .foregroundStyle(Theme.amber)
                .frame(minHeight: 44)
                .accessibilityLabel("Clear recent searches")
            }
            FlowLayout(spacing: 8) {
                ForEach(recents, id: \.self) { recent in
                    Button {
                        Haptics.select()
                        search(recent)
                    } label: {
                        TagChip(text: recent, symbol: "clock.arrow.circlepath")
                    }
                    .buttonStyle(PressableStyle(scale: 0.92))
                    .contextMenu {
                        Button(role: .destructive) { AppSettings.forgetSourceSearch(recent) } label: {
                            Label("Remove", systemImage: "trash")
                        }
                    }
                    .accessibilityHint("Searches again")
                }
            }
        }
    }

    /// The user's series, one tap from looking for them on another source.
    private var librarySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("From your library").sectionTitle()
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(librarySeries) { book in
                        Button {
                            Haptics.select()
                            search(book.title)
                        } label: {
                            VStack(alignment: .leading, spacing: 7) {
                                CoverView(book: book, cornerRadius: 8)
                                Text(book.title)
                                    .font(Theme.display(13, .semibold))
                                    .foregroundStyle(Theme.paper)
                                    .lineLimit(2, reservesSpace: true)
                                    .multilineTextAlignment(.leading)
                            }
                            .frame(width: Theme.coverRowWidth, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PressableStyle(scale: 0.93))
                        .accessibilityHint("Searches all sources for this title")
                    }
                }
                .scrollTargetLayout()
                .padding(.vertical, 4)
            }
            .contentMargins(.horizontal, 20, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            .padding(.horizontal, -20)
        }
    }

    private var sourcesFooter: some View {
        HStack(spacing: 10) {
            HStack(spacing: -6) {
                ForEach(searched.prefix(4)) { source in
                    SourceIcon(url: source.iconURL, name: source.name, size: 20)
                }
            }
            .accessibilityHidden(true)
            Text("Searching \(names(searched))")
                .font(Theme.ui(12))
                .foregroundStyle(Theme.secondaryText)
                .lineLimit(2)
        }
    }

    // MARK: Results

    /// Sources shown as sections: every source that didn't come back empty, in the settled order when there is one.
    private var sections: [InstalledSource] {
        let visible = searched.filter { model.states[$0.key] != .empty }
        guard settledQuery == model.query, !settledOrder.isEmpty else { return visible }
        return visible.enumerated().sorted { a, b in
            let left = settledOrder.firstIndex(of: a.element.key) ?? Int.max
            let right = settledOrder.firstIndex(of: b.element.key) ?? Int.max
            return left == right ? a.offset < b.offset : left < right
        }.map { $0.element }
    }

    private var emptySources: [InstalledSource] { searched.filter { model.states[$0.key] == .empty } }

    private var libraryMatches: [Book] {
        Array(library.books.filter { $0.title.localizedCaseInsensitiveContains(model.query) }.prefix(10))
    }

    private var results: some View {
        let shown = sections
        return LazyVStack(alignment: .leading, spacing: 26) {
            if !libraryMatches.isEmpty {
                libraryStrip
            }
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, source in
                section(source)
                    .staggered(index, delayStep: 0.03)
            }
            if !emptySources.isEmpty {
                Text("No matches in \(names(emptySources))")
                    .font(Theme.ui(13))
                    .foregroundStyle(Theme.tertiaryText)
                    .padding(.horizontal, 20)
                    .transition(.opacity)
            }
        }
        .padding(.top, 4)
        .animation(reduceMotion ? Theme.fade : Theme.spring, value: shown.map(\.key))
        .animation(Theme.fade, value: emptySources.count)
    }

    /// Books you already own whose title matches, found locally and instantly.
    private var libraryStrip: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "books.vertical.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.amber)
                    .frame(width: 26, height: 26)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.amber.opacity(0.14)))
                Text("In your library")
                    .font(Theme.ui(16, .bold))
                    .foregroundStyle(Theme.paper)
            }
            .padding(.horizontal, 20)
            coverRow {
                ForEach(libraryMatches) { book in
                    Button { open(.book(book.id)) } label: {
                        VStack(alignment: .leading, spacing: 7) {
                            CoverView(book: book, cornerRadius: 8)
                            Text(book.title)
                                .font(Theme.display(13, .semibold))
                                .foregroundStyle(Theme.paper)
                                .lineLimit(2, reservesSpace: true)
                                .multilineTextAlignment(.leading)
                        }
                        .frame(width: Theme.coverRowWidth, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle(scale: 0.93))
                }
            }
        }
    }

    private func section(_ source: InstalledSource) -> some View {
        // No state yet means the search is about to start (or restart after returning to this screen).
        let state = model.states[source.key] ?? .searching
        return VStack(alignment: .leading, spacing: 12) {
            sectionHeader(source, state: state)
                .padding(.horizontal, 20)

            switch state {
            case .searching:
                placeholderRow
            case .results(let entries):
                resultsRow(source, entries: entries)
            case .empty:
                EmptyView()
            case .failed(let text):
                problem(SourceError.userMessage(forText: text).title, symbol: "exclamationmark.triangle", source: source, site: nil)
            case .challenge(let site):
                problem("Wants a quick browser check", symbol: "checkmark.shield", source: source, site: site)
            }
        }
        .animation(.easeOut(duration: 0.25), value: state)
    }

    @ViewBuilder
    private func sectionHeader(_ source: InstalledSource, state: GlobalSearchModel.SourceState) -> some View {
        let title = HStack(spacing: 10) {
            SourceIcon(url: source.iconURL, name: source.name, size: 26)
            Text(source.name)
                .font(Theme.ui(16, .bold))
                .foregroundStyle(Theme.paper)
                .lineLimit(1)
        }
        if case .results(let entries) = state {
            // The whole row opens every result from this source, page after page.
            Button {
                Haptics.tap()
                AppSettings.rememberSourceSearch(model.query)
                let route = SourceResultsRoute(sourceKey: source.key, title: "“\(model.query)”", kind: .search(model.query))
                open(.sourceResults(route))
            } label: {
                HStack(spacing: 10) {
                    title
                    Text("\(entries.count) results")
                        .font(Theme.ui(13, .medium))
                        .foregroundStyle(Theme.secondaryText)
                        .monospacedDigit()
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    HStack(spacing: 3) {
                        Text("See all")
                        Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold))
                    }
                    .font(Theme.ui(14, .semibold))
                    .foregroundStyle(Theme.amber)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle(scale: 0.98))
            .accessibilityLabel("\(source.name), \(entries.count) results")
            .accessibilityHint("Shows all results from this source")
        } else {
            HStack(spacing: 10) {
                title
                Spacer(minLength: 8)
                if state == .searching {
                    ProgressView().tint(Theme.amber).controlSize(.small)
                }
            }
            .frame(minHeight: 44)
        }
    }

    /// A horizontal cover row that snaps to covers and lines up with the 20pt page margins.
    private func coverRow<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let items = content()
        return ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 14) {
                items
            }
            .scrollTargetLayout()
        }
        .contentMargins(.horizontal, 20, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
        .scrollIndicators(.hidden)
    }

    private var placeholderRow: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 14) {
                ForEach(0..<4, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.white.opacity(0.05))
                        .frame(width: GlobalSearchTile.width, height: GlobalSearchTile.width * 1.5)
                        .overlay(ShimmerOverlay().clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous)))
                }
            }
        }
        .contentMargins(.horizontal, 20, for: .scrollContent)
        .scrollDisabled(true)
        .scrollIndicators(.hidden)
    }

    private func resultsRow(_ source: InstalledSource, entries: [SourceManga]) -> some View {
        coverRow {
            ForEach(entries) { manga in
                Button { open(.series(SeriesRoute(sourceKey: source.key, manga: manga))) } label: {
                    GlobalSearchTile(sourceKey: source.key, manga: manga,
                                     inLibrary: library.book(forSeries: source.key, mangaKey: manga.key) != nil)
                }
                .buttonStyle(PressableStyle(scale: 0.93))
            }
        }
    }

    /// One compact row per failed source, so failures don't outweigh the results around them.
    private func problem(_ text: String, symbol: String, source: InstalledSource, site: URL?) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.ember)
            Text(text)
                .font(Theme.ui(13))
                .foregroundStyle(Theme.secondaryText)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let site {
                Button {
                    websiteSourceKey = source.key
                    websiteURL = site
                } label: {
                    Text("Open")
                        .font(Theme.ui(14, .semibold))
                        .foregroundStyle(Theme.ink)
                        .padding(.horizontal, 14)
                        .frame(height: 34)
                        .background(Capsule().fill(Theme.ember))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle(scale: 0.92))
                .accessibilityLabel("Open \(source.name) website")
            } else {
                Button {
                    Haptics.tap()
                    model.retry(source, sources: sources)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.paper)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle(scale: 0.88))
                .accessibilityLabel("Retry \(source.name)")
            }
        }
        .padding(.vertical, -4)
        .card(padding: 12, radius: Theme.Radius.row)
        .padding(.horizontal, 20)
    }

    // MARK: Actions

    /// Searches right away (no debounce) for a tapped recent search or library title.
    private func search(_ text: String) {
        query = text
        model.submit(text, sources: sources)
    }

    private func open(_ route: Route) {
        AppSettings.rememberSourceSearch(model.query)
        if let onOpen {
            onOpen(route)
        } else {
            router.push(route)
        }
    }

    /// Once no source is still searching, fixes the section order for this query: results, then failures.
    private func settleOrderIfDone() {
        let keys = searched.map(\.key)
        guard !model.query.isEmpty, keys.allSatisfy({ model.states[$0] != nil && model.states[$0] != .searching }) else { return }
        // A retry within the same query keeps the order already settled.
        guard settledQuery != model.query else { return }
        func rank(_ key: String) -> Int {
            switch model.states[key] {
            case .results: 0
            case .failed, .challenge: 1
            default: 2
            }
        }
        settledOrder = keys.enumerated().sorted { a, b in
            rank(a.element) == rank(b.element) ? a.offset < b.offset : rank(a.element) < rank(b.element)
        }.map { $0.element }
        settledQuery = model.query
    }

    private func names(_ list: [InstalledSource]) -> String {
        ListFormatter.localizedString(byJoining: list.map(\.name))
    }

    /// After the user passes a bot check in the website sheet, search that source again.
    private func retryChallenged() {
        guard let key = websiteSourceKey else { return }
        websiteSourceKey = nil
        if let source = sources.source(key), model.states[key]?.needsRetry == true {
            model.retry(source, sources: sources)
        }
    }
}

/// A cover with its title, sized for a horizontal row.
struct GlobalSearchTile: View {
    static let width: CGFloat = Theme.coverRowWidth

    let sourceKey: String
    let manga: SourceManga
    var inLibrary = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            SourceCoverView(sourceKey: sourceKey, manga: manga)
                .overlay(alignment: .bottomLeading) {
                    if inLibrary {
                        InLibraryBadge().padding(6)
                    }
                }
            Text(manga.title)
                .font(Theme.display(13, .semibold))
                .foregroundStyle(Theme.paper)
                .lineLimit(2, reservesSpace: true)
                .multilineTextAlignment(.leading)
        }
        .frame(width: Self.width, alignment: .leading)
        .contentShape(Rectangle())
    }
}
