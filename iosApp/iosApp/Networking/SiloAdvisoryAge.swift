import Foundation

/// Silo's advisory age: an age a service such as Common Sense Media suggests
/// a movie or series for, which Silo sends beside the content rating as
/// `advisory_age` and `advisory_source`.
///
/// It is a recommendation, never the certification, so a page shows it with a
/// symbol and no box after the content rating, and VoiceOver names who
/// suggested it. A title without one hasn't been looked up yet, which says
/// nothing about who it suits, so its page shows nothing. Emby and Jellyfin have no advisory.
///
/// There's no setting: a server has ages only once whoever runs it has set
/// them up, so a page shows one whenever Silo sends it. Silo's own per-profile
/// `catalog.show_advisory_age` covers Silo's apps and isn't read.
enum SiloAdvisoryAge {
    /// What a title page shows beside the content rating.
    struct Label: Equatable, Sendable {
        /// The age, as in "13+", which the page sets after a parent and
        /// child symbol. The same in every language.
        let text: String
        /// What VoiceOver reads in its place.
        let accessibilityLabel: String
    }

    /// The services Vivid can name. An advisory from any other source shows
    /// nothing, since a bare age would read as a certification.
    static func sourceName(_ source: String?) -> String? {
        switch source {
        case "commonsense": "Common Sense"
        case "mdblist": "MDBList"
        default: nil
        }
    }

    /// Silo's advisory ages run from 1 to 21, the range its profile limit
    /// takes. Anything else isn't an age to show.
    static let ages = 1...21

    static func label(age: Int?, source: String?, type: String, provider: MediaServerProvider) -> Label? {
        guard provider == .silo,
              VividMediaType.isMovieLibrary(type) || VividMediaType.isSeries(type),
              let age, ages.contains(age), let name = sourceName(source) else { return nil }
        return Label(
            text: "\(age)+",
            accessibilityLabel: String(
                localized: "\(name) suggests age \(age) and up",
                comment: "VoiceOver label for the advisory age on a movie or series page, e.g. Common Sense suggests age 13 and up"
            )
        )
    }

    /// The label for a title on the active server.
    @MainActor
    static func label(for detail: ItemDetail) -> Label? {
        label(age: detail.advisoryAge, source: detail.advisorySource, type: detail.type, provider: .active)
    }
}
