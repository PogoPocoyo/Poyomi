import SwiftUI

/// The top of the Profile page, laid out like the series page: the cover of what you're reading as a full-bleed
/// banner fading into black, the round profile avatar over its bottom-left edge with your streak beside it, a bold
/// title, a grey summary line, stat pills, a gallery of what you're reading and your latest history.
struct ProfileTop: View {
    @Environment(LibraryStore.self) private var library
    @Environment(HistoryStore.self) private var history
    @Environment(\.poyomiReduceMotion) private var reduceMotion
    @Environment(\.zoomNamespace) private var zoom
    @AppStorage(AppSettings.insightsTabKey) private var insightsTab = false
    @State private var heroIn = false

    private static let artHeight: CGFloat = 300
    private static let avatarSize: CGFloat = 108
    private static let avatarOverhang: CGFloat = 46

    /// The book the banner shows: what you're reading, else the newest addition.
    private var featured: Book? { library.reading.first ?? library.books.first }

    /// Books for the gallery: what you're reading, topped up with the rest of the library.
    private var galleryBooks: [Book] {
        var list = library.reading
        if list.count < 6 {
            let ids = Set(list.map(\.id))
            list += library.books.filter { !ids.contains($0.id) }.prefix(6 - list.count)
        }
        return Array(list.prefix(12))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            hero
            VStack(alignment: .leading, spacing: 28) {
                titleBlock
                if !galleryBooks.isEmpty { gallery }
                if !history.entries.isEmpty { historySection }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 28)
        }
        .onAppear { withAnimation(.spring(response: 0.75, dampingFraction: 0.68).delay(0.1)) { heroIn = true } }
    }

    // MARK: Hero

    private var hero: some View {
        let reduced = reduceMotion
        let height = Self.artHeight
        return ZStack(alignment: .topLeading) {
            Color.clear
                .frame(height: height)
                .frame(maxWidth: .infinity)
                .overlay {
                    heroArt
                        .visualEffect { content, proxy in
                            let y = proxy.frame(in: .scrollView).minY
                            return content.offset(y: reduced || y > 0 ? 0 : -y * 0.45)
                        }
                }
                .clipped()
                .mask {
                    LinearGradient(stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black, location: 0.6),
                        .init(color: .black.opacity(0.35), location: 0.85),
                        .init(color: .clear, location: 1),
                    ], startPoint: .top, endPoint: .bottom)
                }
                .visualEffect { content, proxy in
                    let y = proxy.frame(in: .scrollView).minY
                    return content.scaleEffect(y > 0 ? 1 + y / 320 : 1, anchor: .bottom)
                }

            HStack(alignment: .bottom, spacing: 12) {
                ProfileAvatar(size: Self.avatarSize)
                    .padding(4)
                    .background(Circle().fill(Color.black))
                    .shadow(color: .black.opacity(0.5), radius: 14, y: 8)
                    .scaleEffect(heroIn || reduced ? 1 : 0.8, anchor: .bottomLeading)
                    .opacity(heroIn || reduced ? 1 : 0)
                Spacer(minLength: 0)
                HStack(spacing: 14) {
                    heroLabel("flame.fill", "\(library.currentStreak)-day streak")
                    if library.count(.finished) > 0 {
                        heroLabel("checkmark.seal.fill", "\(library.count(.finished)) read")
                    }
                }
                .padding(.bottom, 10)
                .opacity(heroIn || reduced ? 1 : 0)
                .offset(y: heroIn || reduced ? 0 : 8)
            }
            .padding(.horizontal, 20)
            .padding(.top, height + Self.avatarOverhang - Self.avatarSize - 8)
        }
        .frame(height: height + Self.avatarOverhang, alignment: .top)
        .padding(.bottom, 16)
    }

    @ViewBuilder
    private var heroArt: some View {
        ZStack {
            LinearGradient(colors: [featured?.tint ?? Theme.amber, Color.black], startPoint: .top, endPoint: .bottom)
            if let featured, featured.coverFile != nil {
                // The cover is sized to the banner's width so it fills it edge to edge, then cropped to its middle.
                GeometryReader { proxy in
                    CoverView(book: featured, cornerRadius: 0, shadow: false)
                        .frame(width: proxy.size.width)
                        .fixedSize(horizontal: false, vertical: true)
                        .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
                }
                .clipped()
            }
            // Keeps the status bar and toolbar buttons readable over bright art.
            LinearGradient(colors: [.black.opacity(0.45), .clear], startPoint: .top, endPoint: .center)
        }
    }

    private func heroLabel(_ symbol: String, _ text: String) -> some View {
        Label {
            Text(text).lineLimit(1)
        } icon: {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold))
        }
        .labelStyle(GenreLabelStyle())
        .font(Theme.ui(14, .semibold))
        .foregroundStyle(Theme.paper)
        .shadow(color: .black.opacity(0.6), radius: 6)
    }

    // MARK: Title

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Profile")
                .font(Theme.display(28, .heavy))
                .foregroundStyle(Theme.paper)
            Text(summary)
                .font(Theme.ui(15))
                .lineSpacing(4)
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    StatPill(symbol: "books.vertical", text: "\(library.books.count) titles")
                    StatPill(symbol: "book", text: "\(library.reading.count) reading")
                    StatPill(symbol: "flame.fill", text: "\(library.currentStreak)", iconTint: Theme.ember)
                    let rated = library.books.filter { $0.rating > 0 }
                    if !rated.isEmpty {
                        let average = Double(rated.reduce(0) { $0 + $1.rating }) / Double(rated.count)
                        StatPill(symbol: "star.fill", text: String(format: "%.1f", average), iconTint: .yellow)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            .padding(.top, 16)
            if !insightsTab {
                Button {
                    Haptics.select()
                    withAnimation(Theme.spring) { insightsTab = true }
                } label: {
                    Label("Add Insights to the tab bar", systemImage: "plus.circle.fill")
                        .font(Theme.ui(13, .bold))
                        .foregroundStyle(Theme.amber)
                        .frame(minHeight: 44)
                }
                .buttonStyle(PressableStyle())
                .padding(.top, 6)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .staggered(1)
    }

    private var summary: String {
        if library.books.isEmpty { return "Your reading lives here: streaks, goals and everything you've finished." }
        let finished = library.count(.finished)
        var parts = ["\(library.books.count) \(library.books.count == 1 ? "title" : "titles") in your library"]
        if finished > 0 { parts.append("\(finished) finished") }
        if let current = library.reading.first { parts.append("now reading \(current.title)") }
        return parts.joined(separator: ", ") + "."
    }

    // MARK: Gallery

    private var gallery: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(library.reading.isEmpty ? "Your library" : "Reading now").sectionLabel()
            ScrollView(.horizontal) {
                LazyHStack(spacing: 14) {
                    ForEach(galleryBooks) { book in
                        NavigationLink(value: Route.book(book.id)) {
                            galleryCard(book)
                        }
                        .buttonStyle(PressableStyle(scale: 0.95))
                        .motionScrollTransition(axis: .horizontal) { content, phase in
                            content.scaleEffect(1 - abs(phase.value) * 0.05)
                        }
                        .accessibilityLabel(book.title)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .contentMargins(.horizontal, 20, for: .scrollContent)
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            .padding(.horizontal, -20)
        }
        .staggered(2)
    }

    private func galleryCard(_ book: Book) -> some View {
        let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
        return CoverView(book: book, cornerRadius: 0, shadow: false)
            .zoomSource(book.id, in: zoom)
            .frame(width: 176)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: 176, height: 216)
            .overlay(alignment: .bottom) {
                LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 90)
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(book.title)
                        .font(Theme.ui(15, .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if book.progress > 0 {
                        ProgressBar(value: book.progress, tint: Theme.amber, height: 3)
                    }
                }
                .padding(14)
            }
            .clipShape(shape)
            .overlay { shape.strokeBorder(Color.white.opacity(0.12), lineWidth: 1) }
    }

    // MARK: History

    private var historySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("History").sectionLabel()
                Spacer()
                NavigationLink(value: Route.history) {
                    HStack(spacing: 4) {
                        Text("See all")
                        Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold))
                    }
                    .font(Theme.ui(15, .medium))
                    .foregroundStyle(Theme.secondaryText)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
            }
            VStack(spacing: 0) {
                ForEach(Array(history.entries.prefix(3).enumerated()), id: \.element.id) { index, entry in
                    if index > 0 { Divider().overlay(Theme.hairline).padding(.leading, 64) }
                    NavigationLink(value: Route.series(SeriesRoute(sourceKey: entry.sourceKey, manga: entry.manga))) {
                        HStack(spacing: 12) {
                            SourceCoverView(sourceKey: entry.sourceKey, manga: entry.manga, cornerRadius: 22, shadow: false)
                                .frame(width: 40)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(width: 40, height: 40)
                                .clipShape(Circle())
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.manga.title)
                                    .font(Theme.ui(15, .semibold))
                                    .foregroundStyle(Theme.paper)
                                    .lineLimit(1)
                                Text(entry.positionLabel)
                                    .font(Theme.ui(12))
                                    .foregroundStyle(Theme.tertiaryText)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            Text(entry.date, format: .relative(presentation: .named))
                                .font(Theme.ui(12))
                                .foregroundStyle(Theme.tertiaryText)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle(scale: 0.98))
                }
            }
            .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color.white.opacity(0.06)))
        }
        .staggered(3)
    }
}

/// Pinned to the bottom of the Profile page: History as the secondary button, and a white button that opens what
/// you're reading.
struct ProfileBottomBar: View {
    @Environment(LibraryStore.self) private var library

    var body: some View {
        HStack(spacing: 12) {
            NavigationLink(value: Route.history) {
                HStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath").font(.system(size: 16, weight: .bold))
                    Text("History").lineLimit(1)
                }
                .font(Theme.ui(18, .bold))
                .foregroundStyle(Theme.paper.opacity(0.85))
                .frame(maxWidth: .infinity)
                .frame(height: 58)
                .background(Capsule().fill(Color(white: 0.16)))
                .contentShape(Capsule())
            }
            .buttonStyle(PressableStyle(scale: 0.95))
            if let book = library.reading.first {
                NavigationLink(value: Route.book(book.id)) {
                    Text("Continue")
                        .font(Theme.ui(18, .bold))
                        .foregroundStyle(Color.black)
                        .frame(maxWidth: .infinity)
                        .frame(height: 58)
                        .background(Capsule().fill(Color.white))
                        .contentShape(Capsule())
                }
                .buttonStyle(PressableStyle(scale: 0.95))
                .accessibilityLabel("Continue \(book.title)")
            } else {
                NavigationLink(value: Route.settings) {
                    Text("Settings")
                        .font(Theme.ui(18, .bold))
                        .foregroundStyle(Color.black)
                        .frame(maxWidth: .infinity)
                        .frame(height: 58)
                        .background(Capsule().fill(Color.white))
                        .contentShape(Capsule())
                }
                .buttonStyle(PressableStyle(scale: 0.95))
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 6)
        .background {
            LinearGradient(stops: [
                .init(color: .black.opacity(0), location: 0),
                .init(color: .black.opacity(0.85), location: 0.35),
                .init(color: .black, location: 1),
            ], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea(edges: .bottom)
            .allowsHitTesting(false)
        }
    }
}
