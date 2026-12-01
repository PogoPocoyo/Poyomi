import SwiftUI
import UIKit

struct BookDetailView: View {
    let bookID: UUID

    @Environment(LibraryStore.self) private var library
    @Environment(DownloadStore.self) private var downloads
    @Environment(\.dismiss) private var dismiss
    @Environment(\.poyomiReduceMotion) private var reduceMotion
    @State private var tilt: CGSize = .zero
    @State private var summaryExpanded = false
    @State private var showLog = false
    @State private var showSession = false
    @State private var showEditor = false
    @State private var showNoteEditor = false
    @State private var showNewShelf = false
    @State private var newShelfName = ""
    @State private var confirmDelete = false
    @State private var confettiTrigger = 0
    @State private var heroAppeared = false
    @Namespace private var statusNamespace

    var body: some View {
        Group {
            if let book = library.book(bookID) {
                content(book)
            } else {
                Theme.ink.ignoresSafeArea()
                    .onAppear { dismiss() }
            }
        }
    }

    // MARK: Layout

    private func content(_ book: Book) -> some View {
        ScrollView {
            VStack(spacing: 26) {
                hero(book)
                titleBlock(book)
                statusPicker(book)
                if book.status == .reading || (book.status == .abandoned && book.currentPage > 0) {
                    progressCard(book)
                        .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.92, anchor: .top)),
                                                removal: .opacity.combined(with: .scale(scale: 0.96, anchor: .top))))
                }
                if book.status == .finished || book.rating > 0 {
                    ratingCard(book)
                        .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .top)))
                }
                if let summary = book.summary, !summary.isEmpty {
                    summaryCard(summary)
                }
                if !book.subjects.isEmpty {
                    subjectsCard(book)
                }
                shelvesCard(book)
                notesCard(book)
                if !book.sessions.isEmpty {
                    sessionsCard(book)
                }
                detailsCard(book)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 60)
            .animation(.spring(response: 0.5, dampingFraction: 0.82), value: book.status)
        }
        .scrollIndicators(.hidden)
        .background { backdrop(book) }
        .overlay(alignment: .top) { ConfettiBurst(trigger: confettiTrigger).padding(.top, 220) }
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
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
                Menu {
                    Button { showEditor = true } label: { Label("Edit Details", systemImage: "pencil") }
                    if book.isbn != nil || book.coverFile == nil {
                        Button {
                            Task { await library.fetchMissingCovers() }
                        } label: { Label("Find Cover", systemImage: "photo.badge.arrow.down") }
                    }
                    Divider()
                    Button(role: .destructive) { confirmDelete = true } label: { Label("Remove from Library", systemImage: "trash") }
                } label: {
                    Image(systemName: "ellipsis")
                        .foregroundStyle(Theme.paper)
                }
            }
        }
        .sheet(isPresented: $showLog) {
            LogProgressSheet(bookID: book.id) { finished in if finished { celebrate() } }
        }
        .fullScreenCover(isPresented: $showSession) {
            ReadingSessionView(bookID: book.id) { finished in if finished { celebrate() } }
        }
        .sheet(isPresented: $showEditor) {
            BookEditorView(mode: .edit(book.id))
        }
        .sheet(isPresented: $showNoteEditor) {
            NoteEditorSheet(bookID: book.id)
        }
        .alert("New Shelf", isPresented: $showNewShelf) {
            TextField("Name", text: $newShelfName)
            Button("Cancel", role: .cancel) { newShelfName = "" }
            Button("Create") {
                let name = newShelfName.trimmingCharacters(in: .whitespaces)
                if !name.isEmpty {
                    let shelf = library.addShelf(named: name)
                    library.toggle(shelf.id, for: book.id)
                }
                newShelfName = ""
            }
        }
        .confirmationDialog("Remove “\(book.title)”?", isPresented: $confirmDelete, titleVisibility: .visible) {
            if downloads.usage(for: book).chapters > 0 {
                Button("Remove and Delete Downloads", role: .destructive) { remove(book, deletingDownloads: true) }
                Button("Remove, Keep Downloads", role: .destructive) { remove(book, deletingDownloads: false) }
            } else {
                Button("Remove from Library", role: .destructive) { remove(book, deletingDownloads: false) }
            }
        } message: {
            Text(downloads.removalMessage(for: book, base: "Its notes and reading history will be deleted too."))
        }
    }

    private func remove(_ book: Book, deletingDownloads: Bool) {
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            if deletingDownloads { downloads.deleteDownloads(for: book) }
            library.delete(book.id)
        }
    }

    private func celebrate() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            Haptics.success()
            confettiTrigger += 1
        }
    }

    // MARK: Backdrop

    private func backdrop(_ book: Book) -> some View {
        ZStack(alignment: .top) {
            Theme.ink
            if let file = book.coverFile, let image = CoverStore.image(named: file) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(height: 520)
                    .frame(maxWidth: .infinity)
                    .clipped()
                    .blur(radius: 60)
                    .opacity(0.55)
                    .mask(LinearGradient(colors: [.black, .black.opacity(0.6), .clear], startPoint: .top, endPoint: .bottom))
            }
            RadialGradient(colors: [book.tint.opacity(0.45), .clear], center: .top, startRadius: 10, endRadius: 460)
                .frame(height: 640)
            LinearGradient(colors: [.clear, Theme.ink.opacity(0.4)], startPoint: .top, endPoint: .bottom)
        }
        .ignoresSafeArea()
    }

    // MARK: Hero

    private func hero(_ book: Book) -> some View {
        CoverView(book: book, cornerRadius: 12, shadow: false)
            .frame(width: 196)
            .overlay {
                // Glare that slides across the cover as it tilts.
                LinearGradient(colors: [.white.opacity(0), .white.opacity(0.28), .white.opacity(0)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                    .offset(x: tilt.width * 2.2, y: tilt.height * 2.2)
                    .blendMode(.plusLighter)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .opacity(tilt == .zero ? 0 : 1)
                    .allowsHitTesting(false)
            }
            .rotation3DEffect(.degrees(Double(tilt.width) / 4.5), axis: (x: 0, y: 1, z: 0), perspective: 0.45)
            .rotation3DEffect(.degrees(Double(-tilt.height) / 4.5), axis: (x: 1, y: 0, z: 0), perspective: 0.45)
            .shadow(color: book.tint.opacity(0.55), radius: 40, x: -tilt.width * 0.4, y: 24 - tilt.height * 0.3)
            .shadow(color: .black.opacity(0.5), radius: 16, x: -tilt.width * 0.2, y: 14)
            .scaleEffect(heroAppeared || reduceMotion ? 1 : 0.92)
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        // The cover stays flat when motion is reduced.
                        guard !reduceMotion else { return }
                        withAnimation(.interactiveSpring(response: 0.25, dampingFraction: 0.75)) {
                            tilt = CGSize(width: max(-70, min(70, value.translation.width)),
                                          height: max(-70, min(70, value.translation.height)))
                        }
                    }
                    .onEnded { _ in
                        withAnimation(.spring(response: 0.6, dampingFraction: 0.45)) { tilt = .zero }
                    }
            )
            .padding(.top, 20)
            .onAppear {
                withAnimation(.spring(response: 0.7, dampingFraction: 0.7)) { heroAppeared = true }
            }
            .accessibilityHidden(true)
    }

    private func titleBlock(_ book: Book) -> some View {
        VStack(spacing: 8) {
            Text(book.title)
                .font(Theme.display(30, .bold))
                .foregroundStyle(Theme.paper)
                .multilineTextAlignment(.center)
            Text(book.authorLine)
                .font(Theme.ui(17, .medium))
                .foregroundStyle(book.tint)
                .multilineTextAlignment(.center)
            let facts = [book.publishYear.map { String($0) }, book.pageCount.map { "\($0) pages" }, book.publisher]
                .compactMap { $0 }
            if !facts.isEmpty {
                Text(facts.joined(separator: "  ·  "))
                    .font(Theme.ui(13))
                    .foregroundStyle(Theme.tertiaryText)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .staggered(1)
    }

    // MARK: Status

    private func statusPicker(_ book: Book) -> some View {
        HStack(spacing: 2) {
            ForEach(ReadingStatus.allCases) { status in
                let selected = book.status == status
                Button {
                    guard !selected else { return }
                    let finished = withAnimation(.spring(response: 0.45, dampingFraction: 0.78)) {
                        library.setStatus(book.id, status)
                    }
                    if finished { celebrate() } else { Haptics.select() }
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: status.symbol)
                            .font(.system(size: 15, weight: .semibold))
                            .symbolEffect(.bounce, value: selected)
                        Text(status.shortTitle)
                            .font(Theme.ui(12, .bold))
                    }
                    .foregroundStyle(selected ? Theme.ink : Theme.paper.opacity(0.7))
                    .frame(maxWidth: .infinity)
                    .frame(height: 58)
                    .background {
                        if selected {
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .fill(status.color.gradient)
                                .shadow(color: status.color.opacity(0.45), radius: 10, y: 4)
                                .matchedGeometryEffect(id: "status", in: statusNamespace)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle(scale: 0.92))
                .accessibilityLabel(status.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(5)
        .glassBackground(RoundedRectangle(cornerRadius: 25, style: .continuous))
        .staggered(2)
    }

    // MARK: Progress

    private func progressCard(_ book: Book) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 18) {
                ZStack {
                    ProgressRing(progress: book.progress, lineWidth: 8, tint: book.tint)
                    Text("\(Int((book.progress * 100).rounded()))%")
                        .font(Theme.display(20, .bold))
                        .foregroundStyle(Theme.paper)
                        .contentTransition(.numericText(value: book.progress))
                }
                .frame(width: 86, height: 86)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Progress").sectionTitle()
                    if let total = book.pageCount {
                        Text("Page \(book.currentPage) of \(total)")
                            .font(Theme.display(20, .semibold))
                            .foregroundStyle(Theme.paper)
                            .contentTransition(.numericText(value: Double(book.currentPage)))
                        if let minutes = book.minutesRemainingEstimate {
                            Text("About \(Format.duration(Double(minutes) * 60)) left at your pace")
                                .font(Theme.ui(13))
                                .foregroundStyle(Theme.secondaryText)
                        } else if let remaining = book.pagesRemaining {
                            Text("\(remaining) pages to go")
                                .font(Theme.ui(13))
                                .foregroundStyle(Theme.secondaryText)
                        }
                    } else {
                        Text("Page \(book.currentPage)")
                            .font(Theme.display(20, .semibold))
                            .foregroundStyle(Theme.paper)
                        Button("Add a page count") { showEditor = true }
                            .font(Theme.ui(13, .semibold))
                    }
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 12) {
                Button { Haptics.tap(); showLog = true } label: { Label("Log pages", systemImage: "plus.forwardslash.minus") }
                    .buttonStyle(SecondaryButtonStyle())
                Button { Haptics.rigid(); showSession = true } label: { Label("Session", systemImage: "timer") }
                    .buttonStyle(PrimaryButtonStyle(tint: book.tint))
            }
        }
        .card(padding: 20, radius: 28)
    }

    private func ratingCard(_ book: Book) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Your rating").sectionTitle()
                Spacer()
                if let finished = book.dateFinished, book.status == .finished {
                    Text("Finished \(Format.relativeDay(finished))")
                        .font(Theme.ui(12, .medium))
                        .foregroundStyle(Theme.tertiaryText)
                }
            }
            RatingView(rating: book.rating, size: 30) { value in
                withAnimation(Theme.bouncy) { library.update(book.id) { $0.rating = value } }
            }
            .frame(maxWidth: .infinity)
        }
        .card()
    }

    private func summaryCard(_ summary: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("About").sectionTitle()
            Text(summary)
                .font(.system(size: 16, design: .serif))
                .lineSpacing(5)
                .foregroundStyle(Theme.paper.opacity(0.88))
                .lineLimit(summaryExpanded ? nil : 5)
                .fixedSize(horizontal: false, vertical: true)
            if summary.count > 260 {
                Button {
                    withAnimation(.spring(response: 0.5, dampingFraction: 0.85)) { summaryExpanded.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Text(summaryExpanded ? "Less" : "More")
                        Image(systemName: "chevron.down")
                            .rotationEffect(.degrees(summaryExpanded ? 180 : 0))
                    }
                    .font(Theme.ui(14, .semibold))
                    .foregroundStyle(Theme.amber)
                }
            }
        }
        .card()
    }

    private func subjectsCard(_ book: Book) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Subjects").sectionTitle()
            FlowLayout(spacing: 8) {
                ForEach(book.subjects, id: \.self) { subject in
                    TagChip(text: subject, tint: book.tint)
                }
            }
        }
        .card()
    }

    private func shelvesCard(_ book: Book) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Shelves").sectionTitle()
            FlowLayout(spacing: 8) {
                ForEach(library.shelves) { shelf in
                    let member = book.shelfIDs.contains(shelf.id)
                    Button {
                        Haptics.select()
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.7)) { library.toggle(shelf.id, for: book.id) }
                    } label: {
                        TagChip(text: shelf.name, symbol: member ? "checkmark" : shelf.symbol, tint: shelf.color, filled: member)
                    }
                    .buttonStyle(PressableStyle(scale: 0.9))
                }
                Button { showNewShelf = true } label: {
                    TagChip(text: "New shelf", symbol: "plus", tint: Theme.secondaryText)
                }
                .buttonStyle(PressableStyle(scale: 0.9))
            }
        }
        .card()
    }

    // MARK: Notes

    private func notesCard(_ book: Book) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Notes & quotes").sectionTitle()
                Spacer()
                Button { Haptics.tap(); showNoteEditor = true } label: {
                    Label("Add", systemImage: "plus")
                        .font(Theme.ui(13, .bold))
                        .foregroundStyle(Theme.ink)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Theme.amber))
                }
                .buttonStyle(PressableStyle(scale: 0.9))
            }
            if book.notes.isEmpty {
                Text("Capture a line you loved or a thought worth keeping.")
                    .font(Theme.ui(14))
                    .foregroundStyle(Theme.tertiaryText)
            } else {
                ForEach(book.notes) { note in
                    NoteCard(note: note, tint: book.tint)
                        .contextMenu {
                            Button { UIPasteboard.general.string = note.text } label: { Label("Copy", systemImage: "doc.on.doc") }
                            Button(role: .destructive) {
                                withAnimation(Theme.spring) { library.deleteNote(note.id, from: book.id) }
                            } label: { Label("Delete", systemImage: "trash") }
                        }
                        .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity), removal: .scale.combined(with: .opacity)))
                }
            }
        }
        .card()
        .animation(Theme.spring, value: book.notes)
    }

    private func sessionsCard(_ book: Book) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Reading log").sectionTitle()
                Spacer()
                Text("\(book.sessions.count) sessions · \(Format.duration(book.totalReadingTime))")
                    .font(Theme.ui(12, .medium))
                    .foregroundStyle(Theme.tertiaryText)
            }
            ForEach(book.sessions.sorted { $0.date > $1.date }.prefix(8)) { session in
                HStack(spacing: 12) {
                    Circle()
                        .fill(book.tint)
                        .frame(width: 8, height: 8)
                        .shadow(color: book.tint, radius: 4)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(session.pages > 0 ? "Pages \(session.startPage)–\(session.endPage)" : "Reading session")
                            .font(Theme.ui(14, .semibold))
                            .foregroundStyle(Theme.paper)
                        Text(Format.relativeDay(session.date))
                            .font(Theme.ui(12))
                            .foregroundStyle(Theme.tertiaryText)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("+\(session.pages)")
                            .font(Theme.ui(14, .bold))
                            .foregroundStyle(book.tint)
                        if session.duration > 0 {
                            Text(Format.duration(session.duration))
                                .font(Theme.ui(12))
                                .foregroundStyle(Theme.tertiaryText)
                        }
                    }
                }
                .padding(.vertical, 4)
                .contextMenu {
                    Button(role: .destructive) {
                        withAnimation(Theme.spring) { library.deleteSession(session.id, from: book.id) }
                    } label: { Label("Delete Entry", systemImage: "trash") }
                }
            }
        }
        .card()
    }

    private func detailsCard(_ book: Book) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Details").sectionTitle()
            detailRow("Added", Format.shortDate.string(from: book.dateAdded))
            if let started = book.dateStarted { detailRow("Started", Format.shortDate.string(from: started)) }
            if let finished = book.dateFinished { detailRow("Finished", Format.shortDate.string(from: finished)) }
            if let isbn = book.isbn { detailRow("ISBN", isbn) }
            if let publisher = book.publisher { detailRow("Publisher", publisher) }
        }
        .card()
    }

    private func detailRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).font(Theme.ui(14)).foregroundStyle(Theme.secondaryText)
            Spacer()
            Text(value).font(Theme.ui(14, .medium)).foregroundStyle(Theme.paper).textSelection(.enabled)
        }
    }
}

struct NoteCard: View {
    let note: BookNote
    let tint: Color

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Capsule()
                .fill(note.isQuote ? tint : Theme.mist)
                .frame(width: 3)
            VStack(alignment: .leading, spacing: 8) {
                if note.isQuote {
                    Text("“\(note.text)”")
                        .font(.system(size: 17, weight: .regular, design: .serif))
                        .italic()
                        .foregroundStyle(Theme.paper)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(note.text)
                        .font(Theme.ui(15))
                        .foregroundStyle(Theme.paper.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 6) {
                    Image(systemName: note.isQuote ? "quote.opening" : "lightbulb")
                    if let page = note.page { Text("p. \(page)") }
                    Text("·")
                    Text(Format.relativeDay(note.date))
                }
                .font(Theme.ui(11, .semibold))
                .foregroundStyle(Theme.tertiaryText)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white.opacity(0.04)))
    }
}
