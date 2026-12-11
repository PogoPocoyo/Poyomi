import SwiftUI

enum AppTab: String, CaseIterable, Identifiable {
    case library, discover, insights, settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .library: "Library"
        case .discover: "Discover"
        case .insights: "Insights"
        case .settings: "Settings"
        }
    }

    var symbol: String {
        switch self {
        case .library: "books.vertical.fill"
        case .discover: "safari.fill"
        case .insights: "chart.bar.xaxis"
        case .settings: "gearshape.fill"
        }
    }

    /// The tabs in the bar; Insights only when it's switched on in Settings.
    static func visible(showingInsights: Bool) -> [AppTab] {
        showingInsights ? [.library, .discover, .insights, .settings] : [.library, .discover, .settings]
    }
}

enum Route: Hashable {
    case book(UUID)
    case series(SeriesRoute)
    case sourceResults(SourceResultsRoute)
    case globalSearch(query: String)
    case updates
    case settings
    case desk
    case profile
    case history
}

struct RootView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(SourceManager.self) private var sources
    @Environment(AppRouter.self) private var router
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @AppStorage(AppSettings.reduceMotionKey) private var reduceMotion: ReduceMotionSetting = .system
    @AppStorage(AppSettings.insightsTabKey) private var insightsTab = false
    @AppStorage(AppSettings.coverTintKey) private var coverTint = true
    @AppStorage(AppSettings.accentKey) private var accent: AccentChoice = .amber
    @State private var tab: AppTab = .library
    @State private var path: [Route] = []
    /// The open search sheet (tab bar search, empty-state buttons), nil when closed.
    @State private var searchRequest: SearchRequest?
    /// A page picked in the search sheet, pushed once the sheet has finished closing.
    @State private var routeAfterSearch: Route?
    @State private var didApplyLaunchOptions = false
    /// The book the current tab highlights, which colours the background gradient.
    @State private var highlightedTint: Color?
    /// How far the current tab has scrolled; the gradient fades to black as it does.
    @State private var scrollFade = ScrollFade()
    @Namespace private var zoom

    var body: some View {
        NavigationStack(path: $path) {
            ZStack(alignment: .bottom) {
                // The tinted gradient belongs to the Library home only; every other screen is plain black.
                Color.black.ignoresSafeArea()
                if tab == .library {
                    BookGradientBackground(tint: backgroundTint, fade: scrollFade)
                        .transition(.opacity)
                }

                ZStack {
                    switch tab {
                    case .library:
                        LibraryView(onSearch: { searchRequest = SearchRequest() })
                            .transition(tabTransition)
                    case .discover:
                        DiscoverView()
                            .transition(tabTransition)
                    case .insights:
                        InsightsView()
                            .transition(tabTransition)
                    case .settings:
                        SettingsView(isTab: true)
                            .transition(tabTransition)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onPreferenceChange(HighlightedBookTintKey.self) { highlightedTint = $0 }
                .onPreferenceChange(ScrollFadeOffsetKey.self) { offset in
                    // The gradient is fully faded past its fade distance, so deeper scrolling changes nothing:
                    // clamped and only stored on a change, it stops redrawing the background on every frame.
                    let clamped = min(max(0, offset), ScrollFade.maxOffset)
                    if scrollFade.offset != clamped { scrollFade.offset = clamped }
                }

                LinearGradient(colors: [Color.black.opacity(0), Color.black.opacity(0.85)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 130)
                    .ignoresSafeArea(edges: .bottom)
                    .ignoresSafeArea(.keyboard, edges: .bottom)
                    .allowsHitTesting(false)

                // The tab bar stays put when the keyboard opens (e.g. filtering the library) instead of riding up on it.
                CinematicTabBar(tabs: AppTab.visible(showingInsights: insightsTab), selection: $tab,
                                accent: accent.color, onSearch: { searchRequest = $0 })
                    .padding(.bottom, 6)
                    .ignoresSafeArea(.keyboard, edges: .bottom)
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .book(let id):
                    if let series = library.book(id)?.series {
                        SeriesDetailView(sourceKey: series.sourceKey, manga: series.manga)
                            .zoomDestination(id, in: zoom)
                    } else {
                        BookDetailView(bookID: id)
                            .zoomDestination(id, in: zoom)
                    }
                case .series(let route):
                    SeriesDetailView(sourceKey: route.sourceKey, manga: route.manga)
                case .sourceResults(let route):
                    SourceResultsView(route: route)
                case .globalSearch(let query):
                    GlobalSearchView(query: query)
                case .updates:
                    UpdatesView()
                case .settings:
                    SettingsView()
                case .desk:
                    DeskView(onSearch: { searchRequest = SearchRequest() })
                        .background(AmbientBackground(tint: library.reading.first?.tint ?? Theme.sage))
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbarBackground(.hidden, for: .navigationBar)
                case .profile:
                    InsightsView(asProfile: true)
                        .background(Color.black.ignoresSafeArea())
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbarBackground(.hidden, for: .navigationBar)
                case .history:
                    HistoryView()
                }
            }
        }
        // A new accent redraws everything with it (the open tab is kept).
        .id(accent)
        .environment(\.zoomNamespace, zoom)
        .tint(accent.color)
        // Pushed in onDismiss rather than after a fixed delay: a push while the sheet is still closing can be dropped,
        // and the close takes longer on slow devices.
        .sheet(item: $searchRequest, onDismiss: pushRouteAfterSearch) { request in
            SearchSheet(request: request) { route in
                routeAfterSearch = route
                searchRequest = nil
            }
        }
        .onAppear {
            applyLaunchOptions()
            // A notification tapped at launch arrives before this view exists.
            consume(router.pending)
        }
        .onChange(of: router.pending) { _, request in consume(request) }
        // Turning the Insights tab off while it's open goes back to Library.
        .onChange(of: insightsTab) { _, shown in
            if !shown && tab == .insights { tab = .library }
        }
        .onChange(of: router.pendingSearch) { _, request in
            guard let request else { return }
            router.pendingSearch = nil
            searchRequest = request
        }
        // Outermost, so every screen, sheet and cover below sees the same answer.
        .environment(\.poyomiReduceMotion, reduceMotion.isReduced(system: systemReduceMotion))
    }

    private func consume(_ request: RouteRequest?) {
        guard let request else { return }
        router.pending = nil
        if request.reset {
            routeAfterSearch = nil
            searchRequest = nil
            withAnimation(Theme.spring) { tab = .library }
            path = [request.route]
        } else if request.replacesTop {
            if !path.isEmpty { path.removeLast() }
            path.append(request.route)
        } else {
            path.append(request.route)
        }
    }

    private func pushRouteAfterSearch() {
        guard let route = routeAfterSearch else { return }
        routeAfterSearch = nil
        path.append(route)
    }

    /// Tabs slide in from the side they sit on and come into focus out of a blur.
    private var tabTransition: AnyTransition {
        if reduceMotion.isReduced(system: systemReduceMotion) { return .opacity }
        return .asymmetric(insertion: .opacity.combined(with: .offset(x: 46)).combined(with: .scale(scale: 0.98)),
                           removal: .opacity)
    }

    /// The background's colour: the highlighted book's, unless cover tinting is off.
    private var backgroundTint: Color {
        guard coverTint else { return ambientTint }
        return highlightedTint ?? ambientTint
    }

    /// The gradient's colour when the tab highlights no book.
    private var ambientTint: Color {
        switch tab {
        case .library: (coverTint ? library.reading.first?.tint : nil) ?? Theme.amber
        case .discover: Theme.ember
        case .insights: Theme.mist
        case .settings: Theme.mist
        }
    }

    private func applyLaunchOptions() {
        guard !didApplyLaunchOptions else { return }
        didApplyLaunchOptions = true
        // `-PoyomiSeedRecentSearch "title"`: a recent search to show in the idle search sheet (CI screenshots).
        if let recent = LaunchOptions.value(after: "-PoyomiSeedRecentSearch") { AppSettings.rememberSourceSearch(recent) }
        if let raw = LaunchOptions.value(after: "-PoyomiTab") {
            // Desk and Insights were tabs once; they now open from Library.
            switch raw {
            case "desk": path = [.desk]
            case "insights": path = [.profile]
            default: if let selected = AppTab(rawValue: raw) { tab = selected }
            }
        }
        if let raw = LaunchOptions.value(after: "-PoyomiOpenBook"), let index = Int(raw), library.books.indices.contains(index) {
            path = [.book(library.books[index].id)]
        }
        if LaunchOptions.arguments.contains("-PoyomiOpenUpdates") { path = [.updates] }
        if LaunchOptions.arguments.contains("-PoyomiOpenSettings") { path = [.settings] }
        if let sourceID = LaunchOptions.value(after: "-PoyomiInstallSource") {
            Task { await installDemoSource(sourceID) }
        } else if let query = LaunchOptions.value(after: "-PoyomiGlobalSearch") {
            path = [.globalSearch(query: query)]
        } else if let request = launchSearchSheet {
            searchRequest = request
        }
    }

    /// `-PoyomiSearchSheet [query]`: the search sheet, optionally searching right away.
    private var launchSearchSheet: SearchRequest? {
        guard LaunchOptions.arguments.contains("-PoyomiSearchSheet") else { return nil }
        // The next argument is the query unless it's another flag.
        let next = LaunchOptions.value(after: "-PoyomiSearchSheet")
        let query = next.flatMap { $0.hasPrefix("-") ? nil : $0 } ?? ""
        // `-PoyomiSearchTags "Romance,Comedy"`: narrows the sheet's search to tags.
        let tags = (LaunchOptions.value(after: "-PoyomiSearchTags") ?? "").split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return SearchRequest(query: query, tags: tags, focus: query.isEmpty && tags.isEmpty)
    }

    /// Used by CI screenshots: installs a source from the default repositories and optionally opens a series.
    private func installDemoSource(_ sourceID: String) async {
        if !sources.installed.contains(where: { $0.sourceID == sourceID }) {
            await sources.refreshCatalog()
            if let entry = sources.catalog.first(where: { $0.sourceID == sourceID }) {
                try? await sources.install(entry)
            }
        }
        guard let installed = sources.installed.first(where: { $0.sourceID == sourceID }) else { return }
        sources.select(installed)
        // Opened once the source is installed, so the search covers it.
        if let query = LaunchOptions.value(after: "-PoyomiGlobalSearch") {
            path = [.globalSearch(query: query)]
            return
        }
        if let request = launchSearchSheet {
            searchRequest = request
            return
        }
        var listing: SourceListing?
        if let raw = LaunchOptions.value(after: "-PoyomiListingIndex"), let position = Int(raw),
           let listings = try? await sources.metadata(for: installed).listings, listings.indices.contains(position) {
            listing = listings[position]
        }
        if LaunchOptions.arguments.contains("-PoyomiOpenSeeAll"), let home = try? await sources.home(installed),
           let section = home.components.first(where: { $0.value.listing != nil && !$0.value.isEmpty }), let listing = section.value.listing {
            path = [.sourceResults(SourceResultsRoute(sourceKey: installed.key, title: section.title ?? listing.name, kind: .listing(listing)))]
            return
        }
        if LaunchOptions.arguments.contains("-PoyomiOpenFirstSeries"),
           let first = try? await sources.list(installed, listing: listing, page: 1).entries.first {
            path = [.series(SeriesRoute(sourceKey: installed.key, manga: first))]
        }
    }
}
