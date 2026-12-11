import SwiftUI

/// Browse manga, manhwa and manhua from installed Aidoku sources.
struct DiscoverView: View {
    @Environment(SourceManager.self) private var sources
    @Environment(LibraryStore.self) private var library
    @Environment(AppRouter.self) private var router
    /// The listing the user picked, remembered per source key so a listing is never sent to a different source.
    @State private var selectedListingIDs: [String: String] = [:]
    /// The request the visible results belong to.
    @State private var loadedContext: BrowseContext?
    @State private var challengeSite: URL?
    /// The source's home page, when the current context shows it instead of a grid.
    @State private var home: HomeLayout?
    @State private var query = ""
    @State private var submittedQuery = ""
    @State private var results: [SourceManga] = []
    @State private var page = 1
    @State private var hasNextPage = false
    @State private var loading = false
    @State private var loadingMore = false
    @State private var errorMessage: String?
    @State private var generation = 0
    @State private var showManager = false
    @State private var websiteURL: URL?
    /// Genre filters per source key, for the Tags row under the search field.
    @State private var tagFilters: [String: [TagFilter]] = [:]
    /// The tags each source's results are narrowed to, remembered per source key like the listing.
    @State private var selectedTags: [String: TagSelection] = [:]
    @State private var showTags = false
    @FocusState private var searchFocused: Bool
    @Namespace private var sourcePill
    @Namespace private var listingPill

    private var source: InstalledSource? { sources.selectedSource }
    private var context: BrowseContext? {
        source.map { BrowseContext(sourceKey: $0.key, listingID: selectedListingIDs[$0.key], query: submittedQuery,
                                   tags: selectedTags[$0.key] ?? TagSelection()) }
    }
    /// The selected source's genre filters, empty while loading or when it has none.
    private var currentFilters: [TagFilter] { source.flatMap { tagFilters[$0.key] } ?? [] }
    private var currentTags: TagSelection { source.flatMap { selectedTags[$0.key] } ?? TagSelection() }
    /// Listings of the selected source only (static + dynamic, as reported by the engine).
    private var listings: [SourceListing] { source.flatMap { sources.listingsBySource[$0.key] } ?? [] }
    private var providesHome: Bool { source.flatMap { sources.capabilitiesBySource[$0.key]?.providesHome } ?? false }
    /// Tabs above the grid: the source's home page (when it has one) followed by its listings.
    private var tabs: [SourceListing] {
        (providesHome ? [SourceListing(id: BrowsePlan.homeID, name: "Home")] : []) + listings
    }
    private var activeListingID: String? {
        guard let context else { return nil }
        if let id = context.listingID, tabs.contains(where: { $0.id == id }) { return id }
        return tabs.first?.id
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                    .padding(.horizontal, 20)
                if sources.installed.isEmpty {
                    onboarding
                        .padding(.horizontal, 20)
                } else {
                    sourcePicker
                    VStack(alignment: .leading, spacing: 10) {
                        searchField
                        if !currentFilters.isEmpty {
                            // The source's own tags: they narrow the grid below, together with any typed title.
                            TagBar(selection: currentTags, tint: Theme.amber, onPick: { showTags = true }, onRemove: { tag in
                                var next = currentTags
                                next.remove(tag)
                                setTags(next)
                            })
                            .transition(.opacity)
                        }
                    }
                    .padding(.horizontal, 20)
                    .animation(.snappy, value: currentFilters.isEmpty)
                    if !trimmedQuery.isEmpty && GlobalSearchModel.eligibleSources(sources).count > 1 {
                        searchAllRow
                            .padding(.horizontal, 20)
                    }
                    if submittedQuery.isEmpty && currentTags.isEmpty && tabs.count > 1 {
                        listingPicker
                    }
                    content
                        .padding(.horizontal, 20)
                }
            }
            .reportsScrollFade()
            .padding(.top, 8)
            .padding(.bottom, 130)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .refreshable { await reload(refresh: true) }
        .task(id: context) { await reload() }
        .task(id: source?.key) {
            guard let source, tagFilters[source.key] == nil else { return }
            let filters = await sources.tagFilters(for: source)
            tagFilters[source.key] = filters
            applyLaunchTags(source: source, filters: filters)
        }
        .sheet(isPresented: $showTags) {
            if let source {
                let filters = tagFilters[source.key] ?? []
                TagPickerSheet(options: SourceTags.catalog([filters]), selection: currentTags,
                               title: "\(source.name) tags",
                               subtitle: filters.contains(where: \.canExclude) ? "Tap to include, hold to leave out."
                                   : "Titles on \(source.name) with every tag you pick.") { selection in
                    setTags(selection)
                }
            }
        }
        .sheet(isPresented: $showManager) { SourceManagerView() }
        .sheet(item: Binding(get: { websiteURL.map(IdentifiedURL.init) }, set: { websiteURL = $0?.url })) { item in
            SourceWebsiteView(url: item.url)
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Manga · Manhwa · Manhua")
                    .font(Theme.ui(13, .bold))
                    .textCase(.uppercase)
                    .tracking(1.6)
                    .foregroundStyle(Theme.ember)
                Spacer()
                if let base = source?.baseURL, let url = URL(string: base) {
                    // Not a globe: next to the tab bar's search, a globe reads as "search everywhere".
                    CircleIconButton(symbol: "arrow.up.right.square") { websiteURL = url }
                        .accessibilityLabel("Open website")
                }
                CircleIconButton(symbol: "puzzlepiece.extension.fill") { showManager = true }
                    .accessibilityLabel("Manage sources")
            }
            Text("Discover")
                .font(Theme.display(42, .bold))
                .foregroundStyle(Theme.paper)
            Text(sources.installed.isEmpty ? "Powered by Aidoku sources" : "\(sources.installed.count) \(sources.installed.count == 1 ? "source" : "sources") installed")
                .font(Theme.ui(14, .medium))
                .foregroundStyle(Theme.secondaryText)
        }
    }

    private var onboarding: some View {
        VStack(spacing: 20) {
            ZStack {
                ForEach(0..<3, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(LinearGradient(colors: [[Theme.ember, Theme.amber, Theme.mist][index].opacity(0.85), Theme.inkRaised],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 96, height: 136)
                        .overlay(Image(systemName: ["sparkles", "book.pages.fill", "puzzlepiece.extension.fill"][index])
                            .font(.system(size: 30, weight: .semibold)).foregroundStyle(.white.opacity(0.9)))
                        .rotationEffect(.degrees(Double(index - 1) * 14))
                        .offset(x: CGFloat(index - 1) * 58, y: index == 1 ? -10 : 6)
                        .shadow(color: .black.opacity(0.4), radius: 14, y: 10)
                        .zIndex(index == 1 ? 1 : 0)
                }
            }
            .frame(height: 170)
            .padding(.top, 20)
            VStack(spacing: 8) {
                Text("Bring your sources")
                    .font(Theme.display(26, .bold))
                    .foregroundStyle(Theme.paper)
                Text("Install Aidoku-compatible sources from community repositories to browse, follow and read manga, manhwa and manhua right inside Poyomi.")
                    .font(Theme.ui(15))
                    .foregroundStyle(Theme.secondaryText)
                    .multilineTextAlignment(.center)
            }
            Button { showManager = true } label: { Label("Browse sources", systemImage: "puzzlepiece.extension.fill") }
                .buttonStyle(PrimaryButtonStyle(tint: Theme.ember))
            Text("Poyomi doesn't host or provide any content. Sources are third-party plugins you choose to install.")
                .font(Theme.ui(12))
                .foregroundStyle(Theme.tertiaryText)
                .multilineTextAlignment(.center)
        }
        .card(padding: 22, radius: 30)
        .staggered(0)
    }

    // MARK: Pickers

    private var sourcePicker: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(sources.installed) { item in
                    let selected = item.key == source?.key
                    Button {
                        guard !selected else { return }
                        Haptics.select()
                        withAnimation(.spring(response: 0.45, dampingFraction: 0.78)) {
                            sources.select(item)
                            submittedQuery = ""
                            query = ""
                        }
                    } label: {
                        HStack(spacing: 8) {
                            SourceIcon(url: item.iconURL, name: item.name, size: 26)
                            Text(item.name)
                                .font(Theme.ui(14, .semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(selected ? Theme.ink : Theme.paper)
                        .padding(.leading, 6)
                        .padding(.trailing, 14)
                        .frame(height: 40)
                        .background {
                            if selected {
                                Capsule().fill(Theme.paper).matchedGeometryEffect(id: "source", in: sourcePill)
                            } else {
                                Capsule().fill(Color.white.opacity(0.06)).overlay(Capsule().strokeBorder(Theme.hairline))
                            }
                        }
                    }
                    .buttonStyle(PressableStyle(scale: 0.92))
                }
            }
            .padding(.horizontal, 20)
        }
        .scrollIndicators(.hidden)
    }

    private var searchField: some View {
        SearchField(prompt: "Search \(source?.name ?? "source")", text: $query, tint: Theme.ember, isLoading: loading && !submittedQuery.isEmpty,
                    focus: $searchFocused, showsClear: !submittedQuery.isEmpty,
                    onSubmit: { submittedQuery = query.trimmingCharacters(in: .whitespaces) },
                    onClear: { withAnimation(.snappy) { submittedQuery = "" } })
    }

    /// Narrows the selected source's grid to these tags (with any typed title), or back to its listings when empty.
    private func setTags(_ selection: TagSelection) {
        guard let source, selection != currentTags else { return }
        withAnimation(.snappy) { selectedTags[source.key] = selection.isEmpty ? nil : selection }
    }

    /// `-PoyomiDiscoverTags "Romance,Comedy"`: opens Discover with the source's grid narrowed to tags (CI screenshots).
    private func applyLaunchTags(source: InstalledSource, filters: [TagFilter]) {
        guard selectedTags[source.key] == nil, !filters.isEmpty,
              let raw = LaunchOptions.value(after: "-PoyomiDiscoverTags") else { return }
        let tags = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !tags.isEmpty else { return }
        selectedTags[source.key] = TagSelection(included: tags)
    }

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Hands the typed text to the search sheet, which queries every installed source at once.
    private var searchAllRow: some View {
        Button {
            Haptics.tap()
            searchFocused = false
            router.openSearch(SearchRequest(query: trimmedQuery, focus: false))
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.amber)
                Text("Search “\(trimmedQuery)” in all sources")
                    .font(Theme.ui(15, .semibold))
                    .foregroundStyle(Theme.paper)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Theme.tertiaryText)
            }
            .padding(.horizontal, 16)
            .frame(height: 46)
            .background {
                RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                    .fill(Color.white.opacity(0.06))
                    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous).strokeBorder(Theme.hairline))
            }
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
        }
        .buttonStyle(PressableStyle(scale: 0.97))
        .accessibilityLabel("Search all sources for \(trimmedQuery)")
    }

    private var listingPicker: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 18) {
                ForEach(tabs) { item in
                    let selected = item.id == activeListingID
                    Button {
                        Haptics.select()
                        guard let source else { return }
                        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { selectedListingIDs[source.key] = item.id }
                    } label: {
                        VStack(spacing: 6) {
                            Text(item.name)
                                .font(Theme.ui(15, selected ? .bold : .medium))
                                .foregroundStyle(selected ? Theme.paper : Theme.tertiaryText)
                            ZStack {
                                Capsule().fill(Color.clear).frame(height: 3)
                                if selected {
                                    Capsule().fill(Theme.accentGradient).frame(height: 3)
                                        .matchedGeometryEffect(id: "listing", in: listingPill)
                                }
                            }
                        }
                        .fixedSize()
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 22)
        }
        .scrollIndicators(.hidden)
    }

    // MARK: Results

    @ViewBuilder
    private var content: some View {
        if loading && results.isEmpty && home == nil {
            LazyVGrid(columns: columns, spacing: 22) {
                ForEach(0..<9, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.white.opacity(0.05))
                        .aspectRatio(2 / 3, contentMode: .fit)
                        .overlay(ShimmerOverlay().clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous)))
                        .staggered(index, delayStep: 0.04)
                }
            }
        } else if let errorMessage, results.isEmpty, home == nil {
            SourceProblemView(message: errorMessage, challengeSite: challengeSite,
                              onRetry: { Task { await reload() } }, onOpenWebsite: { websiteURL = $0 })
                .padding(.vertical, 40)
        } else if let home, let source {
            SourceHomeView(source: source, layout: home) { websiteURL = $0 }
                .padding(.top, 4)
        } else if results.isEmpty && !loading {
            Text(emptyMessage)
                .font(Theme.ui(15))
                .foregroundStyle(Theme.secondaryText)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 50)
        } else if let source {
            LazyVGrid(columns: columns, spacing: 24) {
                ForEach(Array(results.enumerated()), id: \.element.id) { index, manga in
                    NavigationLink(value: Route.series(SeriesRoute(sourceKey: source.key, manga: manga))) {
                        MangaTile(sourceKey: source.key, manga: manga,
                                  inLibrary: library.book(forSeries: source.key, mangaKey: manga.key) != nil)
                    }
                    .buttonStyle(PressableStyle(scale: 0.93))
                    .dealIn(index, columns: 3, generation: generation)
                    .onAppear {
                        if index >= results.count - 4 { Task { await loadMore() } }
                    }
                }
            }
            if loadingMore {
                ProgressView().tint(Theme.amber).frame(maxWidth: .infinity).padding(.top, 20)
            }
        }
    }

    private var emptyMessage: String {
        let tags = currentTags
        switch (submittedQuery.isEmpty, tags.isEmpty) {
        case (true, true): return "This listing is empty."
        case (false, true): return "No results for “\(submittedQuery)”."
        case (true, false): return "No titles tagged \(tags.summary)."
        case (false, false): return "No results for “\(submittedQuery)” tagged \(tags.summary)."
        }
    }

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: 100, maximum: 170), spacing: 14, alignment: .top)]
    }

    // MARK: Loading

    /// Loads the first page for the current context. The source's own listings are loaded first, so the request
    /// always pairs this source with one of its listings (or an empty search when it has none).
    private func reload(refresh: Bool = false) async {
        guard let source, let ctx = context else { return }
        if loadedContext?.sourceKey != ctx.sourceKey {
            // Never show one source's results under another source.
            results = []
            home = nil
            errorMessage = nil
        }
        loading = true
        errorMessage = nil
        challengeSite = nil
        defer { if context == ctx { loading = false } }
        do {
            if !ctx.tags.isEmpty {
                let result = try await taggedPage(source, ctx, page: 1)
                guard !Task.isCancelled, context == ctx else { return }
                withAnimation(.easeOut(duration: 0.2)) {
                    home = nil
                    results = result.entries
                    page = 1
                    hasNextPage = result.hasNextPage
                    loadedContext = ctx
                    generation += 1
                }
                return
            }
            let metadata = try await sources.metadata(for: source)
            let listings = metadata.listings ?? []
            let homeAvailable = metadata.capabilities?.providesHome ?? false
            var plan = BrowsePlan.make(query: ctx.query, selectedListingID: ctx.listingID, listings: listings, providesHome: homeAvailable)
            if plan == .home {
                let layout = try await sources.home(source, refresh: refresh)
                guard !Task.isCancelled, context == ctx else { return }
                if !layout.isEmpty {
                    withAnimation(.easeOut(duration: 0.25)) {
                        home = layout
                        results = []
                        hasNextPage = false
                        loadedContext = ctx
                        generation += 1
                    }
                    return
                }
                // An empty home page: show the source's default grid instead.
                plan = BrowsePlan.make(query: ctx.query, selectedListingID: nil, listings: listings)
            }
            let result = try await sources.browse(source, plan: plan, page: 1)
            guard !Task.isCancelled, context == ctx else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                home = nil
                results = result.entries
                page = 1
                hasNextPage = result.hasNextPage
                loadedContext = ctx
                generation += 1
            }
        } catch {
            guard !Task.isCancelled, context == ctx, !(error is CancellationError) else { return }
            results = []
            home = nil
            loadedContext = ctx
            errorMessage = error.localizedDescription
            challengeSite = (error as? SourceError)?.challengeSite
        }
    }

    private func loadMore() async {
        guard let source, let ctx = loadedContext, ctx == context, home == nil, hasNextPage, !loadingMore, !loading else { return }
        loadingMore = true
        defer { loadingMore = false }
        let plan = BrowsePlan.make(query: ctx.query, selectedListingID: ctx.listingID, listings: sources.listingsBySource[source.key] ?? [])
        do {
            let result = ctx.tags.isEmpty ? try await sources.browse(source, plan: plan, page: page + 1)
                : try await taggedPage(source, ctx, page: page + 1)
            // The user may have switched source, listing or query while this page loaded.
            guard context == ctx, loadedContext == ctx else { return }
            let known = Set(results.map(\.key))
            results += result.entries.filter { !known.contains($0.key) }
            page += 1
            hasNextPage = result.hasNextPage && !result.entries.isEmpty
        } catch {
            guard context == ctx, !(error is CancellationError) else { return }
            hasNextPage = false
        }
    }
}

/// A tag the source has no way to search for (e.g. two tags from a list that takes only one).
private struct UnsupportedTagsError: LocalizedError {
    var errorDescription: String? { "This source can’t search for these tags together. Try removing one." }
}

private extension DiscoverView {
    /// One page of the source's titles with the context's tags, and its typed title when there is one.
    func taggedPage(_ source: InstalledSource, _ ctx: BrowseContext, page: Int) async throws -> MangaPageResult {
        let filters: [TagFilter]
        if let known = tagFilters[source.key] { filters = known } else { filters = await sources.tagFilters(for: source) }
        guard let values = SourceTags.values(for: ctx.tags, in: filters) else { throw UnsupportedTagsError() }
        return try await sources.search(source, query: ctx.query, filters: values, page: page)
    }
}

struct IdentifiedURL: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

struct MangaTile: View {
    let sourceKey: String
    let manga: SourceManga
    var inLibrary = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            SourceCoverView(sourceKey: sourceKey, manga: manga)
                .overlay(alignment: .topTrailing) {
                    if inLibrary {
                        Image(systemName: "bookmark.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Theme.ink)
                            .padding(6)
                            .background(Circle().fill(Theme.amber))
                            .padding(5)
                    }
                }
            Text(manga.title)
                .font(Theme.display(13, .semibold))
                .foregroundStyle(Theme.paper)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
        }
        .contentShape(Rectangle())
    }
}
