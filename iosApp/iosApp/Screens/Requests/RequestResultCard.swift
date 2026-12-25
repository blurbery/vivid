import SwiftUI

/// The words and dot colour of a status ribbon.
struct RequestRibbonContent: Equatable {
    let label: String
    let tint: Color
}

/// The small capsule naming a title's request state over its poster.
struct RequestStatusRibbon: View {
    let content: RequestRibbonContent

    init(badge: RequestBadge) {
        content = RequestRibbonContent(label: badge.label, tint: badge.tint)
    }

    init(content: RequestRibbonContent) {
        self.content = content
    }

    #if os(tvOS)
    private let spacing: CGFloat = 8
    private let dotSize: CGFloat = 10
    private let fontSize: CGFloat = 20
    private let horizontalPadding: CGFloat = 16
    private let verticalPadding: CGFloat = 8
    /// Longer labels shrink a little to fit a seven-across poster instead
    /// of cutting off.
    private let minimumScale: CGFloat = 0.8
    #else
    private let spacing: CGFloat = 5
    private let dotSize: CGFloat = 6
    private let fontSize: CGFloat = 10
    private let horizontalPadding: CGFloat = 8
    private let verticalPadding: CGFloat = 4
    private let minimumScale: CGFloat = 1
    #endif

    var body: some View {
        HStack(spacing: spacing) {
            Circle()
                .fill(content.tint)
                .frame(width: dotSize, height: dotSize)
            Text(content.label)
                .font(.system(size: fontSize, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(minimumScale)
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, verticalPadding)
        .background(Capsule().fill(Color.black.opacity(0.62)))
        .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 1))
        .accessibilityHidden(true)
    }
}

/// A request search result as a poster card that opens its request page.
struct RequestResultCard: View {
    let result: RequestMediaResult
    #if os(tvOS)
    let width: CGFloat
    #else
    /// The card's width when a grid fits its cards to its columns. Nil
    /// uses the poster size chosen in Settings.
    var width: CGFloat? = nil
    #endif
    /// Called as the card opens its request page.
    var onOpen: () -> Void = {}
    /// My Requests' own status words, shown instead of the card's badge.
    var ribbon: RequestRibbonContent? = nil
    /// Opens the request page in place of the router, for a list that
    /// pushes it itself.
    var onSelect: (() -> Void)? = nil
    /// True on My Requests, whose cards keep a menu that is empty unless
    /// `onCancel` is set.
    var offersCancel = false
    var onCancel: (() -> Void)? = nil

    @Environment(AppRouter.self) private var router

    #if os(tvOS)
    private let ribbonInset: CGFloat = 14
    #else
    private let ribbonInset: CGFloat = 6
    #endif

    /// Size from the profile; the caption follows Home's choice, as on a
    /// library card.
    private var presentation: CardPresentationPreference {
        var value = UICustomizationPreferences.shared.cardPresentation
        value.caption = TVHomeCardPreferences.shared.presentation.caption
        return value
    }

    private var cardWidth: CGFloat {
        #if os(tvOS)
        width
        #else
        width ?? VividTheme.posterCardWidth * presentation.posterSize.scale
        #endif
    }

    private var cardHeight: CGFloat {
        cardWidth * VividTheme.posterCardHeight / VividTheme.posterCardWidth
    }

    private var shownRibbon: RequestRibbonContent? {
        if let ribbon { return ribbon }
        return RequestBadge.forCard(availability: result.availability, request: result.request)
            .map { RequestRibbonContent(label: $0.label, tint: $0.tint) }
    }

    private var shownYear: Int? {
        guard let year = result.year, year > 0 else { return nil }
        return year
    }

    private var accessibilityText: String {
        var text = result.title
        if let shownYear { text += ", " + String(shownYear) }
        if let shownRibbon { text += ", " + shownRibbon.label }
        return text
    }

    var body: some View {
        #if os(tvOS)
        VStack(alignment: .leading, spacing: 22) {
            Button(action: open) {
                artwork
            }
            .buttonStyle(.card)
            .accessibilityLabel(accessibilityText)
            .modifier(RequestCancelMenu(isOffered: offersCancel, action: onCancel))
            if presentation.caption.showsTitle {
                caption
            }
        }
        .frame(width: cardWidth, alignment: .leading)
        #else
        Button(action: open) {
            VStack(alignment: .leading, spacing: 4) {
                artwork
                if presentation.caption.showsTitle {
                    caption
                }
            }
        }
        .buttonStyle(.plain)
        .frame(width: cardWidth)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .modifier(RequestCancelMenu(isOffered: offersCancel, action: onCancel))
        #endif
    }

    private func open() {
        onOpen()
        if let onSelect {
            onSelect()
        } else {
            router.navigate(to: .requestDetail(mediaType: result.mediaType, tmdbId: result.tmdbId))
        }
    }

    private var artwork: some View {
        ZStack(alignment: .topTrailing) {
            if let url = RequestArtworkURL.poster(result.posterPath) {
                AsyncImageView(url: url, targetSize: CGSize(width: cardWidth, height: cardHeight), contentMode: .fill)
                    .frame(width: cardWidth, height: cardHeight)
                    .clipped()
            } else {
                Rectangle()
                    .fill(Color.vividSurfaceElevated)
                    .overlay {
                        Text(result.title)
                            .font(.vividCaption.weight(.semibold))
                            .foregroundStyle(Color.vividSecondaryText)
                            .multilineTextAlignment(.center)
                            .padding(12)
                    }
            }
            if let shownRibbon {
                RequestStatusRibbon(content: shownRibbon)
                    .padding(ribbonInset)
            }
        }
        .frame(width: cardWidth, height: cardHeight)
        .clipShape(RoundedRectangle(cornerRadius: VividTheme.cornerRadius))
    }

    private var caption: some View {
        VStack(alignment: .leading, spacing: 4) {
            title
            if presentation.caption.showsMetadata, let shownYear {
                Text(verbatim: String(shownYear))
                    .vividFont(.caption)
                    .foregroundStyle(Color.vividSecondaryText)
            }
        }
        .frame(width: cardWidth, alignment: .leading)
    }

    private var title: some View {
        #if os(tvOS)
        Text(result.title)
            .font(.vividSubheadline)
            .foregroundStyle(Color.vividOnSurface)
            .lineLimit(1)
            .truncationMode(.tail)
        #else
        Text(result.title)
            .vividFont(.subheadline)
            .foregroundStyle(Color.vividOnSurface)
            // The year follows the title directly, as on a library card,
            // whether the title takes one line or two.
            .lineLimit(2)
            .multilineTextAlignment(.leading)
        #endif
    }
}

/// My Requests' press-and-hold menu on a card. Search's cards have none.
/// The menu stays attached while a request can't be cancelled, with nothing
/// in it, so a card keeps its identity and focus when its request changes.
private struct RequestCancelMenu: ViewModifier {
    let isOffered: Bool
    let action: (() -> Void)?

    func body(content: Content) -> some View {
        if isOffered {
            content.contextMenu {
                if let action {
                    Button(role: .destructive, action: action) {
                        Label("Cancel Request", systemImage: "xmark.circle")
                    }
                }
            }
        } else {
            content
        }
    }
}

#if !os(tvOS)
/// A horizontal row of result cards for iPhone and iPad.
struct RequestResultRail: View {
    let results: [RequestMediaResult]
    var onOpen: () -> Void = {}

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 12) {
                ForEach(results) { result in
                    RequestResultCard(result: result, onOpen: onOpen)
                }
            }
            .phoneMediaRailBounds()
        }
    }
}
#endif
