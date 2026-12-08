import SwiftUI

// Shared pieces of the "profile" layout used by the series page and the Profile page: a full-bleed banner fading
// into black, a round avatar over its bottom-left edge, plain grey section labels and pill-shaped stats.

extension View {
    /// Quiet grey section heading ("Gallery", "Chapters"), in sentence case.
    func sectionLabel() -> some View {
        self.font(Theme.ui(17, .medium))
            .foregroundStyle(Theme.secondaryText)
    }
}

/// Icon beside its text with a tight gap, for the genre labels under a banner.
struct GenreLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon
            configuration.title
        }
    }
}

/// A pill with an icon and a short value: "124 chapters", "Ongoing", "4.0".
struct StatPill: View {
    let symbol: String
    let text: String
    var iconTint: Color = Theme.paper
    var chevron = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(iconTint)
            Text(text)
                .font(Theme.ui(14, .semibold))
                .foregroundStyle(Theme.paper)
                .lineLimit(1)
                .contentTransition(.numericText())
            if chevron {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Theme.tertiaryText)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 38)
        .background(Capsule().fill(Color.white.opacity(0.08)))
    }
}

/// An SF Symbol for a genre tag, so the genres under the banner carry an icon like the reference.
enum GenreSymbol {
    private static let table: [(String, String)] = [
        ("martial", "figure.martial.arts"),
        ("action", "flame.fill"),
        ("adventure", "map.fill"),
        ("fantasy", "wand.and.stars"),
        ("isekai", "sparkles"),
        ("magic", "wand.and.stars"),
        ("romance", "heart.fill"),
        ("comedy", "face.smiling"),
        ("drama", "theatermasks.fill"),
        ("horror", "eye.fill"),
        ("mystery", "magnifyingglass"),
        ("thriller", "bolt.fill"),
        ("psycholog", "brain.head.profile"),
        ("sci", "atom"),
        ("mecha", "gearshape.2.fill"),
        ("slice of life", "cup.and.saucer.fill"),
        ("sport", "figure.run"),
        ("supernatural", "moon.stars.fill"),
        ("historical", "building.columns.fill"),
        ("school", "graduationcap.fill"),
        ("music", "music.note"),
        ("cook", "fork.knife"),
        ("food", "fork.knife"),
        ("medical", "cross.case.fill"),
        ("crime", "exclamationmark.shield.fill"),
        ("military", "shield.fill"),
        ("tragedy", "cloud.rain.fill"),
        ("game", "gamecontroller.fill"),
        ("monster", "pawprint.fill"),
        ("ghost", "moon.fill"),
        ("vampire", "drop.fill"),
        ("zombie", "figure.walk"),
        ("demon", "flame"),
        ("superhero", "bolt.shield.fill"),
        ("shounen", "star.fill"), ("shonen", "star.fill"),
        ("shoujo", "sparkle"), ("shojo", "sparkle"),
        ("seinen", "person.fill"),
        ("josei", "person.fill"),
        ("manhwa", "iphone"), ("webtoon", "iphone"), ("long strip", "iphone"),
        ("manhua", "book.fill"),
        ("full color", "paintpalette.fill"),
    ]

    static func symbol(for genre: String) -> String {
        let lowered = genre.lowercased()
        return table.first { lowered.contains($0.0) }?.1 ?? "tag.fill"
    }
}
