import SwiftUI

#if os(iOS)
extension ItemDetailViewModel {
    /// The chosen season's episodes with its upcoming ones, covered as Hide
    /// Episode Spoilers asks, by the rules the shelves use.
    func listedEpisodes(reveals: EpisodeReveals?, settings: PlayerSettings = .shared) -> [EpisodeListItem] {
        var shown = episodes
        if let selectedSeason, !(isLoadingEpisodes && episodes.isEmpty) {
            shown = UpcomingEpisodes.joined(episodes, with: shownUpcoming[selectedSeason.seasonNumber])
        }
        let position = EpisodeSpoilerPolicy.position(
            for: settings.episodeSpoilerScope, seasons: seasons, pages: loadedEpisodePages, upcoming: shownUpcoming
        )
        // A server that lists an episode twice gets one row for it, as rows
        // are told apart by ID.
        var seen = Set<String>()
        return EpisodeSpoilerPolicy.cover(
            shown.filter { seen.insert($0.contentId).inserted }, after: position, hiding: settings.episodeSpoilerContent,
            hidingTitles: settings.hidesEpisodeTitles, revealed: reveals?.episodeIds ?? []
        )
    }
}

/// Episodes in the list page: the season button and that season's episodes,
/// with the chosen one open in place on phone-width screens or in a panel
/// beside the list on wide ones. Choosing an episode puts it on the page's
/// Play button, as choosing a card in the shelves does.
struct MobileDetailListEpisodes: View {
    let seasons: [Season]
    let selectedSeason: Season?
    /// The season's episodes with its upcoming ones, spoilers already covered.
    let episodes: [EpisodeListItem]
    let isLoading: Bool
    /// The episode on Play.
    let currentEpisodeId: String?
    /// Where Play resumes that episode, for the edition shown. Nil starts it
    /// from the beginning.
    let resumePosition: Double?
    /// How long that edition runs, in minutes.
    var runtime: Int? = nil
    let favorites: [String: Bool]
    let onSelectSeason: (Season) -> Void
    let onSelectEpisode: (EpisodeListItem) -> Void
    /// Plays an episode, from the beginning when true.
    let onPlay: (EpisodeListItem, Bool) -> Void
    let onSetFavorite: (String, Bool) -> Void
    /// Set when the season list or its episodes couldn't be read.
    let onRetry: (() -> Void)?

    /// The row that is open in place. Tapping it again closes it, and it
    /// stays the episode on Play.
    @State private var openId: String?
    @State private var columnHeight: CGFloat = 0
    /// Each row's top and height in the page, and the open part's height.
    /// Kept out of the view's state: only a tap or a key reads them.
    @State private var frames = RowFrames()
    @Environment(MobileDetailListScroller.self) private var scroller
    @Environment(\.mobileDetailListMetrics) private var metrics
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @MainActor
    private final class RowFrames {
        var rows: [String: CGRect] = [:]
        var openHeight: CGFloat = 0
        /// The episode on Play now, for work that outlives one update.
        var currentId: String?
    }

    private var current: EpisodeListItem? {
        episodes.first { $0.contentId == currentEpisodeId }
    }

    var body: some View {
        Group {
            if metrics.isSplit(dynamicTypeSize) {
                HStack(alignment: .top, spacing: metrics.gutter) {
                    list(opensInPlace: false)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    panel
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { columnHeight = $0 }
            } else {
                list(opensInPlace: true)
            }
        }
        .onChange(of: currentEpisodeId, initial: true) { _, id in
            frames.currentId = id
            // Also after playback, when there is a new episode to be at.
            if let id { openId = id }
        }
        // From the menu, or on its own once a season's last episode finishes.
        .onChange(of: selectedSeason?.seasonNumber) { _, _ in scroller.startAtTop(pin: metrics.pin) }
        .background { shortcuts }
    }

    // MARK: The list

    private func list(opensInPlace: Bool) -> some View {
        VStack(alignment: .leading, spacing: metrics.screen == .pad ? 12 : 8) {
            header
            if isLoading, episodes.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 240)
            } else if episodes.isEmpty, let onRetry {
                Button("Couldn’t load episodes. Try again", action: onRetry)
                    .multilineTextAlignment(.leading)
                    .frame(minHeight: 44)
            } else if episodes.isEmpty {
                Text("No episodes available")
                    .font(.subheadline)
                    .foregroundStyle(Color.vividSecondaryText)
                    .padding(.vertical, 12)
            } else if episodes.count > 100 {
                // Only the longest seasons are worth building as they come
                // into view; the rest keep exact heights.
                LazyVStack(spacing: rowSpacing) { rows(opensInPlace: opensInPlace) }
            } else {
                VStack(spacing: rowSpacing) { rows(opensInPlace: opensInPlace) }
            }
        }
    }

    private var rowSpacing: CGFloat { metrics.screen == .pad ? 4 : 2 }

    private func rows(opensInPlace: Bool) -> some View {
        ForEach(episodes, id: \.contentId) { episode in
            let isCurrent = episode.contentId == currentEpisodeId
            let isOpen = opensInPlace && isCurrent && openId == episode.contentId
            MobileDetailListRow(
                episode: episode, isCurrent: isCurrent, isOpen: isOpen, opensInPlace: opensInPlace,
                canChoose: Self.canChoose(episode), runtime: isCurrent ? runtime ?? episode.runtime : episode.runtime
            ) {
                choose(episode, opensInPlace: opensInPlace)
            } details: {
                MobileDetailListEpisodeCard(
                    episode: episode,
                    width: metrics.contentWidth,
                    showsTitle: false,
                    resumePosition: resumePosition,
                    runtime: runtime ?? episode.runtime,
                    isFavorite: favorites[episode.contentId],
                    onPlay: { onPlay(episode, $0) },
                    onSetFavorite: { onSetFavorite(episode.contentId, $0) }
                )
                // Part of the height that goes when the row closes.
                .padding(.bottom, MobileDetailListEpisodeCard.bottomSpace)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { frames.openHeight = $0 }
            }
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .named(MobileDetailListSpace.content))
            } action: { frame in
                frames.rows[episode.contentId] = frame
            }
        }
    }

    private func choose(_ episode: EpisodeListItem, opensInPlace: Bool) {
        guard Self.canChoose(episode) else { return }
        let isCurrent = episode.contentId == currentEpisodeId
        // Also for the episode already on Play: choosing it makes it the
        // viewer's own choice, which Play then stays on.
        guard opensInPlace else { return onSelectEpisode(episode) }
        let opens = !(isCurrent && openId == episode.contentId)
        withAnimation(reduceMotion ? nil : MobileDetailListRow<EmptyView>.opening) {
            keepInPlace(episode, opens: opens)
            openId = opens ? episode.contentId : nil
            onSelectEpisode(episode)
        }
    }

    /// An episode with no file can't go on Play, which would fall back to the
    /// season's usual one.
    private static func canChoose(_ episode: EpisodeListItem) -> Bool {
        !episode.isUpcoming && EpisodeShuffleQueue.canPlay(episode)
    }

    /// The tapped row holds its place on screen while the last one closes
    /// above it, and moves only as far as it must to show all of itself.
    private func keepInPlace(_ episode: EpisodeListItem, opens: Bool) {
        guard let row = rowFrame(episode) else { return }
        // Only a row that is open here and now closes. After a season
        // change the last one belongs to the season before.
        let open = openId == currentEpisodeId && current != nil ? openId.flatMap { frames.rows[$0] } : nil
        let openHeight = open == nil ? 0 : frames.openHeight
        let closesAbove = open.map { $0.minY < row.minY } == true
        let top = row.minY - (closesAbove ? openHeight : 0)
        let isOpen = open != nil && openId == episode.contentId
        let height = row.height - (isOpen ? openHeight : 0) + (opens ? MobileDetailListEpisodeCard.openHeight(
            episode, width: metrics.contentWidth, facts: MobileDetailListEpisodeCard.facts(
                episode, resume: ResumePresentation(position: MobileDetailSession.displayResumePosition(episode.userData),
                                                    duration: episode.userData?.durationSeconds),
                runtime: episode.runtime
            ), dynamicTypeSize: dynamicTypeSize
        ) : 0)
        let onScreen = row.minY - scroller.offset
        let highest = metrics.contentTop - 6, lowest = metrics.size.height - 30 - height
        let wanted = opens ? max(min(onScreen, lowest), highest) : onScreen
        let offset = max(0, top - wanted)
        guard abs(offset - scroller.offset) > 0.5 else { return }
        scroller.position.scrollTo(y: offset)
    }

    /// Where a row is in the page. One a very long season hasn't built yet is
    /// placed by its distance from the nearest that has been.
    private func rowFrame(_ episode: EpisodeListItem) -> CGRect? {
        if let frame = frames.rows[episode.contentId] { return frame }
        guard let index = episodes.firstIndex(where: { $0.contentId == episode.contentId }) else { return nil }
        let height = MobileDetailListRow<EmptyView>.minHeight
        let nearest = episodes.indices
            .filter { frames.rows[episodes[$0].contentId] != nil }
            .min { abs($0 - index) < abs($1 - index) }
        guard let nearest, let known = frames.rows[episodes[nearest].contentId] else { return nil }
        let steps = CGFloat(index - nearest) * (height + rowSpacing)
        return CGRect(x: known.minX, y: (steps > 0 ? known.maxY - height : known.minY) + steps,
                      width: known.width, height: height)
    }

    // MARK: Season

    @ViewBuilder
    private var header: some View {
        if let season = selectedSeason ?? seasons.first {
            HStack(spacing: 12) {
                Menu {
                    // By number: a server can give two seasons one ID.
                    ForEach(seasons, id: \.seasonNumber) { entry in
                        Button {
                            guard entry.seasonNumber != selectedSeason?.seasonNumber else { return }
                            onSelectSeason(entry)
                        } label: {
                            if entry.seasonNumber == selectedSeason?.seasonNumber {
                                Label(entry.downloadDisplayName, systemImage: "checkmark")
                            } else {
                                Text(verbatim: entry.downloadDisplayName)
                            }
                            if entry.episodeCount > 0 { Text("\(entry.episodeCount) episodes") }
                        }
                    }
                } label: {
                    HStack(spacing: 7) {
                        Text(verbatim: season.downloadDisplayName)
                            .vividFont(size: 17, weight: .semibold)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 12, weight: .bold))
                            .opacity(0.8)
                    }
                    .foregroundStyle(.white)
                    .padding(.leading, 16)
                    .padding(.trailing, 14)
                    .frame(minHeight: metrics.screen == .pad ? 44 : 40)
                    .background { Color.clear.vividGlass(in: Capsule(), tint: .black.opacity(0.26), interactive: true) }
                    // 44 points to touch.
                    .contentShape(Rectangle().inset(by: -2))
                }
                .buttonStyle(.plain)
                // A menu's label keeps its first width, and a longer name is cut.
                .id(season.seasonNumber)
                .layoutPriority(1)
                Text(verbatim: Self.facts(season))
                    .vividFont(size: metrics.screen == .pad ? 15 : 14, weight: .medium)
                    .foregroundStyle(Color.vividTextTertiary)
                    .lineLimit(1)
            }
            .frame(minHeight: metrics.isPhoneWidth ? 40 : 44)
        }
    }

    /// "2025 · 10 episodes".
    private static func facts(_ season: Season) -> String {
        var parts: [String] = []
        if let year = season.airDate?.prefix(4), year.count == 4, year.allSatisfy(\.isNumber) { parts.append(String(year)) }
        if season.episodeCount > 0 { parts.append(String(localized: "\(season.episodeCount) episodes")) }
        return parts.joined(separator: " \u{00B7} ")
    }

    // MARK: Panel

    @ViewBuilder
    private var panel: some View {
        let width = metrics.panelWidth
        ZStack(alignment: .top) {
            if let current {
                MobileDetailListEpisodeCard(
                    episode: current,
                    width: width,
                    showsTitle: true,
                    resumePosition: resumePosition,
                    runtime: runtime ?? current.runtime,
                    isFavorite: favorites[current.contentId],
                    onPlay: { onPlay(current, $0) },
                    onSetFavorite: { onSetFavorite(current.contentId, $0) }
                )
                .id(current.contentId)
                .transition(.opacity)
            }
        }
        .frame(width: width, alignment: .top)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: current?.contentId)
        // Holds its place under the pinned tabs while the list scrolls, and
        // leaves with the list's last row. One taller than a short window
        // scrolls until its end shows, and holds there.
        .visualEffect { [top = metrics.contentTop, bottom = metrics.size.height - 24, columnHeight] content, proxy in
            let past = min(top, bottom - proxy.size.height) - proxy.frame(in: .named(MobileDetailListSpace.scroll)).minY
            return content.offset(y: min(max(0, past), max(0, columnHeight - proxy.size.height)))
        }
    }

    // MARK: An iPad's keyboard

    /// Up and Down choose, Return plays, once the page has reached the tabs.
    @ViewBuilder
    private var shortcuts: some View {
        if metrics.isPad, let current {
            let playable = episodes.filter(Self.canChoose)
            let index = playable.firstIndex { $0.contentId == current.contentId } ?? 0
            Group {
                ForEach([-1, 1], id: \.self) { step in
                    Button("") {
                        guard playable.indices.contains(index + step) else { return }
                        chooseWithKeyboard(playable[index + step])
                    }
                    .keyboardShortcut(step < 0 ? .upArrow : .downArrow, modifiers: [])
                }
                Button("") { onPlay(current, false) }
                    .keyboardShortcut(.return, modifiers: [])
            }
            .disabled(!scroller.isPinned)
            .opacity(0)
            .accessibilityHidden(true)
        }
    }

    /// A row chosen from the keyboard always ends up clear of the tabs and the
    /// bottom of the screen.
    private func chooseWithKeyboard(_ episode: EpisodeListItem) {
        if metrics.isSplit(dynamicTypeSize) {
            onSelectEpisode(episode)
            bringIntoView(episode)
        } else {
            choose(episode, opensInPlace: true)
        }
        // A row that wasn't built yet was only placed by estimate.
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            if frames.currentId == episode.contentId { bringIntoView(episode) }
        }
    }

    private func bringIntoView(_ episode: EpisodeListItem) {
        guard let row = rowFrame(episode) else { return }
        let highest = row.maxY + 30 - metrics.size.height
        let lowest = row.minY - metrics.contentTop
        // The top wins when a row is taller than the room for it.
        let offset = min(max(scroller.offset, highest), lowest)
        guard abs(offset - scroller.offset) > 0.5 else { return }
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.25, extraBounce: 0)) {
            scroller.position.scrollTo(y: max(0, offset))
        }
    }
}

/// One episode in the list: its number, title, length and whether it's
/// watched or part-way through, with its details under them while it's open.
private struct MobileDetailListRow<Details: View>: View {
    let episode: EpisodeListItem
    let isCurrent: Bool
    let isOpen: Bool
    let opensInPlace: Bool
    /// False for an episode still to air or with no file.
    let canChoose: Bool
    let runtime: Int?
    let onTap: () -> Void
    @ViewBuilder let details: () -> Details

    @State private var isHovered = false
    @Environment(\.mobileDetailListMetrics) private var metrics
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static var minHeight: CGFloat { 52 }

    /// How far the chosen row's plate reaches past its text.
    private var inset: CGFloat {
        switch metrics.screen {
        case .phone, .duoCover: 8
        case .duoInner: opensInPlace ? 8 : 14
        case .pad: 16
        }
    }

    /// In place, the text lines up with the page's margin and the plate
    /// reaches out of it. Beside a panel the plate fills the column.
    private var outset: CGFloat { opensInPlace ? inset : 0 }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: opensInPlace ? 22 : Self.minHeight / 2, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onTap) { line }
                .buttonStyle(.plain)
                .contentShape(.contextMenuPreview, shape)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: MobileEpisodeText.spokenDescription(episode, isCurrent: isCurrent)))
                .accessibilityValue(Text(verbatim: spokenState))
                .accessibilityAddTraits(isCurrent ? .isSelected : [])
                .accessibilityRemoveTraits(canChoose ? [] : .isButton)
                .modifier(MobileEpisodeWatchedMenu(episode: episode))
            if isOpen {
                details()
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, inset)
        .background {
            shape.fill(Color.white.opacity(isCurrent ? 0.10 : isHovered ? 0.055 : 0))
                .animation(reduceMotion ? nil : opensInPlace ? Self.opening : .easeOut(duration: 0.18), value: isCurrent)
        }
        // The open part is uncovered as the plate grows, never over the rows
        // still making room for it.
        .mask { shape }
        .padding(.horizontal, -outset)
        .onHover { isHovered = $0 && canChoose }
        // A row moves as one piece while others open and close around it.
        .geometryGroup()
    }

    /// One curve for the row that opens, the one that closes, the rows
    /// between them and the page.
    static var opening: Animation { .snappy(duration: 0.32, extraBounce: 0) }

    /// How much is left, and whether the row is open.
    private var spokenState: String {
        var parts: [String] = []
        if episode.userData?.played != true, MobileEpisodeText.progress(episode) != nil,
           let resume = ResumePresentation(position: episode.userData?.positionSeconds, duration: episode.userData?.durationSeconds) {
            parts.append(String(localized: "\(resume.minutesRemaining) min left"))
        }
        if opensInPlace, canChoose {
            parts.append(isOpen ? String(localized: "Expanded", comment: "VoiceOver: an episode row that is open, showing its details")
                : String(localized: "Collapsed", comment: "VoiceOver: an episode row that is closed"))
        }
        return parts.joined(separator: ", ")
    }

    private var line: some View {
        let isDuo = metrics.screen == .duoInner
        let length = Self.length(episode, runtime: runtime)
        return HStack(spacing: 0) {
            Text(verbatim: String(episode.episodeNumber))
                .vividFont(size: metrics.isPhoneWidth ? 15 : isDuo ? 16 : 17, weight: .semibold)
                .monospacedDigit()
                .foregroundStyle(isCurrent ? Color.vividTextBody : Color.vividTextTertiary)
                .frame(minWidth: metrics.isPhoneWidth ? 30 : isDuo ? 34 : 36, alignment: .leading)
            Text(verbatim: MobileEpisodeText.title(episode))
                .vividFont(size: isDuo ? 16 : 17, weight: .semibold)
                .foregroundStyle(episode.isUpcoming ? Color.vividSecondaryText : isCurrent ? Color.white : Color.vividTextStrong)
                .vividLineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 10) {
                Text(verbatim: length)
                    .vividFont(size: isDuo ? 14 : 15, weight: .medium)
                    .monospacedDigit()
                    .fixedSize()
                // Keeps its room when empty, so the lengths line up.
                Color.clear
                    .frame(width: 22, height: 22)
                    .overlay { status }
            }
            .foregroundStyle(isCurrent ? Color.vividTextStrong : episode.isUpcoming ? Color.vividTextTertiary : Color.vividSecondaryText)
            .padding(.leading, 12)
        }
        .padding(.vertical, 7)
        .frame(minHeight: Self.minHeight)
        .contentShape(Rectangle())
    }

    private static func length(_ episode: EpisodeListItem, runtime: Int?) -> String {
        if episode.isUpcoming { return DetailDateFormatting.dayAndMonth(episode.airDate) ?? "" }
        guard let runtime, runtime > 0 else { return "" }
        return String(localized: "\(runtime) min")
    }

    @ViewBuilder
    private var status: some View {
        if episode.userData?.played == true {
            Image(systemName: "checkmark.circle").font(.system(size: 19, weight: .medium))
        } else if let progress = MobileEpisodeText.progress(episode) {
            Circle()
                .stroke(.white.opacity(0.3), lineWidth: 3)
                .overlay {
                    Circle()
                        .trim(from: 0, to: progress)
                        .stroke(.white, lineWidth: 3)
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 15, height: 15)
        }
    }
}

/// The chosen episode: its still with Play, when it aired and how much is
/// left, its summary, and Watched and More.
struct MobileDetailListEpisodeCard: View {
    let episode: EpisodeListItem
    let width: CGFloat
    /// The panel names the episode. An open row already has.
    let showsTitle: Bool
    let resumePosition: Double?
    let runtime: Int?
    /// Nil until the server has answered.
    let isFavorite: Bool?
    let onPlay: (Bool) -> Void
    let onSetFavorite: (Bool) -> Void

    @Environment(\.mobileDetailListMetrics) private var metrics
    @Environment(\.mobileEpisodeWatchedAction) private var setWatched
    @Environment(MobileDetailSession.self) private var session: MobileDetailSession?
    @Environment(EpisodeReveals.self) private var reveals: EpisodeReveals?

    private var isWatched: Bool { episode.userData?.played == true }

    /// The same position Play uses, so the bar and the time left never
    /// promise one it wouldn't resume from.
    private var resume: ResumePresentation? {
        ResumePresentation(position: resumePosition, duration: episode.userData?.durationSeconds)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            still
            if showsTitle {
                facts
                    .lineLimit(1)
                    .padding(.top, 14)
                HStack(alignment: .center, spacing: 10) {
                    Text(verbatim: MobileEpisodeText.title(episode))
                        .vividFont(size: metrics.screen == .pad ? 22 : 20, weight: .bold)
                        .foregroundStyle(.white)
                        .vividLineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityAddTraits(.isHeader)
                    buttons
                }
                .frame(minHeight: 46)
                .padding(.top, 2)
                summary.padding(.top, 10)
            } else {
                HStack(spacing: 10) {
                    facts.frame(maxWidth: .infinity, alignment: .leading)
                    buttons
                }
                .frame(minHeight: 44)
                .padding(.top, 8)
                summary.padding(.top, 4)
            }
        }
        .frame(width: width, alignment: .leading)
    }

    // MARK: Height

    static let bottomSpace: CGFloat = 14
    private static let factsStyle = VividTextStyle(size: 13, weight: .medium)
    private static let summaryStyle = VividTextStyle(size: 15)
    private static let summarySpacing: CGFloat = 3
    private static let summaryLines = 5

    /// How tall the open part of a row will be, worked out before it opens,
    /// so the page scrolls once, by the right amount, as it does.
    @MainActor
    static func openHeight(_ episode: EpisodeListItem, width: CGFloat, facts: String, dynamicTypeSize: DynamicTypeSize) -> CGFloat {
        func lines(_ text: String, _ style: VividTextStyle, weight: UIFont.Weight, width: CGFloat) -> CGFloat {
            let font = UIFont.systemFont(ofSize: style.scaledSize(for: dynamicTypeSize), weight: weight)
            let bounds = (text as NSString).boundingRect(
                with: CGSize(width: width, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font], context: nil
            )
            return max(1, (bounds.height / font.lineHeight).rounded())
        }
        // Watched and More beside the facts, 44 points each with 10 between.
        let factsHeight = lines(facts, factsStyle, weight: .medium, width: width - 108) * factsStyle.lineHeight(for: dynamicTypeSize)
        var height = (width * 9 / 16).rounded() + 8 + max(44, factsHeight) + bottomSpace
        if let text = episode.overview?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            let count = min(CGFloat(summaryLines), lines(text, summaryStyle, weight: .regular, width: width))
            height += 4 + count * summaryStyle.lineHeight(for: dynamicTypeSize) + (count - 1) * summarySpacing
        }
        return height
    }

    // MARK: Still

    private var still: some View {
        let size = CGSize(width: width, height: (width * 9 / 16).rounded())
        let covered = episode.blursStill
        return ZStack {
            Color.vividSurfaceElevated
            if let url = episode.stillUrl, !url.isEmpty {
                AsyncImageView(
                    url: url,
                    thumbhash: episode.stillThumbhash,
                    targetSize: covered ? EpisodeSpoilerPolicy.coveredStillDecodeSize : size,
                    contentMode: .fill,
                    softening: covered ? EpisodeSpoilerPolicy.coveredStillSoftening : nil
                )
                .frame(width: size.width, height: size.height)
                .clipped()
                .spoilerCovered(covered, showsSymbol: false)
            } else {
                Text(verbatim: String(episode.episodeNumber))
                    .font(.system(size: 44, weight: .bold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.16))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(14)
            }
        }
        .frame(width: size.width, height: size.height)
        .accessibilityHidden(true)
        // In the corner, as Play has the middle.
        .overlay(alignment: .topTrailing) {
            if covered {
                Image(systemName: "eye.slash")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(12)
                    .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if let resume {
                Rectangle()
                    .fill(.white.opacity(0.28))
                    .overlay(alignment: .leading) {
                        Rectangle().fill(.white).frame(width: size.width * resume.fraction)
                    }
                    .frame(height: 4)
                    .accessibilityHidden(true)
            }
        }
        .overlay { play }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    /// The white Play circle the shelves' cards have.
    private var play: some View {
        let size: CGFloat = metrics.screen == .pad ? 52 : 48
        return Button { onPlay(false) } label: {
            Image(systemName: "play.fill")
                .font(.system(size: size * 0.36, weight: .bold))
                .foregroundStyle(.black)
                .frame(width: size, height: size)
                .background(Circle().fill(Color.white.opacity(0.94)))
                .contentShape(Circle().inset(by: -8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Play Season \(String(episode.seasonNumber)), Episode \(String(episode.episodeNumber))"))
    }

    // MARK: Words

    static func facts(_ episode: EpisodeListItem, resume: ResumePresentation?, runtime: Int?) -> String {
        let code = String(localized: "S\(String(episode.seasonNumber)):E\(String(episode.episodeNumber))",
                          comment: "Season and episode number, for example S1:E3")
        var parts = [code, UpcomingEpisodes.dateLine(episode)]
        if let resume {
            parts.append(String(localized: "\(resume.minutesRemaining) min left"))
        } else if let runtime, runtime > 0 {
            parts.append(String(localized: "\(runtime) min"))
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")
    }

    private var facts: some View {
        Text(verbatim: Self.facts(episode, resume: resume, runtime: runtime))
            .vividFont(Self.factsStyle)
            .foregroundStyle(Color.vividSecondaryText)
    }

    @ViewBuilder
    private var summary: some View {
        if let text = episode.overview?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            Text(verbatim: text)
                .vividFont(Self.summaryStyle)
                .lineSpacing(Self.summarySpacing)
                .foregroundStyle(Color.vividTextBody)
                .lineLimit(showsTitle ? 6 : Self.summaryLines)
                // Already scrambled; the blur says so at a glance.
                .blur(radius: episode.hidesOverview ? 7 : 0)
                .accessibilityHidden(episode.hidesOverview)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Watched and More

    private var buttons: some View {
        HStack(spacing: 10) {
            if let setWatched {
                Button {
                    let id = episode.contentId, played = !isWatched
                    Task { _ = await setWatched(id, played) }
                } label: {
                    round(isWatched ? "checkmark.circle.fill" : "checkmark.circle")
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isWatched ? Text("Mark as Unwatched") : Text("Mark as Watched"))
            }
            Menu {
                if resumePosition != nil {
                    Button { onPlay(true) } label: { Label("Start Over", systemImage: "arrow.counterclockwise") }
                }
                if let session, let detail = session.model.detail, EpisodeShuffleQueue.canQueue(episode) {
                    MobileQueueActions { session.queueEntry(for: episode, in: detail) }
                }
                if let isFavorite {
                    MobileFavoriteMenuButton(isFavorite: isFavorite) { onSetFavorite(!isFavorite) }
                }
                EpisodeRevealButton(episode: episode, reveals: reveals)
            } label: {
                round("ellipsis")
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("More options"))
        }
    }

    private func round(_ icon: String) -> some View {
        Image(systemName: icon)
            .font(.system(size: 18, weight: .medium))
            .foregroundStyle(.white)
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 44, height: 44)
            .background { Color.clear.vividGlass(in: Circle(), tint: .black.opacity(0.26), interactive: true) }
            .contentShape(Circle())
    }
}
#endif
