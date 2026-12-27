#if os(tvOS)
import SwiftUI

/// Where the movie and series pages' opening screen puts everything, in
/// points on the 1920 by 1080 screen. The lower page keeps the older hero's
/// measurements, so its shelves sit exactly where they always have.
enum TVDetailCentredLayout {
    static let logoSize = CGSize(width: 650, height: 136)
    /// The top of the logo's box on the opening screen and on the lower page.
    static let logoTop: CGFloat = 550
    static let shelfLogoTop: CGFloat = 72

    static let factsTop: CGFloat = 708
    static let factsHeight: CGFloat = 40
    static let synopsisTop: CGFloat = 751
    static let synopsisSize = CGSize(width: 1220, height: 96)
    static let actionsTop: CGFloat = 866
    static let actionsHeight: CGFloat = 84
    static let lineTop: CGFloat = 972
    static let lineHeight: CGFloat = 38

    /// How far the page scrolls with the logo fixed to the details under it.
    /// By the time the logo falls behind, they have faded.
    private static let logoRide: CGFloat = 240

    /// The top of the logo's box with the page scrolled by `offset` towards
    /// the lower page at `end`. The logo starts at the page's own speed, so
    /// the details never run over it, then eases to its place there.
    static func logoTop(offset: CGFloat, end: CGFloat) -> CGFloat {
        let travel = logoTop - shelfLogoTop
        guard offset > logoRide else { return logoTop - max(0, offset) }
        guard offset < end, end > logoRide else { return shelfLogoTop }
        // A cubic that leaves at the page's speed and arrives at rest.
        let span = end - logoRide
        let t = (offset - logoRide) / span
        let carried = t * (1 - t) * (1 - t) * span
        let settled = t * t * (3 - 2 * t) * (travel - logoRide)
        return logoTop - logoRide - carried - settled
    }

    /// Where a logo is drawn with its box's top at `top`: as large as the box
    /// allows, on the box's bottom edge, its solid part centred on screen.
    @MainActor
    static func logoFrame(for image: UIImage, top: CGFloat, screenWidth: CGFloat) -> CGRect {
        let size = fitted(image.size)
        return CGRect(
            x: (screenWidth - size.width) / 2 + TVLogoOptics.shift(of: image) * size.width,
            y: top + logoSize.height - size.height,
            width: size.width, height: size.height
        )
    }

    static func fitted(_ size: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0 else { return logoSize }
        let scale = min(logoSize.width / size.width, logoSize.height / size.height)
        return CGSize(width: size.width * scale, height: size.height * scale)
    }
}

/// A flare or glow trailing off one side of a logo pulls its letters off
/// centre. This finds how far to move the logo so its solid part is centred.
@MainActor
enum TVLogoOptics {
    private static let shifts = NSMapTable<UIImage, NSNumber>.weakToStrongObjects()
    /// The faint part must be a margin. A logo with more of it than this was
    /// drawn that way, and is centred as it is.
    private static let maximumFaintPart: CGFloat = 0.25
    /// How much of the height must be solid for a column to be part of the
    /// lettering. A flare is bright, but only a sliver tall.
    private static let minimumSolidPart: CGFloat = 0.05

    /// As a fraction of the logo's width; positive moves it right.
    static func shift(of image: UIImage) -> CGFloat {
        if let known = shifts.object(forKey: image) { return CGFloat(known.doubleValue) }
        let shift = measure(image)
        shifts.setObject(NSNumber(value: Double(shift)), forKey: image)
        return shift
    }

    private static func measure(_ image: UIImage) -> CGFloat {
        guard let source = image.cgImage, source.width > 0, source.height > 0 else { return 0 }
        // Small is enough to find an edge to within a point or two.
        let width = min(400, source.width)
        let height = max(1, source.height * width / source.width)
        var alpha = [UInt8](repeating: 0, count: width * height)
        let drawn = alpha.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue
            ) else { return false }
            context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return 0 }
        var solidRows = [Int](repeating: 0, count: width)
        for y in 0..<height {
            for x in 0..<width where alpha[y * width + x] > 128 { solidRows[x] += 1 }
        }
        let needed = max(1, minimumSolidPart * CGFloat(height))
        guard let first = solidRows.firstIndex(where: { CGFloat($0) >= needed }),
              let last = solidRows.lastIndex(where: { CGFloat($0) >= needed }) else { return 0 }
        let leading = CGFloat(first) / CGFloat(width)
        let trailing = CGFloat(width - 1 - last) / CGFloat(width)
        guard leading + trailing <= maximumFaintPart else { return 0 }
        return (trailing - leading) / 2
    }
}

/// What the shell needs to draw the centred logo and the page's background.
struct TVDetailCentredArtwork {
    let logoUrl: String?
    let title: String
    let backdropUrl: String?
    let backdropThumbhash: String?
}

// MARK: - Logo

/// The title's logo over the opening screen and the lower page. It only ever
/// moves up and down: from above the details to the top of the shelves as
/// the page scrolls, then away with them.
struct TVDetailCentredLogo: View {
    let logoUrl: String?
    let title: String
    let showcaseHeight: CGFloat
    let scroll: TVDetailScrollState

    var body: some View {
        let progress = showcaseHeight > 0 ? min(max(scroll.offset / showcaseHeight, 0), 1) : 0
        let top = TVDetailCentredLayout.logoTop(offset: scroll.offset, end: showcaseHeight) - scroll.overscroll
        TVDetailCentredLogoImage(logoUrl: logoUrl, title: title)
            .shadow(color: .black.opacity(0.4 * (1 - progress)), radius: 18, y: 2)
            // Hidden while a Spotlight logo flies into or out of this spot.
            .opacity(TVSpotlightLogoFlight.shared.hidesDetailLogo ? 0 : 1)
            .frame(maxWidth: .infinity)
            .offset(y: top)
            .allowsHitTesting(false)
            .onAppear { TVSpotlightLogoFlight.shared.detailLogoTop = top }
            .onChange(of: top) { _, top in TVSpotlightLogoFlight.shared.detailLogoTop = top }
    }
}

private struct TVDetailCentredLogoImage: View {
    let logoUrl: String?
    let title: String

    var body: some View {
        TVDetailLogoTitle(
            logoUrl: logoUrl,
            label: title,
            maxWidth: TVDetailCentredLayout.logoSize.width,
            maxHeight: TVDetailCentredLayout.logoSize.height,
            alignment: .bottom,
            trimsTransparentEdges: true,
            centresSolidPart: true
        ) {
            Text(verbatim: title)
                .font(.system(size: 78, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .minimumScaleFactor(0.5)
                .multilineTextAlignment(.center)
        }
        .frame(width: TVDetailCentredLayout.logoSize.width, height: TVDetailCentredLayout.logoSize.height, alignment: .bottom)
    }
}

/// Clears the page's text as a Spotlight flight back to Home starts, before
/// Home's own text shows in the same place. That is when either of them has
/// its text in the middle.
struct TVDetailFlightFade: ViewModifier {
    let isEnabled: Bool
    @AppStorage(TVSpotlightStyle.storageKey) private var spotlightStyle = TVSpotlightStyle.defaultValue

    func body(content: Content) -> some View {
        let isLeaving = (isEnabled || spotlightStyle == .centreStage) && TVSpotlightLogoFlight.shared.hidesDetailText
        content
            .opacity(isLeaving ? 0 : 1)
            .animation(.linear(duration: 0.1), value: isLeaving)
    }
}

// MARK: - Background

/// One background for the whole page. The shade at the foot of the screen
/// never changes. The blur starts there too, and the same blur rises to fill
/// the screen as the page scrolls, dimming evenly as it goes, so nothing
/// swaps over on the way down.
struct TVDetailCentredBackground: View {
    let backdropUrl: String?
    let backdropThumbhash: String?
    let viewportSize: CGSize
    let showcaseHeight: CGFloat
    let scroll: TVDetailScrollState

    var body: some View {
        let progress = showcaseHeight > 0 ? min(max(scroll.offset / showcaseHeight, 0), 1) : 0
        ZStack(alignment: .topLeading) {
            if let backdropUrl {
                TVDetailSoftBackdrop(url: backdropUrl, thumbhash: backdropThumbhash, size: viewportSize)
                    .overlay(Color.black.opacity(0.42 * progress))
                    .mask(alignment: .topLeading) {
                        VStack(spacing: 0) {
                            LinearGradient(stops: Self.blurEdge, startPoint: .top, endPoint: .bottom)
                                .frame(height: viewportSize.height)
                            Color.black.frame(height: viewportSize.height)
                        }
                        .frame(width: viewportSize.width, height: viewportSize.height * 2)
                        .offset(y: -viewportSize.height * progress)
                    }
            }
            LinearGradient(stops: Self.shade, startPoint: .bottom, endPoint: .top)
        }
        .frame(width: viewportSize.width, height: viewportSize.height)
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private static let blurEdge: [Gradient.Stop] = [
        .init(color: .clear, location: 0.44), .init(color: .black.opacity(0.45), location: 0.6),
        .init(color: .black.opacity(0.9), location: 0.8), .init(color: .black, location: 1)
    ]

    /// From the bottom of the screen up.
    private static let shade: [Gradient.Stop] = [
        .init(color: .black.opacity(0.88), location: 0), .init(color: .black.opacity(0.78), location: 0.13),
        .init(color: .black.opacity(0.6), location: 0.26), .init(color: .black.opacity(0.34), location: 0.38),
        .init(color: .black.opacity(0.1), location: 0.5), .init(color: .clear, location: 0.6)
    ]
}

/// The backdrop, blurred once as it's decoded and stretched over the screen,
/// so nothing is blurred while the page scrolls.
private struct TVDetailSoftBackdrop: View {
    let url: String
    let thumbhash: String?
    let size: CGSize

    var body: some View {
        CachedAsyncImage(
            url: url,
            targetSize: CGSize(width: size.width / 4, height: size.height / 4),
            thumbhash: thumbhash,
            contentMode: .fill,
            placeholderStyle: .clear,
            softening: 0.046
        )
        .frame(width: size.width, height: size.height)
        .clipped()
    }
}

// MARK: - Opening screen

/// Whether a movie is watched, and the button that changes it.
struct TVDetailWatchedInputs {
    let isWatched: Bool
    let action: () -> Void
}

/// The number of episodes Shuffle picks from, and what it does.
struct TVDetailShuffleInputs {
    /// Zero while it isn't known.
    let episodeCount: Int
    let action: () -> Void

    var countLabel: String? {
        episodeCount > 0 ? String(localized: "\(episodeCount) episodes") : nil
    }
}

/// The line under the buttons while Play has focus.
struct TVDetailCentredCredits: Equatable {
    /// "Directed by" for a movie, "Created by" for a series.
    var credit: String?
    /// 4K, DV P8.1, Atmos and CC, in that order.
    var quality: [String]
    var tmdbScore: Double?
}

/// The movie and series pages' opening screen, under the logo: the facts, a
/// short synopsis, the buttons and one line under them.
struct TVDetailCentredHero<MoreMenu: View>: View {
    let height: CGFloat
    let facts: [String]
    let contentRating: String?
    let advisory: SiloAdvisoryAge.Label?
    let overview: String?
    let synopsisEnabled: Bool
    let credits: TVDetailCentredCredits

    let play: TVDetailPlayAction
    let edition: TVDetailEditionInputs?
    let shuffle: TVDetailShuffleInputs?
    /// Shown when there is neither Edition nor Shuffle.
    var watched: TVDetailWatchedInputs? = nil
    let selectors: TVDetailSelectorInputs
    let inWatchlist: Bool
    let onToggleWatchlist: () -> Void
    /// The version chosen in More, for the line under the buttons.
    let versionLabel: String
    var focus: FocusState<TVDetailHeroFocus?>.Binding
    let scope: Namespace.ID
    let claimKey: TVDetailFocusClaimKey
    /// The button last focused. The line stays about it while focus is in a
    /// menu, on the synopsis or in the shelves, and the page's default focus
    /// brings focus back to it.
    @Binding var lastAction: TVDetailHeroFocus
    @ViewBuilder let moreMenu: () -> MoreMenu

    /// Edition goes when the next episode has only one, and Watched when a
    /// movie gains a second.
    private var shownAction: TVDetailHeroFocus {
        switch lastAction {
        case .edition where edition == nil: .play
        case .watched where edition != nil || watched == nil: .play
        default: lastAction
        }
    }

    private typealias Layout = TVDetailCentredLayout

    var body: some View {
        VStack(spacing: 0) {
            TVDetailCentredFacts(facts: facts, contentRating: contentRating, advisory: advisory)
                .frame(height: Layout.factsHeight)
                .padding(.top, Layout.factsTop)

            TVDetailCentredSynopsis(overview: overview, isEnabled: synopsisEnabled, focus: focus)
                .frame(width: Layout.synopsisSize.width, height: Layout.synopsisSize.height)
                .padding(.top, Layout.synopsisTop - Layout.factsTop - Layout.factsHeight)
                .frame(maxWidth: .infinity)
                .focusSection()

            TVDetailCentredActionRow(
                play: play, edition: edition, shuffle: shuffle, watched: watched, selectors: selectors,
                inWatchlist: inWatchlist, onToggleWatchlist: onToggleWatchlist, versionLabel: versionLabel,
                focus: focus, scope: scope, claimKey: claimKey, prefersPlay: shownAction == .play,
                onNewPage: { lastAction = .play },
                moreMenu: moreMenu
            )
            .frame(height: Layout.actionsHeight)
            .padding(.top, Layout.actionsTop - Layout.synopsisTop - Layout.synopsisSize.height)

            line
                .modifier(TVDetailCentredLineFade(showcaseHeight: height))
                .frame(height: Layout.lineHeight)
                .padding(.top, Layout.lineTop - Layout.actionsTop - Layout.actionsHeight)
        }
        .frame(maxWidth: .infinity)
        // The line runs a little past the hero's end, over the empty space
        // above the shelves.
        .frame(height: height, alignment: .top)
        .onChange(of: focus.wrappedValue, initial: true) { old, focused in
            guard let focused, focused.isActionRow else { return }
            // Coming back to the row, from the synopsis or the shelves, goes
            // to the button last used in it. The system's own pick is only
            // ever the nearest one, or Play.
            if old?.isActionRow != true, focused != shownAction {
                focus.wrappedValue = shownAction
            } else {
                lastAction = focused
            }
        }
        .onChange(of: edition == nil) {
            if shownAction != lastAction { lastAction = shownAction }
        }
    }

    private var line: some View {
        let content = TVDetailCentredLineContent(
            action: shownAction, credits: credits, edition: edition, shuffle: shuffle,
            isWatched: watched?.isWatched == true, selectors: selectors, inWatchlist: inWatchlist, versionLabel: versionLabel
        )
        return TVDetailCentredLine(content: content)
    }
}

/// Genres, year and runtime (or seasons), then the content rating and, on a
/// title Silo has one for, the advisory age.
struct TVDetailCentredFacts: View {
    let facts: [String]
    let contentRating: String?
    var advisory: SiloAdvisoryAge.Label? = nil

    var body: some View {
        HStack(spacing: 14) {
            ForEach(Array(facts.enumerated()), id: \.offset) { index, fact in
                if index > 0 {
                    Circle()
                        .fill(Color.vividTextTertiary)
                        .frame(width: 4, height: 4)
                }
                Text(verbatim: fact)
            }
            if let contentRating {
                Text(verbatim: contentRating)
                    .font(.system(size: 22, weight: .semibold))
                    .padding(.horizontal, 10)
                    .frame(height: 34)
                    .overlay {
                        RoundedRectangle(cornerRadius: 7).strokeBorder(Color.white.opacity(0.6), lineWidth: 2)
                    }
            }
            if let advisory {
                AdvisoryAgeText(label: advisory)
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(Color.vividTextPrimary)
            }
        }
        .font(.system(size: 28, weight: .medium))
        .foregroundStyle(Color.vividTextStrong)
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// The start of the synopsis: as many whole sentences as fit on two lines.
/// Selecting it opens all of it.
private struct TVDetailCentredSynopsis: View {
    let overview: String?
    let isEnabled: Bool
    var focus: FocusState<TVDetailHeroFocus?>.Binding

    @State private var showsFullText = false

    var body: some View {
        if let overview = overview?.trimmingCharacters(in: .whitespacesAndNewlines), !overview.isEmpty {
            Button {
                showsFullText = true
            } label: {
                // The ring goes around this, so it fits the text.
                TVDetailCentredSynopsisText(overview: overview)
                    .padding(EdgeInsets(top: 8, leading: 20, bottom: 12, trailing: 20))
                    .contentShape(Rectangle())
            }
            .buttonStyle(TVDetailCentredSynopsisStyle())
            .disabled(!isEnabled)
            .focused(focus, equals: .synopsis)
            .accessibilityLabel(Text(verbatim: overview))
            .accessibilityHint(Text("Opens the full description"))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .fullScreenCover(isPresented: $showsFullText) {
                TVFullSynopsis(overview: overview)
                    .presentationBackground(.clear)
            }
        }
    }
}

struct TVDetailCentredSynopsisText: View {
    let overview: String

    var body: some View {
        let lead = TVDetailSynopsisLead.lead(of: overview)
        Text(verbatim: lead.text)
            .font(.system(size: TVDetailSynopsisLead.fontSize))
            .lineSpacing(TVDetailSynopsisLead.lineSpacing)
            .foregroundStyle(Color.vividTextStrong)
            .multilineTextAlignment(.center)
            .lineLimit(TVDetailSynopsisLead.lineCount)
            .frame(width: lead.width)
    }
}

private struct TVDetailCentredSynopsisStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Ring(label: configuration.label)
    }

    private struct Ring: View {
        let label: ButtonStyleConfiguration.Label
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            label
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.white, lineWidth: 3)
                        .opacity(isFocused ? 1 : 0)
                }
                .focusEffectDisabled()
                .animation(.easeOut(duration: VividTheme.fastDuration), value: isFocused)
        }
    }
}

/// Chooses how much of a synopsis the opening screen shows, and the width
/// that sets its two lines to about the same length.
@MainActor
enum TVDetailSynopsisLead {
    struct Lead: Equatable {
        let text: String
        let width: CGFloat
    }

    static let fontSize: CGFloat = 30
    static let lineCount = 2
    /// Sets the lines 40 points apart.
    static let lineSpacing: CGFloat = 40 - font.lineHeight
    private static let maxWidth: CGFloat = 1180
    private static let font = UIFont.systemFont(ofSize: fontSize)
    /// The last title's, since moving focus redraws the synopsis.
    private static var last: (overview: String, lead: Lead)?

    static func lead(of overview: String) -> Lead {
        if let last, last.overview == overview { return last.lead }
        let text = TVOverviewFit.wholeSentences(of: overview, font: font, width: maxWidth, lines: lineCount)
        let lead = Lead(text: text, width: balancedWidth(for: text))
        last = (overview, lead)
        return lead
    }

    /// The narrowest width that needs no more lines than the full width does,
    /// so the focus ring fits the text too.
    private static func balancedWidth(for text: String) -> CGFloat {
        let height = TVOverviewFit.height(of: text, font: font, width: maxWidth)
        // Too long to fit whole, so it fills the lines it has.
        guard height < font.lineHeight * (CGFloat(lineCount) + 0.5) else { return maxWidth }
        if height < font.lineHeight * 1.5 {
            let line = (text as NSString).size(withAttributes: [.font: font]).width
            return min(maxWidth, line.rounded(.up) + 6)
        }
        var low = maxWidth / 2, high = maxWidth
        while high - low > 4 {
            let middle = (low + high) / 2
            if TVOverviewFit.height(of: text, font: font, width: middle) <= height + 1 { high = middle } else { low = middle }
        }
        return min(maxWidth, high.rounded(.up) + 6)
    }
}

// MARK: - The line under the buttons

/// The credit, quality and TMDb score while Play has focus; the name of any
/// other button and what it's set to while that has it.
struct TVDetailCentredLineContent: Equatable {
    enum Kind: Equatable {
        case credits(TVDetailCentredCredits)
        case setting(name: String, value: String?)
    }

    let kind: Kind

    @MainActor
    init(action: TVDetailHeroFocus, credits: TVDetailCentredCredits, edition: TVDetailEditionInputs?,
         shuffle: TVDetailShuffleInputs?, isWatched: Bool, selectors: TVDetailSelectorInputs, inWatchlist: Bool, versionLabel: String) {
        switch action {
        case .edition:
            kind = .setting(name: String(localized: "Edition"),
                            value: edition.flatMap { $0.current.map(TVDetailEditionInputs.rowText) })
        case .shuffle:
            kind = .setting(name: String(localized: "Shuffle"),
                            value: shuffle?.countLabel)
        case .tracks:
            kind = .setting(name: String(localized: "Audio & Subtitles"), value: selectors.tracksSummary)
        case .watchlist:
            kind = .setting(name: inWatchlist ? String(localized: "In Watchlist") : String(localized: "Add to Watchlist"), value: nil)
        case .watched:
            kind = .setting(name: isWatched ? String(localized: "Watched") : String(localized: "Mark as Watched"), value: nil)
        case .more:
            kind = .setting(name: String(localized: "More"), value: String(localized: "Version \(versionLabel)"))
        default:
            kind = .credits(credits)
        }
    }
}

/// The hero keeps a trace of itself on the lower page, for the focus engine.
/// This line runs past the hero's end, where that trace would show, and takes
/// no focus, so it goes completely.
private struct TVDetailCentredLineFade: ViewModifier {
    let showcaseHeight: CGFloat

    @Environment(TVDetailScrollState.self) private var scroll: TVDetailScrollState?

    func body(content: Content) -> some View {
        content.opacity((scroll?.offset ?? 0) > showcaseHeight / 2 ? 0 : 1)
    }
}

struct TVDetailCentredLine: View {
    let content: TVDetailCentredLineContent

    var body: some View {
        ZStack {
            Group {
                switch content.kind {
                case .credits(let credits): creditsLine(credits)
                case .setting(let name, let value): settingLine(name: name, value: value)
                }
            }
            .id(identity)
            // The old line goes at once, so two never show together.
            .transition(.asymmetric(insertion: .opacity, removal: .identity))
        }
        .font(.system(size: 26, weight: .semibold))
        .foregroundStyle(Color.vividTextPrimary)
        .lineLimit(1)
        .animation(.linear(duration: 0.24), value: identity)
    }

    /// Only the credits are allowed to change in place, as the score and the
    /// quality arrive.
    private var identity: String {
        switch content.kind {
        case .credits: "credits"
        case .setting(let name, let value): "\(name)|\(value ?? "")"
        }
    }

    private func settingLine(name: String, value: String?) -> some View {
        HStack(spacing: 18) {
            Text(verbatim: name)
            if let value, !value.isEmpty {
                Text(verbatim: value)
                    .fontWeight(.medium)
                    .foregroundStyle(Color.vividSecondaryText)
            }
        }
        .frame(maxWidth: 1500)
        // VoiceOver hears this from the button.
        .accessibilityHidden(true)
    }

    private func creditsLine(_ credits: TVDetailCentredCredits) -> some View {
        HStack(spacing: 18) {
            if let credit = credits.credit, !credit.isEmpty {
                Text(verbatim: credit)
                    .fontWeight(.medium)
                    .foregroundStyle(Color.vividSecondaryText)
            }
            ForEach(Array(credits.quality.enumerated()), id: \.offset) { _, quality in
                Text(verbatim: quality)
                    .fixedSize()
            }
            if let score = credits.tmdbScore {
                HStack(spacing: 12) {
                    Image("TMDbAttributionLogo")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 139, height: 18)
                    Text(TMDbRatingBadge.label(for: score))
                }
                .fixedSize()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("TMDb rating \(TMDbRatingBadge.label(for: score)) out of 10")
            }
        }
        .frame(maxWidth: 1500)
    }
}
#endif
