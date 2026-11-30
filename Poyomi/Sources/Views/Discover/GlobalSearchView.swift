import SwiftUI

/// Searches every installed source at once, one row of covers per source, filled in as each source answers.
struct GlobalSearchView: View {
    @Environment(SourceManager.self) private var sources
    @Environment(LibraryStore.self) private var library
    @State private var model = GlobalSearchModel()
    @State private var query: String
    @State private var websiteURL: URL?
    /// The source whose bot check the website sheet is open for, retried when the sheet closes.
    @State private var websiteSourceKey: String?
    @State private var didAppear = false
    @FocusState private var searchFocused: Bool

    init(query: String) {
        _query = State(initialValue: query)
    }

    private var eligible: [InstalledSource] { GlobalSearchModel.eligibleSources(sources) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                    .padding(.horizontal, 20)
                searchField
                    .padding(.horizontal, 20)
                content
            }
            .padding(.bottom, 60)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .background(AmbientBackground(tint: Theme.ember))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .onAppear {
            // Also resumes the sources interrupted when a series page was pushed on top.
            model.run(query: query, sources: sources)
            guard !didAppear else { return }
            didAppear = true
            // Focus only when there's nothing to show yet; otherwise the keyboard would cover the results.
            if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { searchFocused = true }
        }
        // Frees the single engine thread for the screen pushed on top.
        .onDisappear { model.suspend() }
        .onChange(of: query) { _, text in model.schedule(query: text, sources: sources) }
        .sheet(item: Binding(get: { websiteURL.map(IdentifiedURL.init) }, set: { websiteURL = $0?.url }), onDismiss: { retryChallenged() }) { item in
            SourceWebsiteView(url: item.url)
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(eligible.count) \(eligible.count == 1 ? "source" : "sources")")
                .font(Theme.ui(13, .bold))
                .textCase(.uppercase)
                .tracking(1.6)
                .foregroundStyle(Theme.ember)
            Text("Search everywhere")
                .font(Theme.display(32, .bold))
                .foregroundStyle(Theme.paper)
        }
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.ember)
            TextField("Search all sources", text: $query)
                .font(Theme.ui(16))
                .foregroundStyle(Theme.paper)
                .focused($searchFocused)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .onSubmit { model.run(query: query, sources: sources, retryFailures: true) }
            if !query.isEmpty {
                Button {
                    withAnimation(.snappy) { query = "" }
                    searchFocused = true
                } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.tertiaryText) }
                .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 50)
        .glassBackground(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .animation(.snappy, value: query.isEmpty)
    }

    // MARK: Results

    @ViewBuilder
    private var content: some View {
        if eligible.isEmpty {
            message("No sources to search. Install sources from Discover first.")
        } else if model.query.isEmpty {
            message("Type a title to search all \(eligible.count) \(eligible.count == 1 ? "source" : "sources") at once.")
        } else {
            LazyVStack(alignment: .leading, spacing: 26) {
                ForEach(Array(eligible.enumerated()), id: \.element.id) { index, source in
                    section(source)
                        .staggered(index, delayStep: 0.03)
                }
            }
            .padding(.top, 4)
        }
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(Theme.ui(15))
            .foregroundStyle(Theme.secondaryText)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 20)
            .padding(.vertical, 50)
    }

    private func section(_ source: InstalledSource) -> some View {
        // No state yet means the search is about to start (or restart after returning to this screen).
        let state = model.states[source.key] ?? .searching
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                SourceIcon(url: source.iconURL, name: source.name, size: 26)
                Text(source.name)
                    .font(Theme.ui(16, .bold))
                    .foregroundStyle(Theme.paper)
                    .lineLimit(1)
                Spacer(minLength: 8)
                status(state)
            }
            .padding(.horizontal, 20)

            switch state {
            case .searching:
                placeholderRow
            case .results(let entries):
                resultsRow(source, entries: entries)
            case .empty:
                EmptyView()
            case .failed(let text):
                problem(text, symbol: "exclamationmark.triangle", source: source, site: nil)
            case .challenge(let site):
                problem(SourceError.challenge(site).localizedDescription, symbol: "checkmark.shield", source: source, site: site)
            }
        }
        .animation(.easeOut(duration: 0.25), value: state)
    }

    @ViewBuilder
    private func status(_ state: GlobalSearchModel.SourceState) -> some View {
        switch state {
        case .searching:
            ProgressView().tint(Theme.amber).controlSize(.small)
        case .results(let entries):
            Text("\(entries.count)")
                .font(Theme.ui(13, .bold))
                .foregroundStyle(Theme.secondaryText)
                .monospacedDigit()
        case .empty:
            Text("No results")
                .font(Theme.ui(13, .medium))
                .foregroundStyle(Theme.tertiaryText)
        case .failed, .challenge:
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.ember)
        }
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
            .padding(.horizontal, 20)
        }
        .scrollDisabled(true)
        .scrollIndicators(.hidden)
    }

    private func resultsRow(_ source: InstalledSource, entries: [SourceManga]) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(entries) { manga in
                    NavigationLink(value: Route.series(SeriesRoute(sourceKey: source.key, manga: manga))) {
                        GlobalSearchTile(sourceKey: source.key, manga: manga,
                                         inLibrary: library.book(forSeries: source.key, mangaKey: manga.key) != nil)
                    }
                    .buttonStyle(PressableStyle(scale: 0.93))
                }
            }
            .padding(.horizontal, 20)
        }
        .scrollIndicators(.hidden)
    }

    private func problem(_ text: String, symbol: String, source: InstalledSource, site: URL?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.ember)
                Text(text)
                    .font(Theme.ui(13))
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                Button("Retry") {
                    Haptics.tap()
                    model.retry(source, sources: sources)
                }
                .buttonStyle(SecondaryButtonStyle())
                if let site {
                    Button("Open website") {
                        websiteSourceKey = source.key
                        websiteURL = site
                    }
                    .buttonStyle(PrimaryButtonStyle(tint: Theme.ember))
                }
            }
        }
        .card(padding: 14, radius: 22)
        .padding(.horizontal, 20)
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
    static let width: CGFloat = 104

    let sourceKey: String
    let manga: SourceManga
    var inLibrary = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            SourceCoverView(sourceKey: sourceKey, manga: manga)
                .overlay(alignment: .bottomLeading) {
                    if inLibrary {
                        HStack(spacing: 3) {
                            Image(systemName: "bookmark.fill").font(.system(size: 8, weight: .bold))
                            Text("In library").font(Theme.ui(10, .bold))
                        }
                        .foregroundStyle(Theme.ink)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Theme.amber))
                        .padding(6)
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
