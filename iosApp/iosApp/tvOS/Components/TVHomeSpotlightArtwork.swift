#if os(tvOS)
import SwiftUI
import UIKit

/// Registers a Spotlight card as the zoom source for the page it opens.
private struct TVSpotlightZoomSource: ViewModifier {
    let id: String
    @Environment(\.tvSpotlightZoomSpace) private var namespace

    func body(content: Content) -> some View {
        if let namespace {
            content.matchedTransitionSource(id: id, in: namespace) { source in
                source.clipShape(RoundedRectangle(cornerRadius: 22))
            }
        } else {
            content
        }
    }
}

/// The large hero card's focus outline, drawn on the card itself.
private struct TVSpotlightFocusRing: View {
    let artworkURL: String?
    let isFocused: Bool
    /// How much of the bottom edge, from the left, has no outline: the
    /// logo or title crosses it there, and no line should show through its
    /// letters. The gap takes in the bottom-left corner: the left edge
    /// fades out on its way down to it, and the bottom edge fades back in
    /// over the gap's last 110 points, so the outline never just stops.
    var gapWidth: CGFloat = 0

    var body: some View {
        // Read only prepared colour; a missing tint keeps the white outline.
        let tint = artworkURL.flatMap { URL(string: $0) }
            .flatMap { TVHomeMetadataCache.shared.cachedSpotlightTint(for: $0) } ?? .white
        RoundedRectangle(cornerRadius: 22)
            .strokeBorder(
                LinearGradient(stops: [
                    .init(color: .white.opacity(0.95), location: 0),
                    .init(color: tint.opacity(0.45), location: 0.28),
                    .init(color: .white.opacity(0.15), location: 0.52),
                    .init(color: tint.opacity(0.4), location: 0.76),
                    .init(color: .white.opacity(0.8), location: 1)
                ], startPoint: .topLeading, endPoint: .bottomTrailing),
                lineWidth: 1.5
            )
            .mask {
                ZStack(alignment: .bottomLeading) {
                    Color.black
                    if gapWidth > 0 {
                        LinearGradient(stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black, location: 1 - 110 / gapWidth),
                            .init(color: .clear, location: 1)
                        ], startPoint: .leading, endPoint: .trailing)
                            .mask {
                                LinearGradient(stops: [
                                    .init(color: .clear, location: 0),
                                    .init(color: .black, location: 0.7),
                                    .init(color: .black, location: 1)
                                ], startPoint: .top, endPoint: .bottom)
                            }
                            .frame(width: gapWidth, height: 220)
                            .blendMode(.destinationOut)
                    }
                }
                .compositingGroup()
            }
            // The gap is cut before this, so outline and gap are one image.
            // Drawn once into a flat image, so fading it only changes that
            // image's opacity. Without this the gradient outline was redrawn
            // on the main thread for every frame of the fade, which halved
            // the frame rate going down.
            .drawingGroup()
            .opacity(isFocused ? 1 : 0)
            // Leaving, it fades as Home scrolls away; arriving, it's there at
            // once.
            .animation(isFocused ? nil : .easeInOut(duration: 0.45), value: isFocused)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// A Spotlight slide's overview in at most three lines that never stops
/// mid-sentence: the whole overview when it fits, otherwise as many
/// complete sentences as fit.
private struct TVSpotlightOverview: View {
    let text: String

    private static let fontSize: CGFloat = 28
    /// The slide's text column. The title, the details line and the
    /// overview's own frame use it too, so the fit below measures the
    /// width the overview is drawn at.
    static let width: CGFloat = 900
    private static let maxLines = 3

    var body: some View {
        Text(Self.fitted(text))
            .font(.system(size: Self.fontSize, weight: .regular))
            .foregroundStyle(Color.vividTextBody)
            .lineLimit(Self.maxLines)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    private static func fitted(_ text: String) -> String {
        TVOverviewFit.wholeSentences(
            of: text, font: .systemFont(ofSize: fontSize, weight: .regular), width: width, lines: maxLines
        )
    }
}

/// Holds a card's picture still while Home scrolls to the rows, and hides
/// it once the focus pull's copy has covered it. For views laid out from
/// the card's top.
struct TVSpotlightHeldPicture: ViewModifier {
    func body(content: Content) -> some View {
        content.visualEffect { content, proxy in
            let travelled = max(0, TVHomeSpotlightCarousel.topInset - proxy.frame(in: .scrollView(axis: .vertical)).minY)
            return content
                .offset(y: travelled)
                .opacity(TVHomeSpotlightCarousel.cardOpacity(travelled: travelled))
        }
    }
}

/// A card's picture draws back a little while it is off-centre, so the
/// pictures swing past further away than the text in front of them. Full
/// size at rest. For a view as wide as the card.
private struct TVSpotlightSlideRecede: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let amount: CGFloat = reduceMotion ? 0 : 0.08
        content.visualEffect { content, proxy in
            guard let bounds = proxy.bounds(of: .scrollView(axis: .horizontal)), bounds.width > 0 else {
                return content.scaleEffect(1)
            }
            let off = min(1, abs(proxy.size.width / 2 - bounds.midX) / bounds.width)
            return content.scaleEffect(1 - amount * off)
        }
    }
}

/// Moves a card's foreground further than the card while the carousel
/// slides, so it reads as nearer than the picture. Nothing moves at rest.
private struct TVSpotlightForeground: ViewModifier {
    let depth: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let depth = reduceMotion ? 0 : depth
        content.visualEffect { content, proxy in
            guard let bounds = proxy.bounds(of: .scrollView(axis: .horizontal)) else { return content.offset(x: 0) }
            return content.offset(x: (proxy.size.width / 2 - bounds.midX) * depth)
        }
    }
}

struct TVHomeSpotlightArtwork: View {
    let slide: TVHomeSpotlightSlide
    /// This card's zoom source, which also keys its logo for the flight to
    /// the detail page.
    let zoomSourceID: String
    /// The picture's focus outline: nil for none, else whether it's lit.
    /// Drawn here, between the picture and the text, so the logo sits in
    /// front of it where it crosses the picture's bottom edge.
    var focusRing: Bool? = nil
    /// The focus pull's pieces for the card on show, drawn over the picture
    /// and under the text, so the text stays sharp as the picture blurs.
    var focusPull: TVHomeSpotlightFocusPull? = nil
    let onReady: () -> Void
    @State private var artworkReady = false
    @State private var logoReady = false
    @State private var reportedReady = false
    @State private var model = TVSpotlightArtworkModel()
    @State private var logo: UIImage?
    /// The account whose logo load gave up on a failure that may since have
    /// passed.
    @State private var logoRetryScope: String?
    @State private var logoRetryGeneration = 0
    @AppStorage(TVSpotlightStyle.storageKey) private var style = TVSpotlightStyle.defaultValue

    private struct LogoLoad: Equatable {
        let url: String?
        let retryGeneration: Int
    }

    /// For Original. The card on show starts 60 points in from the screen
    /// edge (the carousel's margin), so this puts the logo and details on
    /// that detail page's logo edge and the logo flies straight up to it.
    private static let contentLeadingInset = TVDetailHeroLayout.horizontalInset - 60
    /// The box the logo is fitted into, from its bottom-left corner.
    private static let logoBox = CGSize(width: 680, height: 225)
    /// The top of the logo's box, the same in both layouts. It ends 60
    /// points under Original's picture, so a good part of that logo hangs
    /// over the picture's bottom edge, and 20 points above Centre Stage's.
    private static let textTop = TVSpotlightStyle.original.pictureHeight + 60 - logoBox.height
    /// How much further than the picture the text, and the logo's shadow,
    /// travel while the carousel slides. The shadow moves less than the
    /// logo, as it lies on the picture behind it.
    private static let textDepth: CGFloat = 0.3
    private static let shadowDepth: CGFloat = 0.1

    /// How wide the logo, or the title standing in for it, is where it
    /// crosses the picture's bottom edge.
    private func logoScale(_ logo: UIImage) -> CGFloat {
        min(Self.logoBox.width / logo.size.width, Self.logoBox.height / logo.size.height)
    }

    /// How far the logo's shadow falls from it: further for a taller logo,
    /// and never more than about a third of its height, past which it
    /// reads as a second logo.
    /// In Centre Stage it falls straight down, and less far, so it is even
    /// on both sides and isn't cut off by the picture's edge just below.
    private func shadowOffset(_ logo: UIImage) -> CGSize {
        let offset = TVSpotlightLogoFlight.shadowOffset(logoHeight: logo.size.height * logoScale(logo))
        return isCentred ? CGSize(width: 0, height: offset.height * 0.3) : offset
    }

    /// The artwork this slide should show while Hide on Home Too covers its
    /// episode, or nil while it doesn't. The card may have been built with
    /// the still before its series background was known, so it follows this
    /// rather than whether today's artwork is a still.
    private var coveredArtwork: String? {
        guard HomeEpisodeSpoilers.coversImages(of: slide.item) else { return nil }
        let content = slide.content
        return content.backdropUrl ?? content.fallbackArtworkUrl ?? ""
    }

    private var isCentred: Bool { style == .centreStage }
    /// Where each line sits across the card, and the logo in its box.
    private var textAlignment: Alignment { isCentred ? .center : .leading }
    private var logoAlignment: Alignment { isCentred ? .bottom : .bottomLeading }

    /// Moves a centred logo so its lettering is in the middle, as on the
    /// Centre Stage detail page. Nothing for a logo on the left.
    private func logoShift(_ logo: UIImage) -> CGFloat {
        isCentred ? TVLogoOptics.shift(of: logo) * logo.size.width * logoScale(logo) : 0
    }

    private var edgeCrossingWidth: CGFloat {
        if let logo, logo.size.width > 0, logo.size.height > 0 {
            return logo.size.width * logoScale(logo)
        }
        let font = UIFont.systemFont(ofSize: 62, weight: .bold)
        let width = (slide.content.title as NSString).size(withAttributes: [.font: font]).width
        return min(TVSpotlightOverview.width, ceil(width))
    }

    var body: some View {
        GeometryReader { geometry in
            // The whole screen's picture, placed where the screen has it, so
            // the card's picture shows the part of it that sits behind it.
            let artworkSize = TVHomeSpotlightCarousel.screen
            // From the card's fixed size, not this view's measured one. The
            // image loader keeps the first `onLayout` it was given, and on a
            // first layout this view is briefly narrower than the card, so a
            // measured inset told the flight to the detail page that the
            // picture sat about 850 points further left than it does. The
            // flying copy then showed beside the card's own picture.
            let inset = TVHomeSpotlightCarousel.artworkInset
            let pictureHeight = style.pictureHeight
            let advanceAnchor = UnitPoint(x: isCentred ? 0.5 : 0.03, y: 0.8)
            ZStack(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    model.tintColor
                    if let url = model.backdropURL {
                        TVSpotlightBackdropImage(url: url, size: artworkSize, fillsViewport: true,
                                                 onReady: { artworkReady = true },
                                                 onLayout: { image, crop in
                                                     TVSpotlightLogoFlight.shared.registerBackdrop(
                                                         sourceID: zoomSourceID, slideID: slide.id, image: image,
                                                         crop: crop.offsetBy(dx: -inset.x, dy: -inset.y))
                                                 })
                            // The image view keeps its last picture until the
                            // next one loads, which a covered still can't.
                            // Any other card keeps one URL for life.
                            .id(url)
                            .offset(x: -inset.x, y: -inset.y)
                    }
                    // The picture's edges fall into shadow, as the far wall
                    // of a recess does where the sides meet it. This is
                    // what sets the picture back instead of lifting it.
                    Image(uiImage: TVSpotlightLogoFlight.recessShade)
                        .resizable(capInsets: EdgeInsets(top: TVSpotlightLogoFlight.recessCap, leading: TVSpotlightLogoFlight.recessCap,
                                                         bottom: TVSpotlightLogoFlight.recessCap, trailing: TVSpotlightLogoFlight.recessCap),
                                   resizingMode: .stretch)
                        .opacity(TVSpotlightLogoFlight.recessOpacity)
                        .frame(width: geometry.size.width, height: pictureHeight)
                    // The logo's shadow, cast on the picture only: it stops
                    // at the picture's edge, as a shadow would for something
                    // held in front of it, which is what lifts the logo off.
                    if let logo {
                        Image(uiImage: logo)
                            .renderingMode(.template)
                            .resizable().scaledToFit()
                            .foregroundStyle(.black)
                            .frame(width: Self.logoBox.width, height: Self.logoBox.height, alignment: logoAlignment)
                            .blur(radius: TVSpotlightLogoFlight.shadowRadius)
                            // Blurred once into a flat image, with room
                            // around it so the blur isn't cut off.
                            .padding(72).drawingGroup().padding(-72)
                            // Always there: the flying copy of the logo
                            // takes off from over it and lands back on it,
                            // and the picture's copy covers and uncovers it
                            // in between, so it is the only shadow the logo
                            // ever has and nothing swaps.
                            .opacity(Double(TVSpotlightLogoFlight.shadowOpacity))
                            .offset(x: (isCentred ? logoShift(logo) : Self.contentLeadingInset) + shadowOffset(logo).width,
                                    y: Self.textTop + shadowOffset(logo).height)
                            // As wide as the card: the depth effect measures
                            // from its view's centre. Beside the wider
                            // artwork, infinity is wider than the card,
                            // which would centre the shadow off the logo.
                            .frame(maxWidth: isCentred ? geometry.size.width : .infinity, alignment: textAlignment)
                            .modifier(TVSpotlightForeground(depth: Self.shadowDepth))

                    }
                }
                .frame(width: geometry.size.width, height: pictureHeight, alignment: .topLeading)
                .clipShape(RoundedRectangle(cornerRadius: 22))
                .modifier(TVSpotlightZoomSource(id: zoomSourceID))
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                    TVSpotlightLogoFlight.shared.registerCard(sourceID: zoomSourceID, frame: frame)
                }
                if let focusRing {
                    TVSpotlightFocusRing(
                        artworkURL: slide.content.backdropUrl ?? slide.content.fallbackArtworkUrl,
                        isFocused: focusRing,
                        // A centred logo sits wholly on the picture.
                        gapWidth: isCentred ? 0 : Self.contentLeadingInset + edgeCrossingWidth + 110
                    )
                    .frame(width: geometry.size.width, height: pictureHeight)
                }
                }
                .modifier(TVSpotlightSlideRecede())
                // Nothing until the picture and logo are in, then all of it
                // together, in place of a block of the slide's colour.
                .opacity(artworkReady && logoReady ? 1 : 0)
                .animation(.easeOut(duration: TVHomeSpotlightCarousel.arrival), value: artworkReady && logoReady)
                .modifier(TVSpotlightHeldPicture())
                if let focusPull {
                    // No size of its own, so the screen-sized pull doesn't
                    // change the card's layout; it hangs from the card's
                    // top-left and lays itself out from the screen's.
                    Color.clear.frame(width: 0, height: 0)
                        .overlay(alignment: .topLeading) {
                            focusPull.padding(.leading, -inset.x)
                        }
                }
                VStack(alignment: isCentred ? .center : .leading, spacing: 18) {
                    if let logo {
                        Image(uiImage: logo)
                            .resizable().interpolation(.high).scaledToFit()
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                                TVSpotlightLogoFlight.shared.register(sourceID: zoomSourceID, slideID: slide.id,
                                                                      image: logo, frame: frame)
                            }
                            .opacity(TVSpotlightLogoFlight.shared.hiddenSourceID == zoomSourceID ? 0 : 1)
                            // At once: the press that opens a title animates
                            // what it changes, and a logo fading out here
                            // showed as a second one under the flying copy.
                            .animation(nil, value: TVSpotlightLogoFlight.shared.hiddenSourceID == zoomSourceID)
                            .frame(width: Self.logoBox.width, height: Self.logoBox.height, alignment: logoAlignment)
                            .offset(x: logoShift(logo))
                            // A light one close in for definition; the long
                            // one on the picture does the lifting.
                            .shadow(color: .black.opacity(Double(TVSpotlightLogoFlight.closeShadowOpacity)),
                                    radius: TVSpotlightLogoFlight.closeShadowRadius,
                                    x: 0, y: TVSpotlightLogoFlight.closeShadowDrop)
                    } else if !logoReady {
                        // Still loading: hold the logo's place, and show no
                        // title that the logo would then replace.
                        Color.clear.frame(width: Self.logoBox.width, height: Self.logoBox.height)
                    } else {
                        Text(slide.content.title)
                            .font(.system(size: 62, weight: .bold))
                            .lineLimit(2)
                            .multilineTextAlignment(isCentred ? .center : .leading)
                            .frame(width: TVSpotlightOverview.width, height: Self.logoBox.height, alignment: logoAlignment)
                            .shadow(color: .black.opacity(0.5), radius: 22, x: 0, y: 6)
                    }
                    Group {
                        if isEpisode {
                            episodeHeadingText
                                .font(.system(size: 29, weight: .medium))
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        } else {
                            // The same heading as the title's detail page.
                            TVDetailCompactHeading(
                                tokens: [typeLabel],
                                genres: Array((slide.item.genres ?? []).filter { !$0.isEmpty }.prefix(2)),
                                contentRating: TVHeroMetadata.contentRating(slide.item.contentRating)
                            )
                        }
                    }
                    // One height for every slide, so the logo sits at the
                    // same height rated or not: room for the 29-point line
                    // and its 22-point rating badge. As wide as the
                    // overview, so two genres and a badge fit at full size.
                    .frame(width: TVSpotlightOverview.width, height: 44, alignment: textAlignment)
                    .shadow(color: .black.opacity(0.4), radius: 10, x: 0, y: 2)
                    // Each line sits a little further back than the logo.
                    .frame(maxWidth: .infinity, alignment: textAlignment)
                    .modifier(TVSpotlightForeground(depth: -0.07))
                    // Clear of the taller picture's bottom edge.
                    .padding(.top, isCentred ? 16 : 0)
                    if let overview = slide.item.overview?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !overview.isEmpty, !HomeEpisodeSpoilers.hidesOverview(of: slide.item) {
                        Group {
                            if isCentred {
                                // The Centre Stage detail page's synopsis,
                                // so it reads the same once the page opens.
                                TVDetailCentredSynopsisText(overview: overview)
                            } else {
                                TVSpotlightOverview(text: overview)
                                    .frame(width: TVSpotlightOverview.width, alignment: .leading)
                            }
                        }
                        .shadow(color: .black.opacity(0.4), radius: 10, x: 0, y: 2)
                        .frame(maxWidth: .infinity, alignment: textAlignment)
                        .modifier(TVSpotlightForeground(depth: -0.13))
                    }
                }
                .foregroundStyle(.white)
                .padding(.top, Self.textTop)
                .padding(.leading, Self.contentLeadingInset)
                // The same both sides, so the lines inside measure their
                // depth from the card's centre and rest exactly in place.
                .padding(.trailing, Self.contentLeadingInset)
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(TVSpotlightForeground(depth: Self.textDepth))
                .opacity(artworkReady && logoReady ? 1 : 0)
                .animation(.easeOut(duration: TVHomeSpotlightCarousel.arrival), value: artworkReady && logoReady)
                .visualEffect { content, proxy in
                    let travelled = max(0, TVHomeSpotlightCarousel.topInset
                                        - proxy.frame(in: .scrollView(axis: .vertical)).minY)
                    return content
                        .scaleEffect(TVHomeSpotlightCarousel.advance(travelled: travelled),
                                     anchor: advanceAnchor)
                        .opacity(TVHomeSpotlightCarousel.textOpacity(travelled: travelled))
                }
            }
        }
        .allowsHitTesting(false)
        .onChange(of: coveredArtwork) {
            if model.replace(slide.content) {
                TVSpotlightLogoFlight.shared.forgetBackdrop(sourceID: zoomSourceID)
            }
            // With nothing left to show, no picture will load to say so.
            if model.backdropURL == nil { artworkReady = true }
        }
        .onAppear {
            model.resume()
            model.seed(slide.content)
            if model.backdropURL == nil { artworkReady = true }
            if reportedReady { onReady() }
        }
        .onDisappear {
            model.suspend()
            // Back on screen, the logo's load starts again by itself.
            logoRetryScope = nil
        }
        .onChange(of: artworkReady && logoReady) { _, ready in
            if ready { reportReady() }
        }
        .task(id: LogoLoad(url: slide.item.logoUrl, retryGeneration: logoRetryGeneration)) {
            defer { logoReady = true }
            logoRetryScope = nil
            guard let string = slide.item.logoUrl, let url = URL(string: string) else { return }
            let scope = VividCacheScope.artwork
            do {
                let image = try await VividImagePipeline.shared.recoveredImage(for: {
                    // Trimmed, so a logo with empty space baked into its image
                    // still sits right on the details line.
                    var request = VividImageRequest(url: url)
                    request.trimsTransparentEdges = true
                    return request
                }, onFirstFailure: {
                    // The title stands in, and the slide doesn't wait longer.
                    logo = nil
                    logoReady = true
                })
                guard !Task.isCancelled else { return }
                if logoReady, logo == nil {
                    withAnimation(.easeOut(duration: TVHomeSpotlightCarousel.arrival)) { logo = image }
                } else {
                    logo = image
                }
            } catch {
                if !Task.isCancelled, VividImageRetry.isRecoverable(error) { logoRetryScope = scope }
            }
        }
        .onArtworkRetrySignal {
            guard logoRetryScope == VividCacheScope.artwork else { return }
            logoRetryScope = nil
            logoRetryGeneration &+= 1
        }
    }

    private var isEpisode: Bool { slide.item.type.lowercased() == "episode" }

    /// The item's type in the app's language. Types without a label of
    /// their own show as the server names them.
    private var typeLabel: String {
        let type = slide.item.type
        if type.lowercased() == "movie" { return String(localized: "Movie") }
        if type.lowercased() == "episode" { return String(localized: "Episode") }
        if type.lowercased() == "series" {
            return String(localized: "series.typeLabel", defaultValue: "Series", comment: "Media type label for a single series")
        }
        return type.capitalized
    }

    /// An episode slide's details line, split like `TVDetailCompactHeading`:
    /// the type label semibold and primary, the rest at the line's medium
    /// weight and tertiary (facts) level.
    private var episodeHeadingText: Text {
        var heading = AttributedString(typeLabel)
        heading.swiftUI.font = .system(size: 29, weight: .semibold)
        heading.swiftUI.foregroundColor = Color.vividTextPrimary
        let rest = slide.content.metaParts + [slide.content.contentRatingBadge].compactMap { $0 }
        if !rest.isEmpty {
            var tail = AttributedString("  ·  " + rest.joined(separator: "  ·  "))
            tail.swiftUI.foregroundColor = Color.vividTextTertiary
            heading.append(tail)
        }
        return Text(heading)
    }

    private func reportReady() {
        guard !reportedReady else { return }
        reportedReady = true
        onReady()
    }
}

#endif
