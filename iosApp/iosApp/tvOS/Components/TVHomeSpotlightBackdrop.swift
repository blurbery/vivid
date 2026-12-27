#if os(tvOS)
import SwiftUI
import Observation

/// The carousel's position, for the glow behind Home. Only the glow
/// observes it, so a slide change doesn't invalidate the feed.
@Observable
final class TVHomeSpotlightAmbience {
    var position: Int?
    /// Home has settled on its rows: the carousel waits, with its progress
    /// pill hidden and the slide's time reset.
    var recessed = false
    /// Home is scrolled off its top. Not observed.
    @ObservationIgnored var scrolledDown = false
    /// Which way Home is heading next: down to the rows, or back up. It
    /// only changes when Home's scroll comes to rest, where the focus pull
    /// is either not showing at all or fully sharp, so the layers that
    /// redraw for it show no change. They read it here and hand it to
    /// their effects by value, so nothing shared is read while Home moves.
    var pullsDown = true
    /// The carousel is sliding between cards. Only the shading around the
    /// picture reads it: that shading is fitted to a picture at rest, so it
    /// steps aside while the pictures move.
    var sliding = false
    /// The card on show has its picture and logo. Until then the card, the
    /// blurred backdrop and the shading stay out, and they come in
    /// together, so Home never opens on a block of colour and plain text
    /// that the artwork then snaps over.
    var ready = false

    /// Home's scroll came to rest. `recessed` redraws the carousel, so it
    /// follows the scroll actually stopping on the rows: never the middle of
    /// the move, and never a Down press that had no row to go to.
    func scrollSettled() {
        if recessed != scrolledDown { recessed = scrolledDown }
        // At rest on the rows the next move is back up; at the top, down.
        if pullsDown == scrolledDown { pullsDown = !scrolledDown }
    }

    /// Focus is back on the Spotlight; don't wait for the scroll to finish.
    func comeForward() {
        if recessed { recessed = false }
    }
}

/// An opaque backdrop in the current slide's colour behind the top of Home:
/// brightest at the top right, darkest at the bottom left. It covers the
/// first screen and fades out below it, so it ends without an edge. A new slide's colour fades in over the old one;
/// only opacity animates.
struct TVHomeSpotlightGlow: View {
    let ambience: TVHomeSpotlightAmbience
    let slides: [TVHomeSpotlightSlide]
    /// Where the carousel starts, until it reports a position.
    let initialPosition: Int

    @State private var front: Color?
    @State private var back: Color?
    @State private var frontOpacity: Double = 0
    @State private var run = 0
    @AppStorage(TVThemeMode.storageKey) private var themeMode = TVThemeMode.defaultValue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Adaptive draws its own backdrop behind every root page instead.
    private var isEnabled: Bool { themeMode == .spotlightOnly }

    /// Solid for the whole first screen, then fading out below it.
    private static let height: CGFloat = 1620
    private static let solidHeight: CGFloat = 1100

    var body: some View {
        ZStack {
            if isEnabled {
                if let back { backdrop(back) }
                if let front { backdrop(front).opacity(frontOpacity) }
                if back != nil || front != nil {
                    grain.opacity(back != nil ? 1 : frontOpacity)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: isEnabled ? artworkURL : nil) {
            // Off: the theme shows as before and no colour is looked up.
            guard isEnabled else {
                front = nil
                back = nil
                return
            }
            // A slide with no artwork has no colour of its own; don't leave
            // the last slide's showing.
            guard let string = artworkURL, let url = URL(string: string) else {
                hide()
                return
            }
            let cached = TVHomeMetadataCache.shared.cachedSpotlightTint(for: url)
            let prepared: Color?
            if let cached { prepared = cached } else {
                prepared = await TVHomeMetadataCache.shared.preparedSpotlightTint(for: url)
            }
            guard !Task.isCancelled else { return }
            if let tint = prepared { show(tint) } else { hide() }
        }
    }

    /// The artwork the current slide shows. Worked out here from the live
    /// slides, so it follows a reload that changes the slide in place and an
    /// episode's series background arriving after the slide first appears.
    private var artworkURL: String? {
        guard !slides.isEmpty else { return nil }
        let position = ambience.position ?? initialPosition
        let slide = slides[((position % slides.count) + slides.count) % slides.count]
        return slide.content.backdropUrl ?? slide.content.fallbackArtworkUrl
    }

    /// The first screen is the plain gradient. Only the strip below it,
    /// off screen until Home scrolls, is masked to fade out; both pieces
    /// are windows onto the same gradient, so they meet without a seam.
    private func backdrop(_ tint: Color) -> some View {
        VStack(spacing: 0) {
            wash(tint)
                .frame(height: Self.height)
                .frame(height: Self.solidHeight, alignment: .top)
                .clipped()
            wash(tint)
                .frame(height: Self.height)
                .frame(height: Self.height - Self.solidHeight, alignment: .bottom)
                .clipped()
                .mask { LinearGradient(colors: [.white, .clear], startPoint: .top, endPoint: .bottom) }
        }
    }

    private func wash(_ tint: Color) -> some View {
        TVThemeWash.gradient(tint)
    }

    /// A fixed, faint grain over the colour that gives it a matte finish and
    /// breaks up banding in the dark ramp. It's one small tile drawn once and
    /// repeated, it never animates, and it's dark on average so it doesn't
    /// grey out the colour under it.
    /// Like the backdrop, only the strip below the first screen is masked.
    private var grain: some View {
        VStack(spacing: 0) {
            grainTiles.frame(height: Self.solidHeight)
            grainTiles
                .frame(height: Self.height - Self.solidHeight)
                .mask { LinearGradient(colors: [.white, .clear], startPoint: .top, endPoint: .bottom) }
        }
        .opacity(0.04)
    }

    private var grainTiles: some View {
        Image(uiImage: TVThemeWash.grainTile)
            .resizable(resizingMode: .tile)
            .interpolation(.none)
    }


    /// Fades the backdrop out to the theme.
    private func hide() {
        guard front != nil || back != nil else { return }
        run += 1
        let token = run
        var snap = Transaction(animation: nil)
        snap.disablesAnimations = true
        withTransaction(snap) { back = nil }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 1.6)) {
            frontOpacity = 0
        } completion: {
            if token == run { front = nil }
        }
    }

    /// The colour on show drops behind and the new one fades in over it.
    private func show(_ tint: Color) {
        run += 1
        let token = run
        var snap = Transaction(animation: nil)
        snap.disablesAnimations = true
        withTransaction(snap) {
            if let front, frontOpacity > 0.5 { back = front }
            front = tint
            frontOpacity = 0
        }
        DispatchQueue.main.async {
            guard token == run else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 1.6)) {
                frontOpacity = 1
            } completion: {
                // The colour underneath is fully covered now; stop drawing it.
                if token == run { back = nil }
            }
        }
    }
}

/// The slide the carousel is showing, for the layers drawn around it.
@MainActor
private func tvHomeSpotlightArtworkURL(
    _ ambience: TVHomeSpotlightAmbience, slides: [TVHomeSpotlightSlide], initialPosition: Int
) -> String? {
    guard !slides.isEmpty else { return nil }
    let position = ambience.position ?? initialPosition
    let slide = slides[((position % slides.count) + slides.count) % slides.count]
    return slide.content.backdropUrl ?? slide.content.fallbackArtworkUrl
}

/// The current slide's artwork across the whole first screen, blurred and
/// darkened. It's laid out exactly as the card lays out its picture, so the
/// card reads as a sharp section of the same picture, lifted off the screen.
///
/// It is drawn at a quarter of the screen, blurred and darkened there and
/// kept as one small flat image, so at rest nothing is blurred live. As
/// Home leaves for the rows it is held in place and the second half of the
/// focus pull (see `TVHomeSpotlightCarousel.pullRadius`) blurs that small
/// image further, then it fades into the page.
struct TVHomeSpotlightBlurBackdrop: View {
    let ambience: TVHomeSpotlightAmbience
    let slides: [TVHomeSpotlightSlide]
    let initialPosition: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func picture(_ url: String, down: Bool) -> some View {
        let screen = TVHomeSpotlightCarousel.screen
        let shrink = TVHomeSpotlightCarousel.pullShrink
        let small = CGSize(width: screen.width / shrink, height: screen.height / shrink)
        return TVSpotlightBackdropImage(url: url, size: small, fillsViewport: true)
            .blur(radius: TVHomeSpotlightCarousel.restRadius / shrink, opaque: true)
            .overlay { Color.black.opacity(TVHomeSpotlightCarousel.restShade) }
            .frame(width: small.width, height: small.height)
            .clipped()
            // Ends softly just above the bottom of the first screen.
            .mask {
                LinearGradient(stops: [
                    .init(color: .white, location: 0),
                    .init(color: .white, location: 0.96),
                    .init(color: .clear, location: 1)
                ], startPoint: .top, endPoint: .bottom)
            }
            .drawingGroup()
            // On the small image, before it's stretched: a sixteenth of the
            // pixels a full-screen blur would work on.
            // It also holds the picture in place while Home scrolls and
            // fades it out at the end. All in this one effect: an effect
            // further out would move this view, and it would then read its
            // own position as not having scrolled at all.
            .visualEffect { content, proxy in
                let travelled = max(0, -proxy.frame(in: .scrollView(axis: .vertical)).minY)
                return content
                    .blur(radius: TVHomeSpotlightCarousel.backdropExtraRadius(travelled: travelled, down: down) / shrink)
                    .offset(y: travelled / shrink)
                    .opacity(TVHomeSpotlightCarousel.leavingOpacity(travelled: travelled, down: down))
            }
            .scaleEffect(shrink, anchor: .topLeading)
            .frame(width: screen.width, height: screen.height, alignment: .topLeading)
    }

    var body: some View {
        let artworkURL = tvHomeSpotlightArtworkURL(ambience, slides: slides, initialPosition: initialPosition)
        let down = ambience.pullsDown
        ZStack(alignment: .top) {
            if let artworkURL {
                picture(artworkURL, down: down)
                    .id(artworkURL)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: TVHomeSpotlightCarousel.screen.height, alignment: .top)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.8), value: artworkURL)
        // Out of the way while a title is open. The card zooms into its
        // page, and this second copy of the same picture, left around it,
        // read as the picture splitting in two. It returns as Back starts,
        // so it is already there around the card while the picture shrinks.
        .opacity(TVSpotlightLogoFlight.shared.hidesHomeBackdrop ? 0 : 1)
        .animation(.easeOut(duration: TVSpotlightLogoFlight.shared.hidesHomeBackdrop ? 0.12 : 0.3),
                   value: TVSpotlightLogoFlight.shared.hidesHomeBackdrop)
        .opacity(ambience.ready ? 1 : 0)
        .animation(.easeOut(duration: TVHomeSpotlightCarousel.arrival), value: ambience.ready)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Shades the space around the Spotlight's picture so it reads as the
/// inside of a recess with the picture as its far wall: clear at the
/// picture's edge and darker towards the screen's, the same on every side
/// and blurred into one smooth falloff. No lines or light are drawn. Held
/// and faded with the picture when Home scrolls, hidden while a title's
/// zoom is in the air, and out of the way while the carousel slides, as it
/// is fitted to a picture at rest.
struct TVHomeSpotlightTunnel: View {
    let ambience: TVHomeSpotlightAmbience
    @AppStorage(TVSpotlightStyle.storageKey) private var style = TVSpotlightStyle.defaultValue

    var body: some View {
        let screen = TVHomeSpotlightCarousel.screen
        // In a view of its own with only the picture's height passed in, so
        // it is drawn once and not again each time the fades below change.
        TVHomeSpotlightTunnelShading(pictureHeight: style.pictureHeight)
        .frame(width: screen.width, height: screen.height)
        // Held in place and gone early in the scroll to the rows, read from
        // this view's own layout as the backdrop does.
        .visualEffect { content, proxy in
            let travelled = max(0, -proxy.frame(in: .scrollView(axis: .vertical)).minY)
            return content
                .offset(y: travelled)
                .opacity(Double(1 - min(1, travelled / (TVHomeSpotlightCarousel.pullTravel * 0.3))))
        }
        .opacity(TVSpotlightLogoFlight.shared.hidesHomeBackdrop ? 0 : 1)
        .animation(.easeOut(duration: TVSpotlightLogoFlight.shared.hidesHomeBackdrop ? 0.12 : 0.3),
                   value: TVSpotlightLogoFlight.shared.hidesHomeBackdrop)
        .opacity(ambience.ready ? 1 : 0)
        .animation(.easeOut(duration: TVHomeSpotlightCarousel.arrival), value: ambience.ready)
        // Out quickly as a slide starts to move, back gently once the new
        // picture has landed.
        .opacity(ambience.sliding ? 0 : 1)
        .animation(.easeInOut(duration: ambience.sliding ? 0.12 : 0.5), value: ambience.sliding)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The shading itself: see `TVHomeSpotlightTunnel`.
private struct TVHomeSpotlightTunnelShading: View {
    let pictureHeight: CGFloat

    /// How dark each side gets at the screen's edge: top, right, floor,
    /// left. All the same, so the sides meet without a visible join.
    private static let depths: [Double] = [0.5, 0.5, 0.5, 0.5]

    var body: some View {
        Canvas(rendersAsynchronously: false) { context, size in
            // Blurred as it is drawn, so the four sides run into each other
            // with no crease at the corners; and drawn past the screen's
            // edges, so the blur doesn't lighten them.
            context.addFilter(.blur(radius: 30))
            let outer = CGRect(origin: .zero, size: size).insetBy(dx: -90, dy: -90)
            let inset = TVHomeSpotlightCarousel.artworkInset
            let inner = CGRect(x: inset.x, y: inset.y, width: size.width - inset.x * 2,
                               height: pictureHeight)
            func corners(_ rect: CGRect) -> [CGPoint] {
                [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                 CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)]
            }
            let near = corners(outer), far = corners(inner)
            // The four sides, each darker towards the viewer.
            let mids: [(CGPoint, CGPoint)] = [
                (CGPoint(x: inner.midX, y: inner.minY), CGPoint(x: inner.midX, y: outer.minY)),
                (CGPoint(x: inner.maxX, y: inner.midY), CGPoint(x: outer.maxX, y: inner.midY)),
                (CGPoint(x: inner.midX, y: inner.maxY), CGPoint(x: inner.midX, y: outer.maxY)),
                (CGPoint(x: inner.minX, y: inner.midY), CGPoint(x: outer.minX, y: inner.midY))
            ]
            for side in 0..<4 {
                let next = (side + 1) % 4
                var wall = Path()
                wall.move(to: far[side]); wall.addLine(to: far[next])
                wall.addLine(to: near[next]); wall.addLine(to: near[side]); wall.closeSubpath()
                let depth = Self.depths[side]
                let shade = Gradient(stops: [
                    .init(color: .black.opacity(0), location: 0),
                    .init(color: .black.opacity(depth * 0.5), location: 0.5),
                    .init(color: .black.opacity(depth), location: 1)
                ])
                context.fill(wall, with: .linearGradient(shade, startPoint: mids[side].0, endPoint: mids[side].1))
            }
        }
    }
}

/// The first part of the focus pull, over the card: a small copy of the
/// card's picture in the card's shape, and a shade the same shape over it.
/// The copy comes in over the card at once, while it is still as sharp as
/// the card, so the swap can't be seen; the card is then hidden and never
/// shown half faded. From there the copy goes out of focus and darkens
/// until it matches the blurred backdrop around it, and its edge softens
/// into the backdrop as it does. Once they match it steps aside and the
/// backdrop carries the blur on.
///
/// Both pieces are small flat images with the card's shape drawn into
/// them, so each frame only changes their blur and opacity: nothing is
/// clipped or faded as a group while Home moves.
struct TVHomeSpotlightFocusPull: View {
    let ambience: TVHomeSpotlightAmbience
    let slides: [TVHomeSpotlightSlide]
    let initialPosition: Int
    @AppStorage(TVSpotlightStyle.storageKey) private var style = TVSpotlightStyle.defaultValue

    /// One piece: `content` at a quarter of the screen with the card's
    /// shape cut out of it, blurred live on that small image.
    private func piece(_ content: some View, down: Bool, opacity: @escaping @Sendable (CGFloat) -> Double) -> some View {
        let screen = TVHomeSpotlightCarousel.screen
        let shrink = TVHomeSpotlightCarousel.pullShrink
        let small = CGSize(width: screen.width / shrink, height: screen.height / shrink)
        let inset = TVHomeSpotlightCarousel.artworkInset
        return content
            .frame(width: small.width, height: small.height)
            .clipped()
            .mask {
                RoundedRectangle(cornerRadius: 22 / shrink)
                    .padding(.horizontal, inset.x / shrink)
                    .padding(.top, inset.y / shrink)
                    .padding(.bottom, (screen.height - inset.y - style.pictureHeight) / shrink)
            }
            .drawingGroup()
            // Blur, opacity and holding it in place, all in this one effect
            // and read from this view's own layout (see the backdrop).
            .visualEffect { content, proxy in
                let travelled = max(0, -proxy.frame(in: .scrollView(axis: .vertical)).minY)
                return content
                    .blur(radius: TVHomeSpotlightCarousel.pullRadius(travelled: travelled, down: down) / shrink)
                    .offset(y: travelled / shrink)
                    .opacity(opacity(travelled))
            }
            .scaleEffect(shrink, anchor: .topLeading)
            .frame(width: screen.width, height: screen.height, alignment: .topLeading)
    }

    var body: some View {
        let screen = TVHomeSpotlightCarousel.screen
        let shrink = TVHomeSpotlightCarousel.pullShrink
        let small = CGSize(width: screen.width / shrink, height: screen.height / shrink)
        let down = ambience.pullsDown
        ZStack(alignment: .topLeading) {
            if let url = tvHomeSpotlightArtworkURL(ambience, slides: slides, initialPosition: initialPosition) {
                piece(TVSpotlightBackdropImage(url: url, size: small, fillsViewport: true), down: down) {
                    TVHomeSpotlightCarousel.pullOpacity(travelled: $0, down: down)
                }
                .id(url)
                piece(Color.black, down: down) {
                    TVHomeSpotlightCarousel.pullOpacity(travelled: $0, down: down)
                        * TVHomeSpotlightCarousel.pullShade(travelled: $0, down: down)
                }
            }
        }
        .frame(width: screen.width, height: screen.height, alignment: .topLeading)
        // The overlay hangs from the card's top; this lays it out from the
        // top of the screen instead.
        .padding(.top, -TVHomeSpotlightCarousel.topInset)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

#endif
