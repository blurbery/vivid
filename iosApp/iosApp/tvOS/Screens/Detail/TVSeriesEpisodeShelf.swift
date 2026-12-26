#if os(tvOS)
import SwiftUI

/// The series page's season selector, the shown season's synopsis and
/// poster, and one continuous row of every loaded season's episodes.
///
/// Coming down from the hero, the shelf opens on the Play target's season
/// and episode. After that, the browsed season follows the selector and
/// the focused episode, and the shown season's name, synopsis and poster
/// follow the scroll position.
struct TVSeriesEpisodeShelf: View {
    let seasons: [Season]
    /// Loaded episode pages by season number, spoilers already covered.
    let pages: [Int: [EpisodeListItem]]
    /// The season whose episodes couldn't be read.
    let failedSeasonNumber: Int?
    let selectedSeason: Season?
    /// Stands in for a season that has no poster of its own.
    let seriesPosterUrl: String?
    /// Shown for a season that has no synopsis of its own, or whose
    /// synopsis is held back as a spoiler.
    let seriesOverview: String?
    /// With spoilers hidden, the seasons the viewer hasn't reached, which
    /// show the series synopsis instead of their own.
    let futureSeasonIDs: Set<String>
    /// The episode Play targets, marked as current.
    let currentEpisodeId: String?
    /// Where focus lands when it comes down from the hero.
    let playTarget: EpisodeListItem?
    let isActionRowFocused: Bool
    let favoriteStates: [String: Bool]
    let onSelectSeason: (Season) -> Void
    /// Set when the season list couldn't be read, to ask for it again.
    let onRetrySeasons: (() -> Void)?
    /// Try Again or Load Season has taken focus.
    let onRetryFocused: () -> Void
    let onPlayEpisode: (String) -> Void
    let onSetWatched: (String, Bool) async -> Bool
    let onSetFavorite: (String, Bool) async -> Bool

    private static let slotWidth: CGFloat = 440
    private static let cardCentre: CGFloat = 200
    /// The season name (68), the gap under it (10), the 26-point facts
    /// line, and four 28-point lines of synopsis, about 251 points in
    /// Latin text, with a little room for scripts whose lines stand taller. At the
    /// fold the episode row's captions then end about 80 points above the
    /// screen's bottom edge and the next shelf's heading starts below it.
    /// The poster beside the header hangs from its bottom edge, so it
    /// rises with the header.
    private static let headerHeight: CGFloat = 270
    /// The season synopsis' width. It stops well short of the poster on
    /// the trailing side.
    private static let synopsisWidth: CGFloat = 1300

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var selectorFocused: Bool
    @FocusState private var retryFocused: Bool
    @FocusState private var focusedEpisodeId: String?

    @State private var browseSeasonId: String?
    @State private var scrollSeasonId: String?
    /// The episode focus was last on in the row, cleared when the season
    /// selector takes focus. Focus is nowhere for a moment between two
    /// cards, and the season in view keeps following this card then.
    @State private var lastFocusedEpisodeId: String?
    @State private var isEnteringFromHero = true
    @State private var pendingSeasonJump: Int?
    @State private var pendingEpisodeJump: String?
    @State private var isSeeded = false
    /// Set by a failure and kept until a season is picked, so the row
    /// doesn't move under the episodes that take the message's place.
    @State private var hidesUnfetchedSeasons = false
    @State private var dwellTask: Task<Void, Never>?
    /// The season stepped to on the selector, shown before it loads.
    @State private var stepSeasonId: String?
    @State private var showsWatchedFailure = false
    @Environment(\.seasonWatchedAction) private var setSeasonWatched
    @Environment(TVDetailScrollState.self) private var pageScroll: TVDetailScrollState?

    private var shownSeasonId: String? {
        stepSeasonId ?? scrollSeasonId ?? browseSeasonId ?? selectedSeason?.contentId
    }

    private var targetSeason: Season? {
        guard let playTarget else { return nil }
        return seasons.first { $0.seasonNumber == playTarget.seasonNumber }
    }

    /// The failed season, while it has no episodes to show.
    private var failedSeason: Int? {
        failedSeasonNumber.flatMap { pages[$0] == nil ? $0 : nil }
    }

    /// Whether a season without episodes has a place in the row: the failed
    /// one, or with no failure showing, one that hasn't been fetched yet.
    /// The selector reaches the others.
    private func hasLoadSlot(_ season: Season) -> Bool {
        season.seasonNumber == failedSeason || (failedSeason == nil && !hidesUnfetchedSeasons)
            || focusedEpisodeId == Self.loadFocusID(season)
    }

    private var shownEpisodeIds: [String] {
        seasons.flatMap { pages[$0.seasonNumber]?.map(\.contentId) ?? [] }
    }

    var body: some View {
        ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 24) {
                header(proxy)
                episodeRow(proxy)
            }
            .onPlayPauseCommand {
                guard let id = focusedEpisodeId, let episode = episode(id), !episode.isUpcoming else { return }
                onPlayEpisode(id)
            }
            .onChange(of: playTarget?.contentId, initial: true) { _, _ in
                prepareEntry(proxy)
            }
            .onChange(of: isActionRowFocused) { _, focused in
                guard focused else { return }
                isEnteringFromHero = true
                prepareEntry(proxy)
            }
            .onChange(of: seasons.map(\.contentId)) { _, _ in
                if retryFocused { leaveRetry() }
                prepareEntry(proxy)
            }
            .onChange(of: retryFocused) { _, focused in
                if focused { onRetryFocused() } else { leaveRetry() }
            }
            .onChange(of: shownEpisodeIds, initial: true) { _, _ in
                episodesChanged(proxy)
            }
            .onChange(of: failedSeason, initial: true) { _, failed in
                guard failed != nil else { return }
                hidesUnfetchedSeasons = true
                jumpWhenReady(proxy)
            }
            .onChange(of: selectorFocused) { _, focused in
                selectorFocusChanged(focused, proxy: proxy)
            }
            .onChange(of: focusedEpisodeId) { oldValue, newValue in
                episodeFocusChanged(from: oldValue, to: newValue)
            }
        }
    }

    // MARK: Season header

    private var shownSeason: Season? {
        seasons.first { $0.contentId == shownSeasonId } ?? selectedSeason
    }

    /// The season selector, fixed at the top, over the shown season's
    /// facts and synopsis, with its poster
    /// on the trailing side. The poster rises into the space beside the
    /// pinned logo without adding height, and never takes focus.
    private func header(_ proxy: ScrollViewProxy) -> some View {
        let season = shownSeason
        return VStack(alignment: .leading, spacing: 10) {
            // The section spans the shelf, so focus reaches the name from
            // any episode below it and from anywhere on the action row.
            selector(proxy)
                .frame(maxWidth: .infinity, alignment: .leading)
                .focusSection()
            if let season {
                TVSeasonSummary(
                    season: season,
                    showsSynopsis: !futureSeasonIDs.contains(season.contentId),
                    seriesOverview: seriesOverview,
                    maxWidth: Self.synopsisWidth
                )
            }
        }
        .frame(height: Self.headerHeight, alignment: .topLeading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottomTrailing) {
            TVSeasonPosterCard(season: season, seriesPosterUrl: seriesPosterUrl)
        }
    }

    // MARK: Season selector

    /// Specials first, then the numbered seasons, as Left and Right step
    /// through them.
    private var orderedSeasons: [Season] {
        seasons.filter { $0.seasonNumber == 0 } + seasons.filter { $0.seasonNumber != 0 }
    }

    /// The shown season's name, always in the same place over its synopsis.
    /// It is the one season control: Left and Right step through the
    /// seasons, and Select opens the list of them, which also holds the
    /// shown season's watched action.
    @ViewBuilder
    private func selector(_ proxy: ScrollViewProxy) -> some View {
        if let season = shownSeason {
            let ordered = orderedSeasons
            let index = ordered.firstIndex { $0.contentId == season.contentId }
            Menu {
                ForEach(ordered, id: \.contentId) { entry in
                    Button {
                        jump(to: entry, proxy: proxy)
                    } label: {
                        TVDetailMenuRow.label(
                            TVDetailMenuRow.text(Self.pillTitle(entry), detail: Self.episodeCount(entry)),
                            isSelected: entry.contentId == season.contentId
                        )
                    }
                }
                if let setSeasonWatched {
                    let isPlayed = season.userData?.played == true
                    Divider()
                    Button {
                        let seasonId = season.contentId
                        Task {
                            if await !setSeasonWatched(seasonId, !isPlayed) {
                                showsWatchedFailure = true
                            }
                        }
                    } label: {
                        if isPlayed {
                            Label("Mark Season Unwatched", systemImage: "checkmark.circle")
                        } else {
                            Label("Mark Season Watched", systemImage: "checkmark.circle")
                        }
                    }
                }
            } label: {
                TVSeasonSelectorLabel(
                    title: Self.pillTitle(season),
                    reservedTitle: Self.reservedTitle(for: season),
                    isFocused: selectorFocused,
                    hasPrevious: (index ?? 0) > 0,
                    hasNext: index.map { $0 < ordered.count - 1 } ?? false
                )
            }
            .menuStyle(.button)
            .buttonStyle(TVSeasonSelectorStyle())
            .focusEffectDisabled()
            .accessibilityLabel(Text(verbatim: Self.pillTitle(season)))
            .focused($selectorFocused)
            .onMoveCommand { direction in
                switch direction {
                case .left: step(by: -1, proxy: proxy)
                case .right: step(by: 1, proxy: proxy)
                default: break
                }
            }
            .alert("Couldn’t update season", isPresented: $showsWatchedFailure) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Please try again.")
            }
        } else if let onRetrySeasons {
            // Stays while the list loads, so focus stays with it.
            VStack(alignment: .leading, spacing: 20) {
                TVEpisodesFailedMessage()
                Button("Try Again", action: onRetrySeasons)
                    .focused($retryFocused)
            }
        }
    }

    /// The selector takes Try Again's place once the seasons arrive, and its
    /// focus with it.
    private func leaveRetry() {
        guard !seasons.isEmpty else { return }
        selectorFocused = true
    }

    /// A season name as wide as any with the same number of digits, so
    /// the arrows hold one place across the single-digit seasons and step
    /// out once for the two-digit ones.
    private static func reservedTitle(for season: Season) -> String {
        let digits = max(String(season.seasonNumber).count, 1)
        return String(localized: "Season \(String(repeating: "8", count: digits))")
    }

    private static func episodeCount(_ season: Season) -> String? {
        season.episodeCount > 0 ? String(localized: "\(season.episodeCount) Episodes") : nil
    }

    /// Goes straight to a season picked from the list.
    private func jump(to season: Season, proxy: ScrollViewProxy) {
        dwellTask?.cancel()
        dwellTask = nil
        stepSeasonId = nil
        scrollSeasonId = nil
        selectPill(season, proxy: proxy)
    }

    /// Shows the next or previous season straight away, and loads it once
    /// the stepping pauses, so holding a direction doesn't load every
    /// season on the way.
    private func step(by offset: Int, proxy: ScrollViewProxy) {
        let ordered = orderedSeasons
        guard ordered.count > 1, let current = shownSeason,
              let index = ordered.firstIndex(where: { $0.contentId == current.contentId }) else { return }
        let next = index + offset
        guard ordered.indices.contains(next) else { return }
        let id = ordered[next].contentId
        isEnteringFromHero = false
        // A jump still waiting on the browsed season's episodes stays
        // armed: committing a step replaces it, and stepping back to that
        // season needs it.
        scrollSeasonId = nil
        stepSeasonId = id
        dwellTask?.cancel()
        dwellTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .milliseconds(150))
            } catch {
                return
            }
            guard stepSeasonId == id else { return }
            commitStep(proxy)
        }
    }

    private func commitStep(_ proxy: ScrollViewProxy) {
        dwellTask?.cancel()
        dwellTask = nil
        guard let id = stepSeasonId, let season = seasons.first(where: { $0.contentId == id }) else { return }
        stepSeasonId = nil
        // Stepping away and back keeps the row where it was, such as on
        // the Play target, rather than jumping to the first episode.
        guard id != (browseSeasonId ?? selectedSeason?.contentId) else { return }
        selectPill(season, proxy: proxy)
    }

    private func selectorFocusChanged(_ focused: Bool, proxy: ScrollViewProxy) {
        if focused {
            lastFocusedEpisodeId = nil
            pageScroll?.requestFold(within: 200)
            if isEnteringFromHero { prepareEntry(proxy) }
            scrollSeasonId = nil
        } else {
            commitStep(proxy)
        }
    }

    /// "Specials" or "Season N"; a season's own title isn't used here.
    static func pillTitle(_ season: Season) -> String {
        season.seasonNumber == 0
            ? String(localized: "Specials")
            : String(localized: "Season \(String(season.seasonNumber))")
    }

    // MARK: Episode row

    private func episodeRow(_ proxy: ScrollViewProxy) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 40) {
                ForEach(seasons, id: \.contentId) { season in
                    if let page = pages[season.seasonNumber] {
                        ForEach(page, id: \.contentId) { episode in
                            TVSeriesShelfCard(
                                episode: episode,
                                isCurrent: episode.contentId == currentEpisodeId,
                                isFavorite: favoriteStates[episode.contentId] ?? false,
                                focus: $focusedEpisodeId,
                                onPlay: { onPlayEpisode(episode.contentId) },
                                onSetWatched: { await onSetWatched(episode.contentId, $0) },
                                onSetFavorite: { await onSetFavorite(episode.contentId, $0) }
                            )
                            .id(episode.contentId)
                        }
                    } else if hasLoadSlot(season) {
                        loadSlot(season)
                    }
                }
            }
            .scrollTargetLayout()
            .padding(.vertical, 20)
        }
        // Focus scrolls the row a card at a time, with a card always at
        // the leading edge. Without this, landing on an episode that has
        // others before it nudges the row to show a strip of the previous
        // one, so the row only stayed put on a season's very first episode.
        .scrollTargetBehavior(.viewAligned)
        .scrollClipDisabled()
        .focusSection()
        // Acts only when the season in view changes to a known one, so
        // scrolling never clears the reported season.
        .onScrollGeometryChange(for: String?.self) { geometry in
            seasonInView(geometry.visibleRect)
        } action: { _, seasonId in
            guard let seasonId, !isActionRowFocused, !isEnteringFromHero, !selectorFocused else { return }
            scrollSeasonId = seasonId
        }
    }

    /// Load Season for a season not fetched yet, or the message and Try
    /// Again for one that failed. It is one button either way, so focus stays
    /// on it when a load fails, and it fills one card's slot.
    private func loadSlot(_ season: Season) -> some View {
        let hasFailed = season.seasonNumber == failedSeason
        return VStack(alignment: .leading, spacing: 20) {
            if hasFailed { TVEpisodesFailedMessage() }
            Button {
                pendingSeasonJump = season.seasonNumber
                onSelectSeason(season)
            } label: {
                hasFailed ? Text("Try Again") : Text("Load Season \(String(season.seasonNumber))")
            }
            .focused($focusedEpisodeId, equals: Self.loadFocusID(season))
        }
        .frame(width: 400, height: 225, alignment: hasFailed ? .topLeading : .center)
        .id(Self.loadFocusID(season))
    }

    private func episode(_ id: String) -> EpisodeListItem? {
        for season in seasons {
            if let match = pages[season.seasonNumber]?.first(where: { $0.contentId == id }) { return match }
        }
        return nil
    }

    // MARK: Entry from the hero

    private func prepareEntry(_ proxy: ScrollViewProxy) {
        guard isEnteringFromHero, let playTarget, let season = targetSeason else { return }
        scrollSeasonId = nil
        browseSeasonId = season.contentId
        pendingSeasonJump = season.seasonNumber
        pendingEpisodeJump = playTarget.contentId
        if selectedSeason?.contentId != season.contentId {
            onSelectSeason(season)
        }
        jumpWhenReady(proxy)
    }

    private func episodesChanged(_ proxy: ScrollViewProxy) {
        leaveLoadButton(focusedEpisodeId)
        if isEnteringFromHero, playTarget != nil {
            prepareEntry(proxy)
            return
        }
        if !isSeeded, pendingSeasonJump == nil, let selectedSeason, let page = pages[selectedSeason.seasonNumber] {
            isSeeded = true
            if let target = currentEpisodeId ?? page.first?.contentId {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    proxy.scrollTo(target, anchor: .leading)
                }
            }
        }
        jumpWhenReady(proxy)
    }

    /// Scrolls to a pending season (and episode) once its page is loaded, or
    /// to its message when it failed.
    private func jumpWhenReady(_ proxy: ScrollViewProxy) {
        guard let seasonNumber = pendingSeasonJump else { return }
        guard let page = pages[seasonNumber] else {
            if seasonNumber == failedSeason, let season = seasons.first(where: { $0.seasonNumber == seasonNumber }) {
                withAnimation(reduceMotion ? nil : .default) {
                    proxy.scrollTo(Self.loadFocusID(season), anchor: .leading)
                }
            }
            return
        }
        let targetId: String
        if let episodeId = pendingEpisodeJump {
            guard page.contains(where: { $0.contentId == episodeId }) else { return }
            targetId = episodeId
        } else {
            guard let first = page.first else { return }
            targetId = first.contentId
        }
        withAnimation(reduceMotion ? nil : .default) {
            proxy.scrollTo(targetId, anchor: .leading)
        }
        isSeeded = true
        pendingSeasonJump = nil
        pendingEpisodeJump = nil
    }

    // MARK: Selecting a season

    private func selectPill(_ season: Season, proxy: ScrollViewProxy) {
        isEnteringFromHero = false
        hidesUnfetchedSeasons = false
        browseSeasonId = season.contentId
        pendingEpisodeJump = nil
        pendingSeasonJump = season.seasonNumber
        if selectedSeason?.contentId != season.contentId {
            onSelectSeason(season)
        }
        jumpWhenReady(proxy)
    }

    // MARK: Episode focus and scroll season

    /// What the row's focus state holds while a season's Load Season or Try
    /// Again has focus, so the shown season follows it like an episode.
    private static func loadFocusID(_ season: Season) -> String {
        "load-season:\(season.contentId)"
    }

    /// The season's first episode takes its Load button's place once it has
    /// loaded, and its focus with it. An empty season has none, so the season
    /// selector takes it.
    private func leaveLoadButton(_ focusId: String?) {
        guard let focusId, let season = seasons.first(where: { Self.loadFocusID($0) == focusId }),
              let page = pages[season.seasonNumber] else { return }
        if let first = page.first {
            focusedEpisodeId = first.contentId
        } else {
            selectorFocused = true
        }
    }

    private func episodeFocusChanged(from oldId: String?, to newId: String?) {
        guard let newId else {
            leaveLoadButton(oldId)
            return
        }
        if let unloaded = seasons.first(where: { Self.loadFocusID($0) == newId }) {
            // A season that hasn't loaded: show it without selecting it,
            // which is what pressing the button does. Focus has arrived in
            // the row, so entry from the hero is over, as for an episode.
            onRetryFocused()
            // The row stays put under the button, so its first episode
            // arrives where focus is.
            isSeeded = true
            isEnteringFromHero = false
            pendingSeasonJump = nil
            pendingEpisodeJump = nil
            lastFocusedEpisodeId = newId
            scrollSeasonId = nil
            browseSeasonId = unloaded.contentId
            return
        }
        if oldId == nil, isEnteringFromHero, let playTarget,
           pages[playTarget.seasonNumber]?.contains(where: { $0.contentId == playTarget.contentId }) == true,
           newId != playTarget.contentId {
            focusedEpisodeId = playTarget.contentId
            return
        }
        guard let season = seasons.first(where: { season in
            pages[season.seasonNumber]?.contains(where: { $0.contentId == newId }) == true
        }) else { return }
        isEnteringFromHero = false
        pendingSeasonJump = nil
        pendingEpisodeJump = nil
        lastFocusedEpisodeId = newId
        scrollSeasonId = nil
        browseSeasonId = season.contentId
        if selectedSeason?.contentId != season.contentId {
            onSelectSeason(season)
        }
    }

    /// Works out which season is in view from the fixed slot geometry, so
    /// the pill highlight can follow the scroll without moving focus.
    private func seasonInView(_ visible: CGRect) -> String? {
        var slot = 0
        var firstSlots: [(season: Season, start: CGFloat)] = []
        var focusedCentre: (season: Season, centre: CGFloat)?
        for season in seasons {
            let page = pages[season.seasonNumber]
            let count: Int
            if let page {
                guard !page.isEmpty else { continue }
                count = page.count
                if let anchorId = focusedEpisodeId ?? lastFocusedEpisodeId,
                   let index = page.firstIndex(where: { $0.contentId == anchorId }) {
                    focusedCentre = (season, CGFloat(slot + index) * Self.slotWidth + Self.cardCentre)
                }
            } else {
                guard hasLoadSlot(season) else { continue }
                count = 1
                if (focusedEpisodeId ?? lastFocusedEpisodeId) == Self.loadFocusID(season) {
                    focusedCentre = (season, CGFloat(slot) * Self.slotWidth + Self.cardCentre)
                }
            }
            firstSlots.append((season, CGFloat(slot) * Self.slotWidth))
            slot += count
        }

        // The focused episode decides while the row is on it or still
        // scrolling to it: a card up to two slots past either edge is one
        // the row is on its way to, even with a second move queued behind
        // the first. Without that reach, the row's leading edge spoke
        // while it caught up, and just after a season change that edge is
        // in the season before, so the header and poster flicked back a
        // season on every move. Further off than that, the row has been
        // flung past the focused card and its leading edge decides.
        let reach = 2 * Self.slotWidth
        if let focusedCentre, focusedCentre.centre >= visible.minX - reach,
           focusedCentre.centre <= visible.maxX + reach {
            return focusedCentre.season.contentId
        }
        let leadingCentre = max(0, visible.minX) + Self.cardCentre
        return firstSlots.last(where: { $0.start <= leadingCentre })?.season.contentId
    }
}

/// The shown season's own title (when it has one), episode count, year and
/// synopsis. The selector above already names the season.
struct TVSeasonSummary: View {
    let season: Season
    let showsSynopsis: Bool
    let seriesOverview: String?
    let maxWidth: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var facts: String {
        var parts: [String] = []
        let title = season.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !title.isEmpty, title != TVSeriesEpisodeShelf.pillTitle(season) {
            parts.append(title)
        }
        if season.episodeCount > 0 {
            parts.append(String(localized: "\(season.episodeCount) Episodes"))
        }
        if let year = season.airDate?.prefix(4), year.count == 4, year.allSatisfy(\.isNumber) {
            parts.append(String(year))
        }
        return parts.joined(separator: "  \u{00B7}  ")
    }

    /// The season's own synopsis, else the series'. Many servers have none
    /// for a season, Specials above all.
    static func synopsis(_ season: Season, isHeldBack: Bool, seriesOverview: String?) -> String {
        let own = isHeldBack ? "" : season.overview?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard own.isEmpty else { return own }
        return seriesOverview?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: facts)
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(Color.vividTextTertiary)
                .lineLimit(1)
            // The same size and text level (`vividTextBody`) as the series
            // synopsis in the hero, so the two read as one voice.
            Text(verbatim: Self.synopsis(season, isHeldBack: !showsSynopsis, seriesOverview: seriesOverview))
                .font(.system(size: 28))
                .foregroundStyle(Color.vividTextBody)
                .lineLimit(4)
                .frame(maxWidth: maxWidth, alignment: .leading)
        }
        .contentTransition(.opacity)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: season.contentId)
        .accessibilityElement(children: .combine)
    }
}

/// The shown season's poster, the same size as the hero's. It turns over
/// to the next season's poster when the season changes and the picture is
/// a different one, and can't be focused or opened.
private struct TVSeasonPosterCard: View {
    let season: Season?
    let seriesPosterUrl: String?

    static let size = TVDetailHeroLayout.posterSize

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown: Season?
    @State private var angle: Double = 0
    @State private var turn: Task<Void, Never>?

    private var seasonPosterUrl: String? { Self.posterUrl(of: shown) }

    private static func posterUrl(of season: Season?) -> String? {
        let url = season?.posterUrl?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return url.isEmpty ? nil : url
    }

    /// The picture a season shows: its own poster, or the series' when it
    /// has none.
    private func artwork(for season: Season?) -> String {
        Self.posterUrl(of: season) ?? seriesPosterUrl ?? ""
    }

    var body: some View {
        let url = artwork(for: shown)
        CachedAsyncImage(
            url: url,
            targetSize: Self.size,
            thumbhash: seasonPosterUrl == nil ? nil : shown?.posterThumbhash,
            contentMode: .fill
        )
        .id(url)
        .frame(width: Self.size.width, height: Self.size.height)
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.4), radius: 18, y: 8)
        .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), perspective: 0.4)
        .opacity(url.isEmpty ? 0 : 1)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: season?.contentId, initial: true) { _, _ in
            show(season)
        }
        .onDisappear { turn?.cancel() }
    }

    private func show(_ season: Season?) {
        turn?.cancel()
        // A season with the same picture as the one showing, such as two
        // seasons that both fall back to the series poster, changes without
        // a turn: the poster would only spin round to itself.
        guard shown != nil, !reduceMotion, artwork(for: season) != artwork(for: shown) else {
            angle = 0
            shown = season
            return
        }
        turn = Task { @MainActor in
            withAnimation(.easeIn(duration: 0.16)) { angle = 90 }
            do {
                try await Task.sleep(for: .milliseconds(160))
            } catch {
                return
            }
            var swap = Transaction()
            swap.disablesAnimations = true
            withTransaction(swap) {
                shown = season
                angle = -90
            }
            // A frame apart, so the turn back starts from the far side.
            do {
                try await Task.sleep(for: .milliseconds(20))
            } catch {
                return
            }
            withAnimation(.easeOut(duration: 0.22)) { angle = 0 }
        }
    }
}

/// The season selector's text: the season's name with a pair of arrows
/// after it. Focused, it takes a bar under the name and the arrows
/// brighten, each dimmed when there's no season that way. The name is
/// never narrower than `reservedTitle`, so the arrows stay put between
/// seasons with the same number of digits.
private struct TVSeasonSelectorLabel: View {
    let title: String
    let reservedTitle: String
    let isFocused: Bool
    let hasPrevious: Bool
    let hasNext: Bool

    static let height: CGFloat = 68

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            ZStack(alignment: .leading) {
                Text(verbatim: reservedTitle)
                Text(verbatim: title)
            }
            .font(.system(size: 46, weight: .bold).monospacedDigit())
            .lineLimit(1)
            .fixedSize()
            .padding(.bottom, 8)
            .hidden()
            .overlay(alignment: .leading) {
                Text(verbatim: title)
                    .font(.system(size: 46, weight: .bold).monospacedDigit())
                    .lineLimit(1)
                    .fixedSize()
                    .contentTransition(.numericText())
                    .foregroundStyle(Color.white)
                    .padding(.bottom, 8)
                    .overlay(alignment: .bottom) {
                        Capsule()
                            .fill(Color.white)
                            .frame(height: 4)
                            .opacity(isFocused ? 1 : 0)
                    }
            }
            if hasPrevious || hasNext {
                HStack(spacing: 10) {
                    Image(systemName: "chevron.left")
                        .opacity(hasPrevious ? 1 : 0.3)
                    Image(systemName: "chevron.right")
                        .opacity(hasNext ? 1 : 0.3)
                }
                .font(.system(size: 26, weight: .bold))
                .foregroundStyle(isFocused ? Color.white : Color.vividTextTertiary)
                // Level with the name, not with the room under it for
                // the focus bar.
                .padding(.bottom, 8)
            }
        }
        .frame(height: Self.height, alignment: .leading)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: title)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isFocused)
    }
}

private struct TVSeasonSelectorStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1, anchor: .leading)
            .focusEffectDisabled()
    }
}

/// What VoiceOver says for an episode on the shelf or in the list.
enum TVEpisodeSpeech {
    static func label(_ episode: EpisodeListItem, isCurrent: Bool, isWatched: Bool) -> String {
        var parts: [String] = []
        if episode.isUpcoming {
            parts.append(UpcomingEpisodes.spoken(episode))
        } else if let aired = DetailDateFormatting.abbreviatedDate(episode.airDate) {
            parts.append(aired)
        }
        if !episode.isUpcoming, let runtime = episode.runtime, runtime > 0 {
            parts.append(TVHeroMetadata.shortRuntime(runtime))
        }
        return episodeRailAccessibilityLabel(
            seasonNumber: episode.seasonNumber,
            episodeNumber: episode.episodeNumber,
            title: episode.title,
            metadata: parts.isEmpty ? nil : parts.joined(separator: "  \u{00B7}  "),
            isCurrent: isCurrent,
            isPlayed: isWatched
        )
    }
}

/// One episode on the series shelf: a fixed 400 by 225 still with its
/// status row, and the episode's number, title, overview and air date below.
/// The caption is about 156 points tall in Latin text, which the shelf's
/// header height allows for.
private struct TVSeriesShelfCard: View {
    let episode: EpisodeListItem
    /// Spoken by VoiceOver; the shelf draws no current-episode outline.
    let isCurrent: Bool
    let isFavorite: Bool
    var focus: FocusState<String?>.Binding
    let onPlay: () -> Void
    let onSetWatched: (Bool) async -> Bool
    let onSetFavorite: (Bool) async -> Bool

    private static let stillSize = CGSize(width: 400, height: 225)
    /// Three 22-point lines of overview (about 79 points), kept whether
    /// the episode has three lines, fewer or none, with room for taller
    /// scripts.
    private static let overviewHeight: CGFloat = 88

    @State private var watchedOverride: Bool?
    @State private var favoriteOverride: Bool?

    private var isFocused: Bool { focus.wrappedValue == episode.contentId }
    private var isWatched: Bool { watchedOverride ?? episode.userData?.played ?? false }
    private var isFavoriteShown: Bool { favoriteOverride ?? isFavorite }

    private var resumeProgress: (fraction: Double, duration: Double)? {
        guard watchedOverride == nil,
              let duration = episode.userData?.durationSeconds, duration > 0,
              let position = episode.userData?.positionSeconds, position > 0, position < duration else { return nil }
        return (position / duration, duration)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // An upcoming episode takes focus, so the row can be read to its
            // end, but Select does nothing.
            Button { if !episode.isUpcoming { onPlay() } } label: {
                still.overlay { TVTitleFocusRing() }
            }
            .buttonStyle(.card)
            .focused(focus, equals: episode.contentId)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: TVEpisodeSpeech.label(episode, isCurrent: isCurrent, isWatched: isWatched)))
            .modifier(TVEpisodeCardMenu(
                isEnabled: !episode.isUpcoming,
                episode: episode,
                isWatched: isWatched,
                isFavorite: isFavoriteShown,
                onPlay: onPlay,
                onToggleWatched: toggleWatched,
                onToggleFavorite: toggleFavorite
            ))

            caption
                .accessibilityHidden(true)
                .frame(width: Self.stillSize.width, alignment: .leading)
        }
        .onChange(of: episode.userData?.played) { _, played in
            if let played, played == watchedOverride { watchedOverride = nil }
        }
        .onChange(of: isFavorite) { _, favorite in
            if favorite == favoriteOverride { favoriteOverride = nil }
        }
    }

    private var still: some View {
        let hidesSpoilers = episode.hidesSpoilers && !episode.isUpcoming
        let progress = resumeProgress
        return CachedAsyncImage(
            url: episode.stillUrl ?? "",
            targetSize: hidesSpoilers ? EpisodeSpoilerPolicy.coveredStillDecodeSize : Self.stillSize,
            contentMode: .fill,
            softening: hidesSpoilers ? EpisodeSpoilerPolicy.coveredStillSoftening : nil
        )
        .frame(width: Self.stillSize.width, height: Self.stillSize.height)
        .spoilerCovered(hidesSpoilers, symbolSize: 40)
        .upcomingArtwork(episode, symbolSize: 48)
        .frame(width: Self.stillSize.width, height: Self.stillSize.height)
        .overlay(alignment: .bottom) {
            if episode.isUpcoming {
                UpcomingEpisodePill(episode: episode)
            } else {
                MediaRuntimeStatusOverlay(
                    isPlayed: isWatched,
                    duration: episode.userData?.durationSeconds,
                    progress: progress?.fraction,
                    runtimeMinutes: episode.runtime,
                    metrics: .standard
                )
            }
        }
        // After the status row, so the resume bar's ends follow the still's
        // corners.
        .clipShape(RoundedRectangle(cornerRadius: 18))
    }

    private var caption: some View {
        // Set like Home's Continue Watching captions, so an episode reads
        // the same wherever it appears: the number and name as the card
        // title, brightening with focus, over the overview and the quieter
        // date.
        VStack(alignment: .leading, spacing: 6) {
            titleText
                .font(.vividLandscapeCardTitle)
                .foregroundStyle(isFocused ? Color.vividTextPrimary : Color.vividTextStrong)
                .lineLimit(1)
            // An upcoming episode's date sits under its title, as many have
            // no overview yet.
            if episode.isUpcoming { dateLine(Color.vividTextStrong) }
            Text(verbatim: episode.overview ?? "")
                .font(.vividLandscapeCardMetadata)
                .foregroundStyle(Color.vividTextBody)
                .lineLimit(3)
                .frame(height: Self.overviewHeight, alignment: .top)
            if !episode.isUpcoming { dateLine(Color.vividTextTertiary) }
        }
    }

    private func dateLine(_ colour: Color) -> some View {
        Text(verbatim: UpcomingEpisodes.dateLine(episode))
            .font(.vividLandscapeCardMetadata)
            .foregroundStyle(colour)
            .lineLimit(1)
    }

    /// "3 · The Long Way Home", the number a little dimmer than the name.
    private var titleText: Text {
        // A missing or blank title falls back to the episode number.
        if let title = EpisodeCardCaption.ownTitle(episode.title) {
            return Text(verbatim: "\(episode.episodeNumber) \u{00B7} ").foregroundStyle(Color.vividSecondaryText)
                + Text(verbatim: title)
        }
        return Text("Episode \(String(episode.episodeNumber))")
    }

    private func toggleWatched() {
        let played = !isWatched
        watchedOverride = played
        Task {
            let succeeded = await onSetWatched(played)
            if !succeeded { watchedOverride = nil }
        }
    }

    private func toggleFavorite() {
        let favorite = !isFavoriteShown
        favoriteOverride = favorite
        Task {
            let succeeded = await onSetFavorite(favorite)
            if !succeeded { favoriteOverride = nil }
        }
    }
}
#endif
