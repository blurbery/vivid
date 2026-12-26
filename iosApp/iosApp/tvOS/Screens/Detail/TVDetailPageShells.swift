#if os(tvOS)
import SwiftUI

/// The native movie and series page: a fixed backdrop, the material that
/// rises as the page scrolls, and a hero that snaps away to reveal the
/// shelves under the title's logo. The scroll position lives in
/// `TVDetailFoldScrolling`, so scrolling never rebuilds the hero or shelves.
struct TVDetailNativeShell<Hero: View, Shelves: View>: View {
    let backdropUrl: String?
    let backdropThumbhash: String?
    let logoUrl: String?
    let title: String
    /// Keeps the hero's logo fixed in its corner, at the same size, while
    /// the page moves between the hero and the shelves: the hero fades out
    /// under it and the shelves fade in below it. The hero then draws no
    /// logo of its own and the shelves get no shelf logo.
    var pinsLogo = false
    /// The movie and series pages: the logo centred over the details, on one
    /// background that carries through from the opening screen to the
    /// shelves. Pins the logo too.
    var isCentred = false
    var hasShelves = true
    /// The lower page is the list: exactly one screen, drawn edge to edge.
    var isList = false
    /// Built for the showcase height.
    @ViewBuilder let hero: (CGFloat) -> Hero
    @ViewBuilder let shelves: () -> Shelves

    /// The hero's height on a viewport of the given height.
    static func showcaseHeight(forViewportHeight height: CGFloat) -> CGFloat {
        max(800, height - 100)
    }

    var body: some View {
        GeometryReader { proxy in
            let viewport = proxy.size
            let showcase = Self.showcaseHeight(forViewportHeight: viewport.height)
            ZStack {
                Color.black
                if let backdropUrl {
                    CachedAsyncImage(
                        url: backdropUrl,
                        targetSize: viewport,
                        thumbhash: backdropThumbhash,
                        contentMode: .fill
                    )
                    .frame(width: viewport.width, height: viewport.height)
                    .clipped()
                }
                scrollContent(viewport: viewport, showcase: showcase)
            }
            .frame(width: viewport.width, height: viewport.height)
        }
        .ignoresSafeArea()
    }

    private func scrollContent(viewport: CGSize, showcase: CGFloat) -> some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 26) {
                hero(showcase)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .focusSection()
                    .modifier(TVDetailFoldFade(part: .hero, showcaseHeight: showcase, isEnabled: pinsLogo || isCentred))
                // A single suggestion has no second screen to scroll into.
                if isList {
                    shelves()
                        .frame(maxWidth: .infinity)
                        .frame(height: viewport.height - 26, alignment: .topLeading)
                        .modifier(TVDetailFoldFade(part: .shelves, showcaseHeight: showcase))
                } else if hasShelves {
                    shelves()
                        .padding(.top, pinsLogo || isCentred ? TVDetailHeroLayout.pinnedLogoShelfInset : 150)
                        .padding(.horizontal, TVDetailHeroLayout.horizontalInset)
                        .padding(.bottom, TVDetailHeroLayout.pageBottomPadding)
                        // At least a screen tall, so a page with few shelves
                        // can still scroll the whole hero away.
                        .frame(maxWidth: .infinity, minHeight: viewport.height - 26, alignment: .topLeading)
                        .overlay(alignment: .top) {
                            if !pinsLogo, !isCentred {
                                TVDetailShelfLogo(logoUrl: logoUrl, title: title)
                            }
                        }
                        .modifier(TVDetailFoldFade(part: .shelves, showcaseHeight: showcase, isEnabled: pinsLogo || isCentred))
                }
            }
            .scrollTargetLayout()
        }
        .scrollClipDisabled()
        .modifier(TVDetailFlightFade(isEnabled: isCentred))
        .modifier(TVDetailFoldScrolling(
            viewportSize: viewport,
            showcaseHeight: showcase,
            logoThreshold: TVDetailHeroLayout.logoTopInset + TVDetailHeroLayout.logoHeight,
            pinnedLogo: pinsLogo ? TVDetailHeroLogo(logoUrl: logoUrl, title: title) : nil,
            centred: isCentred
                ? TVDetailCentredArtwork(logoUrl: logoUrl, title: title, backdropUrl: backdropUrl, backdropThumbhash: backdropThumbhash)
                : nil
        ))
    }
}

/// The older layout's surface: black under a tint sampled from the
/// backdrop.
struct TVDetailStandardSurface<Content: View>: View {
    let backdropUrl: String?
    @ViewBuilder let content: () -> Content

    private static var defaultTint: Color { Color(red: 0.04, green: 0.12, blue: 0.14) }

    @State private var tint = Self.defaultTint

    var body: some View {
        ZStack {
            Color.black
            tint.opacity(0.42)
            content()
        }
        .ignoresSafeArea()
        .task(id: backdropUrl) {
            guard let raw = backdropUrl, let url = URL(string: raw) else {
                tint = Self.defaultTint
                return
            }
            if let cached = HeroBackdropPalette.cachedTint(for: url) {
                tint = cached
            }
            let sampled = await HeroBackdropPalette.tintColor(for: url)
            guard !Task.isCancelled, let sampled else { return }
            tint = sampled
        }
    }
}

/// Darkens the older layout below its first shelf, so the rails sit on
/// black while the hero keeps its tint.
struct TVDetailLowerBackground: View {
    var body: some View {
        let cardHeight = TVEpisodeRail.defaultCardHeight
        VStack(spacing: 0) {
            Color.clear
                .frame(height: 52 + 8 + 14 + 12 + cardHeight / 2)
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black.opacity(0.12), location: 0.25),
                    .init(color: .black.opacity(0.5), location: 0.55),
                    .init(color: .black.opacity(0.88), location: 0.82),
                    .init(color: .black, location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: cardHeight + 40)
            Color.black
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A shelf section: its header and content.
struct TVDetailSection<Content: View>: View {
    let title: LocalizedStringKey
    var spacing: CGFloat = TVDetailHeroLayout.sectionHeaderSpacing
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            TVDetailSectionHeader(title)
            content()
        }
    }
}
#endif
