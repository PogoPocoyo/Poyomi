import SwiftUI

/// The reading desk: books in progress, quick logging and the week at a glance.
struct DeskView: View {
    /// Opens the source search sheet from the empty state.
    var onSearch: () -> Void

    @Environment(LibraryStore.self) private var library
    @Environment(\.zoomNamespace) private var zoom
    @State private var focusedID: UUID?
    @State private var logBook: Book?
    @State private var sessionBook: Book?
    @State private var confettiTrigger = 0

    private var reading: [Book] { library.reading }

    private var focused: Book? {
        reading.first { $0.id == focusedID } ?? reading.first
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                    .padding(.horizontal, 20)

                if reading.isEmpty {
                    emptyDesk
                        .padding(.horizontal, 20)
                } else {
                    carousel
                    if let focused {
                        focusPanel(focused)
                            .padding(.horizontal, 20)
                    }
                }

                weekStrip
                    .padding(.horizontal, 20)

                if !library.upNext.isEmpty {
                    upNext
                }
            }
            .reportsScrollFade()
            .padding(.top, 8)
            .padding(.bottom, 130)
        }
        .scrollIndicators(.hidden)
        .highlightsBook(focused)
        .overlay(alignment: .top) { ConfettiBurst(trigger: confettiTrigger).padding(.top, 260) }
        .sheet(item: $logBook) { book in
            LogProgressSheet(bookID: book.id) { finished in
                if finished { celebrate() }
            }
        }
        .fullScreenCover(item: $sessionBook) { book in
            ReadingSessionView(bookID: book.id) { finished in
                if finished { celebrate() }
            }
        }
    }

    private func celebrate() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            Haptics.success()
            confettiTrigger += 1
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(Date.now.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                .font(Theme.ui(13, .bold))
                .textCase(.uppercase)
                .tracking(1.6)
                .foregroundStyle(Theme.amber)
            Text("Reading Desk")
                .font(Theme.display(42, .bold))
                .foregroundStyle(Theme.paper)
            let streak = library.currentStreak
            HStack(spacing: 6) {
                Image(systemName: streak > 0 ? "flame.fill" : "flame")
                    .foregroundStyle(streak > 0 ? Theme.ember : Theme.tertiaryText)
                    .symbolEffect(.pulse, isActive: streak > 0)
                Text(streak > 0 ? "\(streak)-day reading streak" : "Read a few pages to start a streak")
            }
            .font(Theme.ui(14, .medium))
            .foregroundStyle(Theme.secondaryText)
        }
    }

    // MARK: Carousel

    private var carousel: some View {
        GeometryReader { geo in
            let cardWidth: CGFloat = min(190, geo.size.width * 0.5)
            let margin = max(0, (geo.size.width - cardWidth) / 2)
            ZStack {
                if let focused {
                    Circle()
                        .fill(focused.tint.opacity(0.45))
                        .frame(width: cardWidth * 1.4, height: cardWidth * 1.4)
                        .blur(radius: 70)
                        .animation(.easeInOut(duration: 0.8), value: focused.id)
                }
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 0) {
                        ForEach(reading) { book in
                            NavigationLink(value: Route.book(book.id)) {
                                CoverView(book: book, cornerRadius: 12)
                                    .zoomSource(book.id, in: zoom)
                                    .frame(width: cardWidth)
                                    .padding(.horizontal, 10)
                            }
                            .buttonStyle(PressableStyle(scale: 0.96))
                            .motionScrollTransition(axis: .horizontal) { content, phase in
                                content
                                    .rotation3DEffect(.degrees(phase.value * -38), axis: (x: 0, y: 1, z: 0), anchor: phase.value < 0 ? .trailing : .leading, perspective: 0.55)
                                    .scaleEffect(1 - abs(phase.value) * 0.16)
                                    .opacity(1 - abs(phase.value) * 0.45)
                                    .offset(y: abs(phase.value) * 18)
                            }
                            .id(book.id)
                        }
                    }
                    .scrollTargetLayout()
                }
                .contentMargins(.horizontal, margin - 10, for: .scrollContent)
                .scrollTargetBehavior(.viewAligned)
                .scrollPosition(id: $focusedID)
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .frame(height: 295)
        .onChange(of: focusedID) { _, _ in Haptics.select() }
    }

    // MARK: Focus panel

    private func focusPanel(_ book: Book) -> some View {
        VStack(spacing: 18) {
            VStack(spacing: 4) {
                Text(book.title)
                    .font(Theme.display(24, .bold))
                    .foregroundStyle(Theme.paper)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                Text(book.authorLine)
                    .font(Theme.ui(15))
                    .foregroundStyle(Theme.secondaryText)
            }
            .frame(maxWidth: .infinity)
            .id(book.id)
            .transition(.blurReplace)

            HStack(spacing: 20) {
                ZStack {
                    ProgressRing(progress: book.progress, lineWidth: 9, tint: book.tint)
                    VStack(spacing: 0) {
                        Text("\(Int((book.progress * 100).rounded()))")
                            .font(Theme.display(28, .bold))
                            .contentTransition(.numericText(value: book.progress))
                        Text("percent")
                            .font(Theme.ui(10, .semibold))
                            .foregroundStyle(Theme.tertiaryText)
                    }
                    .foregroundStyle(Theme.paper)
                }
                .frame(width: 104, height: 104)

                VStack(alignment: .leading, spacing: 10) {
                    if let series = book.series {
                        statLine(symbol: "square.stack.3d.up", text: "\(series.readChapters.count) of \(series.chapterCount) chapters")
                        if let last = series.lastChapterTitle {
                            statLine(symbol: "bookmark", text: last)
                        }
                        statLine(symbol: "puzzlepiece.extension", text: series.sourceName)
                    } else {
                        statLine(symbol: "book.pages", text: book.pageCount.map { "Page \(book.currentPage) of \($0)" } ?? "Page \(book.currentPage)")
                    }
                    if let remaining = book.pagesRemaining {
                        statLine(symbol: "hourglass", text: "\(remaining) pages to go")
                    }
                    if let minutes = book.minutesRemainingEstimate {
                        statLine(symbol: "clock", text: "≈ \(Format.duration(Double(minutes) * 60)) left")
                    } else if book.totalReadingTime > 0 {
                        statLine(symbol: "clock", text: "\(Format.duration(book.totalReadingTime)) read")
                    }
                }
                Spacer(minLength: 0)
            }
            .animation(Theme.spring, value: book.id)

            if book.isSeries {
                NavigationLink(value: Route.book(book.id)) {
                    Label("Continue reading", systemImage: "book.pages.fill")
                }
                .buttonStyle(PrimaryButtonStyle(tint: book.tint))
            } else {
                HStack(spacing: 12) {
                    Button {
                        Haptics.tap()
                        logBook = book
                    } label: { Label("Log pages", systemImage: "plus.forwardslash.minus") }
                        .buttonStyle(SecondaryButtonStyle())
                    Button {
                        Haptics.rigid()
                        sessionBook = book
                    } label: { Label("Session", systemImage: "timer") }
                        .buttonStyle(PrimaryButtonStyle(tint: book.tint))
                }
            }
        }
        .card(padding: 20, radius: 30)
    }

    private func statLine(symbol: String, text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.amber)
                .frame(width: 18)
            Text(text)
                .font(Theme.ui(14, .medium))
                .foregroundStyle(Theme.paper.opacity(0.88))
                .contentTransition(.numericText())
        }
    }

    // MARK: Week

    private var weekStrip: some View {
        let days = library.recentActivity(days: 7)
        let maxPages = max(1, days.map(\.pages).max() ?? 1)
        let total = days.reduce(0) { $0 + $1.pages }
        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text("This week").sectionTitle()
                Spacer()
                Text("\(total) pages")
                    .font(Theme.ui(14, .bold))
                    .foregroundStyle(Theme.paper)
                    .contentTransition(.numericText(value: Double(total)))
            }
            HStack(alignment: .bottom, spacing: 10) {
                ForEach(Array(days.enumerated()), id: \.element.id) { index, day in
                    WeekBar(day: day, fraction: Double(day.pages) / Double(maxPages), index: index,
                            isToday: Calendar.current.isDateInToday(day.date))
                }
            }
            .frame(height: 110)
        }
        .card()
    }

    // MARK: Up next

    private var upNext: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Up next").sectionTitle()
                .padding(.horizontal, 20)
            ScrollView(.horizontal) {
                HStack(spacing: 16) {
                    ForEach(library.upNext.prefix(10)) { book in
                        VStack(alignment: .leading, spacing: 10) {
                            NavigationLink(value: Route.book(book.id)) {
                                CoverView(book: book)
                                    .zoomSource(book.id, in: zoom)
                                    .frame(width: 112)
                            }
                            .buttonStyle(PressableStyle())
                            Text(book.title)
                                .font(Theme.display(13, .semibold))
                                .foregroundStyle(Theme.paper)
                                .lineLimit(2)
                                .frame(width: 112, alignment: .leading)
                            Button {
                                Haptics.rigid()
                                withAnimation(Theme.spring) {
                                    library.setStatus(book.id, .reading)
                                    focusedID = book.id
                                }
                            } label: {
                                Label("Start", systemImage: "play.fill")
                                    .font(Theme.ui(12, .bold))
                                    .foregroundStyle(Theme.ink)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(Capsule().fill(Theme.amber))
                            }
                            .buttonStyle(PressableStyle(scale: 0.9))
                        }
                        .motionScrollTransition(axis: .horizontal) { content, phase in
                            content.scaleEffect(phase.isIdentity ? 1 : 0.9).opacity(phase.isIdentity ? 1 : 0.6)
                        }
                    }
                }
                .padding(.horizontal, 20)
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
        }
    }

    private var emptyDesk: some View {
        VStack(spacing: 16) {
            Image(systemName: "book.closed")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(Theme.amber)
                .symbolEffect(.pulse)
            Text("Nothing open on the desk")
                .font(Theme.display(22, .bold))
                .foregroundStyle(Theme.paper)
            Text(library.upNext.isEmpty ? "Find a series and start reading — your progress, sessions and streak live here."
                                        : "Pick something from Up Next below to start reading.")
                .font(Theme.ui(15))
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
            if library.upNext.isEmpty {
                Button { onSearch() } label: { Label("Search your sources", systemImage: "magnifyingglass") }
                    .buttonStyle(PrimaryButtonStyle())
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .card(padding: 26, radius: 30)
        .staggered(0)
    }
}

private struct WeekBar: View {
    let day: DayActivity
    let fraction: Double
    let index: Int
    let isToday: Bool
    @State private var grown = false

    var body: some View {
        VStack(spacing: 8) {
            GeometryReader { geo in
                VStack {
                    Spacer(minLength: 0)
                    Capsule()
                        .fill(day.pages > 0 ? AnyShapeStyle(LinearGradient(colors: [Theme.amber, Theme.ember], startPoint: .top, endPoint: .bottom))
                                            : AnyShapeStyle(Color.white.opacity(0.08)))
                        .frame(height: max(8, geo.size.height * (grown ? fraction : 0)))
                        .shadow(color: day.pages > 0 ? Theme.amber.opacity(0.35) : .clear, radius: 6)
                }
            }
            Text(day.date.formatted(.dateTime.weekday(.narrow)))
                .font(Theme.ui(12, isToday ? .bold : .medium))
                .foregroundStyle(isToday ? Theme.amber : Theme.tertiaryText)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(day.date.formatted(.dateTime.weekday(.wide))): \(day.pages) pages")
        .onAppear {
            withAnimation(.spring(response: 0.7, dampingFraction: 0.7).delay(0.1 + Double(index) * 0.05)) { grown = true }
        }
    }
}
