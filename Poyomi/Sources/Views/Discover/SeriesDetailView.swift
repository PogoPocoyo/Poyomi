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
    /// The glass Continue bar at the bottom: shown once the hero's play button has scrolled away, then stretched open.
    @State private var barShown = false
    @State private var barExpanded = false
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
            VStack(alignment: .leading, spacing: 0) {
                cinematicHero
                VStack(alignment: .leading, spacing: 24) {
                    titleBlock
                    actions
                    if let tags = current.tags, !tags.isEmpty { tagsCard(tags) }
                    if volumes.count > 1 { volumesStrip }
                    chaptersSection
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 130)
            }
        }
        .scrollIndicators(.hidden)
        .ignoresSafeArea(edges: .top)
        .background { backdropView }
        .overlay(alignment: .bottom) { continueBar }
        .onPreferenceChange(SeriesHeroOffsetKey.self) { offset in updateBar(heroOffset: offset) }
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
    private var artHeight: CGFloat { banner != nil ? 290 : 370 }
    /// How far the cover hangs below the artwork.
    private static let coverOverhang: CGFloat = 64

    /// Full-bleed artwork (a landscape banner when one exists, else the cover) that fades evenly into black along a
    /// straight edge, with the cover over the fade and a glass play button. The art drifts slower than the page
    /// (parallax) and stretches when pulled down.
    private var cinematicHero: some View {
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
                        .init(color: .black, location: 0.55),
                        .init(color: .black.opacity(0.35), location: 0.82),
                        .init(color: .clear, location: 1),
                    ], startPoint: .top, endPoint: .bottom)
                }
                .visualEffect { content, proxy in
                    let y = proxy.frame(in: .scrollView).minY
                    return content.scaleEffect(y > 0 ? 1 + y / 320 : 1, anchor: .bottom)
                }

            heroCover
                .frame(width: 120)
                .shadow(color: .black.opacity(0.6), radius: 18, y: 12)
                .scaleEffect(heroIn || reduced ? 1 : 0.85, anchor: .bottom)
                .opacity(heroIn || reduced ? 1 : 0)
                .padding(.leading, 20)
                .padding(.top, height + Self.coverOverhang - 180)
                .visualEffect { content, proxy in
                    let y = proxy.frame(in: .scrollView).minY
                    return content.offset(y: reduced || y > 0 ? 0 : -y * 0.15)
                }

            if let target = continueTarget, source != nil {
                heroPlayButton(target)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, 20)
                    .padding(.top, height + Self.coverOverhang - 80)
            }
        }
        .frame(height: height + Self.coverOverhang, alignment: .top)
        .padding(.bottom, 20)
        .animation(.easeInOut(duration: 0.4), value: banner != nil)
        .background {
            GeometryReader { proxy in
                Color.clear.preference(key: SeriesHeroOffsetKey.self, value: proxy.frame(in: .scrollView).minY)
            }
        }
        .onAppear { withAnimation(.spring(response: 0.75, dampingFraction: 0.68).delay(0.1)) { heroIn = true } }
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

    private func heroPlayButton(_ target: (index: Int, page: Int, label: String)) -> some View {
        Button { startReading(target) } label: {
            Image(systemName: "play.fill")
                .font(.system(size: 24, weight: .bold))
                .foregroundStyle(Theme.ink)
                .frame(width: 58, height: 58)
                .background(Circle().fill(tint.gradient))
                .frame(width: 76, height: 76)
                .glassBackground(Circle(), interactive: true)
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle(scale: 0.88))
        .scaleEffect(heroIn || reduceMotion ? 1 : 0.4)
        .opacity(heroIn ? 1 : 0)
        .accessibilityLabel(target.label)
    }

    private func startReading(_ target: (index: Int, page: Int, label: String)) {
        guard source != nil else { Haptics.warning(); return }
        Haptics.rigid()
        launch = ReaderLaunch(chapters: chapters, index: target.index, startPage: target.page)
    }

    // MARK: Title

    private var kindLine: String {
        [source?.name, current.statusLabel, chapters.isEmpty ? nil : "\(chapters.count) chapters"]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    private var updatedLabel: String? {
        guard let latest = chapters.compactMap(\.uploadDate).max() else { return nil }
        let calendar = Calendar.current
        if calendar.isDateInToday(latest) { return "Today" }
        if calendar.isDateInYesterday(latest) { return "Yesterday" }
        return Format.shortDate.string(from: latest)
    }

    /// Eyebrow, a bold title with an underline that draws itself in, the meta row and the synopsis.
    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(kindLine).eyebrow(BookPalette(tint).light)
            Text(current.title)
                .font(Theme.display(36, .heavy))
                .foregroundStyle(Theme.paper)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
            Capsule()
                .fill(tint.gradient)
                .frame(width: heroIn || reduceMotion ? 64 : 0, height: 3)
                .padding(.top, 14)
                .animation(.spring(response: 0.7, dampingFraction: 0.6).delay(0.3), value: heroIn)
            HStack(alignment: .top, spacing: 22) {
                if !current.creators.isEmpty {
                    metaItem("Written by", current.creators.prefix(2).joined(separator: ", "))
                }
                if let updated = updatedLabel {
                    metaItem("Updated", updated)
                }
            }
            .padding(.top, 16)
            if let summary = current.description, !summary.isEmpty {
                synopsis(summary)
                    .padding(.top, 16)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .staggered(1)
    }

    private func metaItem(_ label: String, _ value: String) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .foregroundStyle(Theme.secondaryText)
            Text(value)
                .fontWeight(.bold)
                .foregroundStyle(Theme.paper)
                .lineLimit(1)
        }
        .font(Theme.ui(13))
    }

    private func synopsis(_ summary: String) -> some View {
        let long = summary.count > 180
        let collapsed = long && !summaryExpanded
        return VStack(alignment: .leading, spacing: 8) {
            Text(summary)
                .font(Theme.ui(15))
                .lineSpacing(5)
                .foregroundStyle(Theme.paper.opacity(0.72))
                .lineLimit(collapsed ? 4 : nil)
                .fixedSize(horizontal: false, vertical: true)
                .mask {
                    LinearGradient(stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black, location: collapsed ? 0.55 : 1),
                        .init(color: .black.opacity(collapsed ? 0.1 : 1), location: 1),
                    ], startPoint: .top, endPoint: .bottom)
                }
            if long {
                Button(summaryExpanded ? "Show less" : "Read more") {
                    Haptics.select()
                    withAnimation(.spring(response: 0.55, dampingFraction: 0.85)) { summaryExpanded.toggle() }
                }
                .font(Theme.ui(14, .heavy))
                .foregroundStyle(BookPalette(tint).light)
            }
        }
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

    /// A strip of volume covers that turn in 3D as they scroll; a tap opens the volume's first chapter.
    private var volumesStrip: some View {
        let groups = volumes
        let readSet = readKeys
        let currentKey = book?.series?.lastChapterKey
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(hasVolumeNumbers ? "Volumes" : "Chapters")
                    .font(Theme.display(24, .heavy))
                    .foregroundStyle(Theme.paper)
                Spacer()
                Text("\(chapters.count) in \(groups.count) \(hasVolumeNumbers ? "volumes" : "parts")")
                    .font(Theme.ui(13, .bold))
                    .foregroundStyle(Theme.secondaryText)
            }
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 16) {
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
                        .buttonStyle(PressableStyle(scale: 0.94))
                        .motionScrollTransition(axis: .horizontal) { content, phase in
                            content
                                .rotation3DEffect(.degrees(phase.value * 26), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
                                .scaleEffect(1 - abs(phase.value) * 0.06)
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
        .staggered(3)
    }

    private func volumeTile(_ group: ChapterVolume, read: Bool, isCurrent: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            heroCover
                .frame(width: 124)
                .overlay(alignment: .bottom) {
                    LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom)
                        .frame(height: 56)
                }
                .overlay(alignment: .bottomLeading) {
                    Text(group.range)
                        .font(Theme.ui(10, .heavy))
                        .tracking(1.2)
                        .textCase(.uppercase)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(9)
                }
                .overlay(alignment: .topTrailing) {
                    Text("\(group.id + 1)")
                        .font(Theme.ui(13, .black))
                        .foregroundStyle(Color.black)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(read ? Theme.sage : Color.white))
                        .padding(8)
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    if isCurrent {
                        RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(tint, lineWidth: 2.5)
                    }
                }
                .opacity(read && !isCurrent ? 0.6 : 1)
                .shadow(color: .black.opacity(0.45), radius: 12, y: 8)
            Text(isCurrent ? "Reading" : group.title)
                .font(Theme.ui(12, .heavy))
                .foregroundStyle(isCurrent ? BookPalette(tint).light : Theme.paper)
                .lineLimit(1)
        }
        .frame(width: 124)
    }

    // MARK: Continue bar

    /// Shows the bar once the hero's play button is mostly gone, then stretches it open: one glass shape morphing.
    private func updateBar(heroOffset: CGFloat) {
        let show = heroOffset < -250
        guard show != barShown else { return }
        if show {
            withAnimation(.spring(response: 0.4, dampingFraction: 0.7)) { barShown = true }
            withAnimation(.spring(response: 0.6, dampingFraction: 0.72).delay(reduceMotion ? 0 : 0.12)) { barExpanded = true }
        } else {
            withAnimation(.spring(response: 0.45, dampingFraction: 0.8)) {
                barExpanded = false
                barShown = false
            }
        }
    }

    private var continueSubtitle: String {
        if let book, let series = book.series, series.chapterCount > 0 {
            return "\(series.readChapters.count) of \(series.chapterCount) read · \(current.title)"
        }
        return current.title
    }

    @ViewBuilder
    private var continueBar: some View {
        if let target = continueTarget, source != nil, barShown {
            let expanded = barExpanded
            GlassGroup(spacing: 0) {
                Button { startReading(target) } label: {
                    HStack(spacing: 12) {
                        if expanded {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(target.label)
                                    .font(Theme.ui(16, .heavy))
                                    .foregroundStyle(Theme.paper)
                                    .lineLimit(1)
                                Text(continueSubtitle)
                                    .font(Theme.ui(12))
                                    .foregroundStyle(Theme.secondaryText)
                                    .lineLimit(1)
                            }
                            .transition(.opacity.combined(with: .offset(x: -12)))
                            Spacer(minLength: 0)
                        }
                        Image(systemName: "play.fill")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(Theme.ink)
                            .frame(width: 50, height: 50)
                            .background(Circle().fill(tint.gradient))
                    }
                    .padding(.leading, expanded ? 22 : 7)
                    .padding(.trailing, 7)
                    .frame(height: 64)
                    .frame(maxWidth: expanded ? .infinity : nil)
                    .glassBackground(Capsule(), interactive: true)
                    .contentShape(Capsule())
                }
                .buttonStyle(PressableStyle(scale: 0.96))
                .accessibilityLabel(target.label)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.horizontal, 16)
            .padding(.bottom, 6)
            .shadow(color: .black.opacity(0.4), radius: 18, y: 8)
            .transition(.scale(scale: 0.4, anchor: .bottomTrailing).combined(with: .opacity))
        }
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

/// Where the series hero sits in the scroll view (0 at rest, negative once scrolled).
private struct SeriesHeroOffsetKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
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
