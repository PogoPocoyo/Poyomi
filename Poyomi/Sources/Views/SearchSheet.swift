import SwiftUI

/// What the search sheet searches: installed manga sources, or Open Library to add a book.
enum SearchScope: String, CaseIterable, Identifiable {
    case sources, books

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sources: "Sources"
        case .books: "Books"
        }
    }

    var symbol: String {
        switch self {
        case .sources: "square.stack.3d.up.fill"
        case .books: "book.closed.fill"
        }
    }

    var tint: Color {
        switch self {
        case .sources: Theme.ember
        case .books: Theme.amber
        }
    }

    var prompt: String {
        switch self {
        case .sources: "Search all sources"
        case .books: "Title, author or ISBN"
        }
    }
}

/// How the search sheet opens: which tab, a prefilled query, and whether to start scanning or typing right away.
struct SearchRequest: Identifiable, Equatable {
    let id = UUID()
    var scope: SearchScope
    var query = ""
    /// Opens the barcode scanner at once (Books).
    var scan = false
    /// Puts the cursor in the field, for the tab bar button. Off when a query is prefilled, so results stay visible.
    var focus = true
}

/// One search surface for the whole app, opened from the tab bar: every installed source at once, or a book to add.
/// The query is shared, so switching tabs searches the same text in the other place.
struct SearchSheet: View {
    let request: SearchRequest
    /// Closes the sheet and opens a series, book or source results page on the app's navigation stack.
    var onOpen: (Route) -> Void

    @Environment(SourceManager.self) private var sources
    @Environment(\.dismiss) private var dismiss
    @Environment(\.poyomiReduceMotion) private var reduceMotion
    @State private var scope: SearchScope
    @State private var query: String
    @State private var model = GlobalSearchModel()
    @State private var bookPhase: BookSearchContent.Phase = .idle
    @State private var scanRequested: Bool
    @FocusState private var searchFocused: Bool
    @Namespace private var segment

    init(request: SearchRequest, onOpen: @escaping (Route) -> Void) {
        self.request = request
        self.onOpen = onOpen
        _scope = State(initialValue: request.scope)
        _query = State(initialValue: request.query)
        _scanRequested = State(initialValue: request.scan)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                VStack(spacing: 12) {
                    HStack(spacing: 10) {
                        scopePicker
                        CircleIconButton(symbol: "xmark", size: 44) { dismiss() }
                            .accessibilityLabel("Close")
                    }
                    field
                }
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 4)

                ScrollView {
                    results
                        .padding(.top, 14)
                        .padding(.bottom, 40)
                }
                .scrollIndicators(.hidden)
                .scrollDismissesKeyboard(.immediately)
            }
            .background(AmbientBackground(tint: scope.tint))
            // The sheet draws its own close button; pushed pages (a catalogue book) show the bar for their back button.
            .toolbar(.hidden, for: .navigationBar)
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(36)
        .presentationBackground(Theme.ink)
        .onAppear(perform: focusIfWanted)
    }

    // MARK: Parts

    private var scopePicker: some View {
        HStack(spacing: 4) {
            ForEach(SearchScope.allCases) { item in
                let selected = item == scope
                Button {
                    select(item)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: item.symbol)
                            .font(.system(size: 12, weight: .bold))
                        Text(item.title)
                            .font(Theme.ui(14, .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(selected ? Theme.ink : Theme.paper.opacity(0.75))
                    .frame(maxWidth: .infinity)
                    .frame(height: 36)
                    .background {
                        if selected {
                            Capsule()
                                .fill(Theme.paper)
                                .matchedGeometryEffect(id: "scope", in: segment)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(4)
        .glassBackground(Capsule())
    }

    private var field: some View {
        SearchField(prompt: scope.prompt, text: $query, tint: scope.tint, isLoading: isLoading, focus: $searchFocused,
                    onSubmit: {
                        if scope == .sources { model.submit(query, sources: sources) }
                    },
                    onClear: { searchFocused = true })
    }

    @ViewBuilder
    private var results: some View {
        switch scope {
        case .sources:
            GlobalSearchResults(model: model, query: $query, onOpen: onOpen)
                .transition(.opacity)
        case .books:
            BookSearchContent(query: $query, phase: $bookPhase, focus: $searchFocused, scanRequested: $scanRequested,
                              onAdded: { id in onOpen(.book(id)) })
                .padding(.horizontal, 20)
                .transition(.opacity)
        }
    }

    private var isLoading: Bool {
        switch scope {
        case .sources: model.isSearching
        case .books: bookPhase == .loading
        }
    }

    // MARK: Actions

    private func select(_ item: SearchScope) {
        guard item != scope else { return }
        Haptics.select()
        withAnimation(reduceMotion ? Theme.fade : .spring(response: 0.4, dampingFraction: 0.82)) { scope = item }
    }

    /// The keyboard comes up once the sheet has settled; straight away when motion is reduced (nothing is moving).
    private func focusIfWanted() {
        guard request.focus, !request.scan, query.isEmpty else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + (reduceMotion ? 0.05 : 0.35)) { searchFocused = true }
    }
}
