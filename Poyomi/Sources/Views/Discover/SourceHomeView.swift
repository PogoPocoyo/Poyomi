import SwiftUI

/// A source's home page (Aidoku `get_home`), drawn with Poyomi's covers, cards and motion.
struct SourceHomeView: View {
    let source: InstalledSource
    let layout: HomeLayout
    var openURL: (URL) -> Void

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 30) {
            ForEach(Array(layout.components.enumerated()), id: \.offset) { index, component in
                if !component.value.isEmpty {
                    HomeSectionView(source: source, component: component, openURL: openURL)
                        .staggered(index, delayStep: 0.07)
                }
            }
        }
    }
}

// MARK: - Section

private struct HomeSectionView: View {
    let source: InstalledSource
    let component: HomeComponent
    var openURL: (URL) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if component.title != nil || component.value.listing != nil {
                header
            }
            switch component.value {
            case .imageScroller(let links, let interval, let width, let height):
                BannerCarousel(source: source, links: links, interval: interval,
                               aspect: aspectRatio(width: width, height: height), openURL: openURL)
            case .bigScroller(let entries, let interval):
                FeaturedCarousel(source: source, entries: entries, interval: interval)
            case .scroller(let entries, _):
                CoverRow(source: source, links: entries, openURL: openURL)
            case .mangaList(let ranking, let pageSize, let entries, _):
                VStack(spacing: 10) {
                    ForEach(Array(entries.prefix(max(pageSize ?? 6, 1)).enumerated()), id: \.offset) { index, link in
                        HomeLinkButton(source: source, link: link, openURL: openURL) {
                            RankedRow(source: source, link: link, rank: ranking ? index + 1 : nil)
                        }
                        .staggered(index, delayStep: 0.04)
                    }
                }
            case .mangaChapterList(let pageSize, let entries, _):
                VStack(spacing: 10) {
                    ForEach(Array(entries.prefix(max(pageSize ?? 6, 1)).enumerated()), id: \.offset) { index, item in
                        NavigationLink(value: Route.series(SeriesRoute(sourceKey: source.key, manga: item.manga))) {
                            ChapterUpdateRow(source: source, item: item)
                        }
                        .buttonStyle(PressableStyle(scale: 0.97))
                        .staggered(index, delayStep: 0.04)
                    }
                }
            case .filters(let items):
                FlowLayout(spacing: 8) {
                    ForEach(items, id: \.self) { item in
                        NavigationLink(value: Route.sourceResults(SourceResultsRoute(sourceKey: source.key, title: item.title,
                                                                                     kind: .filters(item.values ?? [])))) {
                            TagChip(text: item.title, symbol: "line.3.horizontal.decrease", tint: Theme.amber)
                        }
                        .buttonStyle(PressableStyle(scale: 0.92))
                    }
                }
            case .links(let links):
                VStack(spacing: 10) {
                    ForEach(Array(links.enumerated()), id: \.offset) { _, link in
                        HomeLinkButton(source: source, link: link, openURL: openURL) {
                            RankedRow(source: source, link: link, rank: nil)
                        }
                    }
                }
            case .unsupported:
                EmptyView()
            }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                if let title = component.title {
                    Text(title)
                        .font(Theme.display(21, .bold))
                        .foregroundStyle(Theme.paper)
                }
                if let subtitle = component.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(Theme.ui(13))
                        .foregroundStyle(Theme.secondaryText)
                }
            }
            Spacer()
            if let listing = component.value.listing {
                NavigationLink(value: Route.sourceResults(SourceResultsRoute(sourceKey: source.key,
                                                                             title: component.title ?? listing.name,
                                                                             kind: .listing(listing)))) {
                    HStack(spacing: 3) {
                        Text("See all")
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold))
                    }
                    .font(Theme.ui(13, .semibold))
                    .foregroundStyle(Theme.amber)
                }
                .buttonStyle(PressableStyle(scale: 0.9))
            }
        }
    }

    private func aspectRatio(width: Int?, height: Int?) -> CGFloat {
        guard let width, let height, width > 0, height > 0 else { return 2.2 }
        return CGFloat(width) / CGFloat(height)
    }
}

// MARK: - Links

/// Wraps a home entry in the action its link describes: a series page, a listing, or a web page.
private struct HomeLinkButton<Label: View>: View {
    let source: InstalledSource
    let link: HomeLink
    var openURL: (URL) -> Void
    @ViewBuilder var label: () -> Label

    var body: some View {
        switch link.value {
        case .manga(let manga):
            NavigationLink(value: Route.series(SeriesRoute(sourceKey: source.key, manga: manga))) { label() }
                .buttonStyle(PressableStyle(scale: 0.95))
        case .listing(let listing):
            NavigationLink(value: Route.sourceResults(SourceResultsRoute(sourceKey: source.key, title: listing.name, kind: .listing(listing)))) { label() }
                .buttonStyle(PressableStyle(scale: 0.95))
        case .url(let string):
            Button {
                if let url = URL(string: string) { openURL(url) }
            } label: { label() }
                .buttonStyle(PressableStyle(scale: 0.95))
        case nil:
            label()
        }
    }
}

/// Cover art for any home entry, loaded through the source's image pipeline.
private struct HomeCover: View {
    let source: InstalledSource
    let title: String
    let image: String?
    var cornerRadius: CGFloat = 8

    var body: some View {
        SourceCoverView(sourceKey: source.key, manga: SourceManga(key: image ?? title, title: title, cover: image),
                        cornerRadius: cornerRadius)
    }
}

// MARK: - Layouts

private struct CoverRow: View {
    let source: InstalledSource
    let links: [HomeLink]
    var openURL: (URL) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(Array(links.enumerated()), id: \.offset) { index, link in
                    HomeLinkButton(source: source, link: link, openURL: openURL) {
                        VStack(alignment: .leading, spacing: 7) {
                            HomeCover(source: source, title: link.title, image: link.image)
                                .frame(width: Theme.coverRowWidth)
                            Text(link.title)
                                .font(Theme.display(13, .semibold))
                                .foregroundStyle(Theme.paper)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                                .frame(width: Theme.coverRowWidth, alignment: .leading)
                        }
                    }
                    .dealIn(index, columns: 6)
                    .motionScrollTransition(axis: .horizontal) { content, phase in
                        content
                            .rotation3DEffect(.degrees(phase.value * -18), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
                            .scaleEffect(1 - abs(phase.value) * 0.08)
                            .opacity(1 - abs(phase.value) * 0.3)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 4)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        .padding(.horizontal, -20)
    }
}

/// Large featured cards, paged, tilting as they move, optionally auto-advancing.
private struct FeaturedCarousel: View {
    let source: InstalledSource
    let entries: [SourceManga]
    let interval: Double?
    @State private var position: String?

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 14) {
                ForEach(entries) { manga in
                    NavigationLink(value: Route.series(SeriesRoute(sourceKey: source.key, manga: manga))) {
                        FeaturedCard(source: source, manga: manga)
                    }
                    .buttonStyle(PressableStyle(scale: 0.97))
                    // The container already excludes the 20pt content margins; subtracting them again inset the card.
                    .containerRelativeFrame(.horizontal)
                    .motionScrollTransition(axis: .horizontal) { content, phase in
                        content
                            .rotation3DEffect(.degrees(phase.value * -22), axis: (x: 0, y: 1, z: 0),
                                              anchor: phase.value < 0 ? .trailing : .leading, perspective: 0.5)
                            .scaleEffect(1 - abs(phase.value) * 0.1)
                            .opacity(1 - abs(phase.value) * 0.4)
                    }
                    .id(manga.key)
                }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.horizontal, 20, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
        .scrollPosition(id: $position)
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        .padding(.horizontal, -20)
        .task(id: entries.map(\.key)) { await autoAdvance() }
    }

    private func autoAdvance() async {
        guard let interval, interval >= 2, entries.count > 1 else { return }
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            guard !Task.isCancelled else { return }
            let current = entries.firstIndex { $0.key == position } ?? 0
            withAnimation(.spring(response: 0.7, dampingFraction: 0.85)) { position = entries[(current + 1) % entries.count].key }
        }
    }
}

private struct FeaturedCard: View {
    let source: InstalledSource
    let manga: SourceManga

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            SourceCoverView(sourceKey: source.key, manga: manga, cornerRadius: 10)
                .frame(width: 118)
            VStack(alignment: .leading, spacing: 8) {
                Text(manga.title)
                    .font(Theme.display(20, .bold))
                    .foregroundStyle(Theme.paper)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if !manga.creators.isEmpty {
                    Text(manga.creators.prefix(2).joined(separator: ", "))
                        .font(Theme.ui(13, .medium))
                        .foregroundStyle(Theme.amber)
                        .lineLimit(1)
                }
                if let description = manga.description, !description.isEmpty {
                    Text(description)
                        .font(Theme.ui(14))
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(5)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                if let tags = manga.tags, !tags.isEmpty {
                    Text(tags.prefix(3).joined(separator: " · "))
                        .font(Theme.ui(11, .semibold))
                        .foregroundStyle(Theme.tertiaryText)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(height: 177)
        .card(padding: 14, radius: Theme.Radius.row)
    }
}

private struct BannerCarousel: View {
    let source: InstalledSource
    let links: [HomeLink]
    let interval: Double?
    let aspect: CGFloat
    var openURL: (URL) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 12) {
                ForEach(Array(links.enumerated()), id: \.offset) { _, link in
                    HomeLinkButton(source: source, link: link, openURL: openURL) {
                        Color.clear
                            .aspectRatio(aspect, contentMode: .fit)
                            .overlay {
                                HomeCover(source: source, title: link.title, image: link.image, cornerRadius: 18)
                                    .aspectRatio(contentMode: .fill)
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .overlay(alignment: .bottomLeading) {
                                Text(link.title)
                                    .font(Theme.display(16, .bold))
                                    .foregroundStyle(.white)
                                    .shadow(color: .black.opacity(0.6), radius: 6)
                                    .padding(14)
                            }
                    }
                    // The container already excludes the 20pt content margins; subtracting them again inset the card.
                    .containerRelativeFrame(.horizontal)
                }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.horizontal, 20, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
        .scrollIndicators(.hidden)
        .padding(.horizontal, -20)
    }
}

private struct RankedRow: View {
    let source: InstalledSource
    let link: HomeLink
    let rank: Int?

    private var showsCover: Bool {
        if link.image != nil { return true }
        if case .manga = link.value { return true }
        return false
    }

    var body: some View {
        HStack(spacing: 14) {
            if let rank {
                Text("\(rank)")
                    .font(Theme.display(24, .bold))
                    .foregroundStyle(rank <= 3 ? Theme.amber : Theme.tertiaryText)
                    .frame(width: 30)
            }
            if showsCover {
                HomeCover(source: source, title: link.title, image: link.image, cornerRadius: 5)
                    .frame(width: 50)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(link.title)
                    .font(Theme.display(15, .semibold))
                    .foregroundStyle(Theme.paper)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if let subtitle = link.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(Theme.ui(12))
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            Spacer(minLength: 0)
            if link.value != nil {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.tertiaryText)
            }
        }
        .card(padding: 10, radius: 18)
        .contentShape(Rectangle())
    }
}

private struct ChapterUpdateRow: View {
    let source: InstalledSource
    let item: MangaWithChapter

    var body: some View {
        HStack(spacing: 14) {
            SourceCoverView(sourceKey: source.key, manga: item.manga, cornerRadius: 5)
                .frame(width: 50)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.manga.title)
                    .font(Theme.display(15, .semibold))
                    .foregroundStyle(Theme.paper)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                HStack(spacing: 6) {
                    Text(item.chapter.displayTitle)
                        .foregroundStyle(Theme.amber)
                        .lineLimit(1)
                    if let date = item.chapter.uploadDate {
                        Text("·")
                        Text(date, format: .relative(presentation: .named))
                            .lineLimit(1)
                    }
                }
                .font(Theme.ui(12, .medium))
                .foregroundStyle(Theme.tertiaryText)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.tertiaryText)
        }
        .card(padding: 10, radius: 18)
        .contentShape(Rectangle())
    }
}
