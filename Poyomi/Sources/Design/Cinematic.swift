import SwiftUI

// The "Cinematic" look: Liquid Glass chrome over a dark, cover-tinted backdrop, with a jelly glass lens that slides
// between choices, diagonal-cut series heroes and covers that move with the scroll.

// MARK: - Glass grouping

/// Groups glass shapes so they blend and morph into each other on iOS 26; a plain container before that.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 0
    @ViewBuilder var content: () -> Content

    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content() }
        } else {
            content()
        }
    }
}

extension View {
    /// Liquid Glass tinted with a colour on iOS 26, translucent material washed with the colour before that.
    @ViewBuilder
    func tintedGlass<S: Shape>(_ tint: Color, in shape: S, interactive: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            let glass = Glass.regular.tint(tint.opacity(0.55))
            self.glassEffect(interactive ? glass.interactive() : glass, in: shape)
        } else {
            self.background(tint.opacity(0.35), in: shape)
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.stroke(Theme.hairline, lineWidth: 1))
        }
    }

    /// A quick squash-and-stretch whenever `trigger` changes, like a drop of glass settling. Skipped in Calm motion.
    func jelly<T: Equatable>(trigger: T) -> some View {
        modifier(JellyModifier(trigger: trigger))
    }
}

private struct JellyScale {
    var x: Double = 1
    var y: Double = 1
}

private struct JellyModifier<T: Equatable>: ViewModifier {
    let trigger: T
    @Environment(\.poyomiReduceMotion) private var reduceMotion

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceMotion {
            content
        } else {
            content.keyframeAnimator(initialValue: JellyScale(), trigger: trigger) { view, scale in
                view.scaleEffect(x: scale.x, y: scale.y)
            } keyframes: { _ in
                KeyframeTrack(\.x) {
                    CubicKeyframe(1.32, duration: 0.17)
                    CubicKeyframe(0.93, duration: 0.18)
                    SpringKeyframe(1, duration: 0.32, spring: .bouncy)
                }
                KeyframeTrack(\.y) {
                    CubicKeyframe(0.82, duration: 0.17)
                    CubicKeyframe(1.08, duration: 0.18)
                    SpringKeyframe(1, duration: 0.32, spring: .bouncy)
                }
            }
        }
    }
}

// MARK: - Lens

/// The bright glass pill that marks the selected tab or option.
struct GlassLens: View {
    var tint: Color?

    var body: some View {
        Capsule()
            .fill(LinearGradient(colors: [(tint ?? .white).opacity(tint == nil ? 0.30 : 0.85),
                                          (tint ?? .white).opacity(tint == nil ? 0.10 : 0.55)],
                                 startPoint: .top, endPoint: .bottom))
            .overlay {
                Capsule().strokeBorder(LinearGradient(colors: [Color.white.opacity(0.75), Color.white.opacity(0.08)],
                                                      startPoint: .top, endPoint: .bottom), lineWidth: 0.8)
            }
            .shadow(color: .black.opacity(0.3), radius: 9, y: 6)
            .allowsHitTesting(false)
    }
}

/// A row of choices on a glass track, with a jelly lens that slides to the selected one.
struct GlassSegmented<Option: Hashable>: View {
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String
    var height: CGFloat = 42
    var fontSize: CGFloat = 13.5
    @Environment(\.poyomiReduceMotion) private var reduceMotion
    @Namespace private var lens

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { option in
                let selected = option == selection
                Button {
                    guard !selected else { return }
                    Haptics.select()
                    withAnimation(reduceMotion ? Theme.fade : .spring(response: 0.5, dampingFraction: 0.72)) { selection = option }
                } label: {
                    Text(title(option))
                        .font(Theme.ui(fontSize, .heavy))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .foregroundStyle(selected ? Theme.paper : Theme.paper.opacity(0.6))
                        .frame(maxWidth: .infinity)
                        .frame(height: height - 6)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .matchedGeometryEffect(id: option, in: lens, isSource: true)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .background {
            GlassLens()
                .matchedGeometryEffect(id: selection, in: lens, isSource: false)
                .jelly(trigger: selection)
        }
        .padding(3)
        .glassBackground(Capsule())
    }
}

// MARK: - Tab bar

/// Liquid Glass tab bar: the tabs share one glass capsule with a jelly lens, and Search is its own glass button.
struct CinematicTabBar: View {
    let tabs: [AppTab]
    @Binding var selection: AppTab
    var accent: Color
    /// Opens the search sheet: empty from a tap, a recent query from the long-press menu.
    var onSearch: (SearchRequest) -> Void
    @Environment(\.poyomiReduceMotion) private var reduceMotion
    @AppStorage(AppSettings.recentSourceSearchesKey) private var recentsRaw = ""
    @State private var searchTaps = 0
    @Namespace private var lens

    var body: some View {
        GlassGroup(spacing: 12) {
            HStack(spacing: 10) {
                HStack(spacing: 0) {
                    ForEach(tabs) { tab in
                        tabButton(tab)
                            .matchedGeometryEffect(id: tab, in: lens, isSource: true)
                    }
                }
                .background {
                    GlassLens()
                        .matchedGeometryEffect(id: selection, in: lens, isSource: false)
                        .jelly(trigger: selection)
                }
                .padding(4)
                .frame(height: 64)
                .glassBackground(Capsule())

                searchButton
            }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: 560)
        .shadow(color: .black.opacity(0.35), radius: 20, y: 10)
    }

    private func tabButton(_ tab: AppTab) -> some View {
        let selected = selection == tab
        return Button {
            guard !selected else { return }
            Haptics.select()
            withAnimation(reduceMotion ? Theme.fade : .spring(response: 0.5, dampingFraction: 0.7)) { selection = tab }
        } label: {
            VStack(spacing: 2) {
                Image(systemName: tab.symbol)
                    .font(.system(size: 19, weight: .semibold))
                    .symbolEffect(.bounce, value: reduceMotion ? false : selected)
                    .frame(height: 24)
                Text(tab.title)
                    .font(Theme.ui(10.5, .heavy))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(selected ? accent : Theme.paper.opacity(0.72))
            .frame(maxWidth: .infinity)
            .frame(height: 56)
            .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle(scale: 0.9))
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var searchButton: some View {
        Button {
            Haptics.soft()
            searchTaps += 1
            onSearch(SearchRequest())
        } label: {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(accent)
                .symbolEffect(.bounce, value: reduceMotion ? 0 : searchTaps)
                .frame(width: 64, height: 64)
                .glassBackground(Circle(), interactive: true)
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle(scale: 0.86))
        .accessibilityLabel("Search")
        .accessibilityHint("Search every installed source")
        .contextMenu {
            let recents = Array(AppSettings.recentSourceSearches(from: recentsRaw).prefix(3))
            if !recents.isEmpty {
                Section("Recent") {
                    ForEach(recents, id: \.self) { recent in
                        Button {
                            onSearch(SearchRequest(query: recent, focus: false))
                        } label: { Label(recent, systemImage: "clock.arrow.circlepath") }
                    }
                }
            }
        }
    }
}

// MARK: - Profile

/// The round avatar at the top of Library that opens the Profile page with Insights.
struct ProfileAvatar: View {
    var size: CGFloat = 40

    var body: some View {
        ZStack {
            Circle()
                .fill(AngularGradient(colors: [Theme.amber, Color(red: 1, green: 0.70, blue: 0.36),
                                               Color(red: 0.49, green: 0.88, blue: 0.71), Theme.amber],
                                      center: .center, startAngle: .degrees(200), endAngle: .degrees(560)))
            Circle()
                .fill(Color(white: 0.07))
                .padding(size * 0.075)
            Image(systemName: "person")
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(Theme.paper)
        }
        .frame(width: size, height: size)
    }
}

struct ProfileButton: View {
    var body: some View {
        NavigationLink(value: Route.profile) {
            ProfileAvatar(size: 38)
                .frame(width: 48, height: 48)
                .glassBackground(Circle(), interactive: true)
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle(scale: 0.86))
        .accessibilityLabel("Profile and insights")
    }
}

// MARK: - Shapes

/// A rectangle whose bottom edge runs diagonally, from `rightEdge` of the height on the right down to the bottom-left.
struct DiagonalCut: Shape {
    var rightEdge: CGFloat = 0.64

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + rect.height * rightEdge))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// Fine diagonal lines laid over artwork, like a screen-print.
struct ScreenPrintLines: View {
    var spacing: CGFloat = 16

    var body: some View {
        Canvas { context, size in
            var path = Path()
            var x: CGFloat = -size.height
            while x < size.width + size.height {
                path.move(to: CGPoint(x: x, y: size.height))
                path.addLine(to: CGPoint(x: x + size.height * 0.7, y: 0))
                x += spacing
            }
            context.stroke(path, with: .color(.white.opacity(0.07)), lineWidth: 2)
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Text

extension View {
    /// Small, wide-tracked uppercase label above titles.
    func eyebrow(_ tint: Color) -> some View {
        self.font(Theme.ui(11.5, .heavy))
            .textCase(.uppercase)
            .tracking(2.4)
            .foregroundStyle(tint)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }
}
