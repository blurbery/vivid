import Foundation

/// What a Trending title's sheet offers besides its details.
enum TrendingTitleAction: Equatable {
    /// The title is in the profile's library already.
    case openInLibrary(contentId: String)
    /// The account has a request service (Silo's own requests or Seerr),
    /// so the title's request page can be opened.
    case request(mediaType: RequestMediaType, tmdbId: Int)

    /// A title already in the library opens there and is never offered as a
    /// request. Any other title can be requested when the account has a
    /// request service. Otherwise the sheet offers nothing.
    static func resolve(
        kind: TrendingTitle.Kind, tmdbId: Int, libraryContentId: String?, hasRequestBackend: Bool
    ) -> TrendingTitleAction? {
        if let libraryContentId, !libraryContentId.isEmpty {
            return .openInLibrary(contentId: libraryContentId)
        }
        guard hasRequestBackend, tmdbId > 0 else { return nil }
        return .request(mediaType: kind == .movie ? .movie : .series, tmdbId: tmdbId)
    }

    /// The button's symbol.
    var symbol: String {
        switch self {
        case .openInLibrary: "play.rectangle"
        case .request: "plus"
        }
    }

    /// The button's words.
    var title: String {
        switch self {
        case .openInLibrary:
            String(localized: "Open in Library")
        case .request(let mediaType, _):
            mediaType == .series ? String(localized: "Request Series") : String(localized: "Request Movie")
        }
    }
}

/// Works out a Trending title's action: whether the active profile's saved
/// library index has it, and whether the account has a request service.
/// Nothing is sent anywhere; the request page does its own loading.
@MainActor
@Observable
final class TrendingTitleActionModel {
    let title: TrendingTitle
    /// The title's content ID in the saved library index, once looked up.
    private(set) var libraryContentId: String?
    /// True once the library lookup has finished.
    private(set) var hasLookedUp = false

    init(title: TrendingTitle) {
        self.title = title
    }

    /// Nil until the library has answered, so a title that is in the
    /// library is never offered as a request first.
    var action: TrendingTitleAction? {
        guard hasLookedUp else { return nil }
        return TrendingTitleAction.resolve(
            kind: title.kind, tmdbId: title.tmdbId,
            libraryContentId: libraryContentId,
            hasRequestBackend: MediaRequestsSource.isAvailable
        )
    }

    /// Looks the title up in the saved library index. The index answers for
    /// the profile that is active when asked, and an answer for a profile
    /// that has since changed is dropped.
    func load() async {
        let found = await StudiosNetworksStore.shared.libraryContentId(
            tmdbId: title.tmdbId, media: title.kind == .movie ? .movie : .series
        )
        guard !Task.isCancelled else { return }
        libraryContentId = found
        hasLookedUp = true
    }
}
