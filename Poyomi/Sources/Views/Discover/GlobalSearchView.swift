import SwiftUI

/// The pushed "Search everywhere" screen, reached only through the `-PoyomiGlobalSearch` launch argument. The tab bar's
/// search sheet shows the same `GlobalSearchResults` under its own field.
struct GlobalSearchView: View {
    @Environment(SourceManager.self) private var sources
    @State private var model = GlobalSearchModel()
    @State private var query: String
    @State private var didAppear = false
    @FocusState private var searchFocused: Bool

    init(query: String, tags: [String] = []) {
        _query = State(initialValue: query)
        _model = State(initialValue: GlobalSearchModel(tags: TagSelection(included: tags)))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ScreenHeader(eyebrow: "All sources", title: "Search everywhere", tint: Theme.ember)
                SearchField(prompt: "Search your sources", text: $query, tint: Theme.ember, isLoading: model.isSearching,
                            focus: $searchFocused, onSubmit: { model.submit(query, sources: sources) },
                            onClear: { searchFocused = true })
                GlobalSearchResults(model: model, query: $query, onResultTap: { searchFocused = false })
                    .padding(.top, 8)
            }
            .padding(.horizontal, 20)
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

/// Everything below a global search field: recent searches or suggestions while idle, then one row per title, with the
/// same title from several sources merged into one row. Rows fill in as each source answers. Owns the search
/// lifecycle: runs on appear, pauses on disappear (freeing the engine for the screen on top), follows `query` as it
/// changes. The host supplies the 20pt side margins.
struct GlobalSearchResults: View {
    let model: GlobalSearchModel
    @Binding var query: String
    /// Opens a series or book. Nil pushes onto the app's navigation stack through the router.
    var onOpen: ((Route) -> Void)?
    /// Called when a row is tapped, so the host can drop the keyboard.
    var onResultTap: () -> Void = {}

    @Environment(SourceManager.self) private var sources
    @Environment(LibraryStore.self) private var library
    @Environment(AppRouter.self) private var router
    @Environment(\.poyomiReduceMotion) private var reduceMotion
    @AppStorage(AppSettings.recentSourceSearchesKey) private var recentsRaw = ""
    @State private var websiteURL: URL?
    /// The source whose bot check the website sheet is open for, retried when the sheet closes.
    @State private var websiteSourceKey: String?
    @State private var showManager = false
    /// A row found on several sources whose source picker is open.
    @State private var picking: MergedResult?
    @State private var showTags = false

    private var searched: [InstalledSource] { model.searchedSources(sources) }

    private var isIdle: Bool { model.isIdle }

    var body: some View {
        // A stable container, so appearing and disappearing track the screen rather than each state's branch.
        VStack(alignment: .leading, spacing: 0) {
            if !searched.isEmpty {
                TagBar(selection: model.tags, tint: Theme.amber, onPick: { showTags = true }, onRemove: { tag in
                    var next = model.tags
                    next.remove(tag)
                    model.setTags(next, text: query, sources: sources)
                })
                .padding(.top, -8)
                .padding(.bottom, 10)
            }
            content
        }
            // Never wider than the host: a long chip or title truncates rather than pushing the sheet off screen.
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(reduceMotion ? Theme.fade : .spring(response: 0.45, dampingFraction: 0.85), value: isIdle)
            .onAppear {
                // Also resumes the sources interrupted when a page was pushed on top.
                model.run(query: query, sources: sources)
            }
            .onDisappear { model.suspend() }
            .onChange(of: query) { _, text in model.schedule(query: text, sources: sources) }
            .sheet(item: Binding(get: { websiteURL.map(IdentifiedURL.init) }, set: { websiteURL = $0?.url }),
                   onDismiss: { retryChallenged() }) { item in
                SourceWebsiteView(url: item.url)
            }
            .sheet(isPresented: $showManager) { SourceManagerView() }
            .sheet(isPresented: $showTags) {
                TagPickerSheet(options: model.tagCatalog, selection: model.tags, isLoading: !model.tagCatalogLoaded,
                               subtitle: tagPickerSubtitle) { selection in
                    model.setTags(selection, text: query, sources: sources)
                }
            }
            // Again whenever the searched sources change (one installed, removed or hidden).
            .task(id: searched.map(\.key)) { await model.loadTagCatalog(sources: sources) }
            .confirmationDialog(picking?.title ?? "",
                                isPresented: Binding(get: { picking != nil }, set: { if !$0 { picking = nil } }),
                                titleVisibility: .visible, presenting: picking) { result in
                ForEach(result.entries, id: \.source.key) { entry in
                    Button(pickerLabel(entry)) {
                        // Let the dialog finish closing first: dismissing the search sheet while it's
                        // still animating out can be ignored, leaving the sheet open.
                        picking = nil
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { openEntry(entry) }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Choose a source")
            }
    }

    @ViewBuilder
    private var content: some View {
        if searched.isEmpty {
            noSources
        } else if isIdle {
            idle
                .transition(.opacity.combined(with: .offset(y: reduceMotion ? 0 : 12)))
        } else {
            results
                .transition(.opacity)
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
        // The host already adds 20pt.
        .padding(.horizontal, 8)
        .padding(.vertical, 40)
    }

    private var recents: [String] { AppSettings.recentSourceSearches(from: recentsRaw) }

    /// Titles of the user's own series, offered while there are no recent searches.
    private var suggestions: [String] {
        var seen = Set<String>()
        let titles = library.books.filter(\.isSeries).map(\.title).filter { seen.insert($0).inserted }
        return Array(titles.prefix(8))
    }

    private var idle: some View {
        VStack(alignment: .leading, spacing: 22) {
            if !recents.isEmpty {
                recentSection
                    .staggered(0)
            } else if !suggestions.isEmpty {
                suggestionSection
                    .staggered(0)
            } else {
                Text("Type a title or pick tags to search every source at once.")
                    .font(Theme.ui(15))
                    .foregroundStyle(Theme.secondaryText)
                    .staggered(0)
            }
            if !model.tagCatalog.isEmpty {
                tagSection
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

    private var suggestionSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Try searching").sectionTitle()
            FlowLayout(spacing: 8) {
                ForEach(suggestions, id: \.self) { suggestion in
                    Button {
                        Haptics.select()
                        search(suggestion)
                    } label: {
                        TagChip(text: suggestion, symbol: "sparkle", tint: Theme.paper)
                    }
                    .buttonStyle(PressableStyle(scale: 0.92))
                    .accessibilityHint("Searches every source for this title")
                }
            }
        }
    }

    /// The most widely offered tags; one tap searches every source for titles with that tag.
    private var tagSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Browse by tag").sectionTitle()
                Spacer()
                Button("All tags") {
                    Haptics.tap()
                    showTags = true
                }
                .font(Theme.ui(13, .semibold))
                .foregroundStyle(Theme.amber)
                .frame(minHeight: 44)
            }
            FlowLayout(spacing: 8) {
                ForEach(model.tagCatalog.prefix(12)) { option in
                    Button {
                        Haptics.select()
                        model.setTags(TagSelection(included: [option.name]), text: query, sources: sources)
                    } label: {
                        TagChip(text: option.name, symbol: GenreSymbol.symbol(for: option.name), tint: Theme.paper)
                    }
                    .buttonStyle(PressableStyle(scale: 0.92))
                    .accessibilityHint("Searches every source for titles with this tag")
                }
            }
        }
    }

    private var tagPickerSubtitle: String? {
        let names = searched.map(\.name)
        guard !names.isEmpty else { return nil }
        let lead = model.tagCatalog.contains(where: \.canExclude) ? "Tap to include, hold to leave out. " : ""
        return lead + "From \(names.count == 1 ? names[0] : "\(names.count) sources")."
    }

    private var sourcesFooter: some View {
        HStack(spacing: 8) {
            HStack(spacing: -5) {
                ForEach(searched.prefix(4)) { source in
                    SourceIcon(url: source.iconURL, name: source.name, size: 16)
                }
            }
            .accessibilityHidden(true)
            Text("Results from \(names(searched)).")
                .lineLimit(2)
        }
        .font(Theme.ui(12))
        .foregroundStyle(Theme.tertiaryText)
    }

    // MARK: Results

    /// Every source's results so far, merged into one row per title.
    private var merged: [MergedResult] {
        let perSource = searched.compactMap { source -> (InstalledSource, [SourceManga])? in
            guard case .results(let entries)? = model.states[source.key] else { return nil }
            return (source, entries)
        }
        return SearchMerge.merge(perSource, query: model.query)
    }

    /// Sources still answering. No state yet means the search is about to start (or restart after returning here).
    private var pendingSources: [InstalledSource] {
        searched.filter { (model.states[$0.key] ?? .searching) == .searching }
    }

    private var problemSources: [InstalledSource] { searched.filter { model.states[$0.key]?.needsRetry == true } }

    private var emptySources: [InstalledSource] { searched.filter { model.states[$0.key] == .empty } }

    private var unsupportedSources: [InstalledSource] { searched.filter { model.states[$0.key] == .unsupported } }

    @ViewBuilder
    private var results: some View {
        let rows = merged
        let pending = pendingSources
        let problems = problemSources
        let empty = emptySources
        if rows.isEmpty && !pending.isEmpty {
            VStack(spacing: 14) {
                ForEach(0..<5, id: \.self) { index in
                    SkeletonRow().staggered(index, delayStep: 0.06)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                if !rows.isEmpty {
                    rowList(rows)
                } else if problems.isEmpty {
                    nothingFound
                }
                if !pending.isEmpty {
                    stillSearching(pending)
                }
                ForEach(problems) { source in
                    problemCard(source)
                        .transition(.opacity)
                }
                let unsupported = unsupportedSources
                if !unsupported.isEmpty {
                    Label("\(names(unsupported)) can’t search by \(model.tags.count == 1 ? "this tag" : "these tags")",
                          systemImage: "tag.slash")
                        .font(Theme.ui(13))
                        .foregroundStyle(Theme.tertiaryText)
                        .frame(maxWidth: .infinity, alignment: rows.isEmpty ? .center : .leading)
                        .transition(.opacity)
                }
                if !empty.isEmpty {
                    Text("No matches in \(names(empty))")
                        .font(Theme.ui(13))
                        .foregroundStyle(Theme.tertiaryText)
                        .multilineTextAlignment(rows.isEmpty ? .center : .leading)
                        .frame(maxWidth: .infinity, alignment: rows.isEmpty ? .center : .leading)
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? Theme.fade : Theme.spring, value: rows.map(\.id))
            .animation(Theme.fade, value: pending.count)
            .animation(Theme.fade, value: problems.map(\.key))
        }
    }

    private func rowList(_ rows: [MergedResult]) -> some View {
        LazyVStack(spacing: 12) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, result in
                Button {
                    select(result)
                } label: {
                    SourceResultRow(result: result, inLibrary: isInLibrary(result))
                }
                .buttonStyle(PressableStyle(scale: 0.97))
                .staggered(index, delayStep: 0.035)
                .accessibilityHint(result.entries.count > 1 ? "Choose a source to open" : "Opens this series")
            }
        }
    }

    private func stillSearching(_ pending: [InstalledSource]) -> some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
                .tint(Theme.amber)
            Text("Still searching \(names(pending))…")
                .lineLimit(2)
        }
        .font(Theme.ui(12, .medium))
        .foregroundStyle(Theme.tertiaryText)
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .transition(.opacity)
    }

    private var nothingFound: some View {
        VStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(Theme.tertiaryText)
            Text("Nothing found")
                .font(Theme.display(20, .semibold))
                .foregroundStyle(Theme.paper)
            Text(model.tags.isEmpty ? "Try another title or check your sources." : "Try fewer tags, or another title.")
                .font(Theme.ui(15))
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
            Button {
                Haptics.tap()
                showManager = true
            } label: { Label("Manage sources", systemImage: "puzzlepiece.extension") }
                .buttonStyle(SecondaryButtonStyle())
                .frame(width: 220)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 50)
        .padding(.bottom, 8)
    }

    private func problemCard(_ source: InstalledSource) -> some View {
        var site: URL?
        var message = "Search failed"
        switch model.states[source.key] {
        case .challenge(let url)?:
            site = url
            message = "Wants a quick browser check"
        case .failed(let text)?:
            message = SourceError.userMessage(forText: text).title
        default:
            break
        }
        return problem(message, symbol: site == nil ? "exclamationmark.triangle" : "checkmark.shield", source: source, site: site)
    }

    /// One compact card per failed source, so failures don't outweigh the results above them.
    private func problem(_ text: String, symbol: String, source: InstalledSource, site: URL?) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.ember)
            VStack(alignment: .leading, spacing: 2) {
                Text(source.name)
                    .font(Theme.ui(14, .semibold))
                    .foregroundStyle(Theme.paper)
                    .lineLimit(1)
                Text(text)
                    .font(Theme.ui(13))
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(2)
            }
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
    }

    // MARK: Actions

    /// Searches right away (no debounce) for a tapped recent search or suggestion.
    private func search(_ text: String) {
        query = text
        model.submit(text, sources: sources)
    }

    private func libraryBook(_ entry: MergedResult.Entry) -> Book? {
        library.book(forSeries: entry.source.key, mangaKey: entry.manga.key)
    }

    private func isInLibrary(_ result: MergedResult) -> Bool {
        result.entries.contains { libraryBook($0) != nil }
    }

    private func pickerLabel(_ entry: MergedResult.Entry) -> String {
        libraryBook(entry) == nil ? entry.source.name : "\(entry.source.name) · In library"
    }

    /// One source opens straight away; several ask which one first.
    private func select(_ result: MergedResult) {
        Haptics.tap()
        onResultTap()
        if result.entries.count == 1, let entry = result.entries.first {
            openEntry(entry)
        } else {
            picking = result
        }
    }

    /// A series already in the library opens as the book, so its reading position and settings come along.
    private func openEntry(_ entry: MergedResult.Entry) {
        picking = nil
        if let book = libraryBook(entry) {
            open(.book(book.id))
        } else {
            open(.series(SeriesRoute(sourceKey: entry.source.key, manga: entry.manga)))
        }
    }

    private func open(_ route: Route) {
        AppSettings.rememberSourceSearch(model.query)
        if let onOpen {
            onOpen(route)
        } else {
            router.push(route)
        }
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

/// One title in global search, laid out like the old book search rows: cover, title, creators, then the sources that
/// have it.
struct SourceResultRow: View {
    let result: MergedResult
    var inLibrary = false

    /// Creators, or the status when a source lists none.
    private var byline: String? {
        let creators = result.creators.prefix(2).joined(separator: ", ")
        return creators.isEmpty ? result.statusLabel : creators
    }

    private var sourceLine: String {
        let names = result.entries.map(\.source.name)
        switch names.count {
        case 1: return names[0]
        case 2: return names.joined(separator: ", ")
        default: return "\(names.count) sources"
        }
    }

    var body: some View {
        HStack(spacing: 14) {
            SourceCoverView(sourceKey: result.coverEntry.source.key, manga: result.coverEntry.manga, cornerRadius: 5)
                .frame(width: 56)
            VStack(alignment: .leading, spacing: 4) {
                Text(result.title)
                    .font(Theme.display(16, .semibold))
                    .foregroundStyle(Theme.paper)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if let byline {
                    Text(byline)
                        .font(Theme.ui(13))
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                }
                HStack(spacing: 8) {
                    HStack(spacing: -5) {
                        ForEach(result.entries.prefix(3), id: \.source.key) { entry in
                            SourceIcon(url: entry.source.iconURL, name: entry.source.name, size: 16)
                        }
                    }
                    .accessibilityHidden(true)
                    Text(sourceLine)
                        .lineLimit(1)
                    if inLibrary { InLibraryBadge() }
                }
                .font(Theme.ui(12, .medium))
                .foregroundStyle(Theme.tertiaryText)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.tertiaryText)
        }
        .card(padding: 12, radius: Theme.Radius.row)
        .contentShape(Rectangle())
    }
}

/// A cover with its title, sized for a horizontal row (migration's candidates).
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
