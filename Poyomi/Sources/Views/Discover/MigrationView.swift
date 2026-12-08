import SwiftUI

/// What the migration sheet works on, captured when it opens: once migrated, the library book points elsewhere.
struct MigrationRequest: Identifiable {
    let bookID: UUID
    let series: SeriesLink
    var id: UUID { bookID }
}

/// Moves a library series to another source: searches the other sources for its title, previews how much reading
/// progress carries over to the picked match, then repoints the library entry.
struct MigrationView: View {
    let request: MigrationRequest
    /// Called with the series' new page once the library entry has moved, just before the sheet closes.
    var onMigrated: (SeriesRoute) -> Void

    @Environment(SourceManager.self) private var sources
    @Environment(LibraryStore.self) private var library
    @Environment(DownloadStore.self) private var downloads
    @Environment(\.dismiss) private var dismiss
    @State private var model: GlobalSearchModel
    @State private var query: String
    @State private var candidate: Candidate?
    @State private var detailsTask: Task<Void, Never>?
    @State private var websiteURL: URL?
    @State private var websiteTarget: WebsiteTarget?
    @State private var migrating = false
    @State private var migratedRoute: SeriesRoute?
    @State private var oldDownloads: DownloadUsage?
    @State private var askDeleteDownloads = false
    @FocusState private var searchFocused: Bool

    init(request: MigrationRequest, onMigrated: @escaping (SeriesRoute) -> Void) {
        self.request = request
        self.onMigrated = onMigrated
        _model = State(initialValue: GlobalSearchModel(excluding: [request.series.sourceKey]))
        _query = State(initialValue: request.series.manga.title)
    }

    /// A search result picked as the target, and how far loading its chapters got.
    private struct Candidate: Equatable {
        enum Phase: Equatable {
            case loading
            case ready(SourceManga, MigrationPlan)
            case failed(String)
            case challenge(URL)
        }

        var source: InstalledSource
        var manga: SourceManga
        var phase: Phase

        func matches(_ source: InstalledSource, _ manga: SourceManga) -> Bool {
            self.source.key == source.key && self.manga.key == manga.key
        }
    }

    /// What to retry once the website sheet (opened to pass a bot check) closes.
    private enum WebsiteTarget {
        case search(sourceKey: String)
        case details
    }

    private struct RankedManga: Identifiable {
        let manga: SourceManga
        let score: Double
        let exact: Bool
        var id: String { manga.key }
    }

    private var targets: [InstalledSource] { model.searchedSources(sources) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                        .padding(.horizontal, 20)
                    searchField
                        .padding(.horizontal, 20)
                    content
                }
                .padding(.top, 8)
                .padding(.bottom, 40)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.immediately)
            .background(AmbientBackground(tint: Theme.ember))
            .safeAreaInset(edge: .bottom) {
                if let candidate {
                    previewPanel(candidate)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .navigationTitle("Migrate")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(migrating)
                }
            }
        }
        .presentationCornerRadius(36)
        .presentationBackground(Theme.ink)
        // Once the entry has moved, the sheet closes through `finish` so the series page can follow it.
        .interactiveDismissDisabled(migrating)
        .onAppear { model.run(query: query, sources: sources) }
        .onDisappear {
            // Swift tasks only: the engine's other jobs (the series page underneath) are left alone.
            detailsTask?.cancel()
            model.suspend()
        }
        .onChange(of: query) { _, text in
            if candidate != nil { closePreview(resume: false) }
            model.schedule(query: text, sources: sources)
        }
        .sheet(item: Binding(get: { websiteURL.map(IdentifiedURL.init) }, set: { websiteURL = $0?.url }),
               onDismiss: { retryAfterWebsite() }) { item in
            SourceWebsiteView(url: item.url)
        }
        .confirmationDialog("Delete downloads from \(request.series.sourceName)?", isPresented: $askDeleteDownloads,
                            titleVisibility: .visible) {
            Button("Delete Downloads", role: .destructive) {
                downloads.deleteSeries(sourceKey: request.series.sourceKey, mangaKey: request.series.manga.key)
            }
            Button("Keep Downloads", role: .cancel) {}
        } message: {
            Text("\(oldDownloads?.label ?? "Downloaded chapters") from \(request.series.sourceName) won't appear on this series anymore.")
        }
        .onChange(of: askDeleteDownloads) { _, shown in
            guard !shown, migratedRoute != nil else { return }
            // Let the dialog finish closing first; dismissing the sheet mid-transition can be ignored.
            Task {
                try? await Task.sleep(for: .milliseconds(300))
                finish()
            }
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("From \(request.series.sourceName)")
                .font(Theme.ui(13, .bold))
                .textCase(.uppercase)
                .tracking(1.6)
                .foregroundStyle(Theme.ember)
                .lineLimit(1)
            Text(request.series.manga.title)
                .font(Theme.display(28, .bold))
                .foregroundStyle(Theme.paper)
                .lineLimit(3)
            Text("Pick the same series on another source. Read chapters are matched by chapter number.")
                .font(Theme.ui(14))
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.ember)
            TextField("Search other sources", text: $query)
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
        if targets.isEmpty {
            message("No other sources to search. Install another source from Discover first.")
        } else if model.query.isEmpty {
            message("Type a title to search \(targets.count) \(targets.count == 1 ? "source" : "sources").")
        } else {
            LazyVStack(alignment: .leading, spacing: 26) {
                ForEach(Array(targets.enumerated()), id: \.element.id) { index, source in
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
        // No state means about to search, or paused while a candidate's chapters load.
        let state = model.states[source.key]
        let paused = state == nil && candidate != nil
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                SourceIcon(url: source.iconURL, name: source.name, size: 26)
                Text(source.name)
                    .font(Theme.ui(16, .bold))
                    .foregroundStyle(Theme.paper)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if paused {
                    Text("Paused")
                        .font(Theme.ui(13, .medium))
                        .foregroundStyle(Theme.tertiaryText)
                } else {
                    status(state ?? .searching)
                }
            }
            .padding(.horizontal, 20)

            if !paused {
                switch state ?? .searching {
                case .searching:
                    placeholderRow
                case .results(let entries):
                    resultsRow(source, entries: ranked(entries))
                case .empty, .unsupported:
                    EmptyView()
                case .failed(let text):
                    problem(text, symbol: "exclamationmark.triangle", source: source, site: nil)
                case .challenge(let site):
                    problem(SourceError.challenge(site).localizedDescription, symbol: "checkmark.shield", source: source, site: site)
                }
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
        case .empty, .unsupported:
            Text("No results")
                .font(Theme.ui(13, .medium))
                .foregroundStyle(Theme.tertiaryText)
        case .failed, .challenge:
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.ember)
        }
    }

    /// Best title match first: the source's own order often puts spin-offs and novels ahead of the series itself.
    /// Scored against both the series' title and the typed query, so searching an alternative title still ranks well.
    private func ranked(_ entries: [SourceManga]) -> [RankedManga] {
        let titles = [request.series.manga.title, model.query]
        let exactTitles = Set(titles.map { TitleMatch.normalize($0) }.filter { !$0.isEmpty })
        var scored: [(offset: Int, item: RankedManga)] = []
        for (offset, manga) in entries.enumerated() {
            let score = titles.map { TitleMatch.score(manga.title, $0) }.max() ?? 0
            let exact = exactTitles.contains(TitleMatch.normalize(manga.title))
            scored.append((offset: offset, item: RankedManga(manga: manga, score: score, exact: exact)))
        }
        scored.sort { $0.item.score == $1.item.score ? $0.offset < $1.offset : $0.item.score > $1.item.score }
        return scored.map { $0.item }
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

    private func resultsRow(_ source: InstalledSource, entries: [RankedManga]) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(entries) { entry in
                    let selected = candidate?.matches(source, entry.manga) == true
                    Button {
                        pick(source, entry.manga)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            GlobalSearchTile(sourceKey: source.key, manga: entry.manga,
                                             inLibrary: library.book(forSeries: source.key, mangaKey: entry.manga.key) != nil)
                                .overlay(alignment: .top) {
                                    if selected {
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .strokeBorder(Theme.amber, lineWidth: 2.5)
                                            .frame(width: GlobalSearchTile.width, height: GlobalSearchTile.width * 1.5)
                                    }
                                }
                            if entry.exact {
                                Label("Exact title", systemImage: "checkmark.seal.fill")
                                    .font(Theme.ui(11, .bold))
                                    .foregroundStyle(Theme.sage)
                                    .lineLimit(1)
                            }
                        }
                        .frame(width: GlobalSearchTile.width, alignment: .leading)
                    }
                    .buttonStyle(PressableStyle(scale: 0.93))
                    .disabled(migrating)
                    .accessibilityLabel(entry.exact ? "\(entry.manga.title), exact title" : entry.manga.title)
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
                        websiteTarget = .search(sourceKey: source.key)
                        websiteURL = site
                    }
                    .buttonStyle(PrimaryButtonStyle(tint: Theme.ember))
                }
            }
        }
        .card(padding: 14, radius: 22)
        .padding(.horizontal, 20)
    }

    // MARK: Preview

    private func previewPanel(_ candidate: Candidate) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                SourceCoverView(sourceKey: candidate.source.key, manga: candidate.manga, cornerRadius: 6, shadow: false)
                    .frame(width: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text(candidate.manga.title)
                        .font(Theme.display(17, .bold))
                        .foregroundStyle(Theme.paper)
                        .lineLimit(2)
                    Text("on \(candidate.source.name)")
                        .font(Theme.ui(13, .semibold))
                        .foregroundStyle(Theme.amber)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }

            switch candidate.phase {
            case .loading:
                HStack(spacing: 10) {
                    ProgressView().tint(Theme.amber).controlSize(.small)
                    Text("Loading chapters…")
                        .font(Theme.ui(14))
                        .foregroundStyle(Theme.secondaryText)
                }
            case .ready(let manga, let plan):
                planSummary(plan, source: candidate.source, manga: manga)
            case .failed(let text):
                notice(text, symbol: "exclamationmark.triangle", tint: Theme.ember)
            case .challenge(let site):
                notice(SourceError.challenge(site).localizedDescription, symbol: "checkmark.shield", tint: Theme.ember)
            }

            HStack(spacing: 10) {
                Button("Cancel") { closePreview(resume: true) }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(migrating)
                primaryAction(candidate)
            }
        }
        .padding(18)
        .glassBackground(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private func planSummary(_ plan: MigrationPlan, source: InstalledSource, manga: SourceManga) -> some View {
        let chapters = plan.link.chapters ?? []
        let totalRead = plan.mappedRead + plan.unmappedRead
        VStack(alignment: .leading, spacing: 8) {
            if chapters.isEmpty {
                notice("No chapters found for this series on \(source.name).", symbol: "exclamationmark.triangle", tint: Theme.ember)
            } else {
                Text("\(Migration.rangeLabel(chapters)) on \(source.name)")
                    .font(Theme.ui(14, .semibold))
                    .foregroundStyle(Theme.paper)
                if totalRead > 0 {
                    Text(plan.unmappedRead > 0
                         ? "\(plan.mappedRead) of \(totalRead) read chapters carried over · \(plan.unmappedRead) not found"
                         : "All \(totalRead) read chapters carried over")
                        .font(Theme.ui(13))
                        .foregroundStyle(plan.unmappedRead > 0 ? Theme.amber : Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("No read chapters to carry over")
                        .font(Theme.ui(13))
                        .foregroundStyle(Theme.secondaryText)
                }
                if let resume = plan.link.lastChapterTitle {
                    Text("Continue from \(resume)")
                        .font(Theme.ui(13))
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                }
            }
            if let blocker = duplicateBook(source: source, manga: manga) {
                notice("“\(blocker.title)” is already in your library from \(source.name). Remove it first to migrate here.",
                       symbol: "books.vertical", tint: Theme.amber)
            }
        }
    }

    private func notice(_ text: String, symbol: String, tint: Color) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)
            Text(text)
                .font(Theme.ui(13))
                .foregroundStyle(Theme.secondaryText)
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func primaryAction(_ candidate: Candidate) -> some View {
        switch candidate.phase {
        case .loading:
            Button("Migrate") {}
                .buttonStyle(PrimaryButtonStyle(tint: Theme.amber))
                .disabled(true)
                .opacity(0.5)
        case .ready(let manga, let plan):
            Button {
                Task { await migrate(to: candidate.source, manga: manga) }
            } label: {
                HStack(spacing: 8) {
                    if migrating { ProgressView().tint(Theme.ink) }
                    Text("Migrate")
                }
            }
            .buttonStyle(PrimaryButtonStyle(tint: Theme.amber))
            .disabled(isBlocked(plan, source: candidate.source, manga: manga) || migrating)
            .opacity(isBlocked(plan, source: candidate.source, manga: manga) ? 0.5 : 1)
        case .failed:
            Button("Retry") {
                Haptics.tap()
                loadDetails()
            }
            .buttonStyle(PrimaryButtonStyle(tint: Theme.ember))
        case .challenge(let site):
            Button("Open website") {
                websiteTarget = .details
                websiteURL = site
            }
            .buttonStyle(PrimaryButtonStyle(tint: Theme.ember))
        }
    }

    /// Nothing to migrate to, or the target would duplicate another library entry.
    private func isBlocked(_ plan: MigrationPlan, source: InstalledSource, manga: SourceManga) -> Bool {
        (plan.link.chapters ?? []).isEmpty || duplicateBook(source: source, manga: manga) != nil
    }

    /// Another library book already following this series: migrating onto it would leave two entries for one series.
    private func duplicateBook(source: InstalledSource, manga: SourceManga) -> Book? {
        guard let existing = library.book(forSeries: source.key, mangaKey: manga.key), existing.id != request.bookID else { return nil }
        return existing
    }

    // MARK: Actions

    private func pick(_ source: InstalledSource, _ manga: SourceManga) {
        guard candidate?.matches(source, manga) != true else { return }
        Haptics.select()
        searchFocused = false
        // The engine runs one job at a time: pause the remaining searches so these details don't queue behind them.
        model.suspend()
        withAnimation(Theme.spring) { candidate = Candidate(source: source, manga: manga, phase: .loading) }
        loadDetails()
    }

    /// Fetches the candidate's chapter list fresh (a cached list could be stale) and works out the plan.
    private func loadDetails() {
        guard let picked = candidate else { return }
        detailsTask?.cancel()
        candidate?.phase = .loading
        detailsTask = Task {
            let phase: Candidate.Phase
            do {
                let detailed = try await sources.details(picked.source, manga: picked.manga, refresh: true)
                let series = library.book(request.bookID)?.series ?? request.series
                phase = .ready(detailed, Migration.plan(series, to: picked.source, manga: detailed))
            } catch is CancellationError {
                return
            } catch {
                if let site = (error as? SourceError)?.challengeSite {
                    phase = .challenge(site)
                } else {
                    phase = .failed(error.localizedDescription)
                }
            }
            // A cancelled load must not overwrite the candidate that replaced it.
            guard !Task.isCancelled, candidate?.matches(picked.source, picked.manga) == true else { return }
            withAnimation(Theme.spring) { candidate?.phase = phase }
        }
    }

    private func closePreview(resume: Bool) {
        detailsTask?.cancel()
        detailsTask = nil
        withAnimation(Theme.spring) { candidate = nil }
        // Picks up the searches paused while the candidate loaded.
        if resume { model.run(query: query, sources: sources) }
    }

    private func retryAfterWebsite() {
        guard let target = websiteTarget else { return }
        websiteTarget = nil
        switch target {
        case .search(let key):
            if let source = sources.source(key), model.states[key]?.needsRetry == true {
                model.retry(source, sources: sources)
            }
        case .details:
            if case .challenge = candidate?.phase { loadDetails() }
        }
    }

    private func migrate(to source: InstalledSource, manga: SourceManga) async {
        guard !migrating else { return }
        migrating = true
        var cover: Data?
        if let url = manga.cover { cover = await sources.coverData(source.key, url: url) }
        // Planned again from the stored series in case anything changed while the preview was open.
        guard let series = library.book(request.bookID)?.series else {
            migrating = false
            return
        }
        let plan = Migration.plan(series, to: source, manga: manga)
        library.migrateSeries(request.bookID, to: plan.link, coverData: cover)
        Haptics.success()
        migratedRoute = SeriesRoute(sourceKey: source.key, manga: plan.link.manga)
        // Queued chapters of the old series would finish as downloads nothing shows (and hold up the engine).
        downloads.cancelDownloads(sourceKey: series.sourceKey, mangaKey: series.manga.key)
        let usage = downloads.usage(sourceKey: series.sourceKey, mangaKey: series.manga.key)
        if usage.chapters > 0 {
            oldDownloads = usage
            askDeleteDownloads = true
        } else {
            finish()
        }
    }

    private func finish() {
        guard let route = migratedRoute else { return }
        migratedRoute = nil
        onMigrated(route)
        dismiss()
    }
}
