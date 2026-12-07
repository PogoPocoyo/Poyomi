import SwiftUI

// MARK: - Ambient background

/// Slowly drifting, blurred colour fields behind every screen.
struct AmbientBackground: View {
    var tint: Color = Theme.amber
    @Environment(\.poyomiReduceMotion) private var reduceMotion
    @State private var drift = false

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack {
                Theme.ink
                Circle()
                    .fill(tint.opacity(0.32))
                    .frame(width: w * 1.1)
                    .blur(radius: 110)
                    .offset(x: drift ? w * 0.32 : -w * 0.3, y: drift ? -geo.size.height * 0.36 : -geo.size.height * 0.46)
                Circle()
                    .fill(Theme.mist.opacity(0.2))
                    .frame(width: w * 0.95)
                    .blur(radius: 120)
                    .offset(x: drift ? -w * 0.36 : w * 0.3, y: drift ? geo.size.height * 0.34 : geo.size.height * 0.2)
                Circle()
                    .fill(Theme.ember.opacity(0.13))
                    .frame(width: w * 0.8)
                    .blur(radius: 100)
                    .offset(x: drift ? w * 0.2 : -w * 0.15, y: drift ? 0 : geo.size.height * 0.12)
                LinearGradient(colors: [.clear, Theme.ink.opacity(0.55)], startPoint: .center, endPoint: .bottom)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .animation(.easeInOut(duration: 1.4), value: tint)
        .onAppear { setDrifting(!reduceMotion) }
        // Settings can flip this while the background is on screen, so settle or start drifting right away.
        .onChange(of: reduceMotion) { _, reduced in setDrifting(!reduced) }
    }

    /// Endless drifting is decorative; it stays put when motion is reduced.
    private func setDrifting(_ on: Bool) {
        if on {
            withAnimation(.easeInOut(duration: 16).repeatForever(autoreverses: true)) { drift = true }
        } else if drift {
            // A plain animation replaces the repeating one, which stops it.
            withAnimation(Theme.fade) { drift = false }
        }
    }
}

// MARK: - Covers

struct CoverView: View {
    let book: Book
    var cornerRadius: CGFloat = 8
    var shadow = true
    /// Loaded from disk off the main thread when it isn't already in memory.
    @State private var loaded: (file: String, image: UIImage)?

    /// The cover for the book's current file: from memory straight away, or once loaded.
    private var image: UIImage? {
        guard let file = book.coverFile else { return nil }
        if let loaded, loaded.file == file { return loaded.image }
        return CoverStore.cachedImage(named: file)
    }

    var body: some View {
        Rectangle()
            .fill(Color.clear)
            .aspectRatio(2 / 3, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    GeneratedCover(title: book.title, author: book.authorLine, hue: book.coverHue)
                }
            }
            .overlay { BookSpineSheen() }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.1), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(shadow ? 0.5 : 0), radius: 14, x: 0, y: 10)
            .task(id: book.coverFile) {
                // Held in state too, so the cover stays if the shared cache lets it go.
                guard let file = book.coverFile, let image = await CoverStore.loadImage(named: file),
                      !Task.isCancelled else { return }
                if loaded?.image !== image { loaded = (file, image) }
            }
    }
}

/// Subtle highlight and crease that make a flat image read as a physical book.
struct BookSpineSheen: View {
    var body: some View {
        LinearGradient(stops: [
            .init(color: .black.opacity(0.38), location: 0),
            .init(color: .white.opacity(0.22), location: 0.025),
            .init(color: .black.opacity(0.12), location: 0.055),
            .init(color: .clear, location: 0.12),
            .init(color: .clear, location: 0.85),
            .init(color: .black.opacity(0.12), location: 1),
        ], startPoint: .leading, endPoint: .trailing)
        .allowsHitTesting(false)
    }
}

/// Typographic cover drawn when no artwork exists.
struct GeneratedCover: View {
    let title: String
    let author: String
    let hue: Double

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack {
                LinearGradient(colors: [
                    Color(hue: hue, saturation: 0.5, brightness: 0.52),
                    Color(hue: (hue + 0.07).truncatingRemainder(dividingBy: 1), saturation: 0.68, brightness: 0.24),
                ], startPoint: .topLeading, endPoint: .bottomTrailing)
                Circle()
                    .strokeBorder(Color.white.opacity(0.16), lineWidth: max(1, w * 0.008))
                    .frame(width: w * 0.95, height: w * 0.95)
                    .offset(x: w * 0.38, y: -w * 0.5)
                Circle()
                    .fill(Color.white.opacity(0.06))
                    .frame(width: w * 0.7, height: w * 0.7)
                    .offset(x: -w * 0.42, y: w * 0.62)
                VStack(alignment: .leading, spacing: w * 0.05) {
                    Capsule()
                        .fill(Theme.amber.opacity(0.9))
                        .frame(width: w * 0.2, height: max(1.5, w * 0.014))
                    Text(title)
                        .font(.system(size: max(8, w * 0.125), weight: .bold, design: .serif))
                        .foregroundStyle(.white)
                        .lineLimit(5)
                        .minimumScaleFactor(0.5)
                    Spacer(minLength: 0)
                    Text(author.uppercased())
                        .font(.system(size: max(5, w * 0.058), weight: .semibold, design: .rounded))
                        .tracking(w * 0.008)
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(2)
                }
                .padding(w * 0.11)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }
}

/// A placeholder result row while a search runs: the same shape as a result row, pulsing gently.
struct SkeletonRow: View {
    @Environment(\.poyomiReduceMotion) private var reduceMotion
    @State private var shimmer = false

    var body: some View {
        HStack(spacing: 14) {
            RoundedRectangle(cornerRadius: 5).frame(width: 56, height: 84)
            VStack(alignment: .leading, spacing: 8) {
                Capsule().frame(width: 180, height: 14)
                Capsule().frame(width: 110, height: 10)
                Capsule().frame(width: 70, height: 10)
            }
            Spacer()
        }
        .foregroundStyle(Color.white.opacity(shimmer ? 0.1 : 0.04))
        .card(padding: 12, radius: Theme.Radius.row)
        .onAppear {
            // A steady placeholder when motion is reduced, rather than a pulse that never stops.
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { shimmer = true }
        }
    }
}

// MARK: - Progress

struct ProgressRing: View {
    var progress: Double
    var lineWidth: CGFloat = 10
    var tint: Color = Theme.amber
    @State private var shown = 0.0

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.08), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0.001, shown))
                .stroke(AngularGradient(colors: [tint.opacity(0.55), tint, tint], center: .center,
                                        startAngle: .degrees(0), endAngle: .degrees(360 * max(shown, 0.01))),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .shadow(color: tint.opacity(0.5), radius: lineWidth * 0.8)
        }
        .onAppear {
            withAnimation(.spring(response: 1.1, dampingFraction: 0.85).delay(0.15)) { shown = progress }
        }
        .onChange(of: progress) { _, newValue in
            withAnimation(.spring(response: 0.7, dampingFraction: 0.8)) { shown = newValue }
        }
    }
}

struct ProgressBar: View {
    var value: Double
    var tint: Color = Theme.amber
    var height: CGFloat = 4

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.1))
                Capsule()
                    .fill(tint.gradient)
                    .frame(width: max(height, geo.size.width * value))
                    .shadow(color: tint.opacity(0.6), radius: 4)
            }
        }
        .frame(height: height)
        .animation(Theme.spring, value: value)
    }
}

// MARK: - Layout

struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, width: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            width = max(width, x - spacing)
        }
        return CGSize(width: width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

// MARK: - Small components

struct TagChip: View {
    let text: String
    var symbol: String?
    var tint: Color = Theme.paper
    var filled = false

    var body: some View {
        HStack(spacing: 5) {
            if let symbol { Image(systemName: symbol).font(.system(size: 11, weight: .bold)) }
            Text(text).font(Theme.ui(13, .medium))
        }
        .foregroundStyle(filled ? Theme.ink : tint)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Capsule().fill(filled ? AnyShapeStyle(tint) : AnyShapeStyle(tint.opacity(0.1))))
        .overlay(Capsule().strokeBorder(tint.opacity(filled ? 0 : 0.18)))
    }
}

struct StatusPill: View {
    let status: ReadingStatus

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: status.symbol).font(.system(size: 9, weight: .bold))
            Text(status.shortTitle).font(Theme.ui(11, .bold))
        }
        .foregroundStyle(status.color)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(status.color.opacity(0.14)))
    }
}

struct CircleIconButton: View {
    let symbol: String
    var size: CGFloat = 44
    var action: () -> Void

    var body: some View {
        Button(action: { Haptics.tap(); action() }) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.4, weight: .semibold))
                .foregroundStyle(Theme.paper)
                .frame(width: size, height: size)
                .glassBackground(Circle())
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle(scale: 0.88))
    }
}

/// The one search field style, shared by the search sheet, global search and Discover so they match.
struct SearchField: View {
    let prompt: String
    @Binding var text: String
    var tint: Color = Theme.amber
    var isLoading = false
    var focus: FocusState<Bool>.Binding
    /// Keeps the clear button with empty text, e.g. while a submitted search is still applied.
    var showsClear = false
    var onSubmit: () -> Void = {}
    var onClear: () -> Void = {}
    @Environment(\.poyomiReduceMotion) private var reduceMotion

    private var clearVisible: Bool { !text.isEmpty || showsClear }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(tint)
                .symbolEffect(.pulse, isActive: isLoading && !reduceMotion)
            TextField(prompt, text: $text)
                .font(Theme.ui(16))
                .foregroundStyle(Theme.paper)
                .focused(focus)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .onSubmit { onSubmit() }
            if clearVisible {
                Button {
                    withAnimation(.snappy) { text = "" }
                    onClear()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 17))
                        .foregroundStyle(Theme.tertiaryText)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
                .transition(.scale.combined(with: .opacity))
            }
        }
        // The 44pt clear button brings its own trailing room.
        .padding(.leading, 16)
        .padding(.trailing, clearVisible ? 4 : 16)
        .frame(height: 52)
        .glassBackground(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
        .animation(.snappy, value: clearVisible)
    }
}

extension View {
    /// A 40pt capsule for secondary actions that sit side by side in a card (Retry, Open website).
    func compactCapsule(fill: Color, text: Color) -> some View {
        self.font(Theme.ui(14, .semibold))
            .lineLimit(1)
            .foregroundStyle(text)
            .padding(.horizontal, 16)
            .frame(height: 40)
            .background(Capsule().fill(fill))
            .overlay(Capsule().strokeBorder(Theme.hairline))
            .contentShape(Capsule())
    }
}

/// Eyebrow plus serif title at the top of a screen.
struct ScreenHeader: View {
    enum Size { case root, pushed }

    let eyebrow: String
    let title: String
    var tint: Color = Theme.amber
    var size: Size = .pushed

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(eyebrow)
                .font(Theme.ui(13, .bold))
                .textCase(.uppercase)
                .tracking(1.6)
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(title)
                .font(Theme.display(size == .root ? 42 : 32, .bold))
                .foregroundStyle(Theme.paper)
                .accessibilityAddTraits(.isHeader)
        }
    }
}

/// Marks something you already own, on covers and in rows alike.
struct InLibraryBadge: View {
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "checkmark").font(.system(size: 8, weight: .bold))
            Text("In library").font(Theme.ui(10, .bold))
        }
        .foregroundStyle(Theme.ink)
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(Capsule().fill(Theme.sage))
        .accessibilityElement(children: .combine)
    }
}

struct RatingView: View {
    var rating: Int
    var size: CGFloat = 26
    var onChange: ((Int) -> Void)?

    var body: some View {
        HStack(spacing: size * 0.28) {
            ForEach(1...5, id: \.self) { star in
                Image(systemName: star <= rating ? "star.fill" : "star")
                    .font(.system(size: size, weight: .medium))
                    .foregroundStyle(star <= rating ? AnyShapeStyle(Theme.amber.gradient) : AnyShapeStyle(Theme.tertiaryText))
                    .symbolEffect(.bounce.up, value: star <= rating)
                    .scaleEffect(star <= rating ? 1 : 0.9)
                    .animation(.spring(response: 0.35, dampingFraction: 0.5).delay(Double(star) * 0.03), value: rating)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        guard let onChange else { return }
                        Haptics.select()
                        onChange(star == rating ? 0 : star)
                    }
            }
        }
    }
}

// MARK: - Confetti

struct ConfettiBurst: View {
    var trigger: Int

    private struct Particle: Identifiable {
        let id = UUID()
        let angle: Double
        let distance: CGFloat
        let color: Color
        let size: CGSize
        let spin: Double
        let fall: CGFloat
    }

    @Environment(\.poyomiReduceMotion) private var reduceMotion
    @State private var particles: [Particle] = []
    @State private var fired = false

    var body: some View {
        ZStack {
            ForEach(particles) { p in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(p.color)
                    .frame(width: p.size.width, height: p.size.height)
                    .rotationEffect(.degrees(fired ? p.spin : 0))
                    .rotation3DEffect(.degrees(fired ? p.spin * 2 : 0), axis: (x: 1, y: 0, z: 0))
                    .offset(x: fired ? cos(p.angle) * p.distance : 0,
                            y: fired ? sin(p.angle) * p.distance + p.fall : 0)
                    .opacity(fired ? 0 : 1)
            }
        }
        .allowsHitTesting(false)
        .onChange(of: trigger) { _, _ in
            // No confetti when motion is reduced.
            guard !reduceMotion else { return }
            let palette = [Theme.amber, Theme.ember, Theme.sage, Theme.mist, Theme.paper]
            particles = (0..<46).map { _ in
                Particle(angle: Double.random(in: 0...(2 * .pi)),
                         distance: CGFloat.random(in: 80...220),
                         color: palette.randomElement() ?? Theme.amber,
                         size: CGSize(width: CGFloat.random(in: 5...9), height: CGFloat.random(in: 9...15)),
                         spin: Double.random(in: -540...540),
                         fall: CGFloat.random(in: 80...200))
            }
            fired = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
                withAnimation(.timingCurve(0.15, 0.8, 0.3, 1, duration: 1.6)) { fired = true }
            }
        }
    }
}

// MARK: - Empty state

struct FloatingCoverStack: View {
    @Environment(\.poyomiReduceMotion) private var reduceMotion
    @State private var float = false

    private let samples: [(String, String, Double)] = [
        ("Unwritten Pages", "You", 0.08),
        ("The Next Great Read", "Someone Wonderful", 0.62),
        ("A Quiet Evening", "Poyomi", 0.35),
    ]

    var body: some View {
        ZStack {
            ForEach(Array(samples.enumerated()), id: \.offset) { index, sample in
                GeneratedCover(title: sample.0, author: sample.1, hue: sample.2)
                    .frame(width: 110, height: 165)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay { BookSpineSheen().clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous)) }
                    .shadow(color: .black.opacity(0.5), radius: 14, y: 10)
                    .rotationEffect(.degrees(angle(for: index)))
                    .offset(x: CGFloat(index - 1) * 62, y: lift(for: index))
                    .zIndex(index == 1 ? 1 : 0)
            }
        }
        .frame(height: 210)
        .onAppear { setFloating(!reduceMotion) }
        .onChange(of: reduceMotion) { _, reduced in setFloating(!reduced) }
    }

    private func setFloating(_ on: Bool) {
        if on {
            withAnimation(.easeInOut(duration: 3.2).repeatForever(autoreverses: true)) { float = true }
        } else if float {
            withAnimation(Theme.fade) { float = false }
        }
    }

    private func angle(for index: Int) -> Double {
        let side = Double(index - 1)
        return side * 12 + (float ? side * 2 : 0)
    }

    private func lift(for index: Int) -> CGFloat {
        let base: CGFloat = index == 1 ? -14 : 8
        let bob: CGFloat = float ? -6 : 6
        return base + bob * (index == 1 ? 1 : -0.6)
    }
}
