import SwiftUI

/// A collection's stacked posters, a series' poster, a studio's logo or a
/// person's photo, as the pickers show it. It fills the width it's given and
/// keeps its kind's shape. The name under it belongs to the caller.
///
/// A collection's deck is deeper than it is wide. On iPhone and iPad the
/// front poster takes 88% of the width and the two behind it use the rest,
/// so decks line up in a grid. On Apple TV the front poster takes the whole
/// width and the deck runs `deckOverhang` past the trailing edge, which a
/// row leaves room for.
struct LiveSourceTile: View {
    let candidate: LiveCandidate

    #if os(tvOS)
    static let cornerRadius: CGFloat = 14
    private static let frontShare: CGFloat = 1
    private static let brandSize: CGFloat = 32
    private static let faceSize: CGFloat = 50
    private static let fill = Color(.sRGB, red: 17 / 255, green: 18 / 255, blue: 21 / 255)
    #else
    static let cornerRadius: CGFloat = 11
    private static let frontShare: CGFloat = 0.88
    private static let brandSize: CGFloat = 18
    private static let faceSize: CGFloat = 26
    private static let fill = Color(.sRGB, red: 32 / 255, green: 32 / 255, blue: 36 / 255)
    #endif
    /// How far a deck's last poster reaches past the front one, as a share
    /// of the front poster's width.
    static let deckOverhang: CGFloat = 0.15
    private static let plate = Color(.sRGB, red: 22 / 255, green: 22 / 255, blue: 24 / 255)

    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        switch candidate.source.kind {
        case .collection: deck
        case .series: poster(candidate.posters.first).aspectRatio(2 / 3, contentMode: .fit)
        case .studio: brand
        case .person: face
        }
    }

    // MARK: Collection

    private var deck: some View {
        let posters = Array(candidate.posters.prefix(3))
        // The front poster is 2:3, so the tile is as tall as that makes it.
        return Color.clear
            .aspectRatio(2 / (3 * Self.frontShare), contentMode: .fit)
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    let width = proxy.size.width * Self.frontShare
                    ZStack(alignment: .leading) {
                        if posters.count > 2 { behind(posters[2], depth: 2, width: width) }
                        if posters.count > 1 { behind(posters[1], depth: 1, width: width) }
                        poster(posters.first).frame(width: width, height: proxy.size.height)
                    }
                }
            }
    }

    /// A poster further down the deck: smaller, darker and shifted towards
    /// the trailing edge.
    private func behind(_ artwork: LiveCandidate.Artwork, depth: Int, width: CGFloat) -> some View {
        let scale: CGFloat = depth == 2 ? 0.84 : 0.92
        let shift: CGFloat = (depth == 2 ? Self.deckOverhang : 0.08) * width
        let shade: Double = depth == 2 ? 0.6 : 0.34
        let mirrored = layoutDirection == .rightToLeft
        return poster(artwork)
            .overlay(Color.black.opacity(shade).clipShape(shape))
            .frame(width: width, height: width * 1.5)
            .scaleEffect(scale, anchor: UnitPoint(x: mirrored ? 0 : 1, y: 0.5))
            .offset(x: mirrored ? -shift : shift)
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
    }

    private func poster(_ artwork: LiveCandidate.Artwork?) -> some View {
        ZStack {
            Self.fill
            if let artwork {
                AsyncImageView(url: artwork.url, thumbhash: artwork.thumbhash, placeholderStyle: .clear)
            }
        }
        .clipShape(shape)
        // A hairline that parts each poster from the one under it.
        .overlay(shape.strokeBorder(Color.black.opacity(0.5), lineWidth: 1).padding(-1))
    }

    // MARK: Studio or network

    /// The logo Home's tiles use, at their proportions. A studio Home doesn't
    /// know, as in the demo library, shows its name.
    private var brand: some View {
        Self.plate
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                if case .studio(let id) = candidate.source, let known = StudiosNetworksStore.shared.brand(id) {
                    GeometryReader { proxy in
                        StudioNetworkLogo(brand: known, url: StudiosNetworksStore.shared.results[id]?.logoURL)
                            .frame(maxWidth: proxy.size.width * 0.62,
                                   maxHeight: proxy.size.height * 0.42 * known.logoHeightScale)
                            .frame(width: proxy.size.width, height: proxy.size.height)
                    }
                } else {
                    brandName
                }
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
    }

    private var brandName: some View {
        Text(candidate.name)
            .font(.system(size: Self.brandSize, weight: .bold))
            .foregroundStyle(Color.vividTextStrong)
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, Self.brandSize / 2)
    }

    // MARK: Person

    private var face: some View {
        Self.plate
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let photo = candidate.photo {
                    AsyncImageView(url: photo.url, thumbhash: photo.thumbhash, placeholderStyle: .clear)
                } else {
                    Text(initials)
                        .font(.system(size: Self.faceSize, weight: .medium))
                        .foregroundStyle(Color.vividTextBody)
                }
            }
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
    }

    /// The first letters of the first and last names, for people with no
    /// photo.
    private var initials: String {
        let words = candidate.name.split(whereSeparator: \.isWhitespace)
        var letters = String(words.first?.prefix(1) ?? "")
        if words.count > 1, let last = words.last { letters += last.prefix(1) }
        return letters.uppercased()
    }
}
