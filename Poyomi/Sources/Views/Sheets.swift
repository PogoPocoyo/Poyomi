import SwiftUI

// MARK: - Log progress

struct LogProgressSheet: View {
    let bookID: UUID
    var onSaved: (Bool) -> Void = { _ in }

    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var page = 0
    @State private var minutes = 0
    @State private var loaded = false
    @State private var typing = false
    @FocusState private var fieldFocused: Bool

    var body: some View {
        if let book = library.book(bookID) {
            content(book)
                .onAppear {
                    guard !loaded else { return }
                    loaded = true
                    page = book.currentPage
                }
        }
    }

    private func content(_ book: Book) -> some View {
        let total = book.pageCount
        let delta = page - book.currentPage
        let finishing = total.map { page >= $0 && $0 > 0 } ?? false

        return VStack(spacing: 22) {
            Capsule().fill(Color.white.opacity(0.2)).frame(width: 40, height: 5).padding(.top, 10)

            VStack(spacing: 4) {
                Text(book.title)
                    .font(Theme.ui(13, .bold))
                    .textCase(.uppercase)
                    .tracking(1.2)
                    .foregroundStyle(book.tint)
                    .lineLimit(1)
                Text("Where did you get to?")
                    .font(Theme.display(24, .bold))
                    .foregroundStyle(Theme.paper)
            }

            ZStack {
                if typing {
                    TextField("Page", value: $page, format: .number)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.center)
                        .font(.system(size: 76, weight: .bold, design: .serif))
                        .foregroundStyle(Theme.paper)
                        .focused($fieldFocused)
                        .onSubmit { typing = false }
                } else {
                    Text("\(page)")
                        .font(.system(size: 76, weight: .bold, design: .serif))
                        .foregroundStyle(Theme.paper)
                        .contentTransition(.numericText(value: Double(page)))
                        .onTapGesture {
                            typing = true
                            fieldFocused = true
                        }
                }
            }
            .frame(height: 90)
            .overlay(alignment: .bottom) {
                Text(pageCaption(total: total, delta: delta))
                    .font(Theme.ui(14, .semibold))
                    .foregroundStyle(delta > 0 ? book.tint : Theme.secondaryText)
                    .contentTransition(.numericText())
                    .offset(y: 26)
            }
            .padding(.bottom, 18)

            if let total, total > 0 {
                Slider(value: Binding(get: { Double(page) }, set: { newValue in
                    let rounded = Int(newValue.rounded())
                    if rounded != page { page = rounded; Haptics.select() }
                }), in: 0...Double(total))
                .tint(book.tint)
                .padding(.horizontal, 24)
            }

            HStack(spacing: 10) {
                ForEach([-1, 1, 5, 10, 25], id: \.self) { step in
                    Button {
                        Haptics.tap()
                        withAnimation(.snappy) { page = max(0, min(total ?? Int.max, page + step)) }
                    } label: {
                        Text(step > 0 ? "+\(step)" : "\(step)")
                            .font(Theme.ui(15, .bold))
                            .foregroundStyle(Theme.paper)
                            .frame(width: 56, height: 44)
                            .background(Capsule().fill(Color.white.opacity(0.08)))
                            .overlay(Capsule().strokeBorder(Theme.hairline))
                    }
                    .buttonStyle(PressableStyle(scale: 0.88))
                    .buttonRepeatBehavior(.enabled)
                }
            }

            HStack {
                Label("Minutes read", systemImage: "clock")
                    .font(Theme.ui(15, .medium))
                    .foregroundStyle(Theme.secondaryText)
                Spacer()
                Text(minutes == 0 ? "—" : "\(minutes) min")
                    .font(Theme.ui(15, .bold))
                    .foregroundStyle(Theme.paper)
                    .contentTransition(.numericText())
                Stepper("", value: $minutes.animation(.snappy), in: 0...600, step: 5)
                    .labelsHidden()
            }
            .padding(.horizontal, 24)

            Spacer(minLength: 0)

            Button {
                let didFinish = library.logProgress(book.id, toPage: page, duration: TimeInterval(minutes * 60))
                Haptics.success()
                onSaved(didFinish)
                dismiss()
            } label: {
                Label(finishing && book.status != .finished ? "Finish the book" : "Save progress",
                      systemImage: finishing ? "checkmark.seal.fill" : "checkmark")
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(PrimaryButtonStyle(tint: finishing ? Theme.sage : book.tint))
            .padding(.horizontal, 24)
            .padding(.bottom, 12)
            .disabled(delta == 0 && minutes == 0)
            .opacity(delta == 0 && minutes == 0 ? 0.5 : 1)
            .animation(.snappy, value: finishing)
        }
        .frame(maxWidth: .infinity)
        .background(Theme.inkRaised.ignoresSafeArea())
        .presentationDetents([.height(600), .large])
        .presentationCornerRadius(36)
        .presentationDragIndicator(.hidden)
    }
}

private func pageCaption(total: Int?, delta: Int) -> String {
    let change = delta == 0 ? "" : (delta > 0 ? "+\(delta)" : "\(delta)")
    if let total {
        return change.isEmpty ? "of \(total) pages" : "of \(total) pages  ·  \(change)"
    }
    return change.isEmpty ? "tap to type" : "\(change) pages"
}

// MARK: - Note editor

struct NoteEditorSheet: View {
    let bookID: UUID

    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var isQuote = true
    @State private var pageText = ""
    @FocusState private var focused: Bool
    @Namespace private var kind

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 4) {
                    kindButton("Quote", symbol: "quote.opening", value: true)
                    kindButton("Thought", symbol: "lightbulb", value: false)
                }
                .padding(4)
                .glassBackground(Capsule())

                ZStack(alignment: .topLeading) {
                    if text.isEmpty {
                        Text(isQuote ? "A line worth remembering…" : "What's on your mind?")
                            .font(isQuote ? .system(size: 20, design: .serif).italic() : Theme.ui(18))
                            .foregroundStyle(Theme.tertiaryText)
                            .padding(.top, 8)
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                    }
                    TextEditor(text: $text)
                        .font(isQuote ? .system(size: 20, design: .serif).italic() : Theme.ui(18))
                        .foregroundStyle(Theme.paper)
                        .scrollContentBackground(.hidden)
                        .focused($focused)
                }
                .frame(minHeight: 180)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color.white.opacity(0.05)))

                HStack {
                    Label("Page", systemImage: "book.pages")
                        .font(Theme.ui(15, .medium))
                        .foregroundStyle(Theme.secondaryText)
                    TextField("Optional", text: $pageText)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .font(Theme.ui(16, .semibold))
                        .foregroundStyle(Theme.paper)
                }
                .padding(.horizontal, 16)
                .frame(height: 50)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.05)))

                Spacer()
            }
            .padding(20)
            .background(Theme.inkRaised.ignoresSafeArea())
            .navigationTitle(isQuote ? "New Quote" : "New Note")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        library.addNote(BookNote(text: trimmed, page: Int(pageText), isQuote: isQuote), to: bookID)
                        Haptics.success()
                        dismiss()
                    }
                    .fontWeight(.bold)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear { focused = true }
        }
        .presentationDetents([.large])
        .presentationCornerRadius(36)
    }

    private func kindButton(_ title: String, symbol: String, value: Bool) -> some View {
        let selected = isQuote == value
        return Button {
            Haptics.select()
            withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { isQuote = value }
        } label: {
            Label(title, systemImage: symbol)
                .font(Theme.ui(14, .bold))
                .foregroundStyle(selected ? Theme.ink : Theme.paper.opacity(0.75))
                .frame(maxWidth: .infinity)
                .frame(height: 40)
                .background {
                    if selected {
                        Capsule().fill(Theme.amber).matchedGeometryEffect(id: "kind", in: kind)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
