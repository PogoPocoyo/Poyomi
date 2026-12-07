import SwiftUI
import UIKit

struct ReaderLaunch: Identifiable {
    let id = UUID()
    let chapters: [SourceChapter]
    let index: Int
    let startPage: Int
}

/// Detail page for a manga / manhwa from a source, whether or not it's in the library.
struct SeriesDetailView: View {
    let sourceKey: String
    let initialManga: SourceManga

    @Environment(SourceManager.self) private var sources
    @Environment(LibraryStore.self) private var library
    @Environment(DownloadStore.self) private var downloads
    @Environment(AppRouter.self) private var router
    @Environment(\.poyomiReduceMotion) private var reduceMotion
    @State private var manga: SourceManga?
    @State private var loading = true
    @State private var errorMessage: String?
    @State private var newestFirst = true
    @State private var summaryExpanded = false
    @State private var adding = false
    @State private var launch: ReaderLaunch?
    @State private var websiteURL: URL?
    @State private var backdrop: UIImage?
    @State private var heroIn = false
    @State private var confirmRemove = false
    @State private var migration: MigrationRequest?
    /// Where the series moved to, followed once the migration sheet has closed.
    @State private var migratedRoute: SeriesRoute?

    init(sourceKey: String, manga: SourceManga) {
        self.sourceKey = sourceKey
        self.initialManga = manga
    }

    private var source: InstalledSource? { sources.source(sourceKey) }
    private var current: SourceManga { manga ?? initialManga }
    private var book: Book? { library.book(forSeries: sourceKey, mangaKey: initialManga.key) }
    /// Reading order and the read set, worked out once per change instead of on every access: the page redraws
    /// on each download progress tick, and long series have thousands of chapters.
    @State private var memo = SeriesMemo()
    private var chapters: [SourceChapter] { memo.readingOrder(current.chapters ?? []) }
    private var readKeys: Set<String> { memo.readSet(book?.series?.readChapters ?? []) }
    private var tint: Color { book?.tint ?? Theme.ember }

    /// The chapter list saved with the library entry, else the downloaded chapters, for browsing without the source.
    private var offlineManga: SourceManga? {
        var copy = book?.series?.manga ?? initialManga
        if let stored = book?.series?.chapters, !stored.isEmpty {
            copy.chapters = stored
        } else {
            let local = downloads.downloadedChapters(sourceKey: sourceKey, mangaKey: initialManga.key)
            guard !local.isEmpty else { return nil }
            copy.chapters = local
        }
        return copy
    }

    /// Found by an update check and not read yet. Opening the series doesn't clear this; reading the chapter does.
    private func isNew(_ chapter: SourceChapter) -> Bool {
        guard let book, let series = book.series else { return false }
        return series.isNew(chapter, in: library.updates, bookID: book.id)
    }

    private func downloadState(_ chapter: SourceChapter) -> DownloadState? {
        downloads.state(sourceKey: sourceKey, mangaKey: current.key, chapterKey: chapter.key)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                hero
                actions
                if let summary = current.description, !summary.isEmpty { summaryCard(summary) }
                if let tags = current.tags, !tags.isEmpty { tagsCard(tags) }
                chaptersSection
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 60)
        }
        .scrollIndicators(.hidden)
        .background { backdropView }
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Reading mode", selection: Binding(get: { book?.series?.mode ?? current.suggestedMode },
                                                              set: { mode in if let book { library.setReadingMode(mode, for: book.id) } })) {
                        ForEach(ReaderMode.allCases) { mode in Label(mode.title, systemImage: mode.symbol).tag(mode) }
                    }
                    .disabled(book == nil)
                    if let book {
                        Toggle(isOn: Binding(get: { self.book?.series?.autoDownload ?? false },
                                             set: { library.setAutoDownload($0, for: book.id) })) {
                            Label("Download New Chapters", systemImage: "arrow.down.circle")
                        }
                    }
                    if let link = current.url ?? source?.baseURL, let url = URL(string: link) {
                        Button { websiteURL = url } label: { Label("Open Website", systemImage: "globe") }
                    }
                    Button { Task { await load(refresh: true) } } label: { Label("Refresh Chapters", systemImage: "arrow.clockwise") }
                    if let book, let series = book.series {
                        Button { migration = MigrationRequest(bookID: book.id, series: series) } label: {
                            Label("Migrate to Another Source…", systemImage: "arrow.triangle.swap")
                        }
                    }
                    if book != nil {
                        Divider()
                        Button(role: .destructive) { confirmRemove = true } label: { Label("Remove from Library", systemImage: "trash") }
                    }
                } label: {
                    Image(systemName: "ellipsis").foregroundStyle(Theme.paper)
                }
            }
        }
        .task { await load(refresh: false) }
        .fullScreenCover(item: $launch) { launch in
            if let source {
                ReaderView(source: source, manga: current, chapters: launch.chapters, startIndex: launch.index,
                           startPage: launch.startPage, bookID: book?.id,
                           mode: book?.series?.mode ?? current.suggestedMode)
            }
        }
        .sheet(item: Binding(get: { websiteURL.map(IdentifiedURL.init) }, set: { websiteURL = $0?.url })) { item in
            SourceWebsiteView(url: item.url)
        }
        .sheet(item: $migration, onDismiss: followMigration) { request in
            MigrationView(request: request) { migratedRoute = $0 }
        }
        .confirmationDialog("Remove from your library?", isPresented: $confirmRemove, titleVisibility: .visible) {
            if let book, downloads.usage(for: book).chapters > 0 {
                Button("Remove and Delete Downloads", role: .destructive) { removeFromLibrary(book, deletingDownloads: true) }
                Button("Remove, Keep Downloads", role: .destructive) { removeFromLibrary(book, deletingDownloads: false) }
            } else {
                Button("Remove", role: .destructive) { if let book { removeFromLibrary(book, deletingDownloads: false) } }
            }
        } message: {
            if let book {
                Text(downloads.removalMessage(for: book, base: "Reading progress for this series will be lost."))
            } else {
                Text("Reading progress for this series will be lost.")
            }
        }
    }

    /// This page belongs to the old source; once the library entry has moved, show the new source's page in its place.
    private func followMigration() {
        guard let route = migratedRoute else { return }
        migratedRoute = nil
        router.replaceTop(with: .series(route))
    }

    /// Whether another source might have this series, for the "Find on another source" fallback.
    private var canSearchElsewhere: Bool {
        GlobalSearchModel.eligibleSources(sources).contains { $0.key != sourceKey }
    }

    /// When this source can't load the series: library series can migrate; others open global search for the title.
    @ViewBuilder
    private func findElsewhere<S: ButtonStyle>(_ style: S) -> some View {
        if canSearchElsewhere {
            if let book, let series = book.series {
                Button { migration = MigrationRequest(bookID: book.id, series: series) } label: {
                    Label("Find on another source", systemImage: "arrow.triangle.swap")
                }
                .buttonStyle(style)
            } else {
                Button {
                    router.openSearch(SearchRequest(query: current.title, focus: false))
                } label: {
                    Label("Find on another source", systemImage: "arrow.triangle.swap")
                }
                .buttonStyle(style)
            }
        }
    }

    private func removeFromLibrary(_ book: Book, deletingDownloads: Bool) {
        if deletingDownloads { downloads.deleteDownloads(for: book) }
        withAnimation { library.delete(book.id) }
    }

    // MARK: Loading

    private func load(refresh: Bool) async {
        guard let source else {
            loading = false
            if manga == nil { manga = offlineManga }
            errorMessage = "The source for this series isn't installed. Reinstall it from Discover → Sources."
            return
        }
        if !refresh, let cached = sources.cachedDetails(sourceKey, initialManga) {
            manga = cached
            loading = false
        }
        loading = manga == nil || refresh
        errorMessage = nil
        do {
            let detailed = try await sources.details(source, manga: initialManga, refresh: refresh)
            withAnimation(.spring(response: 0.5, dampingFraction: 0.85)) {
                manga = detailed
                loading = false
            }
            if let book {
                let found = library.refreshSeries(book.id, with: detailed, sourceKey: sourceKey)
                // Chapters first seen here won't be reported again by the update checker, so auto-download them now.
                if !found.isEmpty, book.series?.autoDownload == true {
                    let keys = Set(found.map(\.chapterKey))
                    downloads.enqueue((detailed.chapters ?? []).readingOrder.filter { keys.contains($0.key) },
                                      source: source, manga: detailed)
                }
            }
            if LaunchOptions.arguments.contains("-PoyomiOpenReader"), launch == nil, !chapters.isEmpty {
                launch = ReaderLaunch(chapters: chapters, index: 0, startPage: 0)
            }
        } catch {
            guard !Task.isCancelled else { return }
            loading = false
            if (current.chapters ?? []).isEmpty, let offline = offlineManga { manga = offline }
            errorMessage = error.localizedDescription
        }
        if backdrop == nil, let url = current.cover, let data = await sources.coverData(sourceKey, url: url) {
            let image = await Task.detached { SourceImageCache.downsample(data, maxWidth: 300) }.value
            withAnimation(.easeOut(duration: 0.6)) { backdrop = image }
        }
    }

    // MARK: Hero

    private var backdropView: some View {
        ZStack(alignment: .top) {
            Theme.ink
            if let backdrop {
                Image(uiImage: backdrop)
                    .resizable()
                    .scaledToFill()
                    .frame(height: 560)
                    .frame(maxWidth: .infinity)
                    .clipped()
                    .blur(radius: 50)
                    .opacity(0.6)
                    .mask(LinearGradient(colors: [.black, .black.opacity(0.5), .clear], startPoint: .top, endPoint: .bottom))
                    .transition(.opacity)
            }
            RadialGradient(colors: [tint.opacity(0.35), .clear], center: .top, startRadius: 10, endRadius: 460)
                .frame(height: 620)
        }
        .ignoresSafeArea()
    }

    private var hero: some View {
        VStack(spacing: 16) {
            Group {
                if let book, book.coverFile != nil {
                    CoverView(book: book, cornerRadius: 12, shadow: false)
                } else {
                    SourceCoverView(sourceKey: sourceKey, manga: current, cornerRadius: 12, shadow: false)
                }
            }
            .frame(width: 180)
            .shadow(color: tint.opacity(0.5), radius: 36, y: 22)
            .shadow(color: .black.opacity(0.5), radius: 14, y: 12)
            .rotation3DEffect(.degrees(heroIn || reduceMotion ? 0 : 24), axis: (x: 1, y: 0, z: 0), perspective: 0.5)
            .scaleEffect(heroIn || reduceMotion ? 1 : 0.88)
            .padding(.top, 16)

            VStack(spacing: 8) {
                Text(current.title)
                    .font(Theme.display(28, .bold))
                    .foregroundStyle(Theme.paper)
                    .multilineTextAlignment(.center)
                if !current.creators.isEmpty {
                    Text(current.creators.joined(separator: ", "))
                        .font(Theme.ui(16, .medium))
                        .foregroundStyle(tint)
                        .multilineTextAlignment(.center)
                }
                HStack(spacing: 8) {
                    if let status = current.statusLabel { TagChip(text: status, symbol: "circle.fill", tint: current.status == "Ongoing" ? Theme.sage : Theme.mist) }
                    if let source { TagChip(text: source.name, symbol: "puzzlepiece.extension.fill", tint: Theme.amber) }
                    if !chapters.isEmpty { TagChip(text: "\(chapters.count) ch.", tint: Theme.paper) }
                }
            }
            .staggered(1)
        }
        .onAppear { withAnimation(.spring(response: 0.75, dampingFraction: 0.7)) { heroIn = true } }
    }

    // MARK: Actions

    private var continueTarget: (index: Int, page: Int, label: String)? {
        let chapters = chapters
        let readKeys = readKeys
        guard !chapters.isEmpty else { return nil }
        if let series = book?.series, let last = series.lastChapterKey, let index = chapters.firstIndex(where: { $0.key == last }) {
            if readKeys.contains(last), index + 1 < chapters.count {
                return (index + 1, 0, "Continue · \(chapters[index + 1].shortTitle)")
            }
            return (index, series.lastPage, "Continue · \(chapters[index].shortTitle)")
        }
        if let firstUnread = chapters.firstIndex(where: { !readKeys.contains($0.key) }), !readKeys.isEmpty {
            return (firstUnread, 0, "Continue · \(chapters[firstUnread].shortTitle)")
        }
        return (0, 0, "Start reading")
    }

    private var actions: some View {
        VStack(spacing: 12) {
            if let target = continueTarget {
                Button {
                    Haptics.rigid()
                    launch = ReaderLaunch(chapters: chapters, index: target.index, startPage: target.page)
                } label: {
                    Label(target.label, systemImage: "book.pages.fill")
                }
                .buttonStyle(PrimaryButtonStyle(tint: tint))
                .disabled(source == nil)
                .transition(.scale(scale: 0.9).combined(with: .opacity))
            }
            if let book {
                HStack(spacing: 10) {
                    ForEach([ReadingStatus.wantToRead, .reading, .finished]) { status in
                        let selected = book.status == status
                        Button {
                            Haptics.select()
                            withAnimation(Theme.spring) { library.setStatus(book.id, status) }
                        } label: {
                            Label(status.shortTitle, systemImage: status.symbol)
                                .font(Theme.ui(13, .bold))
                                .foregroundStyle(selected ? Theme.ink : Theme.paper.opacity(0.8))
                                .frame(maxWidth: .infinity)
                                .frame(height: 40)
                                .background(Capsule().fill(selected ? AnyShapeStyle(status.color.gradient) : AnyShapeStyle(Color.white.opacity(0.07))))
                        }
                        .buttonStyle(PressableStyle(scale: 0.92))
                    }
                }
                if let series = book.series, series.chapterCount > 0 {
                    HStack {
                        Text("\(series.readChapters.count) of \(series.chapterCount) chapters read")
                            .font(Theme.ui(13, .medium))
                            .foregroundStyle(Theme.secondaryText)
                            .contentTransition(.numericText())
                        Spacer()
                    }
                    ProgressBar(value: book.progress, tint: tint, height: 4)
                }
            } else {
                Button {
                    Task { await addToLibrary() }
                } label: {
                    HStack(spacing: 8) {
                        if adding { ProgressView().tint(Theme.ink) } else { Image(systemName: "plus") }
                        Text("Add to Library")
                    }
                }
                // The page's main action until the series is added; then the status buttons take its place.
                .buttonStyle(PrimaryButtonStyle(tint: Theme.amber))
                .disabled(adding || source == nil)
            }
        }
        .animation(Theme.spring, value: book?.id)
        .staggered(2)
    }

    private func addToLibrary() async {
        guard let source else { return }
        adding = true
        var coverData: Data?
        if let url = current.cover { coverData = await sources.coverData(sourceKey, url: url) }
        _ = library.addSeries(current, source: source, coverData: coverData)
        adding = false
        Haptics.success()
    }

    private func summaryCard(_ summary: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Synopsis").sectionTitle()
            Text(summary)
                .font(.system(size: 15, design: .serif))
                .lineSpacing(4)
                .foregroundStyle(Theme.paper.opacity(0.88))
                .lineLimit(summaryExpanded ? nil : 4)
                .fixedSize(horizontal: false, vertical: true)
            if summary.count > 200 {
                Button(summaryExpanded ? "Less" : "More") {
                    withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) { summaryExpanded.toggle() }
                }
                .font(Theme.ui(14, .semibold))
                .foregroundStyle(tint)
            }
        }
        .card()
        .staggered(3)
    }

    private func tagsCard(_ tags: [String]) -> some View {
        FlowLayout(spacing: 8) {
            ForEach(tags, id: \.self) { TagChip(text: $0, tint: tint) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .staggered(4)
    }

    // MARK: Chapters

    private var chaptersSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Chapters").sectionTitle()
                Spacer()
                if !chapters.isEmpty {
                    downloadsMenu
                    Button {
                        Haptics.select()
                        withAnimation(Theme.spring) { newestFirst.toggle() }
                    } label: {
                        Label(newestFirst ? "Newest" : "Oldest", systemImage: "arrow.up.arrow.down")
                            .font(Theme.ui(13, .semibold))
                            .foregroundStyle(Theme.secondaryText)
                    }
                }
            }
            if loading && chapters.isEmpty {
                ForEach(0..<6, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.white.opacity(0.05))
                        .frame(height: 58)
                        .overlay(ShimmerOverlay().clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous)))
                        .staggered(index, delayStep: 0.05)
                }
            } else if let errorMessage, chapters.isEmpty {
                let friendly = SourceError.userMessage(forText: errorMessage)
                VStack(spacing: 12) {
                    Text(friendly.title)
                        .font(Theme.ui(14, .semibold))
                        .foregroundStyle(Theme.paper)
                        .multilineTextAlignment(.center)
                    if let detail = friendly.detail {
                        Text(detail)
                            .font(Theme.ui(13))
                            .foregroundStyle(Theme.secondaryText)
                            .multilineTextAlignment(.center)
                    }
                    // Compact capsules in one row, so a failure doesn't stack three full-width buttons.
                    HStack(spacing: 10) {
                        Button { Task { await load(refresh: true) } } label: {
                            Label("Retry", systemImage: "arrow.clockwise").compactCapsule(fill: Theme.ember, text: Theme.ink)
                        }
                        .buttonStyle(PressableStyle(scale: 0.94))
                        if let base = source?.baseURL, let url = URL(string: base) {
                            Button { websiteURL = url } label: {
                                Label("Open website", systemImage: "safari").compactCapsule(fill: Color.white.opacity(0.08), text: Theme.paper)
                            }
                            .buttonStyle(PressableStyle(scale: 0.94))
                        }
                    }
                    findElsewhere(PressableStyle())
                        .font(Theme.ui(14, .semibold))
                        .foregroundStyle(Theme.amber)
                        .frame(minHeight: 44)
                }
                .frame(maxWidth: .infinity)
                .card()
            } else if chapters.isEmpty {
                Text("No chapters available.").font(Theme.ui(14)).foregroundStyle(Theme.secondaryText)
            } else {
                if let errorMessage { savedChaptersNotice(errorMessage) }
                let chapters = chapters
                let readKeys = readKeys
                let series = book?.series
                let ordered = Array(chapters.enumerated())
                let display = newestFirst ? Array(ordered.reversed()) : ordered
                LazyVStack(spacing: 8) {
                    ForEach(display, id: \.element.id) { index, chapter in
                        ChapterRow(chapter: chapter, read: readKeys.contains(chapter.key),
                                   current: series?.lastChapterKey == chapter.key, tint: tint,
                                   download: downloadState(chapter), isNew: isNew(chapter))
                            .onTapGesture {
                                // The reader needs the installed source, even for downloaded chapters.
                                guard source != nil else { Haptics.warning(); return }
                                Haptics.tap()
                                let page = book?.series?.lastChapterKey == chapter.key && !readKeys.contains(chapter.key) ? (book?.series?.lastPage ?? 0) : 0
                                launch = ReaderLaunch(chapters: chapters, index: index, startPage: page)
                            }
                            .contextMenu {
                                if let book {
                                    let read = readKeys.contains(chapter.key)
                                    Button {
                                        library.setChapters([chapter.key], read: !read, for: book.id)
                                    } label: { Label(read ? "Mark as Unread" : "Mark as Read", systemImage: read ? "circle" : "checkmark.circle") }
                                    Button {
                                        library.setChapters(chapters.prefix(index + 1).map(\.key), read: true, for: book.id)
                                    } label: { Label("Mark This and Earlier as Read", systemImage: "checkmark.circle.badge.questionmark") }
                                }
                                downloadActions(for: chapter)
                            }
                    }
                }
            }
        }
    }

    private func savedChaptersNotice(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "wifi.slash")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.amber)
            VStack(alignment: .leading, spacing: 8) {
                Text("Showing saved chapters. \(message)")
                    .font(Theme.ui(12))
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                findElsewhere(PressableStyle())
                    .font(Theme.ui(13, .semibold))
                    .foregroundStyle(Theme.amber)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.amber.opacity(0.08)))
    }

    // MARK: Downloads

    @ViewBuilder
    private func downloadActions(for chapter: SourceChapter) -> some View {
        let state = downloadState(chapter)
        if let state, state.isActive {
            Button(role: .destructive) {
                downloads.cancel(sourceKey: sourceKey, mangaKey: current.key, chapterKey: chapter.key)
            } label: { Label("Cancel Download", systemImage: "xmark.circle") }
        } else if state == .downloaded {
            Button(role: .destructive) {
                downloads.delete(sourceKey: sourceKey, mangaKey: current.key, chapterKey: chapter.key)
            } label: { Label("Delete Download", systemImage: "trash") }
        } else if chapter.locked != true, let source {
            Button {
                Haptics.soft()
                downloads.enqueue([chapter], source: source, manga: current)
            } label: { Label(state == nil ? "Download" : "Retry Download", systemImage: "arrow.down.circle") }
        }
    }

    @ViewBuilder
    private var downloadsMenu: some View {
        let downloaded = downloads.downloadedKeys(sourceKey: sourceKey, mangaKey: current.key)
        if source != nil || !downloaded.isEmpty {
            Menu {
                if let source {
                    Section {
                        Button { queueDownloads(limit: 5, source: source) } label: { Label("Download Next 5", systemImage: "5.circle") }
                        Button { queueDownloads(limit: 10, source: source) } label: { Label("Download Next 10", systemImage: "10.circle") }
                        Button { queueDownloads(limit: nil, source: source) } label: { Label("Download All Unread", systemImage: "arrow.down.circle") }
                    }
                }
                if !downloaded.isEmpty {
                    Section("\(downloaded.count) downloaded") {
                        Button(role: .destructive) {
                            downloads.deleteChapters(Array(downloaded.intersection(readKeys)), sourceKey: sourceKey, mangaKey: current.key)
                        } label: { Label("Delete Read Downloads", systemImage: "checkmark.circle") }
                        .disabled(downloaded.isDisjoint(with: readKeys))
                        Button(role: .destructive) {
                            downloads.deleteSeries(sourceKey: sourceKey, mangaKey: current.key)
                        } label: { Label("Delete All Downloads", systemImage: "trash") }
                    }
                }
            } label: {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.secondaryText)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
        }
    }

    /// Queues unread chapters in reading order: the next few from the current chapter, or every unread one.
    private func queueDownloads(limit: Int?, source: InstalledSource) {
        let busy = Set(chapters.filter { chapter in
            guard let state = downloadState(chapter) else { return false }
            if case .failed = state { return false }
            return true
        }.map(\.key))
        let picked = DownloadPlan.chapters(toDownload: chapters, read: readKeys, skipping: busy,
                                           from: limit == nil ? nil : book?.series?.lastChapterKey, limit: limit)
        guard !picked.isEmpty else {
            Haptics.warning()
            return
        }
        Haptics.success()
        downloads.enqueue(picked, source: source, manga: current)
    }
}

struct ChapterRow: View {
    let chapter: SourceChapter
    let read: Bool
    let current: Bool
    let tint: Color
    var download: DownloadState?
    var isNew = false

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(current ? tint : (read ? Color.white.opacity(0.15) : Theme.amber))
                .frame(width: 8, height: 8)
                .shadow(color: current ? tint : .clear, radius: 5)
            VStack(alignment: .leading, spacing: 3) {
                Text(chapter.displayTitle)
                    .font(Theme.ui(15, .semibold))
                    .foregroundStyle(read ? Theme.tertiaryText : Theme.paper)
                    .lineLimit(1)
                let detail = [chapter.uploadDate.map { Format.shortDate.string(from: $0) }, chapter.scanlators?.first].compactMap { $0 }
                if !detail.isEmpty {
                    Text(detail.joined(separator: " · "))
                        .font(Theme.ui(12))
                        .foregroundStyle(Theme.tertiaryText)
                        .lineLimit(1)
                }
            }
            Spacer()
            if isNew && !read {
                TagChip(text: "New", tint: Theme.amber, filled: true)
                    .scaleEffect(0.85)
            }
            if let download { downloadBadge(download) }
            if chapter.locked == true {
                Image(systemName: "lock.fill").foregroundStyle(Theme.tertiaryText)
            } else if current {
                Text("Reading").font(Theme.ui(11, .bold)).foregroundStyle(tint)
            } else if read {
                Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.sage)
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 58)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(current ? 0.09 : 0.045)))
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func downloadBadge(_ state: DownloadState) -> some View {
        switch state {
        case .queued:
            ProgressRing(progress: 0, lineWidth: 2.5, tint: Theme.tertiaryText)
                .frame(width: 16, height: 16)
                .accessibilityLabel("Queued for download")
        case .downloading(let progress):
            ProgressRing(progress: progress, lineWidth: 2.5, tint: tint)
                .frame(width: 16, height: 16)
                .accessibilityLabel("Downloading")
        case .downloaded:
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 15))
                .foregroundStyle(tint.opacity(0.85))
                .accessibilityLabel("Downloaded")
        case .failed:
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 15))
                .foregroundStyle(Theme.ember)
                .accessibilityLabel("Download failed")
        }
    }
}

/// Caches what the series page derives from its chapter list and read chapters. The inputs are compared first,
/// which is quick for an unchanged array (same storage), so the sort and the set are only rebuilt after a change.
@MainActor
private final class SeriesMemo {
    private var chapterInput: [SourceChapter]?
    private var ordered: [SourceChapter] = []
    private var readInput: [String]?
    private var readKeys: Set<String> = []

    func readingOrder(_ chapters: [SourceChapter]) -> [SourceChapter] {
        if chapterInput != chapters {
            chapterInput = chapters
            ordered = chapters.readingOrder
        }
        return ordered
    }

    func readSet(_ read: [String]) -> Set<String> {
        if readInput != read {
            readInput = read
            readKeys = Set(read)
        }
        return readKeys
    }
}
