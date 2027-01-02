#if os(iOS)
import SwiftUI

/// Live's playlists on iPhone, iPad and iPhone Duo: the sidebar, and the
/// sections it chooses between. `LivePage` wraps what it shows in this.
///
/// **Without a playlist this is `library` itself, with nothing around it.**
/// With one, Vivid's own channels still show `library`, which is today's
/// page, and only gain the grabber at the page's edge.
struct LiveTouchPlaylists<Library: View>: View {
    let desk: LiveDesk
    private let library: Library

    init(desk: LiveDesk, @ViewBuilder library: () -> Library) {
        self.desk = desk
        self.library = library()
    }

    var body: some View {
        if LivePlaylistStore.shared.playlists.isEmpty {
            // Remembered, not drawn: the next first playlist starts from
            // Vivid's own channels, whatever was chosen before the last went.
            let _ = LiveTouchSidebarStage.shared.sawNoPlaylists = true
            library
        } else {
            LiveTouchSections(desk: desk, library: library)
        }
    }
}

/// What Live plays from a playlist, and the preview's Full Screen button
/// over it. `LivePage` wraps its player in this, whether or not there's a
/// playlist: Vivid's own channels play inside it, and have to play on when the
/// first playlist arrives or the last one goes.
///
/// **Without a playlist it draws nothing over `page`.**
struct LiveTouchBroadcasts<Page: View>: View {
    private let page: Page
    @Environment(\.layoutDirection) private var direction

    init(@ViewBuilder page: () -> Page) {
        self.page = page()
    }

    var body: some View {
        LiveBroadcastHost { page }
            // The picture is drawn over the page, so what stands on it
            // is drawn here, over the picture.
            .overlayPreferenceValue(LivePreviewSlotKey.self) { slot in
                if let slot, !LivePlaylistStore.shared.playlists.isEmpty {
                    GeometryReader { proxy in
                        LiveTouchPreviewButton(slot: proxy[slot.bounds], pageWidth: proxy.size.width, direction: direction)
                    }
                    .ignoresSafeArea()
                    // The preview's place never mirrors. What stands in
                    // it does.
                    .environment(\.layoutDirection, .leftToRight)
                }
            }
    }
}

/// What stands on the preview while a playlist's channel plays in it. A tap
/// on the picture never enlarges it: it shows what the channel really is, in
/// a few small pills at the picture's bottom left, level with Full Screen at
/// its bottom right, for about four seconds, and another tap puts them away.
/// Full Screen, or a second press on the channel's row, is what enlarges it.
/// Play and Pause stand beside Full Screen, for a channel at live and for
/// something that has been on.
private struct LiveTouchPreviewButton: View {
    let slot: CGRect
    let pageWidth: CGFloat
    /// The page's own direction.
    let direction: LayoutDirection
    @State private var playback = LiveBroadcastPlayback.shared
    @State private var showsPills = false
    @State private var hiding: Task<Void, Never>?
    /// How wide the pills are at their own size.
    @State private var pillsWidth: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.duoSideStrip) private var duoSideStrip

    private static let pillsStay: Duration = .seconds(4)
    /// Full Screen's height on every touch layout, which the pills centre on.
    private static let buttonSide: CGFloat = 44
    private static let buttonGap: CGFloat = 8

    private var isWide: Bool { pageWidth >= LivePage.wideWidth }

    /// From the picture's side to Full Screen. On the closed iPhone Duo the
    /// picture runs under the strip with the clock and the tabs, and the
    /// button stands on their line.
    private func trailingInset(_ inset: CGFloat) -> CGFloat {
        LiveTouchPreviewCorner.trailingInset(inset, slot: slot, pageWidth: pageWidth, isWide: isWide, strip: duoSideStrip, direction: direction)
    }

    var body: some View {
        let player = playback.phase == .preview ? playback.player : nil
        let shows = player != nil
        let isBehind = player?.standing?.isBehind == true
        let inset: CGFloat = isWide ? LiveWideLayout.buttonInset : slot.height < 160 ? 6 : 12
        let trailing = trailingInset(inset)
        // Not while it opens, when there's nothing to pause yet. One that was
        // paused as it opened waits for Play.
        let pauses = player.map { $0.hasPicture || $0.isParked || !$0.isWaiting } ?? false
        let buttons = pauses ? Self.buttonSide * 2 + Self.buttonGap : Self.buttonSide
        ZStack(alignment: .bottomTrailing) {
            // The picture's own taps, taken here over it.
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { togglePills() }
                .accessibilityElement()
                .accessibilityLabel(Text(verbatim: playback.channel?.shownName() ?? ""))
                .accessibilityValue(Text(verbatim: player?.format.words.joined(separator: ", ") ?? ""))
                .accessibilityAction(named: Text("Full Screen")) { playback.expand() }
                .accessibilityHidden(!shows)
            if isBehind {
                // Where the pills are for a channel that's at live.
                LiveTouchBackToLive { playback.backToLive() }
                    .frame(maxWidth: max(44, slot.width - inset - trailing - buttons - 8), alignment: .leading)
                    .padding(inset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .transition(.opacity)
            } else if let player, showsPills {
                // At the other bottom corner from Full Screen, on its centre
                // line. They're live TV's own, and take no touches.
                // On a small preview they're drawn a little smaller, so
                // they stay clear of Full Screen.
                let room = max(40, slot.width - inset - trailing - buttons - 8)
                LiveBroadcastPills(player: player, size: .preview)
                    .fixedSize()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pillsWidth = $0 }
                    .scaleEffect(pillsWidth > room ? room / pillsWidth : 1, anchor: direction == .rightToLeft ? .trailing : .leading)
                    .frame(height: Self.buttonSide)
                    .padding(inset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .transition(.opacity)
            }
            if shows {
                HStack(spacing: Self.buttonGap) {
                    if let player, pauses { playButton(player).transition(.opacity) }
                    button
                }
                .padding([.top, .leading, .bottom], inset)
                .padding(.trailing, trailing)
                .transition(.opacity)
            }
        }
        .frame(width: slot.width, height: slot.height)
        .environment(\.layoutDirection, direction)
        .position(x: slot.midX, y: slot.midY)
        .animation(reduceMotion ? nil : .easeOut(duration: VividTheme.normalDuration), value: shows)
        .animation(reduceMotion ? nil : .easeOut(duration: VividTheme.normalDuration), value: pauses)
        .animation(.easeOut(duration: VividTheme.normalDuration), value: showsPills)
        .animation(reduceMotion ? nil : .easeOut(duration: VividTheme.normalDuration), value: isBehind)
        .allowsHitTesting(shows)
        // Another channel, or the picture going elsewhere, starts without them.
        .onChange(of: playback.channelID) { _, _ in hidePills() }
        .onChange(of: shows) { _, shows in
            if !shows { hidePills() }
        }
    }

    private func togglePills() {
        guard !showsPills else { return hidePills() }
        showsPills = true
        hiding?.cancel()
        hiding = Task {
            try? await Task.sleep(for: Self.pillsStay)
            guard !Task.isCancelled else { return }
            showsPills = false
        }
    }

    private func hidePills() {
        hiding?.cancel()
        hiding = nil
        showsPills = false
    }

    private var button: some View {
        round("arrow.down.left.and.arrow.up.right") { playback.expand() }
            .accessibilityLabel(Text("Full Screen"))
    }

    private func playButton(_ player: LiveBroadcastPlayer) -> some View {
        round(player.isPlaying ? "pause.fill" : "play.fill", action: player.togglePause)
            .accessibilityLabel(player.isPlaying ? Text("Pause") : Text("Play"))
    }

    @ViewBuilder
    private func round(_ symbol: String, action: @escaping () -> Void) -> some View {
        if isWide {
            Button(action: action) {
                Image(systemName: symbol)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: VividTheme.topBarIconHitSize, height: VividTheme.topBarIconHitSize)
            }
            // Without a size the glass takes a tap only near its middle, and
            // any other goes to the picture.
            .buttonStyle(MobilePlayerGlassButtonStyle(hitSize: Self.buttonSide))
        } else {
            LivePhoneRoundButton(symbol: symbol, isOverVideo: true, action: action)
        }
    }
}

// MARK: - Sections

/// The page once there's a playlist. The section is the store's, so it's kept
/// for as long as the app stays open, through a fold, Split View, a resize
/// and a turn of the screen. The sidebar is drawn by the shell, above the tab
/// bar: this only tells it where the guide is.
private struct LiveTouchSections<Library: View>: View {
    let desk: LiveDesk
    let library: Library

    @State private var store = LivePlaylistStore.shared
    @State private var stage = LiveTouchSidebarStage.shared
    @State private var broadcasts = LiveBroadcastPlayback.shared
    @State private var own = LivePlayback.shared
    @State private var ownStore = LiveStore.shared
    /// Edit Order is on, in Favourites.
    @State private var isEditingOrder = false
    /// A playlist's channel has been in the preview while Vivid's own
    /// channels were listed, so the top of the page has had to speak for it.
    /// Until another section is chosen the page stays the one that can.
    @State private var isMixed = false
    @State private var arrival = LiveTouchArrival()
    /// Tells this page from the one it took over from.
    @State private var id = UUID()
    /// How far down a playlist's guide is, kept above both layouts and while
    /// another tab is open, as leaving Live takes this page away.
    @State private var place = LiveTouchGuidePlace.shared
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.duoSideStrip) private var duoSideStrip

    var body: some View {
        let section = store.section
        let isPlayingBroadcast = broadcasts.channelID != nil
        let showsToday = section == .library && !isMixed && !isPlayingBroadcast
        ZStack {
            if showsToday {
                // Vivid's own channels: today's page, exactly.
                library
            } else {
                GeometryReader { proxy in
                    if proxy.size.width >= LivePage.wideWidth {
                        LiveTouchWidePage(desk: desk, section: section, isEditingOrder: $isEditingOrder, arrival: arrival, place: place)
                    } else {
                        LiveTouchPhonePage(desk: desk, section: section, isEditingOrder: $isEditingOrder, place: place)
                    }
                }
            }
        }
        // Above both layouts, so it follows a fold while it's open.
        .background { LiveTouchPastPresenter() }
        .background { LiveTouchRecordingsPresenter() }
        // Add Playlist, from the end of the sidebar. The new one opens.
        .liveAddPlaylist(isPresented: Bindable(stage).isAddingPlaylist) { stage.model.choose(.playlist(id: $0.id)) }
        .background {
            GeometryReader { proxy in
                let anchor = anchor(proxy, section: section)
                Color.clear
                    .onChange(of: anchor, initial: true) { _, anchor in stage.show(anchor, from: id) }
            }
        }
        .onChange(of: section) { old, new in
            // A playlist's channel plays on into Vivid's own channels, and
            // the page that can speak for both stays until it's left.
            isMixed = new == .library && isPlayingBroadcast
            isEditingOrder = false
            arrival = LiveTouchArrival(count: arrival.count + 1, fromLibrary: old == .library, at: .now)
            // Another section starts at its first row.
            place.reset(to: new)
            // On the way back to Vivid's own channels the now line slides as
            // it does on the way in.
            if new == .library, old != .library { LiveTouchNowLine.slideBack() }
        }
        .onAppear {
            // The last playlist went and another has come since: what was
            // chosen before isn't chosen still.
            if stage.sawNoPlaylists {
                stage.sawNoPlaylists = false
                store.forgetChoice()
            }
            // A playlist can arrive while a channel is being added, which
            // My Channels then shows.
            if desk.sheet == nil { store.openOnPlaylist() }
        }
        .onChange(of: isPlayingBroadcast) { _, playing in
            if playing, section == .library { isMixed = true }
        }
        // Edit Order only moves the viewer's own order. Another device can
        // choose another sort meanwhile, and then no drag would do anything.
        .onChange(of: store.favouriteSort) { _, sort in
            if sort != .custom { isEditingOrder = false }
        }
        // At full screen the sidebar isn't there to be opened by anything.
        .onChange(of: broadcasts.fillsScreen || own.fillsScreen, initial: true) { _, covered in
            stage.isCovered = covered
            if covered { LiveTouchUndoNote.hide() }
        }
        .onAppear { store.pageAppeared() }
        .onDisappear {
            store.pageDisappeared()
            stage.leave(id)
        }
    }

    /// Where the guide is in the window, for the grabber and the edge its
    /// drag starts from. Worked out with the layouts' own rules, so no page
    /// has to be asked.
    private func anchor(_ proxy: GeometryProxy, section: LiveSection) -> LiveTouchSidebarStage.Page {
        let insets = proxy.safeAreaInsets
        let frame = proxy.frame(in: .global)
        let top = frame.minY - insets.top
        let whole = CGSize(width: proxy.size.width + insets.leading + insets.trailing, height: proxy.size.height + insets.top + insets.bottom)
        if proxy.size.width >= LivePage.wideWidth {
            let layout = LiveWideLayout(size: CGSize(width: proxy.size.width, height: whole.height), safeArea: insets)
            let header = LiveTouchWideMetrics.headerHeight(pageWidth: proxy.size.width, typeSize: typeSize)
            return .init(leading: insets.leading, guideTop: top + layout.guideTop, rowsTop: top + layout.guideTop + header, isWide: true)
        }
        let layout = LiveTouchPhoneLayout.page(size: whole, insets: insets, typeSize: typeSize, layoutDirection: layoutDirection,
                                               isEditingOrder: isEditingOrder)
        let showsWords = LiveTouchPhoneLayout.showsWords(in: section, isEditingOrder: isEditingOrder, hasChannels: !ownStore.channels.isEmpty)
        let guideTop = top + layout.guideTop - (showsWords ? 0 : layout.idleRise)
        return .init(leading: insets.leading, guideTop: guideTop, rowsTop: guideTop + LiveTouchPhoneMetrics(page: layout.metrics).headerHeight, isWide: false)
    }
}

/// The now line's slide on the way back to Vivid's own channels. Their
/// guide isn't changed for it: `LiveNowLineMove` draws over whichever guide
/// is on the page, so this only has to find it once it's there.
@MainActor
enum LiveTouchNowLine {
    static func slideBack(tries: Int = 20) {
        guard !UIAccessibility.isReduceMotionEnabled, tries > 0 else { return }
        // The page that's arriving has its guide by the next frame or two.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) {
            guard let canvas = LiveToast.keyWindow.flatMap(canvas(in:)), !canvas.bounds.isEmpty else {
                return slideBack(tries: tries - 1)
            }
            // iPhone's guide has no now line, and no canvas to find.
            let width = (canvas.superview?.bounds.width ?? canvas.bounds.width) + LiveWideLayout.guideLeading
            LiveNowLineMove.play(from: LiveNowLineMove.Place(LiveTouchWideMetrics.playlist(pageWidth: width)), on: canvas)
        }
    }

    private static func canvas(in view: UIView) -> LiveGuideCanvas? {
        if let canvas = view as? LiveGuideCanvas { return canvas.window == nil || canvas.isHidden ? nil : canvas }
        for child in view.subviews {
            if let found = canvas(in: child) { return found }
        }
        return nil
    }
}

/// The wide guide's sizes that the page needs before the guide exists.
enum LiveTouchWideMetrics {
    /// Vivid's own guide at this width and text size, as `LiveWideGuide`
    /// works it out.
    static func own(pageWidth: CGFloat, typeSize: DynamicTypeSize) -> LiveGuideMetrics {
        let metrics = pageWidth < LiveWideLayout.compactWidth ? LiveGuideMetrics.duo(width: pageWidth) : LiveGuideMetrics.pad(width: pageWidth)
        return grown(metrics, typeSize)
    }

    /// A playlist's guide at this width, before larger text grows it.
    static func playlist(pageWidth: CGFloat) -> LivePlaylistGuideMetrics {
        pageWidth < LiveWideLayout.compactWidth ? LivePlaylistGuideMetrics.duo(width: pageWidth) : LivePlaylistGuideMetrics.pad(width: pageWidth)
    }

    static func headerHeight(pageWidth: CGFloat, typeSize: DynamicTypeSize) -> CGFloat {
        own(pageWidth: pageWidth, typeSize: typeSize).headerHeight
    }

    /// Larger text grows the guide by half as much as it grows the words
    /// above it.
    static func growth(_ typeSize: DynamicTypeSize) -> CGFloat {
        let body = VividTextStyle(size: 17)
        let growth = body.scaledSize(for: typeSize) / body.size
        return growth > 1 ? 1 + (growth - 1) / 2 : 1
    }

    private static func grown(_ metrics: LiveGuideMetrics, _ typeSize: DynamicTypeSize) -> LiveGuideMetrics {
        let factor = growth(typeSize)
        guard factor > 1 else { return metrics }
        var metrics = metrics
        metrics.headerHeight = (metrics.headerHeight * factor).rounded()
        metrics.rowHeight = (metrics.rowHeight * factor).rounded()
        return metrics
    }
}
#endif
