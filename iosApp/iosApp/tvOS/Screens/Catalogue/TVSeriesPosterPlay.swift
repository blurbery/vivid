#if os(tvOS)
import Combine
import SwiftUI
import UIKit

/// Play on a series poster: Play/Pause on the remote, or Play Next Episode in
/// the poster's menu. It starts the episode the series page's Play would, and
/// opens that page when nothing can play or the server doesn't answer.
///
/// Only the poster with focus can be waiting, so the app has one of these.
/// The wait ends without playing when focus leaves the poster, another page
/// or player opens, or Vivid goes to the background.
@MainActor
@Observable
final class TVSeriesPosterPlay {
    typealias Start = TVDetailPlaybackRules.EpisodeStart

    static let shared = TVSeriesPosterPlay()

    static var menuTitle: String { String(localized: "Play Next Episode") }

    /// How long a wait goes on before the poster shows it, so an ordinary
    /// quick answer never flashes the dots.
    static let dotsDelay: Duration = .milliseconds(300)

    /// The series whose episode is being found.
    @ObservationIgnored private(set) var waitingID: String?
    /// The same series, once the wait is long enough to show.
    private(set) var dotsID: String?
    @ObservationIgnored private var search: Task<Void, Never>?
    @ObservationIgnored private var dots: Task<Void, Never>?
    @ObservationIgnored private var leavingApp: AnyCancellable?
    @ObservationIgnored private let find: @MainActor (String) async -> Start?

    /// The app uses `shared`; tests give theirs their own answer.
    init(find: @escaping @MainActor (String) async -> Start? = { await TVDetailPlaybackRules.readSeriesStart(seriesId: $0) }) {
        self.find = find
        leavingApp = NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)
            .sink { [weak self] _ in self?.cancel() }
    }

    /// Another press on the poster that's waiting does nothing.
    func press(contentId: String, posterURL: String?, backdropURL: String?, router: AppRouter,
               open: @escaping () -> Void) {
        guard waitingID != contentId else { return }
        cancel()
        waitingID = contentId
        let start = VividPlaybackHold.shared.waitingStart()
        let path = router.path
        let scope = VividCacheScope.current
        dots = Task { [weak self] in
            guard (try? await Task.sleep(for: Self.dotsDelay)) != nil, !Task.isCancelled else { return }
            self?.dotsID = contentId
        }
        let find = self.find
        search = Task { [weak self] in
            let episode = await find(contentId)
            guard !Task.isCancelled, let self else { return }
            endWait()
            guard router.path == path, router.presentedPlayer == nil, scope == VividCacheScope.current,
                  VividPlaybackHold.shared.permitsPlay(.viewer(start)) else { return }
            guard let episode else { return open() }
            router.presentPlayer(
                contentId: episode.contentId, fileId: episode.fileId,
                startFromBeginning: episode.fromBeginning, resumePosition: episode.resume,
                edition: episode.edition, posterURL: posterURL, backdropURL: backdropURL, viewerStart: start
            )
        }
    }

    /// Gives up the wait, or only the one for `contentId`.
    func cancel(_ contentId: String? = nil) {
        guard waitingID != nil, contentId == nil || contentId == waitingID else { return }
        search?.cancel()
        endWait()
    }

    private func endWait() {
        waitingID = nil
        search = nil
        dots?.cancel()
        dots = nil
        if dotsID != nil { dotsID = nil }
    }
}

extension TVDetailPlaybackRules {
    /// What Play on the series page would start, read from the server now.
    /// It goes through the page's kept model, so the page agrees when it
    /// opens and playback refreshes it. Nil when nothing can play or the
    /// season list or episodes couldn't be read.
    static func readSeriesStart(seriesId: String, cache: ItemDetailCache = .shared,
                                memory: EditionMemory = .shared) async -> EpisodeStart? {
        let scope = VividCacheScope.current
        let model = cache.viewModel(for: seriesId)
        guard let episode = await model.readOpeningEpisode(seriesId: seriesId) else { return nil }
        let id = episode.contentId
        // Without an answer the player chooses the file, as it does for the
        // page.
        let watch = try? await model.requests.watchDetail(id, true)
        guard !Task.isCancelled, scope == VividCacheScope.current else { return nil }
        if let watch, watch.contentId == id, !watch.versions.isEmpty {
            ResponseCache.shared.set(watch, for: CacheKey.itemWatchDetail(id))
        }
        return seriesStart(of: id, seriesId: seriesId, episode: episode, detail: nil, memory: memory)
    }
}

extension ItemDetailViewModel {
    /// Reads the season list, when the episodes were watched and Play's season
    /// again, and returns the episode Play starts. An open page keeps its
    /// season.
    func readOpeningEpisode(seriesId: String) async -> EpisodeListItem? {
        let listHadFailed = seasonListFailed
        // Not what a page left here: another device can have played since,
        // and without new dates the usual rule decides.
        dates = nil
        carryOn = nil
        askForDates(seriesId: seriesId)
        await loadSeasonList(seriesId: seriesId, autoSelect: false, pooled: true)
        guard !Task.isCancelled else { return nil }
        guard !seasonListFailed else {
            // A page opened next loads for itself, and doesn't start on this
            // failure.
            seasonListFailed = listHadFailed
            return nil
        }
        let lists = SeasonLists { number in
            let fresh = await self.refreshPlayedSeasons(seriesId: seriesId, seasonNumbers: [number])
            return fresh.contains(number) ? self.episodesBySeason[number] : nil
        }
        let reply = await readCarryOn { await lists.page($0) }
        guard !Task.isCancelled else { return nil }
        adopt(reply, seriesId: seriesId)
        guard let number = playSeason(of: seasons)?.seasonNumber, let episodes = await lists.page(number),
              !Task.isCancelled else { return nil }
        // Only that season's: a page left on another one still lists it, and
        // the viewer didn't choose it here.
        return playEpisode(in: episodes)
    }
}

/// Plays a series from its poster's menu.
struct TVPlayNextEpisodeButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(TVSeriesPosterPlay.menuTitle, systemImage: "play.fill")
        }
    }
}

/// The loading dots over a dimmed poster, as over a profile picture while
/// that profile is added. They sit inside the card's artwork, so its size and
/// focus lift stay as they are.
struct TVSeriesPlayDots: View {
    /// Nil for any card that isn't a series.
    let contentId: String?
    let isFocused: Bool

    var body: some View {
        // Only the focused poster watches for a wait, so a press redraws one.
        if let contentId, isFocused, TVSeriesPosterPlay.shared.dotsID == contentId {
            RoundedRectangle(cornerRadius: VividTheme.cornerRadius)
                .fill(.black.opacity(0.45))
                .overlay { VividLoadingDots() }
        }
    }
}

extension View {
    /// Gives up a series poster's Play once focus leaves it. Nil leaves every
    /// other card as it is.
    @ViewBuilder
    func tvSeriesPlayWait(_ contentId: String?, isFocused: Bool) -> some View {
        if let contentId {
            modifier(SeriesPlayWait(contentId: contentId, isFocused: isFocused))
        } else {
            self
        }
    }

    /// A poster's list menu, starting with Play Next Episode on a series. A
    /// poster without the menu gains none, unless it's a series and the Live
    /// tab is on: then every series poster's menu ends with Add to Live.
    @ViewBuilder
    func tvPosterMenu(_ items: PersonalListMenuItems?, playNext: (() -> Void)?,
                      live: @escaping () -> LiveCandidate?, open: @escaping () -> Void) -> some View {
        if let items, let playNext {
            contextMenu {
                TVPlayNextEpisodeButton(action: playNext)
                items
                AddToLiveMenuRow(candidate: live)
            }
        } else {
            personalListContextMenu(items, live: live, open: open)
        }
    }
}

private struct SeriesPlayWait: ViewModifier {
    let contentId: String
    let isFocused: Bool

    func body(content: Content) -> some View {
        content
            .onChange(of: isFocused) {
                if !isFocused { TVSeriesPosterPlay.shared.cancel(contentId) }
            }
            // The same series can be on the page twice, so a card without focus
            // going away says nothing about the one that was pressed.
            .onChange(of: contentId) { previous, _ in
                if isFocused { TVSeriesPosterPlay.shared.cancel(previous) }
            }
            .onDisappear {
                if isFocused { TVSeriesPosterPlay.shared.cancel(contentId) }
            }
    }
}
#endif
