import SwiftUI
import UIKit

@MainActor
@Observable
final class ReaderModel {
    enum Phase: Equatable { case loading, ready, failed(String) }
    enum PageState: Equatable { case waiting, loading, loaded, failed(String) }

    private(set) var phase: Phase = .loading
    private(set) var pages: [SourcePage] = []
    private(set) var states: [PageState] = []
    @ObservationIgnored private(set) var data: [Int: Data] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var priority = 0
    /// Page files of a downloaded chapter by page index; empty when reading online.
    @ObservationIgnored private var localFiles: [Int: URL] = [:]
    /// The open chapter is read from a download.
    @ObservationIgnored private(set) var isLocal = false
    /// Pixel size of each loaded image page, read from its header so spreads know which pages are wide without decoding.
    @ObservationIgnored private(set) var sizes: [Int: CGSize] = [:]
    /// Pages wider than tall. Observed, so spreads re-pair when one turns up; it only changes when a wide page loads.
    private(set) var widePages: Set<Int> = []
    /// Upscaled pages, so scrolling back to one doesn't run the model again. Cleared with each chapter.
    @ObservationIgnored let sharpened: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 256 * 1024 * 1024
        return cache
    }()

    func sharpenedImage(_ key: String) -> UIImage? { sharpened.object(forKey: key as NSString) }

    /// What sharpening has done in this chapter, shown under the switch in the reader settings.
    struct SharpenReport: Equatable {
        var sharpened = 0
        var alreadySharp = 0
        var lowPowerMode = false
        var problem: String?
    }

    private(set) var sharpenReport = SharpenReport()

    func record(_ outcome: PageUpscaler.Outcome) {
        switch outcome {
        case .sharpened: sharpenReport.sharpened += 1
        case .alreadySharp: sharpenReport.alreadySharp += 1
        case .lowPowerMode: sharpenReport.lowPowerMode = true
        case .failed(let message): sharpenReport.problem = message
        case .cancelled: break
        }
    }

    func storeSharpened(_ image: UIImage, for key: String) {
        let cost = (image.cgImage?.bytesPerRow ?? 0) * (image.cgImage?.height ?? 0)
        sharpened.setObject(image, forKey: key as NSString, cost: cost)
    }

    func isWide(_ index: Int) -> Bool { widePages.contains(index) }

    func load(source: InstalledSource, manga: SourceManga, chapter: SourceChapter, sources: SourceManager, startPage: Int,
              local: LocalChapter? = nil) {
        task?.cancel()
        phase = .loading
        pages = []
        states = []
        data = [:]
        sizes = [:]
        widePages = []
        sharpened.removeAllObjects()
        sharpenReport = SharpenReport()
        localFiles = [:]
        isLocal = local != nil
        priority = startPage
        if let local {
            // Downloaded: pages come from the manifest, so nothing touches the network.
            let entries = local.manifest.pages.sorted { $0.index < $1.index }
            pages = entries.map { SourcePage(text: $0.text) }
            for (position, entry) in entries.enumerated() {
                if let url = local.fileURL(forPage: entry.index) { localFiles[position] = url }
            }
            states = Array(repeating: .waiting, count: pages.count)
            phase = pages.isEmpty ? .failed("This chapter has no pages.") : .ready
            task = Task { [weak self] in await self?.fetchAll(source: source, sources: sources) }
            return
        }
        task = Task { [weak self] in
            do {
                let pages = try await sources.pages(source, manga: manga, chapter: chapter)
                guard let self, !Task.isCancelled else { return }
                self.pages = pages
                self.states = Array(repeating: .waiting, count: pages.count)
                self.phase = pages.isEmpty ? .failed("This chapter has no pages.") : .ready
                await self.fetchAll(source: source, sources: sources)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.phase = .failed(error.localizedDescription)
            }
        }
    }

    /// Hint from the UI about where the reader is, so nearby pages load first.
    func focus(_ index: Int) { priority = index }

    func retry(_ index: Int, source: InstalledSource, sources: SourceManager) {
        guard states.indices.contains(index) else { return }
        states[index] = .loading
        Task { await fetch(index, source: source, sources: sources) }
    }

    func cancel() { task?.cancel() }

    /// Loads pages with a few concurrent downloads, always picking the waiting page nearest the reader's position
    /// (pages ahead first). Images are fetched by URLSession, so the engine thread stays free for other requests.
    private func fetchAll(source: InstalledSource, sources: SourceManager) async {
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<3 {
                group.addTask { await self.worker(source: source, sources: sources) }
            }
        }
    }

    private func worker(source: InstalledSource, sources: SourceManager) async {
        while !Task.isCancelled, let next = nextPending() {
            states[next] = .loading
            await fetch(next, source: source, sources: sources)
        }
    }

    private func nextPending() -> Int? {
        let pending = states.indices.filter { states[$0] == .waiting }
        let anchor = priority
        return pending.min { lhs, rhs in
            let l = lhs >= anchor ? lhs - anchor : (anchor - lhs) * 4
            let r = rhs >= anchor ? rhs - anchor : (anchor - rhs) * 4
            return l < r
        }
    }

    private func fetch(_ index: Int, source: InstalledSource, sources: SourceManager) async {
        guard pages.indices.contains(index) else { return }
        let page = pages[index]
        if page.text != nil {
            states[index] = .loaded
            return
        }
        do {
            let bytes: Data
            if let file = localFiles[index] {
                bytes = try await Task.detached(priority: .userInitiated) { try Data(contentsOf: file) }.value
            } else if isLocal {
                throw CocoaError(.fileNoSuchFile)
            } else {
                bytes = try await sources.imageData(source, page: page)
            }
            guard !Task.isCancelled, states.indices.contains(index) else { return }
            data[index] = bytes
            if let size = SpreadLayout.pixelSize(of: bytes) {
                sizes[index] = size
                if SpreadLayout.isWide(size) { widePages.insert(index) }
            }
            states[index] = .loaded
        } catch {
            guard !Task.isCancelled, states.indices.contains(index) else { return }
            states[index] = .failed(error.localizedDescription)
        }
    }
}

struct ReaderView: View {
    let source: InstalledSource
    let manga: SourceManga
    let chapters: [SourceChapter]
    let bookID: UUID?

    @Environment(SourceManager.self) private var sources
    @Environment(LibraryStore.self) private var library
    @Environment(DownloadStore.self) private var downloads
    @Environment(\.dismiss) private var dismiss
    @State private var model = ReaderModel()
    @State private var index: Int
    @State private var mode: ReaderMode
    /// The reader's position in page units, in every mode. Paged mode derives its selection (a page, or a spread) from it.
    @State private var page: Int
    @State private var webtoonPosition: Int?
    @State private var chromeVisible = true
    @State private var chapterOpened = Date()
    @State private var recorded: Set<String> = []
    @State private var pendingStart: Int
    @State private var websiteURL: URL?
    /// Downloaded chapters finished with "delete after reading" on; removed once the reader leaves them.
    @State private var finishedDownloads: Set<String> = []
    /// Global defaults until `onAppear` applies the series' overrides.
    @State private var settings = ReaderSettings.load()
    @State private var showSettings = false
    @State private var autoScrolling = false
    /// Content offset the invisible webtoon scroll marker sits at.
    @State private var scrollMarkerY: CGFloat = 0
    @State private var scrollTracker = WebtoonScrollTracker()
    /// The reader is wider than tall, for spreads set to "Landscape".
    @State private var viewportIsWide = false

    init(source: InstalledSource, manga: SourceManga, chapters: [SourceChapter], startIndex: Int, startPage: Int, bookID: UUID?, mode: ReaderMode) {
        self.source = source
        self.manga = manga
        self.chapters = chapters
        self.bookID = bookID
        _index = State(initialValue: min(max(0, startIndex), max(0, chapters.count - 1)))
        _mode = State(initialValue: mode)
        _page = State(initialValue: startPage)
        _pendingStart = State(initialValue: startPage)
    }

    private var chapter: SourceChapter? { chapters.indices.contains(index) ? chapters[index] : nil }
    private var pageCount: Int { model.pages.count }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch model.phase {
            case .loading:
                VStack(spacing: 14) {
                    ProgressView().tint(Theme.amber).scaleEffect(1.3)
                    Text(chapter?.displayTitle ?? "")
                        .font(Theme.ui(14, .medium))
                        .foregroundStyle(Theme.secondaryText)
                }
                .transition(.opacity)
            case .failed(let message):
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle").font(.system(size: 34, weight: .light)).foregroundStyle(Theme.ember)
                    Text(message).font(Theme.ui(15)).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
                    Text("Some chapters are only published on external or official sites.")
                        .font(Theme.ui(12))
                        .foregroundStyle(Theme.tertiaryText)
                        .multilineTextAlignment(.center)
                    HStack(spacing: 10) {
                        Button("Retry") { openChapter(index, startPage: page) }
                            .buttonStyle(SecondaryButtonStyle())
                        if let link = chapter?.url ?? source.baseURL, let url = URL(string: link) {
                            Button("Open website") { websiteURL = url }
                                .buttonStyle(SecondaryButtonStyle())
                        }
                    }
                    .frame(maxWidth: 340)
                    if index + 1 < chapters.count {
                        Button {
                            openChapter(index + 1, startPage: 0)
                        } label: { Label("Skip to \(chapters[index + 1].shortTitle)", systemImage: "forward.fill") }
                            .buttonStyle(PrimaryButtonStyle(tint: Theme.amber))
                            .frame(maxWidth: 340)
                    }
                }
                .padding(30)
            case .ready:
                Group {
                    if mode == .webtoon { webtoon } else { paged }
                }
                .transition(.opacity)
            }

            // Below the chrome so the controls stay readable.
            filterOverlay

            chrome
        }
        .background {
            // The reader's own shape rather than the device orientation, so iPad split view counts too.
            GeometryReader { geo in
                Color.clear.onChange(of: geo.size.width > geo.size.height, initial: true) { _, wide in viewportIsWide = wide }
            }
        }
        .statusBarHidden(!chromeVisible)
        .persistentSystemOverlays(chromeVisible ? .automatic : .hidden)
        .animation(.easeInOut(duration: 0.25), value: model.phase)
        .onAppear {
            settings = ReaderSettings.load().applying(bookID.flatMap { library.book($0)?.series })
            openChapter(index, startPage: page)
        }
        .onDisappear {
            model.cancel()
            UIApplication.shared.isIdleTimerDisabled = false
            purgeFinishedDownloads(keeping: nil)
            // A reading session is what fills the image cache.
            SourceImageCache.scheduleTrim()
        }
        .onChange(of: page) { _, newValue in pageChanged(newValue) }
        .onChange(of: chromeVisible) { _, visible in
            // Showing the controls (a tap, or the settings sheet) pauses auto-scroll.
            if visible { autoScrolling = false }
        }
        .sheet(item: Binding(get: { websiteURL.map(IdentifiedURL.init) }, set: { websiteURL = $0?.url })) { item in
            SourceWebsiteView(url: item.url)
        }
        .sheet(isPresented: $showSettings) {
            settingsSheet
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(36)
                .presentationBackground(Theme.inkRaised)
        }
    }

    // MARK: Overlays

    @ViewBuilder
    private var filterOverlay: some View {
        if let tint = filterTint {
            tint.blendMode(.multiply)
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
        if dimming > 0 {
            Color.black.opacity(dimming)
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
    }

    private var filterTint: Color? {
        switch settings.filter {
        case .none: return nil
        case .sepia: return Color(red: 1, green: 0.9, blue: 0.75)
        case .night: return Color(red: 1, green: 0.66, blue: 0.45)
        }
    }

    /// Black overlay opacity; night mode dims a little more on top of the brightness setting.
    private var dimming: Double {
        let brightness = settings.filter == .night ? settings.brightness * 0.8 : settings.brightness
        return min(max(1 - brightness, 0), 0.8)
    }

    // MARK: Modes

    private var webtoon: some View {
        GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(0..<pageCount, id: \.self) { i in
                            ReaderPage(model: model, index: i, width: geo.size.width, height: geo.size.height, zoomable: false,
                                       fit: settings.fit, cropBorders: settings.cropBorders, upscale: settings.upscale,
                                       onRetry: { model.retry(i, source: source, sources: sources) })
                                .id(i)
                        }
                        chapterEnd
                            .frame(minHeight: geo.size.height * 0.6)
                            .id(pageCount)
                    }
                    .scrollTargetLayout()
                    .background {
                        // Tracks the scroll offset for tap zones and auto-scroll without re-rendering on every frame.
                        GeometryReader { content in
                            Color.clear.onChange(of: content.frame(in: WebtoonScrollTracker.space).minY, initial: true) { _, minY in
                                scrollTracker.offset = -minY
                            }
                        }
                    }
                    .overlay(alignment: .top) {
                        // iOS 17's ScrollView can only scroll to a view, not to an offset: tap zones and auto-scroll
                        // move this marker to the wanted offset, then scroll to it.
                        Color.clear
                            .frame(width: 1, height: 1)
                            .id(WebtoonScrollTracker.marker)
                            .padding(.top, scrollMarkerY)
                            .allowsHitTesting(false)
                    }
                }
                .coordinateSpace(WebtoonScrollTracker.space)
                .scrollPosition(id: $webtoonPosition, anchor: .top)
                .scrollIndicators(.hidden)
                .onTapGesture(coordinateSpace: .global) { location in
                    let frame = geo.frame(in: .global)
                    webtoonTap((location.y - frame.minY) / max(frame.height, 1), viewport: frame.height, proxy: proxy)
                }
                .task(id: autoScrolling) {
                    guard autoScrolling else { return }
                    await runAutoScroll(proxy: proxy)
                }
                .onAppear {
                    if pendingStart > 0 {
                        let target = min(pendingStart, max(0, pageCount - 1))
                        DispatchQueue.main.async { proxy.scrollTo(target, anchor: .top) }
                    }
                    pendingStart = 0
                }
                .onChange(of: webtoonPosition) { _, newValue in
                    if let newValue { page = min(newValue, pageCount) }
                }
            }
        }
        .ignoresSafeArea()
    }

    /// Pages, or spreads, then the chapter end. Tags are page indices, or spread indices while spreads are on.
    private var paged: some View {
        GeometryReader { geo in
            let layout = spreadLayout
            TabView(selection: Binding(get: { selection(showing: page) }, set: { select($0) })) {
                if let layout {
                    ForEach(layout.spreads, id: \.self) { spread in
                        spreadPage(spread, size: geo.size)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .environment(\.layoutDirection, .leftToRight)
                            .tag(layout.spreadIndex(containing: spread.first ?? 0))
                    }
                } else {
                    ForEach(0..<pageCount, id: \.self) { i in
                        singlePage(i, size: geo.size)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .environment(\.layoutDirection, .leftToRight)
                            .tag(i)
                    }
                }
                chapterEnd
                    .environment(\.layoutDirection, .leftToRight)
                    .tag(layout?.spreads.count ?? pageCount)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .environment(\.layoutDirection, mode == .rightToLeft ? .rightToLeft : .leftToRight)
            // Tags switch between page and spread indices when spreads turn on or off (often mid-rotation); a fresh
            // TabView starts from `page` instead of reporting its old index, which would mean something else now.
            .id(layout != nil)
        }
        .ignoresSafeArea()
    }

    private func singlePage(_ i: Int, size: CGSize) -> some View {
        ReaderPage(model: model, index: i, width: size.width, height: size.height, zoomable: true,
                   fit: settings.fit, cropBorders: settings.cropBorders, upscale: settings.upscale,
                   onRetry: { model.retry(i, source: source, sources: sources) },
                   onTap: { fraction in pagedTap(fraction) })
    }

    @ViewBuilder
    private func spreadPage(_ spread: [Int], size: CGSize) -> some View {
        if spread.count == 2 {
            ReaderSpread(model: model, pages: spread, rightToLeft: mode == .rightToLeft, width: size.width, height: size.height,
                         cropBorders: settings.cropBorders, upscale: settings.upscale,
                         onRetry: { model.retry($0, source: source, sources: sources) },
                         onTap: { fraction in pagedTap(fraction) })
        } else {
            singlePage(spread.first ?? 0, size: size)
        }
    }

    // MARK: Spreads

    /// Spreads show in the paged modes when the setting and the reader's shape call for them.
    private var spreadsActive: Bool { mode != .webtoon && settings.spreads.isActive(wideViewport: viewportIsWide) }

    /// How pages pair up, or nil when paged mode shows one page at a time. Recomputed as wide pages turn up;
    /// everything is kept in page units, so the current page survives re-pairing and rotation.
    private var spreadLayout: SpreadLayout? {
        guard spreadsActive else { return nil }
        let pages = model.pages
        // Text pages scroll, so they stay alone like wide ones.
        return SpreadLayout(pageCount: pages.count, isWide: { model.isWide($0) || pages[$0].text != nil })
    }

    /// The paged selection that shows `page`: the spread holding it, or the page itself.
    private func selection(showing page: Int) -> Int {
        spreadLayout?.spreadIndex(containing: page) ?? page
    }

    /// Moves `page` to a paged selection made by a swipe or tap.
    private func select(_ selection: Int) {
        guard let layout = spreadLayout else {
            page = selection
            return
        }
        // A page scrubbed to inside the visible spread stays as it is.
        guard layout.spreadIndex(containing: page) != selection else { return }
        page = layout.firstPage(of: selection)
    }

    /// The chapter-end slot's selection.
    private var pagedEnd: Int { spreadLayout?.spreads.count ?? pageCount }

    /// "12 / 40", or "12–13 / 40" while a spread shows two pages.
    private var pageLabel: String {
        if let layout = spreadLayout, page < pageCount {
            let spread = layout.spreadIndex(containing: page)
            let first = layout.firstPage(of: spread), last = layout.lastPage(of: spread)
            if last > first { return "\(first + 1)–\(last + 1) / \(pageCount)" }
        }
        return "\(min(page + 1, pageCount)) / \(pageCount)"
    }

    private var chapterEnd: some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 40))
                .foregroundStyle(Theme.sage)
                .symbolEffect(.bounce, value: page >= pageCount)
            Text("Finished \(chapter?.shortTitle ?? "chapter")")
                .font(Theme.display(22, .bold))
                .foregroundStyle(Theme.paper)
            if index + 1 < chapters.count {
                Button {
                    Haptics.rigid()
                    openChapter(index + 1, startPage: 0)
                } label: {
                    Label("Next: \(chapters[index + 1].shortTitle)", systemImage: "arrow.right")
                }
                .buttonStyle(PrimaryButtonStyle(tint: Theme.amber))
                .frame(maxWidth: 280)
            } else {
                Text("You're all caught up.")
                    .font(Theme.ui(15))
                    .foregroundStyle(Theme.secondaryText)
                Button("Close reader") { dismiss() }
                    .buttonStyle(SecondaryButtonStyle())
                    .frame(maxWidth: 220)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(30)
        .contentShape(Rectangle())
        .onTapGesture { toggleChrome() }
    }

    // MARK: Chrome

    private var chrome: some View {
        VStack {
            if chromeVisible {
                HStack(spacing: 12) {
                    CircleIconButton(symbol: "xmark") { dismiss() }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(manga.title)
                            .font(Theme.ui(15, .bold))
                            .foregroundStyle(Theme.paper)
                            .lineLimit(1)
                        Text(chapter?.displayTitle ?? "")
                            .font(Theme.ui(12, .medium))
                            .foregroundStyle(Theme.secondaryText)
                            .lineLimit(1)
                            .contentTransition(.opacity)
                    }
                    Spacer()
                    CircleIconButton(symbol: "slider.horizontal.3") { showSettings = true }
                        .accessibilityLabel("Reader settings")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            Spacer()
            if chromeVisible && pageCount > 0 {
                VStack(spacing: 10) {
                    HStack {
                        Text(pageLabel)
                            .font(Theme.ui(13, .bold))
                            .monospacedDigit()
                            .foregroundStyle(Theme.paper)
                            .contentTransition(.numericText(value: Double(page)))
                        Spacer()
                        if let bookID, let book = library.book(bookID), let series = book.series, series.chapterCount > 0 {
                            Text("\(series.readChapters.count)/\(series.chapterCount) chapters")
                                .font(Theme.ui(12, .medium))
                                .foregroundStyle(Theme.secondaryText)
                        }
                        if mode == .webtoon {
                            // Pausing is a tap anywhere on the page, which also brings this bar back.
                            Button {
                                Haptics.tap()
                                autoScrolling = true
                                chromeVisible = false
                            } label: {
                                Label("Auto-scroll", systemImage: "play.fill")
                                    .font(Theme.ui(12, .bold))
                                    .foregroundStyle(Theme.ink)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(Capsule().fill(Theme.amber))
                            }
                            .buttonStyle(PressableStyle(scale: 0.9))
                        }
                    }
                    HStack(spacing: 12) {
                        chapterButton("backward.end.fill", enabled: index > 0) { openChapter(index - 1, startPage: 0) }
                        Slider(value: Binding(get: { Double(min(page, max(0, pageCount - 1))) }, set: { newValue in
                            jump(to: Int(newValue.rounded()))
                        }), in: 0...Double(max(1, pageCount - 1)), step: 1)
                        .tint(Theme.amber)
                        .environment(\.layoutDirection, mode == .rightToLeft ? .rightToLeft : .leftToRight)
                        chapterButton("forward.end.fill", enabled: index + 1 < chapters.count) { openChapter(index + 1, startPage: 0) }
                    }
                }
                .padding(16)
                .glassBackground(RoundedRectangle(cornerRadius: 26, style: .continuous))
                .padding(.horizontal, 14)
                .padding(.bottom, 6)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if pageCount > 0 {
                HStack(spacing: 5) {
                    if autoScrolling { Image(systemName: "play.fill").font(.system(size: 8, weight: .bold)) }
                    Text(pageLabel)
                }
                .font(Theme.ui(11, .bold))
                .monospacedDigit()
                .foregroundStyle(Theme.paper.opacity(0.8))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Capsule().fill(.black.opacity(0.5)))
                .padding(.bottom, 4)
                .transition(.opacity)
                .allowsHitTesting(false)
            }
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.86), value: chromeVisible)
    }

    private func chapterButton(_ symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(enabled ? Theme.paper : Theme.tertiaryText)
                .frame(width: 38, height: 38)
                .background(Circle().fill(Color.white.opacity(0.08)))
        }
        .buttonStyle(PressableStyle(scale: 0.85))
        .disabled(!enabled)
    }

    // MARK: Behaviour

    private func toggleChrome() {
        Haptics.soft()
        chromeVisible.toggle()
    }

    private func jump(to target: Int) {
        guard target != page else { return }
        Haptics.select()
        // Paged mode follows `page`, showing the spread that holds it when spreads are on.
        if mode == .webtoon { webtoonPosition = target }
        page = target
    }

    /// A tap on a paged image; `fraction` is measured from the left edge.
    private func pagedTap(_ fraction: CGFloat) {
        switch settings.tapAction(at: Double(fraction), rightToLeft: mode == .rightToLeft) {
        case .previous: turnPage(by: -1)
        case .next: turnPage(by: 1)
        case .toggleControls: toggleChrome()
        }
    }

    /// Moves one page, or one spread, within the chapter plus the trailing chapter-end slot.
    private func turnPage(by delta: Int) {
        let current = selection(showing: page)
        let target = min(max(current + delta, 0), pagedEnd)
        guard target != current else { return }
        withAnimation(.easeInOut(duration: 0.25)) { select(target) }
    }

    /// A tap on the vertical reader; `fraction` is measured from the top of the screen.
    private func webtoonTap(_ fraction: CGFloat, viewport: CGFloat, proxy: ScrollViewProxy) {
        if autoScrolling {
            // Any tap pauses auto-scroll and brings the controls back.
            autoScrolling = false
            if !chromeVisible { toggleChrome() }
            return
        }
        switch settings.tapAction(at: Double(fraction)) {
        case .previous:
            scrollWebtoon(to: scrollTracker.offset - viewport * 0.8, proxy: proxy, animation: .easeInOut(duration: 0.3))
        case .next:
            scrollWebtoon(to: scrollTracker.offset + viewport * 0.8, proxy: proxy, animation: .easeInOut(duration: 0.3))
        case .toggleControls:
            toggleChrome()
        }
    }

    private func scrollWebtoon(to offset: CGFloat, proxy: ScrollViewProxy, animation: Animation) {
        scrollMarkerY = max(0, offset)
        Task { @MainActor in
            // Let SwiftUI lay the marker out at its new offset before scrolling to it.
            try? await Task.sleep(for: .milliseconds(20))
            withAnimation(animation) { proxy.scrollTo(WebtoonScrollTracker.marker, anchor: .top) }
        }
    }

    /// Scrolls at `autoScrollSpeed` in chained one-second linear legs. A finger on the screen interrupts a leg and the
    /// end of the chapter cuts one short; either way the offset ends up off course, which stops auto-scroll.
    private func runAutoScroll(proxy: ScrollViewProxy) async {
        let leg = 1.0
        var expected = scrollTracker.offset
        while autoScrolling, !Task.isCancelled {
            let distance = CGFloat(settings.autoScrollSpeed * leg)
            let current = scrollTracker.offset
            if abs(current - expected) > max(24, distance * 0.4) {
                autoScrolling = false
                return
            }
            expected = current + distance
            scrollWebtoon(to: expected, proxy: proxy, animation: .linear(duration: leg))
            try? await Task.sleep(for: .seconds(leg))
        }
    }

    // MARK: Settings

    private func setMode(_ newValue: ReaderMode) {
        autoScrolling = false
        withAnimation(.easeInOut) { mode = newValue }
        pendingStart = min(page, max(0, pageCount - 1))
        if let bookID { library.setReadingMode(newValue, for: bookID) }
    }

    /// Changes a global default, leaving any series overrides alone.
    private func setGlobal<Value>(_ keyPath: WritableKeyPath<ReaderSettings, Value>, _ value: Value) {
        settings[keyPath: keyPath] = value
        var global = ReaderSettings.load()
        global[keyPath: keyPath] = value
        global.save()
    }

    private func globalBinding<Value>(_ keyPath: WritableKeyPath<ReaderSettings, Value>) -> Binding<Value> {
        Binding(get: { settings[keyPath: keyPath] }, set: { setGlobal(keyPath, $0) })
    }

    /// Fit and cropping depend on the scans, so in a library series they're remembered for that series only.
    private func setFit(_ fit: ReaderFit) {
        if let bookID {
            settings.fit = fit
            library.setFitMode(fit, for: bookID)
        } else {
            setGlobal(\.fit, fit)
        }
    }

    private func setCropBorders(_ crop: Bool) {
        if let bookID {
            settings.cropBorders = crop
            library.setCropBorders(crop, for: bookID)
        } else {
            setGlobal(\.cropBorders, crop)
        }
    }

    /// What sharpening has done in this chapter, so it's clear whether it's working.
    private var sharpenStatus: String {
        let report = model.sharpenReport
        if let problem = report.problem { return "Sharpening isn't working: \(problem)" }
        if report.lowPowerMode { return "Paused while Low Power Mode is on." }
        if report.sharpened > 0 {
            return "\(report.sharpened) \(report.sharpened == 1 ? "page" : "pages") sharpened in this chapter. A ✨ shows on a page while it's being worked on."
        }
        if report.alreadySharp > 0 { return "This chapter's pages are already sharper than your screen, so there's nothing to do." }
        return "Pages are sharpened as they come into view. A ✨ shows on a page while it's being worked on."
    }

    /// Whether sharpening helps depends on the scans too, so a library series remembers it.
    private func setUpscale(_ upscale: Bool) {
        if let bookID {
            settings.upscale = upscale
            library.setUpscale(upscale, for: bookID)
        } else {
            setGlobal(\.upscale, upscale)
        }
    }

    private var settingsSheet: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack {
                    Text("Reader settings")
                        .font(Theme.display(22, .bold))
                        .foregroundStyle(Theme.paper)
                    Spacer()
                    Button("Done") { showSettings = false }
                        .font(Theme.ui(15, .bold))
                        .foregroundStyle(Theme.amber)
                }

                settingsSection("Reading mode") {
                    ReaderOptionPicker(options: ReaderMode.allCases, selection: mode,
                                       title: { $0.title }, symbol: { $0.symbol }, onSelect: { setMode($0) })
                }

                settingsSection("Page") {
                    ReaderOptionPicker(options: ReaderFit.allCases, selection: settings.fit,
                                       title: { $0.title }, symbol: { $0.symbol }, onSelect: { setFit($0) })
                    VStack(spacing: 14) {
                        settingToggle("Crop borders", subtitle: "Trim plain white or black margins", symbol: "crop",
                                      isOn: Binding(get: { settings.cropBorders }, set: { setCropBorders($0) }))
                        if PageUpscaler.isAvailable {
                            Divider().overlay(Theme.hairline)
                            settingToggle("Sharpen pages", subtitle: "Upscale low-resolution pages with AI, on this device",
                                          symbol: "sparkles", isOn: Binding(get: { settings.upscale }, set: { setUpscale($0) }))
                            if settings.upscale {
                                Text(sharpenStatus)
                                    .font(Theme.ui(12))
                                    .foregroundStyle(model.sharpenReport.problem == nil ? Theme.tertiaryText : Theme.ember)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.leading, 36)
                            }
                        }
                    }
                    .card(padding: 16, radius: 22)
                    if bookID != nil {
                        Text("Fit, cropping and sharpening are saved for this series.")
                            .font(Theme.ui(12))
                            .foregroundStyle(Theme.tertiaryText)
                    }
                }

                settingsSection("Taps") {
                    VStack(spacing: 14) {
                        settingToggle("Tap zones",
                                      subtitle: mode == .webtoon ? "Tap the top or bottom third to scroll"
                                                                 : "Tap the left or right third to turn the page",
                                      symbol: "hand.tap", isOn: globalBinding(\.tapZones))
                        Divider().overlay(Theme.hairline)
                        settingToggle("Invert taps", subtitle: nil, symbol: "arrow.left.arrow.right",
                                      isOn: globalBinding(\.invertTaps))
                            .disabled(!settings.tapZones)
                            .opacity(settings.tapZones ? 1 : 0.45)
                    }
                    .card(padding: 16, radius: 22)
                }

                settingsSection("Display") {
                    HStack(spacing: 12) {
                        Image(systemName: "sun.min").foregroundStyle(Theme.secondaryText)
                        Slider(value: globalBinding(\.brightness), in: ReaderSettings.brightnessRange)
                            .tint(Theme.amber)
                        Image(systemName: "sun.max.fill").foregroundStyle(Theme.amber)
                    }
                    .card(padding: 16, radius: 22)
                    ReaderOptionPicker(options: ReaderFilter.allCases, selection: settings.filter,
                                       title: { $0.title }, symbol: { filterSymbol($0) },
                                       onSelect: { setGlobal(\.filter, $0) })
                    VStack(spacing: 14) {
                        settingToggle("Keep screen on", subtitle: nil, symbol: "lightbulb",
                                      isOn: Binding(get: { settings.keepScreenOn }, set: { newValue in
                                          setGlobal(\.keepScreenOn, newValue)
                                          UIApplication.shared.isIdleTimerDisabled = newValue
                                      }))
                    }
                    .card(padding: 16, radius: 22)
                }

                if mode != .webtoon {
                    settingsSection("Two-page spreads") {
                        ReaderOptionPicker(options: ReaderSpreads.allCases, selection: settings.spreads,
                                           title: { $0.title }, symbol: { $0.symbol }, onSelect: { setGlobal(\.spreads, $0) })
                        Text("Facing pages side by side. The cover and wide pages stay on their own.")
                            .font(Theme.ui(12))
                            .foregroundStyle(Theme.tertiaryText)
                    }
                }

                if mode == .webtoon {
                    settingsSection("Auto-scroll") {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("Speed").font(Theme.ui(15, .semibold)).foregroundStyle(Theme.paper)
                                Spacer()
                                Text("\(Int(settings.autoScrollSpeed)) pt/s")
                                    .font(Theme.ui(13, .semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(Theme.secondaryText)
                            }
                            Slider(value: globalBinding(\.autoScrollSpeed), in: ReaderSettings.autoScrollRange, step: 5)
                                .tint(Theme.amber)
                        }
                        .card(padding: 16, radius: 22)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 24)
            .padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
    }

    private func settingsSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).sectionTitle()
            content()
        }
    }

    private func settingToggle(_ title: String, subtitle: String?, symbol: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.amber)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Theme.ui(15, .semibold)).foregroundStyle(Theme.paper)
                    if let subtitle {
                        Text(subtitle).font(Theme.ui(12)).foregroundStyle(Theme.tertiaryText)
                    }
                }
            }
        }
        .tint(Theme.amber)
    }

    private func filterSymbol(_ filter: ReaderFilter) -> String {
        switch filter {
        case .none: return "circle.slash"
        case .sepia: return "cup.and.saucer"
        case .night: return "moon.fill"
        }
    }

    private func openChapter(_ newIndex: Int, startPage: Int) {
        guard chapters.indices.contains(newIndex) else { return }
        purgeFinishedDownloads(keeping: chapters[newIndex].key)
        index = newIndex
        page = startPage
        webtoonPosition = nil
        pendingStart = startPage
        chapterOpened = Date()
        autoScrolling = false
        scrollMarkerY = 0
        UIApplication.shared.isIdleTimerDisabled = settings.keepScreenOn
        let local = downloads.localChapter(sourceKey: source.key, mangaKey: manga.key, chapterKey: chapters[newIndex].key)
        model.load(source: source, manga: manga, chapter: chapters[newIndex], sources: sources, startPage: startPage, local: local)
        if let bookID { library.updatePosition(bookID, chapter: chapters[newIndex], page: startPage) }
    }

    private func pageChanged(_ newValue: Int) {
        model.focus(newValue)
        guard let chapter, pageCount > 0 else { return }
        if chromeVisible && newValue > 0 && newValue < pageCount { chromeVisible = false }
        // A spread has both its pages on screen, so progress counts the later one.
        let shown = spreadLayout.map { $0.lastPage(of: $0.spreadIndex(containing: newValue)) } ?? newValue
        if let bookID { library.updatePosition(bookID, chapter: chapter, page: min(shown, pageCount - 1)) }
        if shown >= pageCount - 1 && !recorded.contains(chapter.key) {
            recorded.insert(chapter.key)
            if model.isLocal && ReaderSettings.load().deleteAfterReading { finishedDownloads.insert(chapter.key) }
            if let bookID {
                library.recordChapter(bookID, chapter: chapter, pages: pageCount, duration: Date().timeIntervalSince(chapterOpened))
            }
        }
    }

    /// Deletes finished downloads, except the chapter about to be shown (its files may still be loading).
    private func purgeFinishedDownloads(keeping key: String?) {
        let targets = finishedDownloads.filter { $0 != key }
        guard !targets.isEmpty else { return }
        downloads.deleteChapters(Array(targets), sourceKey: source.key, mangaKey: manga.key)
        finishedDownloads.subtract(targets)
    }
}

/// The webtoon scroll offset, kept out of SwiftUI's observation so scrolling doesn't re-render the reader every frame.
private final class WebtoonScrollTracker {
    static let marker = "reader.scrollMarker"
    static let space = NamedCoordinateSpace.named("reader.webtoon")
    var offset: CGFloat = 0
}

/// A row of large option buttons for the reader settings sheet (also used for the global defaults in Settings).
struct ReaderOptionPicker<Option: Hashable & Identifiable>: View {
    let options: [Option]
    let selection: Option
    let title: (Option) -> String
    let symbol: (Option) -> String
    let onSelect: (Option) -> Void

    var body: some View {
        HStack(spacing: 8) {
            ForEach(options) { option in
                let selected = option == selection
                Button {
                    guard !selected else { return }
                    Haptics.select()
                    onSelect(option)
                } label: {
                    VStack(spacing: 6) {
                        // A fixed glyph box: symbols differ in height, which made the tiles uneven.
                        Image(systemName: symbol(option))
                            .font(.system(size: 17, weight: .semibold))
                            .frame(height: 22)
                        Text(title(option))
                            .font(Theme.ui(12, .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    .foregroundStyle(selected ? Theme.ink : Theme.paper)
                    .padding(.vertical, 10)
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity, minHeight: 64)
                    .background(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                        .fill(selected ? AnyShapeStyle(Theme.amber) : AnyShapeStyle(Color.white.opacity(0.06))))
                    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                        .strokeBorder(selected ? Color.clear : Theme.hairline))
                    .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
                }
                .buttonStyle(PressableStyle(scale: 0.94))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}

/// One page of a chapter: decodes at display width, with retry on failure.
private struct ReaderPage: View {
    let model: ReaderModel
    let index: Int
    let width: CGFloat
    /// Viewport height, for fit-height in vertical mode.
    let height: CGFloat
    let zoomable: Bool
    let fit: ReaderFit
    let cropBorders: Bool
    /// Sharpen the page with the upscaling model once the plain decode is showing.
    let upscale: Bool
    var onRetry: () -> Void
    /// Paged taps, with the horizontal position as a fraction of the width from the left edge.
    var onTap: (CGFloat) -> Void = { _ in }

    @State private var image: UIImage?
    /// How `image` was made, so toggling cropping or sharpening re-decodes.
    @State private var decoded: PageStyle?
    /// The model is working on this page.
    @State private var sharpening = false
    @Environment(\.displayScale) private var displayScale

    private struct DecodeRequest: Equatable {
        var state: ReaderModel.PageState
        var style: PageStyle
    }

    var body: some View {
        let state = model.states.indices.contains(index) ? model.states[index] : .waiting
        Group {
            if let text = model.pages.indices.contains(index) ? model.pages[index].text : nil {
                ScrollView {
                    Text(text)
                        .font(.system(size: 17, design: .serif))
                        .foregroundStyle(Theme.paper)
                        .padding(24)
                }
            } else if let image {
                if zoomable {
                    ZoomableImage(image: image, fit: fit, onTap: onTap)
                } else {
                    let size = verticalSize(for: image.size)
                    Image(uiImage: image)
                        .resizable()
                        .frame(width: size.width, height: size.height)
                        .frame(width: width)
                }
            } else if case .failed(let message) = state {
                VStack(spacing: 10) {
                    Image(systemName: "photo.badge.exclamationmark").font(.system(size: 28)).foregroundStyle(Theme.ember)
                    Text(message).font(Theme.ui(12)).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center).lineLimit(4)
                    Button("Retry", action: onRetry).font(Theme.ui(14, .bold)).foregroundStyle(Theme.amber)
                }
                .padding(24)
                .frame(width: width, height: width * 1.3)
            } else {
                ZStack {
                    Color.white.opacity(0.03)
                    VStack(spacing: 8) {
                        ProgressView().tint(Theme.secondaryText)
                        Text("\(index + 1)").font(Theme.ui(12, .bold)).foregroundStyle(Theme.tertiaryText)
                    }
                }
                .frame(width: width, height: width * 1.4)
            }
        }
        .overlay(alignment: .topTrailing) {
            if sharpening { SharpeningBadge() }
        }
        .task(id: DecodeRequest(state: state, style: style)) { await decode(state) }
    }

    private var style: PageStyle { PageStyle(crop: cropBorders, upscale: upscale && PageUpscaler.isAvailable) }

    /// Vertical mode: pages fill the width; with fit-height, tall pages shrink until they fit on screen.
    private func verticalSize(for size: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0 else { return CGSize(width: width, height: width) }
        let filled = CGSize(width: width, height: width * size.height / size.width)
        guard fit == .height, height > 0, filled.height > height else { return filled }
        return CGSize(width: height * size.width / size.height, height: height)
    }

    private func decode(_ state: ReaderModel.PageState) async {
        let style = style
        guard state == .loaded, image == nil || decoded != style, let data = model.data[index] else { return }
        let screenWidth = width * displayScale
        let maxWidth = screenWidth * (zoomable ? 2 : 1)
        // Sharpened for the screen's pixels, with room to zoom in paged mode.
        let key = "\(index)|\(Int(maxWidth))|\(style.crop)"
        if style.upscale, let cached = model.sharpenedImage(key) {
            decoded = style
            image = cached
            return
        }
        let crop = style.crop
        let plain = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let image = SourceImageCache.downsample(data, maxWidth: maxWidth) else { return nil }
            return crop ? PageCrop.cropped(image) : image
        }.value
        guard !Task.isCancelled else { return }
        decoded = style
        withAnimation(.easeOut(duration: 0.25)) { image = plain }
        // The plain page shows straight away; the sharp one fades in over it when the model is done.
        guard style.upscale, let plain else { return }
        withAnimation(.easeOut(duration: 0.2)) { sharpening = true }
        let outcome = await PageUpscaler.shared.sharpen(plain, toWidth: maxWidth)
        withAnimation(.easeOut(duration: 0.3)) { sharpening = false }
        model.record(outcome)
        guard case .sharpened(let sharp) = outcome, !Task.isCancelled, decoded == style else { return }
        model.storeSharpened(sharp, for: key)
        withAnimation(.easeOut(duration: 0.35)) { image = sharp }
    }
}

/// A small pulsing mark on a page the model is working on.
private struct SharpeningBadge: View {
    var body: some View {
        Image(systemName: "sparkles")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Theme.amber)
            .symbolEffect(.pulse)
            .padding(7)
            .background(Circle().fill(.black.opacity(0.55)))
            .padding(10)
            .transition(.opacity)
            .allowsHitTesting(false)
            .accessibilityLabel("Sharpening page")
    }
}

/// How a page image was made: decoded images are redone when either changes.
private struct PageStyle: Equatable {
    var crop: Bool
    var upscale: Bool
}

/// Two facing pages drawn as one image, so the pair fits the screen and zooms and pans as a whole.
private struct ReaderSpread: View {
    let model: ReaderModel
    /// The two pages in page order; right-to-left reading puts the later page on the left.
    let pages: [Int]
    let rightToLeft: Bool
    let width: CGFloat
    let height: CGFloat
    let cropBorders: Bool
    let upscale: Bool
    var onRetry: (Int) -> Void
    /// Taps, with the horizontal position as a fraction of the width from the left edge.
    var onTap: (CGFloat) -> Void

    @State private var image: UIImage?
    /// How `image` was drawn, so toggling cropping, sharpening or the reading direction redraws it.
    @State private var drawn: Style?
    @State private var sharpening = false
    @Environment(\.displayScale) private var displayScale

    private struct Style: Equatable {
        var crop: Bool
        var upscale: Bool
        var rightToLeft: Bool
    }

    private var style: Style { Style(crop: cropBorders, upscale: upscale && PageUpscaler.isAvailable, rightToLeft: rightToLeft) }

    private struct DecodeRequest: Equatable {
        var states: [ReaderModel.PageState]
        var style: Style
    }

    var body: some View {
        let states = pages.map { model.states.indices.contains($0) ? model.states[$0] : ReaderModel.PageState.waiting }
        let failures = failedMessages(states)
        Group {
            if let image {
                // Fit height: the whole spread on screen, like an open book.
                ZoomableImage(image: image, fit: .height, onTap: onTap)
            } else if let message = failures.first {
                VStack(spacing: 10) {
                    Image(systemName: "photo.badge.exclamationmark").font(.system(size: 28)).foregroundStyle(Theme.ember)
                    Text(message).font(Theme.ui(12)).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center).lineLimit(4)
                    Button("Retry") {
                        for (page, state) in zip(pages, states) {
                            if case .failed = state { onRetry(page) }
                        }
                    }
                    .font(Theme.ui(14, .bold))
                    .foregroundStyle(Theme.amber)
                }
                .padding(24)
                .frame(width: width, height: height)
            } else {
                ZStack {
                    Color.white.opacity(0.03)
                    VStack(spacing: 8) {
                        ProgressView().tint(Theme.secondaryText)
                        Text(pages.map { "\($0 + 1)" }.joined(separator: "–"))
                            .font(Theme.ui(12, .bold))
                            .foregroundStyle(Theme.tertiaryText)
                    }
                }
                .frame(width: width, height: height)
            }
        }
        .overlay(alignment: .topTrailing) {
            if sharpening { SharpeningBadge() }
        }
        .task(id: DecodeRequest(states: states, style: style)) { await decode(states) }
    }

    private func failedMessages(_ states: [ReaderModel.PageState]) -> [String] {
        states.compactMap { state -> String? in
            if case .failed(let message) = state { return message }
            return nil
        }
    }

    private func decode(_ states: [ReaderModel.PageState]) async {
        let style = style
        guard states.allSatisfy({ $0 == .loaded }), image == nil || drawn != style else { return }
        let ordered = style.rightToLeft ? Array(pages.reversed()) : pages
        let datas = ordered.compactMap { model.data[$0] }
        guard datas.count == ordered.count else { return }
        // Each page gets at most half the width; decoding at the full width leaves room to zoom in.
        let maxWidth = width * displayScale
        let crop = style.crop
        let key = "spread|\(ordered.map(String.init).joined(separator: ","))|\(Int(maxWidth))|\(crop)"
        if style.upscale, let cached = model.sharpenedImage(key) {
            drawn = style
            image = cached
            return
        }
        let halves = await Task.detached(priority: .userInitiated) { () -> [UIImage]? in
            var halves: [UIImage] = []
            for data in datas {
                guard let image = SourceImageCache.downsample(data, maxWidth: maxWidth) else { return nil }
                halves.append(crop ? PageCrop.cropped(image) : image)
            }
            return halves
        }.value
        guard !Task.isCancelled else { return }
        let composed = await Task.detached(priority: .userInitiated) { halves.flatMap(SpreadLayout.compose) }.value
        drawn = style
        withAnimation(.easeOut(duration: 0.25)) { image = composed }
        // Each page fills about half the screen; twice that leaves room to zoom in.
        guard style.upscale, let halves else { return }
        withAnimation(.easeOut(duration: 0.2)) { sharpening = true }
        defer { withAnimation(.easeOut(duration: 0.3)) { sharpening = false } }
        var sharp: [UIImage] = []
        for half in halves {
            guard !Task.isCancelled else { return }
            let outcome = await PageUpscaler.shared.sharpen(half, toWidth: maxWidth)
            model.record(outcome)
            if case .sharpened(let image) = outcome { sharp.append(image) } else { sharp.append(half) }
        }
        guard !Task.isCancelled, drawn == style, zip(sharp, halves).contains(where: { $0 !== $1 }) else { return }
        guard let recomposed = await Task.detached(priority: .userInitiated, operation: { SpreadLayout.compose(sharp) }).value,
              !Task.isCancelled, drawn == style else { return }
        model.storeSharpened(recomposed, for: key)
        withAnimation(.easeOut(duration: 0.35)) { image = recomposed }
    }
}

/// Pinch- and double-tap-zoomable image for paged reading.
struct ZoomableImage: UIViewRepresentable {
    let image: UIImage
    var fit: ReaderFit = .height
    /// Called with the tap's horizontal position as a fraction of the width from the left edge.
    var onTap: (CGFloat) -> Void

    func makeUIView(context: Context) -> ZoomScrollView {
        let view = ZoomScrollView()
        view.onTap = onTap
        view.fit = fit
        return view
    }

    func updateUIView(_ view: ZoomScrollView, context: Context) {
        view.onTap = onTap
        view.fit = fit
        view.display(image)
    }
}

final class ZoomScrollView: UIScrollView, UIScrollViewDelegate {
    private let imageView = UIImageView()
    var onTap: (CGFloat) -> Void = { _ in }
    var fit: ReaderFit = .height {
        didSet { if fit != oldValue { resetZoom() } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        minimumZoomScale = 1
        maximumZoomScale = 4
        bouncesZoom = true
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        backgroundColor = .clear
        imageView.contentMode = .scaleAspectFit
        addSubview(imageView)
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap(_:)))
        singleTap.require(toFail: doubleTap)
        addGestureRecognizer(singleTap)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func display(_ image: UIImage) {
        guard imageView.image !== image else { return }
        let old = imageView.image?.size
        imageView.image = image
        // The same page swapped for its sharpened version keeps the reader's zoom; anything else starts afresh.
        if let old, old.width > 0, image.size.width > 0,
           abs(old.height / old.width - image.size.height / image.size.width) < 0.01 {
            return
        }
        resetZoom()
    }

    private func resetZoom() {
        zoomScale = 1
        contentOffset = .zero
        setNeedsLayout()
    }

    /// Fill the width (scrolling down a tall page) instead of fitting the whole page on screen.
    private var fillsWidth: Bool {
        guard let size = imageView.image?.size, size.width > 0, size.height > 0, bounds.width > 0, bounds.height > 0 else { return false }
        switch fit {
        case .width: return true
        case .height: return false
        case .smart:
            // Fit the whole page unless that would shrink a tall page well below the screen width.
            return min(bounds.width, bounds.height * size.width / size.height) < bounds.width * 0.85
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard zoomScale == 1 else { return }
        var size = bounds.size
        if fillsWidth, let image = imageView.image {
            // Pages shorter than the screen stay centred by the aspect-fit content mode.
            size.height = max(bounds.height, (bounds.width * image.size.height / image.size.width).rounded(.up))
        }
        imageView.frame = CGRect(origin: .zero, size: size)
        contentSize = size
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    @objc private func handleSingleTap(_ gesture: UITapGestureRecognizer) {
        guard bounds.width > 0 else { return }
        onTap((gesture.location(in: self).x - bounds.minX) / bounds.width)
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        if zoomScale > 1 {
            setZoomScale(1, animated: true)
        } else {
            let point = gesture.location(in: imageView)
            let size = CGSize(width: bounds.width / 2.5, height: bounds.height / 2.5)
            zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
        }
    }
}
