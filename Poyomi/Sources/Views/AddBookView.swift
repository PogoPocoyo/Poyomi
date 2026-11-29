import SwiftUI

struct AddBookView: View {
    var onAdded: (UUID) -> Void

    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var query = LaunchOptions.value(after: "-PoyomiSearch") ?? ""
    @State private var results: [CatalogBook] = []
    @State private var phase: Phase = .idle
    @State private var selected: CatalogBook?
    @State private var showScanner = false
    @State private var showManual = false
    @State private var scanError: String?
    @FocusState private var searchFocused: Bool

    enum Phase: Equatable {
        case idle, loading, loaded, failed(String)
    }

    private let suggestions = ["Ursula K. Le Guin", "Toni Morrison", "Haruki Murakami", "Station Eleven",
                               "Mary Oliver", "The Dispossessed", "Octavia Butler", "Middlemarch"]

    var body: some View {
        NavigationStack {
            ZStack(alignment: .top) {
                AmbientBackground(tint: Theme.amber)
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        searchField
                        if query.trimmingCharacters(in: .whitespaces).isEmpty {
                            idleContent
                                .transition(.opacity.combined(with: .offset(y: 12)))
                        } else {
                            resultsContent
                                .transition(.opacity)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 40)
                    .animation(.spring(response: 0.45, dampingFraction: 0.85), value: query.isEmpty)
                    .animation(.spring(response: 0.45, dampingFraction: 0.85), value: phase)
                }
                .scrollDismissesKeyboard(.immediately)
                .scrollIndicators(.hidden)
            }
            .navigationTitle("Add a Book")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .navigationDestination(item: $selected) { book in
                CatalogDetailView(catalog: book, onAdded: onAdded)
            }
            .task(id: query) { await runSearch() }
        }
        .presentationCornerRadius(36)
        .presentationBackground(Theme.ink)
        .fullScreenCover(isPresented: $showScanner) {
            ScannerSheet { isbn in
                showScanner = false
                Task { await lookup(isbn: isbn) }
            }
        }
        .sheet(isPresented: $showManual) {
            BookEditorView(mode: .create) { id in
                showManual = false
                onAdded(id)
            }
        }
        .alert("No match", isPresented: Binding(get: { scanError != nil }, set: { if !$0 { scanError = nil } })) {
            Button("Add Manually") { showManual = true }
            Button("OK", role: .cancel) {}
        } message: {
            Text(scanError ?? "")
        }
    }

    // MARK: Search

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Theme.amber)
                .symbolEffect(.pulse, isActive: phase == .loading)
            TextField("Title, author or ISBN", text: $query)
                .font(Theme.ui(17))
                .foregroundStyle(Theme.paper)
                .focused($searchFocused)
                .submitLabel(.search)
                .autocorrectionDisabled()
            if !query.isEmpty {
                Button {
                    withAnimation(.snappy) { query = "" }
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.tertiaryText)
                }
                .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(.horizontal, 18)
        .frame(height: 56)
        .glassBackground(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .animation(.snappy, value: query.isEmpty)
        .onAppear {
            if query.isEmpty { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { searchFocused = true } }
        }
    }

    private func runSearch() async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else {
            results = []
            phase = .idle
            return
        }
        try? await Task.sleep(nanoseconds: 380_000_000)
        guard !Task.isCancelled else { return }
        phase = .loading
        do {
            let digits = trimmed.filter(\.isNumber)
            let isISBN = (digits.count == 10 || digits.count == 13) && trimmed.allSatisfy { $0.isNumber || $0 == "-" || $0 == " " || $0 == "X" || $0 == "x" }
            let found: [CatalogBook]
            if isISBN {
                found = try await OpenLibrary.lookup(isbn: digits).map { [$0] } ?? []
            } else {
                found = try await OpenLibrary.search(trimmed)
            }
            guard !Task.isCancelled else { return }
            results = found
            phase = .loaded
        } catch {
            guard !Task.isCancelled else { return }
            phase = .failed((error as? LocalizedError)?.errorDescription ?? "Search failed. Check your connection.")
        }
    }

    private func lookup(isbn: String) async {
        phase = .loading
        do {
            if let match = try await OpenLibrary.lookup(isbn: isbn) {
                Haptics.success()
                phase = .idle
                selected = match
            } else {
                Haptics.warning()
                phase = .idle
                scanError = "Open Library doesn't know ISBN \(isbn) yet. You can add it by hand."
            }
        } catch {
            phase = .idle
            scanError = "Couldn't look up ISBN \(isbn). Check your connection and try again."
        }
    }

    // MARK: Idle

    private var idleContent: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 12) {
                QuickActionCard(symbol: "barcode.viewfinder", title: "Scan barcode", subtitle: "Point at an ISBN", tint: Theme.amber) {
                    Haptics.tap()
                    if ScannerSheet.isAvailable {
                        showScanner = true
                    } else {
                        scanError = "Barcode scanning needs a camera-equipped device with scanning support."
                    }
                }
                .staggered(0)
                QuickActionCard(symbol: "square.and.pencil", title: "Add by hand", subtitle: "Any book at all", tint: Theme.mist) {
                    Haptics.tap()
                    showManual = true
                }
                .staggered(1)
            }

            VStack(alignment: .leading, spacing: 12) {
                Text("Try searching").sectionTitle()
                FlowLayout(spacing: 8) {
                    ForEach(suggestions, id: \.self) { suggestion in
                        Button {
                            Haptics.select()
                            query = suggestion
                        } label: {
                            TagChip(text: suggestion, symbol: "sparkle", tint: Theme.paper)
                        }
                        .buttonStyle(PressableStyle(scale: 0.92))
                    }
                }
            }
            .staggered(2)

            HStack(spacing: 8) {
                Image(systemName: "globe")
                Text("Results from Open Library, the free catalogue of every book.")
            }
            .font(Theme.ui(12))
            .foregroundStyle(Theme.tertiaryText)
            .staggered(3)
        }
    }

    // MARK: Results

    @ViewBuilder
    private var resultsContent: some View {
        switch phase {
        case .idle, .loading where results.isEmpty:
            VStack(spacing: 14) {
                ForEach(0..<5, id: \.self) { index in
                    SkeletonRow().staggered(index, delayStep: 0.06)
                }
            }
        case .failed(let message):
            VStack(spacing: 14) {
                Image(systemName: "wifi.exclamationmark")
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(Theme.ember)
                Text(message)
                    .font(Theme.ui(15))
                    .foregroundStyle(Theme.secondaryText)
                    .multilineTextAlignment(.center)
                Button("Try again") { Task { await runSearch() } }
                    .buttonStyle(SecondaryButtonStyle())
                    .frame(width: 180)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 50)
        default:
            if results.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "text.book.closed")
                        .font(.system(size: 34, weight: .light))
                        .foregroundStyle(Theme.tertiaryText)
                    Text("No books found")
                        .font(Theme.display(20, .semibold))
                        .foregroundStyle(Theme.paper)
                    Button { showManual = true } label: { Label("Add it by hand", systemImage: "square.and.pencil") }
                        .buttonStyle(SecondaryButtonStyle())
                        .frame(width: 220)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 50)
            } else {
                LazyVStack(spacing: 12) {
                    ForEach(Array(results.enumerated()), id: \.element.id) { index, result in
                        Button {
                            Haptics.tap()
                            searchFocused = false
                            selected = result
                        } label: {
                            CatalogRow(book: result, owned: library.contains(catalog: result) != nil)
                        }
                        .buttonStyle(PressableStyle(scale: 0.97))
                        .staggered(index, delayStep: 0.035)
                    }
                }
                .opacity(phase == .loading ? 0.5 : 1)
            }
        }
    }
}

// MARK: - Rows

struct QuickActionCard: View {
    let symbol: String
    let title: String
    let subtitle: String
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 14) {
                Image(systemName: symbol)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 46, height: 46)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(tint.opacity(0.14)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Theme.ui(16, .semibold)).foregroundStyle(Theme.paper)
                    Text(subtitle).font(Theme.ui(13)).foregroundStyle(Theme.secondaryText)
                }
            }
            .card(padding: 16, radius: 24)
        }
        .buttonStyle(PressableStyle(scale: 0.95))
    }
}

struct CatalogRow: View {
    let book: CatalogBook
    let owned: Bool

    var body: some View {
        HStack(spacing: 14) {
            RemoteCover(book: book, cornerRadius: 5)
                .frame(width: 56)
            VStack(alignment: .leading, spacing: 4) {
                Text(book.title)
                    .font(Theme.display(16, .semibold))
                    .foregroundStyle(Theme.paper)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(book.authorLine)
                    .font(Theme.ui(13))
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
                HStack(spacing: 8) {
                    if let year = book.year { Text(String(year)) }
                    if let pages = book.pages { Text("\(pages) pp") }
                    if owned {
                        Label("In library", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(Theme.sage)
                    }
                }
                .font(Theme.ui(12, .medium))
                .foregroundStyle(Theme.tertiaryText)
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

struct SkeletonRow: View {
    @State private var shimmer = false

    var body: some View {
        HStack(spacing: 14) {
            RoundedRectangle(cornerRadius: 5).frame(width: 56, height: 84)
            VStack(alignment: .leading, spacing: 8) {
                Capsule().frame(width: 180, height: 14)
                Capsule().frame(width: 110, height: 10)
                Capsule().frame(width: 70, height: 10)
            }
            Spacer()
        }
        .foregroundStyle(Color.white.opacity(shimmer ? 0.1 : 0.04))
        .card(padding: 12, radius: 20)
        .onAppear {
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { shimmer = true }
        }
    }
}

// MARK: - Catalogue detail

struct CatalogDetailView: View {
    let catalog: CatalogBook
    var onAdded: (UUID) -> Void

    @Environment(LibraryStore.self) private var library
    @State private var summary: String?
    @State private var loadingSummary = true
    @State private var adding: ReadingStatus?
    @State private var appeared = false

    var body: some View {
        let owned = library.contains(catalog: catalog)
        ScrollView {
            VStack(spacing: 22) {
                RemoteCover(book: catalog, size: "L", cornerRadius: 12)
                    .frame(width: 190)
                    .shadow(color: Theme.amber.opacity(0.25), radius: 40, y: 20)
                    .scaleEffect(appeared ? 1 : 0.9)
                    .opacity(appeared ? 1 : 0)
                    .padding(.top, 10)

                VStack(spacing: 8) {
                    Text(catalog.title)
                        .font(Theme.display(28, .bold))
                        .foregroundStyle(Theme.paper)
                        .multilineTextAlignment(.center)
                    Text(catalog.authorLine)
                        .font(Theme.ui(16, .medium))
                        .foregroundStyle(Theme.amber)
                    let facts = [catalog.year.map { String($0) }, catalog.pages.map { "\($0) pages" }, catalog.publisher].compactMap { $0 }
                    if !facts.isEmpty {
                        Text(facts.joined(separator: "  ·  "))
                            .font(Theme.ui(13))
                            .foregroundStyle(Theme.tertiaryText)
                            .multilineTextAlignment(.center)
                    }
                }
                .staggered(1)

                if let owned {
                    VStack(spacing: 12) {
                        Label("Already in your library", systemImage: "checkmark.seal.fill")
                            .font(Theme.ui(15, .semibold))
                            .foregroundStyle(Theme.sage)
                        Button { onAdded(owned.id) } label: { Label("Open book", systemImage: "arrow.up.right") }
                            .buttonStyle(PrimaryButtonStyle(tint: Theme.sage))
                    }
                    .staggered(2)
                } else {
                    VStack(spacing: 12) {
                        addButton(.wantToRead, title: "Want to Read", symbol: "bookmark.fill", primary: true)
                        HStack(spacing: 12) {
                            addButton(.reading, title: "Reading", symbol: "book.fill", primary: false)
                            addButton(.finished, title: "Read", symbol: "checkmark", primary: false)
                        }
                    }
                    .staggered(2)
                }

                VStack(alignment: .leading, spacing: 12) {
                    Text("About").sectionTitle()
                    if loadingSummary {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(0..<4, id: \.self) { i in
                                Capsule().fill(Color.white.opacity(0.07)).frame(height: 10)
                                    .frame(maxWidth: i == 3 ? 160 : .infinity)
                            }
                        }
                    } else {
                        Text(summary ?? "No description available for this edition.")
                            .font(.system(size: 16, design: .serif))
                            .lineSpacing(5)
                            .foregroundStyle(Theme.paper.opacity(summary == nil ? 0.5 : 0.88))
                            .fixedSize(horizontal: false, vertical: true)
                            .transition(.opacity)
                    }
                }
                .card()
                .staggered(3)

                if !catalog.subjects.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Subjects").sectionTitle()
                        FlowLayout(spacing: 8) {
                            ForEach(catalog.subjects, id: \.self) { TagChip(text: $0, tint: Theme.amber) }
                        }
                    }
                    .card()
                    .staggered(4)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 40)
        }
        .scrollIndicators(.hidden)
        .background(AmbientBackground(tint: Theme.amber))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .onAppear {
            withAnimation(.spring(response: 0.6, dampingFraction: 0.75)) { appeared = true }
        }
        .task {
            let text = await OpenLibrary.summary(for: catalog.id)
            withAnimation(.easeOut) {
                summary = text
                loadingSummary = false
            }
        }
    }

    @ViewBuilder
    private func addButton(_ status: ReadingStatus, title: String, symbol: String, primary: Bool) -> some View {
        let label = HStack(spacing: 8) {
            if adding == status {
                ProgressView().tint(primary ? Theme.ink : Theme.paper)
            } else {
                Image(systemName: symbol)
            }
            Text(title)
        }
        if primary {
            Button { add(status) } label: { label }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(adding != nil)
        } else {
            Button { add(status) } label: { label }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(adding != nil)
        }
    }

    private func add(_ status: ReadingStatus) {
        Haptics.rigid()
        adding = status
        Task {
            var book = Book(title: catalog.title, authors: catalog.authors, status: .wantToRead)
            book.isbn = catalog.isbn
            book.openLibraryKey = catalog.id
            book.pageCount = catalog.pages
            book.publishYear = catalog.year
            book.publisher = catalog.publisher
            book.subjects = catalog.subjects
            book.summary = summary
            if let coverID = catalog.coverID, let data = await OpenLibrary.coverData(id: coverID), let saved = CoverStore.save(data) {
                book.coverFile = saved.file
                book.coverTint = saved.tint
            }
            library.add(book)
            if status != .wantToRead { library.setStatus(book.id, status) }
            Haptics.success()
            adding = nil
            onAdded(book.id)
        }
    }
}
