import SwiftUI
import UIKit

enum LibraryFilter: Hashable {
    case all
    case status(ReadingStatus)
    /// Series with chapters not read yet.
    case unread
    /// Series with downloaded chapters.
    case downloaded
    case favorites
    case shelf(UUID)
}

enum LibrarySort: String, CaseIterable, Identifiable {
    case recent, title, author, rating, progress, unread, lastRead, latestChapter
    var id: String { rawValue }

    var title: String {
        switch self {
        case .recent: "Recently Active"
        case .title: "Title"
        case .author: "Author"
        case .rating: "Rating"
        case .progress: "Progress"
        case .unread: "Unread Chapters"
        case .lastRead: "Last Read"
        case .latestChapter: "Latest Chapter"
        }
    }

    var symbol: String {
        switch self {
        case .recent: "clock"
        case .title: "textformat"
        case .author: "person"
        case .rating: "star"
        case .progress: "chart.line.uptrend.xyaxis"
        case .unread: "bell.badge"
        case .lastRead: "book.pages"
        case .latestChapter: "sparkles"
        }
    }
}

struct LibraryView: View {
    /// Opens the source search sheet from the empty state.
    var onSearch: () -> Void

    @Environment(LibraryStore.self) private var library
    @Environment(DownloadStore.self) private var downloads
    @Environment(SourceManager.self) private var sources
    @Environment(\.zoomNamespace) private var zoom
    @State private var filter: LibraryFilter = .all
    @AppStorage(AppSettings.librarySortKey) private var sort: LibrarySort = .recent
    @AppStorage(AppSettings.libraryGridKey) private var gridLayout = true
    @State private var query = ""
    @State private var searching = false
    @FocusState private var searchFocused: Bool
    @State private var showNewShelf = false
    @State private var newShelfName = ""
    @State private var shelfToDelete: Shelf?
    @State private var bookToDelete: Book?
    @State private var confettiTrigger = 0
    @State private var dealGeneration = 0
    @State private var flowFocus: UUID?
    /// Multi-select: tiles toggle selection instead of opening, and a bar of bulk actions shows.
    @State private var selecting = false
    @State private var selection: Set<UUID> = []
    @State private var confirmBulkRemove = false
    @Namespace private var lens

    private var columns: Int { max(3, Int((UIScreen.main.bounds.width - 40) / 118)) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                    .padding(.horizontal, 20)
                if searching {
                    searchField
                        .padding(.horizontal, 20)
                        .transition(.asymmetric(insertion: .opacity.combined(with: .move(edge: .top)).combined(with: .scale(scale: 0.95, anchor: .top)),
                                                removal: .opacity.combined(with: .scale(scale: 0.95, anchor: .top))))
                }
                if library.books.isEmpty {
                    emptyLibrary
                        .padding(.horizontal, 20)
                } else {
                    if filter == .all && query.isEmpty && !continueBooks.isEmpty {
                        continueFlow
                            .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.9)),
                                                    removal: .opacity.combined(with: .scale(scale: 0.9)).combined(with: .offset(y: -30))))
                    }
                    filterLens
                    Group {
                        if filtered.isEmpty {
                            noResults
                        } else if gridLayout {
                            grid
                        } else {
                            list
                        }
                    }
                    .padding(.horizontal, 20)
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 130)
            .animation(.spring(response: 0.55, dampingFraction: 0.82), value: filter)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .overlay(alignment: .top) { ConfettiBurst(trigger: confettiTrigger).padding(.top, 300) }
        .overlay(alignment: .bottom) {
            if selecting {
                selectionBar
                    .padding(.horizontal, 16)
                    // Sits above the floating tab bar.
                    .padding(.bottom, 96)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(Theme.spring, value: selecting)
        .confirmationDialog("Remove \(selection.count) series?", isPresented: $confirmBulkRemove, titleVisibility: .visible) {
            Button("Remove and Delete Downloads", role: .destructive) { removeSelected(deletingDownloads: true) }
            Button("Remove, Keep Downloads", role: .destructive) { removeSelected(deletingDownloads: false) }
        } message: {
            Text("Their reading history is deleted too.")
        }
        .task {
            // Demo/CI: cycle through filters so the re-deal animation can be recorded.
            guard LaunchOptions.arguments.contains("-PoyomiCycleFilters") else { return }
            let cycle: [LibraryFilter] = [.status(.reading), .status(.finished), .status(.wantToRead), .all]
            for next in cycle + cycle {
                try? await Task.sleep(nanoseconds: 1_600_000_000)
                withAnimation(.spring(response: 0.48, dampingFraction: 0.74)) { filter = next }
            }
        }
        .onChange(of: filter) { _, _ in dealGeneration += 1 }
        .onChange(of: sort) { _, _ in dealGeneration += 1 }
        .onChange(of: gridLayout) { _, _ in dealGeneration += 1 }
        .alert("New Shelf", isPresented: $showNewShelf) {
            TextField("Name", text: $newShelfName)
            Button("Cancel", role: .cancel) { newShelfName = "" }
            Button("Create") {
                let name = newShelfName.trimmingCharacters(in: .whitespaces)
                if !name.isEmpty {
                    let shelf = library.addShelf(named: name)
                    withAnimation(Theme.spring) { filter = .shelf(shelf.id) }
                }
                newShelfName = ""
            }
        } message: {
            Text("Shelves group series any way you like — moods, genres, what to read next.")
        }
        .confirmationDialog("Delete shelf?", isPresented: Binding(get: { shelfToDelete != nil }, set: { if !$0 { shelfToDelete = nil } }),
                            titleVisibility: .visible, presenting: shelfToDelete) { shelf in
            Button("Delete “\(shelf.name)”", role: .destructive) {
                withAnimation(Theme.spring) {
                    if filter == .shelf(shelf.id) { filter = .all }
                    library.deleteShelf(shelf.id)
                }
            }
        } message: { _ in
            Text("Series on this shelf stay in your library.")
        }
        .confirmationDialog("Remove series?", isPresented: Binding(get: { bookToDelete != nil }, set: { if !$0 { bookToDelete = nil } }),
                            titleVisibility: .visible, presenting: bookToDelete) { book in
            if downloads.usage(for: book).chapters > 0 {
                Button("Remove and Delete Downloads", role: .destructive) { removeBook(book, deletingDownloads: true) }
                Button("Remove, Keep Downloads", role: .destructive) { removeBook(book, deletingDownloads: false) }
            } else {
                Button("Remove “\(book.title)”", role: .destructive) { removeBook(book, deletingDownloads: false) }
            }
        } message: { book in
            Text(downloads.removalMessage(for: book, base: "Its notes and reading history will be deleted too."))
        }
    }

    private func removeBook(_ book: Book, deletingDownloads: Bool) {
        if deletingDownloads { downloads.deleteDownloads(for: book) }
        withAnimation(Theme.spring) { library.delete(book.id) }
    }

    // MARK: Data

    private var continueBooks: [Book] { Array(library.reading.prefix(10)) }

    /// Series with at least one downloaded chapter.
    private var downloadedIDs: Set<UUID> {
        Set(library.books.filter { downloads.usage(for: $0).chapters > 0 }.map(\.id))
    }

    private var filtered: [Book] {
        LibraryQuery.apply(library.books, filter: filter, query: query, sort: sort,
                           downloaded: filter == .downloaded ? downloadedIDs : [], updates: library.updates)
    }

    private var greeting: String {
        switch Calendar.current.component(.hour, from: Date()) {
        case 5..<12: return "Good morning"
        case 12..<17: return "Good afternoon"
        case 17..<22: return "Good evening"
        default: return "Late-night reading"
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center) {
                Text(greeting)
                    .font(Theme.ui(13, .bold))
                    .textCase(.uppercase)
                    .tracking(1.6)
                    .foregroundStyle(Theme.amber)
                    // Up to four buttons share this row; shrink the greeting rather than wrap it.
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Spacer()
                // Not a plain magnifying glass: the tab bar's search looks in sources, this one filters your books.
                CircleIconButton(symbol: searching ? "xmark" : "text.magnifyingglass") {
                    withAnimation(Theme.spring) {
                        searching.toggle()
                        if !searching { query = "" }
                    }
                    searchFocused = searching
                }
                .contentTransition(.symbolEffect(.replace))
                .accessibilityLabel(searching ? "Close filter" : "Filter library")
                if library.books.contains(where: \.isSeries) || !library.updates.isEmpty {
                    updatesButton
                }
                settingsButton
                optionsMenu
            }
            // The title shrinks, drifts and blurs away as you scroll.
            Text("Library")
                .font(Theme.display(42, .bold))
                .foregroundStyle(Theme.paper)
                .visualEffect { content, proxy in
                    let y: CGFloat = proxy.frame(in: .scrollView).minY
                    let collapse: CGFloat = min(1, max(0, -y / 140))
                    let stretch: CGFloat = max(0, y - 70) / 500
                    let scale: CGFloat = 1 - collapse * 0.28 + stretch
                    let fade: Double = 1 - Double(collapse) * 0.9
                    return content
                        .scaleEffect(scale, anchor: .bottomLeading)
                        .offset(y: collapse * 26)
                        .opacity(fade)
                        .blur(radius: collapse * 7)
                }
            if !library.books.isEmpty {
                HStack(spacing: 6) {
                    Text("\(library.books.count) titles").contentTransition(.numericText())
                    Text("·")
                    Text("\(library.count(.reading)) in progress").contentTransition(.numericText())
                    Text("·")
                    Text("\(library.count(.finished)) read").contentTransition(.numericText())
                }
                .font(Theme.ui(14, .medium))
                .foregroundStyle(Theme.secondaryText)
                .animation(Theme.spring, value: library.books.count)
            }
        }
    }

    /// Opens the new-chapters feed; the dot means some entries haven't been looked at.
    private var updatesButton: some View {
        let unseen = library.unseenUpdateCount
        return NavigationLink(value: Route.updates) {
            Image(systemName: "bell")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.paper)
                .frame(width: 44, height: 44)
                .glassBackground(Circle())
                .overlay(alignment: .topTrailing) {
                    if unseen > 0 {
                        Circle()
                            .fill(Theme.amber)
                            .frame(width: 10, height: 10)
                            .shadow(color: Theme.amber.opacity(0.8), radius: 4)
                            .offset(x: -3, y: 3)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .contentShape(Circle())
                .animation(Theme.bouncy, value: unseen > 0)
        }
        .buttonStyle(PressableStyle(scale: 0.88))
        .accessibilityLabel(unseen > 0 ? "Updates, \(unseen) new" : "Updates")
    }

    private var settingsButton: some View {
        NavigationLink(value: Route.settings) {
            Image(systemName: "gearshape")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.paper)
                .frame(width: 44, height: 44)
                .glassBackground(Circle())
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle(scale: 0.88))
        .accessibilityLabel("Settings")
    }

    private var optionsMenu: some View {
        Menu {
            Section("Sort by") {
                Picker("Sort", selection: Binding(get: { sort }, set: { newValue in withAnimation(Theme.spring) { sort = newValue } })) {
                    ForEach(LibrarySort.allCases) { option in
                        Label(option.title, systemImage: option.symbol).tag(option)
                    }
                }
            }
            Section("Layout") {
                Button { withAnimation(Theme.spring) { gridLayout = true } } label: {
                    Label("Covers", systemImage: gridLayout ? "checkmark" : "square.grid.3x3")
                }
                Button { withAnimation(Theme.spring) { gridLayout = false } } label: {
                    Label("List", systemImage: gridLayout ? "list.bullet" : "checkmark")
                }
            }
            Section {
                Button { showNewShelf = true } label: { Label("New Shelf…", systemImage: "plus.rectangle.on.rectangle") }
                Button { startSelecting() } label: { Label("Select…", systemImage: "checkmark.circle") }
                    .disabled(library.books.isEmpty)
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.paper)
                .frame(width: 44, height: 44)
                .glassBackground(Circle())
                .contentShape(Circle())
        }
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.tertiaryText)
            TextField("Title, author, genre or source", text: $query)
                .font(Theme.ui(16))
                .focused($searchFocused)
                .submitLabel(.search)
                .autocorrectionDisabled()
            if !query.isEmpty {
                Button { withAnimation(.snappy) { query = "" } } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.tertiaryText)
                }
                .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 50)
        .glassBackground(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .animation(.snappy, value: query.isEmpty)
    }

    // MARK: Continue cover-flow

    private var focusedFlowBook: Book? {
        continueBooks.first { $0.id == flowFocus } ?? continueBooks.first
    }

    private var continueFlow: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Pick up where you left off").sectionTitle()
                .padding(.horizontal, 20)
            GeometryReader { geo in
                let cardWidth: CGFloat = 132
                let margin = max(0, (geo.size.width - cardWidth) / 2)
                ZStack {
                    if let focused = focusedFlowBook {
                        Ellipse()
                            .fill(focused.tint.opacity(0.5))
                            .frame(width: 300, height: 200)
                            .blur(radius: 60)
                            .offset(y: -10)
                            .animation(.easeInOut(duration: 0.7), value: focused.id)
                    }
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 4) {
                            ForEach(continueBooks) { book in
                                NavigationLink(value: Route.book(book.id)) {
                                    FlowCard(book: book, width: cardWidth, zoom: zoom)
                                }
                                .buttonStyle(PressableStyle(scale: 0.94))
                                .motionScrollTransition(axis: .horizontal) { content, phase in
                                    content
                                        .rotation3DEffect(.degrees(phase.value * -58), axis: (x: 0, y: 1, z: 0),
                                                          anchor: phase.value < 0 ? .trailing : .leading, perspective: 0.45)
                                        .scaleEffect(1 - abs(phase.value) * 0.22)
                                        .offset(x: phase.value * -26, y: abs(phase.value) * 12)
                                        .opacity(1 - abs(phase.value) * 0.35)
                                }
                                .id(book.id)
                            }
                        }
                        .scrollTargetLayout()
                    }
                    .contentMargins(.horizontal, margin, for: .scrollContent)
                    .scrollTargetBehavior(.viewAligned)
                    .scrollPosition(id: $flowFocus)
                    .scrollIndicators(.hidden)
                    .scrollClipDisabled()
                }
            }
            .frame(height: 262)
            .onChange(of: flowFocus) { _, _ in Haptics.select() }

            if let focused = focusedFlowBook {
                VStack(spacing: 6) {
                    Text(focused.title)
                        .font(Theme.display(19, .bold))
                        .foregroundStyle(Theme.paper)
                        .lineLimit(1)
                    HStack(spacing: 8) {
                        ProgressBar(value: focused.progress, tint: focused.tint, height: 4)
                            .frame(width: 90)
                        Text(flowCaption(focused))
                            .font(Theme.ui(12, .semibold))
                            .foregroundStyle(Theme.secondaryText)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 20)
                .id(focused.id)
                .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 8)), removal: .opacity))
                .animation(.spring(response: 0.4, dampingFraction: 0.85), value: focused.id)
            }
        }
    }

    private func flowCaption(_ book: Book) -> String {
        if let series = book.series {
            return series.lastChapterTitle ?? "\(series.readChapters.count)/\(series.chapterCount) chapters"
        }
        return "\(Int((book.progress * 100).rounded()))% · \(book.authors.first ?? "")"
    }

    // MARK: Filter lens

    private var filterLens: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 4) {
                    lensItem(.all, title: "All", symbol: "square.stack.fill", count: library.books.count, tint: Theme.paper)
                    ForEach([ReadingStatus.reading, .wantToRead, .finished, .abandoned]) { status in
                        let count = library.count(status)
                        if count > 0 || status != .abandoned {
                            lensItem(.status(status), title: status.title, symbol: status.symbol, count: count, tint: status.color)
                        }
                    }
                    let unread = library.books.filter { ($0.series?.unreadCount ?? 0) > 0 }.count
                    if unread > 0 {
                        lensItem(.unread, title: "New Chapters", symbol: "bell.badge.fill", count: unread, tint: Theme.ember)
                    }
                    let downloadedCount = downloadedIDs.count
                    if downloadedCount > 0 {
                        lensItem(.downloaded, title: "Downloaded", symbol: "arrow.down.circle.fill", count: downloadedCount, tint: Theme.sage)
                    }
                    if library.books.contains(where: \.isFavorite) {
                        lensItem(.favorites, title: "Favorites", symbol: "heart.fill",
                                 count: library.books.filter(\.isFavorite).count, tint: Theme.ember)
                    }
                    ForEach(library.shelves) { shelf in
                        lensItem(.shelf(shelf.id), title: shelf.name, symbol: shelf.symbol, count: library.books(on: shelf).count, tint: shelf.color)
                            .contextMenu {
                                Button(role: .destructive) { shelfToDelete = shelf } label: { Label("Delete Shelf", systemImage: "trash") }
                            }
                    }
                    Button { showNewShelf = true } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Theme.secondaryText)
                            .frame(width: 40, height: 40)
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel("New shelf")
                }
                .padding(5)
                .glassBackground(Capsule())
                .padding(.horizontal, 20)
                .padding(.vertical, 2)
            }
            .scrollIndicators(.hidden)
            .onChange(of: filter) { _, newValue in
                withAnimation(.spring(response: 0.5, dampingFraction: 0.85)) { proxy.scrollTo(newValue, anchor: .center) }
            }
        }
    }

    private func lensItem(_ value: LibraryFilter, title: String, symbol: String, count: Int, tint: Color) -> some View {
        let selected = filter == value
        return Button {
            guard !selected else { return }
            Haptics.select()
            withAnimation(.spring(response: 0.48, dampingFraction: 0.74)) { filter = value }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .bold))
                    .symbolEffect(.bounce.up.byLayer, value: selected)
                if selected {
                    Text(title)
                        .font(Theme.ui(14, .bold))
                        .lineLimit(1)
                        .fixedSize()
                        .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.5, anchor: .leading)),
                                                removal: .opacity.animation(.easeOut(duration: 0.08))))
                }
                Text("\(count)")
                    .font(Theme.ui(12, .bold))
                    .monospacedDigit()
                    .contentTransition(.numericText(value: Double(count)))
                    .opacity(selected ? 0.7 : 0.55)
            }
            .foregroundStyle(selected ? Theme.ink : tint.opacity(0.9))
            .padding(.horizontal, selected ? 16 : 12)
            .frame(height: 40)
            .background {
                if selected {
                    Capsule()
                        .fill(tint.gradient)
                        .shadow(color: tint.opacity(0.5), radius: 12, y: 4)
                        .matchedGeometryEffect(id: "lens", in: lens)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle(scale: 0.9))
        .id(value)
        .accessibilityLabel("\(title), \(count)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: Content

    private var grid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .top), count: columns), spacing: 26) {
            ForEach(Array(filtered.enumerated()), id: \.element.id) { index, book in
                Group {
                    if selecting {
                        Button { toggleSelection(book.id) } label: {
                            BookTile(book: book, zoom: zoom)
                                .overlay(alignment: .topTrailing) { selectionMark(book.id).padding(6) }
                        }
                    } else {
                        NavigationLink(value: Route.book(book.id)) {
                            BookTile(book: book, zoom: zoom)
                        }
                    }
                }
                .buttonStyle(LiftStyle())
                .contextMenu { contextActions(for: book) }
                .dealIn(index, columns: columns, generation: dealGeneration)
                .transition(.asymmetric(insertion: .identity, removal: .scale(scale: 0.5).combined(with: .opacity)))
                .motionScrollTransition(axis: .vertical) { content, phase in
                    content
                        .rotation3DEffect(.degrees(phase.value * 32), axis: (x: 1, y: 0, z: 0),
                                          anchor: phase.value > 0 ? .top : .bottom, perspective: 0.6)
                        .scaleEffect(1 - abs(phase.value) * 0.12)
                        .opacity(1 - abs(phase.value) * 0.5)
                }
            }
        }
        .animation(.spring(response: 0.5, dampingFraction: 0.8), value: filtered.map(\.id))
    }

    private var list: some View {
        LazyVStack(spacing: 12) {
            ForEach(Array(filtered.enumerated()), id: \.element.id) { index, book in
                Group {
                    if selecting {
                        Button { toggleSelection(book.id) } label: {
                            HStack(spacing: 10) {
                                selectionMark(book.id)
                                BookRow(book: book, zoom: zoom)
                            }
                        }
                    } else {
                        NavigationLink(value: Route.book(book.id)) {
                            BookRow(book: book, zoom: zoom)
                        }
                    }
                }
                .buttonStyle(PressableStyle(scale: 0.97))
                .contextMenu { contextActions(for: book) }
                .dealIn(index, columns: 1, generation: dealGeneration)
                .transition(.asymmetric(insertion: .identity, removal: .move(edge: .leading).combined(with: .opacity)))
                .motionScrollTransition(axis: .vertical) { content, phase in
                    content
                        .rotation3DEffect(.degrees(phase.value * 24), axis: (x: 1, y: 0, z: 0), perspective: 0.6)
                        .opacity(phase.isIdentity ? 1 : 0.5)
                        .scaleEffect(phase.isIdentity ? 1 : 0.95)
                }
            }
        }
        .animation(.spring(response: 0.5, dampingFraction: 0.82), value: filtered.map(\.id))
    }

    @ViewBuilder
    private func contextActions(for book: Book) -> some View {
        Section("Status") {
            ForEach(ReadingStatus.allCases) { status in
                Button {
                    let finished = library.setStatus(book.id, status)
                    if finished { Haptics.success(); confettiTrigger += 1 } else { Haptics.tap() }
                } label: {
                    Label(status.title, systemImage: book.status == status ? "checkmark" : status.symbol)
                }
            }
        }
        Button {
            library.update(book.id) { $0.isFavorite.toggle() }
        } label: {
            Label(book.isFavorite ? "Remove Favorite" : "Favorite", systemImage: book.isFavorite ? "heart.slash" : "heart")
        }
        if !library.shelves.isEmpty {
            Menu {
                ForEach(library.shelves) { shelf in
                    Button { library.toggle(shelf.id, for: book.id) } label: {
                        Label(shelf.name, systemImage: book.shelfIDs.contains(shelf.id) ? "checkmark" : shelf.symbol)
                    }
                }
            } label: { Label("Shelves", systemImage: "rectangle.stack") }
        }
        Button(role: .destructive) { bookToDelete = book } label: { Label("Remove", systemImage: "trash") }
    }

    // MARK: Multi-select

    private func startSelecting() {
        Haptics.tap()
        selection = []
        selecting = true
    }

    private func toggleSelection(_ id: UUID) {
        Haptics.select()
        if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
    }

    private func selectionMark(_ id: UUID) -> some View {
        let selected = selection.contains(id)
        return Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 22, weight: .semibold))
            .foregroundStyle(selected ? Theme.amber : Theme.paper.opacity(0.85))
            .background(Circle().fill(Theme.ink.opacity(selected ? 0.9 : 0.45)).padding(2))
            .accessibilityLabel(selected ? "Selected" : "Not selected")
    }

    private var selectedBooks: [Book] { library.books.filter { selection.contains($0.id) } }

    private var selectionBar: some View {
        VStack(spacing: 10) {
            HStack {
                Text(selection.isEmpty ? "Select series" : "\(selection.count) selected")
                    .font(Theme.ui(15, .bold))
                    .foregroundStyle(Theme.paper)
                    .contentTransition(.numericText())
                Spacer()
                Button(selection.count == filtered.count ? "Select None" : "Select All") {
                    Haptics.select()
                    selection = selection.count == filtered.count ? [] : Set(filtered.map(\.id))
                }
                .font(Theme.ui(14, .semibold))
                .foregroundStyle(Theme.amber)
                Button("Done") {
                    Haptics.tap()
                    selecting = false
                    selection = []
                }
                .font(Theme.ui(14, .bold))
                .foregroundStyle(Theme.paper)
                .padding(.leading, 10)
            }
            HStack(spacing: 8) {
                bulkButton("Read", symbol: "checkmark.circle") { markSelected(read: true) }
                bulkButton("Unread", symbol: "circle") { markSelected(read: false) }
                Menu {
                    ForEach(library.shelves) { shelf in
                        Button { addSelected(to: shelf) } label: { Label(shelf.name, systemImage: shelf.symbol) }
                    }
                    Button { showNewShelf = true } label: { Label("New Shelf…", systemImage: "plus") }
                } label: {
                    bulkLabel("Shelf", symbol: "rectangle.stack")
                }
                .disabled(selection.isEmpty)
                bulkButton("Download", symbol: "arrow.down.circle") { downloadSelected() }
                bulkButton("Remove", symbol: "trash", destructive: true) { confirmBulkRemove = true }
            }
            .opacity(selection.isEmpty ? 0.45 : 1)
        }
        .padding(14)
        .glassBackground(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
    }

    private func bulkButton(_ title: String, symbol: String, destructive: Bool = false, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            bulkLabel(title, symbol: symbol, destructive: destructive)
        }
        .buttonStyle(PressableStyle(scale: 0.9))
        .disabled(selection.isEmpty)
    }

    private func bulkLabel(_ title: String, symbol: String, destructive: Bool = false) -> some View {
        VStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 17, weight: .semibold))
            Text(title).font(Theme.ui(11, .semibold)).lineLimit(1)
        }
        .foregroundStyle(destructive ? Theme.ember : Theme.paper)
        .frame(maxWidth: .infinity, minHeight: 48)
        .contentShape(Rectangle())
    }

    /// Marks every known chapter of the selected series read, or clears their read chapters.
    private func markSelected(read: Bool) {
        for book in selectedBooks {
            guard let series = book.series else { continue }
            let keys = read ? (series.chapters ?? []).map(\.key) : series.readChapters
            if !keys.isEmpty { library.setChapters(keys, read: read, for: book.id) }
        }
        Haptics.success()
    }

    private func addSelected(to shelf: Shelf) {
        for book in selectedBooks where !book.shelfIDs.contains(shelf.id) { library.toggle(shelf.id, for: book.id) }
        Haptics.success()
    }

    /// Queues the unread chapters of every selected series whose source is installed.
    private func downloadSelected() {
        for book in selectedBooks {
            guard let series = book.series, let source = sources.source(series.sourceKey) else { continue }
            let unread = series.unreadChapters
            if !unread.isEmpty { downloads.enqueue(unread, source: source, manga: series.manga) }
        }
        Haptics.success()
    }

    private func removeSelected(deletingDownloads: Bool) {
        for book in selectedBooks { removeBook(book, deletingDownloads: deletingDownloads) }
        selection = []
        selecting = false
    }

    private var noResults: some View {
        VStack(spacing: 12) {
            Image(systemName: query.isEmpty ? "tray" : "text.magnifyingglass")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(Theme.tertiaryText)
                .symbolEffect(.pulse)
            Text(query.isEmpty ? "Nothing here yet" : "No matches for “\(query)”")
                .font(Theme.display(20))
                .foregroundStyle(Theme.paper)
            Text(query.isEmpty ? "Titles you add to this view will appear here." : "Try another title, author or subject.")
                .font(Theme.ui(14))
                .foregroundStyle(Theme.secondaryText)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 60)
        .transition(.opacity.combined(with: .scale(scale: 0.95)))
    }

    private var emptyLibrary: some View {
        VStack(spacing: 22) {
            FloatingCoverStack()
                .padding(.top, 40)
            VStack(spacing: 8) {
                Text("A shelf awaits")
                    .font(Theme.display(28, .bold))
                    .foregroundStyle(Theme.paper)
                Text("Find manga, manhwa and manhua across your sources and follow them here.")
                    .font(Theme.ui(15))
                    .foregroundStyle(Theme.secondaryText)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
            }
            Button { onSearch() } label: { Label("Search your sources", systemImage: "magnifyingglass") }
                .buttonStyle(PrimaryButtonStyle())
            .padding(.horizontal, 12)
        }
        .frame(maxWidth: .infinity)
        .staggered(0)
    }
}

/// Book tiles lift and tilt toward you while pressed.
struct LiftStyle: ButtonStyle {
    @Environment(\.poyomiReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.93 : 1)
            // Reduced motion keeps the press scale but drops the tilt.
            .rotation3DEffect(.degrees(configuration.isPressed && !reduceMotion ? 8 : 0), axis: (x: 1, y: -0.4, z: 0), perspective: 0.5)
            .brightness(configuration.isPressed ? 0.04 : 0)
            .animation(.spring(response: 0.3, dampingFraction: 0.55), value: configuration.isPressed)
    }
}

/// A cover with a glossy floor reflection, used in the "continue" cover-flow.
private struct FlowCard: View {
    let book: Book
    let width: CGFloat
    let zoom: Namespace.ID?

    var body: some View {
        VStack(spacing: 3) {
            CoverView(book: book, cornerRadius: 10)
                .frame(width: width)
                .zoomSource(book.id, in: zoom)
                .overlay(alignment: .bottom) {
                    if book.status == .reading {
                        ProgressBar(value: book.progress, tint: book.tint, height: 3)
                            .padding(.horizontal, 10)
                            .padding(.bottom, 8)
                    }
                }
            CoverView(book: book, cornerRadius: 10, shadow: false)
                .frame(width: width)
                .scaleEffect(x: 1, y: -1)
                .frame(height: 46, alignment: .top)
                .clipped()
                .mask(LinearGradient(colors: [.white.opacity(0.4), .clear], startPoint: .top, endPoint: .bottom))
                .opacity(0.55)
                .allowsHitTesting(false)
        }
    }
}

// MARK: - Book tile & row

struct BookTile: View {
    let book: Book
    let zoom: Namespace.ID?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CoverView(book: book)
                .zoomSource(book.id, in: zoom)
                .overlay(alignment: .topTrailing) {
                    if book.isFavorite {
                        Image(systemName: "heart.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(6)
                            .background(Circle().fill(Theme.ember))
                            .padding(5)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .overlay(alignment: .topLeading) {
                    if let unread = book.series?.unreadCount, unread > 0 {
                        UnreadBadge(count: unread)
                            .padding(5)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if let series = book.series {
                        HStack(spacing: 3) {
                            Image(systemName: "square.stack.3d.up.fill").font(.system(size: 8, weight: .bold))
                            Text(series.chapterCount > 0 ? "\(series.readChapters.count)/\(series.chapterCount)" : "Series")
                                .font(Theme.ui(10, .bold))
                                .monospacedDigit()
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(.black.opacity(0.55)))
                        .padding(5)
                    } else if book.status == .finished && book.rating > 0 {
                        HStack(spacing: 2) {
                            Image(systemName: "star.fill").font(.system(size: 8, weight: .bold))
                            Text("\(book.rating)").font(Theme.ui(10, .bold))
                        }
                        .foregroundStyle(Theme.ink)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Theme.amber))
                        .padding(5)
                    }
                }
            if book.status == .reading {
                ProgressBar(value: book.progress, tint: book.tint, height: 3)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(book.title)
                    .font(Theme.display(14, .semibold))
                    .foregroundStyle(Theme.paper)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(book.authorLine)
                    .font(Theme.ui(12))
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
            }
        }
        .contentShape(Rectangle())
    }
}

struct BookRow: View {
    let book: Book
    let zoom: Namespace.ID?

    var body: some View {
        HStack(spacing: 14) {
            CoverView(book: book, cornerRadius: 5)
                .frame(width: 58)
                .zoomSource(book.id, in: zoom)
            VStack(alignment: .leading, spacing: 5) {
                Text(book.title)
                    .font(Theme.display(16, .semibold))
                    .foregroundStyle(Theme.paper)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(book.series.map { "\(book.authorLine) · \($0.sourceName)" } ?? book.authorLine)
                    .font(Theme.ui(13))
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
                HStack(spacing: 8) {
                    StatusPill(status: book.status)
                    if let unread = book.series?.unreadCount, unread > 0 {
                        UnreadBadge(count: unread, label: "unread")
                    }
                    if book.status == .reading {
                        Text("\(Int(book.progress * 100))%")
                            .font(Theme.ui(12, .bold))
                            .foregroundStyle(book.tint)
                    }
                    if book.rating > 0 {
                        HStack(spacing: 1) {
                            ForEach(0..<book.rating, id: \.self) { _ in
                                Image(systemName: "star.fill").font(.system(size: 8))
                            }
                        }
                        .foregroundStyle(Theme.amber)
                    }
                }
                if book.status == .reading {
                    ProgressBar(value: book.progress, tint: book.tint, height: 3)
                        .padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.tertiaryText)
        }
        .card(padding: 12, radius: 20)
        .contentShape(Rectangle())
    }
}

/// Amber count of a series' unread chapters, on library tiles and rows.
struct UnreadBadge: View {
    let count: Int
    var label: String?

    var body: some View {
        Text(label.map { "\(count) \($0)" } ?? "\(count)")
            .font(Theme.ui(10, .bold))
            .monospacedDigit()
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Capsule().fill(Theme.amber))
            .accessibilityLabel("\(count) unread chapters")
    }
}
