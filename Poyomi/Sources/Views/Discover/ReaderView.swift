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
    /// Workers with nothing near the reader to load, parked until the reader moves, a page is retried or the
    /// chapter closes. Parked rather than polling, so a fully loaded chapter costs nothing while it's read.
    @ObservationIgnored private var idleWorkers: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private var memoryWarning: NSObjectProtocol?
    /// Page files of a downloaded chapter by page index; empty when reading online.
    @ObservationIgnored private var localFiles: [Int: URL] = [:]
    /// The open chapter is read from a download.
    @ObservationIgnored private(set) var isLocal = false
    /// Pixel size of each loaded image page, read from its header so spreads know which pages are wide without decoding.
    @ObservationIgnored private(set) var sizes: [Int: CGSize] = [:]
    /// Pages wider than tall. Observed, so spreads re-pair when one turns up; it only changes when a wide page loads.
    private(set) var widePages: Set<Int> = []
    /// What sharpening has done in this chapter, shown under the switch in the reader settings.
    struct SharpenReport: Equatable {
        var sharpened = 0
        var alreadySharp = 0
        var lowPowerMode = false
        var tooHot = false
        var problem: String?
    }

    private(set) var sharpenReport = SharpenReport()

    func record(_ outcome: PageUpscaler.Outcome) {
        switch outcome {
        case .sharpened: sharpenReport.sharpened += 1
        case .alreadySharp: sharpenReport.alreadySharp += 1
        case .lowPowerMode: sharpenReport.lowPowerMode = true
        case .tooHot: sharpenReport.tooHot = true
        case .failed(let message): sharpenReport.problem = message
        case .cancelled: break
        }
    }

    /// Decoded page and spread images within the keep window, by the key their view decodes with. The views hold
    /// their image in `@State`, which a lazy stack keeps for views scrolled out of sight; they let go of it when they
    /// disappear and show this copy when they come back, so only the pages near the reader stay decoded.
    /// A sharpened image replaces the plain one under the same key, so sharpening never holds a page twice.
    @ObservationIgnored private var decoded: [String: (pages: [Int], image: UIImage, sharp: Bool)] = [:]

    func isWide(_ index: Int) -> Bool { widePages.contains(index) }

    func decodedImage(_ key: String) -> UIImage? { decoded[key]?.image }

    /// Whether the image stored under `key` has been sharpened.
    func isSharpened(_ key: String) -> Bool { decoded[key]?.sharp ?? false }

    func storeDecoded(_ image: UIImage, key: String, pages: [Int], sharp: Bool = false) {
        // Only pages still held: one dropped while decoding would otherwise stay decoded.
        guard pages.allSatisfy({ data[$0] != nil }) else { return }
        decoded[key] = (pages, image, sharp)
    }

    func load(source: InstalledSource, manga: SourceManga, chapter: SourceChapter, sources: SourceManager, startPage: Int,
              local: LocalChapter? = nil) {
        task?.cancel()
        // The previous chapter's parked workers see the cancellation and stop.
        wakeWorkers()
        observeMemoryWarnings()
        phase = .loading
        pages = []
        states = []
        data = [:]
        decoded = [:]
        sizes = [:]
        widePages = []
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

    /// Hint from the UI about where the reader is, so nearby pages load first and far ones are let go.
    func focus(_ index: Int) {
        priority = index
        evictFarPages()
        // New pages may have come into the load window.
        wakeWorkers()
    }

    /// Under memory pressure, lets go of every decoded image the views aren't holding and of page bytes outside
    /// the load window. They come back from the image cache or the download as the reader needs them.
    private func observeMemoryWarnings() {
        guard memoryWarning == nil else { return }
        memoryWarning = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
                                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.trimForMemoryWarning() }
        }
    }

    private func trimForMemoryWarning() {
        decoded = [:]
        for index in Array(data.keys) where !ReaderWindow.loads(index, around: priority) {
            data[index] = nil
            if states.indices.contains(index), states[index] == .loaded { states[index] = .waiting }
        }
    }

    /// Drops the image bytes of pages far from the reader, so long chapters don't fill memory. Their views drop
    /// the decoded image too (state goes back to waiting). They load again from the image cache or the download
    /// if the reader comes back. Pixel sizes are kept, so placeholders keep the page's height.
    private func evictFarPages() {
        let evicted = ReaderWindow.evictable(loaded: Array(data.keys), around: priority)
        guard !evicted.isEmpty else { return }
        for index in evicted {
            data[index] = nil
            if states.indices.contains(index), states[index] == .loaded { states[index] = .waiting }
        }
        let dropped = Set(evicted)
        decoded = decoded.filter { $0.value.pages.allSatisfy { !dropped.contains($0) } }
    }

    /// The page's pixel size once it has loaded at least once in this chapter.
    func pixelSize(_ index: Int) -> CGSize? { sizes[index] }

    func retry(_ index: Int, source: InstalledSource, sources: SourceManager) {
        guard states.indices.contains(index) else { return }
        // Back in the queue: the chapter's workers pick it up, and stop with the chapter.
        states[index] = .waiting
        wakeWorkers()
    }

    func cancel() {
        task?.cancel()
        wakeWorkers()
        if let memoryWarning { NotificationCenter.default.removeObserver(memoryWarning) }
        memoryWarning = nil
    }

    private func wakeWorkers() {
        guard !idleWorkers.isEmpty else { return }
        let parked = idleWorkers
        idleWorkers = []
        for worker in parked { worker.resume() }
    }

    /// Parks a worker until `wakeWorkers()`; a cancelled task is woken so it can stop.
    private func waitForWork() async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { idleWorkers.append($0) }
        } onCancel: {
            Task { @MainActor [weak self] in self?.wakeWorkers() }
        }
    }

    /// Loads pages with a few concurrent downloads, always picking the waiting page nearest the reader's position
    /// (pages ahead first). Images are fetched by URLSession, so the engine thread stays free for other requests.
    private func fetchAll(source: InstalledSource, sources: SourceManager) async {
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<3 {
                group.addTask { await self.worker(source: source, sources: sources) }
            }
        }
    }

    /// Loads pages near the reader. With nothing near to load it waits rather than exiting: moving on brings new
    /// pages into the window, evicted pages are wanted again when the reader comes back, and retries re-queue.
    private func worker(source: InstalledSource, sources: SourceManager) async {
        while !Task.isCancelled {
            if let next = nextPending() {
                states[next] = .loading
                await fetch(next, source: source, sources: sources)
            } else {
                await waitForWork()
            }
        }
    }

    private func nextPending() -> Int? {
        ReaderWindow.next(waiting: states.indices.filter { states[$0] == .waiting }, around: priority)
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
            // The reader moved far away while this page loaded: don't hold it.
            guard ReaderWindow.keeps(index, around: priority) else {
                states[index] = .waiting
                return
            }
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

/// Which pages the reader loads and keeps in memory around its position. Pure, so it can be unit tested.
enum ReaderWindow {
    /// Pages ahead of / behind the reader that are loaded.
    static let loadAhead = 8
    static let loadBehind = 3
    /// Loaded pages are kept a little further out, so small scrolls back and forth don't reload them.
    static let keepAhead = 12
    static let keepBehind = 6

    static func keeps(_ index: Int, around anchor: Int) -> Bool {
        index >= anchor - keepBehind && index <= anchor + keepAhead
    }

    static func loads(_ index: Int, around anchor: Int) -> Bool {
        index >= anchor - loadBehind && index <= anchor + loadAhead
    }

    /// The waiting page to load next: inside the load window, nearest first, pages ahead preferred.
    static func next(waiting: [Int], around anchor: Int) -> Int? {
        waiting.filter { loads($0, around: anchor) }.min { lhs, rhs in
            let l = lhs >= anchor ? lhs - anchor : (anchor - lhs) * 4
            let r = rhs >= anchor ? rhs - anchor : (anchor - rhs) * 4
            return l == r ? lhs < rhs : l < r
        }
    }

    /// Loaded pages outside the keep window, in page order.
    static func evictable(loaded: [Int], around anchor: Int) -> [Int] {
        loaded.filter { !keeps($0, around: anchor) }.sorted()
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
    @Environment(HistoryStore.self) private var history
    @Environment(\.dismiss) private var dismiss
    @Environment(\.poyomiReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var model = ReaderModel()
    /// Incognito when the reader opened: nothing is recorded (history, position, finished chapters). Fixed for the
    /// whole visit, so switching it in Settings meanwhile can't leave half a chapter recorded.
    private let incognito = AppSettings.incognito
    @State private var index: Int
    @State private var mode: ReaderMode
    /// The reader's position in page units, in every mode. Paged mode derives its selection (a page, or a spread) from it.
    @State private var page: Int
    @State private var webtoonPosition: ReadingLocation?
    @State private var scrollSession = UUID()
    @State private var previous: ReaderModel?
    @State private var upcoming: ReaderModel?
    private var location: ReadingLocation { ReadingLocation(chapter: index, page: page) }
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
    @State private var autoScroll = ReaderAutoScroll()
    @State private var tapScrollTask: Task<Void, Never>?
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
                .id(scrollSession)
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
            stopAutoScroll()
            tapScrollTask?.cancel()
            clearAdjacent()
            model.cancel()
            UIApplication.shared.isIdleTimerDisabled = false
            // Page positions are noted aside while reading; the library shows them from here on.
            library.flushPositions()
            purgeFinishedDownloads(keeping: nil)
            // A reading session is what fills the image cache.
            SourceImageCache.scheduleTrim()
        }
        .onChange(of: location) { _, value in pageChanged(value.page) }
        .onChange(of: model.phase) { _, phase in
            if phase == .ready {
                page = min(page, max(0, pageCount - 1))
                pageChanged(page)
            }
        }
        .onChange(of: upcoming?.phase) { _, phase in
            // A slow source can finish loading after the reader reached the end card.
            if phase == .ready, page == pageCount, pageCount > 0 {
                let target = ReadingLocation(chapter: index + 1, page: 0)
                if mode == .webtoon { webtoonPosition = target }
                visit(target)
            }
        }
        .onChange(of: settings.continuous) { _, enabled in
            if enabled { preloadNext() } else { clearAdjacent() }
        }
        .onChange(of: chromeVisible) { _, visible in
            // Showing the controls (a tap, or the settings sheet) pauses auto-scroll.
            if visible { stopAutoScroll() }
        }
        .onChange(of: settings.autoScrollSpeed) { _, speed in autoScroll.speed = speed }
        .onChange(of: scenePhase) { _, phase in if phase != .active { stopAutoScroll() } }
        .onChange(of: showSettings) { _, showing in if showing { stopAutoScroll() } }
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
                        ForEach(slots(paged: false)) { slot in
                            if let buffer = slot.buffer {
                                ReaderPage(model: buffer, index: slot.id.page, width: geo.size.width, height: geo.size.height,
                                           zoomable: false, fit: settings.fit, cropBorders: settings.cropBorders,
                                           upscale: settings.upscale,
                                           onRetry: { buffer.retry(slot.id.page, source: source, sources: sources) })
                                    .id(slot.id)
                            } else {
                                chapterEnd.frame(minHeight: geo.size.height * 0.6).id(slot.id)
                            }
                        }
                    }
                    .scrollTargetLayout()
                    .background {
                        ReaderAutoScrollProbe(driver: autoScroll)
                            .frame(width: 1, height: 1)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    .background {
                        // Tracks the scroll offset for tap zones without re-rendering on every frame.
                        GeometryReader { content in
                            Color.clear.onChange(of: content.frame(in: WebtoonScrollTracker.space).minY, initial: true) { _, minY in
                                scrollTracker.offset = -minY
                            }
                        }
                    }
                    .overlay(alignment: .top) {
                        // iOS 17's ScrollView can only scroll to a view, not to an offset: for tap zones,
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
                .onAppear {
                    if pendingStart > 0 {
                        let target = ReadingLocation(chapter: index, page: min(pendingStart, max(0, pageCount - 1)))
                        DispatchQueue.main.async { proxy.scrollTo(target, anchor: .top) }
                    }
                    pendingStart = 0
                }
                .onChange(of: webtoonPosition) { _, newValue in
                    if let newValue { visit(newValue) }
                }
            }
        }
        .ignoresSafeArea()
    }

    /// Each paged slot is anchored to its first page, including when spreads are active.
    /// A paging scroll view rather than a page-style TabView: an animated selection change on a TabView that
    /// gets interrupted (a quick second tap or swipe) could leave it resting halfway between two pages.
    private var paged: some View {
        GeometryReader { geo in
            let items = slots(paged: true)
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 0) {
                        ForEach(items) { slot in
                            pagedSlot(slot, size: geo.size)
                                .frame(width: geo.size.width, height: geo.size.height)
                                .pageTurn(turnStyle)
                                .environment(\.layoutDirection, .leftToRight)
                                .id(slot.id)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.paging)
                .scrollPosition(id: Binding(get: { Optional(pagedLocation) },
                                            set: { value in if let value, value != pagedLocation { visit(value) } }))
                .scrollIndicators(.hidden)
                .onAppear { proxy.scrollTo(pagedLocation) }
            }
            .environment(\.layoutDirection, mode == .rightToLeft ? .rightToLeft : .leftToRight)
            // Slots switch between page and spread indices when spreads turn on or off (often mid-rotation); a fresh
            // scroll view starts from `page` instead of reporting its old index, which would mean something else now.
            .id(spreadsActive)
        }
        .ignoresSafeArea()
    }

    private struct Slot: Identifiable {
        let id: ReadingLocation
        let buffer: ReaderModel?
        let pair: [Int]?
    }

    /// Adjacent pages share one scroll view. Each chapter still owns its load window and spread layout.
    private func slots(paged: Bool) -> [Slot] {
        var result: [Slot] = []
        func append(_ buffer: ReaderModel, at position: Int) {
            if paged, let layout = layout(for: buffer) {
                for pair in layout.spreads {
                    let id = ReadingLocation(chapter: position, page: pair[0])
                    result.append(Slot(id: id, buffer: buffer, pair: pair))
                }
            } else {
                for i in buffer.pages.indices {
                    result.append(Slot(id: ReadingLocation(chapter: position, page: i), buffer: buffer, pair: nil))
                }
            }
        }
        if let previous { append(previous, at: index - 1) }
        append(model, at: index)
        if let upcoming, upcoming.phase == .ready {
            append(upcoming, at: index + 1)
        } else {
            result.append(Slot(id: ReadingLocation(chapter: index, page: pageCount), buffer: nil, pair: nil))
        }
        return result
    }

    private var pagedLocation: ReadingLocation {
        let first = spreadLayout.map { $0.firstPage(of: $0.spreadIndex(containing: page)) } ?? page
        return ReadingLocation(chapter: index, page: first)
    }

    @ViewBuilder
    private func pagedSlot(_ slot: Slot, size: CGSize) -> some View {
        if let buffer = slot.buffer {
            if let pair = slot.pair, pair.count == 2 {
                spreadPage(pair, size: size, model: buffer)
            } else {
                singlePage(slot.id.page, size: size, model: buffer)
            }
        } else {
            chapterEnd
        }
    }

    /// The page-turn animation; Calm motion keeps the plain slide.
    private var turnStyle: PageTurnStyle? { reduceMotion ? nil : settings.pageTurn }

    private func singlePage(_ i: Int, size: CGSize, model: ReaderModel) -> some View {
        ReaderPage(model: model, index: i, width: size.width, height: size.height, zoomable: true,
                   fit: settings.fit, cropBorders: settings.cropBorders, upscale: settings.upscale,
                   onRetry: { model.retry(i, source: source, sources: sources) },
                   onTap: { fraction in pagedTap(fraction) })
    }

    @ViewBuilder
    private func spreadPage(_ spread: [Int], size: CGSize, model: ReaderModel) -> some View {
        if spread.count == 2 {
            ReaderSpread(model: model, pages: spread, rightToLeft: mode == .rightToLeft, width: size.width, height: size.height,
                         cropBorders: settings.cropBorders, upscale: settings.upscale,
                         onRetry: { model.retry($0, source: source, sources: sources) },
                         onTap: { fraction in pagedTap(fraction) })
        } else {
            singlePage(spread.first ?? 0, size: size, model: model)
        }
    }

    // MARK: Spreads

    /// Spreads show in the paged modes when the setting and the reader's shape call for them.
    private var spreadsActive: Bool { mode != .webtoon && settings.spreads.isActive(wideViewport: viewportIsWide) }

    /// How pages pair up, or nil when paged mode shows one page at a time. Recomputed as wide pages turn up;
    /// everything is kept in page units, so the current page survives re-pairing and rotation.
    private var spreadLayout: SpreadLayout? { layout(for: model) }

    private func layout(for model: ReaderModel) -> SpreadLayout? {
        guard spreadsActive else { return nil }
        let pages = model.pages
        // Text pages scroll, so they stay alone like wide ones.
        return SpreadLayout(pageCount: pages.count, isWide: { model.isWide($0) || pages[$0].text != nil })
    }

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
                    if incognito {
                        Image(systemName: "eyeglasses")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(Theme.paper)
                            .frame(width: 44, height: 44)
                            .glassBackground(Circle())
                            .accessibilityLabel("Incognito: this visit isn't recorded")
                    }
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
                        if let bookID, let book = library.book(bookID), let series = book.series, series.chapterTotals.total > 0 {
                            Text("\(series.chapterTotals.read)/\(series.chapterTotals.total) chapters")
                                .font(Theme.ui(12, .medium))
                                .foregroundStyle(Theme.secondaryText)
                        }
                        if mode == .webtoon {
                            // Pausing is a tap anywhere on the page, which also brings this bar back.
                            Button {
                                Haptics.tap()
                                startAutoScroll()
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
                    if mode == .webtoon {
                        autoScrollSpeedControl(compact: true)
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
        if mode == .webtoon { webtoonPosition = ReadingLocation(chapter: index, page: target) }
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
        let items = slots(paged: true)
        guard let current = items.firstIndex(where: { $0.id == pagedLocation }),
              items.indices.contains(current + delta) else { return }
        withAnimation(.easeInOut(duration: 0.25)) { visit(items[current + delta].id) }
    }

    /// A tap on the vertical reader; `fraction` is measured from the top of the screen.
    private func webtoonTap(_ fraction: CGFloat, viewport: CGFloat, proxy: ScrollViewProxy) {
        if autoScrolling {
            // Any tap pauses auto-scroll and brings the controls back.
            stopAutoScroll()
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
        tapScrollTask?.cancel()
        scrollMarkerY = max(0, offset)
        tapScrollTask = Task { @MainActor in
            // Let SwiftUI lay the marker out at its new offset before scrolling to it.
            try? await Task.sleep(for: .milliseconds(20))
            guard !Task.isCancelled, !autoScrolling, mode == .webtoon else { return }
            withAnimation(animation) { proxy.scrollTo(WebtoonScrollTracker.marker, anchor: .top) }
        }
    }

    private func startAutoScroll() {
        tapScrollTask?.cancel()
        guard autoScroll.start(speed: settings.autoScrollSpeed, onFinish: { reachedEnd in
            autoScrolling = false
            if reachedEnd { chromeVisible = true }
        }) else { return }
        autoScrolling = true
        chromeVisible = false
    }

    private func stopAutoScroll() {
        autoScroll.stop()
        autoScrolling = false
    }

    private func autoScrollSpeedControl(compact: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: compact ? 2 : 10) {
            HStack {
                Text("Auto-scroll speed")
                    .font(Theme.ui(compact ? 12 : 15, .semibold))
                    .foregroundStyle(Theme.paper)
                Spacer()
                Text("\(Int(settings.autoScrollSpeed)) pt/s")
                    .font(Theme.ui(12, .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Theme.secondaryText)
            }
            Slider(value: globalBinding(\.autoScrollSpeed), in: ReaderSettings.autoScrollRange, step: 5)
                .tint(Theme.amber)
                .accessibilityLabel("Auto-scroll speed")
                .accessibilityValue("\(Int(settings.autoScrollSpeed)) points per second")
        }
    }

    // MARK: Settings

    private func setMode(_ newValue: ReaderMode) {
        stopAutoScroll()
        tapScrollTask?.cancel()
        withAnimation(.easeInOut) { mode = newValue }
        pendingStart = min(page, max(0, pageCount - 1))
        webtoonPosition = location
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
        if report.tooHot { return "Paused while your phone is hot. It picks up again once it cools down." }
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

                settingsSection("Chapters") {
                    settingToggle("Continuous reading", subtitle: "Load the next chapter as you approach the end",
                                  symbol: "infinity", isOn: globalBinding(\.continuous))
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
                    settingsSection("Page turn") {
                        ReaderOptionPicker(options: PageTurnStyle.allCases, selection: settings.pageTurn,
                                           title: { $0.title }, symbol: { $0.symbol }, onSelect: { setGlobal(\.pageTurn, $0) })
                        if reduceMotion {
                            Text("Motion is set to Calm, so pages slide.")
                                .font(Theme.ui(12))
                                .foregroundStyle(Theme.tertiaryText)
                        }
                    }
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
                        autoScrollSpeedControl()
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

    private func clearAdjacent() {
        previous?.cancel()
        upcoming?.cancel()
        previous = nil
        upcoming = nil
    }

    private func preloadNext() {
        guard upcoming == nil,
              let next = location.nextToLoad(in: chapters, pageCount: pageCount, enabled: settings.continuous) else { return }
        let buffer = ReaderModel()
        let local = downloads.localChapter(sourceKey: source.key, mangaKey: manga.key, chapterKey: chapters[next].key)
        buffer.load(source: source, manga: manga, chapter: chapters[next], sources: sources, startPage: 0, local: local)
        upcoming = buffer
    }

    /// Only a visible scroll target changes history. Preloading alone never starts a session.
    private func visit(_ target: ReadingLocation) {
        guard model.phase == .ready, chapters.indices.contains(target.chapter) else { return }
        if target.chapter == index {
            guard target.page <= pageCount else { return }
            page = target.page
            return
        }
        guard settings.continuous, abs(target.chapter - index) == 1 else { return }
        let forward = target.chapter > index
        guard let buffer = forward ? upcoming : previous, buffer.phase == .ready,
              buffer.pages.indices.contains(target.page) else { return }
        if forward {
            // A fast flick may cross the final page without making it a scroll target.
            if !recorded.contains(chapters[index].key) { pageChanged(pageCount - 1) }
            previous?.cancel()
            previous = model
            upcoming = nil
        } else {
            upcoming?.cancel()
            upcoming = model
            previous = nil
        }
        model = buffer
        index = target.chapter
        page = target.page
        chapterOpened = Date()
        SourceImageCache.scheduleTrim()
        // The last chapter is still scrollable. Keep its files until it leaves the window.
        let retained = [index - 1, index, index + 1].filter { chapters.indices.contains($0) }.map { chapters[$0].key }
        purgeFinishedDownloads(keeping: nil, alsoKeeping: Set(retained))
    }

    private func openChapter(_ newIndex: Int, startPage: Int) {
        guard chapters.indices.contains(newIndex) else { return }
        clearAdjacent()
        model.cancel()
        model = ReaderModel()
        scrollSession = UUID()
        purgeFinishedDownloads(keeping: chapters[newIndex].key)
        // Long sessions fill the image cache; keep it near its limit between chapters, not only when the reader closes.
        if newIndex != index { SourceImageCache.scheduleTrim() }
        index = newIndex
        page = startPage
        webtoonPosition = nil
        pendingStart = startPage
        chapterOpened = Date()
        stopAutoScroll()
        tapScrollTask?.cancel()
        scrollMarkerY = 0
        UIApplication.shared.isIdleTimerDisabled = settings.keepScreenOn
        let local = downloads.localChapter(sourceKey: source.key, mangaKey: manga.key, chapterKey: chapters[newIndex].key)
        model.load(source: source, manga: manga, chapter: chapters[newIndex], sources: sources, startPage: startPage, local: local)
        guard !incognito else { return }
        history.record(sourceKey: source.key, manga: manga, chapter: chapters[newIndex], page: startPage, pageCount: nil)
        if let bookID { library.updatePosition(bookID, chapter: chapters[newIndex], page: startPage) }
    }

    private func pageChanged(_ newValue: Int) {
        guard let chapter, pageCount > 0 else { return }
        model.focus(newValue)
        preloadNext()
        if chromeVisible && newValue > 0 && newValue < pageCount { chromeVisible = false }
        // A spread has both its pages on screen, so progress counts the later one.
        let shown = spreadLayout.map { $0.lastPage(of: $0.spreadIndex(containing: newValue)) } ?? newValue
        if !incognito {
            history.record(sourceKey: source.key, manga: manga, chapter: chapter, page: min(shown, pageCount - 1), pageCount: pageCount)
            if let bookID { library.updatePosition(bookID, chapter: chapter, page: min(shown, pageCount - 1)) }
        }
        if shown >= pageCount - 1 && !recorded.contains(chapter.key) {
            recorded.insert(chapter.key)
            if !incognito && model.isLocal && ReaderSettings.load().deleteAfterReading { finishedDownloads.insert(chapter.key) }
            if let bookID, !incognito {
                library.recordChapter(bookID, chapter: chapter, pages: pageCount, duration: Date().timeIntervalSince(chapterOpened))
            }
        }
    }

    /// Deletes finished downloads, except the chapter about to be shown (its files may still be loading).
    private func purgeFinishedDownloads(keeping key: String?, alsoKeeping: Set<String> = []) {
        let targets = finishedDownloads.filter { $0 != key && !alsoKeeping.contains($0) }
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

// MARK: - Page turns

extension View {
    /// Animates a paged-reader page as it moves across the screen; nil leaves the plain slide.
    @ViewBuilder
    func pageTurn(_ style: PageTurnStyle?) -> some View {
        if let style {
            modifier(PageTurnModifier(style: style))
        } else {
            self
        }
    }
}

/// Driven by where the page sits: -1 is one screen to the left, 0 centred, 1 one screen to the right.
/// Curl folds the page around the edge it shares with its neighbour, Slide tilts it a little as it goes,
/// Fade pins pages in place and dissolves one into the next.
private struct PageTurnModifier: ViewModifier {
    let style: PageTurnStyle

    func body(content: Content) -> some View {
        let style = self.style
        return content.visualEffect { effect, proxy in
            let width = max(1, proxy.size.width)
            let progress = max(-1, min(1, proxy.frame(in: .global).minX / width))
            let amount = abs(progress)
            let curl = style == .curl
            let fade = style == .fade
            let slide = style == .slide
            return effect
                .rotation3DEffect(.degrees(curl ? Double(progress) * -72 : 0), axis: (x: 0, y: 1, z: 0),
                                  anchor: UnitPoint(x: progress < 0 ? 1 : 0, y: 0.5), perspective: 0.55)
                .rotationEffect(.degrees(slide ? Double(progress) * 4 : 0))
                .offset(x: fade ? -progress * width : 0, y: 0)
                .scaleEffect(fade ? 1 - amount * 0.06 : (slide ? 1 - amount * 0.04 : 1 - amount * 0.12))
                .opacity(fade ? Double(1 - amount) : (curl ? Double(1 - amount * 0.4) : 1))
                .blur(radius: fade ? amount * 8 : 0)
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
            } else if let image = image ?? model.decodedImage(decodeKey) {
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
                .frame(width: width, height: placeholderHeight)
            }
        }
        .overlay(alignment: .topTrailing) {
            if sharpening { SharpeningBadge() }
        }
        .task(id: DecodeRequest(state: state, style: style)) { await decode(state) }
        // Out of sight, the model's copy stands in (while the page is near the reader) instead of view state that a
        // lazy stack would keep for the rest of the chapter.
        .onDisappear {
            image = nil
            decoded = nil
        }
    }

    private var maxDecodeWidth: CGFloat { width * displayScale * (zoomable ? 2 : 1) }

    /// Identifies this page's decoded image in the model's cache.
    private var decodeKey: String { "\(index)|\(Int(maxDecodeWidth))|\(cropBorders)" }

    /// A page that loaded before (and was let go to save memory) keeps its height, so the vertical reader
    /// doesn't jump when scrolling back over it.
    private var placeholderHeight: CGFloat {
        if !zoomable, let size = model.pixelSize(index) { return verticalSize(for: size).height }
        return width * 1.4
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
        // Let go of the decoded page once the model has dropped it for being far from the reader.
        if state == .waiting, image != nil {
            image = nil
            decoded = nil
        }
        let style = style
        guard state == .loaded, image == nil || decoded != style, let data = model.data[index] else { return }
        let key = decodeKey
        // A plain copy still shows while sharpening runs; a sharpened one is only used while sharpening is on.
        let cached = model.decodedImage(key).flatMap { style.upscale || !model.isSharpened(key) ? $0 : nil }
        let plain: UIImage?
        if let cached {
            decoded = style
            image = cached
            guard style.upscale, !model.isSharpened(key) else { return }
            plain = cached
        } else {
            let maxWidth = maxDecodeWidth
            let crop = style.crop
            let fresh = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                guard let image = SourceImageCache.downsample(data, maxWidth: maxWidth) else { return nil }
                return crop ? PageCrop.cropped(image) : image
            }.value
            guard !Task.isCancelled else { return }
            decoded = style
            if let fresh { model.storeDecoded(fresh, key: key, pages: [index]) }
            withAnimation(.easeOut(duration: 0.25)) { image = fresh }
            plain = fresh
        }
        // The plain page shows straight away; the sharp one fades in over it when the model is done. It's made for
        // the screen's own pixels: zooming in past that is left to plain scaling, which keeps memory down.
        guard style.upscale, let plain else { return }
        withAnimation(.easeOut(duration: 0.2)) { sharpening = true }
        let outcome = await PageUpscaler.shared.sharpen(plain, toWidth: width * displayScale)
        withAnimation(.easeOut(duration: 0.3)) { sharpening = false }
        model.record(outcome)
        guard case .sharpened(let sharp) = outcome, !Task.isCancelled, decoded == style else { return }
        model.storeDecoded(sharp, key: key, pages: [index], sharp: true)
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
            if let image = image ?? model.decodedImage(decodeKey) {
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
        // As for single pages: the model's copy stands in while out of sight.
        .onDisappear {
            image = nil
            drawn = nil
        }
    }

    /// Identifies this spread's drawn image in the model's cache.
    private var decodeKey: String {
        "spread|\(pages.map(String.init).joined(separator: ","))|\(Int(width * displayScale))|\(cropBorders)|\(rightToLeft)"
    }

    private func failedMessages(_ states: [ReaderModel.PageState]) -> [String] {
        states.compactMap { state -> String? in
            if case .failed(let message) = state { return message }
            return nil
        }
    }

    private func decode(_ states: [ReaderModel.PageState]) async {
        // Let go of the drawn spread once the model has dropped one of its pages for being far from the reader.
        if states.contains(.waiting), image != nil {
            image = nil
            drawn = nil
        }
        let style = style
        guard states.allSatisfy({ $0 == .loaded }), image == nil || drawn != style else { return }
        let key = decodeKey
        if let cached = model.decodedImage(key), style.upscale || !model.isSharpened(key) {
            drawn = style
            image = cached
            // A plain spread is redrawn below so its halves can be sharpened.
            if !style.upscale || model.isSharpened(key) { return }
        }
        let ordered = style.rightToLeft ? Array(pages.reversed()) : pages
        let datas = ordered.compactMap { model.data[$0] }
        guard datas.count == ordered.count else { return }
        // Each page gets at most half the width; decoding at the full width leaves room to zoom in.
        let maxWidth = width * displayScale
        let crop = style.crop
        let halves = await Task.detached(priority: .userInitiated) { () -> [UIImage]? in
            var halves: [UIImage] = []
            for data in datas {
                guard let image = SourceImageCache.downsample(data, maxWidth: maxWidth) else { return nil }
                halves.append(crop ? PageCrop.cropped(image) : image)
            }
            return halves
        }.value
        guard !Task.isCancelled else { return }
        if image == nil || drawn != style {
            let composed = await Task.detached(priority: .userInitiated) { halves.flatMap(SpreadLayout.compose) }.value
            guard !Task.isCancelled else { return }
            drawn = style
            if let composed { model.storeDecoded(composed, key: key, pages: pages) }
            withAnimation(.easeOut(duration: 0.25)) { image = composed }
        }
        // Each page fills about half the screen, so that's what it's sharpened for.
        guard style.upscale, let halves else { return }
        withAnimation(.easeOut(duration: 0.2)) { sharpening = true }
        defer { withAnimation(.easeOut(duration: 0.3)) { sharpening = false } }
        var sharp: [UIImage] = []
        for half in halves {
            guard !Task.isCancelled else { return }
            let outcome = await PageUpscaler.shared.sharpen(half, toWidth: maxWidth / 2)
            model.record(outcome)
            if case .sharpened(let image) = outcome { sharp.append(image) } else { sharp.append(half) }
        }
        guard !Task.isCancelled, drawn == style, zip(sharp, halves).contains(where: { $0 !== $1 }) else { return }
        guard let recomposed = await Task.detached(priority: .userInitiated, operation: { SpreadLayout.compose(sharp) }).value,
              !Task.isCancelled, drawn == style else { return }
        model.storeDecoded(recomposed, key: key, pages: pages, sharp: true)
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
