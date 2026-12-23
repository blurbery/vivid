import SwiftUI

/// The episodes of a season still to air, shown after the ones a library has.
///
/// Only Silo lists them (`SiloMissingEpisodes`). They stay out of the page's
/// own episode lists and are joined to them only where cards are drawn, so
/// Play, Next Up, Shuffle, downloads, watched changes and episode counts
/// never see one.
enum UpcomingEpisodes {
    /// The rows airing today or later, by the viewer's own calendar day.
    /// Silo's list also has aired episodes no library has, which stay hidden.
    static func upcoming(in rows: [EpisodeListItem], now: Date = Date(), calendar: Calendar = .current) -> [EpisodeListItem] {
        // Air dates are Gregorian whatever calendar the device uses.
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let today = gregorian.dateComponents([.year, .month, .day], from: now)
        guard let year = today.year, let month = today.month, let day = today.day else { return [] }
        return rows.compactMap { row in
            guard let airs = row.airDate.flatMap(calendarDay), airs >= (year, month, day) else { return nil }
            var episode = row
            episode.isUpcoming = true
            return episode
        }
    }

    /// `page` with a season's upcoming episodes in order. The library's own
    /// episode always replaces the upcoming one.
    static func joined(_ page: [EpisodeListItem], with upcoming: [EpisodeListItem]?) -> [EpisodeListItem] {
        guard let upcoming, !upcoming.isEmpty else { return page }
        // A file that holds several episodes is one row naming the others.
        let spanned = page.flatMap { $0.spannedEpisodes ?? [] }
        let ids = Set(page.map(\.contentId) + spanned.compactMap(\.contentId))
        let numbers = Set(page.map(\.episodeNumber) + spanned.compactMap(\.episodeNumber))
        let extra = upcoming.filter { !ids.contains($0.contentId) && !numbers.contains($0.episodeNumber) }
        guard !extra.isEmpty else { return page }
        return (page + extra).sorted { ($0.episodeNumber, $0.contentId) < ($1.episodeNumber, $1.contentId) }
    }

    /// Only seasons whose own page has loaded, so an upcoming episode never
    /// stands in for a season that is still loading.
    static func joined(_ pages: [Int: [EpisodeListItem]], with upcoming: [Int: [EpisodeListItem]]) -> [Int: [EpisodeListItem]] {
        guard !upcoming.isEmpty else { return pages }
        return Dictionary(uniqueKeysWithValues: pages.map { ($0.key, joined($0.value, with: upcoming[$0.key])) })
    }

    private static func calendarDay(_ text: String) -> (Int, Int, Int)? {
        let parts = text.prefix(10).split(separator: "-").compactMap { Int($0) }
        return parts.count == 3 ? (parts[0], parts[1], parts[2]) : nil
    }

    // MARK: Text

    static var label: String {
        String(localized: "seriesStatus.upcoming", defaultValue: "Upcoming", comment: "Series status poster badge")
    }

    /// "Airs 5 Jan 2027".
    static func airs(_ episode: EpisodeListItem) -> String? {
        DetailDateFormatting.abbreviatedDate(episode.airDate).map {
            String(localized: "Airs \($0)", comment: "An episode's air date still to come, e.g. Airs 5 Jan 2027")
        }
    }

    /// The date line under an episode's card.
    static func dateLine(_ episode: EpisodeListItem) -> String {
        (episode.isUpcoming ? airs(episode) : DetailDateFormatting.abbreviatedDate(episode.airDate)) ?? ""
    }

    /// What VoiceOver reads after the title.
    static func spoken(_ episode: EpisodeListItem) -> String {
        [label, airs(episode)].compactMap { $0 }.joined(separator: ", ")
    }
}

/// The pill on an upcoming episode's artwork, where the runtime sits on the
/// others. It carries the date on cards with no date line.
struct UpcomingEpisodePill: View {
    let episode: EpisodeListItem
    var showsDate = false
    var metrics: MediaStatusRowMetrics = .standard

    private var text: String {
        guard showsDate, let day = DetailDateFormatting.dayAndMonth(episode.airDate) else { return UpcomingEpisodes.label }
        return "\(UpcomingEpisodes.label) \u{00B7} \(day)"
    }

    var body: some View {
        Text(verbatim: text)
            .lineLimit(1)
            .modifier(MediaStatusPillStyle(
                fontSize: metrics.pillFontSize,
                horizontalPadding: metrics.pillHorizontalPadding,
                verticalPadding: 4,
                fillOpacity: 0.6
            ))
            .padding(.trailing, metrics.padding)
            .padding(.bottom, metrics.padding)
            .frame(maxWidth: .infinity, alignment: .bottomTrailing)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Keeps a detail page's upcoming episodes current: read when the page opens
/// or its season changes, on a new day, and on coming back to the app.
private struct UpcomingEpisodesLoader: ViewModifier {
    let model: ItemDetailViewModel

    @State private var refreshes = 0
    @State private var leftApp = false
    @Environment(\.scenePhase) private var scenePhase

    private struct Trigger: Equatable {
        let seasonId: String?
        let refreshes: Int
    }

    func body(content: Content) -> some View {
        content
            .task(id: Trigger(seasonId: model.selectedSeason?.contentId, refreshes: refreshes)) {
                await model.loadUpcomingEpisodes()
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in
                refreshes += 1
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background {
                    leftApp = true
                } else if phase == .active, leftApp {
                    leftApp = false
                    refreshes += 1
                }
            }
    }
}

extension View {
    func loadsUpcomingEpisodes(_ model: ItemDetailViewModel) -> some View {
        modifier(UpcomingEpisodesLoader(model: model))
    }

    /// Dims an upcoming episode's artwork, the series' background, or shows
    /// the film symbol when the series has none. Leaves every other episode's artwork untouched.
    @ViewBuilder
    func upcomingArtwork(_ episode: EpisodeListItem, symbolSize: CGFloat) -> some View {
        if episode.isUpcoming {
            ZStack {
                Color.vividSurfaceElevated
                if episode.stillUrl?.isEmpty == false {
                    self.saturation(0.55).opacity(0.42)
                } else {
                    Image(systemName: "film")
                        .font(.system(size: symbolSize))
                        .foregroundStyle(Color.vividSecondaryText)
                }
            }
        } else {
            self
        }
    }
}
