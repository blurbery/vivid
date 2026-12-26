#if os(tvOS)
import SwiftUI

/// Settings > General > Appearance > Detail Pages, on Apple TV only: how the
/// movie and series pages open. The shelves under them are the same in both.
enum TVDetailPageStyle: String, CaseIterable, Identifiable {
    /// The logo, details and buttons in the middle of the screen.
    case centreStage
    /// The logo in the corner, and the details beside the poster.
    case original

    static let storageKey = "vivid.tv.detailPageStyle"
    static let defaultValue: TVDetailPageStyle = .centreStage

    /// The saved choice, for code outside a view.
    static var current: TVDetailPageStyle {
        UserDefaults.standard.string(forKey: storageKey).flatMap(Self.init(rawValue:)) ?? defaultValue
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .centreStage: String(localized: "Centre Stage", comment: "Apple TV detail page layout with everything in the middle")
        case .original: String(localized: "detailPages.original", defaultValue: "Original", comment: "Apple TV detail page layout: Vivid's first one")
        }
    }

    /// The one-line description under the Detail Pages row for this layout.
    var detail: LocalizedStringResource {
        switch self {
        case .centreStage: "Movies and series open with everything in the middle."
        case .original: "Movies and series open with the details beside the poster."
        }
    }
}
#endif
