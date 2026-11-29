import SwiftUI
import UIKit

enum Theme {
    static let ink = Color(red: 0.047, green: 0.051, blue: 0.067)
    static let inkRaised = Color(red: 0.086, green: 0.090, blue: 0.114)
    static let paper = Color(red: 0.957, green: 0.937, blue: 0.906)
    static let amber = Color(red: 0.925, green: 0.733, blue: 0.459)
    static let ember = Color(red: 0.949, green: 0.494, blue: 0.392)
    static let sage = Color(red: 0.580, green: 0.769, blue: 0.682)
    static let mist = Color(red: 0.588, green: 0.643, blue: 0.918)

    static let secondaryText = paper.opacity(0.62)
    static let tertiaryText = paper.opacity(0.38)
    static let hairline = Color.white.opacity(0.09)
    static let card = Color.white.opacity(0.055)

    static let accentGradient = LinearGradient(colors: [amber, ember], startPoint: .topLeading, endPoint: .bottomTrailing)

    static func display(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .serif)
    }

    static func ui(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }

    static let spring = Animation.spring(response: 0.48, dampingFraction: 0.82)
    static let bouncy = Animation.spring(response: 0.42, dampingFraction: 0.62)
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
    var radius: CGFloat = 26

    func body(content: Content) -> some View {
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
    func card(padding: CGFloat = 18, radius: CGFloat = 26) -> some View {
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
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 22)
            .scaleEffect(shown ? 1 : 0.96, anchor: .top)
            .onAppear {
                guard !shown else { return }
                withAnimation(.spring(response: 0.55, dampingFraction: 0.84).delay(Double(min(index, 12)) * step)) {
                    shown = true
                }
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

extension EnvironmentValues {
    var zoomNamespace: Namespace.ID? {
        get { self[ZoomNamespaceKey.self] }
        set { self[ZoomNamespaceKey.self] = newValue }
    }
}
