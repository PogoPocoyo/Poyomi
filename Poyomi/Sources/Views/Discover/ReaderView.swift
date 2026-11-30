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

    func load(source: InstalledSource, manga: SourceManga, chapter: SourceChapter, sources: SourceManager, startPage: Int,
              local: LocalChapter? = nil) {
        task?.cancel()
        phase = .loading
        pages = []
        states = []
        data = [:]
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
    @State private var page: Int
    @State private var pagedSelection: Int
    @State private var webtoonPosition: Int?
    @State private var chromeVisible = true
    @State private var chapterOpened = Date()
    @State private var recorded: Set<String> = []
    @State private var pendingStart: Int
    @State private var websiteURL: URL?
    /// Downloaded chapters finished with "delete after reading" on; removed once the reader leaves them.
    @State private var finishedDownloads: Set<String> = []

    init(source: InstalledSource, manga: SourceManga, chapters: [SourceChapter], startIndex: Int, startPage: Int, bookID: UUID?, mode: ReaderMode) {
        self.source = source
        self.manga = manga
        self.chapters = chapters
        self.bookID = bookID
        _index = State(initialValue: min(max(0, startIndex), max(0, chapters.count - 1)))
        _mode = State(initialValue: mode)
        _page = State(initialValue: startPage)
        _pagedSelection = State(initialValue: startPage)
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

            chrome
        }
        .statusBarHidden(!chromeVisible)
        .persistentSystemOverlays(chromeVisible ? .automatic : .hidden)
        .animation(.easeInOut(duration: 0.25), value: model.phase)
        .onAppear { openChapter(index, startPage: page) }
        .onDisappear {
            model.cancel()
            UIApplication.shared.isIdleTimerDisabled = false
            purgeFinishedDownloads(keeping: nil)
        }
        .onChange(of: page) { _, newValue in pageChanged(newValue) }
        .sheet(item: Binding(get: { websiteURL.map(IdentifiedURL.init) }, set: { websiteURL = $0?.url })) { item in
            SourceWebsiteView(url: item.url)
        }
    }

    // MARK: Modes

    private var webtoon: some View {
        GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(0..<pageCount, id: \.self) { i in
                            ReaderPage(model: model, index: i, width: geo.size.width, zoomable: false,
                                       onRetry: { model.retry(i, source: source, sources: sources) })
                                .id(i)
                        }
                        chapterEnd
                            .frame(minHeight: geo.size.height * 0.6)
                            .id(pageCount)
                    }
                    .scrollTargetLayout()
                }
                .scrollPosition(id: $webtoonPosition, anchor: .top)
                .scrollIndicators(.hidden)
                .onTapGesture { toggleChrome() }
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

    private var paged: some View {
        GeometryReader { geo in
            TabView(selection: $pagedSelection) {
                ForEach(0..<pageCount, id: \.self) { i in
                    ReaderPage(model: model, index: i, width: geo.size.width, zoomable: true,
                               onRetry: { model.retry(i, source: source, sources: sources) },
                               onTap: { toggleChrome() })
                        .frame(width: geo.size.width, height: geo.size.height)
                        .environment(\.layoutDirection, .leftToRight)
                        .tag(i)
                }
                chapterEnd
                    .environment(\.layoutDirection, .leftToRight)
                    .tag(pageCount)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .environment(\.layoutDirection, mode == .rightToLeft ? .rightToLeft : .leftToRight)
            .onChange(of: pagedSelection) { _, newValue in page = newValue }
        }
        .ignoresSafeArea()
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
                    Menu {
                        Picker("Reading mode", selection: Binding(get: { mode }, set: { newValue in
                            withAnimation(.easeInOut) { mode = newValue }
                            pagedSelection = min(page, pageCount)
                            pendingStart = min(page, max(0, pageCount - 1))
                            if let bookID { library.setReadingMode(newValue, for: bookID) }
                        })) {
                            ForEach(ReaderMode.allCases) { item in Label(item.title, systemImage: item.symbol).tag(item) }
                        }
                    } label: {
                        Image(systemName: mode.symbol)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Theme.paper)
                            .frame(width: 42, height: 42)
                            .glassBackground(Circle())
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            Spacer()
            if chromeVisible && pageCount > 0 {
                VStack(spacing: 10) {
                    HStack {
                        Text("\(min(page + 1, pageCount)) / \(pageCount)")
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
                Text("\(min(page + 1, pageCount)) / \(pageCount)")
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
        if mode == .webtoon {
            webtoonPosition = target
        } else {
            pagedSelection = target
        }
        page = target
    }

    private func openChapter(_ newIndex: Int, startPage: Int) {
        guard chapters.indices.contains(newIndex) else { return }
        purgeFinishedDownloads(keeping: chapters[newIndex].key)
        index = newIndex
        page = startPage
        pagedSelection = startPage
        webtoonPosition = nil
        pendingStart = startPage
        chapterOpened = Date()
        UIApplication.shared.isIdleTimerDisabled = true
        let local = downloads.localChapter(sourceKey: source.key, mangaKey: manga.key, chapterKey: chapters[newIndex].key)
        model.load(source: source, manga: manga, chapter: chapters[newIndex], sources: sources, startPage: startPage, local: local)
        if let bookID { library.updatePosition(bookID, chapter: chapters[newIndex], page: startPage) }
    }

    private func pageChanged(_ newValue: Int) {
        model.focus(newValue)
        guard let chapter, pageCount > 0 else { return }
        if chromeVisible && newValue > 0 && newValue < pageCount { chromeVisible = false }
        if let bookID { library.updatePosition(bookID, chapter: chapter, page: min(newValue, pageCount - 1)) }
        if newValue >= pageCount - 1 && !recorded.contains(chapter.key) {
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

/// One page of a chapter: decodes at display width, with retry on failure.
private struct ReaderPage: View {
    let model: ReaderModel
    let index: Int
    let width: CGFloat
    let zoomable: Bool
    var onRetry: () -> Void
    var onTap: () -> Void = {}

    @State private var image: UIImage?
    @Environment(\.displayScale) private var displayScale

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
                    ZoomableImage(image: image, onTap: onTap)
                } else {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(image.size, contentMode: .fit)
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
        .task(id: state) { await decode(state) }
    }

    private func decode(_ state: ReaderModel.PageState) async {
        guard state == .loaded, image == nil, let data = model.data[index] else { return }
        let maxWidth = width * displayScale * (zoomable ? 2 : 1)
        let decoded = await Task.detached(priority: .userInitiated) { SourceImageCache.downsample(data, maxWidth: maxWidth) }.value
        withAnimation(.easeOut(duration: 0.25)) { image = decoded }
    }
}

/// Pinch- and double-tap-zoomable image for paged reading.
struct ZoomableImage: UIViewRepresentable {
    let image: UIImage
    var onTap: () -> Void

    func makeUIView(context: Context) -> ZoomScrollView {
        let view = ZoomScrollView()
        view.onTap = onTap
        return view
    }

    func updateUIView(_ view: ZoomScrollView, context: Context) {
        view.onTap = onTap
        view.display(image)
    }
}

final class ZoomScrollView: UIScrollView, UIScrollViewDelegate {
    private let imageView = UIImageView()
    var onTap: () -> Void = {}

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
        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap))
        singleTap.require(toFail: doubleTap)
        addGestureRecognizer(singleTap)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func display(_ image: UIImage) {
        guard imageView.image !== image else { return }
        imageView.image = image
        zoomScale = 1
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if zoomScale == 1 {
            imageView.frame = bounds
            contentSize = bounds.size
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    @objc private func handleSingleTap() { onTap() }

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
