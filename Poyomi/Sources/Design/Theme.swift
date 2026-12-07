import SwiftUI
import UIKit

enum Theme {
    static let ink = Color(red: 0.047, green: 0.051, blue: 0.067)
    static let inkRaised = Color(red: 0.086, green: 0.090, blue: 0.114)
    static let paper = Color(red: 0.957, green: 0.937, blue: 0.906)
    /// The accent colour picked in Settings (amber unless changed).
    static var amber: Color { AccentChoice.current.color }
    static let ember = Color(red: 0.949, green: 0.494, blue: 0.392)
    static let sage = Color(red: 0.580, green: 0.769, blue: 0.682)
    static let mist = Color(red: 0.588, green: 0.643, blue: 0.918)

    static let secondaryText = paper.opacity(0.62)
    /// 0.52 keeps 12–13pt captions above 4.5:1 contrast on `ink`.
    static let tertiaryText = paper.opacity(0.52)
    /// Opacity for rows that are visible but can't be used right now.
    static let disabledOpacity = 0.6
    static let hairline = Color.white.opacity(0.09)
    static let card = Color.white.opacity(0.055)

    static var accentGradient: LinearGradient {
        LinearGradient(colors: [amber, ember], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// Headlines: heavy, tight grotesque, like a film title card.
    static func display(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
        let heavy: Font.Weight = (weight == .bold || weight == .heavy || weight == .black) ? .heavy : .bold
        return .system(size: size, weight: heavy, design: .default)
    }

    static func ui(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .default)
    }

    static let spring = Animation.spring(response: 0.48, dampingFraction: 0.82)
    /// The plain, short fade used in place of entrance animations when motion is reduced.
    static let fade = Animation.easeOut(duration: 0.2)
    static let bouncy = Animation.spring(response: 0.42, dampingFraction: 0.62)

    /// Width of a cover in a horizontal row (Discover rows, global search rows), so covers match across screens.
    static let coverRowWidth: CGFloat = 112

    /// Corner radii, so neighbouring cards and controls agree.
    enum Radius {
        static let card: CGFloat = 24
        static let row: CGFloat = 20
        static let control: CGFloat = 18
        static let chip: CGFloat = 14
    }
}

enum Haptics {
    static func tap() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    static func soft() { UIImpactFeedbackGenerator(style: .soft).impactOccurred() }
    static func rigid() { UIImpactFeedbackGenerator(style: .rigid).impactOccurred(intensity: 0.7) }
    static func select() { UISelectionFeedbackGenerator().selectionChanged() }
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    static func warning() { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
}

// MARK: - Modifiers

struct CardModifier: ViewModifier {
    var padding: CGFloat = 18
    var radius: CGFloat = Theme.Radius.card

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
                .padding(padding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
        } else {
            materialCard(content)
        }
    }

    private func materialCard(_ content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Theme.card)
                    .overlay {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .strokeBorder(LinearGradient(colors: [Color.white.opacity(0.14), Color.white.opacity(0.03)],
                                                         startPoint: .top, endPoint: .bottom), lineWidth: 1)
                    }
            }
    }
}

extension View {
    func card(padding: CGFloat = 18, radius: CGFloat = Theme.Radius.card) -> some View {
        modifier(CardModifier(padding: padding, radius: radius))
    }

    /// Liquid Glass on iOS 26, translucent material before that.
    @ViewBuilder
    func glassBackground<S: Shape>(_ shape: S, interactive: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            self.background(.ultraThinMaterial, in: shape)
                .overlay(shape.stroke(Theme.hairline, lineWidth: 1))
        }
    }

    func staggered(_ index: Int, delayStep: Double = 0.045) -> some View {
        modifier(StaggeredAppear(index: index, step: delayStep))
    }

    func motionScrollTransition<Effect: VisualEffect>(axis: Axis,
                                                      _ effect: @escaping @Sendable (EmptyVisualEffect, ScrollTransitionPhase) -> Effect) -> some View {
        modifier(MotionScrollTransition(axis: axis, effect: effect))
    }

    func sectionTitle() -> some View {
        self.font(Theme.ui(13, .bold))
            .textCase(.uppercase)
            .tracking(1.6)
            .foregroundStyle(Theme.tertiaryText)
    }

    @ViewBuilder
    func zoomSource(_ id: UUID, in namespace: Namespace.ID?) -> some View {
        if let namespace {
            if #available(iOS 18.0, *) {
                self.matchedTransitionSource(id: id, in: namespace)
            } else {
                self
            }
        } else {
            self
        }
    }

    @ViewBuilder
    func zoomDestination(_ id: UUID, in namespace: Namespace.ID?) -> some View {
        if let namespace {
            if #available(iOS 18.0, *) {
                self.navigationTransition(.zoom(sourceID: id, in: namespace))
            } else {
                self
            }
        } else {
            self
        }
    }
}

struct StaggeredAppear: ViewModifier {
    let index: Int
    let step: Double
    @Environment(\.poyomiReduceMotion) private var reduceMotion
    @State private var shown = false

    func body(content: Content) -> some View {
        // With reduced motion the content only fades in, all at once.
        let settled = shown || reduceMotion
        return content
            .opacity(shown ? 1 : 0)
            .offset(y: settled ? 0 : 22)
            .scaleEffect(settled ? 1 : 0.96, anchor: .top)
            .onAppear {
                guard !shown else { return }
                let animation = reduceMotion ? Theme.fade
                    : Animation.spring(response: 0.55, dampingFraction: 0.84).delay(Double(min(index, 12)) * step)
                withAnimation(animation) { shown = true }
            }
    }
}

/// Scroll-driven effects (cover flow, tilting rows) that stay flat when motion is reduced. Same as
/// `scrollTransition(.interactive, axis:)`, but the effect is always handed the resting `.identity` phase then.
struct MotionScrollTransition<Effect: VisualEffect>: ViewModifier {
    let axis: Axis
    let effect: @Sendable (EmptyVisualEffect, ScrollTransitionPhase) -> Effect
    @Environment(\.poyomiReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let reduced = reduceMotion
        let effect = self.effect
        return content.scrollTransition(.interactive, axis: axis) { visual, phase in
            effect(visual, reduced ? .identity : phase)
        }
    }
}

struct PressableStyle: ButtonStyle {
    var scale: CGFloat = 0.95

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .brightness(configuration.isPressed ? -0.04 : 0)
            .animation(.spring(response: 0.28, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    var tint: Color = Theme.amber

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.ui(16, .semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 22)
            .frame(height: 52)
            .frame(maxWidth: .infinity)
            .background(Capsule().fill(tint.gradient))
            .shadow(color: tint.opacity(0.35), radius: configuration.isPressed ? 6 : 16, y: configuration.isPressed ? 3 : 8)
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.spring(response: 0.28, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.ui(16, .semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .foregroundStyle(Theme.paper)
            .padding(.horizontal, 20)
            .frame(height: 52)
            .frame(maxWidth: .infinity)
            .background(Capsule().fill(Color.white.opacity(configuration.isPressed ? 0.14 : 0.08)))
            .overlay(Capsule().strokeBorder(Theme.hairline))
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.spring(response: 0.28, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

// MARK: - Environment

private struct ZoomNamespaceKey: EnvironmentKey {
    static let defaultValue: Namespace.ID? = nil
}

private struct ReduceMotionKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var zoomNamespace: Namespace.ID? {
        get { self[ZoomNamespaceKey.self] }
        set { self[ZoomNamespaceKey.self] = newValue }
    }

    /// Whether to skip decorative motion (3D tilts, dealt-in cards, confetti). Set once at the root from the app's
    /// Reduce Motion setting and the system switch; read this instead of `accessibilityReduceMotion`.
    var poyomiReduceMotion: Bool {
        get { self[ReduceMotionKey.self] }
        set { self[ReduceMotionKey.self] = newValue }
    }
}
