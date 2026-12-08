import SwiftUI

/// How the search sheet opens: a prefilled query, and whether to start typing right away.
struct SearchRequest: Identifiable, Equatable {
    let id = UUID()
    var query = ""
    /// Tags to narrow the search to, e.g. a genre tapped on a series page.
    var tags: [String] = []
    /// Puts the cursor in the field, for the tab bar button. Off when a query is prefilled, so results stay visible.
    var focus = true
}

/// One search surface for the whole app, opened from the tab bar: every installed source at once, one row per title.
struct SearchSheet: View {
    let request: SearchRequest
    /// Closes the sheet and opens a series or book on the app's navigation stack.
    var onOpen: (Route) -> Void

    @Environment(SourceManager.self) private var sources
    @Environment(\.dismiss) private var dismiss
    @Environment(\.poyomiReduceMotion) private var reduceMotion
    @State private var query: String
    @State private var model = GlobalSearchModel()
    @FocusState private var searchFocused: Bool

    init(request: SearchRequest, onOpen: @escaping (Route) -> Void) {
        self.request = request
        self.onOpen = onOpen
        _query = State(initialValue: request.query)
        _model = State(initialValue: GlobalSearchModel(tags: TagSelection(included: request.tags)))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    SearchField(prompt: "Search your sources", text: $query, tint: Theme.ember, isLoading: model.isSearching,
                                focus: $searchFocused, onSubmit: { model.submit(query, sources: sources) },
                                onClear: { searchFocused = true })
                    CircleIconButton(symbol: "xmark", size: 44) { dismiss() }
                        .accessibilityLabel("Close")
                }
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 4)

                ScrollView {
                    GlobalSearchResults(model: model, query: $query, onOpen: onOpen, onResultTap: { searchFocused = false })
                        .padding(.horizontal, 20)
                        .padding(.top, 14)
                        .padding(.bottom, 40)
                }
                .scrollIndicators(.hidden)
                .scrollDismissesKeyboard(.immediately)
            }
            .background(AmbientBackground(tint: Theme.ember))
            // The sheet draws its own close button.
            .toolbar(.hidden, for: .navigationBar)
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(36)
        .presentationBackground(Theme.ink)
        .onAppear(perform: focusIfWanted)
    }

    /// The keyboard comes up once the sheet has settled; straight away when motion is reduced (nothing is moving).
    private func focusIfWanted() {
        guard request.focus, query.isEmpty, request.tags.isEmpty else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + (reduceMotion ? 0.05 : 0.35)) { searchFocused = true }
    }
}
