#if os(iOS)
import SwiftUI

/// The download control a detail page puts in its top chrome: the series
/// control on series and season pages and on an episode of a series, and the
/// single-title one on a movie page or an episode without a series. Other
/// pages have none.
struct MobileDetailDownloadControl: View {
    let detail: ItemDetail
    let session: MobileDetailSession

    @State private var showsOptions = false

    /// The page types that offer a download.
    static func offers(type: String) -> Bool {
        switch type {
        case "movie", "episode", "series", "season": true
        default: false
        }
    }

    var body: some View {
        let model = session.model
        switch detail.type {
        case "series":
            SeriesDownloadMenuButton(
                detail: detail,
                seasons: model.seasons,
                selectedSeason: model.selectedSeason,
                episodes: model.episodes,
                episodesBySeason: model.episodesBySeason
            )
        case "season":
            // The selected season, or else the one the page is for.
            SeriesDownloadMenuButton(
                detail: detail,
                seasons: model.seasons,
                selectedSeason: model.selectedSeason ?? model.seasons.first { $0.seasonNumber == detail.seasonNumber },
                episodes: model.episodes,
                episodesBySeason: model.episodesBySeason
            )
        case "episode" where detail.seriesId != nil:
            SeriesDownloadMenuButton(
                detail: detail,
                seasons: model.seasons,
                selectedSeason: model.selectedSeason,
                episodes: model.episodes,
                episodesBySeason: model.episodesBySeason,
                episodeVersions: detail.versions ?? [],
                selectedVersionFileId: session.downloadVersionId(detail)
            )
        case "movie", "episode":
            DownloadActionButton(
                detail: detail,
                versions: detail.versions ?? [],
                selectedVersionFileId: session.downloadVersionId(detail),
                showOptions: $showsOptions
            )
        default:
            EmptyView()
        }
    }
}
#endif
