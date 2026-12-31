#if os(tvOS)
import Observation
import SwiftUI

/// The playlists' side of Live on Apple TV: the sidebar, and the guide a
/// playlist or Favourites shows in the place of the page's own.
///
/// It is only made once there is a playlist. Vivid's own channels stay on
/// the page's own guide and model, untouched: while the sidebar is open or
/// another section shows, that guide is stood down (`TVLiveModel.standDown`)
/// and what's here has the remote instead.
///
/// A playlist's guide is one focus target, as the page's own is. Where its
/// box sits is plain state here, the rules that move it are
/// `LivePlaylistGuideNavigation`'s, and the drawing is the feed's canvas.
@MainActor
@Observable
final class TVLivePlaylists {
    typealias Focus = LivePlaylistGuideFocus
    typealias Navigation = LivePlaylistGuideNavigation
    typealias Item = LivePlaylistGuideItem

    /// What can take focus on this side of the page.
    enum Target: Hashable {
        case sort
        /// The sidebar's quick refresh.
        case refresh
        case row(LiveSidebarModel.Row.ID)
        /// A playlist's or Favourites' guide: one target, as the page's own.
        case guide
        case menu(TVLivePlaylistMenu.Action)
        /// A row of the VoiceOver list, by channel.
        case list(String)
        /// VoiceOver's way into the sidebar.
        case sidebarButton
    }

    enum Zone: Equatable {
        /// The page's own guide: My Channels, as Live always was.
        case own
        case sidebar
        /// A playlist's or Favourites' guide.
        case guide
        /// A channel's press-and-hold menu, over that guide.
        case menu
    }

    /// What the words above a playlist's guide are about.
    enum Subject: Equatable {
        case none
        /// A channel and what's on it, or one of its later titles.
        case programme(Item, LiveProgramme)
        /// A channel with nothing known to be on, and what to say of it.
        case channel(Item, words: String)
        /// A channel with no guide that's named for an event, which stands
        /// in for one.
        case event(Item, LiveChannelEvent)
        /// A section with no channels in it, and why.
        case message(title: String, words: String)
        case editOrder
    }

    struct Menu: Equatable {
        let item: Item
        /// The row's top on screen, where the menu opens.
        let rowTop: CGFloat
    }

    /// Whether Live has a sidebar at all. It comes with the first playlist
    /// and goes with the last.
    static var isOffered: Bool { !LivePlaylistStore.shared.playlists.isEmpty }

    // MARK: Observed by the page

    private(set) var zone = Zone.own
    private(set) var isSidebarOpen = false
    /// The panel's rows exist: from when it starts to open until it has
    /// closed back into the grabber.
    private(set) var isSidebarMounted = false
    private(set) var subject = Subject.none
    private(set) var menu: Menu?
    private(set) var isEditingOrder = false
    /// The box is on a channel, where Left opens the sidebar.
    private(set) var isOnFirstStop = false
    /// Goes up once a minute, for words that count minutes.
    private(set) var minute = 0
    /// Goes up as a channel moves on to its next title, for the VoiceOver
    /// list.
    private(set) var handovers = 0
    /// Goes up when the section's channels change, for the VoiceOver list.
    private(set) var changes = 0

    // MARK: Not observed

    @ObservationIgnored let sidebar: LiveSidebarModel
    /// The sidebar's row that has the remote, or will as it opens.
    @ObservationIgnored private(set) var sidebarRow = LiveSidebarModel.Row.ID.section(.library)
    // Made the first time a playlist or Favourites is chosen.
    @ObservationIgnored private(set) lazy var feed: LivePlaylistGuideFeed = {
        let feed = LivePlaylistGuideFeed(metrics: .television, mirrored: page.isRightToLeft, store: store, library: library)
        feed.onChange = { [weak self] in self?.guideChanged() }
        feed.canvas.onHandover = { [weak self] _ in
            self?.handovers &+= 1
            self?.guideChanged()
        }
        feed.canvas.titleFor = { TVLiveWords.title($0) }
        return feed
    }()
    @ObservationIgnored private(set) var focus: Focus?
    @ObservationIgnored private var anchor: Date?
    @ObservationIgnored private var edit = LiveEditOrderRemote()
    @ObservationIgnored private var clock: Timer?
    @ObservationIgnored private var lastMinute = -1
    @ObservationIgnored private var hasFeed = false
    @ObservationIgnored private var isWatchingStatus = false
    /// The VoiceOver list's rows on screen, which are the ones that ask
    /// what's on.
    @ObservationIgnored private var listedRows: Set<String> = []
    @ObservationIgnored private var isShowing = false
    /// The top bar has the remote, so the box is away.
    @ObservationIgnored private var hasLeftForTopBar = false
    /// The spoiler settings the guide's words were last drawn with.
    @ObservationIgnored private var drawnSpoilers = ""
    @ObservationIgnored private unowned let page: TVLiveModel
    @ObservationIgnored private let store: LivePlaylistStore
    @ObservationIgnored private lazy var quickRefresh = LiveQuickRefresh(store: store)
    @ObservationIgnored private let library: LiveStore
    @ObservationIgnored private var unmounting: Task<Void, Never>?
    @ObservationIgnored private var insisting: Task<Void, Never>?
    /// The sidebar row focus is still to land on.
    @ObservationIgnored private var pendingRow: LiveSidebarModel.Row.ID?
    /// What has focus on this side, if anything here has.
    @ObservationIgnored private var held: Target?
    /// The row a removed favourite was on.
    @ObservationIgnored private var removedRow: Int?
    /// Up from the first channel.
    @ObservationIgnored var onTopBar: () -> Void = {}
    /// Opens the form that adds a playlist.
    @ObservationIgnored var onAddPlaylist: () -> Void = {}
    /// The time. A test can stand in its own.
    @ObservationIgnored var clockNow: () -> Date = { Date() }
    /// The two players. Tests bring their own.
    @ObservationIgnored var broadcasts = LiveBroadcastPlayback.shared
    @ObservationIgnored var own = LivePlayback.shared
    /// A press on a playlist's channel: the first plays it in the preview,
    /// the second opens it full screen. The player's own rule.
    @ObservationIgnored lazy var pressBroadcast: (LiveBroadcast) -> Void = { [unowned self] in self.broadcasts.press($0) }

    init(page: TVLiveModel, sidebar: LiveSidebarModel? = nil, store: LivePlaylistStore? = nil, library: LiveStore? = nil) {
        self.page = page
        self.sidebar = sidebar ?? LiveSidebarModel(store: store)
        self.store = store ?? .shared
        self.library = library ?? .shared
    }

    /// The section the guide lists.
    var section: LiveSection { sidebar.section }
    private var list: LivePlaylistGuideList { feed.list }
    private var viewport: CGSize { TVLiveModel.canvasFrame.size }
    /// The channel that's on, whichever player has it.
    private var playingID: String? { broadcasts.channelID ?? own.channelID }

    // MARK: Coming and going

    /// The page is showing, or the first playlist has just been added.
    func appeared() {
        page.playlistSide = self
        if !isShowing { store.pageAppeared() }
        isShowing = true
        sidebar.pageAppeared()
        // Live opens on Vivid's own channels at every launch. A section
        // chosen earlier is kept while the app stays open.
        guard section != .library else { return }
        if zone == .own {
            zone = .guide
            page.standDown()
            showSection(from: nil)
            claimFocus()
        } else {
            feed.start(at: clockNow())
            startClock()
            if drawnSpoilers != TVLiveWords.spoilerSettings { redrawWords() }
        }
    }

    /// The page has gone, or the last playlist has.
    func disappeared() {
        if isShowing { store.pageDisappeared() }
        isShowing = false
        unmounting?.cancel()
        insisting?.cancel()
        stopClock()
        if hasFeed { feed.stop() }
        if menu != nil || isEditingOrder { leaveEditOrder(animated: false) }
        menu = nil
        isSidebarOpen = false
        isSidebarMounted = false
        if zone == .sidebar || zone == .menu { zone = section == .library ? .own : .guide }
        if page.playlistSide === self, !Self.isOffered {
            page.playlistSide = nil
            zone = .own
            page.standUp(landing: false)
        }
    }

    /// The store chose another section itself: a playlist was removed, or a
    /// category has gone from it.
    func sectionChanged() {
        guard zone != .own, zone != .sidebar else { return }
        menu = nil
        if isEditingOrder { leaveEditOrder(animated: false) }
        if section == .library {
            leaveGuide()
            zone = .own
            page.standUp(landing: true)
        } else if hasFeed, feed.section != section {
            zone = .guide
            showSection(from: nil)
            claimFocus()
        }
    }

    /// The app came back to the front, perhaps hours later.
    func becameActive() {
        guard clock != nil else { return }
        timePassed()
    }

    /// The time zone, or a 12 or 24-hour clock, changed.
    func clockStyleChanged() {
        guard clock != nil else { return }
        feed.canvas.redrawTimes()
        minute &+= 1
    }

    /// What has the remote on this side, for the page's one focus state.
    func defaultTarget(voiceOver: Bool) -> Target? {
        switch zone {
        case .own: return nil
        case .sidebar: return .row(sidebarRow)
        case .menu: return menu.flatMap { TVLivePlaylistMenu.actions(for: $0.item, in: section, store: store).first?.first }.map(Target.menu) ?? .guide
        case .guide:
            guard voiceOver else { return .guide }
            if let focus { return .list(focus.channelID) }
            return list.playable(from: 0).map { .list(list[$0].id) } ?? .sidebarButton
        }
    }

    // MARK: The sidebar

    /// Left from the guide's first column.
    func openSidebar() {
        guard zone == .own || zone == .guide, !isEditingOrder, page.zone == .guide else { return }
        unmounting?.cancel()
        sidebar.opened()
        sidebarRow = .section(section)
        pendingRow = sidebarRow
        if zone == .guide { feed.canvas.setFocus(nil) }
        zone = .sidebar
        isSidebarMounted = true
        isSidebarOpen = true
        page.standDown()
        claimFocus()
    }

    /// Back, or Right: the guide is as it was.
    func closeSidebar() {
        guard zone == .sidebar else { return }
        shutSidebar()
        if section == .library {
            zone = .own
            page.standUp(landing: false)
        } else {
            zone = .guide
            if let focus { show(focus, animated: true) } else { landIfEmptyHanded() }
            claimFocus()
        }
    }

    /// A press on one of the sidebar's rows: it shows that section and the
    /// panel closes, with the guide changing under it as it goes.
    func choose(_ row: LiveSidebarModel.Row) {
        guard zone == .sidebar else { return }
        guard let wanted = row.section else {
            onAddPlaylist()
            return
        }
        let was = section
        if wanted != was { sidebar.choose(wanted) }
        guard section != was else { return closeSidebar() }
        shutSidebar()
        let old: LiveNowLineMove.Place = was == .library ? .init(page.canvas.metrics) : .init(feed.canvas.metrics)
        if section == .library {
            leaveGuide()
            zone = .own
            page.standUp(landing: true)
            LiveNowLineMove.play(from: old, on: page.canvas)
        } else {
            zone = .guide
            showSection(from: old)
            claimFocus()
        }
    }

    /// The sidebar's quick refresh is under way.
    var isRefreshing: Bool { quickRefresh.isWorking }

    /// The sidebar's refresh button: the store reads every playlist and each
    /// one's guide again, the playlist that's showing first. The panel stays
    /// open and nothing on screen is cleared or moves; a short note says it
    /// has begun and how it ended. A second press while it runs does nothing.
    func refreshEverything() { quickRefresh.start() }

    /// Add Playlist's form added one: it's shown, as if it had been chosen.
    func added(_ playlist: LivePlaylist) {
        guard zone == .sidebar, let row = sidebar.rows.first(where: { $0.section == .playlist(id: playlist.id) }) else { return }
        choose(row)
    }

    /// The form has gone, with or without adding: what the zone owns has
    /// the remote again once the form is off the screen.
    func formClosed() {
        guard zone != .own else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard let self, self.zone != .own, !self.hasItsFocus else { return }
            self.claimFocus()
        }
    }

    /// Focus moved on the page.
    func focusChanged(to target: TVLivePage.Target?) {
        guard case .playlists(let mine)? = target else {
            held = nil
            return
        }
        held = mine
        switch mine {
        case .row(let id) where zone == .sidebar:
            if pendingRow == nil || pendingRow == id {
                pendingRow = nil
                sidebarRow = id
            }
        case .guide:
            guideFocusChanged(true)
        case .list(let id):
            listed(id)
        default:
            break
        }
    }

    /// Hands focus to what this side's zone owns. What takes it has often
    /// only just been made or enabled, and the sidebar's rows have only begun
    /// to open, so it's offered again for a moment until it has it.
    private func claimFocus() {
        page.claimFocusForPlaylists()
        insisting?.cancel()
        insisting = Task { [weak self] in
            for wait in [60, 100, 160, 240] {
                try? await Task.sleep(for: .milliseconds(wait))
                guard !Task.isCancelled, let self, self.zone != .own, !self.hasItsFocus else { break }
                self.page.claimFocusForPlaylists()
            }
            self?.pendingRow = nil
        }
    }

    /// Focus is where the zone wants it.
    private var hasItsFocus: Bool {
        switch (zone, held) {
        case (.own, _): true
        case (.sidebar, .row?), (.sidebar, .sort?), (.sidebar, .refresh?): pendingRow == nil
        case (.guide, .guide?), (.guide, .list?), (.guide, .sidebarButton?): true
        case (.menu, .menu?): true
        default: false
        }
    }

    private func shutSidebar() {
        isSidebarOpen = false
        pendingRow = nil
        insisting?.cancel()
        unmounting?.cancel()
        // Its rows go once it has closed into the grabber.
        unmounting = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled, let self, !self.isSidebarOpen else { return }
            self.isSidebarMounted = false
        }
    }

    // MARK: A playlist's guide

    /// Shows the chosen section from its top, with the box on the channel
    /// that's playing if the section has it, otherwise on the first. `old`
    /// is where the now line stood in the guide it takes over from.
    private func showSection(from old: LiveNowLineMove.Place?) {
        hasFeed = true
        let now = clockNow()
        lastMinute = Int((now.timeIntervalSinceReferenceDate / 60).rounded(.down))
        drawnSpoilers = TVLiveWords.spoilerSettings
        feed.show(section, at: now)
        feed.canvas.tunedChannelID = playingID
        startClock()
        focus = nil
        anchor = nil
        hasLeftForTopBar = false
        changes &+= 1
        land(preferring: playingID, animated: false)
        if let old { LiveNowLineMove.play(from: old, on: feed.canvas) }
    }

    /// The page shows Vivid's own channels again.
    private func leaveGuide() {
        stopClock()
        if hasFeed { feed.stop() }
        focus = nil
        anchor = nil
        if subject != .none { subject = .none }
    }

    private func startClock() {
        clock?.invalidate()
        guard isShowing else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.timePassed() }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        clock = timer
    }

    private func stopClock() {
        clock?.invalidate()
        clock = nil
    }

    /// Once a second: the guide's own tick is a few comparisons.
    func timePassed() {
        let now = clockNow()
        feed.tick(now)
        let minuteNow = Int((now.timeIntervalSinceReferenceDate / 60).rounded(.down))
        if minuteNow != lastMinute {
            lastMinute = minuteNow
            minute &+= 1
            settleFocus()
        } else {
            keepInView()
        }
    }

    private func redrawWords() {
        drawnSpoilers = TVLiveWords.spoilerSettings
        feed.canvas.redrawWords()
    }

    /// The list changed under the guide, a row's titles arrived, or a title
    /// ended: the box stays on something that exists.
    private func guideChanged() {
        guard zone != .own else { return }
        changes &+= 1
        if isEditingOrder, let lifted = edit.lifted, list.index(of: lifted) == nil {
            edit.drop()
            feed.canvas.setEditing(.init(lifted: nil), animated: true)
        }
        if let menu, list.index(of: menu.item.id) == nil { closeMenu() }
        settleFocus()
    }

    private func settleFocus() {
        guard hasFeed, zone != .own else { return }
        // No box: the top bar has the remote, and only the words follow. Or
        // the section had nothing in it, and now may have.
        guard let focus else { return landIfEmptyHanded() }
        guard let settled = Navigation.settle(feed.followed(focus), in: feed.navigation, preferred: nil) else {
            self.focus = nil
            feed.canvas.setFocus(nil)
            return refreshSubject()
        }
        if settled != focus {
            show(settled, animated: true)
        } else {
            keepInView()
            refreshSubject()
        }
    }

    /// Puts the box where a section opens: on `preferred` if it's there,
    /// otherwise on the first channel.
    private func land(preferring preferred: String?, animated: Bool) {
        guard let start = Navigation.settle(nil, in: feed.navigation, preferred: preferred) else {
            focus = nil
            feed.canvas.setFocus(nil)
            return refreshSubject()
        }
        show(start, animated: animated)
    }

    /// A section that had nothing to put the box on may have since.
    private func landIfEmptyHanded() {
        guard hasFeed, focus == nil, !hasLeftForTopBar, zone == .guide else { return refreshSubject() }
        land(preferring: playingID, animated: false)
    }

    /// The box is away while the sidebar or the top bar has the remote.
    private var isBoxAway: Bool { zone == .sidebar || hasLeftForTopBar }

    /// Puts the box on `next` and brings it into view.
    private func show(_ next: Focus, animated: Bool) {
        focus = next
        let canvas = feed.canvas
        var target = Navigation.offset(for: next, from: canvas.offset, in: feed.navigation, metrics: canvas.guide, viewport: viewport)
        // Edit Order is about the channels: the guide stays at now.
        if isEditingOrder { target.x = 0 }
        canvas.setFocus(isBoxAway ? nil : next, animated: animated)
        canvas.setOffset(target, animated: animated)
        refreshSubject()
    }

    /// Keeps the box on screen while nobody presses anything, as the page's
    /// own guide does: a later title comes closer as time passes, and once
    /// it's as near the now line as titles come to rest, the guide moves back
    /// with the clock so the title stays where it is on screen.
    private func keepInView() {
        guard let focus, zone != .own else { return }
        let canvas = feed.canvas, guide = feed.navigation
        var target = Navigation.offset(for: focus, from: canvas.offset, in: guide, metrics: canvas.guide, viewport: viewport)
        // Under an open menu the rows stay put. It closes back onto its row.
        if zone == .menu { target.y = canvas.offset.y }
        if isEditingOrder { target.x = 0 }
        if target.x < canvas.offset.x, let found = guide.later(focus) {
            target.x = max(0, canvas.place(of: found.titles[found.index].start) - canvas.drift - TVLiveGuideNavigation.lead)
        }
        guard abs(target.x - canvas.offset.x) > 0.01 || target.y != canvas.offset.y else { return }
        let rowMoved = target.y != canvas.offset.y
        guard rowMoved || !canvas.isGliding else { return }
        canvas.setOffset(target, animated: rowMoved)
    }

    /// What the box is on, for the words above the guide.
    private func refreshSubject() {
        var next = Subject.none
        var first = false
        if isEditingOrder {
            next = .editOrder
        } else if !hasFeed || zone == .own {
            next = .none
        } else if list.isEmpty || (focus == nil && !hasLeftForTopBar && list.playable(from: 0) == nil) {
            next = emptyWords()
        } else if let focus, let item = list.item(at: focus.row) {
            first = focus.programmeID == nil
            let guide = feed.navigation
            let data = feed.canvas.data(at: focus.row)
            if let found = guide.later(focus) {
                next = .programme(item, found.titles[found.index])
            } else if let current = data?.current(at: guide.now) {
                next = .programme(item, current)
            } else if item.kind == .broadcast, let event = data?.event {
                next = .event(item, event)
            } else {
                next = .channel(item, words: Self.words(for: item, data: data, library: library))
            }
        } else if case .programme = subject {
            // The top bar has the remote: the words stay as they were.
            next = subject
        } else if case .channel = subject {
            next = subject
        } else if case .event = subject {
            next = subject
        }
        if next != subject { subject = next }
        let onFirst = first && !isBoxAway
        if onFirst != isOnFirstStop { isOnFirstStop = onFirst }
    }

    /// What to say of a section with nothing in it: the page's own plain
    /// words for loading, for something that couldn't be read and for
    /// nothing to play.
    private func emptyWords() -> Subject {
        guard let playlist = section.playlistID else {
            return .message(title: String(localized: "No favourites yet", comment: "Live: the Favourites section with no channels in it"),
                            words: String(localized: "Press and hold a channel to add it to Favourites.", comment: "Live: under No favourites yet"))
        }
        watchStatus()
        let status: LiveStore.Status
        switch store.status(of: playlist) {
        case .loading: status = .loading
        case .failed: status = .failed
        case .ready: status = .empty
        }
        return .message(title: sidebar.title(of: section), words: LiveGuideText.message(for: status) ?? "")
    }

    /// An empty section's words follow its playlist: still being read, read,
    /// or couldn't be.
    private func watchStatus() {
        guard !isWatchingStatus, let playlist = section.playlistID else { return }
        isWatchingStatus = true
        withObservationTracking {
            _ = store.status(of: playlist)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.isWatchingStatus = false
                if self.zone != .own, self.focus == nil { self.refreshSubject() }
            }
        }
    }

    /// What to say of a channel with nothing on.
    private static func words(for item: Item, data: LivePlaylistGuideRow?, library: LiveStore) -> String {
        switch item.kind {
        case .own:
            return TVLiveInfoPanel.explanation(for: library.status(item.id))
        case .broadcast, .heading:
            guard data?.state == .listed else { return "" }
            return String(localized: "No guide for this channel.", comment: "Live: said of a playlist's channel when the playlist doesn't say what's on it")
        }
    }

    // MARK: The remote, on a playlist's guide

    /// The guide took the remote.
    func guideFocusChanged(_ focused: Bool) {
        guard focused, zone == .guide, hasFeed else { return }
        if hasLeftForTopBar || focus == nil {
            // Down from the top bar lands on the first channel.
            let fromBar = hasLeftForTopBar
            hasLeftForTopBar = false
            land(preferring: fromBar ? nil : playingID, animated: fromBar)
        } else if let focus, feed.canvas.focus != focus {
            show(focus, animated: false)
        }
    }

    /// The top bar took the remote: the guide's box goes.
    func leftForTopBar() {
        guard zone == .guide, focus != nil, !isEditingOrder else { return }
        hasLeftForTopBar = true
        focus = nil
        anchor = nil
        feed.canvas.setFocus(nil)
        refreshSubject()
    }

    /// VoiceOver's list moved: what's above the guide says what it's on.
    func listed(_ id: String) {
        guard zone == .guide, hasFeed, let row = list.index(of: id, near: focus?.row) else { return }
        let next = Focus.channel(id, row: row)
        guard next != focus else { return }
        hasLeftForTopBar = false
        focus = next
        refreshSubject()
    }

    /// A press on a row of VoiceOver's list.
    func press(listed id: String) {
        listed(id)
        select()
    }

    /// One of a channel's menu rows, as a named action in VoiceOver's list.
    func perform(listed action: TVLivePlaylistMenu.Action, on item: Item) {
        guard zone == .guide else { return }
        switch action {
        case .addToFavourites: TVLivePlaylistMenu.setFavourite(item, true, store: store)
        case .removeFromFavourites: TVLivePlaylistMenu.setFavourite(item, false, store: store)
        case .sortBy: store.setFavouriteSort(store.favouriteSort.next)
        case .editOrder: break
        }
        if section == .favourites { feed.reload(animated: false) }
    }

    /// Favourites' order by a step, for VoiceOver.
    func moveListed(_ id: String, by offset: Int) {
        guard zone == .guide, section == .favourites else { return }
        store.moveFavourite(id, by: offset)
        feed.reload(animated: false)
    }

    /// A row of VoiceOver's list came on screen or left it. The drawn guide
    /// says this itself; the list has to.
    func listRow(_ id: String, isShown: Bool) {
        if isShown { listedRows.insert(id) } else { listedRows.remove(id) }
        guard zone != .own, hasFeed else { return }
        store.guide.show(Array(listedRows))
    }

    /// One press of a direction, or one repeat while it's held.
    func move(_ direction: MoveCommandDirection, repeats: Int = 0) {
        let heading: Navigation.Direction
        switch direction {
        case .up: heading = .up
        case .down: heading = .down
        case .left: heading = page.isRightToLeft ? .right : .left
        case .right: heading = page.isRightToLeft ? .left : .right
        @unknown default: return
        }
        move(heading, repeats: repeats)
    }

    func move(_ direction: Navigation.Direction, repeats: Int = 0) {
        guard zone == .guide, hasFeed else { return }
        if isEditingOrder {
            switch direction {
            case .up: editOrder(.up)
            case .down: editOrder(.down)
            case .left, .right: break
            }
            return
        }
        guard var focus else {
            // Nothing to put the box on: the ways out still work.
            if repeats == 0, direction == .left { openSidebar() }
            if repeats == 0, direction == .up { onTopBar() }
            return
        }
        let guide = feed.navigation
        // Never step from something the clock or the list has since taken
        // away.
        guard let present = Navigation.settle(focus, in: guide) else { return settleFocus() }
        if present != focus {
            show(present, animated: false)
            focus = present
        }
        let step = Navigation.move(direction, from: focus, anchor: anchor, repeats: repeats, in: guide)
        anchor = step.anchor
        switch step.result {
        case .stay: break
        case .topBar: onTopBar()
        case .sidebar: openSidebar()
        case .focus(let next): show(next, animated: true)
        }
    }

    /// A press: the first plays the channel in the preview, the second opens
    /// it full screen.
    func select() {
        guard zone == .guide, hasFeed, !isEditingOrder else { return }
        guard let focus, let item = list.item(at: focus.row) else {
            // A playlist that couldn't be read is tried again, as a channel
            // of Vivid's own is.
            if list.isEmpty, let playlist = section.playlistID, case .failed = store.status(of: playlist) {
                Task { [store] in await store.refresh(playlist) }
            }
            return
        }
        switch item.kind {
        case .heading:
            break
        case .broadcast:
            // Whatever the box is on, a real channel only has what's on now.
            if let channel = store.broadcast(item.id) { pressBroadcast(channel) }
        case .own:
            if library.status(item.id) == .failed {
                library.retry(item.id)
            } else if let found = feed.navigation.later(focus) {
                own.play(found.titles[found.index])
            } else if feed.canvas.data(at: focus.row)?.current(at: feed.canvas.now) != nil {
                own.press(channel: item.id)
            }
        }
        feed.canvas.tunedChannelID = playingID
    }

    /// Back reopens full screen while something plays. With nothing playing
    /// it goes to the top bar.
    func back() {
        guard zone == .guide else { return }
        if isEditingOrder { return editOrder(.back) }
        if reopenFullScreen() { return }
        if own.programme != nil {
            own.expand()
        } else {
            onTopBar()
        }
    }

    func playPause() {
        guard zone == .guide, !isEditingOrder else { return }
        if togglePause() { return }
        if own.programme != nil { own.togglePause() }
    }

    /// What's playing changed, or closed.
    func playbackChanged() {
        if hasFeed { feed.canvas.tunedChannelID = playingID }
    }

    // MARK: Asked by the page's own guide as well

    /// Back while a playlist's channel is in the preview.
    func reopenFullScreen() -> Bool {
        guard broadcasts.channelID != nil else { return false }
        broadcasts.expand()
        return true
    }

    /// Play/Pause while a playlist's channel plays.
    func togglePause() -> Bool {
        guard broadcasts.channelID != nil else { return false }
        broadcasts.togglePause()
        return true
    }

    /// One of Vivid's own channels, from its menu in My Channels.
    func markFavourite(_ channel: LiveChannel) {
        TVLivePlaylistMenu.setFavourite(id: channel.id, name: channel.name, !store.isFavourite(channel.id), store: store)
    }

    // MARK: A channel's menu

    /// Press and hold on a channel or one of its later titles.
    func hold() {
        guard zone == .guide, hasFeed, !isEditingOrder, let focus, let item = list.item(at: focus.row), item.kind != .heading else { return }
        let top = feed.canvas.rowFrame(focus.row).minY + TVLiveModel.canvasFrame.minY
        menu = Menu(item: item, rowTop: top)
        zone = .menu
        claimFocus()
    }

    func closeMenu() {
        guard zone == .menu else { return }
        let wanted = menu?.item.id
        menu = nil
        zone = .guide
        if isEditingOrder {
            claimFocus()
            return
        }
        // Back on its channel, or on the row that took a removed one's place.
        let guide = feed.navigation
        var start = wanted.flatMap { id in list.index(of: id, near: focus?.row).map { Focus.channel(id, row: $0) } }
        if start == nil, let row = removedRow.flatMap({ list.playable(from: min($0, max(0, list.count - 1))) }) {
            start = .channel(list[row].id, row: row)
        }
        removedRow = nil
        if let settled = Navigation.settle(start ?? focus, in: guide) {
            show(settled, animated: true)
        } else {
            focus = nil
            feed.canvas.setFocus(nil)
            refreshSubject()
        }
        claimFocus()
    }

    /// One of a channel's menu rows.
    func perform(_ action: TVLivePlaylistMenu.Action, on item: Item) {
        switch action {
        case .addToFavourites:
            TVLivePlaylistMenu.setFavourite(item, true, store: store)
            closeMenu()
        case .removeFromFavourites:
            if section == .favourites { removedRow = list.index(of: item.id, near: focus?.row) }
            TVLivePlaylistMenu.setFavourite(item, false, store: store)
            if section == .favourites { feed.reload(animated: true) }
            closeMenu()
        case .sortBy:
            // In place: the guide sorts again behind the open menu, and the
            // box stays on the menu's channel.
            store.setFavouriteSort(store.favouriteSort.next)
            feed.reload(animated: true)
            if let row = list.index(of: item.id) {
                focus = .channel(item.id, row: row)
                anchor = nil
                var target = Navigation.offset(for: .channel(item.id, row: row), from: feed.canvas.offset, in: feed.navigation,
                                               metrics: feed.canvas.guide, viewport: viewport)
                target.x = 0
                feed.canvas.setFocus(focus, animated: false)
                feed.canvas.setOffset(target, animated: true)
            }
            feed.canvas.play(.change)
        case .editOrder:
            closeMenu()
            startEditOrder(on: item.id)
        }
    }

    // MARK: Edit Order

    /// Favourites, in the viewer's own order: a press picks a channel up.
    private func startEditOrder(on id: String) {
        guard section == .favourites, zone == .guide, !isEditingOrder else { return }
        // Another sort returns to Custom Order first.
        if store.favouriteSort != .custom {
            store.setFavouriteSort(.custom)
            feed.reload(animated: true)
        }
        guard let row = list.index(of: id) ?? list.playable(from: 0) else { return }
        edit = LiveEditOrderRemote()
        isEditingOrder = true
        anchor = nil
        feed.canvas.setEditing(.init(lifted: nil), animated: true)
        show(.channel(list[row].id, row: row), animated: true)
    }

    private func leaveEditOrder(animated: Bool) {
        guard isEditingOrder else { return }
        isEditingOrder = false
        edit = LiveEditOrderRemote()
        if hasFeed { feed.canvas.setEditing(nil, animated: animated) }
        refreshSubject()
    }

    /// Select going down or coming up, Up, Down or Back while the order is
    /// being edited. One rule covers both ways of moving a channel: see
    /// `LiveEditOrderRemote`.
    func editOrder(_ event: LiveEditOrderRemote.Event) {
        guard isEditingOrder, zone == .guide, let focus else { return }
        let canvas = feed.canvas
        switch edit.handle(event, row: focus.row, id: focus.channelID, count: list.count) {
        case .stay:
            break
        case .pickUp(let id):
            canvas.setEditing(.init(lifted: id), animated: true)
        case .moveBox(let row):
            show(.channel(list[row].id, row: row), animated: true)
        case .carry(let id, let row):
            carry(id, to: row)
        case .putDown:
            canvas.setEditing(.init(lifted: nil), animated: true)
        case .takeHome(let id, let row):
            carry(id, to: row)
            canvas.setEditing(.init(lifted: nil), animated: true)
        case .leave:
            leaveEditOrder(animated: true)
        }
    }

    /// The picked-up channel goes to another row, the row in its way slides
    /// into the place it left, and the box goes with it.
    private func carry(_ id: String, to row: Int) {
        store.moveFavourite(id, to: row)
        feed.reload(animated: true)
        guard let place = list.index(of: id, near: row) else { return }
        show(.channel(id, row: place), animated: true)
    }
}
#endif
