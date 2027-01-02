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
        /// The sidebar's last row.
        case editSidebar
        /// A row of a category's or a playlist's own menu.
        case sidebarMenu(TVLiveSidebarMenu.Action)
        /// Edit Sidebar's list, one target, and its Done.
        case editList
        case editDone
        /// A row of Edit Sidebar's VoiceOver list.
        case editRow(TVLiveSidebarEditing.Row.ID)
        /// A playlist's or Favourites' guide: one target, as the page's own.
        case guide
        case menu(TVLivePlaylistMenu.Action)
        /// Past Programmes: one target, in the guide's place.
        case past
        /// A row of its VoiceOver list.
        case pastRow(TVLivePastList.Row.ID)
        /// A recording, its own menu, and the list while it's empty.
        case recording(LiveRecordingList.Row.ID)
        case recordingAction(TVLiveRecordings.MenuRow)
        case recordingsEmpty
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
        /// One channel's Past Programmes, where that guide was.
        case past
        /// The viewer's recordings, over whichever guide there was.
        case recordings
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
        case event(Item, LiveEvent)
        /// Something that has been on the channel Past Programmes lists.
        case past(Item, TVLivePastList.Subject)
        /// A section with no channels in it, and why.
        case message(title: String, words: String)
        case editOrder
    }

    struct Menu: Equatable {
        let item: Item
        /// The row's top on screen, where the menu opens.
        let rowTop: CGFloat
        /// Its rows, a section at a time.
        let actions: [[TVLivePlaylistMenu.Action]]
        /// Its second step, the viewer's groups.
        var isGroups = false
    }

    /// The sidebar's own menu, over one of its rows.
    struct SidebarMenu: Equatable {
        let row: LiveSidebarModel.Row
        /// The row's top on the screen.
        let rowTop: CGFloat
        let actions: [[TVLiveSidebarMenu.Action]]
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
    /// The sidebar's own menu is open, over the open panel.
    private(set) var sidebarMenu: SidebarMenu?
    /// The panel shows Edit Sidebar in place of its rows.
    private(set) var editing: TVLiveSidebarEditing?
    /// Goes up when `sidebarRow` has to be scrolled to, as focus is going to a
    /// row that may be a long way off.
    private(set) var reveals = 0
    private(set) var subject = Subject.none
    private(set) var menu: Menu?
    /// Past Programmes, while it's open.
    private(set) var past: TVLivePastList?
    /// The list of recordings, which stays open under the sidebar as a section
    /// does, and lit in it.
    private(set) var recordings: TVLiveRecordings?
    /// The sidebar's row that's lit.
    var currentRow: LiveSidebarModel.Row.ID { recordings == nil ? sidebar.currentRow : .recordings }
    private(set) var isEditingOrder = false
    /// The box is on a channel, where Left opens the sidebar.
    private(set) var isOnFirstStop = false
    /// The box is at the end of a list too long for the screen, where another
    /// press of Down goes round to the top.
    private(set) var isAtEnd = false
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
    /// The top of the sidebar's row with focus on the screen, for its menu.
    @ObservationIgnored var sidebarRowTop: CGFloat = 0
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
    @ObservationIgnored private var loop = TVLiveLoop()
    @ObservationIgnored private var edit = LiveEditOrderRemote()
    /// The favourites' order as this device last left it, while one is picked
    /// up. Any other order came from somewhere else.
    @ObservationIgnored private var liftedOrder: [String]?
    @ObservationIgnored private var clock: Timer?
    @ObservationIgnored private var lastMinute = -1
    @ObservationIgnored private var hasFeed = false
    /// The playlist whose status is watched for an empty section's words,
    /// and which watch it is.
    @ObservationIgnored private var watchedStatus: String?
    @ObservationIgnored private var statusWatch = 0
    /// The programme whose description is still awaited, and which watch
    /// that is.
    @ObservationIgnored private var awaitedDescription: String?
    @ObservationIgnored private var descriptionWatch = 0
    /// The VoiceOver list's rows on screen, which are the ones that ask
    /// what's on.
    @ObservationIgnored private var listedRows: Set<String> = []
    @ObservationIgnored private var isShowing = false
    /// The top bar has the remote, so the box is away.
    @ObservationIgnored private var hasLeftForTopBar = false
    /// The channel the box was on when it did.
    @ObservationIgnored private var leftChannel: String?
    /// The spoiler settings the guide's words were last drawn with.
    @ObservationIgnored private var drawnSpoilers = ""
    @ObservationIgnored private var isWatchingSpoilers = false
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
    /// The row a removed favourite or a hidden channel was on.
    @ObservationIgnored private var removedRow: Int?
    /// Up from the first channel.
    @ObservationIgnored var onTopBar: () -> Void = {}
    /// Opens the form that adds a playlist.
    @ObservationIgnored var onAddPlaylist: () -> Void = {}
    /// Says something was hidden. A test can listen instead.
    @ObservationIgnored var say: (String) -> Void = { LiveToast.show($0) }
    /// The time. A test can stand in its own.
    @ObservationIgnored var clockNow: () -> Date = { Date() }
    /// The two players. Tests bring their own.
    @ObservationIgnored var broadcasts = LiveBroadcastPlayback.shared
    @ObservationIgnored var own = LivePlayback.shared
    /// A press on a playlist's channel: the first plays it in the preview,
    /// the second opens it full screen. The player's own rule.
    @ObservationIgnored lazy var pressBroadcast: (LiveBroadcast) -> Void = { [unowned self] in self.broadcasts.press($0) }
    /// A press on a past programme, which goes by the same rule.
    @ObservationIgnored lazy var pressPast: (LivePastProgramme, TVLivePastList) -> Void = { [unowned self] in
        self.broadcasts.press($0, among: $1.programmes, on: $1.channel)
    }

    init(page: TVLiveModel, sidebar: LiveSidebarModel? = nil, store: LivePlaylistStore? = nil, library: LiveStore? = nil) {
        self.page = page
        self.sidebar = sidebar ?? LiveSidebarModel(store: store)
        self.store = store ?? .shared
        self.library = library ?? .shared
    }

    /// The section the guide lists.
    var section: LiveSection { sidebar.section }
    /// VoiceOver's row in place of channels when a playlist couldn't be read.
    static let retryRow = "retry"
    /// Nothing is listed because the section's playlist couldn't be read: a
    /// press reads it again (`select()`). Read in a view, it follows the
    /// playlist's status.
    var canRetry: Bool {
        guard hasFeed, list.isEmpty, let playlist = section.playlistID, case .failed = store.status(of: playlist) else { return false }
        return true
    }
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
        // Live opens on Vivid's own channels at every launch, or on the
        // first playlist while there are none. A section chosen earlier is
        // kept while the app stays open. Someone who is adding a channel
        // stays where they are.
        if page.zone == .guide { store.openOnPlaylist() }
        let wanted = store.wantedChannel.flatMap { $0.section == section ? $0.channelID : nil }
        store.wantedChannel = nil
        // Back from a recording in the player: its list is as it was, unless
        // the last of them has gone.
        // A channel chosen in Search is what's wanted now.
        if recordings != nil {
            if wanted == nil, LiveRecordings.shared.isOffered {
                zone = .recordings
                page.standDown()
                // The guide under it goes on, for when it's back.
                if section != .library, hasFeed, feed.section == section { resume() }
                return claimFocus()
            }
            recordings = nil
            if zone == .recordings {
                zone = .own
                if section == .library { page.standUp(landing: false) }
            }
        }
        guard section != .library else { return }
        if zone == .own {
            zone = .guide
            page.standDown()
            // Another tab was open, and this is a new page: the box is back
            // on the channel it was on.
            showSection(from: nil, on: store.leftOn.flatMap { $0.section == section ? $0.channelID : nil }, wanted: wanted)
            claimFocus()
        } else if hasFeed, feed.section != section {
            // The store chose another section while the page was away: a
            // category had gone from its playlist, or a channel was chosen in
            // Search.
            showSection(from: nil, wanted: wanted)
        } else {
            // The box goes to it and not back to where it was left.
            if hasFeed, let wanted, zone == .guide, let row = list.index(of: wanted, near: nil) {
                hasLeftForTopBar = false
                show(.channel(wanted, row: row), animated: false)
            }
            resume()
        }
    }

    /// The guide's clock and its titles go on from where the page left them.
    private func resume() {
        feed.start(at: clockNow())
        startClock()
        if drawnSpoilers != TVLiveWords.spoilerSettings { redrawWords() }
        watchSpoilers()
    }

    /// The page has gone, or the last playlist has.
    func disappeared() {
        if isShowing { store.pageDisappeared() }
        isShowing = false
        rememberPlace()
        unmounting?.cancel()
        insisting?.cancel()
        stopClock()
        if hasFeed { feed.stop() }
        if menu != nil || isEditingOrder { leaveEditOrder(animated: false) }
        menu = nil
        dropPast()
        endSidebarLayers()
        isSidebarOpen = false
        isSidebarMounted = false
        if zone == .sidebar || zone == .menu || zone == .past { zone = section == .library ? .own : .guide }
        // The sidebar stood the page's own guide down as it opened over My
        // Channels. Whatever took this away while it was open, a form's cover
        // included, that guide has the remote again when the page is back.
        if zone == .own { page.standUp(landing: false) }
        // The last playlist has gone: what was chosen, Favourites too, isn't
        // still chosen when another is added.
        sidebar.pageAppeared()
        // By this side's own store, which is the app's unless a test brought
        // another.
        if page.playlistSide === self, store.playlists.isEmpty {
            page.playlistSide = nil
            zone = .own
            page.standUp(landing: false)
        }
    }

    /// The store chose another section itself: a playlist was removed, or a
    /// category has gone from it.
    func sectionChanged() {
        guard zone != .own, zone != .sidebar, zone != .recordings else { return }
        // A first press of Back was for the guide that was here.
        page.dropFirstBack()
        menu = nil
        if zone == .past {
            dropPast()
            zone = .guide
            claimFocus()
        }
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
        past?.refresh()
    }

    /// The time zone, or a 12 or 24-hour clock, changed.
    func clockStyleChanged() {
        guard clock != nil else { return }
        feed.canvas.redrawTimes()
        past?.redraw()
        minute &+= 1
    }

    /// What has the remote on this side, for the page's one focus state.
    func defaultTarget(voiceOver: Bool) -> Target? {
        switch zone {
        case .own: return nil
        case .sidebar:
            if let editing {
                if voiceOver, let row = editing.boxID { return .editRow(row) }
                return editing.isOnDone ? .editDone : .editList
            }
            if let sidebarMenu { return sidebarMenu.actions.first?.first.map(Target.sidebarMenu) }
            return .row(sidebarRow)
        case .menu: return menu?.actions.first?.first.map(Target.menu) ?? .guide
        case .past: return voiceOver ? past.map { .pastRow($0.boxID) } : .past
        case .recordings:
            guard let recordings else { return nil }
            if let menu = recordings.menu { return TVLiveRecordings.rows(for: menu.row).first?.first.map(Target.recordingAction) }
            return recordings.box.map(Target.recording) ?? .recordingsEmpty
        case .guide:
            guard voiceOver else { return .guide }
            if let focus { return .list(focus.channelID) }
            if hasLeftForTopBar, let leftChannel, let row = list.index(of: leftChannel, near: nil), !list.isHeading(row) { return .list(leftChannel) }
            return list.playable(from: 0).map { .list(list[$0].id) } ?? (canRetry ? .list(Self.retryRow) : .sidebarButton)
        }
    }

    // MARK: The sidebar

    /// Left from the guide's first column.
    func openSidebar() {
        guard zone == .own || zone == .guide || zone == .recordings, !isEditingOrder, page.zone == .guide else { return }
        unmounting?.cancel()
        endSidebarLayers()
        sidebar.opened()
        sidebarRow = currentRow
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
        guard zone == .sidebar, sidebarMenu == nil, editing == nil else { return }
        shutSidebar()
        if recordings != nil {
            zone = .recordings
            return claimFocus()
        }
        returnToGuide()
    }

    /// The guide has the remote again, whichever it is.
    private func returnToGuide() {
        // The store may have chosen another section while the panel was
        // open, which `sectionChanged` leaves for here: a category that has
        // gone from its playlist, or a playlist that was removed. The guide
        // shows the section there is now, never the one it had.
        if section == .library {
            let hadGuide = hasFeed && feed.isRunning
            if hadGuide { leaveGuide() }
            zone = .own
            page.standUp(landing: hadGuide)
        } else {
            zone = .guide
            if !hasFeed || feed.section != section {
                showSection(from: nil)
            } else if let focus {
                show(focus, animated: true)
            } else {
                landIfEmptyHanded()
            }
            claimFocus()
        }
    }

    /// A press on one of the sidebar's rows: it shows that section and the
    /// panel closes, with the guide changing under it as it goes.
    func choose(_ row: LiveSidebarModel.Row) {
        guard zone == .sidebar, sidebarMenu == nil else { return }
        if row.id == .recordings { return openRecordings() }
        guard let wanted = row.section else {
            onAddPlaylist()
            return
        }
        // A playlist's name opens and closes it, and keeps the remote.
        if case .playlist(let id) = wanted { return Self.sliding { sidebar.toggle(id) } }
        show(wanted)
    }

    /// Shows a section and closes the panel.
    private func show(_ wanted: LiveSection) {
        let was = section
        recordings = nil
        // Said again, it's still what the viewer chose, for the next time the
        // page opens.
        sidebar.choose(wanted)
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

    // MARK: Recordings

    /// Chosen in the sidebar: the list goes over whichever guide there is.
    private func openRecordings() {
        shutSidebar()
        if recordings == nil { recordings = TVLiveRecordings() }
        zone = .recordings
        claimFocus()
        let all = LiveRecordings.shared
        for playlist in all.playlists { Task { await all.read(playlist.id) } }
    }

    /// Back: the guide as it was.
    func closeRecordings() {
        guard zone == .recordings else { return }
        recordings = nil
        returnToGuide()
    }

    /// The last playlist that had any isn't connected any more.
    func recordingsGone() {
        if zone == .recordings { closeRecordings() } else { recordings = nil }
    }

    /// The row with the remote has gone, or its menu has opened or closed.
    func recordingsChanged() {
        if zone == .recordings { claimFocus() }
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
        let wanted = LiveSection.playlist(id: playlist.id)
        if zone == .sidebar { return show(wanted) }
        // Added from the sidebar over Recordings: the new one is what shows.
        recordings = nil
        if zone == .recordings { zone = section == .library ? .own : .guide }
        // The form's cover took the page away, and the open sidebar with it:
        // the new playlist is shown all the same.
        guard zone == .own || zone == .guide else { return }
        let was = section
        sidebar.choose(wanted)
        guard section != was else { return }
        if isEditingOrder { leaveEditOrder(animated: false) }
        if zone == .own { page.standDown() }
        zone = .guide
        showSection(from: nil)
        claimFocus()
    }

    /// The form has gone, with or without adding: what the zone owns has
    /// the remote again once the form is off the screen.
    func formClosed() {
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard let self else { return }
            // My Channels is showing with the sidebar shut, which only
            // happens here if the form's cover took the page away while the
            // sidebar was open: the page's own guide takes the remote.
            guard self.zone != .own else { return self.page.claimFocusForPlaylists() }
            guard !self.hasItsFocus else { return }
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
        case .editRow(let id):
            editing?.listed(id)
        case .editDone:
            editing?.listedDone()
        case .guide:
            guideFocusChanged(true)
        case .list(let id):
            listed(id)
        case .pastRow(let id):
            past?.listed(id)
        case .recording(let id):
            recordings?.listed(id)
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
        case (.sidebar, .editList?): editing?.isOnDone == false
        case (.sidebar, .editDone?): editing?.isOnDone == true
        case (.sidebar, .editRow?): editing != nil
        case (.sidebar, .sidebarMenu?): sidebarMenu != nil
        case (.sidebar, .row?), (.sidebar, .sort?), (.sidebar, .refresh?), (.sidebar, .editSidebar?):
            pendingRow == nil && editing == nil && sidebarMenu == nil
        case (.guide, .guide?), (.guide, .list?), (.guide, .sidebarButton?): true
        case (.menu, .menu?): true
        case (.past, .past?), (.past, .pastRow?): true
        case (.recordings, .recordingAction?): recordings?.menu != nil
        case (.recordings, .recording(let id)?): recordings?.menu == nil && recordings?.box == id
        case (.recordings, .recordingsEmpty?): recordings?.box == nil
        default: false
        }
    }

    private func shutSidebar() {
        endSidebarLayers()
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

    // MARK: Hiding and moving

    /// Press and hold on one of the sidebar's rows. My Channels, Favourites
    /// and Add Playlist have no menu.
    func holdSidebar(_ row: LiveSidebarModel.Row) {
        guard zone == .sidebar, isSidebarOpen, sidebarMenu == nil, editing == nil else { return }
        let actions = TVLiveSidebarMenu.actions(for: row, in: sidebar)
        guard !actions.isEmpty else { return }
        sidebarRow = row.id
        pendingRow = nil
        sidebarMenu = SidebarMenu(row: row, rowTop: sidebarRowTop, actions: actions)
        claimFocus()
    }

    /// Back or Left: the sidebar is as it was, on the menu's row.
    func closeSidebarMenu() {
        guard let menu = sidebarMenu else { return }
        sidebarMenu = nil
        land(on: menu.row.id)
    }

    /// One of the menu's rows, or the same as a named action for VoiceOver.
    func perform(_ action: TVLiveSidebarMenu.Action, on row: LiveSidebarModel.Row) {
        guard zone == .sidebar, editing == nil, let section = row.section else { return }
        sidebarMenu = nil
        guard sidebar.isStill(section, row.unchangingTitle) else { return land(on: row.id) }
        let before = sidebar.rows
        switch action {
        case .pin: Self.sliding { sidebar.pin(section) }
        case .unpin: Self.sliding { sidebar.unpin(section) }
        case .moveToTop: Self.sliding { sidebar.moveToTop(section) }
        case .moveUp: Self.sliding { sidebar.move(section, by: -1) }
        case .moveDown: Self.sliding { sidebar.move(section, by: 1) }
        case .edit: return startEditing(on: section)
        case .renameGroup:
            land(on: row.id)
            guard case .channelGroup(let id) = section else { return }
            return LiveGroups.askToRename(id, store: store, saving: { Self.sliding($0) }, ended: { [weak self] in
                // Another device can have deleted it meanwhile.
                if let self, zone == .sidebar, editing == nil { land(on: heir(of: row.id, from: before, to: sidebar.rows)) }
            })
        case .deleteGroup:
            land(on: row.id)
            guard case .channelGroup(let id) = section else { return }
            return LiveGroups.askToDelete(id, store: store, deleting: { Self.sliding($0) }, ended: { [weak self] in
                guard let self, zone == .sidebar, editing == nil else { return }
                showOpenSection()
                land(on: heir(of: row.id, from: before, to: sidebar.rows))
            })
        case .rename:
            land(on: row.id)
            return LiveRename.ask(sidebar.renaming(section), saving: { Self.sliding($0) }, ended: { [weak self] in
                // Under A to Z it has gone to its new place, and the remote
                // with it.
                if let self, zone == .sidebar, editing == nil { land(on: row.id) }
            })
        case .hide:
            if let hidden = Self.sliding({ sidebar.hide(section) }) {
                say(TVLiveSidebarMenu.hiddenWords(category: hidden.name))
                showOpenSection()
            } else if sidebar.isListed(section) {
                say(LiveSidebarModel.noRoom)
            }
        }
        land(on: heir(of: row.id, from: before, to: sidebar.rows))
    }

    /// The sidebar's rows changed while they show. If the one with focus has
    /// gone, as when another device hides it, focus goes to the row that took
    /// its place, and a menu over one that has gone closes.
    func sidebarChanged(from old: [LiveSidebarModel.Row], to new: [LiveSidebarModel.Row]) {
        guard zone == .sidebar, editing == nil, !new.isEmpty else { return }
        let isMenuOver = sidebarMenu.map { menu in !new.contains { $0.id == menu.row.id } } ?? false
        if isMenuOver { sidebarMenu = nil }
        // A row that has moved elsewhere can go other ways now.
        if let menu = sidebarMenu, let row = new.first(where: { $0.id == menu.row.id }) {
            let actions = TVLiveSidebarMenu.actions(for: row, in: sidebar)
            if actions != menu.actions {
                sidebarMenu = SidebarMenu(row: row, rowTop: menu.rowTop, actions: actions)
                if case .sidebarMenu(let action)? = held, !actions.joined().contains(action) { claimFocus() }
            }
        }
        guard !new.contains(where: { $0.id == sidebarRow }) else { return }
        let next = heir(of: sidebarRow, from: old, to: new), wasOn = held
        guard isMenuOver || wasOn == nil || wasOn == .row(sidebarRow) else {
            // Sort or another control has focus, and keeps it.
            sidebarRow = next
            return
        }
        land(on: next)
    }

    /// The panel's list becomes Edit Sidebar, with the box on a section's row
    /// or on the first category.
    func startEditing(on section: LiveSection? = nil) {
        guard zone == .sidebar, isSidebarOpen, editing == nil else { return }
        sidebarMenu = nil
        pendingRow = nil
        let editing = TVLiveSidebarEditing(sidebar: sidebar, isRightToLeft: page.isRightToLeft, on: section)
        editing.onFocus = { [weak self] in self?.claimFocus() }
        editing.onHidden = { [weak self] in self?.showOpenSection() }
        editing.onLeave = { [weak self] in self?.endEditing() }
        editing.onRefused = { [weak self] in self?.say(LiveSidebarModel.noRoom) }
        self.editing = editing
        claimFocus()
    }

    /// Done, or Back with nothing picked up: the sidebar's rows again, on the
    /// one the box was on if it still shows, otherwise on the current section.
    func endEditing() {
        guard let editing else { return }
        editing.settle()
        let box = editing.boxID?.section
        editing.finish()
        self.editing = nil
        let rows = sidebar.rows
        land(on: rows.first { $0.section != nil && $0.section == box }?.id ?? sidebar.currentRow)
    }

    /// The panel is closing or gone, so nothing in it is left open. A category
    /// that was picked up is as it was.
    private func endSidebarLayers() {
        editing?.finish()
        editing = nil
        sidebarMenu = nil
    }

    /// Puts focus on one of the sidebar's rows, wherever in the list it is.
    private func land(on row: LiveSidebarModel.Row.ID) {
        sidebarRow = row
        pendingRow = row
        reveals &+= 1
        claimFocus()
    }

    private func heir(of row: LiveSidebarModel.Row.ID, from old: [LiveSidebarModel.Row], to new: [LiveSidebarModel.Row]) -> LiveSidebarModel.Row.ID {
        let ids = Set(new.map(\.id))
        if ids.contains(row) { return row }
        return old.firstIndex { $0.id == row }.flatMap { TVLiveSidebarEditing.heir(of: $0, in: old.map { ($0.id, $0.isCategory || $0.isPinned) }, among: ids) }
            ?? sidebar.currentRow
    }

    /// The category that was open has been hidden, so the store shows another
    /// instead: the guide under the panel does too.
    private func showOpenSection() {
        guard zone == .sidebar, hasFeed, section != .library, feed.section != section else { return }
        showSection(from: nil)
    }

    /// Rows slide to their new places.
    @discardableResult
    private static func sliding<Result>(_ change: () -> Result) -> Result {
        withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : .timingCurve(0.22, 0.8, 0.24, 1, duration: 0.3), change)
    }

    // MARK: A playlist's guide

    /// Shows the chosen section from its top, with the box on the channel
    /// that's playing if the section has it, otherwise on the first. `old`
    /// is where the now line stood in the guide it takes over from.
    private func showSection(from old: LiveNowLineMove.Place?, on channelID: String? = nil, wanted: String? = nil) {
        hasFeed = true
        let now = clockNow()
        lastMinute = Int((now.timeIntervalSinceReferenceDate / 60).rounded(.down))
        drawnSpoilers = TVLiveWords.spoilerSettings
        watchSpoilers()
        feed.show(section, at: now)
        feed.canvas.tunedChannelID = playingID
        startClock()
        focus = nil
        anchor = nil
        hasLeftForTopBar = false
        changes &+= 1
        land(preferring: wanted ?? playingID ?? channelID, animated: false)
        if let old { LiveNowLineMove.play(from: old, on: feed.canvas) }
        relist()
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
        lookAfterPast()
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

    /// Hide Episode Spoilers changed, in Settings or from another device,
    /// while a playlist's guide or Favourites shows: its words are drawn
    /// again, as the page's own guide draws its own. While it doesn't show,
    /// `appeared` and `showSection` catch up and set this again.
    private func watchSpoilers() {
        guard !isWatchingSpoilers else { return }
        isWatchingSpoilers = true
        withObservationTracking {
            _ = TVLiveWords.spoilerSettings
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.isWatchingSpoilers = false
                guard self.hasFeed, self.clock != nil else { return }
                if self.drawnSpoilers != TVLiveWords.spoilerSettings { self.redrawWords() }
                self.watchSpoilers()
            }
        }
    }

    /// The list changed under the guide, a row's titles arrived, or a title
    /// ended: the box stays on something that exists.
    private func guideChanged() {
        guard zone != .own else { return }
        changes &+= 1
        endLiftIfChangedElsewhere()
        if isEditingOrder, let lifted = edit.lifted, list.index(of: lifted) == nil {
            edit.drop()
            liftedOrder = nil
            feed.canvas.setEditing(.init(lifted: nil), animated: true)
        }
        // Another device took the last favourite away or chose another sort:
        // there's no order left to edit, so editing ends by itself.
        if isEditingOrder, section != .favourites || store.favouriteSort != .custom || list.playable(from: 0) == nil {
            leaveEditOrder(animated: true)
        }
        if let menu, list.index(of: menu.item.id) == nil { closeMenu() }
        lookAfterPast()
        settleFocus()
        relist()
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

    /// The box is away while the sidebar, Past Programmes or the top bar has
    /// the remote.
    private var isBoxAway: Bool { zone == .sidebar || zone == .past || hasLeftForTopBar }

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
        if zone == .past, let past {
            next = .past(past.item, past.subject)
        } else if isEditingOrder {
            next = .editOrder
        } else if !hasFeed || zone == .own {
            next = .none
        } else if list.isEmpty || (focus == nil && !hasLeftForTopBar && list.playable(from: 0) == nil) {
            next = emptyWords()
        } else if let focus, let item = list.item(at: focus.row) {
            first = focus.programmeID == nil
            let guide = feed.navigation
            let data = feed.canvas.data(at: focus.row)
            next = words(for: item, data: data, showing: guide.later(focus).map { $0.titles[$0.index] } ?? data?.current(at: guide.now))
        } else if case .programme(let item, let programme) = subject {
            // The top bar has the remote: the words stay as they were, until
            // their programme is over and what the channel has on now takes
            // its place. A later title is left until it has been on.
            next = subject
            let now = feed.canvas.now
            if programme.start <= now, let row = list.index(of: item.id), let data = feed.canvas.data(at: row),
               data.current(at: now)?.id != programme.id {
                next = words(for: item, data: data, showing: data.current(at: now))
            }
        } else if case .channel = subject {
            next = subject
        } else if case .event(let item, _) = subject {
            // The same event, or the one the channel has since.
            next = subject
            if let row = list.index(of: item.id), let data = feed.canvas.data(at: row), data.state == .listed {
                // As the list has it now, with the logo it has now.
                next = words(for: list.item(at: row) ?? item, data: data, showing: data.current(at: feed.canvas.now))
            }
        }
        if case .programme(let item, let programme) = next, item.kind == .broadcast {
            next = .programme(item, described(programme))
        } else if case .event(let item, var event) = next, event.overview == nil, let start = event.start, [.live, .upcoming].contains(event.stage(at: Date())),
                  let programme = store.guide.programme(item.id, at: start), programme.eventChannel != nil, programme.title.title == event.title {
            event.overview = described(programme).title.overview
            next = .event(item, event)
        } else {
            awaitedDescription = nil
        }
        if next != subject { subject = next }
        let onFirst = first && !isBoxAway
        if onFirst != isOnFirstStop { isOnFirstStop = onFirst }
        let atEnd = !isBoxAway && !isEditingOrder && focus.map { Navigation.isAtEnd($0, in: list, metrics: feed.canvas.guide, viewport: viewport) } == true
        if atEnd != isAtEnd { isAtEnd = atEnd }
    }

    /// A playlist's programme as its guide has it now. A whole guide brings
    /// descriptions in a moment after the titles and draws nothing again for
    /// them, so the drawn row's copy can be without one: while it is, the
    /// guide is watched and the words above follow when it arrives.
    private func described(_ programme: LiveProgramme) -> LiveProgramme {
        if let overview = programme.title.overview, !overview.isEmpty {
            awaitedDescription = nil
            return programme
        }
        let store = store
        let read = { store.guide.programmes(programme.channelID, from: programme.start, to: programme.end).first { $0.id == programme.id } }
        // One watch for the programme the box is on, set again once it has
        // gone off.
        guard awaitedDescription != programme.id else { return read() ?? programme }
        awaitedDescription = programme.id
        descriptionWatch &+= 1
        let watch = descriptionWatch
        let fresh = withObservationTracking {
            read()
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.descriptionWatch == watch else { return }
                self.awaitedDescription = nil
                if self.zone != .own, self.hasFeed { self.refreshSubject() }
            }
        }
        return fresh ?? programme
    }

    /// Over the words of a section with nothing in it.
    var emptySymbol: String {
        switch section {
        case .favourites: "heart"
        case .channelGroup: LiveSidebarModel.groupSymbol
        case .library, .playlist, .group: LiveSidebarModel.librarySymbol
        }
    }

    /// What to say of a section with nothing in it: the page's own plain
    /// words for loading, for something that couldn't be read and for
    /// nothing to play.
    private func emptyWords() -> Subject {
        if case .channelGroup = section { return .message(title: LiveGroups.emptyTitle, words: LiveGroups.emptyWords) }
        guard let playlist = section.playlistID else {
            return .message(title: String(localized: "No favourites yet", comment: "Live: the Favourites section with no channels in it"),
                            words: String(localized: "Press and hold a channel to add it to Favourites.", comment: "Live: under No favourites yet"))
        }
        watchStatus()
        if isEverythingHidden {
            return .message(title: sidebar.title(of: section),
                            words: String(localized: "Every channel here is hidden.", comment: "Live: a playlist or category whose channels have all been hidden"))
        }
        let status: LiveStore.Status
        switch store.status(of: playlist) {
        case .loading: status = .loading
        case .failed: status = .failed
        case .ready: status = .empty
        }
        return .message(title: sidebar.title(of: section), words: LiveGuideText.message(for: status) ?? "")
    }

    /// Nothing is left to play here because it's all hidden. A line such as
    /// "##### SPORT #####" can still be there.
    private var isEverythingHidden: Bool {
        store.isEverythingHidden(in: section, headingsAside: true)
    }

    /// An empty section's words follow its playlist: still being read, read,
    /// or couldn't be.
    private func watchStatus() {
        guard let playlist = section.playlistID, watchedStatus != playlist else { return }
        // Another playlist's watch, if one is still set, is let pass when it
        // goes off: this section's words follow this section's playlist.
        watchedStatus = playlist
        statusWatch &+= 1
        let watch = statusWatch
        withObservationTracking {
            _ = store.status(of: playlist)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.statusWatch == watch else { return }
                self.watchedStatus = nil
                if self.zone != .own, self.focus == nil { self.refreshSubject() }
            }
        }
    }

    /// What to say of a channel with nothing on.
    /// A channel and what's on it, or a later title, or the event in its
    /// name.
    private func words(for item: Item, data: LivePlaylistGuideRow?, showing programme: LiveProgramme?) -> Subject {
        if item.kind == .broadcast, let event = data?.event { return .event(item, event) }
        if let programme { return .programme(item, programme) }
        return .channel(item, words: Self.words(for: item, data: data, library: library))
    }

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
            // Down from the top bar lands on the channel it was reached
            // from.
            let fromBar = hasLeftForTopBar
            hasLeftForTopBar = false
            land(preferring: fromBar ? leftChannel : playingID, animated: fromBar)
        } else if let focus, feed.canvas.focus != focus {
            show(focus, animated: false)
        }
    }

    /// Notes the channel the box is on. Leaving Live goes through the top
    /// bar, which takes the box away before the page goes.
    private func rememberPlace() {
        if let focus, section != .library { store.leftOn = (section, focus.channelID) }
    }

    /// The top bar took the remote: the guide's box goes.
    func leftForTopBar() {
        guard zone == .guide, let focus, !isEditingOrder else { return }
        hasLeftForTopBar = true
        leftChannel = focus.channelID
        rememberPlace()
        self.focus = nil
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
        case .addToMultiview: addToMultiview(item)
        case .startOver: startOver(item)
        case .backToLive: backToLive(item)
        case .pastProgrammes: openPast(item)
        case .addToFavourites: TVLivePlaylistMenu.setFavourite(item, true, store: store)
        case .removeFromFavourites: TVLivePlaylistMenu.setFavourite(item, false, store: store)
        case .rename:
            return LiveRename.ask(store.renaming(channel: item.id), ended: { [weak self] in
                guard let self, zone == .guide, hasFeed else { return }
                if section.isPicked { feed.reload(animated: false) }
                claimFocus()
            })
        case .addToGroup, .removeFromGroup, .group: group(action, item)
        case .newGroup:
            return LiveGroups.askForNew(with: item.id, name: item.name, store: store, ended: { [weak self] in
                if let self, zone == .guide { claimFocus() }
            })
        case .hideChannel:
            hide(item)
            // Its row has gone from under VoiceOver.
            feed.reload(animated: false)
            return claimFocus()
        case .sortBy: store.setFavouriteSort(store.favouriteSort.next)
        case .editOrder: break
        case .recording(let offer): offer.perform()
        }
        guard section.isPicked else { return }
        feed.reload(animated: false)
        // Its row has gone from under VoiceOver.
        if list.index(of: item.id, near: nil) == nil { claimFocus() }
    }

    /// The same rows for VoiceOver, which has no second step: the groups are
    /// in Add to Group's place.
    func spokenActions(for item: Item) -> [TVLivePlaylistMenu.Action] {
        actions(for: item).joined().flatMap { action in
            if action == .addToGroup { return Array(TVLiveGroupMenu.actions(for: item.id, in: store).joined()) }
            if case .recording(let offer) = action, let lengths = offer.lengths { return lengths.map { .recording($0) } }
            return [action]
        }
    }

    /// Add to Group's rows for a channel, as the groups are now.
    func groupActions(for item: Item) -> [[TVLivePlaylistMenu.Action]] { TVLiveGroupMenu.actions(for: item.id, in: store) }

    /// Puts a channel in a group or takes it out.
    private func group(_ action: TVLivePlaylistMenu.Action, _ item: Item) {
        switch action {
        case .group(let group, let isIn): LiveGroups.set(item.id, name: item.name, in: group, !isIn, store: store)
        case .removeFromGroup:
            if case .channelGroup(let id) = section, let group = store.channelGroup(id) { LiveGroups.set(item.id, name: item.name, in: group, false, store: store) }
        default: break
        }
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

    /// The drawn guide tells the store which channels it shows whenever its
    /// rows change, another section's included, and under VoiceOver it isn't
    /// on screen: the list's rows are. A row that stays through the change
    /// doesn't appear again to say so, so they're all said again here.
    private func relist() {
        guard !listedRows.isEmpty, zone != .own, hasFeed else { return }
        store.guide.show(Array(listedRows))
    }

    /// VoiceOver came on or went off. Its list stands in for the drawn guide
    /// and has no Edit Order, so that ends as it comes on, as does an open
    /// menu that could begin it, and the channel the box was on has the
    /// remote.
    func voiceOverChanged(_ isOn: Bool) {
        guard isOn else { return }
        // Its list has no picking up either.
        editing?.settle()
        closeMenu()
        if zone == .past { claimFocus() }
        guard isEditingOrder else { return }
        leaveEditOrder(animated: false)
        if zone == .guide { claimFocus() }
    }

    /// One press of a direction, or one repeat while it's held.
    func move(_ direction: MoveCommandDirection, repeats: Int = 0, isSwipe: Bool = false) {
        let heading: Navigation.Direction
        switch direction {
        case .up: heading = .up
        case .down: heading = .down
        case .left: heading = page.isRightToLeft ? .right : .left
        case .right: heading = page.isRightToLeft ? .left : .right
        @unknown default: return
        }
        move(heading, repeats: repeats, isSwipe: isSwipe)
    }

    func move(_ direction: Navigation.Direction, repeats: Int = 0, isSwipe: Bool = false, at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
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
        let loops = loop.takes(isPress: direction == .down && repeats == 0 && !isSwipe, at: time)
            && Navigation.isAtEnd(focus, in: list, metrics: feed.canvas.guide, viewport: viewport)
        let step = Navigation.move(direction, from: focus, anchor: anchor, repeats: repeats, loops: loops, in: guide)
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
        // A Back before it was for what was playing then.
        page.dropFirstBack()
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

    /// Back reopens full screen while something plays. With nothing playing,
    /// or pressed twice, it goes to the top bar.
    func back() {
        if zone == .past { return closePast() }
        guard zone == .guide else { return }
        if isEditingOrder { return editOrder(.back) }
        page.pressBack { [weak self] in
            guard let self, zone == .guide, !isEditingOrder else { return }
            if reopenFullScreen() { return }
            if own.programme != nil {
                own.expand()
            } else {
                onTopBar()
            }
        }
    }

    func playPause() {
        guard zone == .guide || zone == .past || zone == .recordings, !isEditingOrder else { return }
        if togglePause() { return }
        if own.programme != nil { own.togglePause() }
    }

    /// What's playing changed, or closed.
    func playbackChanged() {
        if hasFeed { feed.canvas.tunedChannelID = playingID }
        past?.timePassed()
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
        let held = feed.navigation.later(focus).map { $0.titles[$0.index] }
        menu = Menu(item: item, rowTop: top, actions: actions(for: item, held: held))
        zone = .menu
        claimFocus()
    }

    /// `staysPut` keeps it on the programme that was held.
    func closeMenu(staysPut: Bool = false) {
        guard zone == .menu else { return }
        let wanted = staysPut ? nil : menu?.item.id
        menu = nil
        zone = .guide
        if isEditingOrder {
            claimFocus()
            return
        }
        land(backOn: wanted, animated: true)
    }

    /// The guide has the remote again, with the box back on a channel, or on
    /// the row that took a removed one's place.
    private func land(backOn wanted: String?, animated: Bool) {
        let guide = feed.navigation
        var start = wanted.flatMap { id in list.index(of: id, near: focus?.row).map { Focus.channel(id, row: $0) } }
        if start == nil, let row = removedRow.flatMap({ list.playable(from: min($0, max(0, list.count - 1))) }) {
            start = .channel(list[row].id, row: row)
        }
        removedRow = nil
        if let settled = Navigation.settle(start ?? focus, in: guide) {
            show(settled, animated: animated)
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
        case .addToMultiview:
            closeMenu()
            addToMultiview(item)
        case .startOver:
            closeMenu()
            startOver(item)
        case .backToLive:
            closeMenu()
            backToLive(item)
        case .pastProgrammes:
            menu = nil
            zone = .guide
            if !openPast(item) { land(backOn: item.id, animated: true) }
        case .addToFavourites:
            TVLivePlaylistMenu.setFavourite(item, true, store: store)
            closeMenu()
        case .removeFromFavourites:
            if section == .favourites { removedRow = list.index(of: item.id, near: focus?.row) }
            TVLivePlaylistMenu.setFavourite(item, false, store: store)
            if section == .favourites { feed.reload(animated: true) }
            closeMenu()
        case .rename:
            closeMenu()
            LiveRename.ask(store.renaming(channel: item.id), ended: { [weak self] in
                guard let self, zone == .guide, hasFeed else { return }
                // Favourites can be in A to Z.
                feed.reload(animated: true)
                land(backOn: item.id, animated: true)
            })
        case .addToGroup:
            guard let menu else { return }
            self.menu = Menu(item: menu.item, rowTop: menu.rowTop, actions: TVLiveGroupMenu.actions(for: item.id, in: store), isGroups: true)
            claimFocus()
        case .group, .removeFromGroup:
            // Out of the group that's showing, its row goes.
            removedRow = list.index(of: item.id, near: focus?.row)
            group(action, item)
            if section.isPicked { feed.reload(animated: true) }
            closeMenu()
        case .recording(let offer):
            if let lengths = offer.lengths, let menu {
                // How long for comes next, in the same place.
                self.menu = Menu(item: menu.item, rowTop: menu.rowTop, actions: [lengths.map { .recording($0) }])
                claimFocus()
            } else {
                // On the programme still, where its mark comes and goes, and
                // the next one to record is a press away.
                closeMenu(staysPut: true)
                offer.perform()
            }
        case .newGroup:
            closeMenu()
            LiveGroups.askForNew(with: item.id, name: item.name, store: store, ended: { [weak self] in
                if let self, zone == .guide, hasFeed { claimFocus() }
            })
        case .hideChannel:
            removedRow = list.index(of: item.id, near: focus?.row)
            if hide(item) { feed.reload(animated: true) }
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

    /// Leaves a playlist's channel out of its lists and says so, as its row
    /// names it. It plays on if it's playing, and it stays in Favourites.
    @discardableResult
    private func hide(_ item: Item) -> Bool {
        let name = store.guide.event(item.id)?.channel
        guard let hidden = store.hideChannel(item.id, named: item.ownName) else { return false }
        say(TVLiveSidebarMenu.hiddenWords(channel: name ?? hidden.name))
        return true
    }

    /// What a channel's menu offers now.
    func actions(for item: Item, held: LiveProgramme? = nil) -> [[TVLivePlaylistMenu.Action]] {
        TVLivePlaylistMenu.actions(for: item, in: section, held: held, store: store, playback: broadcasts)
    }

    /// Beside the channel that's playing, which is the large one.
    private func addToMultiview(_ item: Item) {
        // Something else may be playing since the menu opened.
        guard TVLivePlaylistMenu.canAddToMultiview(item, store: store, playback: broadcasts), let channel = store.broadcast(item.id) else { return }
        broadcasts.openMultiview(adding: channel)
    }

    /// Back from full screen, where multiview may have had the guide say what's
    /// on other channels.
    func returnedFromFullScreen() {
        if hasFeed, feed.isRunning { feed.canvas.reportAgain() }
    }

    // MARK: A channel's past

    /// What's on from its start, in the preview.
    private func startOver(_ item: Item) {
        guard let channel = store.broadcast(item.id) else { return }
        broadcasts.startOver(channel)
        playbackChanged()
    }

    private func backToLive(_ item: Item) {
        // Something else may have been chosen since the menu opened.
        guard broadcasts.channelID == item.id else { return }
        broadcasts.backToLive()
    }

    /// Past Programmes takes the guide's place. False when the channel has no
    /// past any more.
    @discardableResult
    private func openPast(_ item: Item) -> Bool {
        guard zone == .guide, hasFeed, !isEditingOrder, let channel = store.broadcast(item.id), store.reach(of: channel) != nil else { return false }
        // A first press of Back was for the guide.
        page.dropFirstBack()
        let list = TVLivePastList(item, channel: channel, store: store, isRightToLeft: page.isRightToLeft, now: clockNow) { [weak self] in
            guard let self, self.broadcasts.channelID == item.id, let standing = self.broadcasts.player?.standing, !standing.isLive else { return nil }
            return standing.moment
        }
        past = list
        zone = .past
        feed.canvas.setFocus(nil)
        list.onChange = { [weak self] in self?.refreshSubject() }
        // VoiceOver's list may have lost the button it was on.
        list.onRows = { [weak self] in
            if UIAccessibility.isVoiceOverRunning { self?.claimFocus() }
        }
        list.open()
        claimFocus()
        return true
    }

    /// Back: the guide as it was, with the box on the channel the list was for.
    func closePast() {
        guard zone == .past else { return }
        let wanted = past?.item.id
        dropPast()
        zone = .guide
        land(backOn: wanted, animated: false)
    }

    private func dropPast() {
        past?.close()
        past = nil
    }

    /// The list closes by itself when a refresh, another device or another
    /// profile's turn takes its channel away, or the channel's past.
    private func lookAfterPast() {
        guard zone == .past, let past else { return }
        guard list.index(of: past.item.id) != nil, store.reach(of: past.channel) != nil else { return closePast() }
        past.timePassed()
    }

    func movePast(_ direction: MoveCommandDirection, repeats: Int = 0) {
        guard zone == .past else { return }
        switch direction {
        case .up: past?.move(-1, repeats: repeats)
        case .down: past?.move(1, repeats: repeats)
        default: break
        }
    }

    /// A press on the list: the first plays a programme in the preview, the
    /// second opens it full screen.
    func selectPast() {
        guard zone == .past, let past, let programme = past.press() else { return }
        pressPast(programme, past)
        playbackChanged()
    }

    /// A press on a row of VoiceOver's list.
    func press(listedPast id: TVLivePastList.Row.ID) {
        past?.listed(id)
        selectPast()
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

    /// Another device changed the favourites while a channel is picked up
    /// here. The row it was picked up from, and the rows either side of it,
    /// no longer mean what they did, so it's put down where the order now has
    /// it and nothing more is moved for it. True when that ended a lift.
    @discardableResult
    private func endLiftIfChangedElsewhere() -> Bool {
        guard isEditingOrder, edit.lifted != nil, let liftedOrder, store.favourites.map(\.id) != liftedOrder else { return false }
        edit.drop()
        self.liftedOrder = nil
        if hasFeed { feed.canvas.setEditing(.init(lifted: nil), animated: true) }
        return true
    }

    private func leaveEditOrder(animated: Bool) {
        guard isEditingOrder else { return }
        isEditingOrder = false
        liftedOrder = nil
        edit = LiveEditOrderRemote()
        if hasFeed { feed.canvas.setEditing(nil, animated: animated) }
        refreshSubject()
    }

    /// Select going down or coming up, Up, Down or Back while the order is
    /// being edited. One rule covers both ways of moving a channel: see
    /// `LiveEditOrderRemote`.
    func editOrder(_ event: LiveEditOrderRemote.Event) {
        guard isEditingOrder, zone == .guide else { return }
        guard let focus else {
            // Nothing has the box, as when the list emptied under it: Back
            // still gets out, and the box lands wherever it can.
            if event == .back {
                leaveEditOrder(animated: true)
                landIfEmptyHanded()
            }
            return
        }
        // The list here can be a moment behind the store while the guide
        // moves: a change from elsewhere is caught before anything is carried.
        if endLiftIfChangedElsewhere() { return feed.reload(animated: true) }
        let canvas = feed.canvas
        let action = edit.handle(event, row: focus.row, id: focus.channelID, count: list.count)
        if edit.lifted == nil { liftedOrder = nil }
        switch action {
        case .stay:
            break
        case .pickUp(let id):
            // From the list its row is from, which can be behind the store
            // while the guide moves. An order that came in meanwhile is then
            // seen as one from elsewhere, and ends the lift.
            liftedOrder = list.indices.map { list[$0].id }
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
        // This device's own move, which the guide is about to hear of.
        if edit.lifted != nil { liftedOrder = store.favourites.map(\.id) }
        feed.reload(animated: true)
        guard let place = list.index(of: id, near: row) else { return }
        show(.channel(id, row: place), animated: true)
    }
}
#endif
