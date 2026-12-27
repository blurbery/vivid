#if os(tvOS)
import SwiftUI

/// Settings > General > Appearance > Spotlight Layout, on Apple TV only:
/// where a Home Spotlight slide's logo, details and overview sit, and how
/// far down its picture goes. The carousel works the same in both.
enum TVSpotlightStyle: String, CaseIterable, Identifiable {
    /// In the middle, as `TVDetailPageStyle.centreStage` has them, with
    /// the whole logo on a taller picture.
    case centreStage
    /// On the left, in line with the original detail page's logo.
    case original

    static let storageKey = "vivid.tv.spotlightStyle"
    static let defaultValue: TVSpotlightStyle = .original

    var id: String { rawValue }

    /// The height of the card's sharp picture. The card, the shading around
    /// it, the focus pull and the countdown pill all take it from here, so
    /// they always line up.
    var pictureHeight: CGFloat {
        switch self {
        // Ends just above the details line, 20 points under the logo.
        case .centreStage: 800
        // A wide band (2.5:1), with the logo hanging over its bottom edge.
        case .original: 720
        }
    }

    /// The same names as the Detail Pages choices they go with.
    var title: String {
        switch self {
        case .centreStage: TVDetailPageStyle.centreStage.title
        case .original: TVDetailPageStyle.original.title
        }
    }

    /// The one-line description under the Spotlight Layout row.
    var detail: LocalizedStringResource {
        switch self {
        case .centreStage: "The logo and details are in the middle, with a taller picture."
        case .original: "The logo and details are on the left, under the picture."
        }
    }
}
#endif
