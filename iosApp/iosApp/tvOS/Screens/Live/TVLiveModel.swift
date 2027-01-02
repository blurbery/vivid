#if os(tvOS)
import Observation
import SwiftUI

/// The Live page's state on Apple TV, and the one place that tells its guide
/// what to draw.
///
/// The guide is a single focus target, so where its box sits is plain state
/// kept here, not the focus engine's. A press of the remote changes that
/// state and moves the drawn guide directly, with no SwiftUI pass in
/// between; the words above the guide then follow by observing `subject`.
@MainActor
@Observable
final class TVLiveModel {
    typealias Focus = LiveGuideCanvas.Focus
    typealias Navigation = TVLiveGuideNavigation

    /// Which part of the page has the remote.
    enum Zone: Equatable {
        case guide
        /// A channel's press-and-hold menu, over the guide.
        case menu
        /// Choosing what to make a channel from, in the guide's place.
        case picker
        /// A channel's name and options beside its line-up.
        case setup
    }

    /// What the words above the guide are about.
    enum Subject: Equatable {
        case none
        case programme(LiveProgramme)
        /// A channel with nothing to show: loading, failed and so on.
        case channel(id: String, name: String, status: LiveStore.Status)
        /// Add Channel, or the empty page.
        case invite
        case source(LiveCandidate)
    }

    struct Menu: Equatable {
        let channel: LiveChannel
        /// The row's top on screen, where the menu opens.
        let rowTop: CGFloat
        /// Add to Group's rows, once that has been chosen.
        var groups: [[TVLivePlaylistMenu.Action]]?
    }

    struct Setup {
        var draft: LiveDraft
        var options: LiveOptions
        var isEditing: Bool { draft.editing != nil }
    }

    // MARK: Observed by the page

    private(set) var zone: Zone = .guide
    private(set) var subject: Subject = .none
    /// The title whose poster and logo may load: the one the box has
    /// rested on for a moment, so passing over titles loads nothing.
    private(set) var settledTitle: LiveTitle?
    /// The focus ring's colour: white, or the settled title's own with
    /// Theme Mode Adaptive.
    private(set) var ring = Color.white
    private(set) var menu: Menu?
    private(set) var setup: Setup?
    /// The tile whose channel is being read from the server.
    private(set) var loadingCandidateID: String?
    /// The tile that couldn't be read.
    private(set) var failedCandidateID: String?
    /// Why the set-up on screen couldn't be saved.
    private(set) var refusal: LiveSetupSave.Refusal?
    /// Goes up once a minute, for words that count minutes.
    private(set) var minute = 0
    /// Goes up as a channel moves on to its next title, which can be at any
    /// second, for the VoiceOver list.
    private(set) var handovers = 0
    /// Goes up when the page should hand focus to what the zone owns.
    private(set) var focusClaim = 0
    /// The box is at the end of a guide too long for the screen, where another
    /// press of Down goes round to the top.
    private(set) var isAtEnd = false
    /// True while a new channel's titles fly onto the guide.
    private(set) var isLanding = false
    var kind: LiveSource.Kind = .collection
    var query = ""
    /// The picker tile to start on.
    private(set) var pickerStart: String?

    // MARK: Not observed

    // Made on first use: SwiftUI builds a model each time the page's view
    // value is made, and only keeps the first.
    @ObservationIgnored private(set) lazy var canvas: LiveGuideCanvas = {
        let canvas = LiveGuideCanvas(metrics: .television, mirrored: isRightToLeft)
        canvas.onHandover = { [weak self] id in self?.rowMovedOn(id) }
        canvas.titleFor = { TVLiveWords.title($0) }
        return canvas
    }()
    @ObservationIgnored private(set) lazy var flight: LiveLineUpFlight = {
        let flight = LiveLineUpFlight()
        flight.target = { [weak self] id in self?.canvas.titleFrame(for: id) }
        return flight
    }()
    @ObservationIgnored let catalogue: LiveCatalogue
    @ObservationIgnored private(set) var focus: Focus? { didSet { lookForEnd() } }
    @ObservationIgnored private var anchor: Date?
    @ObservationIgnored private var loop = TVLiveLoop()
    @ObservationIgnored private var guide = Navigation.Guide(rows: [], canAdd: true, now: .now)
    @ObservationIgnored private var clock: Timer?
    /// The posters of what's on now, kept ready so moving between channels
    /// never waits for one.
    @ObservationIgnored private var warmed: [VividImageRequest] = []
    @ObservationIgnored private let posters = VividImagePrefetcher(pipeline: .shared, destination: .memoryCache)
    @ObservationIgnored private var rest: Task<Void, Never>?
    /// Reading the titles of what was picked, or of the channel to edit.
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var lastMinute = -1
    @ObservationIgnored private var hasOpened = false
    @ObservationIgnored private var isWatchingStore = false
    @ObservationIgnored private var isWatchingSpoilers = false
    /// The spoiler settings the guide's words were last drawn with.
    @ObservationIgnored private var drawnSpoilers: String?
    /// What the words are about, kept while the top bar has the remote.
    @ObservationIgnored private var subjectFocus: Focus?
    @ObservationIgnored private var restKey = ""
    /// The channel the menu, the picker or the set-up was opened from.
    @ObservationIgnored private var returnChannel: String?
    /// Left and Right swap, and the guide is drawn flipped.
    @ObservationIgnored let isRightToLeft: Bool
    /// Up from the first row.
    @ObservationIgnored var onTopBar: () -> Void = {}
    /// The time. A test can stand in its own.
    @ObservationIgnored var clockNow: () -> Date = { Date() }

    private let store: LiveStore
    private let playback = LivePlayback.shared

    /// The app's own direction and store unless a test brings others.
    init(isRightToLeft: Bool? = nil, store: LiveStore? = nil, catalogue: LiveCatalogue? = nil) {
        self.store = store ?? .shared
        self.catalogue = catalogue ?? LiveCatalogue()
        self.isRightToLeft = isRightToLeft ?? (UIApplication.shared.userInterfaceLayoutDirection == .rightToLeft)
    }

    static let canvasFrame = CGRect(x: 60, y: 498, width: 1860, height: 582)

    // MARK: Coming and going

    func appeared() {
        store.pageAppeared()
        reload(animated: false)
        startClock()
        if let drawnSpoilers, drawnSpoilers != TVLiveWords.spoilerSettings { canvas.redrawWords() }
        watchSpoilers()
        if !hasOpened {
            hasOpened = true
            canvas.play(.opening)
        }
    }

    func disappeared() {
        dropFirstBack()
        store.pageDisappeared()
        posters.stopPrefetching()
        warmed = []
        clock?.invalidate()
        clock = nil
        rest?.cancel()
        dropReading()
        if zone == .picker || zone == .setup { catalogue.closed() }
    }

    /// VoiceOver's list moved: what's above the guide says what it's on.
    func listed(_ id: String) {
        guard zone == .guide else { return }
        let next: Focus = id == "add" ? .add : guide.later(id) != nil ? .programme(id) : .channel(id)
        guard next != focus else { return }
        focus = next
        refreshSubject()
    }

    /// The app came back to the front, perhaps hours later: the guide moves
    /// straight to the present.
    func becameActive() {
        guard clock != nil else { return }
        timePassed()
    }

    /// Hide Episode Spoilers changed, in Settings or from another device:
    /// the guide's words are drawn again. The words above it follow by
    /// themselves, since they read the setting as they are drawn.
    private func watchSpoilers() {
        guard !isWatchingSpoilers else { return }
        isWatchingSpoilers = true
        withObservationTracking {
            drawnSpoilers = TVLiveWords.spoilerSettings
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.isWatchingSpoilers = false
                guard self.clock != nil else { return }
                self.canvas.redrawWords()
                self.watchSpoilers()
            }
        }
    }

    /// The time zone, or a 12 or 24-hour clock, changed: every time in the
    /// guide is written again.
    func clockStyleChanged() {
        guard clock != nil else { return }
        canvas.redrawTimes()
    }

    private func startClock() {
        clock?.invalidate()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.timePassed() }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        clock = timer
    }

    /// Once a second. The guide's own tick is a few comparisons; the rows
    /// are asked for again once a minute, which is when later titles come
    /// within reach at the far end.
    func timePassed() {
        let now = clockNow()
        let minuteNow = Int((now.timeIntervalSinceReferenceDate / 60).rounded(.down))
        if minuteNow != lastMinute {
            reload(animated: false, at: now)
            minute &+= 1
        } else {
            guide.now = now
            canvas.tick(now)
            keepInView()
        }
    }

    // MARK: Rows

    /// Reads the channels again and shows them. Rows whose timetable only
    /// moved on with the clock keep everything they have drawn.
    func reload(animated: Bool, at time: Date? = nil) {
        let now = time ?? clockNow()
        lastMinute = Int((now.timeIntervalSinceReferenceDate / 60).rounded(.down))
        let rows: [LiveGuideRow]
        if isWatchingStore {
            rows = LiveGuideRow.all(from: store, at: now)
        } else {
            // One watch at a time: it is set again only after it has fired,
            // so the minute's reloads don't pile watches up.
            isWatchingStore = true
            rows = withObservationTracking {
                LiveGuideRow.all(from: store, at: now)
            } onChange: { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    self.isWatchingStore = false
                    if self.clock != nil { self.reload(animated: false) }
                }
            }
        }
        // Where the box was, in case its channel has gone.
        let row = focus.flatMap { box -> Int? in
            switch box {
            case .channel(let id): guide.index(of: id)
            case .programme(let id): id.lastIndex(of: "@").flatMap { guide.index(of: String(id[..<$0])) }
            case .add: nil
            }
        }
        guide = Navigation.Guide(rows: rows, canAdd: !store.isFull, now: now)
        canvas.apply(rows: rows, showsAdd: guide.canAdd, now: now, animated: animated)
        canvas.tunedChannelID = playback.channelID
        settleFocus(animated: true, was: row)
        warmPosters()
    }

    private func warmPosters() {
        let scale = UIScreen.main.scale
        let wanted = guide.rows.compactMap { $0.current(at: guide.now)?.title }.compactMap { TVLivePoster.request(for: $0, scale: scale) }
        guard wanted != warmed else { return }
        warmed = wanted
        posters.startPrefetching(with: wanted)
    }

    /// A channel's title ended and the next one took its place.
    private func rowMovedOn(_ channelID: String) {
        guide.now = canvas.now
        handovers &+= 1
        settleFocus(animated: true)
    }

    /// Keeps the box on something that exists. A title that has started is
    /// what's on now, so the box goes with it to its channel.
    private func settleFocus(animated: Bool, was row: Int? = nil) {
        guard zone == .guide || zone == .menu else { return }
        // No box: the top bar has the remote, and only the words follow.
        guard let focus else {
            refreshSubject()
            return
        }
        let settled = Navigation.settle(focus, in: guide, preferred: returnChannel ?? (row == nil ? playback.channelID : nil),
                                        fallbackRow: row ?? 0)
        if settled != focus || canvas.focus != settled {
            show(settled, animated: animated)
        } else {
            keepInView()
            refreshSubject()
            // The same channel can be the last one now, or no longer.
            lookForEnd()
        }
    }

    // MARK: The box

    private var viewport: CGSize { Self.canvasFrame.size }

    /// Puts the box on `focus` and brings it into view.
    private func show(_ focus: Focus, animated: Bool, jump: Bool = false) {
        self.focus = focus
        let target = Navigation.offset(for: focus, from: canvas.offset, in: guide, metrics: canvas.metrics, viewport: viewport)
        canvas.setFocus(isStoodDown ? nil : focus, animated: animated && !jump)
        canvas.setOffset(target, animated: animated && !jump)
        refreshSubject()
    }

    private func lookForEnd() {
        let atEnd = focus.map { Navigation.isAtEnd($0, in: guide, metrics: canvas.metrics, viewport: viewport) } ?? false
        if atEnd != isAtEnd { isAtEnd = atEnd }
    }

    /// Keeps the box on screen while nobody presses anything. A later title
    /// comes closer as time passes; once it's as near the now line as titles
    /// come to rest, the guide moves back with the clock, so on screen the
    /// title stays exactly where it is. Once the guide is back at now, it
    /// drifts the last stretch to the line and starts there.
    private func keepInView() {
        guard let focus, !isLanding else { return }
        var target = Navigation.offset(for: focus, from: canvas.offset, in: guide, metrics: canvas.metrics, viewport: viewport)
        // Under an open menu the rows stay put. It closes back onto its row.
        if zone == .menu { target.y = canvas.offset.y }
        if target.x < canvas.offset.x, let programme = programme(for: focus) {
            // In the drawing's own whole pixels, as its line moves on, so
            // the two never disagree by one.
            target.x = max(0, canvas.place(of: programme.start) - canvas.drift - Navigation.lead)
        }
        guard abs(target.x - canvas.offset.x) > 0.01 || target.y != canvas.offset.y else { return }
        // Rows that changed places glide there. The clock's own step is less
        // than a point, and waits for a glide that's under way.
        let rowMoved = target.y != canvas.offset.y
        guard rowMoved || !canvas.isGliding else { return }
        canvas.setOffset(target, animated: rowMoved)
    }

    private func programme(for focus: Focus) -> LiveProgramme? {
        switch focus {
        case .add: return nil
        case .channel(let id): return guide.index(of: id).flatMap { guide.rows[$0].current(at: guide.now) }
        case .programme(let id): return guide.later(id).map { guide.rows[$0.row].programmes[$0.index] }
        }
    }

    /// What the words above the guide say, and after a rest the poster
    /// beside them and the ring's colour. While the top bar has the remote
    /// they stay on what the box was last on.
    private func refreshSubject() {
        guard zone == .guide || zone == .menu else { return }
        let basis = Navigation.settle(focus ?? subjectFocus, in: guide, preferred: playback.channelID)
        subjectFocus = basis
        var next = Subject.invite
        var title: LiveTitle?
        if let programme = programme(for: basis) {
            next = .programme(programme)
            title = programme.title
        } else if case .channel(let id) = basis, let index = guide.index(of: id) {
            next = .channel(id: id, name: guide.rows[index].name, status: guide.rows[index].status)
        }
        if next != subject { subject = next }
        rest(on: title, ringArtwork: title?.posterURL ?? title?.backdropURL)
    }

    /// The box has to rest for a moment before its title's artwork is asked
    /// for, as it does on Home.
    private func rest(on title: LiveTitle?, ringArtwork: String?) {
        let key = "\(title?.id ?? "")|\(ringArtwork ?? "")"
        guard key != restKey else { return }
        restKey = key
        rest?.cancel()
        rest = Task { [weak self] in
            try? await Task.sleep(for: TVAdaptiveAmbience.settle)
            guard !Task.isCancelled, let self else { return }
            if self.settledTitle != title { self.settledTitle = title }
            let colour = await TVAdaptiveAmbience.shared.ringColour(forCardArtwork: ringArtwork)
            guard !Task.isCancelled else { return }
            self.setRing(colour ?? .white)
        }
    }

    private func setRing(_ colour: Color) {
        if ring != colour { ring = colour }
        canvas.setRingColour(UIColor(colour), animated: true)
    }

    // MARK: The remote, on the guide

    /// The guide took or lost the remote.
    func guideFocusChanged(_ focused: Bool) {
        guard zone == .guide else { return }
        if focused {
            if focus == nil {
                // Down from the top bar lands on the channel it was reached
                // from; opening Live lands on the channel that's playing.
                let landing = Navigation.settle(nil, in: guide, preferred: returnChannel ?? (hasLeftForTopBar ? leftChannel : playback.channelID))
                returnChannel = nil
                show(landing, animated: hasLeftForTopBar, jump: !hasLeftForTopBar)
            } else if canvas.focus != focus, let focus {
                show(focus, animated: false)
            }
        }
    }

    @ObservationIgnored private var hasLeftForTopBar = false
    /// The channel the box was on when the top bar took the remote.
    @ObservationIgnored private var leftChannel: String?

    /// Where VoiceOver's list has the remote again.
    var rememberedChannel: String? { focus.flatMap(channelID) ?? leftChannel }

    private func channelID(_ focus: Focus) -> String? {
        switch focus {
        case .channel(let id): id
        case .programme(let id): guide.later(id).map { guide.rows[$0.row].id }
        case .add: nil
        }
    }

    /// The top bar took the remote: the guide's box goes.
    func leftForTopBar() {
        dropFirstBack()
        guard zone == .guide, let focus else { return }
        hasLeftForTopBar = true
        leftChannel = channelID(focus)
        dropReading()
        self.focus = nil
        anchor = nil
        canvas.setFocus(nil)
    }

    func move(_ direction: MoveCommandDirection, isHeld: Bool = false, isSwipe: Bool = false) {
        let heading: Navigation.Direction
        switch direction {
        case .up: heading = .up
        case .down: heading = .down
        case .left: heading = isRightToLeft ? .right : .left
        case .right: heading = isRightToLeft ? .left : .right
        @unknown default: return
        }
        move(heading, isHeld: isHeld, isSwipe: isSwipe)
    }

    func move(_ direction: Navigation.Direction, isHeld: Bool = false, isSwipe: Bool = false, at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard zone == .guide, !isLanding, var focus else { return }
        dropReading()
        // Never step from something the clock has since taken away.
        let present = Navigation.settle(focus, in: guide)
        if present != focus {
            show(present, animated: false)
            focus = present
        }
        let loops = loop.takes(isPress: direction == .down && !isHeld && !isSwipe, at: time)
            && Navigation.isAtEnd(focus, in: guide, metrics: canvas.metrics, viewport: viewport)
        let step = Navigation.move(direction, from: focus, anchor: anchor, loops: loops, in: guide)
        anchor = step.anchor
        switch step.result {
        case .stay:
            // Live playlists: Left from a row's first stop opens the sidebar.
            if direction == .left, Self.isFirstStop(focus) { playlistSide?.openSidebar() }
        case .topBar:
            onTopBar()
        case .focus(let next):
            show(next, animated: true)
        }
    }

    /// A press: the first plays it in the preview, the second opens it
    /// full screen.
    func select() {
        guard zone == .guide, !isLanding, let focus else { return }
        dropReading()
        // A Back before it was for what was playing then.
        dropFirstBack()
        switch focus {
        case .add:
            if !store.isFull { openPicker() }
        case .channel(let id):
            if let index = guide.index(of: id), guide.rows[index].status == .failed {
                store.retry(id)
            } else if programme(for: focus) != nil {
                playback.press(channel: id)
            }
        case .programme:
            if let programme = programme(for: focus) { playback.play(programme) }
        }
        canvas.tunedChannelID = playback.channelID
    }

    /// How long one Back waits for another. Nil in tests that press it once.
    @ObservationIgnored var secondBackWait: Duration? = .milliseconds(300)
    @ObservationIgnored private var firstBack: Task<Void, Never>?

    /// Back on either guide. Two quick presses go to the top bar from
    /// anywhere, however long the list is. One does `single`, once it's
    /// clear no other is coming: acting at once would leave the second press
    /// to the top bar, where it leaves Live or the app.
    func pressBack(single: @escaping @MainActor () -> Void) {
        guard let secondBackWait else { return single() }
        guard firstBack == nil else {
            dropFirstBack()
            return onTopBar()
        }
        firstBack = Task { [weak self] in
            try? await Task.sleep(for: secondBackWait)
            guard !Task.isCancelled, let self else { return }
            self.firstBack = nil
            single()
        }
    }

    func dropFirstBack() {
        firstBack?.cancel()
        firstBack = nil
    }

    /// Back reopens full screen while something plays. With nothing playing,
    /// or pressed twice, it goes to the top bar.
    func back() {
        guard zone == .guide, !isLanding else { return }
        pressBack { [weak self] in
            guard let self, zone == .guide else { return }
            if playlistSide?.reopenFullScreen() == true { return }
            if playback.programme != nil {
                playback.expand()
            } else {
                onTopBar()
            }
        }
    }

    func playPause() {
        if zone == .guide, playlistSide?.togglePause() == true { return }
        guard zone == .guide, playback.programme != nil else { return }
        playback.togglePause()
    }

    /// What's playing changed, or closed.
    func playbackChanged() {
        canvas.tunedChannelID = playback.channelID
    }

    // MARK: Live playlists

    // Hooks for `TVLivePlaylists`, which is only made once there is a
    // playlist. Without one `playlistSide` is nil and `isStoodDown` is false,
    // and nothing on this page differs from before.

    /// The sidebar and the playlists' own guide, while there is a playlist.
    @ObservationIgnored weak var playlistSide: TVLivePlaylists?
    /// The sidebar or another section has the remote: the guide is disabled
    /// and its box is gone, as the design has it.
    private(set) var isStoodDown = false

    private static func isFirstStop(_ focus: Focus) -> Bool {
        if case .programme = focus { return false }
        return true
    }

    func standDown() {
        // Back on a playlist's guide waits here too, and this guide has stood
        // down for that one already.
        dropFirstBack()
        guard !isStoodDown else { return }
        isStoodDown = true
        dropReading()
        canvas.setFocus(nil)
    }

    /// The guide has the remote again. Its box returns to where it was, or
    /// with `landing` goes to the channel that's playing or the first, as it
    /// does when Live opens.
    func standUp(landing: Bool) {
        guard isStoodDown else { return }
        isStoodDown = false
        guard zone == .guide else { return }
        if landing || focus == nil {
            anchor = nil
            show(Navigation.settle(nil, in: guide, preferred: playback.channelID), animated: false, jump: true)
        } else if let focus {
            show(Navigation.settle(focus, in: guide), animated: true)
        }
        focusClaim &+= 1
    }

    /// The playlists' side changed which of its own controls has the remote.
    func claimFocusForPlaylists() {
        focusClaim &+= 1
    }

    /// Add to Favourites or Remove from Favourites, the row a channel's menu
    /// has while there's a playlist.
    func markFavourite(_ channel: LiveChannel) {
        playlistSide?.markFavourite(channel)
        closeMenu()
    }

    /// Add to Group: the viewer's groups in the menu's place.
    func showGroups() {
        guard zone == .menu, let menu else { return }
        self.menu = Menu(channel: menu.channel, rowTop: menu.rowTop, groups: TVLiveGroupMenu.actions(for: menu.channel.id, in: .shared))
        focusClaim &+= 1
    }

    /// One of those, or the same as a named action for VoiceOver.
    func perform(_ action: TVLivePlaylistMenu.Action, on channel: LiveChannel) {
        switch action {
        case .group(let group, let isIn): LiveGroups.set(channel.id, name: channel.name, in: group, !isIn)
        case .newGroup:
            closeMenu()
            return LiveGroups.askForNew(with: channel.id, name: channel.name, ended: { [weak self] in
                if let self, zone == .guide { focusClaim &+= 1 }
            })
        default: break
        }
        closeMenu()
    }

    // MARK: A channel's menu

    /// Press and hold on a channel or one of its later titles.
    func hold() {
        guard zone == .guide, !isLanding, let focus, focus != .add else { return }
        dropReading()
        let id: String
        switch focus {
        case .channel(let channel): id = channel
        case .programme(let programme):
            guard let found = guide.later(programme) else { return }
            id = guide.rows[found.row].id
        case .add: return
        }
        guard let channel = store.channel(id), guide.index(of: id) != nil else { return }
        let top = (canvas.rowFrame(id)?.minY ?? 0) + Self.canvasFrame.minY
        returnChannel = id
        menu = Menu(channel: channel, rowTop: top)
        zone = .menu
        focusClaim &+= 1
    }

    func closeMenu() {
        guard zone == .menu else { return }
        menu = nil
        zone = .guide
        let wanted = returnChannel
        returnChannel = nil
        // The row that took a removed channel's place, as focus does
        // elsewhere when what it was on goes.
        let settled = Navigation.settle(wanted.map(Focus.channel), in: guide, fallbackRow: removedRow ?? 0)
        removedRow = nil
        show(settled, animated: true)
        focusClaim &+= 1
    }

    @ObservationIgnored private var removedRow: Int?

    typealias MenuAction = LiveChannelMenu.Action

    /// One of a channel's menu rows. What it does to the channel and to
    /// what's playing is `LiveChannelMenu`'s, as on every device; the guide
    /// and the box follow here. The VoiceOver list calls it too, with no
    /// menu open.
    func perform(_ action: MenuAction, on channel: LiveChannel) {
        let id = channel.id
        if action == .remove { removedRow = guide.index(of: id) }
        var opensSetup = false
        LiveChannelMenu.perform(action, on: channel) { opensSetup = true }
        switch action {
        case .startOver, .backToLive, .edit:
            closeMenu()
        case .shuffleAgain:
            reload(animated: false)
            closeMenu()
            canvas.play(.reshuffled(id))
        case .moveUp, .moveDown, .remove:
            reload(animated: true)
            closeMenu()
        }
        canvas.tunedChannelID = playback.channelID
        if opensSetup, zone == .guide { edit(channel) }
    }

    // MARK: Choosing a channel

    func openPicker(startingAt candidateID: String? = nil) {
        if zone == .guide, case .channel(let id)? = focus { returnChannel = id }
        dropReading()
        pickerStart = candidateID
        setup = nil
        refusal = nil
        zone = .picker
        canvas.setFocus(nil)
        focus = nil
        if candidateID == nil { catalogue.opened() }
        catalogue.show(kind, query: query)
        // Back from the set-up the box returns to the same tile, so what's
        // above it stays.
        if case .source(let candidate) = subject, candidate.id == candidateID {} else {
            subject = .invite
            rest(on: nil, ringArtwork: nil)
        }
        focusClaim &+= 1
    }

    func choose(kind: LiveSource.Kind) {
        if kind != self.kind { dropReading() }
        self.kind = kind
        catalogue.show(kind, query: query)
    }

    func search(_ text: String) {
        let wanted = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if wanted != query { dropReading() }
        query = wanted
        catalogue.show(kind, query: query)
        focusClaim &+= 1
    }

    /// A tile took focus in the picker, or what's in it arrived.
    func focused(_ candidate: LiveCandidate) {
        guard zone == .picker else { return }
        if subject != .source(candidate) { subject = .source(candidate) }
        if failedCandidateID != nil, failedCandidateID != candidate.id { failedCandidateID = nil }
        rest(on: candidate.contents?.lead, for: candidate)
    }

    /// The first title's picture and colour stand for something to add. A
    /// person nothing is known about yet still has their photo's colour.
    private func rest(on lead: LiveTitle?, for candidate: LiveCandidate) {
        rest(on: lead, ringArtwork: lead?.posterURL ?? lead?.backdropURL ?? candidate.posters.first?.url ?? candidate.photo?.url)
    }

    /// A tile was pressed: its channel is read, then set up.
    func pick(_ candidate: LiveCandidate) {
        guard zone == .picker, loadingCandidateID == nil else { return }
        loadingCandidateID = candidate.id
        failedCandidateID = nil
        reading = Task {
            do {
                let draft: LiveDraft
                if let channel = store.channel(for: candidate.source) {
                    draft = try await store.draft(editing: channel)
                } else {
                    draft = try await store.draft(for: candidate)
                }
                guard !Task.isCancelled, zone == .picker else { return store.discard(draft) }
                loadingCandidateID = nil
                open(draft)
            } catch {
                guard !Task.isCancelled else { return }
                loadingCandidateID = nil
                failedCandidateID = candidate.id
            }
        }
    }

    /// Forgets what's still being read, so its set-up never opens over
    /// something else the viewer has gone on to.
    private func dropReading() {
        reading?.cancel()
        reading = nil
        loadingCandidateID = nil
    }

    private func edit(_ channel: LiveChannel) {
        dropReading()
        returnChannel = channel.id
        reading = Task {
            let draft = try? await store.draft(editing: channel)
            guard !Task.isCancelled, zone == .guide else {
                if let draft { store.discard(draft) }
                return
            }
            guard let draft else { return LiveToast.show(String(localized: "This channel couldn’t be loaded.")) }
            canvas.setFocus(nil)
            focus = nil
            open(draft)
        }
    }

    private func open(_ draft: LiveDraft) {
        var options = draft.editing?.options ?? LiveOptions()
        if draft.editing == nil { options.name = nil }
        setup = Setup(draft: draft, options: options)
        refusal = nil
        zone = .setup
        subject = .source(draft.candidate)
        rest(on: draft.titles.first, for: draft.candidate)
        focusClaim &+= 1
    }

    func set(_ change: (inout LiveOptions) -> Void) {
        guard var setup else { return }
        change(&setup.options)
        self.setup = setup
    }

    /// Add to Live, or Done: the line-up's cards lift, the guide comes back
    /// with the channel's row, and each card drops onto its own title.
    func commitSetup() {
        guard zone == .setup, let setup, !isLanding else { return }
        let draft = setup.draft
        let options = setup.options
        let id: String
        switch LiveSetupSave.save(draft, options: options, in: store) {
        case .success(let channel):
            id = channel.id
            refusal = nil
        case .failure(let reason):
            // The words above say why, and the set-up stays as it is.
            refusal = reason
            UIAccessibility.post(notification: .announcement, argument: reason.words(for: draft))
            return
        }
        isLanding = true
        Task {
            await flight.drop { [self] in
                self.setup = nil
                zone = .guide
                returnChannel = nil
                reload(animated: false)
                if guide.index(of: id) != nil {
                    show(.channel(id), animated: false, jump: true)
                    canvas.play(.added(id))
                }
                focusClaim &+= 1
            }
            isLanding = false
            if draft.editing != nil { playback.timetableChanged(channel: id) }
        }
    }

    /// Back, layer by layer: the set-up returns to the picker it came from,
    /// the picker to the guide.
    func leaveDesk() {
        guard !isLanding else { return }
        if let setup { store.discard(setup.draft) }
        if zone == .setup, let setup, !setup.isEditing {
            openPicker(startingAt: setup.draft.id)
            return
        }
        guard zone == .setup || zone == .picker else { return }
        setup = nil
        dropReading()
        catalogue.closed()
        failedCandidateID = nil
        refusal = nil
        zone = .guide
        let wanted = returnChannel
        returnChannel = nil
        let start: Focus? = wanted.map(Focus.channel) ?? (guide.canAdd ? .add : nil)
        show(Navigation.settle(start, in: guide), animated: false, jump: true)
        focusClaim &+= 1
    }
}
#endif
