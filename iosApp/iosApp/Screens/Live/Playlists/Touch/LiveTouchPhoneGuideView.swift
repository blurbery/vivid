#if os(iOS)
import SwiftUI
import UIKit

/// What the page tells a playlist's guide on iPhone.
struct LiveTouchPhoneGuideInput: Equatable {
    var section: LiveSection
    /// Changes when the section's list was read again, sorted or reordered.
    var listKey: String
    /// The channel in the preview.
    var playing: String?
    var metrics: LiveTouchPhoneMetrics
    /// Which episode names Hide Episode Spoilers covers.
    var spoilers = ""
    /// Room under the last row.
    var bottomRoom: CGFloat
    /// False while the app is away.
    var isActive: Bool
    /// The player has the whole screen, so nobody can see the guide.
    var isCovered = false
    var isEditing = false
    /// Goes up as a channel is chosen in Search, to be brought in sight.
    var opened = 0
}

/// Live's guide on iPhone and the closed iPhone Duo, for Vivid's own
/// channels, a playlist and Favourites. There's no timeline: each row says what's on and
/// what's next, and a bar of times over the rows (`LiveTouchTimeBar`, which
/// the page draws) chooses when. A swipe sideways goes one time on or back,
/// and back from now opens the sidebar.
///
/// A playlist can hold 50,000 channels, so only the rows near the screen
/// exist. They're used again as the list scrolls, and a change of time looks
/// up only the rows on screen, in the guide already held in memory.
@MainActor
final class LiveTouchPhoneGuideView: UIView, LiveTouchPastRows, UIScrollViewDelegate, UIContextMenuInteractionDelegate, UIGestureRecognizerDelegate {
    /// Clips the list under the time bar, with a soft edge.
    private let listHost = UIView()
    private let listFade = CAGradientLayer()
    private let list = LiveTouchScroller()
    private(set) var rows: [Int: LiveTouchPhoneRow] = [:]
    private var spareRows: [LiveTouchPhoneRow] = []

    private(set) var input: LiveTouchPhoneGuideInput?
    private(set) var items = LivePlaylistGuideList.empty
    private var fonts: LiveTouchPhoneFonts?
    private let model: LiveTouchPhoneGuideModel
    var onRequest: (LiveTouchGuideRequest) -> Void = { _ in }
    /// What only Vivid's own channels ask of the page: a title's sheet, a
    /// channel's set-up, and a new channel.
    var onOwn: (LiveOwnChannelRequest) -> Void = { _ in }
    /// Vivid's own channels end with Add Channel.
    private let addRow = LiveTouchPhoneAddRow()
    /// The backdrops of titles with no logo, at the tile's size, and those
    /// being read.
    private var backdrops: [String: UIImage] = [:]
    private var readingBackdrops: Set<String> = []
    /// The playlists' guide has been told of rows on screen, and not yet
    /// that they've gone.
    private var isShowingRows = false
    /// The rows that were on screen when the list last moved.
    private var caughtUp = 0..<0

    private(set) var now: Date
    /// The time the rows are about. Nil is now.
    private(set) var chosen: Date?
    private(set) var times: LiveTouchTimes
    /// How far the guide has been seen to go, in this section.
    private var reach: Date?
    /// How far each channel's own goes, for those it has been seen in, with a
    /// row now or not. `reach` is the furthest.
    private var reaches: [String: Date] = [:]
    /// Goes up with each choice of time, so a row knows it's out of date.
    private var stamp = 0
    private var timer: Timer?
    private var timeTexts: [Int: String] = [:]
    private var laidOut = CGSize.zero
    /// The channels on screen that are watched for a guide arriving.
    private var watched: Set<String> = []
    /// The playlist channels whose guide has been read, or turned out not to
    /// be there.
    private var known: Set<String> = []
    private var settling: Timer?
    /// The row whose menu is open, and what the page said meanwhile.
    private var menuRow: Int?
    private weak var menu: UIContextMenuConfiguration?
    private var waitingInput: LiveTouchPhoneGuideInput?
    /// The row hidden from its own menu, which the system still has hold of as
    /// the menu goes. It's never used again for another channel.
    private weak var hiddenRow: LiveTouchPhoneRow?
    /// The list was read again while this was moving, and is taken once it
    /// stops, so nothing changes places under a finger.
    private var isListWaiting = false
    private var isFollowing = false
    private var editOrderAfterMenu = false
    private let lift = UILongPressGestureRecognizer()
    private var lifted: (row: LiveTouchPhoneRow, startY: CGFloat, steps: Int)?
    /// Where the finger holding it is, in this view.
    private var liftTouch: CGFloat = 0
    private let edgeScroll = LiveTouchEdgeScroll()
    /// How far down the guide is, kept by the page for the next layout.
    private let place: LiveTouchGuidePlace
    private let logos = LiveChannelLogos(ground: LiveTouchPhoneMetrics.tileGround)
    private var logoReach = LiveLogoReach()
    private let swipe = UIPanGestureRecognizer()
    /// A swipe back from now is opening the sidebar, from where the finger
    /// was.
    private var sidebarDrag: CGFloat?
    private let click = UISelectionFeedbackGenerator()
    private let loop = LiveTouchLoop()

    /// Whether each section's guide has anything in it, as far as anyone
    /// has seen. A playlist with no guide has no time bar, and isn't left
    /// room for one the next time it's opened.
    private static var guides: [String: Bool] = [:]
    /// How far ahead of a time a row looks for what's on and what's next.
    static let window: TimeInterval = 8 * 3600

    /// Everything outside the view. Tests bring their own.
    struct Source {
        var clock: () -> Date = { .now }
        /// The calendar the half hours are counted in and the bar's times
        /// are written by. It follows the device, so a change of time zone
        /// while Live is open reaches the bar as it reaches the rows.
        var calendar: Calendar = .autoupdatingCurrent
        /// Whose guides these are: the server and the profile.
        var scope: @MainActor () -> String = { LiveScope.current.map { "\($0.server)|\($0.profile)" } ?? "" }
        var list: @MainActor (LiveSection) -> LivePlaylistGuideList = LiveTouchPhoneGuideView.list
        /// A channel's titles between two times, what it says when it has
        /// none, and the revision they were read at.
        var read: @MainActor (LivePlaylistGuideItem, Date, Date) -> (programmes: [LiveProgramme], words: String, revision: Int) = LiveTouchPhoneGuideView.read
        /// The rows on screen, and whether they're moving.
        var showing: @MainActor ([String], Bool) -> Void = { LivePlaylistStore.shared.guide.show($0, isMoving: $1) }
        var revision: @MainActor (LivePlaylistGuideItem) -> Int = LiveTouchPhoneGuideView.revision
        /// Whether a channel's guide has been read, even to find it has none.
        var isKnown: @MainActor (LivePlaylistGuideItem) -> Bool = LiveTouchPhoneGuideView.isKnown
        /// The event a playlist channel's name carries. Nil for every other
        /// channel.
        var event: @MainActor (LivePlaylistGuideItem) -> LiveEvent? = { item in
            item.kind == .broadcast ? LivePlaylistStore.shared.guide.event(item.id) : nil
        }
        /// Whether what a channel has broadcast can be played.
        var hasPast: @MainActor (LivePlaylistGuideItem) -> Bool = LiveTouchPhoneGuideView.hasPast
        /// What's recording or set to on a channel, at the time that's chosen.
        var recording: @MainActor (LivePlaylistGuideItem, LiveTouchNowNext, Date?) -> LiveTouchPhoneRow.Recording = { item, content, chosen in
            guard item.kind == .broadcast, LiveRecordings.shared.isOffered else { return .init() }
            return .init(on: content.on.flatMap { LiveRecordingMark.of($0) } ?? (chosen == nil ? LiveRecordingMark.now(on: item.id) : nil),
                         next: content.next.flatMap { LiveRecordingMark.of($0) })
        }
        /// Whether any channel's guide is still being read.
        var isReading: @MainActor () -> Bool = { LivePlaylistStore.shared.guide.load.reading > 0 }
    }

    private let source: Source

    init(model: LiveTouchPhoneGuideModel, place: LiveTouchGuidePlace? = nil, source: Source = Source()) {
        self.model = model
        self.place = place ?? LiveTouchGuidePlace()
        self.source = source
        now = source.clock()
        times = LiveTouchTimes(now: now, reach: nil, calendar: source.calendar)
        super.init(frame: .zero)
        model.view = self
        list.contentInsetAdjustmentBehavior = .never
        list.showsHorizontalScrollIndicator = false
        list.showsVerticalScrollIndicator = false
        list.delegate = self
        list.alwaysBounceVertical = true
        listFade.colors = [UIColor.clear.cgColor, UIColor.black.cgColor, UIColor.black.cgColor]
        listHost.layer.mask = listFade
        addSubview(listHost)
        listHost.addSubview(list)
        addRow.isHidden = true
        list.addSubview(addRow)
        list.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        list.addInteraction(UIContextMenuInteraction(delegate: self))
        lift.minimumPressDuration = 0
        lift.addTarget(self, action: #selector(liftChanged))
        lift.delegate = self
        list.addGestureRecognizer(lift)
        // A touch on a grip is never a scroll.
        list.panGestureRecognizer.require(toFail: lift)
        // A drag that starts sideways is a change of time, or the sidebar.
        // The list waits to see which it is, and one that starts mostly up
        // or down is the list's as soon as it moves.
        swipe.addTarget(self, action: #selector(swiped))
        swipe.delegate = self
        addGestureRecognizer(swipe)
        list.panGestureRecognizer.require(toFail: swipe)
        addRow.activate = { [weak self] in self?.pressAdd() ?? false }
        logos.onArrival = { [weak self] address in self?.logoArrived(address) }
        edgeScroll.step = { [weak self] seconds in self?.scrollUnderLift(for: seconds) }
        let centre = NotificationCenter.default
        for name in [NSLocale.currentLocaleDidChangeNotification, .NSSystemTimeZoneDidChange] {
            centre.addObserver(self, selector: #selector(timeFormatChanged), name: name, object: nil)
        }
        centre.addObserver(self, selector: #selector(guideIsFree), name: .livePlaylistGuideIsFree, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: Reading

    static func read(_ item: LivePlaylistGuideItem, from start: Date, to end: Date) -> (programmes: [LiveProgramme], words: String, revision: Int) {
        switch item.kind {
        case .heading:
            return ([], "", 0)
        case .own:
            let library = LiveStore.shared
            let status = library.status(item.id)
            // The channel that's playing is listed from now even for a later
            // time, as what's really on it leads its evening.
            let from = LivePlayback.shared.airing?.channelID == item.id ? min(start, Date()) : start
            let listed = status == .ready ? library.programmes(item.id, from: from, to: end) : []
            return (LivePlayback.shared.asItAirs(listed, on: item.id), LiveGuideText.message(for: status) ?? "", library.revision(item.id))
        case .broadcast:
            let guide = LivePlaylistStore.shared.guide
            return (guide.programmes(item.id, from: start, to: end), LivePlaylistGuideRow(state: .listed).words, revision(item))
        }
    }

    static func revision(_ item: LivePlaylistGuideItem) -> Int {
        switch item.kind {
        case .heading: 0
        case .own: LiveStore.shared.revision(item.id)
        // Its titles and the marks on them, which change apart.
        case .broadcast: LivePlaylistStore.shared.guide.revision(item.id) &+ LiveRecordings.shared.revision &* 1_000_003
        }
    }

    static func isKnown(_ item: LivePlaylistGuideItem) -> Bool {
        item.kind != .broadcast || LivePlaylistStore.shared.guide.knowledge(item.id) != .unread
    }

    static func hasPast(_ item: LivePlaylistGuideItem) -> Bool {
        guard item.kind == .broadcast, let channel = LivePlaylistStore.shared.broadcast(item.id) else { return false }
        return LivePlaylistStore.shared.reach(of: channel) != nil
    }

    // MARK: Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        guard laidOut != bounds.size else { return }
        laidOut = bounds.size
        layoutList()
        // A place kept from another layout may be past this one's end.
        let limit = max(restY, list.contentSize.height - list.bounds.height)
        if list.contentOffset.y > limit { list.contentOffset.y = limit }
        materialise()
        // The first rows exist only now that the guide has a size.
        if !list.isDragging, !list.isDecelerating { settled() }
        LiveTouchPast.shared.stand(by: self)
    }

    /// Where the channel's row is, for its Past Programmes.
    func rowInWindow(of channelID: String) -> CGRect? {
        guard window != nil, let metrics = input?.metrics, let index = onScreen.first(where: { rows[$0]?.item.id == channelID }), let row = rows[index] else { return nil }
        return row.convert(metrics.place(metrics.playingFrame), to: nil)
    }

    /// One answer for each section of each profile: a category has a guide
    /// or not by itself, whatever its playlist's other categories have.
    private var guideKey: String? {
        guard let section = input?.section else { return nil }
        let scope = source.scope()
        switch section {
        case .favourites: return "\(scope)|favourites"
        case .channelGroup(let id): return "\(scope)|own|\(id)"
        case .playlist(let id): return "\(scope)|playlist|\(id)"
        case .group(let id, let group): return "\(scope)|group|\(id)|\(group)"
        case .library: return "\(scope)|library"
        }
    }

    private var isLibrary: Bool { input?.section == .library }

    /// Vivid's own channels, for their own section. A playlist's or
    /// Favourites' list comes from the playlists' store, which isn't asked
    /// for anything while only Vivid's channels are listed.
    static func list(_ section: LiveSection) -> LivePlaylistGuideList {
        guard section == .library else { return LivePlaylistGuideList(section, in: .shared) }
        return LivePlaylistGuideList(items: LiveStore.shared.channels.map { LivePlaylistGuideItem($0) })
    }

    /// Nil until it's been seen either way.
    private var hasGuide: Bool? { guideKey.flatMap { Self.guides[$0] } }

    /// The time bar has its room over the rows unless the section is known
    /// to have no guide. Edit Order's Done button stands there too.
    private var keepsBarRoom: Bool { (hasGuide != false && !items.isEmpty) || input?.isEditing == true }

    /// The list starts under the time bar, and its first row a little lower,
    /// so rows fade out before they reach the bar.
    private func layoutList() {
        guard let metrics = input?.metrics else { return }
        let top = keepsBarRoom ? metrics.headerHeight - LiveTouchPhoneMetrics.fade : 0
        listHost.frame = CGRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
        list.frame = listHost.bounds
        list.contentInset.top = LiveTouchPhoneMetrics.fade
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        listFade.frame = listHost.bounds
        let height = max(1, listHost.bounds.height)
        listFade.locations = [0, NSNumber(value: Double(min(1, LiveTouchPhoneMetrics.fade / height))), 1]
        CATransaction.commit()
    }

    /// Where the list rests: its first row clear of the soft edge.
    private var restY: CGFloat { -list.contentInset.top }

    private var isRightToLeft: Bool { input?.metrics.isRightToLeft ?? false }

    // MARK: Input

    func apply(_ next: LiveTouchPhoneGuideInput) {
        if menuRow != nil {
            waitingInput = next
            return
        }
        guard next != input else { return }
        // Every row is made again for these, the one that's held with them,
        // and it could come back as another channel's.
        if let input, input.metrics != next.metrics || input.section != next.section || input.spoilers != next.spoilers { dropLifted() }
        let previous = input
        input = next
        let isResized = previous?.metrics != next.metrics
        let isAnotherSection = previous?.section != next.section
        // A guide that's new to the page opens where the last layout's was.
        let chosenChannel = place.takeWanted(in: next.section), lastRows = previous == nil ? place.rows(in: next.section) : nil
        if isAnotherSection, previous != nil { place.reset(to: next.section) }
        if isAnotherSection {
            // Vivid's own channels ask nothing of a playlist's guide, so the
            // rows the last section had on screen are told to it as gone.
            if next.section == .library { stopShowing() }
            // Another category starts again at now, with what's known of
            // its own guide.
            chosen = nil
            reach = nil
            reaches = [:]
            stamp += 1
        }
        if isResized { fonts = LiveTouchPhoneFonts(next.metrics) }
        let startsAgain = isResized || isAnotherSection || previous?.spoilers != next.spoilers
        // Before the list is laid out: whether the time bar has its room
        // depends on the section having anything in it.
        if startsAgain { items = source.list(next.section) }
        let wanted = chosenChannel.flatMap { LiveTouchGuidePlace.rows(to: $0, in: items) }, kept = wanted ?? lastRows
        if isResized || isAnotherSection { layoutList() }
        if isAnotherSection { list.contentOffset.y = restY }
        if startsAgain {
            startAgain(at: source.clock(), appears: isAnotherSection && previous != nil, at: kept)
        } else if previous?.listKey != next.listKey || previous?.bottomRoom != next.bottomRoom {
            // Read again while it's moving, the list is taken once it stops.
            if previous?.listKey != next.listKey, !next.section.isPicked, next.section != .library, list.isDragging || list.isDecelerating {
                isListWaiting = true
            } else {
                relist(animated: lifted == nil && next.section.isPicked && previous?.listKey != next.listKey)
            }
        }
        // A channel of the section that's here already, chosen in Search.
        if !startsAgain, let wanted {
            list.contentOffset.y = min(wanted * next.metrics.rowHeight, max(restY, list.contentSize.height - list.bounds.height))
        }
        if previous?.isEditing != next.isEditing { applyEditing(next.isEditing) }
        if isResized || previous?.playing != next.playing || previous?.listKey != next.listKey || isAnotherSection {
            showPlaying(animated: previous != nil && !isResized && !isAnotherSection)
        }
        if previous?.isCovered == true, !next.isCovered { passTime() }
        // Under a picture that fills the screen there's nothing here for
        // VoiceOver.
        accessibilityElementsHidden = next.isCovered
        updateTimer()
        publish()
    }

    /// Lays every row out again: at first, for another section, and at
    /// another size or time format.
    private func startAgain(at date: Date, appears: Bool = false, at kept: CGFloat? = nil) {
        guard let input, fonts != nil else { return }
        now = date
        timeTexts.removeAll()
        refreshTimes()
        for row in rows.values { retire(row) }
        rows.removeAll()
        watched = []
        if appears { known = [] }
        sizeList()
        // The list can have got shorter while another tab was open.
        if let kept, kept > 0 { list.contentOffset.y = min(kept, CGFloat(max(0, items.count - 1))) * input.metrics.rowHeight }
        materialise(appears: appears && !UIAccessibility.isReduceMotionEnabled)
        settled()
    }

    /// Vivid's own channels end with Add Channel, until all ten are taken.
    private var showsAdd: Bool { isLibrary && items.count < LiveStore.maxChannels }

    private func sizeList(glides: Bool = false) {
        guard let input else { return }
        let metrics = input.metrics
        let rows = items.count + (showsAdd ? 1 : 0)
        list.contentSize = CGSize(width: metrics.width, height: CGFloat(rows) * metrics.rowHeight + input.bottomRoom)
        let frame = CGRect(x: 0, y: CGFloat(items.count) * metrics.rowHeight, width: metrics.width, height: metrics.rowHeight)
        let drop = addRow.frame.minY - frame.minY
        let wasShown = !addRow.isHidden
        addRow.isHidden = !showsAdd
        addRow.frame = frame
        if showsAdd, let fonts { addRow.show(channels: items.count, metrics: metrics, fonts: fonts) }
        if glides, wasShown, showsAdd, drop != 0, !UIAccessibility.isReduceMotionEnabled {
            LivePhoneMotion.run(addRow.layer, "transform.translation.y", from: drop, to: 0, duration: 0.42, key: "move")
        }
    }

    /// Vivid's own channels were moved, added or taken away, or what one
    /// says has changed. Each row glides to where its channel is now, and
    /// says what its channel says now.
    private func reorder(rowHeight height: CGFloat) {
        guard let input else { return }
        let moves = !UIAccessibility.isReduceMotionEnabled
        var byID: [String: LiveTouchPhoneRow] = [:]
        for row in rows.values {
            if byID[row.item.id] == nil { byID[row.item.id] = row } else { retire(row) }
        }
        rows.removeAll()
        for index in wanted {
            let item = items[index]
            guard let row = byID.removeValue(forKey: item.id) else { continue }
            let drop = row.frame.minY - CGFloat(index) * height
            rows[index] = row
            if row.item != item {
                fill(row, item, index)
            } else {
                row.index = index
                row.frame.origin.y = CGFloat(index) * height
                read(row, animated: true)
                row.setTuned(item.id == input.playing, animated: true)
            }
            if moves, drop != 0 { LivePhoneMotion.run(row.layer, "transform.translation.y", from: drop, to: 0, duration: 0.42, key: "move") }
        }
        for row in byID.values { retire(row) }
    }

    /// The list was read again, sorted or reordered. Rows that still show
    /// the same channel keep everything they've drawn.
    private func relist(animated: Bool) {
        guard let input else { return }
        isListWaiting = false
        let old = items, height = input.metrics.rowHeight, offset = list.contentOffset.y
        let hadRoom = keepsBarRoom
        items = source.list(input.section)
        // The order came in from another device while a favourite was held:
        // the row would be given another channel, and the next step of the
        // drag would move that one. The lift ends, and the order stays as it
        // came in.
        if let held = lifted, !LiveTouchChannels.isHeld(held.row.item.id, at: held.row.index, in: (0..<items.count).map { items[$0].id }) {
            dropLifted()
        }
        // A favourite that has gone, or a channel that was hidden, takes its
        // own guide with it. How far the guide goes is then what the ones that
        // are left say.
        let lostOne = input.section != .library && forgetReaches()
        if lostOne, reach == nil, let key = guideKey { Self.guides[key] = nil }
        if keepsBarRoom != hadRoom { layoutList() }
        sizeList(glides: true)
        if input.section == .library, height > 0 {
            reorder(rowHeight: height)
        } else if input.section.isPicked || height <= 0 {
            for (index, row) in rows {
                guard let item = items.item(at: index) else {
                    rows[index] = nil
                    retire(row)
                    continue
                }
                if row.item != item { fill(row, item, index) }
            }
        } else {
            follow(from: old, rowHeight: height, offset: offset)
        }
        // One that's back from being hidden fades in where it was.
        materialise(appears: isOneMore(than: old) && !UIAccessibility.isReduceMotionEnabled)
        if lostOne {
            // Every row there is, as one kept ready beside the screen isn't
            // read again when it comes on.
            for row in rows.values { read(row, animated: false) }
            refreshTimes()
            // A time that's no longer offered isn't still chosen.
            if times.kept(chosen) != chosen { choose(nil, animated: false) }
            publish()
        }
        if animated, !UIAccessibility.isReduceMotionEnabled {
            LivePhoneMotion.run(list.layer, "opacity", from: 0.3, to: 1, duration: 0.24)
        }
        settled()
    }

    /// A playlist was read again. Whoever is browsing keeps the channel at the
    /// top of the screen, and each row goes to where its channel is now.
    /// When it's one channel that was hidden or shown again, the others glide
    /// from where they were on screen, at `offset`.
    private func follow(from old: LivePlaylistGuideList, rowHeight height: CGFloat, offset: CGFloat) {
        let glides = (isOneMore(than: old) || old.count == items.count + 1) && !UIAccessibility.isReduceMotionEnabled
        let first = min(max(0, old.count - 1), max(0, Int((max(0, list.contentOffset.y) / height).rounded(.up))))
        if let place = items.place(of: first, from: old), place != first {
            let furthest = max(restY, list.contentSize.height - list.bounds.height)
            isFollowing = true
            list.contentOffset.y = min(max(restY, list.contentOffset.y + CGFloat(place - first) * height), furthest)
            isFollowing = false
        }
        var known: [String: LiveTouchPhoneRow] = [:]
        for row in rows.values {
            if known[row.item.id] == nil { known[row.item.id] = row } else { retire(row) }
        }
        rows.removeAll()
        for index in wanted {
            let item = items[index]
            guard let row = known.removeValue(forKey: item.id) else { continue }
            rows[index] = row
            let drop = (row.frame.minY - offset) - (CGFloat(index) * height - list.contentOffset.y)
            if glides, abs(drop) > 0.5 { LivePhoneMotion.run(row.layer, "transform.translation.y", from: drop, to: 0, duration: 0.3, key: "move") }
            if row.item != item {
                fill(row, item, index)
            } else if row.index != index {
                row.index = index
                row.frame.origin.y = CGFloat(index) * height
            }
        }
        for row in known.values { retire(row) }
    }

    /// Whether a playlist's list has just the one channel more than it had.
    private func isOneMore(than old: LivePlaylistGuideList) -> Bool {
        input?.section.playlistID != nil && old.count > 0 && items.count == old.count + 1
    }

    // MARK: Rows

    /// The rows that are on screen, and a screen either side.
    private var wanted: Range<Int> {
        guard let metrics = input?.metrics, metrics.rowHeight > 0, !items.isEmpty else { return 0..<0 }
        let height = max(list.bounds.height, metrics.rowHeight)
        let first = Int(((list.contentOffset.y - height) / metrics.rowHeight).rounded(.down))
        let last = Int(((list.contentOffset.y + 2 * height) / metrics.rowHeight).rounded(.up))
        return rows(from: first, to: last)
    }

    /// The rows from `first` up to `last` that there are. Past the last row,
    /// in the room under it or beside Add Channel, that's none: the start is
    /// held inside the list too, so the range is never back to front.
    private func rows(from first: Int, to last: Int) -> Range<Int> {
        let lower = min(max(0, first), items.count)
        return lower..<min(items.count, max(lower, last))
    }

    private var onScreen: Range<Int> {
        guard let metrics = input?.metrics, metrics.rowHeight > 0, !items.isEmpty else { return 0..<0 }
        let first = Int((list.contentOffset.y / metrics.rowHeight).rounded(.down))
        let last = Int(((list.contentOffset.y + list.bounds.height) / metrics.rowHeight).rounded(.up))
        return rows(from: first, to: last)
    }

    /// Makes the rows near the screen exist, and gives the others back to be
    /// used again. Nothing here grows with the length of the list.
    private func materialise(appears: Bool = false) {
        guard let input, let fonts else { return }
        let metrics = input.metrics
        let range = wanted
        for (index, row) in rows where !range.contains(index) && row !== lifted?.row {
            rows[index] = nil
            retire(row)
        }
        let first = onScreen.lowerBound
        for index in range where rows[index] == nil {
            let row = spareRows.popLast() ?? LiveTouchPhoneRow(metrics: metrics, fonts: fonts)
            row.guide = self
            row.isHidden = false
            rows[index] = row
            if row.superview == nil { list.addSubview(row) }
            fill(row, items[index], index)
            if appears { row.appear(delay: Double(max(0, index - first)) * 0.03) }
        }
        let elements: [UIView] = rows.keys.sorted().compactMap { rows[$0] }
        list.accessibilityElements = showsAdd ? elements + [addRow] : elements
    }

    private func fill(_ row: LiveTouchPhoneRow, _ item: LivePlaylistGuideItem, _ index: Int) {
        guard let input, let fonts else { return }
        let metrics = input.metrics
        row.frame = CGRect(x: 0, y: CGFloat(index) * metrics.rowHeight, width: metrics.width, height: metrics.rowHeight)
        row.configure(item, index: index, metrics: metrics, fonts: fonts, isEditing: input.isEditing)
        read(row, animated: false)
        row.setTuned(item.id == input.playing, animated: false)
        showLogo(on: row, animated: false)
    }

    /// Looks up what one row says at the chosen time: what's on then, and
    /// what follows. One channel's stretch of the guide in memory, and
    /// nothing else.
    private func read(_ row: LiveTouchPhoneRow, animated: Bool) {
        guard row.item.kind != .heading else { return }
        let time = chosen ?? now
        let result = source.read(row.item, time, time.addingTimeInterval(Self.window))
        // A channel named for an event says it whatever time is chosen, and
        // one with no time in its name counts for nothing in the time bar.
        let event = source.event(row.item)
        var content = event.map { $0.start == nil } == true ? .nothing : LiveTouchNowNext(result.programmes, at: time, runsOn: row.item.kind == .own)
        if let event {
            switch event.stage(at: now) {
            // The minutes until it starts count down.
            case .upcoming: content.until = now.addingTimeInterval(wait(from: now) - 0.02)
            case .live, .unplaced: content.until = event.ends ?? .distantFuture
            case .over, .none: content.until = .distantFuture
            }
        }
        // A playlist's channel says nothing until its guide has been read,
        // so its name isn't seen moving as the titles arrive.
        let isKnown = row.item.kind != .broadcast || known.contains(row.item.id) || content.reach != nil || source.isKnown(row.item)
        if isKnown, row.item.kind == .broadcast { known.insert(row.item.id) }
        row.revision = result.revision
        row.stamp = stamp
        row.readAt = time
        row.show(content, message: row.item.kind == .own ? result.words : "", isWaiting: !isKnown,
                 chosen: chosen.map { timeText($0) }, event: event.map { .init($0, at: time, now: now) }, hasPast: source.hasPast(row.item), recording: source.recording(row.item, content, chosen), animated: animated)
        if row.item.kind == .own { setArt(on: row, for: content.on?.title, animated: animated) }
        if let end = content.reach {
            let before = reaches.updateValue(end, forKey: row.item.id)
            saw(guideTo: end)
            // It was the furthest, and ends sooner now.
            if let before, before > end, before == reach { settleReach() }
        } else if reaches[row.item.id] != nil, event != nil || source.isKnown(row.item) {
            // It had something on, and has nothing now.
            reaches[row.item.id] = nil
            settleReach()
        }
    }

    /// Takes out the channels that have left the list. False when none of them
    /// had a guide.
    private func forgetReaches() -> Bool {
        guard !reaches.isEmpty else { return false }
        var left: [String: Date] = [:]
        // A list can have 50,000 channels, and only a few have been seen.
        for index in 0..<items.count {
            let id = items[index].id
            guard let end = reaches[id] else { continue }
            left[id] = end
            if left.count == reaches.count { return false }
        }
        reaches = left
        reach = left.values.max()
        return true
    }

    /// Once the rows that are being read are done: the time bar ends where the
    /// furthest channel does, and goes when there's none.
    private func settleReach() {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(reachSettled), object: nil)
        perform(#selector(reachSettled), with: nil, afterDelay: 0)
    }

    @objc private func reachSettled() {
        let furthest = reaches.values.max()
        guard input != nil, furthest != reach else { return }
        reach = furthest
        refreshTimes()
        if furthest == nil, let key = guideKey {
            Self.guides[key] = nil
            waitToSettle()
        }
        // A time that's no longer offered isn't still chosen.
        if times.kept(chosen) != chosen { choose(nil) }
        publish()
    }

    /// A programme was found, so the section has a guide, and it goes at
    /// least this far.
    private func saw(guideTo end: Date) {
        if reach.map({ end > $0 }) ?? true {
            reach = end
            refreshTimes()
        }
        setHasGuide(true)
    }

    /// Shows or takes away the time bar's room. The rows on screen stay
    /// where they are if the list has been scrolled.
    private func setHasGuide(_ has: Bool) {
        guard let key = guideKey, Self.guides[key] != has else { return }
        let hadRoom = keepsBarRoom
        Self.guides[key] = has
        publish()
        guard keepsBarRoom != hadRoom, laidOut != .zero else { return }
        let before = listHost.frame.minY
        let wasAtRest = list.contentOffset.y <= restY + 0.5
        let move = {
            self.layoutList()
            if !wasAtRest { self.list.contentOffset.y += self.listHost.frame.minY - before }
        }
        if wasAtRest, window != nil, !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.3, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut], animations: move)
        } else {
            move()
        }
    }

    /// A channel nothing arrived for has no guide. The service is asked for a
    /// few at a time once the rows are still, so that's known when there's
    /// nothing left being read for them.
    private func settleRows() {
        settling = nil
        guard window != nil, !list.isDragging, !list.isDecelerating else { return }
        let waiting = onScreen.compactMap { rows[$0] }.filter { $0.item.kind == .broadcast && !known.contains($0.item.id) }
        guard waiting.isEmpty || !source.isReading() else { return waitToSettle() }
        for row in waiting {
            known.insert(row.item.id)
            read(row, animated: true)
        }
        // Every row on screen has been asked about and none has a
        // programme: until one turns up, this section has no guide.
        // Vivid's own channels always have a timetable, once it has loaded.
        if hasGuide == nil, !items.isEmpty, !isLibrary { setHasGuide(false) }
    }

    private func waitToSettle() {
        settling?.invalidate()
        let timer = Timer(timeInterval: 1.2, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.settleRows() }
        }
        RunLoop.main.add(timer, forMode: .common)
        settling = timer
    }

    private func retire(_ row: LiveTouchPhoneRow) {
        row.isHidden = true
        row.layer.removeAllAnimations()
        if row === hiddenRow { row.removeFromSuperview() } else { spareRows.append(row) }
    }

    /// The list stands still: the rows on screen are told to the guide's
    /// data, watched for their guide arriving, and their logos are read.
    private func settled() {
        remember()
        guard let input, window != nil else { return }
        if isListWaiting {
            relist(animated: false)
            return showPlaying(animated: false)
        }
        // Rows aren't looked at as time passes while the list moves, and what
        // one that stayed on screen says may have ended, or begun.
        now = source.clock()
        for index in onScreen {
            if let row = rows[index], needsReading(row) { read(row, animated: true) }
        }
        logoReach.stop()
        let shown = onScreen.compactMap { items.item(at: $0) }.filter { $0.kind != .heading }
        if !isLibrary { tellShowing(shown.filter { $0.kind == .broadcast }.map(\.id), isMoving: false) }
        watch(shown)
        let near = wanted.compactMap { rows[$0]?.logoAddress }
        logos.want(shown.compactMap(\.logoURL) + near, room: LiveTouchPhoneMetrics.logoRoom, scale: traitCollection.displayScale)
        _ = input
        waitToSettle()
    }

    /// Tells the playlists' guide which of its rows are on screen, which it
    /// keeps asking the service about.
    private func tellShowing(_ ids: [String], isMoving: Bool) {
        isShowingRows = true
        source.showing(ids, isMoving)
    }

    /// Multiview has finished with the playlists' guide. A list that's moving
    /// says so itself as it stops.
    @objc private func guideIsFree() {
        if isShowingRows, window != nil, !list.isDragging, !list.isDecelerating { settled() }
    }

    /// No row of a playlist's is on screen any more.
    private func stopShowing() {
        guard isShowingRows else { return }
        isShowingRows = false
        source.showing([], false)
    }

    /// Notes how far down the guide is, for the next layout and the next
    /// reading of the list.
    private func remember() {
        guard let input, lifted == nil else { return }
        place.remember(input.section, offset: max(0, list.contentOffset.y), rowHeight: input.metrics.rowHeight)
    }

    private func moving() {
        if !isLibrary { tellShowing(onScreen.compactMap { items.item(at: $0) }.filter { $0.kind == .broadcast }.map(\.id), isMoving: true) }
        // Logos are read a screen or two ahead, so they're there first.
        guard let rowHeight = input?.metrics.rowHeight,
              let ahead = logoReach.rows(onScreen: onScreen, y: list.contentOffset.y, rowHeight: rowHeight, count: items.count,
                                         at: CACurrentMediaTime()) else { return }
        logos.want(ahead.compactMap { items.item(at: $0)?.logoURL }, room: LiveTouchPhoneMetrics.logoRoom, scale: traitCollection.displayScale)
    }

    /// Reads a row again when its guide arrives or changes.
    ///
    /// One of Vivid's own is watched for everything its row is read from:
    /// what it has loaded, its titles and their artwork, and what's really
    /// playing on it. A status, a logo found later and the playing title's
    /// real times change what the row says without moving its revision, in
    /// My Channels and in Favourites alike. Nothing watched the row while
    /// it stood beside the screen or the list moved, so it's read once more
    /// as the watching starts.
    private func watch(_ shown: [LivePlaylistGuideItem]) {
        let ids = Set(shown.map(\.id))
        let new = shown.filter { !watched.contains($0.id) }
        watched = ids
        let time = chosen ?? now
        for item in new {
            let revision = source.revision, isKnown = source.isKnown, listing = source.read
            withObservationTracking {
                _ = (revision(item), isKnown(item))
                if item.kind == .own { _ = listing(item, time, time.addingTimeInterval(Self.window)) }
            } onChange: { [weak self] in
                Task { @MainActor in self?.rowChanged(item.id) }
            }
            if item.kind == .own, let row = rows.values.first(where: { $0.item.id == item.id }) { read(row, animated: true) }
        }
    }

    private func rowChanged(_ id: String) {
        guard watched.remove(id) != nil else { return }
        if let row = rows.values.first(where: { $0.item.id == id }) { read(row, animated: true) }
        guard !list.isDragging, !list.isDecelerating else { return }
        let shown = onScreen.compactMap { items.item(at: $0) }.filter { $0.kind != .heading }
        watch(shown)
    }

    private func showLogo(on row: LiveTouchPhoneRow, animated: Bool) {
        switch logos.look(row.logoAddress, room: LiveTouchPhoneMetrics.logoRoom, scale: traitCollection.displayScale) {
        case .none: showBackdrop(on: row, animated: animated)
        // One of Vivid's own keeps the last title's tile until this one's is
        // ready, so it changes once.
        case .waiting: if row.item.kind != .own { row.showLogo(nil, isMissing: false) }
        case .ready(let image): row.showLogo(image, isMissing: false, animated: animated)
        }
    }

    /// A title with no logo has its backdrop in the tile, and one with
    /// neither has Live's symbol. A playlist's channel has no backdrop.
    private func showBackdrop(on row: LiveTouchPhoneRow, animated: Bool) {
        guard let address = row.backdropAddress else { return row.showLogo(nil, isMissing: true, animated: animated) }
        if let image = backdrops[address] { return row.showBackdrop(image, animated: animated) }
        guard !readingBackdrops.contains(address) else { return }
        readingBackdrops.insert(address)
        let scale = traitCollection.displayScale, tile = LiveTouchPhoneMetrics.tileSize
        Task { [weak self] in
            let image = await LiveWideImage.load(address, pixelSize: CGSize(width: tile.width * scale, height: tile.height * scale))
            guard let self else { return }
            self.readingBackdrops.remove(address)
            if self.backdrops.count > 60 { self.backdrops.removeAll() }
            if let image { self.backdrops[address] = image }
            for row in self.rows.values where row.backdropAddress == address && row.logoAddress.map({ self.hasNoLogo($0) }) ?? true {
                if let image { row.showBackdrop(image, animated: true) } else { row.showLogo(nil, isMissing: true, animated: true) }
            }
        }
    }

    private func hasNoLogo(_ address: String) -> Bool {
        if case .none = logos.look(address, room: LiveTouchPhoneMetrics.logoRoom, scale: traitCollection.displayScale) { return true }
        return false
    }

    /// The tile of one of Vivid's own channels follows the title its row
    /// shows: the title's logo, which is a series' own for an episode.
    private func setArt(on row: LiveTouchPhoneRow, for title: LiveTitle?, animated: Bool) {
        let logo = title?.logoURL.flatMap { Self.artAddress($0) }
        let backdrop = title?.backdropURL
        guard logo != row.logoAddress || backdrop != row.backdropAddress || title == nil else { return }
        row.logoAddress = logo
        row.backdropAddress = backdrop
        guard title != nil else { return row.showLogo(nil, isMissing: true, animated: animated) }
        showLogo(on: row, animated: animated)
        if logo != nil, !list.isDragging, !list.isDecelerating { wantLogos() }
    }

    /// A title's artwork may be given from its server's root.
    private static func artAddress(_ raw: String) -> String? {
        guard !raw.isEmpty else { return nil }
        let base = MediaServerProvider.active == .silo ? URL(string: ServerRegistry.shared.activeServerRoute) : nil
        return SiloAPICompatibility.artworkURL(raw, relativeTo: base)?.absoluteString
    }

    private func wantLogos() {
        let near = wanted.compactMap { rows[$0]?.logoAddress }
        logos.want(near, room: LiveTouchPhoneMetrics.logoRoom, scale: traitCollection.displayScale)
    }

    private func logoArrived(_ address: String) {
        for row in rows.values where row.logoAddress == address { showLogo(on: row, animated: true) }
    }

    // MARK: What's playing

    /// The channel in the preview has its row on a lighter shape.
    private func showPlaying(animated: Bool) {
        guard let input else { return }
        for row in rows.values { row.setTuned(row.item.id == input.playing, animated: animated) }
    }

    // MARK: Time

    func timeText(_ date: Date) -> String {
        let minute = Int((date.timeIntervalSince1970 / 60).rounded(.down))
        if let text = timeTexts[minute] { return text }
        if timeTexts.count > 4000 { timeTexts.removeAll(keepingCapacity: true) }
        let text = LivePhoneText.time(date)
        timeTexts[minute] = text
        return text
    }

    /// What a row calls a title: one of Vivid's own by its channel's rule,
    /// a playlist's as its guide has it.
    func titleText(_ programme: LiveProgramme, in item: LivePlaylistGuideItem) -> String {
        guard item.kind == .own, let channel = LiveStore.shared.channel(item.id) else { return programme.title.title }
        return LivePhoneText.rowTitle(programme, in: channel)
    }

    /// What VoiceOver calls it. A channel of several series shows only the
    /// series, so which episode it is goes after that.
    func spokenTitle(_ programme: LiveProgramme, in item: LivePlaylistGuideItem) -> String {
        let title = titleText(programme, in: item)
        guard item.kind == .own, programme.episode != nil, title == programme.title.title else { return title }
        return "\(title), \(LivePhoneText.detail(programme))"
    }

    /// The half hours on offer, again: time has passed, or more of the
    /// guide has been seen.
    private func refreshTimes() {
        let next = LiveTouchTimes(now: now, reach: reach, calendar: source.calendar)
        let isSame = next.slots == times.slots
        times = next
        if !isSame { publish() }
    }

    /// Tells the page's time bar what there is to choose and what's chosen.
    private func publish() {
        let slots = times.slots.map { LiveTouchPhoneGuideModel.Slot(date: $0, title: times.title(of: $0, calendar: source.calendar)) }
        if model.slots != slots { model.slots = slots }
        if model.chosen != chosen { model.chosen = chosen }
        // A bar with nothing but Now in it chooses nothing.
        let shows = hasGuide == true && !slots.isEmpty && input?.isEditing != true && !items.isEmpty
        if model.showsBar != shows { model.showsBar = shows }
    }

    /// Every row on screen says what's on at `time`, and what follows it.
    /// Nil is now. The words change where they stand: no row moves, and the
    /// list stays where it is.
    func choose(_ time: Date?, animated: Bool = true) {
        let time = times.kept(time)
        guard time != chosen else { return }
        chosen = time
        stamp += 1
        publish()
        for index in onScreen {
            if let row = rows[index] { read(row, animated: animated) }
        }
    }

    /// One time on, or one back. False when there was nowhere to go.
    @discardableResult
    func step(forward: Bool) -> Bool {
        guard case .to(let time) = times.step(from: chosen, forward: forward) else { return false }
        choose(time)
        return true
    }

    /// Rows that were off screen when the time changed catch up as they
    /// come on.
    private func catchUp() {
        let shown = onScreen
        defer { caughtUp = shown }
        for index in shown {
            guard let row = rows[index] else { continue }
            // A row that has just come on is checked in full: nothing looked
            // at it while it waited beside the screen. The others are looked
            // at as time passes.
            guard row.stamp != stamp || (!caughtUp.contains(index) && needsReading(row)) else { continue }
            now = source.clock()
            read(row, animated: false)
        }
    }

    /// Whether what a row says may no longer be true: another time was
    /// chosen since, its title has ended or the clock was set back to before
    /// it, or its guide, or whether it keeps its past, has changed. An event ends whatever time is chosen.
    /// A row kept ready beside the screen isn't looked at as time passes, so
    /// this is asked as it comes on, and before a tap is taken at its word.
    private func needsReading(_ row: LiveTouchPhoneRow) -> Bool {
        guard row.item.kind != .heading else { return false }
        let time = source.clock()
        let isOver = (chosen == nil || row.content.on == nil || row.event != nil) && (row.content.until <= time || time < row.readAt)
        return isOver || row.stamp != stamp || source.revision(row.item) != row.revision || source.hasPast(row.item) != row.hasPast
    }

    @objc private func timeFormatChanged() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.dropLifted()
            self.startAgain(at: self.source.clock())
            // The same half hours are written another way now.
            self.publish()
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateTimer()
        if window == nil {
            // Leaving the page goes back to now.
            choose(nil, animated: false)
            menuRow = nil
            watched = []
            settling?.invalidate()
            settling = nil
            logos.stop()
            stopShowing()
        } else {
            settled()
            LiveTouchPast.shared.stand(by: self)
        }
    }

    private var runs: Bool { window != nil && input?.isActive == true && input?.isCovered == false }

    /// The clock runs only while the page can be seen.
    private func updateTimer() {
        guard runs != (timer != nil) else { return }
        timer?.invalidate()
        timer = nil
        guard runs else { return }
        DispatchQueue.main.async { [weak self] in self?.passTime() }
        schedule()
    }

    /// Wakes as each minute begins, which is when a programme can end.
    private func schedule() {
        timer?.invalidate()
        let timer = Timer(timeInterval: wait(from: source.clock()), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.passTime() }
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// How long until the next minute begins.
    func wait(from date: Date) -> TimeInterval {
        let second = date.timeIntervalSince1970.truncatingRemainder(dividingBy: 60)
        return max(0.1, 60 - second + 0.02)
    }

    /// Now follows the clock. A half hour that has passed drops off the
    /// bar, and if it was the chosen one the guide is back at now. Rows
    /// whose programme has ended, or whose guide has changed, are looked up
    /// again: only those on screen, and never while the list moves.
    func passTime() {
        defer { if runs { schedule() } }
        guard input != nil else { return }
        now = source.clock()
        refreshTimes()
        if times.kept(chosen) != chosen { choose(nil) }
        guard !list.isDragging, !list.isDecelerating else { return }
        for index in onScreen {
            if let row = rows[index], needsReading(row) { read(row, animated: true) }
        }
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        guard scrollView === list, let input else { return }
        loop.dragBegan(in: list, room: input.bottomRoom, isAllowed: !input.isEditing)
    }

    /// Pulled past its end: the first channel, at the time that's chosen.
    private func goRound() {
        LiveTouchLoop.goRound(listHost) { [self] in
            // Stops the spring back from the end.
            list.setContentOffset(CGPoint(x: 0, y: restY), animated: false)
            loop.reset()
        }
        settled()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === list, !isFollowing else { return }
        loop.scrolled()
        materialise()
        catchUp()
        if list.isDragging || list.isDecelerating {
            moving()
        } else {
            // Moved by something other than a finger: VoiceOver's scroll,
            // or a row it brought into view. Nothing says when that ends, so
            // the rows are told to the guide once they've stood a moment.
            NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(stoodStill), object: nil)
            perform(#selector(stoodStill), with: nil, afterDelay: 0.2)
        }
        remember()
    }

    @objc private func stoodStill() {
        if !list.isDragging, !list.isDecelerating { settled() }
    }

    /// Where a fling will come to rest is known as the finger lets go.
    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        // Once the list is done with this touch.
        if scrollView === list, loop.dragEnds(velocity: velocity) { DispatchQueue.main.async { [weak self] in self?.goRound() } }
        guard let rowHeight = input?.metrics.rowHeight, rowHeight > 0 else { return }
        let y = max(0, targetContentOffset.pointee.y), first = Int(y / rowHeight)
        logoReach.landing = first..<max(first, Int(((y + list.bounds.height) / rowHeight).rounded(.up)))
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { settled() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { settled() }

    // MARK: Touches

    /// A swipe towards the leading side goes on to the next time, and the
    /// other way goes back: one step a swipe, with the words giving a little
    /// under the finger. At the last time they only resist. Back from now
    /// opens the sidebar, which follows the finger as it does from its
    /// handle.
    @objc private func swiped(_ pan: UIPanGestureRecognizer) {
        let side: CGFloat = isRightToLeft ? -1 : 1
        let travel = pan.translation(in: self).x
        let x = pan.location(in: self).x * side
        let sidebar = LiveTouchSidebarStage.shared.controller
        switch pan.state {
        case .began:
            sidebarDrag = nil
            click.prepare()
            let startsForward = LiveTouchTimes.isForward(travel: pan.velocity(in: self).x, isRightToLeft: isRightToLeft)
            if chosen == nil, !startsForward, let sidebar, sidebar.beginDrag() { sidebarDrag = x }
        case .changed:
            if let start = sidebarDrag {
                sidebar?.drag(by: x - start)
            } else {
                give(to: travel)
            }
        case .ended, .cancelled, .failed:
            if let start = sidebarDrag {
                sidebarDrag = nil
                sidebar?.endDrag(by: x - start, velocity: pan.velocity(in: self).x * side)
                return
            }
            let speed = pan.velocity(in: self).x
            // Far enough, or a flick the same way.
            let isMeant = abs(travel) > 44 || (abs(travel) > 12 && abs(speed) > 320 && (speed > 0) == (travel > 0))
            if pan.state == .ended, isMeant, step(forward: LiveTouchTimes.isForward(travel: travel, isRightToLeft: isRightToLeft)) {
                click.selectionChanged()
            }
            give(to: 0, animated: true)
        default:
            break
        }
    }

    /// How far the words go with a finger that has travelled this far: a
    /// little way towards a time that's there, and less where there's none.
    private func give(to travel: CGFloat, animated: Bool = false) {
        let forward = LiveTouchTimes.isForward(travel: travel, isRightToLeft: isRightToLeft)
        var isOpen = false
        if case .to = times.step(from: chosen, forward: forward) { isOpen = true }
        let most: CGFloat = isOpen ? 18 : 7
        // Eases off towards its most, so it never stops dead.
        let offset = travel == 0 ? 0 : most * tanh(travel / 90)
        let move = { for row in self.rows.values { row.follow(offset) } }
        if animated, !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.32, delay: 0, usingSpringWithDamping: 0.82, initialSpringVelocity: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction], animations: move)
        } else {
            move()
        }
    }

    override func gestureRecognizerShouldBegin(_ recogniser: UIGestureRecognizer) -> Bool {
        guard recogniser === swipe else { return super.gestureRecognizerShouldBegin(recogniser) }
        guard input?.isEditing != true, lifted == nil, menuRow == nil else { return false }
        // Mostly up or down is always the list's.
        let velocity = swipe.velocity(in: self)
        return abs(velocity.x) > abs(velocity.y) * 1.25
    }

    /// The row at a point in the list.
    private func row(at point: CGPoint) -> LiveTouchPhoneRow? {
        guard let metrics = input?.metrics, metrics.rowHeight > 0, point.y >= 0 else { return nil }
        return rows[Int((point.y / metrics.rowHeight).rounded(.down))]
    }

    /// A tap plays the channel as it is now, whatever time is chosen.
    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        guard let input, !input.isEditing else { return }
        let point = gesture.location(in: list)
        if let row = row(at: point) {
            press(row)
        } else if addRow.frame.contains(point) {
            pressAdd()
        }
    }

    /// Add Channel, from a tap or from VoiceOver. False when it isn't there
    /// to be pressed.
    @discardableResult
    private func pressAdd() -> Bool {
        guard let input, !input.isEditing, !addRow.isHidden else { return false }
        onOwn(.add)
        return true
    }

    /// A playlist's channel plays as it is now, whatever time is chosen. One
    /// of Vivid's own, listed with the others, plays what's on now, or with
    /// a later time chosen plays that title from its beginning. One with
    /// nothing to show tries again.
    func press(_ row: LiveTouchPhoneRow) {
        guard let input, !input.isEditing else { return }
        // One of Vivid's own does the same in Favourites as in My Channels.
        guard row.item.kind == .own, let channel = LiveStore.shared.channel(row.item.id) else {
            return LiveTouchChannels.press(row.item)
        }
        // The row may have been waiting beside the screen while its title
        // ended.
        if needsReading(row) {
            now = source.clock()
            read(row, animated: false)
        }
        switch Self.ownTap(on: row.content.on, chosen: chosen, now: source.clock()) {
        case .channel: return LivePlayback.shared.press(channel: channel.id)
        case .fromBeginning(let programme): return LivePlayback.shared.play(programme)
        case .nothing: break
        }
        guard chosen == nil else { return }
        switch LiveStore.shared.status(channel.id) {
        case .failed, .unavailable, .empty: LiveStore.shared.retry(channel.id)
        // Unwatched Only is what emptied it, and is changed there.
        case .allWatched: onOwn(.edit(channel))
        case .loading, .ready: break
        }
    }

    /// What a tap on one of Vivid's own channels plays.
    enum OwnTap: Equatable {
        /// The channel where its timetable is, or full screen if it's playing.
        case channel
        /// A title that isn't on yet, from its beginning.
        case fromBeginning(LiveProgramme)
        case nothing
    }

    /// At Now a tap only ever joins the channel, whatever the row still
    /// says. With a later time chosen, a title that's on now joins it too,
    /// and one that's still to come plays from its beginning.
    static func ownTap(on programme: LiveProgramme?, chosen: Date?, now: Date) -> OwnTap {
        guard let programme else { return .nothing }
        if chosen == nil || programme.isOn(at: now) { return .channel }
        return programme.start > now ? .fromBeginning(programme) : .nothing
    }

    // MARK: Edit Order

    private func applyEditing(_ editing: Bool) {
        if editing { choose(nil, animated: false) }
        layoutList()
        publish()
        for row in rows.values { row.setEditing(editing) }
        if !editing { dropLifted() }
        showPlaying(animated: true)
        UIAccessibility.post(notification: .layoutChanged, argument: nil)
    }

    func gestureRecognizer(_ recogniser: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard recogniser === lift else { return true }
        guard let input, input.isEditing, let row = row(at: touch.location(in: list)), row.item.kind != .heading else { return false }
        // Picked up by its grip, as a list's rows are.
        let x = touch.location(in: row).x
        return isRightToLeft ? x <= input.metrics.gripZone : x >= row.bounds.width - input.metrics.gripZone
    }

    /// A row follows the finger from its grip. The rest dim, and make room
    /// as it passes them. Held near the top or bottom, the list scrolls
    /// under it.
    @objc private func liftChanged(_ recogniser: UILongPressGestureRecognizer) {
        liftTouch = recogniser.location(in: self).y
        switch recogniser.state {
        case .began:
            let point = recogniser.location(in: list)
            guard let row = row(at: point) else { return }
            lifted = (row, point.y, 0)
            list.bringSubviewToFront(row)
            row.setLifted(true, animated: true)
            UIView.animate(withDuration: 0.2) { for other in self.rows.values where other !== row { other.alpha = 0.42 } }
            edgeScroll.start()
        case .changed:
            followLift()
        case .ended, .cancelled, .failed:
            dropLifted()
        default:
            break
        }
    }

    /// Puts the picked-up row under the finger, a place at a time.
    private func followLift() {
        guard var held = lifted, let height = input?.metrics.rowHeight, height > 0 else { return }
        // Its place may have changed on another device since the last step.
        guard LiveTouchChannels.isHeld(held.row.item.id, at: held.row.index, in: LivePlaylistStore.shared.favourites.map(\.id)) else { return dropLifted() }
        let y = list.convert(CGPoint(x: 0, y: liftTouch), from: self).y
        var travel = y - held.startY - CGFloat(held.steps) * height
        while abs(travel) > height / 2 {
            let step = travel > 0 ? 1 : -1
            guard move(held.row, by: step) else { break }
            held.steps += step
            travel -= CGFloat(step) * height
        }
        lifted = held
        held.row.transform = CGAffineTransform(translationX: 0, y: travel)
        for (_, row) in rows where row !== held.row && row.alpha == 1 { row.alpha = 0.42 }
    }

    private func scrollUnderLift(for seconds: CFTimeInterval) {
        guard lifted != nil, let input else { return }
        let bottom = bounds.height - min(input.bottomRoom, bounds.height / 3)
        let speed = LiveTouchEdgeScroll.speed(touch: liftTouch, top: listHost.frame.minY, bottom: bottom)
        guard speed != 0 else { return }
        let limit = max(restY, list.contentSize.height - list.bounds.height)
        let next = min(limit, max(restY, list.contentOffset.y + speed * CGFloat(seconds)))
        guard next != list.contentOffset.y else { return }
        list.contentOffset.y = next
        followLift()
    }

    /// Swaps a picked-up favourite with its neighbour, which slides into the
    /// place it left.
    private func move(_ row: LiveTouchPhoneRow, by step: Int) -> Bool {
        guard let metrics = input?.metrics else { return false }
        let from = row.index, to = from + step
        guard items.indices.contains(to) else { return false }
        let store = LivePlaylistStore.shared
        let before = store.favourites.map(\.id)
        store.moveFavourite(row.item.id, by: step)
        guard store.favourites.map(\.id) != before else { return false }
        if let input { items = source.list(input.section) }
        let other = rows[to]
        rows[to] = row
        rows[from] = other
        row.index = to
        // The picked-up row is moved by a transform as well, so its frame
        // can't be set: that would leave it off its place when it's dropped.
        row.center.y = (CGFloat(to) + 0.5) * metrics.rowHeight
        if let other {
            other.index = from
            let moves = !UIAccessibility.isReduceMotionEnabled
            UIView.animate(withDuration: moves ? 0.3 : 0, delay: 0, options: [.beginFromCurrentState, .curveEaseOut]) {
                other.center.y = (CGFloat(from) + 0.5) * metrics.rowHeight
            }
        }
        return true
    }

    private func dropLifted() {
        edgeScroll.stop()
        guard let held = lifted else { return }
        lifted = nil
        held.row.setLifted(false, animated: true)
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.25, delay: 0, options: [.beginFromCurrentState, .curveEaseOut]) {
            held.row.transform = .identity
            for row in self.rows.values { row.alpha = 1 }
        }
        materialise()
        remember()
    }

    // MARK: The channel's menu

    /// The title a row of Vivid's own says is next. Its menu opens that
    /// title's sheet, as the bar only has the half hours and one that starts
    /// and ends between two of them can't be reached from there.
    private func upNext(on row: LiveTouchPhoneRow) -> LiveProgramme? {
        guard row.item.kind == .own, let next = row.content.next, next.start > source.clock() else { return nil }
        return next
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let input, !input.isEditing, let row = row(at: location), row.item.kind != .heading else { return nil }
        let item = row.item, section = input.section
        if item.kind == .own, let channel = LiveStore.shared.channel(item.id) {
            // With a later time chosen, holding a row is about the title
            // that's on then, which has a sheet of its own. In Favourites
            // as in My Channels.
            if needsReading(row) {
                now = source.clock()
                read(row, animated: false)
            }
            if case .fromBeginning(let programme) = Self.ownTap(on: row.content.on, chosen: chosen, now: source.clock()) {
                DispatchQueue.main.async { [weak self] in self?.onOwn(.programme(programme)) }
                return nil
            }
            let next = upNext(on: row)
            return UIContextMenuConfiguration(identifier: NSNumber(value: row.index), previewProvider: nil) { [weak self] _ in
                let menu = section == .library ? LiveChannelMenu.uiMenu(for: channel, onEdit: { self?.onOwn(.edit(channel)) })
                    : LiveTouchChannels.menu(for: item, in: section) { self?.editOrderAfterMenu = true }
                guard let self, let next else { return menu }
                let open = UIAction(title: titleText(next, in: item), subtitle: timeText(next.start), image: UIImage(systemName: "clock")) { [weak self] _ in
                    self?.onOwn(.programme(next))
                }
                return UIMenu(children: [UIMenu(options: .displayInline, children: [open])] + menu.children)
            }
        }
        // With a later time chosen, recording is about what's on then.
        let held = programme(chosenOn: row), isGap = chosen != nil && held == nil
        return UIContextMenuConfiguration(identifier: NSNumber(value: row.index), previewProvider: nil) { [weak self, weak row] _ in
            LiveTouchChannels.menu(for: item, in: section, held: held, isGap: isGap, onHidden: { self?.hidden(row) }) { self?.editOrderAfterMenu = true }
        }
    }

    /// The list closes up as the menu goes. The system says it has gone most
    /// of a second later, once a row that's staying is back in its place.
    private func hidden(_ row: LiveTouchPhoneRow?) {
        hiddenRow = row
        menuRow = nil
        let waiting = waitingInput
        waitingInput = nil
        if let waiting { apply(waiting) }
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
        highlightPreviewForItemWithIdentifier identifier: any NSCopying
    ) -> UITargetedPreview? {
        liftedRow(identifier)
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
        dismissalPreviewForItemWithIdentifier identifier: any NSCopying
    ) -> UITargetedPreview? {
        hiddenRow == nil ? liftedRow(identifier) : nil
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction, willDisplayMenuFor configuration: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?
    ) {
        menuRow = (configuration.identifier as? NSNumber)?.intValue
        menu = configuration
        hiddenRow = nil
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?
    ) {
        let finish = { [weak self] in
            guard let self else { return }
            guard self.menu === configuration, self.menuRow != nil else { return }
            self.menuRow = nil
            let waiting = self.waitingInput
            self.waitingInput = nil
            if let waiting { self.apply(waiting) }
            if self.editOrderAfterMenu {
                self.editOrderAfterMenu = false
                self.onRequest(.editOrder)
            }
        }
        if let animator { animator.addCompletion(finish) } else { finish() }
    }

    /// The row on a card of its own, as the app's posters and episodes
    /// lift.
    private func liftedRow(_ identifier: any NSCopying) -> UITargetedPreview? {
        guard let index = (identifier as? NSNumber)?.intValue, let row = rows[index], row.window != nil, let metrics = input?.metrics else { return nil }
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = UIColor(Color.vividSurfaceElevated)
        parameters.visiblePath = UIBezierPath(roundedRect: metrics.place(metrics.playingFrame), cornerRadius: LiveTouchPhoneMetrics.playingRadius)
        return UITargetedPreview(view: row, parameters: parameters)
    }

    /// What's on a channel at the later time that's chosen, for a menu that's
    /// about that. Nil at now.
    private func programme(chosenOn row: LiveTouchPhoneRow) -> LiveProgramme? { chosen == nil ? nil : row.content.on }

    // MARK: VoiceOver

    func accessibilityActions(for row: LiveTouchPhoneRow) -> [UIAccessibilityCustomAction] {
        guard let input, row.item.kind != .heading else { return [] }
        if input.isEditing {
            return LiveTouchChannels.moveActions(for: row.item.id) { [weak self] in self?.relist(animated: false) }
        }
        // The menu's first row: the title that's next, which opens its sheet.
        let next = upNext(on: row).map { next in
            UIAccessibilityCustomAction(name: LiveTouchText.next(timeText(next.start), titleText(next, in: row.item))) { [weak self] _ in
                self?.onOwn(.programme(next))
                return true
            }
        }
        if input.section == .library, let channel = LiveStore.shared.channel(row.item.id) {
            // The channel's menu, as VoiceOver actions.
            let actions = LiveChannelMenu.sections(for: channel).joined().map { action in
                UIAccessibilityCustomAction(name: action.title) { [weak self] _ in
                    LiveChannelMenu.perform(action, on: channel, onEdit: { self?.onOwn(.edit(channel)) })
                    return true
                }
            }
            // Add to Favourites, only once there's a playlist.
            return (next.map { [$0] } ?? []) + LiveFavouriteMark.adding(to: actions, for: channel)
        }
        let place = row.index
        return (next.map { [$0] } ?? []) + LiveTouchChannels.actions(for: row.item, in: input.section, held: programme(chosenOn: row), isGap: chosen != nil && row.content.on == nil, onHidden: { [weak self] in
            guard let self else { return }
            // Not once the page comes round to it: VoiceOver goes on to the
            // channel that has taken its place.
            relist(animated: false)
            UIAccessibility.post(notification: .layoutChanged, argument: rows[min(place, max(0, items.count - 1))])
        }) { [weak self] in self?.onRequest(.editOrder) }
    }

    // MARK: The line-up's landing

    /// Brings a new or edited channel's row into sight, at now, for its
    /// titles to fly to.
    func arrive(_ channel: LiveChannel) {
        guard isLibrary else { return }
        choose(nil, animated: false)
        // The page may not have caught up with the store yet.
        relist(animated: false)
        layoutIfNeeded()
        guard let index = items.index(of: channel.id), let height = input?.metrics.rowHeight else { return }
        let limit = max(restY, list.contentSize.height - list.bounds.height)
        list.setContentOffset(CGPoint(x: 0, y: min(max(restY, CGFloat(index) * height - 130), limit)), animated: false)
        materialise()
        if !UIAccessibility.isReduceMotionEnabled { rows[index]?.arrive() }
    }

    /// Where a title's words are in the window, or nil when no row on screen
    /// shows it.
    func titleRect(_ id: LiveProgramme.ID) -> CGRect? {
        for index in onScreen {
            guard let row = rows[index], let rect = row.titleRect(id) else { continue }
            return row.convert(rect, to: nil)
        }
        return nil
    }

    /// A three-finger swipe sideways goes one time on or back, as a finger's
    /// swipe does.
    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        let later: UIAccessibilityScrollDirection = isRightToLeft ? .right : .left
        let earlier: UIAccessibilityScrollDirection = isRightToLeft ? .left : .right
        guard direction == later || direction == earlier else { return super.accessibilityScroll(direction) }
        // Edit Order has no times: the bar is away, and a time chosen behind
        // it would still be chosen after Done.
        guard input?.isEditing != true, step(forward: direction == later) else { return false }
        UIAccessibility.post(notification: .pageScrolled, argument: chosen.map { timeText($0) } ?? LiveTouchText.now)
        return true
    }

    /// For tests: the list of channels, which scrolls up and down.
    var channelScroller: UIScrollView { list }

    /// For tests: how many rows exist, in use and waiting to be used again.
    var load: (rows: Int, spare: Int) { (rows.count, spareRows.count) }

    /// For tests: whether Add Channel stands under the rows.
    var showsAddChannel: Bool { !addRow.isHidden }

    /// For tests: nothing remembered of any section's guide.
    static func forgetGuides() { guides = [:] }
}

/// What Vivid's own channels ask of the page from their guide.
enum LiveOwnChannelRequest {
    /// A title that isn't on yet, which has a sheet of its own.
    case programme(LiveProgramme)
    case edit(LiveChannel)
    case add
}

/// What the page knows of a guide on iPhone: the times its bar offers and
/// the one that's chosen.
@MainActor
@Observable
final class LiveTouchPhoneGuideModel {
    struct Slot: Identifiable, Equatable {
        let date: Date
        /// As the bar says it: "5:30", or "Fri 12:00".
        let title: String
        var id: Date { date }
    }

    /// The half hours after now.
    var slots: [Slot] = []
    /// Nil is now.
    var chosen: Date?
    /// False in Edit Order, and for a section with no guide.
    var showsBar = false
    @ObservationIgnored weak var view: LiveTouchPhoneGuideView?

    func choose(_ time: Date?) { view?.choose(time) }
    func arrive(_ channel: LiveChannel) { view?.arrive(channel) }
    func titleRect(_ id: LiveProgramme.ID) -> CGRect? { view?.titleRect(id) }
}

/// A drag that starts on a row scrolls like any other.
private final class LiveTouchScroller: UIScrollView {
    override func touchesShouldCancel(in view: UIView) -> Bool { true }
}

/// The guide on a SwiftUI page.
struct LiveTouchPhoneGuide: View {
    let model: LiveTouchPhoneGuideModel
    let place: LiveTouchGuidePlace
    let section: LiveSection
    let metrics: LiveTouchPhoneMetrics
    let bottomRoom: CGFloat
    let isEditingOrder: Bool
    let onRequest: (LiveTouchGuideRequest) -> Void
    var onOwn: (LiveOwnChannelRequest) -> Void = { _ in }
    @State private var settings = PlayerSettings.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        LiveTouchPhoneGuideBridge(
            model: model,
            place: place,
            input: LiveTouchPhoneGuideInput(
                section: section,
                listKey: Self.listKey(section),
                playing: LiveTouchChannels.playingID,
                metrics: metrics,
                spoilers: "\(settings.episodeSpoilerScope) \(settings.hidesEpisodeTitles)",
                bottomRoom: bottomRoom,
                isActive: scenePhase == .active,
                isCovered: LiveBroadcastPlayback.shared.phase == .fullScreen || LivePlayback.shared.phase == .fullScreen,
                isEditing: isEditingOrder,
                opened: LiveOpening.shared.count
            ),
            onRequest: onRequest,
            onOwn: onOwn
        )
    }

    /// What tells one reading of a section's list from another, without
    /// going through a playlist's channels.
    @MainActor
    static func listKey(_ section: LiveSection) -> String {
        let store = LivePlaylistStore.shared
        switch section {
        case .library:
            // Everything a row of Vivid's own says: which channels, in what
            // order and by what name, which another device can change, what
            // each has loaded and what's really playing.
            let library = LiveStore.shared
            let airing = LivePlayback.shared.airing
            return library.channels.map { "\($0.id).\($0.seed).\(library.status($0.id)).\(library.revision($0.id))\u{1F}\($0.name)" }
                .joined(separator: "|") + "|\(airing?.id ?? "")"
        case .favourites, .channelGroup:
            return favouritesKey(store.channels(in: section)) + namesKey(section, in: store)
        case .playlist(let id), .group(let id, _):
            return "\(id)|\(store.listVersion(of: id))" + namesKey(section, in: store)
        }
    }
}

extension LiveTouchPhoneGuide {
    /// The viewer's own names for what a section lists.
    private static func namesKey(_ section: LiveSection, in store: LivePlaylistStore) -> String {
        store.channelNames(in: section).sorted { $0.key < $1.key }.map { "|\($0.key)\u{1F}\($0.value)" }.joined()
    }

    /// Everything a favourite's row draws from the list: which channels, in
    /// what order, and each one's name, logo and past, which sync can bring
    /// later than the channel itself.
    static func favouritesKey(_ favourites: [LiveFavourite]) -> String {
        favourites.map { favourite in
            var logo = "", days = ""
            if case .broadcast(let broadcast) = favourite {
                logo = broadcast.logoURL ?? ""
                days = broadcast.catchUpDays.map { String($0) } ?? ""
            }
            return "\(favourite.id)\u{1F}\(favourite.name)\u{1F}\(logo)\u{1F}\(days)"
        }.joined(separator: "|")
    }
}

private struct LiveTouchPhoneGuideBridge: UIViewRepresentable {
    let model: LiveTouchPhoneGuideModel
    let place: LiveTouchGuidePlace
    let input: LiveTouchPhoneGuideInput
    let onRequest: (LiveTouchGuideRequest) -> Void
    let onOwn: (LiveOwnChannelRequest) -> Void

    func makeUIView(context: Context) -> LiveTouchPhoneGuideView { LiveTouchPhoneGuideView(model: model, place: place) }

    func updateUIView(_ view: LiveTouchPhoneGuideView, context: Context) {
        view.onRequest = onRequest
        view.onOwn = onOwn
        view.apply(input)
    }
}
#endif
