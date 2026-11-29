import SwiftUI

/// All manga for one listing (a home page's "See all") or a home filter shortcut, with infinite scroll.
struct SourceResultsView: View {
    let route: SourceResultsRoute

    @Environment(SourceManager.self) private var sources
    @Environment(LibraryStore.self) private var library
    @State private var results: [SourceManga] = []
    @State private var page = 1
    @State private var hasNextPage = false
    @State private var loading = true
    @State private var loadingMore = false
    @State private var errorMessage: String?
    @State private var challengeSite: URL?
    @State private var websiteURL: URL?

    private var source: InstalledSource? { sources.source(route.sourceKey) }
    private let columns = [GridItem(.adaptive(minimum: 100, maximum: 170), spacing: 14, alignment: .top)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(source?.name ?? "")
                        .font(Theme.ui(13, .bold))
                        .textCase(.uppercase)
                        .tracking(1.6)
                        .foregroundStyle(Theme.ember)
                    Text(route.title)
                        .font(Theme.display(32, .bold))
                        .foregroundStyle(Theme.paper)
                }
                content
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 60)
        }
        .scrollIndicators(.hidden)
        .background(AmbientBackground(tint: Theme.ember))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .refreshable { await load() }
        .task { await load() }
        .sheet(item: Binding(get: { websiteURL.map(IdentifiedURL.init) }, set: { websiteURL = $0?.url })) { item in
            SourceWebsiteView(url: item.url)
        }
    }

    @ViewBuilder
    private var content: some View {
        if loading && results.isEmpty {
            LazyVGrid(columns: columns, spacing: 22) {
                ForEach(0..<9, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.white.opacity(0.05))
                        .aspectRatio(2 / 3, contentMode: .fit)
                        .overlay(ShimmerOverlay().clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous)))
                        .staggered(index, delayStep: 0.04)
                }
            }
        } else if let errorMessage, results.isEmpty {
            VStack(spacing: 14) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 32, weight: .light))
                    .foregroundStyle(Theme.ember)
                Text(errorMessage)
                    .font(Theme.ui(14))
                    .foregroundStyle(Theme.secondaryText)
                    .multilineTextAlignment(.center)
                HStack(spacing: 10) {
                    Button("Retry") { Task { await load() } }
                        .buttonStyle(SecondaryButtonStyle())
                    if let url = challengeSite ?? source?.baseURL.flatMap({ URL(string: $0) }) {
                        Button("Open website") { websiteURL = url }
                            .buttonStyle(PrimaryButtonStyle(tint: Theme.ember))
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 40)
        } else if results.isEmpty {
            Text("Nothing here yet.")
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
                    .dealIn(index, columns: 3)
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

    private func load() async {
        guard let source else {
            loading = false
            errorMessage = SourceError.notInstalled.localizedDescription
            return
        }
        loading = true
        errorMessage = nil
        challengeSite = nil
        defer { loading = false }
        do {
            let result = try await sources.results(source, for: route.kind, page: 1)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                results = result.entries
                page = 1
                hasNextPage = result.hasNextPage
            }
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            errorMessage = error.localizedDescription
            challengeSite = (error as? SourceError)?.challengeSite
        }
    }

    private func loadMore() async {
        guard let source, hasNextPage, !loadingMore, !loading else { return }
        loadingMore = true
        defer { loadingMore = false }
        do {
            let result = try await sources.results(source, for: route.kind, page: page + 1)
            let known = Set(results.map(\.key))
            results += result.entries.filter { !known.contains($0.key) }
            page += 1
            hasNextPage = result.hasNextPage && !result.entries.isEmpty
        } catch {
            hasNextPage = false
        }
    }
}
