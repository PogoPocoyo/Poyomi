import Charts
import SwiftUI
import UniformTypeIdentifiers

struct InsightsView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(DownloadStore.self) private var downloads
    @Environment(SourceManager.self) private var sources
    @Environment(\.zoomNamespace) private var zoom
    @State private var year = Calendar.current.component(.year, from: Date())
    @State private var chartRevealed = false
    @State private var showImporter = false
    @State private var confirmErase = false
    @State private var showStorage = false
    @State private var importMessage: String?
    /// Progress of reinstalling a backup's sources, shown under "Import backup" while it runs.
    @State private var restoreStatus: String?
    /// Sources and repositories a just-imported backup would add, waiting for the person to confirm.
    @State private var pendingRestore: PendingRestore?

    private var currentYear: Int { Calendar.current.component(.year, from: Date()) }

    var body: some View {
        let finished = library.finishedBooks(in: year)
        let sessions = library.sessions(in: year)
        let pages = sessions.reduce(0) { $0 + $1.pages }
        let minutes = Int(sessions.reduce(0) { $0 + $1.duration } / 60)
        let rated = finished.filter { $0.rating > 0 }
        let averageRating = rated.isEmpty ? 0 : Double(rated.reduce(0) { $0 + $1.rating }) / Double(rated.count)

        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                goalCard(finishedCount: finished.count)
                    .staggered(0)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 14) {
                    StatTile(symbol: "book.pages.fill", value: pages.formatted(), label: "pages read", tint: Theme.amber)
                        .staggered(1)
                    StatTile(symbol: "clock.fill", value: Format.duration(Double(minutes) * 60), label: "time reading", tint: Theme.mist)
                        .staggered(2)
                    StatTile(symbol: "flame.fill", value: "\(library.currentStreak)", label: "day streak", tint: Theme.ember)
                        .staggered(3)
                    StatTile(symbol: "star.fill", value: averageRating > 0 ? String(format: "%.1f", averageRating) : "—", label: "average rating", tint: Theme.sage)
                        .staggered(4)
                }
                monthlyChart
                    .staggered(5)
                statusBreakdown
                    .staggered(6)
                if !finished.isEmpty {
                    finishedShelf(finished)
                        .staggered(7)
                }
                if !library.topAuthors().isEmpty {
                    topAuthors
                        .staggered(8)
                }
                dataSection
                    .staggered(9)
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 130)
        }
        .scrollIndicators(.hidden)
        .onAppear {
            withAnimation(.spring(response: 0.9, dampingFraction: 0.8).delay(0.25)) { chartRevealed = true }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json]) { result in
            handleImport(result)
        }
        .alert("Import", isPresented: Binding(get: { importMessage != nil }, set: { if !$0 { importMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(importMessage ?? "")
        }
        .confirmationDialog(pendingRestore?.plan.title ?? "", isPresented: Binding(get: { pendingRestore != nil }, set: { if !$0 { pendingRestore = nil } }),
                            titleVisibility: .visible, presenting: pendingRestore) { pending in
            Button(pending.plan.sources.isEmpty ? "Add Repositories" : "Reinstall Sources") { restoreSources(pending.result) }
            Button("Not Now", role: .cancel) {}
        } message: { pending in
            Text(pending.plan.message(summary: pending.summary))
        }
        .confirmationDialog("Erase your entire library?", isPresented: $confirmErase, titleVisibility: .visible) {
            Button("Erase Everything", role: .destructive) {
                withAnimation(Theme.spring) { library.eraseEverything() }
                downloads.deleteAll()
            }
        } message: {
            Text("All books, notes, sessions, shelves and downloaded chapters will be permanently deleted. Export a backup first if you might want them back.")
        }
        .sheet(isPresented: $showStorage) { StorageView() }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Your year in books")
                .font(Theme.ui(13, .bold))
                .textCase(.uppercase)
                .tracking(1.6)
                .foregroundStyle(Theme.mist)
            HStack(alignment: .firstTextBaseline) {
                Text("Insights")
                    .font(Theme.display(42, .bold))
                    .foregroundStyle(Theme.paper)
                Spacer()
                HStack(spacing: 4) {
                    yearButton("chevron.left", delta: -1)
                    Text(String(year))
                        .font(Theme.ui(16, .bold))
                        .monospacedDigit()
                        .foregroundStyle(Theme.paper)
                        .contentTransition(.numericText(value: Double(year)))
                        .frame(minWidth: 46)
                    yearButton("chevron.right", delta: 1)
                        .disabled(year >= currentYear)
                        .opacity(year >= currentYear ? 0.3 : 1)
                }
                .padding(4)
                .glassBackground(Capsule())
            }
        }
    }

    private func yearButton(_ symbol: String, delta: Int) -> some View {
        Button {
            Haptics.select()
            chartRevealed = false
            withAnimation(Theme.spring) { year += delta }
            withAnimation(.spring(response: 0.8, dampingFraction: 0.8).delay(0.1)) { chartRevealed = true }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Theme.paper)
                .frame(width: 32, height: 32)
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle(scale: 0.85))
    }

    // MARK: Goal

    private func goalCard(finishedCount: Int) -> some View {
        let goal = library.yearlyGoal
        let progress = min(1, Double(finishedCount) / Double(max(goal, 1)))
        let remaining = max(0, goal - finishedCount)
        return HStack(spacing: 22) {
            ZStack {
                ProgressRing(progress: progress, lineWidth: 13, tint: Theme.amber)
                VStack(spacing: 0) {
                    Text("\(finishedCount)")
                        .font(Theme.display(40, .bold))
                        .foregroundStyle(Theme.paper)
                        .contentTransition(.numericText(value: Double(finishedCount)))
                    Text("of \(goal)")
                        .font(Theme.ui(13, .semibold))
                        .foregroundStyle(Theme.secondaryText)
                        .contentTransition(.numericText(value: Double(goal)))
                }
            }
            .frame(width: 132, height: 132)

            VStack(alignment: .leading, spacing: 10) {
                Text("\(String(year)) goal").sectionTitle()
                Text(remaining == 0 ? "Goal reached. Keep going!" : "\(remaining) \(remaining == 1 ? "book" : "books") to go")
                    .font(Theme.display(20, .semibold))
                    .foregroundStyle(Theme.paper)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.numericText())
                if year == currentYear, remaining > 0, let pace = paceText(finished: finishedCount, goal: goal) {
                    Text(pace)
                        .font(Theme.ui(13))
                        .foregroundStyle(Theme.secondaryText)
                }
                HStack(spacing: 8) {
                    goalStepper("minus", delta: -1)
                    goalStepper("plus", delta: 1)
                }
            }
            Spacer(minLength: 0)
        }
        .card(padding: 20, radius: 30)
        .animation(Theme.spring, value: goal)
    }

    private func paceText(finished: Int, goal: Int) -> String? {
        let calendar = Calendar.current
        guard let dayOfYear = calendar.ordinality(of: .day, in: .year, for: Date()) else { return nil }
        let expected = Double(goal) * Double(dayOfYear) / 365
        let delta = Double(finished) - expected
        if abs(delta) < 0.5 { return "Right on pace" }
        let books = Int(abs(delta).rounded())
        return delta > 0 ? "\(books) ahead of pace" : "\(books) behind pace"
    }

    private func goalStepper(_ symbol: String, delta: Int) -> some View {
        Button {
            Haptics.select()
            library.setGoal(library.yearlyGoal + delta)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Theme.paper)
                .frame(width: 40, height: 32)
                .background(Capsule().fill(Color.white.opacity(0.08)))
        }
        .buttonStyle(PressableStyle(scale: 0.88))
        .buttonRepeatBehavior(.enabled)
    }

    // MARK: Chart

    private var monthlyChart: some View {
        let data = library.pagesByMonth(in: year)
        let best = data.max { $0.pages < $1.pages }
        let currentMonth = Calendar.current.component(.month, from: Date())
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Pages by month").sectionTitle()
                Spacer()
                if let best, best.pages > 0 {
                    Text("Best: \(Calendar.current.shortMonthSymbols[best.month - 1])")
                        .font(Theme.ui(13, .semibold))
                        .foregroundStyle(Theme.amber)
                }
            }
            Chart(data) { item in
                BarMark(x: .value("Month", item.label + String(repeating: "\u{200B}", count: item.month)),
                        y: .value("Pages", chartRevealed ? item.pages : 0),
                        width: .ratio(0.62))
                    .cornerRadius(5)
                    .foregroundStyle(
                        LinearGradient(colors: item.month == currentMonth && year == currentYear ? [Theme.ember, Theme.amber] : [Theme.amber.opacity(0.95), Theme.amber.opacity(0.35)],
                                       startPoint: .top, endPoint: .bottom)
                    )
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { _ in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 4])).foregroundStyle(Theme.hairline)
                    AxisValueLabel().foregroundStyle(Theme.tertiaryText).font(Theme.ui(10))
                }
            }
            .chartXAxis {
                AxisMarks { _ in
                    AxisValueLabel().foregroundStyle(Theme.tertiaryText).font(Theme.ui(10, .semibold))
                }
            }
            .frame(height: 180)
        }
        .card()
    }

    // MARK: Status

    private var statusBreakdown: some View {
        let total = max(1, library.books.count)
        return VStack(alignment: .leading, spacing: 16) {
            Text("Library at a glance").sectionTitle()
            GeometryReader { geo in
                HStack(spacing: 3) {
                    ForEach(ReadingStatus.allCases) { status in
                        let count = library.count(status)
                        if count > 0 {
                            Capsule()
                                .fill(status.color.gradient)
                                .frame(width: max(6, (geo.size.width - 9) * (chartRevealed ? Double(count) / Double(total) : 0.25)))
                        }
                    }
                }
            }
            .frame(height: 14)
            FlowLayout(spacing: 14) {
                ForEach(ReadingStatus.allCases) { status in
                    HStack(spacing: 6) {
                        Circle().fill(status.color).frame(width: 8, height: 8)
                        Text(status.title).font(Theme.ui(13, .medium)).foregroundStyle(Theme.secondaryText)
                        Text("\(library.count(status))").font(Theme.ui(13, .bold)).foregroundStyle(Theme.paper)
                    }
                }
            }
        }
        .card()
    }

    // MARK: Finished

    private func finishedShelf(_ books: [Book]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Finished in \(String(year))").sectionTitle()
            ScrollView(.horizontal) {
                HStack(spacing: -18) {
                    ForEach(Array(books.enumerated()), id: \.element.id) { index, book in
                        NavigationLink(value: Route.book(book.id)) {
                            CoverView(book: book, cornerRadius: 6)
                                .zoomSource(book.id, in: zoom)
                                .frame(width: 78)
                                .rotationEffect(.degrees(index.isMultiple(of: 2) ? -3 : 3))
                        }
                        .buttonStyle(PressableStyle(scale: 0.9))
                        .zIndex(Double(books.count - index))
                    }
                }
                .padding(.vertical, 12)
                .padding(.horizontal, 6)
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
        }
        .card()
    }

    private var topAuthors: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Most-shelved authors").sectionTitle()
            ForEach(Array(library.topAuthors().enumerated()), id: \.offset) { index, author in
                HStack(spacing: 12) {
                    Text("\(index + 1)")
                        .font(Theme.display(18, .bold))
                        .foregroundStyle(index == 0 ? Theme.amber : Theme.tertiaryText)
                        .frame(width: 22)
                    Text(author.name)
                        .font(Theme.ui(15, .medium))
                        .foregroundStyle(Theme.paper)
                    Spacer()
                    Text("\(author.count) \(author.count == 1 ? "book" : "books")")
                        .font(Theme.ui(13))
                        .foregroundStyle(Theme.secondaryText)
                }
            }
        }
        .card()
    }

    // MARK: Data

    private var dataSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Your data").sectionTitle()
                .padding(.bottom, 8)
            // Captured here on the main actor; the export itself is written off it.
            ShareLink(item: LibraryExport(snapshot: library.snapshot, repositories: sources.repositories,
                                          sources: sources.installed.map { BackupSource($0) }),
                      preview: SharePreview("Poyomi Library Backup", image: Image(systemName: "books.vertical"))) {
                dataRow(symbol: "square.and.arrow.up", title: "Export backup", subtitle: "Books, progress, covers and sources as JSON")
            }
            Divider().overlay(Theme.hairline)
            Button { showImporter = true } label: {
                dataRow(symbol: "square.and.arrow.down", title: "Import backup",
                        subtitle: restoreStatus ?? "Merge a Poyomi backup into this library")
            }
            .disabled(restoreStatus != nil)
            Divider().overlay(Theme.hairline)
            Button { showStorage = true } label: {
                dataRow(symbol: "internaldrive", title: "Storage",
                        subtitle: downloads.totalBytes > 0 ? "\(Format.bytes(downloads.totalBytes)) of downloaded chapters" : "Downloaded chapters and image cache")
            }
            Divider().overlay(Theme.hairline)
            Button {
                Haptics.soft()
                withAnimation(Theme.spring) { library.loadSamples() }
            } label: {
                dataRow(symbol: "sparkles", title: "Add sample books", subtitle: "A dozen titles to explore Poyomi")
            }
            Divider().overlay(Theme.hairline)
            Button { confirmErase = true } label: {
                dataRow(symbol: "trash", title: "Erase library", subtitle: "Start over from scratch", destructive: true)
            }
        }
        .buttonStyle(PressableStyle(scale: 0.98))
        .card()
    }

    private func dataRow(symbol: String, title: String, subtitle: String, destructive: Bool = false) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(destructive ? Theme.ember : Theme.amber)
                .frame(width: 36, height: 36)
                .background(Circle().fill((destructive ? Theme.ember : Theme.amber).opacity(0.12)))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Theme.ui(15, .semibold)).foregroundStyle(destructive ? Theme.ember : Theme.paper)
                Text(subtitle).font(Theme.ui(12)).foregroundStyle(Theme.tertiaryText)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.tertiaryText)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }

    private func handleImport(_ result: Result<URL, Error>) {
        switch result {
        case .failure(let error):
            importMessage = error.localizedDescription
        case .success(let url):
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                let result = try library.importBackup(data)
                let plan = SourceRestorePlan(result, installedKeys: Set(sources.installed.map(\.key)),
                                             knownRepositories: sources.repositories)
                Haptics.success()
                if plan.isEmpty {
                    importMessage = result.summary(reinstalling: 0)
                } else {
                    // The library is already imported; only installing sources waits for a yes.
                    pendingRestore = PendingRestore(result: result, plan: plan, summary: result.summary(reinstalling: 0))
                }
            } catch {
                Haptics.warning()
                importMessage = "That file isn't a Poyomi backup."
            }
        }
    }

    /// Adds the backup's repositories and reinstalls its sources after the library import, which is already applied,
    /// so a failure here only affects sources.
    private func restoreSources(_ result: BackupImportResult) {
        Task { @MainActor in
            let restored = await sources.restore(repositories: result.repositories, sources: result.sources) { done, total in
                restoreStatus = done < total ? "Reinstalling sources… \(done + 1) of \(total)" : "Finishing up…"
            }
            restoreStatus = nil
            if !restored.failed.isEmpty {
                Haptics.warning()
                importMessage = "Couldn't reinstall \(restored.failed.joined(separator: ", ")). You can add them again from the source list."
            } else if !restored.installed.isEmpty {
                importMessage = "Reinstalled \(restored.installed.count) \(restored.installed.count == 1 ? "source" : "sources")."
            }
        }
    }
}

private struct PendingRestore {
    let result: BackupImportResult
    let plan: SourceRestorePlan
    let summary: String
}

struct StatTile: View {
    let symbol: String
    let value: String
    let label: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 34, height: 34)
                .background(Circle().fill(tint.opacity(0.14)))
            Text(value)
                .font(Theme.display(26, .bold))
                .foregroundStyle(Theme.paper)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .contentTransition(.numericText())
            Text(label)
                .font(Theme.ui(13, .medium))
                .foregroundStyle(Theme.secondaryText)
        }
        .card(padding: 16, radius: 24)
    }
}

/// Transferable wrapper so ShareLink can export a backup file.
struct LibraryExport: Transferable {
    let snapshot: LibrarySnapshot
    let repositories: [String]
    let sources: [BackupSource]

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .json) { export in
            var covers: [String: Data] = [:]
            for book in export.snapshot.books {
                if let file = book.coverFile, let data = CoverStore.data(named: file) { covers[file] = data }
            }
            let backup = LibraryBackup(library: export.snapshot, covers: covers,
                                       repositories: export.repositories, sources: export.sources)
            let stamp = Date().formatted(.iso8601.year().month().day())
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("Poyomi Backup \(stamp).json")
            let data = try JSONEncoder.poyomi.encode(backup)
            try data.write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
    }
}
