import SwiftUI
import UIKit

enum LibraryFilter: Hashable {
    case all
    case status(ReadingStatus)
    case comics
    case favorites
    case shelf(UUID)
}

enum LibrarySort: String, CaseIterable, Identifiable {
    case recent, title, author, rating, progress, unread
    var id: String { rawValue }

    var title: String {
        switch self {
        case .recent: "Recently Active"
        case .title: "Title"
        case .author: "Author"
        case .rating: "Rating"
        case .progress: "Progress"
        case .unread: "Unread Chapters"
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
        }
    }
}

struct LibraryView: View {
    /// Opens the source search sheet from the empty state.
    var onSearch: () -> Void

    @Environment(LibraryStore.self) private var library
    @Environment(DownloadStore.self) private var downloads
    @Environment(AppRouter.self) private var router
    @Environment(\.zoomNamespace) private var zoom
    @State private var filter: LibraryFilter = .all
    @AppStorage(AppSettings.librarySortKey) private var sort: LibrarySort = .recent
    @AppStorage(AppSettings.libraryGridKey) private var gridLayout = true
    @AppStorage(AppSettings.incognitoKey) private var incognito = false
    @State private var query = ""
    /// Tags (book subjects, or a series' genres) every shown book must have, picked under the filter field.
    @State private var tags: [String] = []
    @State private var searching = false
    @FocusState private var searchFocused: Bool
    @State private var showNewShelf = false
    @State private var newShelfName = ""
    @State private var editingSmartShelf: Shelf?
    @State private var shelfToDelete: Shelf?
    @State private var bookToDelete: Book?
    @State private var confettiTrigger = 0
    @State private var dealGeneration = 0
    @State private var flowFocus: UUID?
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
                    let options = tagOptions
                    if !options.isEmpty {
                        tagRow(options)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
                if library.books.isEmpty {
                    emptyLibrary
                        .padding(.horizontal, 20)
                } else {
                    if filter == .all && query.isEmpty && tags.isEmpty && !continueBooks.isEmpty {
                        continueFlow
                            .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.9)),
                                                    removal: .opacity.combined(with: .scale(scale: 0.9)).combined(with: .offset(y: -30))))
                    }
                    Text("Shelf")
                        .font(Theme.display(26, .heavy))
                        .foregroundStyle(Theme.paper)
                        .padding(.horizontal, 20)
                        .padding(.top, 6)
                    filterLens
                    // Filtered and sorted once per update, not once for every place that shows the result.
                    let shown = filtered
                    Group {
                        if shown.isEmpty {
                            noResults
                        } else if gridLayout {
                            grid(shown)
                        } else {
                            list(shown)
                        }
                    }
                    .padding(.horizontal, 20)
                }
            }
            .reportsScrollFade()
            .padding(.top, 8)
            .padding(.bottom, 130)
            .animation(.spring(response: 0.55, dampingFraction: 0.82), value: filter)
        }
        .scrollIndicators(.hidden)
        .highlightsBook(filter == .all && query.isEmpty && tags.isEmpty ? focusedFlowBook : nil)
        .scrollDismissesKeyboard(.interactively)
        .overlay(alignment: .top) { ConfettiBurst(trigger: confettiTrigger).padding(.top, 300) }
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
            Text("Shelves group books any way you like — moods, seasons, book clubs.")
        }
        .sheet(item: $editingSmartShelf) { draft in
            SmartShelfEditor(shelf: draft) { saved in
                library.saveSmartShelf(saved)
                filter = .shelf(saved.id)
            }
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
            Text("Books on this shelf stay in your library.")
        }
        .confirmationDialog("Remove book?", isPresented: Binding(get: { bookToDelete != nil }, set: { if !$0 { bookToDelete = nil } }),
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

    private var filtered: [Book] {
        var result = library.books
        switch filter {
        case .all: break
        case .status(let status): result = result.filter { $0.status == status }
        case .comics: result = result.filter(\.isSeries)
        case .favorites: result = result.filter(\.isFavorite)
        case .shelf(let id):
            if let shelf = library.shelves.first(where: { $0.id == id }) { result = library.books(on: shelf) }
        }
        let trimmed = query.trimmingCharacters(in: .whitespaces).lowercased()
        if !trimmed.isEmpty {
            result = result.filter { book in
                book.title.lowercased().contains(trimmed)
                    || book.authors.contains { $0.lowercased().contains(trimmed) }
                    || book.subjects.contains { $0.lowercased().contains(trimmed) }
                    || (book.isbn?.contains(trimmed) ?? false)
            }
        }
        if !tags.isEmpty {
            let wanted = tags.map(SourceTags.normalize)
            result = result.filter { book in
                let keys = Set(book.subjects.map(SourceTags.normalize))
                return wanted.allSatisfy(keys.contains)
            }
        }
        // Keys that walk a book's sessions or chapters are worked out once per book, not on every comparison.
        switch sort {
        case .recent:
            return result.map { ($0, $0.lastActivity) }.sorted { $0.1 > $1.1 }.map(\.0)
        case .title: result.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case .author: result.sort { $0.authorLine.localizedCaseInsensitiveCompare($1.authorLine) == .orderedAscending }
        case .rating:
            return result.map { ($0, $0.rating, $0.lastActivity) }.sorted { ($0.1, $0.2) > ($1.1, $1.2) }.map(\.0)
        case .progress: return result.map { ($0, $0.progress) }.sorted { $0.1 > $1.1 }.map(\.0)
        case .unread:
            return result.map { ($0, $0.series?.unreadCount ?? 0, $0.lastActivity) }.sorted { ($0.1, $0.2) > ($1.1, $1.2) }.map(\.0)
        }
        return result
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
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                // While incognito is on the greeting says so, so the state is visible from the home screen.
                Text(incognito ? "Incognito on" : greeting)
                    .eyebrow(Theme.amber)
                    .contentTransition(.opacity)
                Spacer()
                incognitoButton
                // Not a plain magnifying glass: the tab bar's search looks in sources, this one filters your books.
                CircleIconButton(symbol: searching ? "xmark" : "text.magnifyingglass") {
                    withAnimation(Theme.spring) {
                        searching.toggle()
                        if !searching {
                            query = ""
                            tags = []
                        }
                    }
                    searchFocused = searching
                }
                .contentTransition(.symbolEffect(.replace))
                .accessibilityLabel(searching ? "Close filter" : "Filter library")
                if library.books.contains(where: \.isSeries) || !library.updates.isEmpty {
                    updatesButton
                }
                optionsMenu
                ProfileButton()
            }
            // The title shrinks, drifts and blurs away as you scroll.
            Text("Library")
                .font(Theme.display(46, .heavy))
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
        }
    }

    /// One tap turns incognito on or off: while on, the reader saves no history or progress. Lit in the accent
    /// colour while on, so it's clear at a glance.
    private var incognitoButton: some View {
        Button {
            Haptics.select()
            withAnimation(Theme.spring) { incognito.toggle() }
        } label: {
            Image(systemName: "eyeglasses")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(incognito ? Color.black : Theme.paper)
                .frame(width: 44, height: 44)
                .background {
                    if incognito {
                        Circle().fill(Theme.amber)
                            .shadow(color: Theme.amber.opacity(0.6), radius: 8)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .glassBackground(Circle())
                .contentShape(Circle())
                .symbolEffect(.bounce, value: incognito)
        }
        .buttonStyle(PressableStyle(scale: 0.88))
        .accessibilityLabel("Incognito mode")
        .accessibilityValue(incognito ? "On" : "Off")
        .accessibilityHint("While on, nothing you read is saved to History or your progress")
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

    private var optionsMenu: some View {
        Menu {
            Toggle(isOn: Binding(get: { incognito }, set: { on in withAnimation(Theme.spring) { incognito = on } })) {
                Label("Incognito Mode", systemImage: "eyeglasses")
            }
            Button { router.push(.history) } label: { Label("Reading History", systemImage: "clock.arrow.circlepath") }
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
                Button { router.push(.desk) } label: { Label("Reading Desk", systemImage: "book.pages") }
            }
            Section {
                smartShelfActions
                Button { showNewShelf = true } label: { Label("New Shelf…", systemImage: "plus.rectangle.on.rectangle") }
                if library.books.isEmpty {
                    Button { library.loadSamples() } label: { Label("Load Sample Library", systemImage: "sparkles") }
                }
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
            TextField("Title, author, tag or ISBN", text: $query)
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

    /// The library's tags, most used first: the chosen ones, then up to 24 more.
    private var tagOptions: [String] {
        var counts: [String: (name: String, count: Int)] = [:]
        for book in library.books {
            for subject in Set(book.subjects) {
                let key = SourceTags.normalize(subject)
                guard !key.isEmpty else { continue }
                counts[key, default: (name: subject, count: 0)].count += 1
            }
        }
        let chosen = Set(tags.map(SourceTags.normalize))
        let rest = counts.filter { !chosen.contains($0.key) }.values
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            .prefix(24)
            .map { $0.name }
        return tags + rest
    }

    /// Tap a tag to show only books that have it; tap more to narrow further.
    private func tagRow(_ options: [String]) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(options, id: \.self) { tag in
                    let chosen = tags.contains(tag)
                    Button {
                        Haptics.select()
                        withAnimation(Theme.spring) {
                            if chosen { tags.removeAll { $0 == tag } } else { tags.append(tag) }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if chosen { Image(systemName: "checkmark").font(.system(size: 10, weight: .heavy)) }
                            Text(tag).font(Theme.ui(13, .medium)).lineLimit(1)
                        }
                        .tagStyle(chosen ? .included : .off, tint: Theme.amber)
                        .frame(minHeight: 44)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(PressableStyle(scale: 0.9))
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                    .accessibilityHint(chosen ? "Stops filtering by this tag" : "Shows only books with this tag")
                }
            }
            .padding(.horizontal, 20)
        }
        .scrollIndicators(.hidden)
        .padding(.top, -10)
    }

    // MARK: Continue cover-flow

    private var focusedFlowBook: Book? {
        continueBooks.first { $0.id == flowFocus } ?? continueBooks.first
    }

    private var continueFlow: some View {
        VStack(spacing: 12) {
            GeometryReader { geo in
                let cardWidth: CGFloat = min(268, geo.size.width - 110)
                let margin = max(0, (geo.size.width - cardWidth) / 2)
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 16) {
                        ForEach(continueBooks) { book in
                            NavigationLink(value: Route.book(book.id)) {
                                HeroCard(book: book, width: cardWidth, caption: flowCaption(book), zoom: zoom)
                            }
                            .buttonStyle(PressableStyle(scale: 0.96))
                            .contextMenu { contextActions(for: book) }
                            .motionScrollTransition(axis: .horizontal) { content, phase in
                                content
                                    .rotation3DEffect(.degrees(phase.value * -20), axis: (x: 0, y: 1, z: 0),
                                                      anchor: phase.value < 0 ? .trailing : .leading, perspective: 0.55)
                                    .scaleEffect(1 - abs(phase.value) * 0.1)
                                    .opacity(1 - abs(phase.value) * 0.3)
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
            .frame(height: min(268, UIScreen.main.bounds.width - 110) * 1.5)
            .onChange(of: flowFocus) { _, _ in Haptics.select() }

            if continueBooks.count > 1 {
                HStack(spacing: 6) {
                    ForEach(continueBooks) { book in
                        let focused = book.id == (focusedFlowBook?.id)
                        Capsule()
                            .fill(focused ? Theme.paper : Theme.paper.opacity(0.3))
                            .frame(width: focused ? 20 : 6, height: 6)
                    }
                }
                .animation(.spring(response: 0.45, dampingFraction: 0.6), value: focusedFlowBook?.id)
                .accessibilityHidden(true)
            }
        }
        .padding(.top, 6)
    }

    private func flowCaption(_ book: Book) -> String {
        if let series = book.series {
            return series.lastChapterTitle ?? "\(series.chapterTotals.read)/\(series.chapterTotals.total) chapters"
        }
        return "\(Int((book.progress * 100).rounded()))% · \(book.authors.first ?? "")"
    }

    // MARK: Filter lens

    /// Every filter the library can show right now, in menu order.
    private var allFilters: [LibraryFilter] {
        var result: [LibraryFilter] = [.all]
        for status in [ReadingStatus.reading, .wantToRead, .finished, .abandoned] where status != .abandoned || library.count(status) > 0 {
            result.append(.status(status))
        }
        if library.books.contains(where: \.isSeries) { result.append(.comics) }
        if library.books.contains(where: \.isFavorite) { result.append(.favorites) }
        result += library.shelves.map { LibraryFilter.shelf($0.id) }
        return result
    }

    /// At most three chips: All, Reading, and the picked filter (or Want to Read). The rest live in the More menu.
    private var chipFilters: [LibraryFilter] {
        let third: LibraryFilter = (filter == .all || filter == .status(.reading)) ? .status(.wantToRead) : filter
        return [.all, .status(.reading), third]
    }

    private func info(_ value: LibraryFilter) -> (title: String, symbol: String, count: Int, tint: Color) {
        switch value {
        case .all:
            return ("All", "square.stack.fill", library.books.count, Theme.paper)
        case .status(let status):
            return (status.title, status.symbol, library.count(status), status.color)
        case .comics:
            return ("Comics", "square.stack.3d.up.fill", library.books.filter(\.isSeries).count, Theme.ember)
        case .favorites:
            return ("Favorites", "heart.fill", library.books.filter(\.isFavorite).count, Theme.ember)
        case .shelf(let id):
            let shelf = library.shelves.first { $0.id == id }
            return (shelf?.name ?? "Shelf", shelf?.symbol ?? "rectangle.stack", shelf.map { library.books(on: $0).count } ?? 0,
                    shelf?.color ?? Theme.paper)
        }
    }

    private var filterLens: some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                ForEach(chipFilters, id: \.self) { value in
                    lensItem(value)
                }
            }
            .background {
                GlassLens(tint: info(filter).tint)
                    .matchedGeometryEffect(id: filter, in: lens, isSource: false)
                    .jelly(trigger: filter)
            }
            .padding(4)
            .glassBackground(Capsule())
            moreFiltersMenu
        }
        .padding(.horizontal, 20)
    }

    @ViewBuilder private var smartShelfActions: some View {
        Button {
            editingSmartShelf = Shelf(name: "", symbol: "wand.and.stars", hue: 0.72, rule: ShelfRule())
        } label: { Label("New Smart Shelf…", systemImage: "wand.and.stars") }
        if library.shelves.contains(where: { $0.rule != nil }) {
            Menu("Edit Smart Shelf…") {
                ForEach(library.shelves.filter { $0.rule != nil }) { shelf in
                    Button(shelf.name) { editingSmartShelf = shelf }
                }
            }
        }
    }

    private var moreFiltersMenu: some View {
        Menu {
            Picker("Show", selection: Binding(get: { filter }, set: { newValue in
                Haptics.select()
                withAnimation(.spring(response: 0.48, dampingFraction: 0.74)) { filter = newValue }
            })) {
                ForEach(allFilters, id: \.self) { value in
                    let item = info(value)
                    Label("\(item.title) (\(item.count))", systemImage: item.symbol).tag(value)
                }
            }
            if !library.shelves.isEmpty {
                Menu {
                    ForEach(library.shelves) { shelf in
                        Button(role: .destructive) { shelfToDelete = shelf } label: { Label(shelf.name, systemImage: shelf.symbol) }
                    }
                } label: { Label("Delete Shelf", systemImage: "trash") }
            }
            smartShelfActions
            Button { showNewShelf = true } label: { Label("New Shelf…", systemImage: "plus") }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(Theme.paper)
                .frame(width: 48, height: 48)
                .glassBackground(Circle(), interactive: true)
                .contentShape(Circle())
        }
        .accessibilityLabel("More collections")
    }

    private func lensItem(_ value: LibraryFilter) -> some View {
        let selected = filter == value
        let item = info(value)
        return Button {
            guard !selected else { return }
            Haptics.select()
            withAnimation(.spring(response: 0.48, dampingFraction: 0.74)) { filter = value }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: item.symbol)
                    .font(.system(size: 11, weight: .bold))
                    .symbolEffect(.bounce.up.byLayer, value: selected)
                Text(item.title)
                    .font(Theme.ui(13, .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Text("\(item.count)")
                    .font(Theme.ui(11, .bold))
                    .monospacedDigit()
                    .contentTransition(.numericText(value: Double(item.count)))
                    .opacity(0.6)
            }
            .foregroundStyle(selected ? Theme.ink : item.tint.opacity(0.9))
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity)
            .frame(height: 40)
            .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle(scale: 0.9))
        .matchedGeometryEffect(id: value, in: lens, isSource: true)
        .accessibilityLabel("\(item.title), \(item.count)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: Content

    private func grid(_ books: [Book]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .top), count: columns), spacing: 26) {
            ForEach(Array(books.enumerated()), id: \.element.id) { index, book in
                NavigationLink(value: Route.book(book.id)) {
                    BookTile(book: book, zoom: zoom)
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
        .animation(.spring(response: 0.5, dampingFraction: 0.8), value: books.map(\.id))
    }

    private func list(_ books: [Book]) -> some View {
        LazyVStack(spacing: 12) {
            ForEach(Array(books.enumerated()), id: \.element.id) { index, book in
                NavigationLink(value: Route.book(book.id)) {
                    BookRow(book: book, zoom: zoom)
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
        .animation(.spring(response: 0.5, dampingFraction: 0.82), value: books.map(\.id))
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
        if library.shelves.contains(where: { $0.rule == nil }) {
            Menu {
                ForEach(library.shelves.filter { $0.rule == nil }) { shelf in
                    Button { library.toggle(shelf.id, for: book.id) } label: {
                        Label(shelf.name, systemImage: book.shelfIDs.contains(shelf.id) ? "checkmark" : shelf.symbol)
                    }
                }
            } label: { Label("Shelves", systemImage: "rectangle.stack") }
        }
        Button(role: .destructive) { bookToDelete = book } label: { Label("Remove", systemImage: "trash") }
    }

    private var noResults: some View {
        VStack(spacing: 12) {
            let searchingAny = !query.isEmpty || !tags.isEmpty
            Image(systemName: searchingAny ? "text.magnifyingglass" : "tray")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(Theme.tertiaryText)
                .symbolEffect(.pulse)
            Text(!query.isEmpty ? "No matches for “\(query)”" : !tags.isEmpty ? "No books with these tags" : "Nothing here yet")
                .font(Theme.display(20))
                .foregroundStyle(Theme.paper)
            Text(searchingAny ? (tags.isEmpty ? "Try another title, author or subject." : "Try fewer tags.") : "Titles you add to this view will appear here.")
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
            VStack(spacing: 12) {
                Button { onSearch() } label: { Label("Search your sources", systemImage: "magnifyingglass") }
                    .buttonStyle(PrimaryButtonStyle())
                Button {
                    Haptics.soft()
                    withAnimation(Theme.spring) { library.loadSamples() }
                } label: { Label("Explore a sample library", systemImage: "sparkles") }
                    .buttonStyle(SecondaryButtonStyle())
            }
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

/// A tall cover card for the Library hero carousel: the cover drifts inside the card as it scrolls (parallax), with
/// the title, progress and a glass play button over it.
private struct HeroCard: View {
    let book: Book
    let width: CGFloat
    let caption: String
    let zoom: Namespace.ID?
    @Environment(\.poyomiReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        ZStack(alignment: .bottom) {
            // Parallax: the cover is drawn a little larger than the card and drifts against the scroll, but never
            // further than its extra width, so the card's edges always stay covered.
            let overflow = width * 0.09 - 1
            let screenMid = UIScreen.main.bounds.midX
            let reduced = reduceMotion
            CoverView(book: book, cornerRadius: 0, shadow: false)
                .frame(width: width)
                .scaleEffect(1.18)
                .visualEffect { content, proxy in
                    let distance = proxy.frame(in: .global).midX - screenMid
                    let shift = reduced ? 0 : max(-overflow, min(overflow, -distance * 0.12))
                    return content.offset(x: shift, y: 0)
                }
            LinearGradient(stops: [
                .init(color: .clear, location: 0.4),
                .init(color: .black.opacity(0.78), location: 1),
            ], startPoint: .top, endPoint: .bottom)
            HStack(alignment: .bottom, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(caption)
                        .font(Theme.ui(12, .bold))
                        .opacity(0.8)
                        .lineLimit(1)
                    Text(book.title)
                        .font(Theme.display(20, .heavy))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    HStack(spacing: 8) {
                        ProgressBar(value: book.progress, tint: .white, height: 4)
                            .frame(width: 90)
                        Text("\(Int((book.progress * 100).rounded()))%")
                            .font(Theme.ui(12, .heavy))
                            .monospacedDigit()
                    }
                    .padding(.top, 7)
                }
                Spacer(minLength: 0)
                Image(systemName: "play.fill")
                    .font(.system(size: 19, weight: .bold))
                    .frame(width: 52, height: 52)
                    .glassBackground(Circle())
            }
            .foregroundStyle(.white)
            .padding(18)
        }
        .frame(width: width, height: width * 1.5)
        .background(book.tint)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Color.white.opacity(0.12), lineWidth: 1) }
        .zoomSource(book.id, in: zoom)
        .shadow(color: book.tint.opacity(0.35), radius: 26, y: 18)
        .shadow(color: .black.opacity(0.5), radius: 14, y: 10)
        .contentShape(shape)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(book.title), \(Int((book.progress * 100).rounded())) percent")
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
                            Text(series.chapterTotals.total > 0 ? "\(series.chapterTotals.read)/\(series.chapterTotals.total)" : "Series")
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
                    if book.status == .reading, book.pageCount != nil || book.isSeries {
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
