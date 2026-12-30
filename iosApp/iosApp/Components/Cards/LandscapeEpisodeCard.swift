import SwiftUI

#if os(tvOS)
/// One optimistic list change. A reused card or a newer tap supersedes the
/// request, even if the new value happens to be the same. A failed change
/// falls back to the last value the server accepted, else the card's own.
struct LandscapeListToggle {
    struct Change {
        let id = UUID()
        let contentId: String
        let value: Bool
        let order: Int
    }

    private var current: Change?
    private var accepted: Change?
    private var nextOrder = 0

    func value(for contentId: String, serverValue: Bool) -> Bool {
        if let current, current.contentId == contentId { return current.value }
        if let accepted, accepted.contentId == contentId { return accepted.value }
        return serverValue
    }

    /// The last value the server accepted, ignoring a change still on its
    /// way, so the other list's save never publishes a pending value.
    func confirmedValue(for contentId: String, serverValue: Bool) -> Bool {
        if let accepted, accepted.contentId == contentId { return accepted.value }
        return serverValue
    }

    mutating func toggle(for contentId: String, serverValue: Bool) -> Change {
        nextOrder += 1
        let change = Change(contentId: contentId, value: !value(for: contentId, serverValue: serverValue),
                            order: nextOrder)
        current = change
        return change
    }

    /// The server saved the change. A reply to an older tap never replaces
    /// a newer accepted value.
    mutating func confirm(_ change: Change) {
        if let accepted, accepted.contentId == change.contentId, accepted.order > change.order { return }
        accepted = change
    }

    /// The server took the title off the list itself.
    mutating func leftList(_ contentId: String) {
        nextOrder += 1
        accepted = Change(contentId: contentId, value: false, order: nextOrder)
        current = accepted
    }

    /// The server sent a new value. The tap order carries on, so a late
    /// reply to an earlier tap still can't replace a newer one.
    mutating func serverValueChanged() {
        current = nil
        accepted = nil
    }

    mutating func rollback(_ change: Change) {
        guard current?.contentId == change.contentId, current?.id == change.id else { return }
        current = nil
    }
}

/// A landscape still for Home rows (Continue Watching, Next Up and episode
/// rows), with resume progress or runtime status over the artwork.
struct EpisodeThumbCard: View {
    let item: SectionItem
    let showProgress: Bool
    let action: () -> Void
    let showsEpisodeDetails: Bool
    let playAction: (() -> Void)?
    let focusedItemId: FocusState<String?>.Binding?
    let contextPlayTitle: String?
    let onRemoveFromContinueWatching: (() -> Void)?
    let onSetWatched: ((Bool) async -> Bool)?
    let usesRuntimeStatus: Bool
    let usesSeriesBackdrop: Bool
    /// Home rows draw the focus ring.
    let showsFocusRing: Bool

    @State private var watchedOverride: Bool?
    @State private var favoriteToggle = LandscapeListToggle()
    @State private var watchlistToggle = LandscapeListToggle()
    @FocusState private var isStandaloneFocused: Bool
    @Environment(\.homeCardPresentation) private var homeCardPresentation
    @Environment(\.tvHomeStableRows) private var inHomeRows
    @Environment(\.tvHomeRowHasEpisodes) private var rowHasEpisodes

    init(
        item: SectionItem,
        showProgress: Bool = false,
        action: @escaping () -> Void,
        showsEpisodeDetails: Bool = false,
        playAction: (() -> Void)? = nil,
        focusedItemId: FocusState<String?>.Binding? = nil,
        contextPlayTitle: String? = nil,
        onRemoveFromContinueWatching: (() -> Void)? = nil,
        onSetWatched: ((Bool) async -> Bool)? = nil,
        usesRuntimeStatus: Bool = false,
        usesSeriesBackdrop: Bool = false,
        showsFocusRing: Bool = false
    ) {
        self.item = item
        self.showProgress = showProgress
        self.action = action
        self.showsEpisodeDetails = showsEpisodeDetails
        self.playAction = playAction
        self.focusedItemId = focusedItemId
        self.contextPlayTitle = contextPlayTitle
        self.onRemoveFromContinueWatching = onRemoveFromContinueWatching
        self.onSetWatched = onSetWatched
        self.usesRuntimeStatus = usesRuntimeStatus
        self.usesSeriesBackdrop = usesSeriesBackdrop
        self.showsFocusRing = showsFocusRing
    }

    // MARK: Values

    private var isWatched: Bool { watchedOverride ?? (item.userState?.played == true) }

    private var progressFraction: Double? {
        guard watchedOverride == nil,
              let position = item.positionSeconds, let duration = item.durationSeconds,
              position > 0, duration > 0 else { return nil }
        return position / duration
    }

    private var cardSize: CGSize {
        let presentation = homeCardPresentation ?? UICustomizationPreferences.shared.cardPresentation
        // Rounded so the 400 by 222 point card doesn't pick up a stray
        // fraction from the token's division by the Large scale.
        let width = (VividTheme.thumbnailCardWidth * presentation.posterSize.scale).rounded()
        return CGSize(width: width, height: (width * VividTheme.thumbnailCardHeight / VividTheme.thumbnailCardWidth).rounded())
    }

    private var caption: CardCaptionStyle { TVHomeCardPreferences.shared.presentation.caption }

    /// What the caption and VoiceOver read, without a hidden episode title.
    private var captioned: SectionItem { HomeEpisodeSpoilers.captioned(item, played: isWatched) }

    private var title: String { item.seriesTitle ?? captioned.title }

    private var secondLine: String? {
        let item = captioned
        // An episode card with the status row reads "S3 E7 · Episode title".
        if usesRuntimeStatus, let line = EpisodeCardCaption.statusCardLine(for: item) { return line }
        let isResumeCard = onRemoveFromContinueWatching != nil
        if (isResumeCard || showsEpisodeDetails) && EpisodeCardCaption.isEpisode(item) {
            var codeParts: [String] = []
            if let season = item.seasonNumber {
                let number = String(season)
                codeParts.append(String(localized: "S\(number)", comment: "Season number in an episode code, e.g. S1"))
            }
            if let episode = item.episodeNumber {
                let number = String(episode)
                codeParts.append(String(localized: "E\(number)", comment: "Episode number in an episode code, e.g. E2"))
            }
            let code = codeParts.joined(separator: " ")
            var parts: [String] = []
            if !code.isEmpty { parts.append(code) }
            if let episodeTitle = EpisodeCardCaption.episodeTitle(for: item) { parts.append(episodeTitle) }
            return parts.isEmpty ? nil : parts.joined(separator: " \u{2013} ")
        }
        if let line = EpisodeCardCaption.line(for: item) { return line }
        if item.seriesTitle != nil { return item.title }
        return item.year.map { String($0) }
    }

    private var art: (url: String, thumbhash: String?) {
        if usesSeriesBackdrop { return HomeSeriesBackdrops.shared.art(for: item) }
        let thumbhash = item.backdropThumbhash ?? item.posterThumbhash
        if let backdrop = item.backdropUrl, !backdrop.isEmpty { return (backdrop, thumbhash) }
        return (item.posterUrl ?? "", thumbhash)
    }

    private var accessibilityText: String {
        var parts = [title]
        if let spoken = EpisodeCardCaption.accessibilityLabel(for: captioned) {
            parts.append(spoken)
        } else if let secondLine {
            parts.append(secondLine)
        }
        if isWatched { parts.append(String(localized: "Watched", comment: "Spoken status of a watched title")) }
        if usesRuntimeStatus {
            let shownProgress = showProgress ? progressFraction : nil
            if let fraction = shownProgress,
               let resume = ResumePresentation(fraction: fraction, duration: item.durationSeconds) {
                // What the pill shows while the title is part watched,
                // a rewatch included.
                parts.append(String(localized: "Resume, \(resume.minutesRemaining) minutes remaining"))
            } else if let runtime = MediaRuntimeStatusOverlay.displayedRuntime(
                minutes: item.runtime, duration: item.durationSeconds
            ) {
                parts.append(String(localized: "\(runtime) minutes", comment: "Spoken runtime"))
            }
        }
        return parts.joined(separator: ", ")
    }

    private var seriesID: String? { VividMediaType.isSeries(item.type) ? item.contentId : nil }

    private var isCardFocused: Bool {
        if let focusedItemId { return focusedItemId.wrappedValue == item.contentId }
        return isStandaloneFocused
    }

    private var canRemove: Bool {
        onRemoveFromContinueWatching != nil && item.canLeaveContinueWatching
    }

    private var hasContextMenu: Bool {
        (contextPlayTitle != nil && playAction != nil) || onSetWatched != nil || item.userState != nil || canRemove
    }

    // MARK: Body

    var body: some View {
        let size = cardSize
        let style = caption
        VStack(alignment: .leading, spacing: 14) {
            artworkButton(size)
            if style.showsTitle {
                captionBlock(width: size.width, caption: style)
            }
        }
        .frame(width: size.width)
        .focusSection()
        .onChange(of: item.userState?.played) { watchedOverride = nil }
        .onChange(of: item.contentId) {
            favoriteToggle = LandscapeListToggle()
            watchlistToggle = LandscapeListToggle()
        }
        .onChange(of: item.userState?.isFavorite) { favoriteToggle.serverValueChanged() }
        .onChange(of: item.userState?.inWatchlist) { watchlistToggle.serverValueChanged() }
        .onChange(of: CardWatchedMarks.shared.leftWatchlist) { _, left in
            if let left, left.contentId == item.contentId { watchlistToggle.leftList(item.contentId) }
        }
        .onChange(of: item.positionSeconds) { watchedOverride = nil }
    }

    private func artworkButton(_ size: CGSize) -> some View {
        focusBound(
            Button(action: action) {
                artwork(size)
                    .overlay(alignment: .bottom) { progressOverlay(size) }
                    .overlay { TVSeriesPlayDots(contentId: seriesID, isFocused: isCardFocused) }
                    .overlay { if showsFocusRing { TVFocusRing() } }
            }
            .buttonStyle(.card)
        )
        .tvSeriesPlayWait(seriesID, isFocused: isCardFocused)
        .onPlayPauseCommand(perform: playAction)
        .modifier(EpisodeCardContextMenu(isEnabled: hasContextMenu) { contextMenuItems })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    @ViewBuilder
    private func focusBound(_ button: some View) -> some View {
        if let focusedItemId {
            button.focused(focusedItemId, equals: item.contentId)
        } else {
            button.focused($isStandaloneFocused)
        }
    }

    @ViewBuilder
    private func progressOverlay(_ size: CGSize) -> some View {
        if !usesRuntimeStatus, showProgress, let fraction = progressFraction, fraction > 0 {
            ResumeProgressBar(value: fraction, duration: item.durationSeconds)
                .frame(width: size.width, height: size.height, alignment: .bottom)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func artwork(_ size: CGSize) -> some View {
        let source = art
        let covered = HomeEpisodeSpoilers.coversArtwork(source.url, of: item, played: isWatched)
        return ZStack(alignment: .bottomLeading) {
            AsyncImageView(
                url: source.url, thumbhash: source.thumbhash,
                targetSize: size, contentMode: .fill,
                decodeSize: covered ? EpisodeSpoilerPolicy.coveredStillDecodeSize : nil,
                softening: covered ? EpisodeSpoilerPolicy.coveredStillSoftening : nil
            )
            .frame(width: size.width, height: size.height)
            .clipped()
            .spoilerCovered(covered, symbolSize: 40)
            if usesRuntimeStatus {
                MediaRuntimeStatusOverlay(
                    isPlayed: isWatched,
                    duration: item.durationSeconds,
                    progress: showProgress ? progressFraction : nil,
                    runtimeMinutes: item.runtime
                )
            }
            if isWatched && !usesRuntimeStatus {
                HStack {
                    Spacer()
                    TVWatchedBadge()
                }
                .padding(10)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }
        }
        .frame(width: size.width, height: size.height)
        // Clips the status row with the artwork, so the resume bar's ends
        // follow the card's corners.
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder
    private var contextMenuItems: some View {
        if let contextPlayTitle, let playAction {
            Button(action: playAction) {
                Label(contextPlayTitle, systemImage: "play.fill")
            }
        }
        if onSetWatched != nil {
            Button(action: toggleWatched) {
                if isWatched {
                    Label("Mark as Unwatched", systemImage: "circle")
                } else {
                    Label("Mark as Watched", systemImage: "checkmark.circle")
                }
            }
        }
        if let personalListItems {
            personalListItems
        }
        if canRemove, let onRemoveFromContinueWatching {
            Button(role: .destructive, action: onRemoveFromContinueWatching) {
                if item.dismissesShow {
                    Label("Remove Show from Continue Watching", systemImage: "xmark.circle")
                } else {
                    Label("Remove from Continue Watching", systemImage: "xmark.circle")
                }
            }
        }
    }

    var personalListItems: PersonalListMenuItems? {
        guard let state = item.userState else { return nil }
        let id = item.contentId
        return PersonalListMenuItems(
            isFavorite: favoriteToggle.value(for: id, serverValue: state.isFavorite),
            inWatchlist: watchlistToggle.value(for: id, serverValue: state.inWatchlist),
            onToggleFavorite: {
                let change = favoriteToggle.toggle(for: id, serverValue: state.isFavorite)
                let watchlist = watchlistToggle.confirmedValue(for: id, serverValue: state.inWatchlist)
                // The save belongs to the profile that tapped: a switch
                // before it starts drops it, and one before it finishes keeps
                // it out of the next profile's cache.
                let scope = VividCacheScope.current
                Task {
                    let saved = await PersonalListSync.inOrder(contentId: id, list: .favorites) {
                        let auth = await TokenStore.shared.captureOrdinaryRequestAuth()
                        guard scope == VividCacheScope.current else { return false }
                        return await PersonalListSync.setFavorite(
                            contentId: id, isFavorite: change.value, inWatchlist: watchlist, expectedAuth: auth
                        )
                    }
                    if saved { favoriteToggle.confirm(change) } else { favoriteToggle.rollback(change) }
                }
            },
            onToggleWatchlist: {
                let change = watchlistToggle.toggle(for: id, serverValue: state.inWatchlist)
                let favorite = favoriteToggle.confirmedValue(for: id, serverValue: state.isFavorite)
                let scope = VividCacheScope.current
                Task {
                    let saved = await PersonalListSync.inOrder(contentId: id, list: .watchlist) {
                        let auth = await TokenStore.shared.captureOrdinaryRequestAuth()
                        guard scope == VividCacheScope.current else { return false }
                        return await PersonalListSync.setWatchlist(
                            contentId: id, isFavorite: favorite, inWatchlist: change.value, expectedAuth: auth
                        )
                    }
                    if saved { watchlistToggle.confirm(change) } else { watchlistToggle.rollback(change) }
                }
            }
        )
    }

    private func toggleWatched() {
        guard let onSetWatched else { return }
        let newValue = !isWatched
        watchedOverride = newValue
        Task {
            if !(await onSetWatched(newValue)) {
                watchedOverride = nil
            }
        }
    }

    private func captionBlock(width: CGFloat, caption: CardCaptionStyle) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: title)
                .font(.vividLandscapeCardTitle)
                .foregroundStyle(isCardFocused ? Color.vividTextPrimary : Color.vividTextStrong)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: width, alignment: .leading)
                .clipped()
            if caption.forEpisodes(EpisodeCardCaption.isEpisode(item)).showsMetadata, let secondLine {
                Text(verbatim: secondLine)
                    .font(.vividLandscapeCardMetadata)
                    .foregroundStyle(Color.vividSecondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: width, alignment: .leading)
                    .clipped()
            }
        }
        .frame(
            width: width,
            height: inHomeRows
                ? TVHomeRowGeometry.captionHeight(caption.forEpisodes(rowHasEpisodes), layout: .thumbnail) : nil,
            alignment: .topLeading
        )
    }
}

/// A context menu only when there is something to put in it.
private struct EpisodeCardContextMenu<MenuItems: View>: ViewModifier {
    let isEnabled: Bool
    @ViewBuilder let items: () -> MenuItems

    @ViewBuilder
    func body(content: Content) -> some View {
        if isEnabled {
            content.contextMenu { items() }
        } else {
            content
        }
    }
}

/// Warms a card's item detail while it has focus, outside Home's rows.
/// Draws nothing.
struct TVCardDetailPreload: View {
    let contentId: String?
    let focusedItemId: FocusState<String?>.Binding?
    let standaloneFocused: FocusState<Bool>.Binding?
    let focusId: String?

    @Environment(\.tvHomeStableRows) private var inHomeRows

    init(
        contentId: String?,
        focusedItemId: FocusState<String?>.Binding?,
        standaloneFocused: FocusState<Bool>.Binding?,
        focusId: String? = nil
    ) {
        self.contentId = contentId
        self.focusedItemId = focusedItemId
        self.standaloneFocused = standaloneFocused
        self.focusId = focusId
    }

    private var isActive: Bool {
        guard let contentId else { return false }
        if let focusedItemId, focusedItemId.wrappedValue == (focusId ?? contentId) { return true }
        return standaloneFocused?.wrappedValue == true
    }

    var body: some View {
        let active = isActive
        Color.clear
            .frame(width: 0, height: 0)
            .task(id: active) {
                guard active, !inHomeRows, let contentId else { return }
                await ItemDetailCache.shared.prepareFocusedDetail(contentId: contentId)
            }
    }
}
#endif
