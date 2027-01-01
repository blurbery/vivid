#if os(iOS)
import SwiftUI

/// Live on iPad and the open iPhone Duo once there's a playlist, for every
/// section but Vivid's own channels with nothing of a playlist's playing,
/// which is `LiveWidePage` itself.
///
/// It's laid out as that page is, to `LiveWideLayout`, and uses its parts
/// wherever the subject is one of Vivid's own: the poster, the words, the
/// preview and the guide. A playlist's channel gets its logo where the
/// poster goes, its own words, and the playlist guide.
struct LiveTouchWidePage: View {
    let desk: LiveDesk
    let section: LiveSection
    @Binding var isEditingOrder: Bool
    let arrival: LiveTouchArrival
    let place: LiveTouchGuidePlace

    @State private var ownGuide = LiveWideGuideController()
    /// Moves on as the words about what's on need to change.
    @State private var now = Date.now
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.duoSideStrip) private var duoSideStrip
    @Environment(\.layoutDirection) private var layoutDirection

    /// How far towards the Duo's side strip the preview moves from where the
    /// page puts it, for a playlist and for Vivid's own channels alike, so
    /// it stands still between them.
    private var previewNudge: CGFloat {
        LiveWideLayout.previewNudge(strip: duoSideStrip, direction: layoutDirection)
    }

    var body: some View {
        let subject = LiveTouchSubject.current(in: section, isEditingOrder: isEditingOrder, at: now)
        let playing = LiveTouchChannels.playingID
        GeometryReader { proxy in
            let layout = LiveWideLayout(size: proxy.size, safeArea: proxy.safeAreaInsets)
            // Beside the Duo's side strip a playlist's preview stands close
            // to it, as the strip's icons have a margin of their own.
            let nudge = previewNudge
            // The guide runs on under the Duo's side strip.
            let bleed = proxy.safeAreaInsets.trailing
            ZStack(alignment: .topLeading) {
                Color.black
                top(subject, layout: layout, nudge: nudge)
                guide(layout: layout, playing: playing, bleed: bleed)
                    .frame(width: max(0, layout.size.width + bleed - LiveWideLayout.guideLeading),
                           height: max(0, layout.size.height - layout.guideTop))
                    .padding(.leading, LiveWideLayout.guideLeading)
                    .padding(.top, layout.guideTop)
                if section != .library {
                    let header = LiveTouchWideMetrics.headerHeight(pageWidth: layout.size.width, typeSize: typeSize)
                    LiveTouchSectionMessage(section: section)
                        .padding(.leading, LiveWideLayout.margin)
                        .padding(.top, layout.guideTop + header + 16)
                    LiveTouchEverythingHidden(section: section, room: 1.5 * LiveTouchWideMetrics.playlist(pageWidth: layout.size.width).guide.rowHeight)
                        .frame(width: layout.size.width)
                        .padding(.top, layout.guideTop + header)
                }
                if isEditingOrder {
                    let header = LiveTouchWideMetrics.headerHeight(pageWidth: layout.size.width, typeSize: typeSize)
                    LiveTouchDoneButton { isEditingOrder = false }
                        .frame(width: layout.size.width - LiveWideLayout.margin, height: header, alignment: .trailing)
                        .padding(.top, layout.guideTop)
                        .transition(.opacity)
                }
                LiveWidePreview(size: layout.previewSize)
                    .padding(.leading, layout.previewOrigin.x + nudge)
                    .padding(.top, layout.previewOrigin.y)
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        }
        .ignoresSafeArea(.container, edges: .vertical)
        .background(Color.black.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .animation(.easeOut(duration: 0.2), value: isEditingOrder)
        .onAppear {
            // The line-up's cards land where the guide says their titles are.
            desk.flight.target = { [ownGuide] id in ownGuide.titleFrame(for: id) }
            desk.reveal = { [ownGuide] channel in ownGuide.reveal(added: channel.id) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { now = .now }
        }
        .task(id: LiveTouchSubjectKey(subject: subject, now: now)) {
            // A title that's playing brings its own minutes.
            let next = subject.nextChange(after: .now)
            guard next != .distantFuture else { return }
            try? await Task.sleep(for: .seconds(max(0.05, next.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            now = .now
        }
    }

    // MARK: The top of the page

    @ViewBuilder
    private func top(_ subject: LiveTouchSubject, layout: LiveWideLayout, nudge: CGFloat) -> some View {
        switch subject {
        case .own(let programme):
            let own = LiveWideSubject(programme, channel: LiveStore.shared.channel(programme.channelID))
            LiveWidePoster(title: programme.title, size: layout.posterFrame.size)
                .padding(.leading, layout.posterFrame.minX)
                .padding(.top, layout.posterFrame.minY)
            LiveWideHeadline(subject: own, hasChannels: true, layout: layout, now: now, extra: nudge)
                .padding(.leading, layout.infoFrame.minX)
                .padding(.top, layout.infoFrame.minY)
        case .broadcast(let channel, let programme, let isPlaying):
            LiveTouchWideTile(size: layout.posterFrame.size) {
                LiveTouchChannelLogo(address: channel.logoURL, room: Self.logoRoom(in: layout.posterFrame.size),
                                     symbolSize: layout.isCompact ? 30 : 36)
            }
            .padding(.leading, layout.posterFrame.minX)
            .padding(.top, layout.posterFrame.minY)
            // With no guide, the event in the channel's name stands in for
            // one: its short name, the event, then its time as written.
            let event = programme == nil ? LivePlaylistStore.shared.guide.event(channel.id) : nil
            let who = programme == nil ? (event?.title == nil ? "" : event?.channel ?? "") : channel.name
            LiveTouchWideWords(who: who, title: programme?.title.title ?? event?.title ?? event?.channel ?? channel.name,
                               line: line(programme, event: event, isPlaying: isPlaying), overview: programme?.title.overview,
                               layout: layout, extra: nudge)
                .padding(.leading, layout.infoFrame.minX)
                .padding(.top, layout.infoFrame.minY)
        case .editOrder:
            LiveTouchWideTile(size: layout.posterFrame.size) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: layout.isCompact ? 22 : 26, weight: .medium))
                    .foregroundStyle(Color.vividTextPrimary)
            }
            .padding(.leading, layout.posterFrame.minX)
            .padding(.top, layout.posterFrame.minY)
            LiveTouchWideWords(who: LiveTouchSidebarStage.shared.model.title(of: .favourites), title: LiveTouchChannels.editOrderTitle,
                               line: LiveTouchText.dragToMove, overview: nil, layout: layout, extra: nudge)
                .padding(.leading, layout.infoFrame.minX)
                .padding(.top, layout.infoFrame.minY)
        case .nothing:
            // With everything hidden the page still says which section it is.
            let isHidden = LivePlaylistStore.shared.isEverythingHidden(in: section)
            LiveTouchWideTile(size: layout.posterFrame.size) {
                if isHidden { LiveTouchChannelLogo(address: nil, room: Self.logoRoom(in: layout.posterFrame.size), symbolSize: layout.isCompact ? 30 : 36) }
            }
            .padding(.leading, layout.posterFrame.minX)
            .padding(.top, layout.posterFrame.minY)
            if isHidden {
                LiveTouchWideWords(who: "", title: LiveTouchSidebarStage.shared.model.title(of: section), line: "", overview: nil, layout: layout, extra: nudge)
                    .padding(.leading, layout.infoFrame.minX)
                    .padding(.top, layout.infoFrame.minY)
            }
        }
    }

    /// A logo takes most of the tile's width and never much of its height,
    /// so a square mark doesn't outweigh a wordmark.
    private static func logoRoom(in tile: CGSize) -> CGSize {
        CGSize(width: (tile.width * 0.62).rounded(), height: (tile.height * 0.34).rounded())
    }

    private func line(_ programme: LiveProgramme?, event: LiveChannelEvent?, isPlaying: Bool) -> String {
        let playback = LiveBroadcastPlayback.shared
        if isPlaying, playback.state == .paused { return String(localized: "Paused") }
        guard let programme else {
            guard let event else { return LiveTouchText.noGuide }
            return event.title == nil ? LiveChannelEvent.none : event.when ?? ""
        }
        return LiveTouchText.when(programme, minutesLeft: isPlaying ? playback.minutesLeft : nil, at: now)
    }

    // MARK: The guide

    @ViewBuilder
    private func guide(layout: LiveWideLayout, playing: String?, bleed: CGFloat) -> some View {
        if section == .library {
            // Vivid's own channels keep their own guide, whatever plays.
            LiveWideGuide(content: .current(), pageWidth: layout.size.width, bottomClearance: layout.bottomClearance,
                          controller: ownGuide, onRequest: handle)
        } else {
            LiveTouchWideGuide(section: section, pageWidth: layout.size.width, bottomClearance: layout.bottomClearance,
                               trailingCover: bleed, playing: playing, isEditingOrder: isEditingOrder, arrival: arrival, place: place) { request in
                switch request {
                case .programme(let programme): desk.sheet = .programme(programme)
                case .editOrder: isEditingOrder = true
                }
            }
        }
    }

    /// As `LiveWidePage` answers its guide.
    private func handle(_ request: LiveWideGuideRequest) {
        let store = LiveStore.shared
        switch request {
        case .channel(let id):
            if store.status(id) == .failed { store.retry(id) } else { LivePlayback.shared.press(channel: id) }
        case .programme(let programme):
            desk.sheet = .programme(programme)
        case .edit(let id):
            if let channel = store.channel(id) { desk.sheet = .edit(channel) }
        case .add:
            desk.sheet = .add
        }
    }
}

/// The poster's place, holding something that isn't a poster: a channel's
/// logo, or Edit Order's symbol.
private struct LiveTouchWideTile<Content: View>: View {
    let size: CGSize
    @ViewBuilder let content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: LiveWideLayout.previewCornerRadius, style: .continuous)
        ZStack {
            Color.black
            content
        }
        .frame(width: size.width, height: size.height)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Color.white.opacity(LivePreviewEdge.opacity), lineWidth: LivePreviewEdge.width) }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The words between the tile and the preview, to the sizes `LiveWideHeadline`
/// uses: the channel's whole name on up to two lines, the title in words,
/// its times, and what it's about. Larger text drops the overview before
/// anything is cut off.
private struct LiveTouchWideWords: View {
    let who: String
    let title: String
    let line: String
    let overview: String?
    let layout: LiveWideLayout
    /// Room the preview has given up beside the Duo's side strip.
    var extra: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ViewThatFits(in: .vertical) {
            lines(overviewLines: layout.isCompact ? 2 : 3)
            lines(overviewLines: 1)
            lines(overviewLines: 0)
        }
        .frame(width: layout.infoFrame.width + extra, height: layout.infoFrame.height, alignment: .leading)
    }

    private func lines(overviewLines: Int) -> some View {
        let compact = layout.isCompact
        let small = VividTextStyle(size: compact ? 14 : 16, weight: .medium)
        return VStack(alignment: .leading, spacing: 0) {
            if !who.isEmpty {
                Text(verbatim: who)
                    .vividFont(size: 16, weight: .semibold)
                    .foregroundStyle(Color.vividSecondaryText)
                    .lineLimit(2)
                    .padding(.bottom, compact ? 8 : 12)
            }
            LiveWideLogo(title: title, image: nil, area: layout.logoArea, maxWidth: layout.logoMaxWidth, compact: compact)
            if !line.isEmpty || !who.isEmpty {
                Text(verbatim: line)
                    .vividFont(small)
                    .monospacedDigit()
                    .foregroundStyle(Color.vividSecondaryText)
                    .lineLimit(1)
                    .frame(height: (small.scaledSize(for: typeSize) * 1.35).rounded())
                    .padding(.top, compact ? 6 : 8)
            }
            if overviewLines > 0, let overview, !overview.isEmpty {
                Text(verbatim: overview)
                    .vividFont(size: 16)
                    .foregroundStyle(Color.vividTextBody)
                    .lineSpacing(3)
                    .lineLimit(overviewLines)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: 420, alignment: .leading)
                    .padding(.top, 8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
#endif
