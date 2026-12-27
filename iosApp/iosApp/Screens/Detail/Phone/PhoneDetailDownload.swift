#if os(iOS)
import SwiftUI

/// What a detail page puts in its top chrome: Share and Download on one
/// piece of glass on a movie or series page, and Download alone elsewhere or
/// for a title with no public ID to share. With downloads off for the
/// account Share stands alone, in the same place.
struct MobileDetailTopControl: View {
    let detail: ItemDetail
    let session: MobileDetailSession

    var body: some View {
        if let link = SharedTitleLink(detail: detail) {
            MobileChromePill {
                TitleShareButton(link: link, title: detail.title, year: detail.year)
            } other: {
                MobileDetailDownloadControl(detail: detail, session: session)
            }
        } else {
            MobileDetailDownloadControl(detail: detail, session: session)
        }
    }
}

/// Opens the system's share sheet with a link to the title. The link's own
/// page gives the sheet and Messages the card, with the title's artwork: a
/// preview from here would stand in for it. The name is a mail's subject.
private struct TitleShareButton: View {
    let link: SharedTitleLink
    let title: String
    let year: Int?

    var body: some View {
        // A server can put anything in a name, so it's cleaned as Prism's is.
        let name = PrismTitle.cleanedText(title) ?? "Vivid"
        let label = year.map { "\(name) (\(String($0)))" } ?? name
        ShareLink(item: link.webURL, subject: Text(verbatim: label)) {
            MobileChromeControlFace {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    // The arrow makes the symbol look low in the circle.
                    .offset(y: -1.5)
            }
        }
        .plainOrDuoPressButtonStyle()
        .accessibilityLabel("Share")
    }
}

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
