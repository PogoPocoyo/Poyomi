import SwiftUI

/// Everything read in the reader, newest first and grouped by day. Tapping a row resumes where you left off.
/// Opened from the Library's options menu, so it doesn't need a tab of its own.
struct HistoryView: View {
    @Environment(HistoryStore.self) private var history
    @Environment(SourceManager.self) private var sources
    @Environment(AppRouter.self) private var router
    @AppStorage(AppSettings.incognitoKey) private var incognito = false
    @State private var confirmClear = false
    @State private var resuming: HistoryEntry?
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private struct DaySection: Identifiable {
        let day: Date
        var entries: [HistoryEntry]
        var id: Date { day }
    }

    private var filtered: [HistoryEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return history.entries }
        return history.entries.filter { $0.manga.title.localizedCaseInsensitiveContains(trimmed) }
    }

    /// Entries are newest first, so consecutive ones share a day.
    private var sections: [DaySection] {
        let calendar = Calendar.current
        var result: [DaySection] = []
        for entry in filtered {
            let day = calendar.startOfDay(for: entry.date)
            if let last = result.last, last.day == day {
                result[result.count - 1].entries.append(entry)
            } else {
                result.append(DaySection(day: day, entries: [entry]))
            }
        }
        return result
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ScreenHeader(eyebrow: eyebrow, title: "History")
                incognitoCard
                if history.entries.count > 6 {
                    SearchField(prompt: "Search history", text: $query, focus: $searchFocused)
                }
                if history.entries.isEmpty {
                    emptyState
                } else {
                    ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(Format.relativeDay(section.day)).sectionTitle()
                            ForEach(section.entries) { entry in row(entry) }
                        }
                        .staggered(index)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 60)
            .animation(Theme.spring, value: history.entries.map(\.id))
        }
        .scrollIndicators(.hidden)
        .background(Color.black.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Toggle(isOn: $incognito) { Label("Incognito Mode", systemImage: "eyeglasses") }
                    Divider()
                    Button(role: .destructive) { confirmClear = true } label: { Label("Clear History", systemImage: "trash") }
                        .disabled(history.entries.isEmpty)
                } label: {
                    Image(systemName: "ellipsis").foregroundStyle(Theme.paper)
                }
            }
        }
        .confirmationDialog("Clear your reading history?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear History", role: .destructive) { withAnimation(Theme.spring) { history.clear() } }
        } message: {
            Text("Only this list is emptied. Chapters you've read stay marked as read in your library.")
        }
        .fullScreenCover(item: $resuming) { entry in
            ResumeReaderView(entry: entry)
        }
    }

    private var eyebrow: String {
        switch history.entries.count {
        case 0: "Nothing yet"
        case 1: "1 series"
        default: "\(history.entries.count) series"
        }
    }

    // MARK: Incognito

    private var incognitoCard: some View {
        Toggle(isOn: $incognito.animation(Theme.spring)) {
            SettingsRowLabel(symbol: "eyeglasses", title: "Incognito mode",
                             subtitle: incognito ? "On: what you read now isn't saved to History or your progress."
                                                 : "Read without adding to History or changing your progress.",
                             tint: incognito ? Theme.paper : Theme.amber)
        }
        .tint(Theme.amber)
        .card(padding: 14, radius: 20)
    }

    // MARK: Rows

    private func row(_ entry: HistoryEntry) -> some View {
        Button {
            Haptics.tap()
            resuming = entry
        } label: {
            HStack(spacing: 14) {
                SourceCoverView(sourceKey: entry.sourceKey, manga: entry.manga, cornerRadius: 8, shadow: false)
                    .frame(width: 52)
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.manga.title)
                        .font(Theme.ui(15, .semibold))
                        .foregroundStyle(Theme.paper)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(entry.positionLabel)
                        .font(Theme.ui(13, .medium))
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        Text(entry.date, style: .time)
                        if let name = sources.source(entry.sourceKey)?.name {
                            Text("·")
                            Text(name).lineLimit(1)
                        }
                    }
                    .font(Theme.ui(12))
                    .foregroundStyle(Theme.tertiaryText)
                    if let pageCount = entry.pageCount, pageCount > 0, !entry.finishedChapter {
                        ProgressBar(value: Double(entry.page + 1) / Double(pageCount), height: 3)
                            .padding(.top, 2)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "play.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Theme.ink)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Theme.paper))
                    .accessibilityHidden(true)
            }
            .card(padding: 12, radius: 20)
        }
        .buttonStyle(PressableStyle(scale: 0.98))
        .accessibilityHint("Resumes reading")
        .contextMenu {
            Button { resuming = entry } label: { Label("Resume", systemImage: "play.fill") }
            Button { router.push(.series(SeriesRoute(sourceKey: entry.sourceKey, manga: entry.manga))) } label: {
                Label("Open Series", systemImage: "book.closed")
            }
            Divider()
            Button(role: .destructive) {
                withAnimation(Theme.spring) { history.remove(entry.id) }
            } label: { Label("Remove from History", systemImage: "trash") }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(Theme.tertiaryText)
            Text("Nothing read yet")
                .font(Theme.ui(17, .semibold))
                .foregroundStyle(Theme.paper)
            Text("Chapters you open in the reader show up here, so you can jump back in where you stopped.")
                .font(Theme.ui(14))
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 50)
    }
}

/// Opens the reader at a history entry's chapter and page. Uses the chapter list already at hand (the library's,
/// the source's cached details, or the downloads) and only asks the source when none of them has the chapter.
struct ResumeReaderView: View {
    let entry: HistoryEntry

    @Environment(SourceManager.self) private var sources
    @Environment(LibraryStore.self) private var library
    @Environment(DownloadStore.self) private var downloads
    @Environment(\.dismiss) private var dismiss
    @State private var target: (manga: SourceManga, chapters: [SourceChapter], index: Int, page: Int)?
    @State private var failure: String?

    private var book: Book? { library.book(forSeries: entry.sourceKey, mangaKey: entry.manga.key) }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let source = sources.source(entry.sourceKey), let target {
                ReaderView(source: source, manga: target.manga, chapters: target.chapters, startIndex: target.index,
                           startPage: target.page, bookID: book?.id, mode: book?.series?.mode ?? target.manga.suggestedMode)
            } else if let failure {
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle").font(.system(size: 34, weight: .light)).foregroundStyle(Theme.ember)
                    Text(failure)
                        .font(Theme.ui(15))
                        .foregroundStyle(Theme.secondaryText)
                        .multilineTextAlignment(.center)
                    Button("Close") { dismiss() }
                        .buttonStyle(SecondaryButtonStyle())
                        .frame(maxWidth: 200)
                }
                .padding(30)
            } else {
                VStack(spacing: 14) {
                    ProgressView().tint(Theme.amber).scaleEffect(1.3)
                    Text(entry.chapter.displayTitle)
                        .font(Theme.ui(14, .medium))
                        .foregroundStyle(Theme.secondaryText)
                }
            }
        }
        .task { await prepare() }
    }

    private func prepare() async {
        guard target == nil else { return }
        guard let source = sources.source(entry.sourceKey) else {
            failure = "The source for this series isn't installed. Reinstall it from Discover → Sources."
            return
        }
        var manga = book?.series?.manga ?? entry.manga
        let candidates: [[SourceChapter]?] = [
            book?.series?.chapters,
            sources.cachedDetails(entry.sourceKey, entry.manga)?.chapters,
            downloads.downloadedChapters(sourceKey: entry.sourceKey, mangaKey: entry.manga.key),
        ]
        var chapters = candidates.compactMap { $0?.readingOrder }.first { list in list.contains { $0.key == entry.chapter.key } }
        if chapters == nil, let detailed = try? await sources.details(source, manga: entry.manga, refresh: false) {
            manga = detailed.withoutChapters
            chapters = (detailed.chapters ?? []).readingOrder
        }
        // Still missing (the source dropped it, or it's offline): open the saved chapter on its own.
        let key = entry.chapter.key
        var list = [entry.chapter]
        if let chapters, chapters.contains(where: { $0.key == key }) { list = chapters }
        // Keep the exact historical release for the saved page, then follow preferred releases.
        list = ChapterSelection(list, preferences: book?.series?.preferences ?? ChapterPreferences(), pinned: key).chapters
        let point = HistoryLog.resumePoint(for: entry, in: list) ?? (0, 0)
        target = (manga, list, point.index, point.page)
    }
}
