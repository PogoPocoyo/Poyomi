import SwiftUI
import UIKit
import WebKit

/// Cover art for a series on a source, loaded through Poyomi's image cache.
struct SourceCoverView: View {
    let sourceKey: String
    let manga: SourceManga
    var cornerRadius: CGFloat = 8
    var shadow = true

    @Environment(SourceManager.self) private var sources
    /// Loaded for the cover address it was loaded for, so a reused view never shows another series' cover.
    @State private var loaded: (url: String, image: UIImage)?

    /// The cover from memory straight away when it's there, so a grid scrolled back over doesn't flash its placeholders.
    private var image: UIImage? {
        guard let url = manga.cover, !url.isEmpty else { return nil }
        if let loaded, loaded.url == url { return loaded.image }
        return SourceImageCache.cachedImage(Self.cacheKey(url))
    }

    static func cacheKey(_ url: String) -> String { "thumb|" + url }

    var body: some View {
        Rectangle()
            .fill(Color.clear)
            .aspectRatio(2 / 3, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .transition(.opacity.combined(with: .scale(scale: 1.06)))
                } else {
                    GeneratedCover(title: manga.title, author: manga.creators.first ?? "", hue: Book.stableHue(for: manga.title))
                        .overlay(ShimmerOverlay())
                }
            }
            .overlay { BookSpineSheen() }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.1), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(shadow ? 0.45 : 0), radius: 12, y: 8)
            .task(id: manga.cover) { await load() }
    }

    private func load() async {
        guard let url = manga.cover, !url.isEmpty else { return }
        let key = Self.cacheKey(url)
        if let cached = SourceImageCache.cachedImage(key) {
            // Held in state too, so the cover stays if the shared cache lets it go.
            if loaded?.image !== cached { loaded = (url, cached) }
            return
        }
        guard let data = await sources.coverData(sourceKey, url: url), !Task.isCancelled else { return }
        let decoded = await Task.detached(priority: .userInitiated) { SourceImageCache.downsample(data, maxWidth: 480) }.value
        guard let decoded, !Task.isCancelled else { return }
        SourceImageCache.remember(decoded, key)
        withAnimation(.easeOut(duration: 0.35)) { loaded = (url, decoded) }
    }
}

struct ShimmerOverlay: View {
    @State private var phase: CGFloat = -1

    var body: some View {
        GeometryReader { geo in
            LinearGradient(colors: [.clear, .white.opacity(0.12), .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: geo.size.width * 0.8)
                .offset(x: phase * geo.size.width * 1.4)
                .blendMode(.plusLighter)
        }
        .allowsHitTesting(false)
        .onAppear {
            withAnimation(.linear(duration: 1.4).repeatForever(autoreverses: false)) { phase = 1.2 }
        }
    }
}

struct SourceIcon: View {
    let url: String?
    let name: String
    var size: CGFloat = 34

    var body: some View {
        AsyncImage(url: url.flatMap { URL(string: $0) }, transaction: Transaction(animation: .easeOut)) { phase in
            if case .success(let image) = phase {
                image.resizable().scaledToFill()
            } else {
                ZStack {
                    LinearGradient(colors: [Color(hue: Book.stableHue(for: name), saturation: 0.5, brightness: 0.6),
                                            Color(hue: Book.stableHue(for: name), saturation: 0.6, brightness: 0.35)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    Text(String(name.prefix(1)).uppercased())
                        .font(.system(size: size * 0.45, weight: .bold, design: .serif))
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).strokeBorder(Color.white.opacity(0.12)))
    }
}

/// Visible browser for a source's website, used to pass bot checks or log in. Cookies are shared with source requests.
struct SourceWebsiteView: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SourceWebView(url: url)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle(url.host ?? "Website")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") {
                            Task {
                                await SourceHost.syncWebCookies()
                                dismiss()
                            }
                        }
                        .fontWeight(.bold)
                    }
                }
        }
    }
}

private struct SourceWebView: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.customUserAgent = SourceHost.userAgent
        web.allowsBackForwardNavigationGestures = true
        web.load(URLRequest(url: url))
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {}
}

/// 3D flip-and-rise entrance, re-run whenever `generation` changes. Delays ripple diagonally across the grid.
/// With reduced motion it's a plain, simultaneous fade.
struct DealIn: ViewModifier {
    let index: Int
    var columns: Int = 3
    var generation: Int = 0
    @Environment(\.poyomiReduceMotion) private var reduceMotion
    @State private var shown = false

    func body(content: Content) -> some View {
        let settled = shown || reduceMotion
        return content
            .rotation3DEffect(.degrees(settled ? 0 : -78), axis: (x: 0.25, y: 1, z: 0), anchor: .leading, perspective: 0.55)
            .scaleEffect(settled ? 1 : 0.72, anchor: .bottom)
            .offset(y: settled ? 0 : 46)
            .opacity(shown ? 1 : 0)
            .blur(radius: settled ? 0 : 8)
            .onAppear { reveal() }
            .onChange(of: generation) { _, _ in
                withAnimation(.easeIn(duration: 0.14)) { shown = false }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { reveal() }
            }
    }

    private func reveal() {
        guard !reduceMotion else {
            withAnimation(Theme.fade) { shown = true }
            return
        }
        let columns = max(1, columns)
        let wave = index < 18 ? Double(index / columns + index % columns) * 0.055 : 0
        withAnimation(.spring(response: 0.62, dampingFraction: 0.72).delay(wave)) { shown = true }
    }
}

extension View {
    func dealIn(_ index: Int, columns: Int = 3, generation: Int = 0) -> some View {
        modifier(DealIn(index: index, columns: columns, generation: generation))
    }
}

/// A source failure in plain words. Retry leads; the website button only appears for a bot check, where opening the
/// site is the fix. Engine traps keep their raw text behind "Details".
struct SourceProblemView: View {
    let message: String
    var challengeSite: URL?
    var onRetry: () -> Void
    var onOpenWebsite: (URL) -> Void
    @State private var showDetails = false

    var body: some View {
        let friendly = SourceError.userMessage(forText: message)
        VStack(spacing: 14) {
            Image(systemName: challengeSite == nil ? "exclamationmark.triangle" : "checkmark.shield")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(Theme.ember)
            VStack(spacing: 6) {
                Text(friendly.title)
                    .font(Theme.ui(15, .semibold))
                    .foregroundStyle(Theme.paper)
                if let detail = friendly.detail {
                    Text(detail)
                        .font(Theme.ui(14))
                        .foregroundStyle(Theme.secondaryText)
                }
            }
            .multilineTextAlignment(.center)
            if let challengeSite {
                HStack(spacing: 10) {
                    Button("Retry") { onRetry() }
                        .buttonStyle(SecondaryButtonStyle())
                    Button("Open website") { onOpenWebsite(challengeSite) }
                        .buttonStyle(PrimaryButtonStyle(tint: Theme.ember))
                }
            } else {
                Button("Retry") { onRetry() }
                    .buttonStyle(PrimaryButtonStyle(tint: Theme.ember))
                    .frame(maxWidth: 240)
            }
            if let raw = friendly.raw {
                DisclosureGroup("Details", isExpanded: $showDetails) {
                    Text(raw)
                        .font(Theme.ui(12))
                        .foregroundStyle(Theme.tertiaryText)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 6)
                }
                .font(Theme.ui(12, .semibold))
                .tint(Theme.tertiaryText)
                .frame(maxWidth: 300)
            }
        }
        .frame(maxWidth: .infinity)
    }
}
