#if os(tvOS)
import SwiftUI

/// Settings > General > Appearance > Episodes & Extras, on Apple TV only:
/// what sits under the opening screen of the movie and series pages. It works
/// with either `TVDetailPageStyle`.
enum TVDetailExtrasStyle: String, CaseIterable, Identifiable {
    /// Rows of cards that scroll up the page.
    case shelves
    /// One screen of tabs, with the episodes in a list.
    case list

    static let storageKey = "vivid.tv.detailExtrasStyle"
    static let defaultValue: TVDetailExtrasStyle = .shelves

    /// The saved choice, for code outside a view.
    static var current: TVDetailExtrasStyle {
        UserDefaults.standard.string(forKey: storageKey).flatMap(Self.init(rawValue:)) ?? defaultValue
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .shelves: String(localized: "detailExtras.shelves", defaultValue: "Shelves", comment: "Apple TV detail page layout: rows of cards under the opening screen")
        case .list: String(localized: "detailExtras.list", defaultValue: "List", comment: "Apple TV detail page layout: tabs with the episodes in a list")
        }
    }

    /// The one-line description under the Episodes & Extras row.
    var detail: LocalizedStringResource {
        switch self {
        case .shelves: "Episodes, trailers and cast are in rows you scroll through."
        case .list: "Episodes are in a list, with trailers, cast and details in tabs."
        }
    }
}
#endif
