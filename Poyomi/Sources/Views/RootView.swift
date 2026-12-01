import SwiftUI

enum AppTab: String, CaseIterable, Identifiable {
    case library, discover, desk, insights

    var id: String { rawValue }

    var title: String {
        switch self {
        case .library: "Library"
        case .discover: "Discover"
        case .desk: "Desk"
        case .insights: "Insights"
        }
    }

    var symbol: String {
        switch self {
        case .library: "books.vertical.fill"
        case .discover: "safari.fill"
        case .desk: "book.pages.fill"
        case .insights: "chart.bar.xaxis"
        }
    }
}

enum Route: Hashable {
    case book(UUID)
    case series(SeriesRoute)
    case sourceResults(SourceResultsRoute)
    case globalSearch(query: String)
    case updates
    case settings
    case history
}

struct RootView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(SourceManager.self) private var sources
    @Environment(AppRouter.self) private var router
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @AppStorage(AppSettings.reduceMotionKey) private var reduceMotion: ReduceMotionSetting = .system
    @State private var tab: AppTab = .library
    @State private var path: [Route] = []
    /// The open search sheet (tab bar search, empty-state buttons), nil when closed.
    @State private var searchRequest: SearchRequest?
    /// A page picked in the search sheet, pushed once the sheet has finished closing.
    @State private var routeAfterSearch: Route?
    @State private var didApplyLaunchOptions = false
    @Namespace private var zoom

    var body: some View {
        NavigationStack(path: $path) {
            ZStack(alignment: .bottom) {
                AmbientBackground(tint: ambientTint)

                ZStack {
                    switch tab {
                    case .library:
                        LibraryView(onSearch: { searchRequest = SearchRequest() })
                            .transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: -24)), removal: .opacity))
                    case .discover:
                        DiscoverView()
                            .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 1.03)), removal: .opacity))
                    case .desk:
                        DeskView(onSearch: { searchRequest = SearchRequest() })
                            .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.97)), removal: .opacity))
                    case .insights:
                        InsightsView()
                            .transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: 24)), removal: .opacity))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                LinearGradient(colors: [Theme.ink.opacity(0), Theme.ink.opacity(0.85)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 130)
                    .ignoresSafeArea(edges: .bottom)
                    .allowsHitTesting(false)

                FloatingTabBar(selection: $tab, onSearch: { searchRequest = $0 })
                    .padding(.bottom, 6)
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .book(let id):
                    if let series = library.book(id)?.series {
                        SeriesDetailView(sourceKey: series.sourceKey, manga: series.manga)
                            .zoomDestination(id, in: zoom)
                    } else {
                        // Every library entry follows a series; this only shows for an id that was just removed.
                        Color.clear
                    }
                case .series(let route):
                    SeriesDetailView(sourceKey: route.sourceKey, manga: route.manga)
                case .sourceResults(let route):
                    SourceResultsView(route: route)
                case .globalSearch(let query):
                    GlobalSearchView(query: query)
                case .updates:
                    UpdatesView()
                case .history:
                    HistoryView()
                case .settings:
                    SettingsView()
                }
            }
        }
        .environment(\.zoomNamespace, zoom)
        .tint(Theme.amber)
        // Pushed in onDismiss rather than after a fixed delay: a push while the sheet is still closing can be dropped,
        // and the close takes longer on slow devices.
        .alert("Books removed", isPresented: Binding(get: { library.removedBooksNotice > 0 },
                                                     set: { if !$0 { library.dismissRemovedBooksNotice() } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Poyomi is now a reader for manga, manhwa and manhua, so \(library.removedBooksNotice) \(library.removedBooksNotice == 1 ? "book was" : "books were") removed from your library. Your series are unchanged.")
        }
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

    private var ambientTint: Color {
        switch tab {
        case .library: Theme.amber
        case .discover: Theme.ember
        case .desk: library.reading.first?.tint ?? Theme.sage
        case .insights: Theme.mist
        }
    }

    private func applyLaunchOptions() {
        guard !didApplyLaunchOptions else { return }
        didApplyLaunchOptions = true
        if let raw = LaunchOptions.value(after: "-PoyomiTab"), let selected = AppTab(rawValue: raw) { tab = selected }
        if let raw = LaunchOptions.value(after: "-PoyomiOpenBook"), let index = Int(raw), library.books.indices.contains(index) {
            path = [.book(library.books[index].id)]
        }
        if LaunchOptions.arguments.contains("-PoyomiOpenUpdates") { path = [.updates] }
        if LaunchOptions.arguments.contains("-PoyomiOpenHistory") { path = [.history] }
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
        return SearchRequest(query: query, focus: query.isEmpty)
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

// MARK: - Floating tab bar

struct FloatingTabBar: View {
    @Binding var selection: AppTab
    /// Opens the search sheet: empty from a tap, a recent query from the long-press menu.
    var onSearch: (SearchRequest) -> Void
    @Environment(\.poyomiReduceMotion) private var reduceMotion
    @AppStorage(AppSettings.recentSourceSearchesKey) private var recentsRaw = ""
    @State private var searchTaps = 0
    @Namespace private var pill

    var body: some View {
        HStack(spacing: 12) {
            // A fixed-width track: the selected pill grows inside it and the others share what's left, so the
            // search button never shifts sideways when the tab changes.
            HStack(spacing: 2) {
                ForEach(AppTab.allCases) { tab in
                    tabButton(tab)
                }
            }
            .padding(5)
            .frame(maxWidth: .infinity)
            .glassBackground(Capsule())

            searchButton
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: 560)
        .shadow(color: .black.opacity(0.35), radius: 20, y: 10)
    }

    private func tabButton(_ tab: AppTab) -> some View {
        let selected = selection == tab
        return Button {
            guard !selected else { return }
            Haptics.select()
            withAnimation(reduceMotion ? Theme.fade : .spring(response: 0.44, dampingFraction: 0.78)) { selection = tab }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: tab.symbol)
                    .font(.system(size: 16, weight: .semibold))
                    .symbolEffect(.bounce, value: reduceMotion ? false : selected)
                if selected {
                    Text(tab.title)
                        .font(Theme.ui(14, .bold))
                        .lineLimit(1)
                        .fixedSize()
                        .transition(reduceMotion ? AnyTransition.opacity
                                    : AnyTransition.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.6, anchor: .leading)),
                                                  removal: .opacity.animation(.easeOut(duration: 0.1))))
                }
            }
            .foregroundStyle(selected ? Theme.ink : Theme.paper.opacity(0.72))
            .padding(.horizontal, selected ? 18 : 10)
            .frame(height: 48)
            .background {
                if selected {
                    Capsule()
                        .fill(Theme.accentGradient)
                        .shadow(color: Theme.amber.opacity(0.45), radius: 10, y: 4)
                        .matchedGeometryEffect(id: "pill", in: pill)
                }
            }
            .frame(maxWidth: selected ? nil : .infinity)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .layoutPriority(selected ? 1 : 0)
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var searchButton: some View {
        Button {
            // Soft, not rigid: this only opens a sheet, it doesn't commit anything.
            Haptics.soft()
            searchTaps += 1
            onSearch(SearchRequest())
        } label: {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Theme.amber)
                .symbolEffect(.bounce, value: reduceMotion ? 0 : searchTaps)
                .frame(width: 58, height: 58)
                .glassBackground(Circle(), interactive: true)
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle(scale: 0.86))
        .accessibilityLabel("Search")
        .accessibilityHint("Search every installed source")
        .contextMenu {
            // Only recent searches: with none, the menu is empty and doesn't open.
            let recents = Array(AppSettings.recentSourceSearches(from: recentsRaw).prefix(3))
            if !recents.isEmpty {
                Section("Recent") {
                    ForEach(recents, id: \.self) { recent in
                        Button {
                            onSearch(SearchRequest(query: recent, focus: false))
                        } label: { Label(recent, systemImage: "clock.arrow.circlepath") }
                    }
                }
            }
        }
    }
}
