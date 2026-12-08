import Observation
import SwiftUI
import UIKit

/// How far the current tab has scrolled. A separate object, so only the background redraws while scrolling, not the
/// whole screen.
@Observable
final class ScrollFade {
    var offset: CGFloat = 0
    /// Offsets past this look the same (the background has faded out), so they're stored as this.
    static let maxOffset: CGFloat = 240
}

/// The main tabs' background: a slowly drifting gradient at the top, coloured from the highlighted book, that fades
/// to pure black further down the screen and fades away completely as the content scrolls.
struct BookGradientBackground: View {
    /// The highlighted book's colour; the gradient's palette is built around it.
    var tint: Color
    /// The current tab's scroll position.
    var fade: ScrollFade
    /// Scroll distance over which the gradient fades to black.
    var fadeDistance: CGFloat = 220
    @Environment(\.poyomiReduceMotion) private var reduceMotion
    @State private var driftA = false
    @State private var driftB = false

    var body: some View {
        let palette = BookPalette(tint)
        // Read here, in `body`, so a scroll redraws this view alone.
        let visibility = 1 - Double(min(1, max(0, fade.offset / fadeDistance)))
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            ZStack(alignment: .top) {
                Color.black
                // Soft blobs drawn as radial gradients rather than blurred shapes: a blur filter is redone on every
                // frame of the drift, while a gradient layer is drawn once and only moved.
                ZStack {
                    blob(palette.base, width: w * 1.1, height: w * 1.1, softness: 90)
                        .offset(x: driftA ? w * 0.24 : -w * 0.3, y: driftA ? -h * 0.12 : -h * 0.2)
                    blob(palette.deep, width: w * 1.0, height: w * 1.0, softness: 100)
                        .offset(x: driftB ? -w * 0.32 : w * 0.3, y: driftB ? -h * 0.18 : -h * 0.08)
                    blob(palette.light, width: w * 0.9, height: w * 0.62, softness: 80)
                        .offset(x: driftA ? -w * 0.12 : w * 0.16, y: driftB ? h * 0.02 : -h * 0.06)
                }
                .frame(width: w, height: h * 0.5)
                .opacity(0.78)
                // Ends in pure black well above the bottom of the screen.
                .mask {
                    LinearGradient(stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black.opacity(0.7), location: 0.3),
                        .init(color: .black.opacity(0.2), location: 0.65),
                        .init(color: .clear, location: 1),
                    ], startPoint: .top, endPoint: .bottom)
                }
                .opacity(visibility)
                .animation(.easeInOut(duration: 1.2), value: palette)
            }
            .frame(width: w, height: h)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { setDrifting(!reduceMotion) }
        .onChange(of: reduceMotion) { _, reduced in setDrifting(!reduced) }
    }

    /// A shape of `width` × `height` with edges blurred over about `softness` points, as one gradient.
    private func blob(_ color: Color, width: CGFloat, height: CGFloat, softness: CGFloat) -> some View {
        let size = max(width, height) + softness * 2
        return EllipticalGradient(stops: [
            .init(color: color, location: 0),
            .init(color: color, location: max(0, (max(width, height) / 2 - softness) / (size / 2))),
            .init(color: color.opacity(0.5), location: (max(width, height) / 2) / (size / 2)),
            .init(color: color.opacity(0), location: 1),
        ], center: .center)
        .frame(width: width + softness * 2, height: height + softness * 2)
        .allowsHitTesting(false)
    }

    /// The drift is decorative; it stays put when motion is reduced.
    private func setDrifting(_ on: Bool) {
        if on {
            withAnimation(.easeInOut(duration: 13).repeatForever(autoreverses: true)) { driftA = true }
            withAnimation(.easeInOut(duration: 19).repeatForever(autoreverses: true)) { driftB = true }
        } else if driftA || driftB {
            // A plain animation replaces the repeating ones, which stops them.
            withAnimation(Theme.fade) {
                driftA = false
                driftB = false
            }
        }
    }
}

/// Three related colours from one book colour: the colour itself, a deeper neighbour and a lighter one.
struct BookPalette: Equatable {
    let base: Color
    let deep: Color
    let light: Color

    init(_ tint: Color) {
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        UIColor(tint).getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        let h = Double(hue), s = Double(saturation), b = Double(brightness)
        func wrap(_ value: Double) -> Double { (value + 1).truncatingRemainder(dividingBy: 1) }
        base = Color(hue: h, saturation: min(1, s * 1.1 + 0.05), brightness: min(0.9, max(0.45, b)))
        deep = Color(hue: wrap(h + 0.06), saturation: min(1, s + 0.2), brightness: min(0.6, max(0.3, b * 0.6)))
        light = Color(hue: wrap(h - 0.05), saturation: max(0.2, s * 0.7), brightness: min(1, max(0.6, b + 0.1)))
    }
}

/// How far a tab's vertical scroll content sits above its resting position, in points (0 at rest).
struct ScrollFadeOffsetKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// The colour of the book a tab is highlighting, if any.
struct HighlightedBookTintKey: PreferenceKey {
    static let defaultValue: Color? = nil
    static func reduce(value: inout Color?, nextValue: () -> Color?) { value = nextValue() ?? value }
}

extension View {
    /// Put on the top-level content of a tab's vertical `ScrollView`, so the background can fade as it scrolls.
    func reportsScrollFade() -> some View {
        background(alignment: .top) {
            GeometryReader { proxy in
                Color.clear.preference(key: ScrollFadeOffsetKey.self, value: max(0, -proxy.frame(in: .scrollView).minY))
            }
        }
    }

    /// Tints the main tabs' background gradient with this book's colour.
    func highlightsBook(_ book: Book?) -> some View {
        preference(key: HighlightedBookTintKey.self, value: book?.tint)
    }
}
