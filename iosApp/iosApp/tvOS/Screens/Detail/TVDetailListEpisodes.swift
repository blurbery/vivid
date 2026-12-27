#if os(tvOS)
import SwiftUI

/// Episodes in the list page: the season button, that season's episodes in a
/// list, and a panel about whichever has focus. It shows the same pages, with
/// the same spoilers covered, as `TVSeriesEpisodeShelf`.
///
/// It opens on the Play target. After that the season follows the button, or
/// Down past the last episode, and the list keeps its place while the page is
/// open unless the Play target changes.
struct TVDetailListEpisodes: View {
    let seasons: [Season]
    /// Loaded episode pages by season number, spoilers already covered.
    let pages: [Int: [EpisodeListItem]]
    /// The season whose episodes couldn't be read.
    let failedSeasonNumber: Int?
    let selectedSeason: Season?
    let seriesPosterUrl: String?
    let seriesOverview: String?
    /// The seasons whose own synopsis is held back as a spoiler.
    let futureSeasonIDs: Set<String>
    let currentEpisodeId: String?
    let playTarget: EpisodeListItem?
    let favoriteStates: [String: Bool]
    let focus: TVDetailListFocus
    let onSelectSeason: (Season) -> Void
    /// Set when the season list couldn't be read, to ask for it again.
    let onRetrySeasons: (() -> Void)?
    /// Plays an episode, from the beginning when true.
    let onPlayEpisode: (String, Bool) -> Void
    let onSetWatched: (String, Bool) async -> Bool
    let onSetFavorite: (String, Bool) async -> Bool

    private enum Spot: Hashable {
        case season
        case row(String)
        case retry
        case watched
        case more
        case seasonWatched
    }

    private typealias Layout = TVDetailListLayout

    @FocusState private var spot: Spot?
    /// Where focus was last, kept while it is on the tabs or in a menu.
    @State private var lastSpot: Spot?
    /// The panel is about the season while its button, or the panel's own
    /// button for it, has focus.
    @State private var isAboutSeason = false
    @State private var seasonId: String?
    @State private var rowId: String?
    /// The Play target the list last opened on.
    @State private var openedOn: String?
    /// Down past the last episode: the season moving to, and once its
    /// episodes are in, the one focus is on its way to.
    @State private var arrivingSeason: Int?
    @State private var arrivingRow: String?
    @State private var watchedOverrides: [String: Bool] = [:]
    @State private var favoriteOverrides: [String: Bool] = [:]
    @State private var pressed: Spot?
    @State private var showsWatchedFailure = false
    @Environment(\.seasonWatchedAction) private var setSeasonWatched
    @Environment(EpisodeReveals.self) private var reveals: EpisodeReveals?

    // MARK: What is showing

    private var shownSeason: Season? {
        seasons.first { $0.contentId == seasonId } ?? selectedSeason ?? seasons.first
    }

    private var rows: [EpisodeListItem] {
        shownSeason.flatMap { pages[$0.seasonNumber] } ?? []
    }

    private var hasFailed: Bool {
        guard let shownSeason else { return onRetrySeasons != nil }
        return pages[shownSeason.seasonNumber] == nil && failedSeasonNumber == shownSeason.seasonNumber
    }

    /// Specials first, then the numbered seasons, as in the shelf's list.
    private var orderedSeasons: [Season] {
        seasons.filter { $0.seasonNumber == 0 } + seasons.filter { $0.seasonNumber != 0 }
    }

    private static func currentRow(in rows: [EpisodeListItem], rowId: String?, target: String?) -> EpisodeListItem? {
        rows.first { $0.contentId == rowId } ?? rows.first { $0.contentId == target } ?? rows.first
    }

    var body: some View {
        let rows = rows
        let current = Self.currentRow(in: rows, rowId: rowId, target: playTarget?.contentId)
        ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                header
                if !rows.isEmpty {
                    list(rows, current: current)
                } else if hasFailed {
                    retry
                } else if shownSeason == nil || pages[shownSeason?.seasonNumber ?? -1] == nil {
                    ProgressView()
                        .frame(width: Layout.listWidth, height: 300)
                        .padding(.leading, TVDetailHeroLayout.horizontalInset)
                        .padding(.top, Layout.headHeight)
                }
            }
            .frame(maxHeight: .infinity, alignment: .topLeading)
            // One section as tall as the page, so Left from the panel reaches
            // the season button, which sits higher than the panel's own.
            .focusSection()
            if isAboutSeason || current == nil {
                if let shownSeason { seasonPanel(shownSeason) }
            } else if let current {
                episodePanel(current)
            }
        }
        // Back from the panel's buttons goes to what the panel is about
        // before the tabs.
        .onExitCommand(perform: isInPanel ? {
            spot = isAboutSeason || current == nil ? .season : .row(current?.contentId ?? "")
        } : nil)
        .onPlayPauseCommand {
            guard case .row(let id)? = spot, let episode = rows.first(where: { $0.contentId == id }), !episode.isUpcoming else { return }
            onPlayEpisode(id, false)
        }
        .onChange(of: spot) { _, spot in spotChanged(spot) }
        .onChange(of: focus.area) { _, area in
            if area == .tabs { isAboutSeason = false }
            // The Play target moved on while focus was in the list.
            if area == .hero, let playTarget, playTarget.contentId != openedOn { openOnPlayTarget() }
        }
        .onChange(of: focus.entries) { _, _ in
            guard focus.area == .tabs else { return }
            spot = current.map { .row($0.contentId) } ?? (hasFailed ? .retry : .season)
        }
        .onChange(of: playTarget?.contentId, initial: true) { _, _ in
            // Also after playback, when there is a new episode to be at.
            if !isInside { openOnPlayTarget() }
        }
        .onChange(of: seasons.map(\.contentId)) { _, _ in
            if !isInside { openOnPlayTarget() }
            leaveRetry()
        }
        .onChange(of: rows.map(\.contentId)) { _, _ in rowsChanged() }
        // The page has caught up with a change made here.
        .onChange(of: rows) { _, rows in
            for row in rows where watchedOverrides[row.contentId] == row.userData?.played { watchedOverrides[row.contentId] = nil }
        }
        .onChange(of: favoriteStates) { _, states in
            favoriteOverrides = favoriteOverrides.filter { states[$0.key] != $0.value }
        }
        .alert("Couldn’t update season", isPresented: $showsWatchedFailure) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Please try again.")
        }
    }

    // MARK: Focus

    private var isInside: Bool { focus.area == .content }
    private var isInPanel: Bool {
        isInside && (lastSpot == .watched || lastSpot == .more || lastSpot == .seasonWatched)
    }

    /// Which controls the focus engine may use. Rows, the season button and
    /// the panel overlap in every direction, so each move is left with one
    /// sensible place to go: down from the tabs is the current episode, and
    /// left from the panel is what the panel is about.
    private func canFocus(_ target: Spot, isCurrent: Bool = false) -> Bool {
        if TVDetailListFocus.opensEverything { return true }
        switch target {
        case .row:
            if isInPanel { return isCurrent && !isAboutSeason }
            // Down from the season button goes to the current episode too,
            // rather than whichever row is at the top of the list.
            if isInside, lastSpot == .season { return isCurrent }
            return isInside || (isCurrent && focus.area == .tabs)
        case .season:
            if isInPanel { return isAboutSeason }
            return isInside || (focus.area == .tabs && rows.isEmpty && !hasFailed)
        case .retry:
            return focus.area != .hero
        case .watched, .more, .seasonWatched:
            return isInside
        }
    }

    private func spotChanged(_ new: Spot?) {
        guard let new else { return }
        let arriving = arrivingRow
        arrivingRow = nil
        if let arriving, new != .row(arriving) {
            // The row that had focus has gone, and the engine picked
            // somewhere else before the new season's first row was there.
            // Once only, so focus is never held back from the viewer.
            spot = .row(arriving)
            return
        }
        if new != .season { arrivingSeason = nil }
        lastSpot = new
        focus.onFocus()
        switch new {
        case .season, .seasonWatched:
            isAboutSeason = true
        case .row(let id):
            isAboutSeason = false
            rowId = id
            if let shownSeason, selectedSeason?.contentId != shownSeason.contentId { onSelectSeason(shownSeason) }
        case .retry, .watched, .more:
            isAboutSeason = false
        }
    }

    private func openOnPlayTarget() {
        lastSpot = nil
        isAboutSeason = false
        arrivingSeason = nil
        guard let playTarget, let season = seasons.first(where: { $0.seasonNumber == playTarget.seasonNumber }) else { return }
        openedOn = playTarget.contentId
        seasonId = season.contentId
        rowId = playTarget.contentId
        if selectedSeason?.contentId != season.contentId { onSelectSeason(season) }
    }

    private func show(_ season: Season) {
        guard season.contentId != shownSeason?.contentId else { return }
        seasonId = season.contentId
        // The Play target in its own season, and the first episode in others.
        rowId = nil
        if selectedSeason?.contentId != season.contentId { onSelectSeason(season) }
    }

    private var nextSeason: Season? {
        let ordered = orderedSeasons
        guard let index = ordered.firstIndex(where: { $0.contentId == shownSeason?.contentId }) else { return nil }
        return ordered.dropFirst(index + 1).first
    }

    /// Down on the last episode.
    private func showNextSeason() {
        guard let next = nextSeason else { return }
        arrivingSeason = next.seasonNumber
        if let first = pages[next.seasonNumber]?.first {
            arrivingRow = first.contentId
            show(next)
            rowId = first.contentId
        } else {
            // Focus waits on the season button while the episodes load.
            show(next)
            spot = .season
        }
    }

    private func rowsChanged() {
        guard let first = rows.first else {
            if spot == nil, case .row? = lastSpot, focus.area == .content { spot = .season }
            return
        }
        if let arrivingRow {
            spot = .row(arrivingRow)
        } else if arrivingSeason == shownSeason?.seasonNumber, spot == .season {
            arrivingSeason = nil
            rowId = first.contentId
            spot = .row(first.contentId)
        } else {
            leaveRetry()
        }
    }

    /// The list takes Try Again's place once there is one, and its focus.
    private func leaveRetry() {
        guard lastSpot == .retry, focus.area == .content, !hasFailed else { return }
        if let current = Self.currentRow(in: rows, rowId: rowId, target: playTarget?.contentId) {
            spot = .row(current.contentId)
        } else if !seasons.isEmpty {
            spot = .season
        }
    }

    // MARK: Season button

    @ViewBuilder
    private var header: some View {
        if let season = shownSeason {
            HStack(spacing: 22) {
                HStack(spacing: 12) {
                    Text(verbatim: TVSeriesEpisodeShelf.pillTitle(season))
                        .font(.system(size: 30, weight: .semibold))
                        .contentTransition(.numericText())
                    Image(systemName: "chevron.down").font(.system(size: 20, weight: .bold))
                }
                .padding(.horizontal, 26)
                .frame(height: Layout.headHeight)
                .fixedSize()
                .modifier(TVDetailCentredGlass(isFocused: spot == .season, lift: 1.06) {
                    Menu {
                        ForEach(orderedSeasons, id: \.contentId) { entry in
                            Button { show(entry) } label: {
                                TVDetailMenuRow.label(
                                    TVDetailMenuRow.text(
                                        TVSeriesEpisodeShelf.pillTitle(entry),
                                        detail: entry.episodeCount > 0 ? String(localized: "\(entry.episodeCount) Episodes") : nil
                                    ),
                                    isSelected: entry.contentId == season.contentId
                                )
                            }
                        }
                    } label: {
                        TVDetailCircleHitArea()
                    }
                    .menuStyle(.button)
                    .buttonStyle(TVDetailInvisibleControlStyle())
                    .focusEffectDisabled()
                    .focused($spot, equals: .season)
                    .accessibilityLabel(Text(verbatim: TVSeriesEpisodeShelf.pillTitle(season)))
                    .disabled(!canFocus(.season))
                })
                Text(verbatim: Self.facts(season))
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(Color.vividTextTertiary)
                    .lineLimit(1)
            }
            .frame(width: Layout.listWidth, alignment: .leading)
            .focusSection()
            .padding(.leading, TVDetailHeroLayout.horizontalInset)
        }
    }

    /// "2025 · 10 episodes".
    private static func facts(_ season: Season) -> String {
        var parts: [String] = []
        if let year = season.airDate?.prefix(4), year.count == 4, year.allSatisfy(\.isNumber) { parts.append(String(year)) }
        if season.episodeCount > 0 { parts.append(String(localized: "\(season.episodeCount) episodes")) }
        return parts.joined(separator: " \u{00B7} ")
    }

    /// The season's own title, unless it only says which season it is, as the
    /// button already does.
    private static func ownTitle(_ season: Season) -> String? {
        let title = season.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !title.isEmpty, title != TVSeriesEpisodeShelf.pillTitle(season),
              title.caseInsensitiveCompare("Season \(season.seasonNumber)") != .orderedSame else { return nil }
        return title
    }

    private var retry: some View {
        VStack(alignment: .leading, spacing: 20) {
            TVEpisodesFailedMessage()
            Text("Try Again")
                .font(.system(size: 28, weight: .semibold))
                .padding(.horizontal, 30)
                .frame(height: Layout.headHeight)
                .fixedSize()
                .modifier(TVDetailCentredGlass(isFocused: spot == .retry, isPressed: pressed == .retry, lift: 1.05) {
                    glassControl(.retry, label: Text("Try Again")) {
                        if let shownSeason { onSelectSeason(shownSeason) } else { onRetrySeasons?() }
                    }
                })
        }
        .frame(width: Layout.listWidth, alignment: .leading)
        .focusSection()
        .padding(.leading, TVDetailHeroLayout.horizontalInset)
        .padding(.top, Layout.headHeight + 40)
    }

    // MARK: Episodes

    private func list(_ rows: [EpisodeListItem], current: EpisodeListItem?) -> some View {
        let index = rows.firstIndex { $0.contentId == current?.contentId } ?? 0
        let last = nextSeason == nil ? nil : rows.last?.contentId
        return TVDetailListRows(count: rows.count, currentIndex: index, topInset: Layout.headHeight + 24) {
            ForEach(rows, id: \.contentId) { episode in
                let isCurrent = episode.contentId == current?.contentId
                let isWatched = isWatched(episode)
                // An upcoming episode takes focus, so the list can be read to
                // its end, but Select does nothing.
                Button { if !episode.isUpcoming { onPlayEpisode(episode.contentId, false) } } label: {
                    TVDetailListEpisodeRow(episode: episode, isWatched: isWatched, progress: resume(episode)?.fraction)
                }
                .buttonStyle(TVDetailListItemStyle(isCurrent: isCurrent))
                .focused($spot, equals: .row(episode.contentId))
                // Down stops here (`TVDetailFocusFloor`), unless there is
                // another season to go on to.
                .onMoveCommand(perform: episode.contentId == last ? { if $0 == .down { showNextSeason() } } : nil)
                .disabled(!canFocus(.row(episode.contentId), isCurrent: isCurrent))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: TVEpisodeSpeech.label(
                    episode, isCurrent: episode.contentId == currentEpisodeId, isWatched: isWatched
                )))
                .modifier(TVEpisodeCardMenu(
                    isEnabled: !episode.isUpcoming,
                    episode: episode,
                    isWatched: isWatched,
                    isFavorite: isFavorite(episode),
                    onPlay: { onPlayEpisode(episode.contentId, false) },
                    onToggleWatched: { toggleWatched(episode) },
                    onToggleFavorite: { toggleFavorite(episode) }
                ))
            }
        }
        // A new season starts from its own place in the list.
        .id(rows.first?.seasonNumber)
    }

    private func isWatched(_ episode: EpisodeListItem) -> Bool {
        watchedOverrides[episode.contentId] ?? episode.userData?.played ?? false
    }

    private func isFavorite(_ episode: EpisodeListItem) -> Bool {
        favoriteOverrides[episode.contentId] ?? favoriteStates[episode.contentId] ?? false
    }

    private func resume(_ episode: EpisodeListItem) -> ResumePresentation? {
        guard watchedOverrides[episode.contentId] == nil else { return nil }
        return ResumePresentation(position: episode.userData?.positionSeconds, duration: episode.userData?.durationSeconds)
    }

    private func toggleWatched(_ episode: EpisodeListItem) {
        let id = episode.contentId, played = !isWatched(episode)
        watchedOverrides[id] = played
        Task {
            if await !onSetWatched(id, played) { watchedOverrides[id] = nil }
        }
    }

    private func toggleFavorite(_ episode: EpisodeListItem) {
        let id = episode.contentId, favorite = !isFavorite(episode)
        favoriteOverrides[id] = favorite
        Task {
            if await !onSetFavorite(id, favorite) { favoriteOverrides[id] = nil }
        }
    }

    // MARK: Panel

    private func episodePanel(_ episode: EpisodeListItem) -> some View {
        let isWatched = isWatched(episode), resume = resume(episode)
        return TVDetailListPanel {
            TVDetailListPicture {
                TVDetailListStill(episode: episode)
                    .id(episode.contentId)
                    .transition(.opacity)
            }
            .overlay(alignment: .bottom) {
                if let resume {
                    Rectangle()
                        .fill(.white.opacity(0.35))
                        .overlay(alignment: .leading) {
                            Rectangle().fill(.white).frame(width: Layout.panelWidth * resume.fraction)
                        }
                        .frame(height: 7)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .animation(.linear(duration: 0.2), value: episode.contentId)

            HStack(alignment: .top, spacing: 14) {
                TVDetailListHeading(facts: facts(episode, resume: resume), button: buttonName(isWatched: isWatched),
                                    title: TVDetailListEpisodeRow.title(episode))
                if !episode.isUpcoming {
                    TVDetailListRound(systemImage: isWatched ? "checkmark.circle.fill" : "checkmark.circle",
                                      isFocused: spot == .watched, isPressed: pressed == .watched) {
                        glassControl(.watched, label: watchedName(isWatched)) { toggleWatched(episode) }
                    }
                    .padding(.top, 5)
                    TVDetailListRound(systemImage: "ellipsis", isFocused: spot == .more) {
                        Menu { moreMenu(episode, canStartOver: resume != nil) } label: { TVDetailCircleHitArea() }
                            .menuStyle(.button)
                            .buttonStyle(TVDetailInvisibleControlStyle())
                            .focusEffectDisabled()
                            .focused($spot, equals: .more)
                            .disabled(!canFocus(.more))
                            .accessibilityLabel(Text("More options"))
                    }
                    .padding(.top, 5)
                }
            }
            .padding(.top, 18)
            summary(episode.overview, isCovered: episode.hidesOverview && !episode.isUpcoming,
                    isScrambled: episode.hidesOverview)
        }
    }

    private func facts(_ episode: EpisodeListItem, resume: ResumePresentation?) -> String {
        let code = String(localized: "S\(String(episode.seasonNumber)):E\(String(episode.episodeNumber))",
                          comment: "Season and episode number, for example S1:E3")
        var parts = [code, UpcomingEpisodes.dateLine(episode)]
        if let resume {
            parts.append(String(localized: "\(resume.minutesRemaining) min left"))
        } else if !episode.isUpcoming, let runtime = episode.runtime, runtime > 0 {
            parts.append(String(localized: "\(runtime) min"))
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")
    }

    private func watchedName(_ isWatched: Bool) -> Text {
        isWatched ? Text("Mark as Unwatched") : Text("Mark as Watched")
    }

    private func buttonName(isWatched: Bool) -> Text? {
        switch spot {
        case .watched: watchedName(isWatched)
        case .more: Text("More")
        default: nil
        }
    }

    /// The press and focus behind a glass button.
    private func glassControl(_ target: Spot, label: Text, action: @escaping () -> Void) -> some View {
        Button(action: action) { TVDetailCircleHitArea() }
            .buttonStyle(TVDetailInvisibleControlStyle { pressed = $0 ? target : nil })
            .focusEffectDisabled()
            .focused($spot, equals: target)
            .disabled(!canFocus(target))
            .accessibilityLabel(label)
    }

    @ViewBuilder
    private func moreMenu(_ episode: EpisodeListItem, canStartOver: Bool) -> some View {
        if canStartOver {
            TVDetailMoreMenuRows.startOver { onPlayEpisode(episode.contentId, true) }
        }
        TVQueueMenuRows(episode: episode)
        TVDetailMoreMenuRows.favorite(isFavorite: isFavorite(episode)) { toggleFavorite(episode) }
        EpisodeRevealButton(episode: episode, reveals: reveals)
    }

    @ViewBuilder
    private func summary(_ text: String?, isCovered: Bool = false, isScrambled: Bool = false) -> some View {
        if let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            Text(verbatim: text)
                .font(.system(size: 27))
                .foregroundStyle(Color.vividTextBody)
                .lineLimit(6)
                // Already scrambled; the blur says so at a glance.
                .blur(radius: isCovered ? 9 : 0)
                // An upcoming episode's isn't blurred, but is still no use read out.
                .accessibilityHidden(isScrambled)
                .padding(.top, 10)
        }
    }

    private func seasonPanel(_ season: Season) -> some View {
        let own = season.posterUrl?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let url = own.isEmpty ? seriesPosterUrl ?? "" : own
        let isPlayed = season.userData?.played == true
        return TVDetailListPanel {
            HStack(alignment: .bottom, spacing: 36) {
                if !url.isEmpty {
                    TVDetailListPicture(size: Layout.seasonPosterSize) {
                        CachedAsyncImage(url: url, targetSize: Layout.seasonPosterSize,
                                         thumbhash: own.isEmpty ? nil : season.posterThumbhash, contentMode: .fill)
                            .id(url)
                    }
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: TVSeriesEpisodeShelf.pillTitle(season))
                        .font(.system(size: 46, weight: .bold))
                        .foregroundStyle(Color.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    if spot == .seasonWatched {
                        (isPlayed ? Text("Mark Season Unwatched") : Text("Mark Season Watched"))
                            .font(.system(size: 26, weight: .semibold))
                            .foregroundStyle(Color.white)
                    } else {
                        Text(verbatim: Self.ownTitle(season) ?? Self.facts(season))
                            .font(.system(size: 26, weight: .medium))
                            .foregroundStyle(Color.vividSecondaryText)
                    }
                    if let setSeasonWatched {
                        TVDetailListRound(systemImage: isPlayed ? "checkmark.circle.fill" : "checkmark.circle",
                                          isFocused: spot == .seasonWatched, isPressed: pressed == .seasonWatched) {
                            glassControl(.seasonWatched, label: isPlayed ? Text("Mark Season Unwatched") : Text("Mark Season Watched")) {
                                Task {
                                    if await !setSeasonWatched(season.contentId, !isPlayed) { showsWatchedFailure = true }
                                }
                            }
                        }
                        .padding(.top, 20)
                    }
                }
                .lineLimit(2)
            }
            summary(TVSeasonSummary.synopsis(season, isHeldBack: futureSeasonIDs.contains(season.contentId), seriesOverview: seriesOverview))
                .padding(.top, 14)
        }
    }
}

/// One episode in the list: its number, title and length, and whether it's
/// watched or part-way through.
private struct TVDetailListEpisodeRow: View {
    let episode: EpisodeListItem
    let isWatched: Bool
    let progress: Double?

    /// A missing or blank title falls back to the episode number.
    static func title(_ episode: EpisodeListItem) -> Text {
        if let title = EpisodeCardCaption.ownTitle(episode.title) { return Text(verbatim: title) }
        return Text("Episode \(String(episode.episodeNumber))")
    }

    var body: some View {
        HStack(spacing: 18) {
            Text(verbatim: String(episode.episodeNumber))
                .monospacedDigit()
                .opacity(0.6)
                .frame(minWidth: 40, alignment: .leading)
            Self.title(episode)
                .opacity(episode.isUpcoming ? 0.6 : 1)
            Spacer(minLength: 0)
            Text(verbatim: length)
                .font(.system(size: 25, weight: .medium))
                .opacity(0.66)
                .fixedSize()
            status
                .frame(width: 30)
        }
        .font(.system(size: 29, weight: .semibold))
        .lineLimit(1)
        .padding(.horizontal, 28)
        .frame(height: TVDetailListLayout.rowHeight)
    }

    private var length: String {
        if episode.isUpcoming { return DetailDateFormatting.dayAndMonth(episode.airDate) ?? "" }
        guard let runtime = episode.runtime, runtime > 0 else { return "" }
        return String(localized: "\(runtime) min")
    }

    @ViewBuilder
    private var status: some View {
        if isWatched {
            Image(systemName: "checkmark.circle").font(.system(size: 25, weight: .medium))
        } else if let progress {
            Circle()
                .stroke(.white.opacity(0.3), lineWidth: 4)
                .overlay {
                    Circle()
                        .trim(from: 0, to: progress)
                        .stroke(.white, lineWidth: 4)
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 22, height: 22)
        } else {
            Color.clear.frame(height: 1)
        }
    }
}

/// The focused episode's still, covered while it's a spoiler and dimmed while
/// the episode is still to air, as on the shelf's cards.
private struct TVDetailListStill: View {
    let episode: EpisodeListItem

    var body: some View {
        let size = TVDetailListLayout.stillSize
        let hidesSpoilers = episode.blursStill
        CachedAsyncImage(
            url: episode.stillUrl ?? "",
            targetSize: hidesSpoilers ? EpisodeSpoilerPolicy.coveredStillDecodeSize : size,
            contentMode: .fill,
            softening: hidesSpoilers ? EpisodeSpoilerPolicy.coveredStillSoftening : nil
        )
        .frame(width: size.width, height: size.height)
        .spoilerCovered(hidesSpoilers, symbolSize: 48)
        .upcomingArtwork(episode, symbolSize: 56)
        .frame(width: size.width, height: size.height)
        .overlay(alignment: .bottom) {
            if episode.isUpcoming { UpcomingEpisodePill(episode: episode) }
        }
    }
}
#endif
