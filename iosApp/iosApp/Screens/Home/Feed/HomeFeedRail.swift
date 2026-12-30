#if os(iOS)
import SwiftUI

/// One server row on iPhone and iPad Home: a title over a horizontal rail
/// of posters, or of landscape stills for Continue Watching and Next Up.
struct HomeFeedRow: View {
    let section: ResolvedSection
    var onRemoveFromContinueWatching: ((SectionItem) -> Void)?
    var onSetWatched: ((SectionItem, Bool) async -> Bool)?

    @State private var homeCards = TVHomeCardPreferences.shared
    @State private var scrolledItemID: String?
    @State private var startReadings: [StartReading] = []
    @State private var isMoving = false

    init(
        section: ResolvedSection,
        onRemoveFromContinueWatching: ((SectionItem) -> Void)? = nil,
        onSetWatched: ((SectionItem, Bool) async -> Bool)? = nil
    ) {
        self.section = section
        self.onRemoveFromContinueWatching = onRemoveFromContinueWatching
        self.onSetWatched = onSetWatched
    }

    private var itemIDs: [String] { section.items.map(\.contentId) }

    /// Whether the rail showed its first card in full, and which card that
    /// was. A new list can be measured before `onChange` reports it, so the
    /// reading before it is kept too.
    struct StartReading: Equatable {
        let firstID: String?
        let isAtStart: Bool
    }

    static func adding(_ reading: StartReading, to readings: [StartReading]) -> [StartReading] {
        guard reading != readings.first else { return readings }
        return [reading] + readings.filter { $0.firstID != reading.firstID }.prefix(1)
    }

    /// The card a rail holds on to when its titles change. SwiftUI keeps the
    /// held card in place, which would hide a new first card before it, so a
    /// rail resting at its start holds the new first card instead. The held
    /// card alone can't tell: mid-drag it can still be the first one, and on
    /// iPad it's the middle card after a scroll, even back at the start. It
    /// only decides for a rail not measured yet. A moving rail is left alone.
    static func scrollTarget(
        current: String?, readings: [StartReading], isMoving: Bool, oldIDs: [String], ids: [String]
    ) -> String? {
        guard !isMoving else { return current }
        guard let current, ids.contains(current) else { return ids.first }
        guard ids.first != oldIDs.first else { return current }
        let isAtStart = readings.first { $0.firstID == oldIDs.first }?.isAtStart ?? (current == oldIDs.first)
        return isAtStart ? ids.first : current
    }

    var body: some View {
        let request = HomeRowPageRequest.make(for: section)
        let cards = HomeFeedCards(sectionType: section.sectionType, items: section.items)
        VStack(alignment: .leading, spacing: HomeFeedMetrics.headerGap) {
            HomeSectionHeader(title: section.title, request: request)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: HorizontalMediaRailLayout.cardAlignment, spacing: HomeFeedMetrics.cardSpacing) {
                    ForEach(section.items, id: \.contentId) { item in
                        cards.card(
                            item,
                            presentation: homeCards.presentation,
                            onRemoveFromContinueWatching: onRemoveFromContinueWatching,
                            onSetWatched: onSetWatched
                        )
                    }
                }
                .scrollTargetLayout()
                .phoneMediaRailBounds()
            }
            .contentMargins(.horizontal, HomeFeedMetrics.gutter, for: .scrollContent)
            .scrollClipDisabled()
            .scrollTargetBehavior(HorizontalMediaRailLayout.targetBehavior)
            .scrollPosition(id: $scrolledItemID, anchor: HorizontalMediaRailLayout.scrollAnchor)
            // Which cards are in full view reads the same in either layout
            // direction, unlike the offset, and changes only card by card.
            .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.99) { visible in
                guard !visible.isEmpty, let first = itemIDs.first else { return }
                let readings = Self.adding(
                    StartReading(firstID: first, isAtStart: visible.contains(first)), to: startReadings
                )
                if readings != startReadings { startReadings = readings }
            }
            .onScrollPhaseChange { _, phase in
                isMoving = phase != .idle
            }
        }
        .onAppear {
            // A rail taken off screen mid-scroll may not report its stop.
            isMoving = false
            let ids = itemIDs
            if !(scrolledItemID.map { ids.contains($0) } ?? false) {
                scrolledItemID = ids.first
            }
        }
        .onChange(of: itemIDs) { oldIDs, ids in
            scrolledItemID = Self.scrollTarget(
                current: scrolledItemID, readings: startReadings, isMoving: isMoving, oldIDs: oldIDs, ids: ids
            )
        }
        .task(id: itemIDs) {
            guard cards.usesSeriesBackdrops else { return }
            await HomeSeriesBackdrops.shared.keepPrepared(section.items)
        }
    }
}

/// A rail and its full page use the same card actions, artwork and captions.
@MainActor
struct HomeFeedCards {
    let usesStills: Bool
    let usesSeriesBackdrops: Bool
    private let isResumeRow: Bool
    private let isNextRow: Bool

    init(sectionType: String, items: [SectionItem]) {
        usesStills = HomeFeedMeta.usesStills(sectionType: sectionType, items: items)
        usesSeriesBackdrops = usesStills && HomeSeriesBackdrops.applies(toSectionType: sectionType)
        isResumeRow = HomeFeedMeta.isResumeRow(sectionType)
        isNextRow = sectionType.lowercased().contains("next")
    }

    @ViewBuilder
    func card(
        _ item: SectionItem,
        presentation: CardPresentationPreference,
        width: CGFloat? = nil,
        onRemoveFromContinueWatching: ((SectionItem) -> Void)?,
        onSetWatched: ((SectionItem, Bool) async -> Bool)?
    ) -> some View {
        let scale = presentation.posterSize.scale
        let caption = presentation.caption.forEpisodes(EpisodeCardCaption.isEpisode(item))
        let nativeNextRow = MediaServerProvider.active.usesNativeUser && isNextRow
        let removal: (() -> Void)? = isResumeRow ? onRemoveFromContinueWatching.map { remove in { remove(item) } } : nil
        let watched: ((Bool) async -> Bool)? = onSetWatched.map { update in { played in await update(item, played) } }
        if usesStills {
            HomeStillCard(
                item: item,
                width: width ?? HomeFeedMetrics.stillWidth * scale,
                showsCaption: presentation.caption.showsTitle,
                showsMetadata: presentation.caption.showsMetadata,
                showsSecondLine: caption.showsMetadata,
                showsEpisodeDetails: nativeNextRow,
                opensResumeContext: isResumeRow || nativeNextRow,
                usesSeriesBackdrop: usesSeriesBackdrops,
                onRemoveFromContinueWatching: removal,
                onSetWatched: watched
            )
        } else {
            HomePosterCard(
                item: item,
                width: width ?? HomeFeedMetrics.posterWidth * scale,
                showsCaption: presentation.caption.showsTitle,
                showsMetadata: caption.showsMetadata,
                showsProgress: isResumeRow,
                opensResumeContext: isResumeRow || nativeNextRow,
                                onRemove: removal,
                onSetWatched: watched
            )
        }
    }
}

// MARK: - Still card

/// A landscape still with the series title and episode line below, used on
/// Continue Watching and Next Up.
struct HomeStillCard: View {
    let item: SectionItem
    var width: CGFloat
    var showsCaption: Bool
    var showsMetadata: Bool
    /// The year or episode line. Episodes keep it with Title Only.
    var showsSecondLine: Bool
    var showsEpisodeDetails: Bool
    var opensResumeContext: Bool
    var usesSeriesBackdrop: Bool
    var onRemoveFromContinueWatching: (() -> Void)?
    var onSetWatched: ((Bool) async -> Bool)?

    @State private var watched = CardWatchedState()
    @Environment(AppRouter.self) private var router

    init(
        item: SectionItem,
        width: CGFloat = HomeFeedMetrics.stillWidth,
        showsCaption: Bool = true,
        showsMetadata: Bool = true,
        showsSecondLine: Bool = true,
        showsEpisodeDetails: Bool = false,
        opensResumeContext: Bool = false,
        usesSeriesBackdrop: Bool = false,
        onRemoveFromContinueWatching: (() -> Void)? = nil,
        onSetWatched: ((Bool) async -> Bool)? = nil
    ) {
        self.item = item
        self.width = width
        self.showsCaption = showsCaption
        self.showsMetadata = showsMetadata
        self.showsSecondLine = showsSecondLine
        self.showsEpisodeDetails = showsEpisodeDetails
        self.opensResumeContext = opensResumeContext
        self.usesSeriesBackdrop = usesSeriesBackdrop
        self.onRemoveFromContinueWatching = onRemoveFromContinueWatching
        self.onSetWatched = onSetWatched
    }

    private var height: CGFloat { (width * 9 / 16).rounded() }
    private var isResumeCard: Bool { onRemoveFromContinueWatching != nil }
    private var isPlayed: Bool { watched.shown ?? (item.userState?.played == true) }
    private var progress: Double? { HomeFeedMeta.progress(of: item) }
    private var resumeCaption: String? { HomeFeedMeta.resumeCaption(for: item) }
    private var isDirectlyPlayable: Bool { VividMediaType.isDirectlyPlayable(item.type) }
    /// What the caption and VoiceOver read, without a hidden episode title.
    private var captioned: SectionItem { HomeEpisodeSpoilers.captioned(item, played: isPlayed) }

    private var showsRuntimeStatus: Bool {
        MediaRuntimeStatusOverlay.applies(toType: item.type, inContinueWatching: isResumeCard)
    }

    private var playActionName: LocalizedStringKey {
        (item.positionSeconds ?? 0) > 0 ? "Resume" : "Play"
    }

    private var secondLine: String? {
        // Every episode still has the status row, so its line reads
        // "S3 E7 · Episode title". An episode with neither a number nor a
        // title of its own falls back with the movies, which keep the year.
        if showsRuntimeStatus, EpisodeCardCaption.isEpisode(item),
           let line = EpisodeCardCaption.statusCardLine(for: captioned) {
            return line
        }
        return HomeFeedMeta.secondLine(for: captioned)
    }

    private var artwork: (url: String, thumbhash: String?) {
        if usesSeriesBackdrop {
            return HomeSeriesBackdrops.shared.art(for: item)
        }
        if let backdrop = item.backdropUrl, !backdrop.isEmpty {
            return (backdrop, item.backdropThumbhash)
        }
        return (item.posterUrl ?? "", item.posterThumbhash)
    }

    private var accessibilityText: String {
        let shown = captioned
        var parts = [HomeFeedMeta.title(for: shown)]
        if let episode = EpisodeCardCaption.accessibilityLabel(for: shown) {
            parts.append(episode)
        } else if let year = item.year {
            parts.append(String(year))
        }
        if !showsRuntimeStatus, let resumeCaption {
            parts.append(resumeCaption)
        }
        if isPlayed {
            parts.append(String(localized: "Watched"))
        }
        if showsRuntimeStatus {
            if let fraction = watched.shown == nil ? progress : nil,
               let resume = ResumePresentation(fraction: fraction, duration: item.durationSeconds) {
                // What the pill shows while the title is part watched,
                // a rewatch included.
                parts.append(String(localized: "Resume, \(resume.minutesRemaining) minutes remaining"))
            } else if let minutes = MediaRuntimeStatusOverlay.displayedRuntime(
                minutes: item.runtime, duration: item.durationSeconds
            ) {
                parts.append(String(localized: "\(minutes) minutes", comment: "Spoken runtime"))
            }
        }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        HomeCardButton(item: item, opensResumeContext: opensResumeContext) {
            VStack(alignment: .leading, spacing: 8) {
                artworkView
                if showsCaption || isResumeCard || showsEpisodeDetails {
                    caption
                }
            }
            .frame(width: width, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: accessibilityText))
        .accessibilityActions {
            if isDirectlyPlayable {
                Button(playActionName, action: play)
            }
        }
        .modifier(HomeCardMenu(
            item: item,
            watched: $watched,
            onSetWatched: onSetWatched,
            onRemove: onRemoveFromContinueWatching
        ))
    }

    private func play() {
        router.presentPlayerOrDownload(
            contentId: item.contentId,
            cardPosition: item.positionSeconds,
            cardSavedAt: DownloadStandIn.date(item.progressUpdatedAt),
            prefersLastUsedVersion: opensResumeContext,
            posterURL: item.posterUrl,
            backdropURL: item.backdropUrl,
            viewerStart: VividPlaybackHold.shared.viewerStamp()
        )
    }

    private var artworkView: some View {
        let art = artwork
        let covered = HomeEpisodeSpoilers.coversArtwork(art.url, of: item, played: isPlayed)
        let shape = RoundedRectangle(cornerRadius: HomeFeedMetrics.stillRadius, style: .continuous)
        return ZStack(alignment: .bottom) {
            AsyncImageView(
                url: art.url,
                thumbhash: art.thumbhash,
                targetSize: covered ? EpisodeSpoilerPolicy.coveredStillDecodeSize : CGSize(width: width, height: height),
                contentMode: .fill,
                softening: covered ? EpisodeSpoilerPolicy.coveredStillSoftening : nil
            )
            .frame(width: width, height: height)
            .clipped()
            .spoilerCovered(covered, showsSymbol: !isDirectlyPlayable)

            LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .center, endPoint: .bottom)
                .frame(height: height * 0.6)
                .frame(maxHeight: .infinity, alignment: .bottom)
                .allowsHitTesting(false)

            if showsRuntimeStatus {
                MediaRuntimeStatusOverlay(
                    isPlayed: isPlayed,
                    duration: item.durationSeconds,
                    // Marking it watched or unwatched here hides the bar
                    // until the row refreshes.
                    progress: watched.shown == nil ? progress : nil,
                    runtimeMinutes: item.runtime
                )
            } else if let progress {
                if isResumeCard {
                    ResumeProgressBar(value: progress, duration: item.durationSeconds)
                } else {
                    ResumeProgressBar(value: progress, duration: item.durationSeconds, height: 3, inset: 8)
                }
            }
        }
        .frame(width: width, height: height)
        .clipShape(shape)
        .overlay(shape.stroke(Color.white.opacity(0.08), lineWidth: 0.5))
        .overlay { playBadge }
        .overlay(alignment: .topTrailing) {
            if isPlayed, !showsRuntimeStatus {
                HomeWatchedTick()
                    .padding(6)
            }
        }
        .overlay {
            // The status row's pill has the bottom-right corner, so the
            // download mark takes the left one on those cards.
            DownloadedBadgeOverlay(
                contentId: item.contentId,
                padding: 6,
                alignment: showsRuntimeStatus ? .bottomLeading : .bottomTrailing
            )
            .padding(.bottom, 10)
        }
    }

    @ViewBuilder
    private var playBadge: some View {
        let badge = Image(systemName: "play.fill")
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(Color.white.opacity(0.9))
            .frame(width: 36, height: 36)
            .background(Circle().fill(Color.black.opacity(0.32)))
            .overlay(Circle().stroke(Color.white.opacity(0.38), lineWidth: 0.75))
            .contentShape(Circle())
        if isDirectlyPlayable {
            Button(action: play) { badge }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(playActionName))
        } else {
            badge.allowsHitTesting(false)
        }
    }

    private var caption: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: HomeFeedMeta.title(for: captioned))
                .vividFont(size: 13, weight: .semibold)
                .foregroundStyle(Color.vividTextStrong)
                .vividLineLimit(1, reservesGrownSpace: true)
            if showsSecondLine || isResumeCard || showsEpisodeDetails {
                Text(verbatim: secondLine ?? "")
                    .vividFont(size: 11, weight: .regular)
                    .foregroundStyle(Color.vividSecondaryText)
                    .monospacedDigit()
                    .lineLimit(1, reservesSpace: true)
                    .truncationMode(.tail)
            }
            // A card with the status row shows its time left in the pill.
            let timeLeft = showsRuntimeStatus ? nil : resumeCaption
            if showsMetadata, !isResumeCard,
               (opensResumeContext && HorizontalMediaRailLayout.isPhone) || timeLeft != nil {
                // Without a caption the line is kept, invisible, so the
                // cards of a row line up.
                Text(verbatim: timeLeft ?? "0m left")
                    .vividFont(size: 11, weight: .regular)
                    .foregroundStyle(Color.vividTextTertiary)
                    .lineLimit(1)
                    .opacity(timeLeft == nil ? 0 : 1)
                    .accessibilityHidden(timeLeft == nil)
            }
        }
        .frame(width: width, alignment: .leading)
    }
}

// MARK: - Poster card

private struct HomePosterCard: View {
    let item: SectionItem
    let width: CGFloat
    let showsCaption: Bool
    let showsMetadata: Bool
    let showsProgress: Bool
    let opensResumeContext: Bool
    let onRemove: (() -> Void)?
    let onSetWatched: ((Bool) async -> Bool)?

    @State private var watched = CardWatchedState()

    private var height: CGFloat { (width * HomeFeedMetrics.posterAspect).rounded() }
    private var isPlayed: Bool { watched.shown ?? (item.userState?.played == true) }

    private var accessibilityText: String {
        let shown = HomeEpisodeSpoilers.captioned(item, played: isPlayed)
        var parts = [HomeFeedMeta.title(for: shown)]
        if let episode = EpisodeCardCaption.accessibilityLabel(for: shown) {
            parts.append(episode)
        } else if let year = item.year {
            parts.append(String(year))
        }
        if isPlayed {
            parts.append(String(localized: "Watched"))
        }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        HomeCardButton(item: item, opensResumeContext: opensResumeContext) {
            VStack(alignment: .leading, spacing: 7) {
                artwork
                if showsCaption {
                    caption
                }
            }
            .frame(width: width, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: accessibilityText))
        .modifier(HomeCardMenu(
            item: item,
            watched: $watched,
            onSetWatched: onSetWatched,
            onRemove: onRemove
        ))
    }

    private var artwork: some View {
        let shape = RoundedRectangle(cornerRadius: HomeFeedMetrics.posterRadius, style: .continuous)
        // Emby gives an episode's still as its poster.
        let covered = HomeEpisodeSpoilers.coversArtwork(item.posterUrl ?? "", of: item, played: isPlayed)
        return AsyncImageView(
            url: item.posterUrl ?? "",
            thumbhash: item.posterThumbhash,
            targetSize: covered ? EpisodeSpoilerPolicy.coveredStillDecodeSize : CGSize(width: width, height: height),
            contentMode: .fill,
            softening: covered ? EpisodeSpoilerPolicy.coveredStillSoftening : nil
        )
        .frame(width: width, height: height)
        .clipped()
        .spoilerCovered(covered)
        .clipShape(shape)
        .overlay(shape.stroke(Color.white.opacity(0.08), lineWidth: 0.5))
        .overlay(alignment: .topTrailing) {
            if isPlayed {
                WatchedCheckPill()
                    .padding(6)
            }
        }
        .overlay(alignment: .bottom) {
            if showsProgress, let progress = HomeFeedMeta.progress(of: item) {
                ResumeProgressBar(value: progress, duration: item.durationSeconds, height: 3, inset: 6)
            }
        }
        .overlay {
            DownloadedBadgeOverlay(contentId: item.contentId, padding: 6)
        }
    }

    private var caption: some View {
        VStack(alignment: .leading, spacing: 1) {
            let shown = HomeEpisodeSpoilers.captioned(item, played: isPlayed)
            Text(verbatim: HomeFeedMeta.title(for: shown))
                .homePosterTitleStyle()
            if showsMetadata, let line = HomeFeedMeta.secondLine(for: shown) {
                Text(verbatim: line)
                    .homePosterSecondLineStyle()
            }
        }
        .frame(width: width, alignment: .leading)
    }
}

// MARK: - Shared card parts

/// The green tick on a watched still.
private struct HomeWatchedTick: View {
    var body: some View {
        Image(systemName: "checkmark")
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 18, height: 18)
            .background(Circle().fill(Color(red: 0.16, green: 0.62, blue: 0.34)))
    }
}

/// Opens item detail from a Home card, zooming from the card's artwork.
private struct HomeCardButton<Label: View>: View {
    let item: SectionItem
    let opensResumeContext: Bool
    @ViewBuilder let label: () -> Label

    /// One per card, so the same title in two rows zooms from the right one.
    @State private var zoomSourceID = UUID().uuidString
    @Environment(AppRouter.self) private var router
    @Environment(\.zoomNamespace) private var zoomNamespace

    var body: some View {
        Button {
            router.pendingZoomSourceID = zoomSourceID
            if opensResumeContext {
                router.presentContinueWatchingDetail(for: item)
            } else {
                router.presentItemDetail(contentId: item.contentId)
            }
        } label: {
            label()
                .zoomTransitionSource(id: zoomSourceID, in: zoomNamespace)
        }
        .buttonStyle(.plain)
    }
}

/// The long-press menu on a Home card: watched, favourite and watchlist,
/// and removal from Continue Watching. Left off when it would be empty.
private struct HomeCardMenu: ViewModifier {
    let item: SectionItem
    @Binding var watched: CardWatchedState
    let onSetWatched: ((Bool) async -> Bool)?
    let onRemove: (() -> Void)?

    @State private var favoriteOverride: Bool?
    @State private var watchlistOverride: Bool?

    private var isPlayed: Bool { watched.shown ?? (item.userState?.played == true) }
    private var isFavorite: Bool { favoriteOverride ?? (item.userState?.isFavorite == true) }
    private var inWatchlist: Bool { watchlistOverride ?? (item.userState?.inWatchlist == true) }

    private var removesFromContinueWatching: Bool {
        onRemove != nil && item.canLeaveContinueWatching
    }

    private var hasActions: Bool {
        onSetWatched != nil || item.userState != nil || removesFromContinueWatching
    }

    @Environment(AppRouter.self) private var router

    @ViewBuilder
    func body(content: Content) -> some View {
        if hasActions {
            content
                .contextMenu {
                    menuItems
                    AddToLiveMenuRow(candidate: liveCandidate)
                }
                .onChange(of: item.userState) {
                    watched.refreshed()
                    favoriteOverride = nil
                    watchlistOverride = nil
                }
                .onChange(of: CardWatchedMarks.shared.latest) { _, mark in
                    guard let mark, mark.contentId == item.contentId else { return }
                    watched.marked(mark, over: item.userState?.played)
                }
                .onChange(of: CardWatchedMarks.shared.leftWatchlist) { _, left in
                    if let left, left.contentId == item.contentId { watchlistOverride = left.isBack }
                }
        } else {
            content.addToLiveMenu(liveCandidate) { router.presentItemDetail(contentId: item.contentId) }
        }
    }

    /// The series the card stands for, made only when its menu needs it.
    /// Nil for a film or an episode.
    private func liveCandidate() -> LiveCandidate? {
        guard VividMediaType.isSeries(item.type), !item.contentId.isEmpty else { return nil }
        return LiveCandidate(seriesID: item.contentId, title: item.title, posterURL: item.posterUrl,
                             posterThumbhash: item.posterThumbhash)
    }

    @ViewBuilder
    private var menuItems: some View {
        if let onSetWatched {
            Button {
                let played = !isPlayed
                Task { @MainActor in
                    watched.press(played)
                    let isSaved = await onSetWatched(played)
                    let now = CardWatchedMarks.shared.played(item.contentId, since: .distantPast) ?? played
                    watched.finish(confirmed: isSaved ? now : nil)
                }
            } label: {
                if isPlayed {
                    Label("Mark as Unwatched", systemImage: "circle")
                } else {
                    Label("Mark as Watched", systemImage: "checkmark.circle")
                }
            }
            .onAppear {
                if !isPlayed, VividMediaType.isDirectlyPlayable(item.type) { WatchedUndoReads.shared.prepare(item.contentId) }
            }
        }
        if item.userState != nil {
            PersonalListMenuItems(
                isFavorite: isFavorite,
                inWatchlist: inWatchlist,
                onToggleFavorite: toggleFavorite,
                onToggleWatchlist: toggleWatchlist
            )
        }
        if let onRemove, removesFromContinueWatching {
            Button(role: .destructive, action: onRemove) {
                if item.dismissesShow {
                    Label("Remove Show from Continue Watching", systemImage: "xmark.circle")
                } else {
                    Label("Remove from Continue Watching", systemImage: "xmark.circle")
                }
            }
        }
    }

    private func toggleFavorite() {
        let previous = isFavorite
        let favorite = !previous
        let watchlist = inWatchlist
        favoriteOverride = favorite
        Task { @MainActor in
            let saved = await PersonalListSync.setFavorite(
                contentId: item.contentId, isFavorite: favorite, inWatchlist: watchlist
            )
            if !saved { favoriteOverride = previous }
        }
    }

    private func toggleWatchlist() {
        let previous = inWatchlist
        let watchlist = !previous
        let favorite = isFavorite
        watchlistOverride = watchlist
        Task { @MainActor in
            let saved = await PersonalListSync.setWatchlist(
                contentId: item.contentId, isFavorite: favorite, inWatchlist: watchlist
            )
            if !saved { watchlistOverride = previous }
        }
    }
}
#endif
