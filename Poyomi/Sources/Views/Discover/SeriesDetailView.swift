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
    /// A wide banner for the hero, when AniList has one for this title.
    @State private var banner: UIImage?
    @State private var heroIn = false
    /// The chapter list shows a few rows until "See all" is tapped.
    @State private var showAllChapters = false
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
    @State private var showChapterOptions = false
    @State private var previewPreferences = ChapterPreferences()
    private var preferences: ChapterPreferences { book?.series?.preferences ?? previewPreferences }
    private var selection: ChapterSelection {
        let local: Set<String> = errorMessage == nil ? [] : downloads.downloadedKeys(sourceKey: sourceKey, mangaKey: current.key)
        return memo.selection(current.chapters ?? [], preferences: preferences, local: local)
    }
    private var chapters: [SourceChapter] { selection.chapters }
    private var readKeys: Set<String> { memo.readSet(book?.series?.readChapters ?? [], selection: selection) }
    private var resumeKey: String? { book?.series?.lastChapterKey.map(selection.key) }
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
        guard let book, !readKeys.contains(chapter.key) else { return false }
        let plan = selection
        return library.updates.contains { $0.bookID == book.id && plan.key($0.chapterKey) == chapter.key }
    }

    private func downloadState(_ chapter: SourceChapter) -> DownloadState? {
        downloads.state(sourceKey: sourceKey, mangaKey: current.key, chapterKey: chapter.key)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                profileHero
                VStack(alignment: .leading, spacing: 28) {
                    titleBlock
                    if volumes.count > 1 { volumesStrip }
                    chaptersSection
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 28)
            }
        }
        .scrollIndicators(.hidden)
        .ignoresSafeArea(edges: .top)
        .background { backdropView }
        .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            if let book {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Haptics.tap()
                        withAnimation(Theme.bouncy) { library.update(book.id) { $0.isFavorite.toggle() } }
                    } label: {
                        Image(systemName: book.isFavorite ? "heart.fill" : "heart")
                            .foregroundStyle(book.isFavorite ? Theme.ember : Theme.paper)
                            .symbolEffect(.bounce, value: book.isFavorite)
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .accessibilityLabel(book.isFavorite ? "Remove from favorites" : "Add to favorites")
                }
            }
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
        .sheet(isPresented: $showChapterOptions) {
            ChapterPreferencesView(draft: preferences, chapters: current.chapters ?? []) { value in
                previewPreferences = value
                if let book { library.setChapterPreferences(value, for: book.id) }
            }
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
            let image = await Task.detached { SourceImageCache.downsample(data, maxWidth: 900) }.value
            withAnimation(.easeOut(duration: 0.6)) { backdrop = image }
        }
        if banner == nil, let url = await BannerStore.bannerURL(for: current.title),
           let data = await Self.bannerData(url) {
            let image = await Task.detached { SourceImageCache.downsample(data, maxWidth: 1400) }.value
            withAnimation(.easeOut(duration: 0.6)) { banner = image }
        }
    }

    /// The banner's bytes, kept in the image cache so reopening a series doesn't download it again.
    private static func bannerData(_ url: URL) async -> Data? {
        let key = "banner|" + url.absoluteString
        if let cached = await Task.detached(priority: .userInitiated, operation: { SourceImageCache.data(for: key) }).value {
            return cached
        }
        guard let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
              SourceManager.isImage(data) else { return nil }
        Task.detached(priority: .utility) { SourceImageCache.store(data, for: key) }
        return data
    }

    // MARK: Hero

    private var backdropView: some View {
        Color.black.ignoresSafeArea()
    }

    /// Height of the artwork; a wide banner gets a shorter strip than a cover.
    private var artHeight: CGFloat { banner != nil ? 300 : 340 }
    private static let avatarSize: CGFloat = 108
    /// How far the round cover hangs below the artwork.
    private static let avatarOverhang: CGFloat = 46

    /// Full-bleed artwork (a landscape banner when one exists, else the cover) that fades evenly into black along a
    /// straight edge. The cover sits in a round frame over the bottom-left of the fade, with the first genres to its
    /// right. The art drifts slower than the page (parallax) and stretches when pulled down.
    private var profileHero: some View {
        let reduced = reduceMotion
        let height = artHeight
        return ZStack(alignment: .topLeading) {
            Color.clear
                .frame(height: height)
                .frame(maxWidth: .infinity)
                .overlay {
                    heroArt
                        .visualEffect { content, proxy in
                            let y = proxy.frame(in: .scrollView).minY
                            return content.offset(y: reduced || y > 0 ? 0 : -y * 0.45)
                        }
                }
                .clipped()
                .mask {
                    LinearGradient(stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black, location: 0.6),
                        .init(color: .black.opacity(0.35), location: 0.85),
                        .init(color: .clear, location: 1),
                    ], startPoint: .top, endPoint: .bottom)
                }
                .visualEffect { content, proxy in
                    let y = proxy.frame(in: .scrollView).minY
                    return content.scaleEffect(y > 0 ? 1 + y / 320 : 1, anchor: .bottom)
                }

            HStack(alignment: .bottom, spacing: 12) {
                heroAvatar
                    .scaleEffect(heroIn || reduced ? 1 : 0.8, anchor: .bottomLeading)
                    .opacity(heroIn || reduced ? 1 : 0)
                Spacer(minLength: 0)
                heroGenres
                    .padding(.bottom, 10)
                    .opacity(heroIn || reduced ? 1 : 0)
                    .offset(y: heroIn || reduced ? 0 : 8)
            }
            .padding(.horizontal, 20)
            .padding(.top, height + Self.avatarOverhang - Self.avatarSize - 8)
        }
        .frame(height: height + Self.avatarOverhang, alignment: .top)
        .padding(.bottom, 16)
        .animation(.easeInOut(duration: 0.4), value: banner != nil)
        .onAppear { withAnimation(.spring(response: 0.75, dampingFraction: 0.68).delay(0.1)) { heroIn = true } }
    }

    /// The cover cropped to a circle, ringed in the page's black so it reads as cut into the banner.
    private var heroAvatar: some View {
        let size = Self.avatarSize
        return heroCover
            .frame(width: size)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: size, height: size)
            .clipShape(Circle())
            .padding(4)
            .background(Circle().fill(Color.black))
            .shadow(color: .black.opacity(0.5), radius: 14, y: 8)
            .accessibilityHidden(true)
    }

    /// Up to two genres with icons, beside the round cover.
    @ViewBuilder
    private var heroGenres: some View {
        let genres = Array((current.tags ?? []).prefix(2))
        if !genres.isEmpty {
            HStack(spacing: 14) {
                ForEach(genres, id: \.self) { genre in
                    Button { searchTag(genre) } label: {
                        Label {
                            Text(genre).lineLimit(1)
                        } icon: {
                            Image(systemName: GenreSymbol.symbol(for: genre))
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .labelStyle(GenreLabelStyle())
                        .font(Theme.ui(14, .semibold))
                        .foregroundStyle(Theme.paper)
                        // A taller tap area without moving the hero's layout.
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                        .padding(.vertical, -12)
                    }
                    .buttonStyle(PressableStyle(scale: 0.92))
                    .accessibilityHint("Searches your sources for this tag")
                }
            }
            .shadow(color: .black.opacity(0.6), radius: 6)
        }
    }

    private var heroArt: some View {
        ZStack {
            LinearGradient(colors: [tint, Color.black], startPoint: .top, endPoint: .bottom)
            if let art = banner ?? backdrop {
                Color.clear
                    .overlay {
                        Image(uiImage: art)
                            .resizable()
                            .scaledToFill()
                    }
                    .clipped()
                    .transition(.opacity)
            }
            // Keeps the status bar and toolbar buttons readable over bright art.
            LinearGradient(colors: [.black.opacity(0.45), .clear], startPoint: .top, endPoint: .center)
        }
    }

    @ViewBuilder
    private var heroCover: some View {
        if let book, book.coverFile != nil {
            CoverView(book: book, cornerRadius: 10, shadow: false)
        } else {
            SourceCoverView(sourceKey: sourceKey, manga: current, cornerRadius: 10, shadow: false)
        }
    }

    private func startReading(_ target: (index: Int, page: Int, label: String)) {
        guard source != nil else { Haptics.warning(); return }
        Haptics.rigid()
        launch = ReaderLaunch(chapters: chapters, index: target.index, startPage: target.page)
    }

    // MARK: Title

    private var updatedLabel: String? {
        guard let latest = chapters.compactMap(\.uploadDate).max() else { return nil }
        let calendar = Calendar.current
        if calendar.isDateInToday(latest) { return "Today" }
        if calendar.isDateInYesterday(latest) { return "Yesterday" }
        return Format.shortDate.string(from: latest)
    }

    /// Bold title, a short grey synopsis and a row of stat pills.
    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(current.title)
                .font(Theme.display(28, .heavy))
                .foregroundStyle(Theme.paper)
                .fixedSize(horizontal: false, vertical: true)
            let byline = [current.creators.prefix(2).joined(separator: ", "), source?.name]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            if !byline.isEmpty {
                Text(byline)
                    .font(Theme.ui(13, .medium))
                    .foregroundStyle(Theme.tertiaryText)
                    .lineLimit(1)
                    .padding(.top, 4)
            }
            if let summary = current.description, !summary.isEmpty {
                synopsis(summary)
                    .padding(.top, 12)
            }
            statPills
                .padding(.top, 16)
            if summaryExpanded, let tags = current.tags, tags.count > 2 {
                tagsCard(tags)
                    .padding(.top, 14)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .staggered(1)
    }

    private func synopsis(_ summary: String) -> some View {
        let long = summary.count > 140 || (current.tags?.count ?? 0) > 2
        let collapsed = !summaryExpanded
        return VStack(alignment: .leading, spacing: 6) {
            Text(summary)
                .font(Theme.ui(15))
                .lineSpacing(4)
                .foregroundStyle(Theme.secondaryText)
                .lineLimit(collapsed ? 3 : nil)
                .fixedSize(horizontal: false, vertical: true)
            if long {
                Button(summaryExpanded ? "Show less" : "Read more") {
                    Haptics.select()
                    withAnimation(.spring(response: 0.55, dampingFraction: 0.85)) { summaryExpanded.toggle() }
                }
                .font(Theme.ui(14, .semibold))
                .foregroundStyle(Theme.paper)
            }
        }
    }

    /// Chapters (with progress once it's in the library), publication status, the user's rating or the last update,
    /// and the library status as a menu.
    private var statPills: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                if !chapters.isEmpty {
                    if let series = book?.series, series.chapterTotals.total > 0, !series.readChapters.isEmpty {
                        statPill("book.pages", "\(series.chapterTotals.read)/\(series.chapterTotals.total) read")
                    } else {
                        statPill("book.pages", "\(chapters.count) chapters")
                    }
                }
                if let status = current.statusLabel {
                    statPill(current.status == "Completed" ? "checkmark.seal" : "dot.radiowaves.left.and.right", status)
                }
                if let book, book.rating > 0 {
                    statPill("star.fill", "\(book.rating).0", iconTint: .yellow)
                } else if let updated = updatedLabel {
                    statPill("clock", updated)
                }
                if let book {
                    Menu {
                        Picker("Status", selection: Binding(get: { book.status },
                                                            set: { status in
                                                                Haptics.select()
                                                                withAnimation(Theme.spring) { library.setStatus(book.id, status) }
                                                            })) {
                            ForEach([ReadingStatus.wantToRead, .reading, .finished]) { status in
                                Label(status.shortTitle, systemImage: status.symbol).tag(status)
                            }
                        }
                    } label: {
                        statPill(book.status.symbol, book.status.shortTitle, iconTint: book.status.color, chevron: true)
                    }
                    .accessibilityLabel("Library status: \(book.status.shortTitle)")
                }
            }
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
    }

    private func statPill(_ symbol: String, _ text: String, iconTint: Color = Theme.paper, chevron: Bool = false) -> some View {
        StatPill(symbol: symbol, text: text, iconTint: iconTint, chevron: chevron)
    }

    // MARK: Volumes

    private struct ChapterVolume: Identifiable {
        let id: Int
        let title: String
        let range: String
        let firstIndex: Int
        let chapterKeys: [String]
    }

    private var hasVolumeNumbers: Bool { chapters.contains { $0.volumeNumber != nil } }

    /// Chapters grouped by volume number, or in tens when the source doesn't give volumes.
    private var volumes: [ChapterVolume] {
        let list = chapters
        guard !list.isEmpty else { return [] }
        var bounds: [(Int, Int)] = []
        var start = 0
        if hasVolumeNumbers {
            while start < list.count {
                var end = start
                while end + 1 < list.count && list[end + 1].volumeNumber == list[start].volumeNumber { end += 1 }
                bounds.append((start, end))
                start = end + 1
            }
        } else {
            while start < list.count {
                bounds.append((start, min(start + 9, list.count - 1)))
                start += 10
            }
        }
        var result: [ChapterVolume] = []
        for (n, bound) in bounds.enumerated() {
            let first = list[bound.0]
            let last = list[bound.1]
            let title = first.volumeNumber.map { "Vol. \(Self.format($0))" } ?? "Part \(n + 1)"
            let range: String
            if let a = first.chapterNumber, let z = last.chapterNumber {
                range = a == z ? "Ch. \(Self.format(a))" : "Ch. \(Self.format(a))–\(Self.format(z))"
            } else {
                range = "\(bound.1 - bound.0 + 1) ch."
            }
            result.append(ChapterVolume(id: n, title: title, range: range, firstIndex: bound.0,
                                        chapterKeys: list[bound.0...bound.1].map(\.key)))
        }
        return result
    }

    private static func format(_ value: Double) -> String {
        value.rounded() == value ? String(Int(value)) : String(format: "%.1f", value)
    }

    /// A gallery of large rounded volume cards, like the reference's art strip; a tap opens the volume's first chapter.
    private var volumesStrip: some View {
        let groups = volumes
        let readSet = readKeys
        let currentKey = resumeKey
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(hasVolumeNumbers ? "Volumes" : "Parts").sectionLabel()
                Spacer()
                Text("\(groups.count)")
                    .font(Theme.ui(15, .medium))
                    .foregroundStyle(Theme.tertiaryText)
            }
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(groups) { group in
                        let read = group.chapterKeys.allSatisfy { readSet.contains($0) }
                        let isCurrent = currentKey.map { group.chapterKeys.contains($0) } ?? false
                        Button {
                            guard source != nil else { Haptics.warning(); return }
                            Haptics.tap()
                            launch = ReaderLaunch(chapters: chapters, index: group.firstIndex, startPage: 0)
                        } label: {
                            volumeTile(group, read: read, isCurrent: isCurrent)
                        }
                        .buttonStyle(PressableStyle(scale: 0.95))
                        .motionScrollTransition(axis: .horizontal) { content, phase in
                            content.scaleEffect(1 - abs(phase.value) * 0.05)
                        }
                        .accessibilityLabel("\(group.title), \(group.range)\(read ? ", read" : "")")
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .contentMargins(.horizontal, 20, for: .scrollContent)
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            .padding(.horizontal, -20)
        }
        .staggered(2)
    }

    private static let galleryCard = CGSize(width: 176, height: 216)

    private func volumeTile(_ group: ChapterVolume, read: Bool, isCurrent: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
        let size = Self.galleryCard
        return heroCover
            .frame(width: size.width)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: size.width, height: size.height)
            .overlay(alignment: .bottom) {
                LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 90)
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(isCurrent ? "Reading" : group.title)
                        .font(Theme.ui(16, .bold))
                        .foregroundStyle(isCurrent ? BookPalette(tint).light : .white)
                    Text(group.range)
                        .font(Theme.ui(12, .medium))
                        .foregroundStyle(.white.opacity(0.7))
                }
                .lineLimit(1)
                .padding(14)
            }
            .overlay(alignment: .topTrailing) {
                if read {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .heavy))
                        .foregroundStyle(Color.black)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Theme.sage))
                        .padding(10)
                }
            }
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(isCurrent ? tint : Color.white.opacity(0.12), lineWidth: isCurrent ? 2.5 : 1)
            }
            .opacity(read && !isCurrent ? 0.6 : 1)
    }

    // MARK: Bottom bar

    /// Pinned to the bottom like the reference: a dark secondary button (Add to Library, or Download once added)
    /// and a white primary one that starts or continues reading.
    private var bottomBar: some View {
        HStack(spacing: 12) {
            secondaryAction
                .frame(maxWidth: .infinity)
            Button {
                if let target = continueTarget { startReading(target) }
            } label: {
                Group {
                    if loading && chapters.isEmpty {
                        ProgressView().tint(Color.black)
                    } else {
                        Text(primaryLabel)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                }
                .font(Theme.ui(18, .bold))
                .foregroundStyle(Color.black)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity)
                .frame(height: 58)
                .background(Capsule().fill(Color.white))
                .contentShape(Capsule())
            }
            .buttonStyle(PressableStyle(scale: 0.95))
            .disabled(continueTarget == nil || source == nil)
            .opacity(continueTarget == nil || source == nil ? Theme.disabledOpacity : 1)
            .accessibilityLabel(continueTarget?.label ?? "Read")
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 6)
        .background {
            LinearGradient(stops: [
                .init(color: .black.opacity(0), location: 0),
                .init(color: .black.opacity(0.85), location: 0.35),
                .init(color: .black, location: 1),
            ], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea(edges: .bottom)
            .allowsHitTesting(false)
        }
        .animation(Theme.spring, value: book?.id)
    }

    /// "Read", "Continue" or "Ch. 12", short enough for half the bar.
    private var primaryLabel: String {
        guard let target = continueTarget else { return "Read" }
        if target.label == "Start reading" { return "Read" }
        if let short = target.label.components(separatedBy: " · ").last, target.label.hasPrefix("Continue") {
            return "Continue \(short)"
        }
        return target.label
    }

    private func secondaryLabel(_ title: String, symbol: String? = nil, busy: Bool = false) -> some View {
        HStack(spacing: 8) {
            if busy {
                ProgressView().tint(Theme.paper)
            } else if let symbol {
                Image(systemName: symbol).font(.system(size: 16, weight: .bold))
            }
            Text(title).lineLimit(1).minimumScaleFactor(0.75)
        }
        .font(Theme.ui(18, .bold))
        .foregroundStyle(Theme.paper.opacity(0.85))
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
        .frame(height: 58)
        .background(Capsule().fill(Color(white: 0.16)))
        .contentShape(Capsule())
    }

    @ViewBuilder
    private var secondaryAction: some View {
        if book == nil {
            Button { Task { await addToLibrary() } } label: {
                secondaryLabel("Add", symbol: "plus", busy: adding)
            }
            .buttonStyle(PressableStyle(scale: 0.95))
            .disabled(adding || source == nil)
            .accessibilityLabel("Add to Library")
        } else {
            downloadsMenu(label: secondaryLabel("Download", symbol: "arrow.down"))
                .accessibilityLabel("Download chapters")
        }
    }

    // MARK: Actions

    private var continueTarget: (index: Int, page: Int, label: String)? {
        let chapters = chapters
        let readKeys = readKeys
        guard !chapters.isEmpty else { return nil }
        if let series = book?.series, let last = resumeKey, let index = chapters.firstIndex(where: { $0.key == last }) {
            if readKeys.contains(last), index + 1 < chapters.count {
                return (index + 1, 0, "Continue · \(chapters[index + 1].shortTitle)")
            }
            return (index, series.lastChapterKey == last ? series.lastPage : 0, "Continue · \(chapters[index].shortTitle)")
        }
        if let firstUnread = chapters.firstIndex(where: { !readKeys.contains($0.key) }), !readKeys.isEmpty {
            return (firstUnread, 0, "Continue · \(chapters[firstUnread].shortTitle)")
        }
        return (0, 0, "Start reading")
    }

    private func addToLibrary() async {
        guard let source else { return }
        adding = true
        var coverData: Data?
        if let url = current.cover { coverData = await sources.coverData(sourceKey, url: url) }
        let id = library.addSeries(current, source: source, coverData: coverData)
        if previewPreferences != ChapterPreferences() { library.setChapterPreferences(previewPreferences, for: id) }
        adding = false
        Haptics.success()
    }

    private func tagsCard(_ tags: [String]) -> some View {
        FlowLayout(spacing: 8) {
            ForEach(tags, id: \.self) { tag in
                Button { searchTag(tag) } label: { TagChip(text: tag, tint: tint) }
                    .buttonStyle(PressableStyle(scale: 0.92))
                    .accessibilityHint("Searches your sources for this tag")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .staggered(4)
    }

    /// A tapped genre opens search narrowed to it, across every source.
    private func searchTag(_ tag: String) {
        Haptics.select()
        router.openSearch(SearchRequest(tags: [tag], focus: false))
    }

    // MARK: Chapters

    /// Rows shown before "See all".
    private static let chapterPreviewCount = 6

    private var chaptersSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Text("Chapters").sectionLabel()
                Spacer()
                if !chapters.isEmpty {
                    Button { showChapterOptions = true } label: {
                        Image(systemName: "slider.horizontal.3").frame(width: 32, height: 44)
                    }
                    .accessibilityLabel("Chapter options and translation groups")
                    if book == nil { downloadsMenu(label: compactDownloadIcon) }
                    Button {
                        Haptics.select()
                        withAnimation(Theme.spring) { newestFirst.toggle() }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Theme.secondaryText)
                            .frame(width: 32, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(newestFirst ? "Sorted newest first" : "Sorted oldest first")
                    if chapters.count > Self.chapterPreviewCount {
                        Button {
                            Haptics.select()
                            withAnimation(Theme.spring) { showAllChapters.toggle() }
                        } label: {
                            HStack(spacing: 4) {
                                Text(showAllChapters ? "Show less" : "See all")
                                Image(systemName: showAllChapters ? "chevron.up" : "chevron.right")
                                    .font(.system(size: 12, weight: .bold))
                            }
                            .font(Theme.ui(15, .medium))
                            .foregroundStyle(Theme.secondaryText)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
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
                let ordered = Array(chapters.enumerated())
                let sorted = newestFirst ? Array(ordered.reversed()) : ordered
                let display = showAllChapters ? sorted : Array(sorted.prefix(Self.chapterPreviewCount))
                LazyVStack(spacing: 8) {
                    ForEach(display, id: \.element.id) { index, chapter in
                        ChapterRow(chapter: chapter, read: readKeys.contains(chapter.key),
                                   current: resumeKey == chapter.key, tint: tint,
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

    /// The download options, behind the given label. Without the source only deleting is offered.
    @ViewBuilder
    private func downloadsMenu<MenuLabel: View>(label: MenuLabel) -> some View {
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
                label
            }
        }
    }

    private var compactDownloadIcon: some View {
        Image(systemName: "arrow.down.circle")
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(Theme.secondaryText)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    /// Queues unread chapters in reading order: the next few from the current chapter, or every unread one.
    private func queueDownloads(limit: Int?, source: InstalledSource) {
        let busy = Set(chapters.filter { chapter in
            guard let state = downloadState(chapter) else { return false }
            if case .failed = state { return false }
            return true
        }.map(\.key))
        let picked = DownloadPlan.chapters(toDownload: chapters, read: readKeys, skipping: busy,
                                           from: limit == nil ? nil : resumeKey, limit: limit)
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
    private var previousPreferences: ChapterPreferences?
    private var previousLocal = Set<String>()
    private var plan = ChapterSelection([], preferences: ChapterPreferences())
    private var readInput: [String]?
    private var readKeys: Set<String> = []

    func selection(_ chapters: [SourceChapter], preferences: ChapterPreferences, local: Set<String>) -> ChapterSelection {
        if chapterInput != chapters || previousPreferences != preferences || previousLocal != local {
            chapterInput = chapters
            previousPreferences = preferences
            previousLocal = local
            plan = ChapterSelection(chapters.readingOrder, preferences: preferences, local: local)
            readInput = nil
        }
        return plan
    }

    func readSet(_ read: [String], selection: ChapterSelection) -> Set<String> {
        if readInput != read {
            readInput = read
            readKeys = selection.readKeys(read)
        }
        return readKeys
    }
}
