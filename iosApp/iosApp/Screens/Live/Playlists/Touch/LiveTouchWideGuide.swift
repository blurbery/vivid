#if os(iOS)
import SwiftUI
import UIKit

/// A section was just chosen, and where the viewer came from. The guide
/// plays its arrival once for each.
struct LiveTouchArrival: Equatable {
    var count = 0
    /// From Vivid's own channels, whose now line stands somewhere else.
    var fromLibrary = false
    var at = Date.distantPast
}

/// A playlist's guide, or Favourites', on iPad and the open iPhone Duo: the
/// shared drawing (`LivePlaylistGuideCanvas`) under one scroll view, as
/// `LiveWideGuide` holds the guide of Vivid's own channels. The scroll view
/// only measures the finger and hands its offset to the drawing, which makes
/// rows only for what's near the screen.
struct LiveTouchWideGuide: UIViewRepresentable {
    let section: LiveSection
    let pageWidth: CGFloat
    /// Room under the last row, so it scrolls clear of the tab bar.
    let bottomClearance: CGFloat
    /// The channel in the preview, which the one box on the page marks.
    let playing: String?
    let isEditingOrder: Bool
    let arrival: LiveTouchArrival
    /// How far down the guide is, kept by the page for the next layout.
    let place: LiveTouchGuidePlace
    let onRequest: (LiveTouchGuideRequest) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var settings = PlayerSettings.shared

    func makeUIView(context: Context) -> LiveTouchWideGuideView {
        let view = LiveTouchWideGuideView(metrics: metrics, place: place)
        update(view)
        return view
    }

    func updateUIView(_ view: LiveTouchWideGuideView, context: Context) { update(view) }

    static func dismantleUIView(_ view: LiveTouchWideGuideView, coordinator: ()) { view.stop() }

    private func update(_ view: LiveTouchWideGuideView) {
        view.onRequest = onRequest
        // A channel chosen in Search is brought in sight, even in the section
        // that's showing.
        _ = LiveOpening.shared.count
        view.update(metrics: metrics)
        view.update(spoilers: "\(settings.episodeSpoilerScope) \(settings.hidesEpisodeTitles)")
        view.show(section, arrival: arrival, from: LiveNowLineMove.Place(LiveTouchWideMetrics.own(pageWidth: pageWidth, typeSize: typeSize)))
        view.update(playing: playing)
        view.setEditing(isEditingOrder)
        // Under a picture that fills the screen there's nothing here for
        // VoiceOver.
        view.accessibilityElementsHidden = LiveBroadcastPlayback.shared.fillsScreen || LivePlayback.shared.fillsScreen
    }

    private var metrics: LivePlaylistGuideMetrics {
        var metrics = LiveTouchWideMetrics.playlist(pageWidth: pageWidth)
        metrics.guide.rowsBottomInset = bottomClearance
        return metrics.grown(by: LiveTouchWideMetrics.growth(typeSize))
    }
}

final class LiveTouchWideGuideView: UIView, LiveTouchPastRows, UIScrollViewDelegate, UIGestureRecognizerDelegate, UIContextMenuInteractionDelegate {
    let feed: LivePlaylistGuideFeed
    var canvas: LivePlaylistGuideCanvas { feed.canvas }
    let scrollView = UIScrollView()
    private let loop = LiveTouchLoop()
    var onRequest: ((LiveTouchGuideRequest) -> Void)?

    private var section = LiveSection.library
    private var playing: String?
    private var isEditing = false
    /// How far past now the guide is scrolled, and how far down.
    private var position: CGPoint = .zero
    private var clock: Timer?
    private var spoilers: String?
    private var lastArrival = 0
    /// The arrival to play once the guide is on screen.
    private var waitingArrival: LiveNowLineMove.Place?
    private var touchStoppedScroll = false
    private var touchOpenedMenu = false
    private var isAdjustingOffset = false
    private var editOrderAfterMenu = false
    private let tap = UITapGestureRecognizer()
    /// Picks a row up by its grip in Edit Order.
    private let lift = UILongPressGestureRecognizer()
    /// The favourite that's picked up: where it was when it was, and how
    /// many places the drag has moved it since.
    private var lifted: (id: String, from: Int, startY: CGFloat, steps: Int)?
    /// Where the finger holding it is, in this view.
    private var liftTouch: CGFloat = 0
    private let edgeScroll = LiveTouchEdgeScroll()
    private let place: LiveTouchGuidePlace
    /// A place kept from another layout, taken once this one has a size.
    private var keptRows: CGFloat?
    /// The channel chosen in Search, until the guide is laid out.
    private var wantedChannel: String?
    private var elements: [Int: LiveTouchGuideElement] = [:]
    private lazy var nowElement = LiveTouchGuideElement(accessibilityContainer: self)
    private let focusColumn = UIView()
    private var focusTargets: [Int: LiveTouchFocusTarget] = [:]

    /// `store` is the app's own unless a test brings one.
    init(metrics: LivePlaylistGuideMetrics, place: LiveTouchGuidePlace? = nil, store: LivePlaylistStore? = nil) {
        feed = LivePlaylistGuideFeed(metrics: metrics, store: store)
        self.place = place ?? LiveTouchGuidePlace()
        super.init(frame: .zero)
        edgeScroll.step = { [weak self] seconds in self?.scrollUnderLift(for: seconds) }
        backgroundColor = .black
        clipsToBounds = true
        canvas.isUserInteractionEnabled = false
        addSubview(canvas)

        scrollView.delegate = self
        scrollView.backgroundColor = .clear
        scrollView.isDirectionalLockEnabled = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.delaysContentTouches = false
        scrollView.scrollsToTop = false
        addSubview(scrollView)
        scrollView.addSubview(focusColumn)
        focusGroupIdentifier = "vivid.live.guide"

        tap.addTarget(self, action: #selector(tapped))
        tap.delegate = self
        scrollView.addGestureRecognizer(tap)
        lift.minimumPressDuration = 0
        lift.addTarget(self, action: #selector(liftChanged))
        lift.delegate = self
        scrollView.addGestureRecognizer(lift)
        // A touch on a grip is never a scroll.
        scrollView.panGestureRecognizer.require(toFail: lift)
        scrollView.addInteraction(UIContextMenuInteraction(delegate: self))

        feed.onChange = { [weak self] in self?.listChanged() }
        let centre = NotificationCenter.default
        centre.addObserver(self, selector: #selector(clockChanged), name: UIApplication.significantTimeChangeNotification, object: nil)
        centre.addObserver(self, selector: #selector(clockChanged), name: NSLocale.currentLocaleDidChangeNotification, object: nil)
        centre.addObserver(self, selector: #selector(guideIsFree), name: .livePlaylistGuideIsFree, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: What it shows

    func update(metrics: LivePlaylistGuideMetrics) {
        guard metrics != canvas.metrics else { return }
        // The same moment and the same row stay put when the sizes change,
        // as when the device turns.
        let old = canvas.guide
        let minutes = old.pointsPerMinute > 0 ? position.x / old.pointsPerMinute : 0
        let rows = old.rowHeight > 0 ? position.y / old.rowHeight : 0
        canvas.metrics = metrics
        position = CGPoint(x: minutes * metrics.guide.pointsPerMinute, y: rows * metrics.guide.rowHeight)
        syncScrollView()
        applyTuned(animated: false)
        layoutFocusTargets()
    }

    func update(spoilers next: String) {
        guard next != spoilers else { return }
        let isFirst = spoilers == nil
        spoilers = next
        if !isFirst { canvas.redrawWords() }
    }

    func show(_ next: LiveSection, arrival: LiveTouchArrival, from library: LiveNowLineMove.Place) {
        if let wanted = place.takeWanted(in: next) {
            wantedChannel = wanted
            setNeedsLayout()
        }
        if next != section {
            // A guide that's new to the page opens where the last layout's
            // was. Another section starts at its first row.
            let isNew = section == .library
            keptRows = isNew ? place.rows(in: next) : nil
            if !isNew { place.reset(to: next) }
            section = next
            position = .zero
            feed.show(next)
            syncScrollView()
            applyTuned(animated: false)
            layoutFocusTargets()
            UIAccessibility.post(notification: .layoutChanged, argument: nil)
        }
        guard arrival.count != lastArrival else { return }
        lastArrival = arrival.count
        // One that was asked for long ago is a layout coming back, not a
        // section being chosen.
        guard Date.now.timeIntervalSince(arrival.at) < 0.6 else { return }
        waitingArrival = arrival.fromLibrary ? library : LiveNowLineMove.Place(canvas.metrics)
        playArrival()
    }

    func update(playing next: String?) {
        guard next != playing else { return }
        playing = next
        canvas.tunedChannelID = next
        applyTuned(animated: true)
    }

    func setEditing(_ editing: Bool) {
        guard editing != isEditing else { return }
        isEditing = editing
        lifted = nil
        canvas.liftTravel = 0
        canvas.setEditing(editing ? .init(lifted: nil) : nil, animated: true)
        applyTuned(animated: true)
        UIAccessibility.post(notification: .layoutChanged, argument: nil)
    }

    /// The list or a row's titles changed under the guide. Channels that
    /// came or went above keep the same one at the top: the guide doesn't
    /// move under whoever is browsing it.
    private func listChanged() {
        // The guide may have moved to keep its rows where they were.
        if !scrollView.isDragging, !scrollView.isDecelerating { position = canvas.offset }
        syncScrollView()
        remember()
        applyTuned(animated: false)
        layoutFocusTargets()
    }

    /// Nothing has focus on a touch screen, so the one box marks what's
    /// playing, as it does for Vivid's own channels. Where logos stand on
    /// tiles the row's own lighter shape marks it, and there's no box.
    private func applyTuned(animated: Bool) {
        guard canvas.metrics.tile == nil else { return canvas.setFocus(nil, animated: animated) }
        let row = isEditing ? nil : playing.flatMap { feed.list.index(of: $0, near: canvas.focus?.row) }
        canvas.setFocus(row.flatMap { index in playing.map { .channel($0, row: index) } }, animated: animated)
    }

    private func playArrival() {
        guard let from = waitingArrival, window != nil, bounds.width > 0 else { return }
        waitingArrival = nil
        LiveNowLineMove.play(from: from, on: canvas)
    }

    // MARK: The clock

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            stop()
        } else {
            feed.start()
            startClock()
            playArrival()
            LiveTouchPast.shared.stand(by: self)
        }
    }

    /// Past Programmes points at the channel it's for, whichever layout's
    /// guide is on the page.
    func rowInWindow(of channelID: String) -> CGRect? {
        guard window != nil, let index = feed.list.index(of: channelID) else { return nil }
        let guide = canvas.guide, lowest = max(guide.headerHeight, bounds.height - guide.rowHeight)
        // Off screen, it's the nearest place to it that isn't.
        let top = min(max(guide.headerHeight, guide.rowTop(index) - position.y), lowest)
        let box = canvas.metrics.playingFrame.offsetBy(dx: 0, dy: top)
        let placed = isMirrored ? CGRect(x: canvas.bounds.width - box.maxX, y: box.minY, width: box.width, height: box.height) : box
        return canvas.convert(placed, to: nil)
    }

    private func startClock() {
        guard clock == nil, window != nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.feed.tick() }
        }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        clock = timer
        feed.tick()
    }

    func stop() {
        clock?.invalidate()
        clock = nil
        edgeScroll.stop()
        feed.stop()
    }

    /// Multiview has finished with the playlists' guide.
    @objc private func guideIsFree() {
        if window != nil { canvas.reportAgain() }
    }

    @objc private func clockChanged() {
        guard window != nil else { return }
        canvas.redrawTimes()
    }

    // MARK: Scrolling

    override func layoutSubviews() {
        super.layoutSubviews()
        canvas.bounds = CGRect(origin: .zero, size: bounds.size)
        canvas.center = CGPoint(x: bounds.midX, y: bounds.midY)
        // Set again, even to the same, it ends the give past either end.
        if scrollView.frame != bounds { scrollView.frame = bounds }
        if let wanted = wantedChannel, bounds.height > 0 {
            wantedChannel = nil
            keptRows = LiveTouchGuidePlace.rows(to: wanted, in: feed.list) ?? keptRows
        }
        let isPlaced = keptRows != nil && bounds.height > 0
        if let rows = keptRows, bounds.height > 0 {
            keptRows = nil
            // The list can have got shorter while another tab was open.
            position.y = min(rows * canvas.guide.rowHeight, max(0, furthest.y))
        }
        syncScrollView()
        // For the next layout, as nothing says it has scrolled.
        if isPlaced { remember() }
        layoutFocusTargets()
        playArrival()
        LiveTouchPast.shared.stand(by: self)
    }

    /// Notes how far down the guide is, for the next layout and the next
    /// reading of the list.
    private func remember() {
        guard lifted == nil, keptRows == nil, section != .library else { return }
        place.remember(section, offset: position.y, rowHeight: canvas.guide.rowHeight)
    }

    private var isMirrored: Bool { canvas.isMirrored }

    private var furthest: CGPoint {
        CGPoint(x: max(0, scrollView.contentSize.width - scrollView.bounds.width),
                y: max(0, scrollView.contentSize.height - scrollView.bounds.height))
    }

    private func scrollOffset(for position: CGPoint) -> CGPoint {
        CGPoint(x: isMirrored ? furthest.x - position.x : position.x, y: position.y)
    }

    /// Fits the scroll view to the guide and puts it back where it was.
    private func syncScrollView() {
        let size = canvas.contentSize
        isAdjustingOffset = true
        if scrollView.contentSize != size { scrollView.contentSize = size }
        let limit = furthest
        position = CGPoint(x: min(max(0, position.x), limit.x), y: min(max(0, position.y), limit.y))
        if !scrollView.isDragging, !scrollView.isDecelerating {
            let wanted = scrollOffset(for: position)
            if scrollView.contentOffset != wanted { scrollView.contentOffset = wanted }
            canvas.transform = .identity
        }
        isAdjustingOffset = false
        canvas.setOffset(position, animated: false, isMoving: scrollView.isDragging || scrollView.isDecelerating)
        placeFocusColumn()
    }

    private func scroll(to target: CGPoint, animated: Bool) {
        let limit = furthest
        let clamped = CGPoint(x: min(max(0, target.x), limit.x), y: min(max(0, target.y), limit.y))
        if animated, !UIAccessibility.isReduceMotionEnabled {
            scrollView.setContentOffset(scrollOffset(for: clamped), animated: true)
        } else {
            position = clamped
            syncScrollView()
        }
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        loop.dragBegan(in: scrollView, room: canvas.guide.rowsBottomInset, isAllowed: !isEditing)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !isAdjustingOffset else { return }
        loop.scrolled()
        let raw = scrollView.contentOffset
        let limit = furthest
        let held = CGPoint(x: min(max(0, raw.x), limit.x), y: min(max(0, raw.y), limit.y))
        position = CGPoint(x: isMirrored ? limit.x - held.x : held.x, y: held.y)
        // Nothing is asked of the service while the rows move.
        canvas.setOffset(position, animated: false, isMoving: true)
        remember()
        let over = CGPoint(x: raw.x - held.x, y: raw.y - held.y)
        canvas.transform = over == .zero ? .identity : CGAffineTransform(translationX: -over.x, y: -over.y)
        placeFocusColumn()
    }

    /// Pulled past its end: the first channel, at now.
    private func goRound() {
        LiveTouchLoop.goRound(self) { [self] in
            // Stops the spring back from the end.
            scrollView.setContentOffset(scrollView.contentOffset, animated: false)
            isAdjustingOffset = true
            position = .zero
            scrollView.contentOffset = scrollOffset(for: .zero)
            canvas.transform = .identity
            isAdjustingOffset = false
            canvas.setOffset(.zero, animated: false, isMoving: false)
            remember()
            placeFocusColumn()
            loop.reset()
        }
        scrollSettled()
    }

    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        // Once the scroll view is done with this touch.
        if loop.dragEnds(velocity: velocity) { DispatchQueue.main.async { [weak self] in self?.goRound() } }
        canvas.willLand(at: targetContentOffset.pointee.y)
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { scrollSettled() }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { scrollSettled() }
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) { scrollSettled() }

    /// Told once more, standing still, which is when rows are read.
    private func scrollSettled() {
        canvas.setOffset(position, animated: false, isMoving: false)
        layoutFocusTargets()
        UIAccessibility.post(notification: .layoutChanged, argument: nil)
    }

    private func returnToNow() {
        scroll(to: CGPoint(x: 0, y: position.y), animated: true)
    }

    // MARK: Touches

    /// The row a point in this view is in, anywhere along it.
    private func row(at point: CGPoint) -> Int? {
        let guide = canvas.guide
        let inCanvas = convert(point, to: canvas).y
        // The hours stay put over the rows, so a point on them is on no
        // row, however far the rows behind have scrolled.
        guard inCanvas >= guide.headerHeight else { return nil }
        let y = inCanvas - guide.headerHeight - guide.rowsTopInset + canvas.offset.y
        guard y >= 0, guide.rowHeight > 0 else { return nil }
        let index = Int(y / guide.rowHeight)
        return feed.list.indices.contains(index) ? index : nil
    }

    /// Whether a point is on a row's grip, at the end of its box.
    private func isOnGrip(_ point: CGPoint) -> Bool {
        let metrics = canvas.metrics
        var x = convert(point, to: canvas).x
        if isMirrored { x = canvas.bounds.width - x }
        return x >= metrics.channelBox.maxX - metrics.gripWidth - 28 && x <= metrics.guide.pinnedWidth
    }

    func gestureRecognizer(_ recogniser: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if recogniser === tap {
            // A new touch. If the guide is still moving, this one stops it.
            touchStoppedScroll = scrollView.isDecelerating
            touchOpenedMenu = false
        }
        if recogniser === lift {
            let point = touch.location(in: self)
            guard isEditing, isOnGrip(point), let index = row(at: point) else { return false }
            return !feed.list.isHeading(index)
        }
        return true
    }

    override func gestureRecognizerShouldBegin(_ recogniser: UIGestureRecognizer) -> Bool {
        if recogniser === tap { return !touchStoppedScroll && !touchOpenedMenu }
        return true
    }

    @objc private func tapped(_ recogniser: UITapGestureRecognizer) {
        guard recogniser.state == .ended, !isEditing else { return }
        switch canvas.hit(at: recogniser.location(in: canvas)) {
        case .channel(_, let row):
            if let item = feed.list.item(at: row) { LiveTouchChannels.press(item) }
        case .programme(let programme, let row):
            // Only Vivid's own titles can be watched before they're on.
            if feed.list.item(at: row)?.kind == .own { onRequest?(.programme(programme)) }
        case .clock:
            returnToNow()
        case nil:
            break
        }
    }

    // MARK: Edit Order

    /// A row follows the finger from its grip, and the others make room as
    /// it passes them. Held near the top or bottom, the guide scrolls under
    /// it.
    @objc private func liftChanged(_ recogniser: UILongPressGestureRecognizer) {
        let point = recogniser.location(in: self)
        liftTouch = point.y
        switch recogniser.state {
        case .began:
            guard let index = row(at: point), let item = feed.list.item(at: index) else { return }
            lifted = (item.id, index, point.y + position.y, 0)
            canvas.setEditing(.init(lifted: item.id), animated: true)
            edgeScroll.start()
        case .changed:
            followLift()
        case .ended, .cancelled, .failed:
            endLift()
        default:
            break
        }
    }

    private func endLift() {
        edgeScroll.stop()
        guard lifted != nil else { return }
        lifted = nil
        canvas.liftTravel = 0
        canvas.setEditing(isEditing ? .init(lifted: nil) : nil, animated: true)
        remember()
    }

    /// Puts the picked-up row under the finger, a place at a time, so every
    /// row it passes slides aside.
    private func followLift() {
        let height = canvas.guide.rowHeight
        guard var held = lifted, height > 0 else { return }
        let store = LivePlaylistStore.shared
        // The order came in from another device while it was held: the
        // drag's travel no longer says where the channel should go, so the
        // lift ends and the order stays as it came in.
        guard LiveTouchChannels.isHeld(held.id, at: held.from + held.steps, in: store.favourites.map(\.id)) else { return endLift() }
        var travel = liftTouch + position.y - held.startY - CGFloat(held.steps) * height
        while abs(travel) > height / 2 {
            let step = travel > 0 ? 1 : -1
            let before = store.favourites.map(\.id)
            store.moveFavourite(held.id, by: step)
            guard store.favourites.map(\.id) != before else { break }
            held.steps += step
            travel -= CGFloat(step) * height
            feed.reload(animated: true)
        }
        lifted = held
        canvas.liftTravel = travel
    }

    private func scrollUnderLift(for seconds: CFTimeInterval) {
        guard lifted != nil else { return }
        let guide = canvas.guide
        let bottom = bounds.height - min(guide.rowsBottomInset, bounds.height / 3)
        let speed = LiveTouchEdgeScroll.speed(touch: liftTouch, top: guide.headerHeight, bottom: bottom)
        guard speed != 0 else { return }
        let before = position.y
        scroll(to: CGPoint(x: position.x, y: position.y + speed * CGFloat(seconds)), animated: false)
        if position.y != before { followLift() }
    }

    // MARK: The channel's menu

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        // Never while the guide moves, nor from the touch that stopped it.
        guard !isEditing, !scrollView.isDragging, !scrollView.isDecelerating, !touchStoppedScroll,
              let index = row(at: convert(location, from: scrollView)), let item = feed.list.item(at: index), item.kind != .heading
        else { return nil }
        touchOpenedMenu = true
        let section = section
        // A hold on a later title is about that one.
        var held: LiveProgramme?
        if case .programme(let programme, _) = canvas.hit(at: canvas.convert(location, from: interaction.view)) { held = programme }
        return UIContextMenuConfiguration(identifier: NSNumber(value: index), previewProvider: nil) { [weak self] _ in
            LiveTouchChannels.menu(for: item, in: section, held: held, isTitle: held != nil, onHidden: { self?.feed.reload(animated: true) }) { self?.editOrderAfterMenu = true }
        }
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                previewForHighlightingMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        (configuration.identifier as? NSNumber).flatMap { liftedRow($0.intValue) }
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration,
                                animator: (any UIContextMenuInteractionAnimating)?) {
        guard editOrderAfterMenu else { return }
        editOrderAfterMenu = false
        let edit = { [weak self] in
            guard let self else { return }
            onRequest?(.editOrder)
        }
        if let animator { animator.addCompletion(edit) } else { edit() }
    }

    /// A picture of the logo, the name and what's on, for the menu to lift
    /// over the dimmed page as posters and episodes are.
    private func liftedRow(_ index: Int) -> UITargetedPreview? {
        let box = canvas.channelFrame(index).insetBy(dx: 6, dy: 0)
        guard box.width > 0, box.height > 0 else { return nil }
        let frame = CGRect(origin: .zero, size: box.size)
        let renderer = UIGraphicsImageRenderer(size: box.size)
        let words = renderer.image { _ in
            canvas.drawHierarchy(in: CGRect(x: -box.minX, y: -box.minY, width: canvas.bounds.width, height: canvas.bounds.height),
                                 afterScreenUpdates: false)
        }
        // The drawing is words on black. Screened over the box's own colour
        // the black drops out, so the row lifts as a dark box.
        let picture = renderer.image { context in
            LiveGuideTone.box.setFill()
            context.fill(frame)
            words.draw(in: frame, blendMode: .screen, alpha: 1)
        }
        let lifted = UIImageView(image: picture)
        lifted.frame = frame
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = LiveGuideTone.box
        parameters.visiblePath = UIBezierPath(roundedRect: frame, cornerRadius: canvas.guide.focusRadius)
        let centre = convert(CGPoint(x: box.midX, y: box.midY), from: canvas)
        return UITargetedPreview(view: lifted, parameters: parameters, target: UIPreviewTarget(container: self, center: centre))
    }

    // MARK: Keyboard

    /// One target on each channel on screen, and one either side for the
    /// focus to move on to. They draw nothing but the system's focus ring.
    private func layoutFocusTargets() {
        let metrics = canvas.metrics
        let shown = canvas.rowsOnScreen
        let range = max(0, shown.lowerBound - 1)..<min(feed.list.count, shown.upperBound + 1)
        var targets: [Int: LiveTouchFocusTarget] = [:]
        for index in range where !feed.list.isHeading(index) {
            let target = focusTargets[index] ?? LiveTouchFocusTarget()
            if target.superview == nil { focusColumn.addSubview(target) }
            target.activate = { [weak self] in
                guard let self, !isEditing, let item = feed.list.item(at: index) else { return }
                LiveTouchChannels.press(item)
            }
            target.place(metrics.channelBox.offsetBy(dx: 0, dy: metrics.guide.rowTop(index)), radius: metrics.guide.focusRadius)
            targets[index] = target
        }
        for (index, target) in focusTargets where targets[index] == nil { target.removeFromSuperview() }
        focusTargets = targets
        placeFocusColumn()
    }

    /// The column stays over the names while the evening scrolls under it.
    private func placeFocusColumn() {
        let width = canvas.guide.pinnedWidth
        let x = scrollView.contentOffset.x + (isMirrored ? scrollView.bounds.width - width : 0)
        focusColumn.frame = CGRect(x: x, y: 0, width: width, height: max(scrollView.contentSize.height, 1))
    }

    // MARK: VoiceOver

    // Each channel on screen is one element, with its menu as actions. The
    // clock is one only while the guide is scrolled on, when it returns to
    // now.

    override var isAccessibilityElement: Bool {
        get { false }
        set {}
    }

    override var accessibilityElements: [Any]? {
        get {
            var all: [Any] = []
            if position.x > 2 {
                nowElement.accessibilityLabel = String(localized: "Now", comment: "Returns the Live guide to the present moment")
                nowElement.accessibilityTraits = .button
                nowElement.frame = { [weak self] in
                    guard let self else { return nil }
                    let width = canvas.guide.pinnedWidth
                    return CGRect(x: isMirrored ? bounds.width - width : 0, y: 0, width: width, height: canvas.guide.headerHeight)
                }
                nowElement.activate = { [weak self] in self?.returnToNow() }
                all.append(nowElement)
            }
            var kept: [Int: LiveTouchGuideElement] = [:]
            for index in canvas.rowsOnScreen {
                guard let item = feed.list.item(at: index), item.kind != .heading else { continue }
                let element = elements[index] ?? LiveTouchGuideElement(accessibilityContainer: self)
                // A channel named for an event goes by its short name.
                element.accessibilityLabel = canvas.data(at: index)?.event?.channel ?? item.name
                element.accessibilityTraits = item.id == playing ? [.button, .selected] : .button
                // The logo, the name and what's on: what a press plays.
                element.frame = { [weak self] in
                    guard let self else { return nil }
                    return convert(canvas.channelFrame(index), from: canvas)
                }
                element.value = { [weak self] in self?.spokenValue(index) }
                element.activate = { [weak self] in
                    guard let self, !isEditing else { return }
                    // One of Vivid's own with a later title in view opens
                    // that title, as a tap on it does. A playlist's channel
                    // is only ever live.
                    if item.kind == .own, let later = spokenProgramme(index), later.start > canvas.now {
                        onRequest?(.programme(later))
                    } else {
                        LiveTouchChannels.press(item)
                    }
                }
                element.actions = { [weak self] in self?.spokenActions(item, at: index) ?? [] }
                kept[index] = element
                all.append(element)
            }
            elements = kept
            return all
        }
        set {}
    }

    /// The moment at the head of the evening while the guide is scrolled
    /// on, or nil at now. VoiceOver's scroll sideways says this time, so each
    /// channel says what's on then, as the guide of Vivid's own channels
    /// does.
    private var spokenMoment: Date? {
        let guide = canvas.guide
        guard position.x > 2, guide.pointsPerMinute > 0 else { return nil }
        return canvas.now.addingTimeInterval(Double(position.x / guide.pointsPerMinute) * 60)
    }

    /// What VoiceOver says is on a channel: at now, or at the moment the
    /// guide is scrolled to.
    private func spokenProgramme(_ index: Int) -> LiveProgramme? {
        canvas.data(at: index)?.current(at: spokenMoment ?? canvas.now)
    }

    private func spokenValue(_ index: Int) -> String? {
        guard let row = canvas.data(at: index) else { return nil }
        let now = canvas.now, past = row.hasPast ? LiveTouchPastText.catchUp : nil
        // The one the row is said to be showing, or the channel's own.
        let shown = row.current(at: spokenMoment ?? now)
        let mark = (shown.flatMap { row.recordings[$0.id] } ?? (row.isRecording && spokenMoment == nil ? .recording : nil))?.spoken
        if let event = row.event {
            // The event in its name, and when that is.
            let live = event.stage(at: now) == .live ? LiveEventText.live : nil
            return [live, event.title, LiveEventText.line(event, at: now), mark, past].compactMap { $0 }.formatted(.list(type: .and, width: .narrow))
        }
        guard let programme = shown else {
            return [row.words, mark, past].compactMap { $0 }.filter { !$0.isEmpty }.formatted(.list(type: .and, width: .narrow))
        }
        // One that isn't on yet says when it starts, and its day when
        // that's another.
        let when = programme.start > now
            ? [LiveGuideText.dayIfAnother(programme.start, than: now), LiveGuideText.time(programme.start)].compactMap { $0 }.joined(separator: " ")
            : LiveGuideText.left(minutes: LiveGuideText.minutesLeft(programme, at: now))
        return [LiveGuideText.title(programme), when, mark, past].compactMap { $0 }.formatted(.list(type: .and, width: .narrow))
    }

    private func spokenActions(_ item: LivePlaylistGuideItem, at index: Int) -> [UIAccessibilityCustomAction] {
        if isEditing {
            return LiveTouchChannels.moveActions(for: item.id) { [weak self] in self?.feed.reload(animated: true) }
        }
        let later = spokenMoment == nil ? nil : spokenProgramme(index)
        return LiveTouchChannels.actions(for: item, in: section, held: later, isGap: spokenMoment != nil && later == nil, onHidden: { [weak self] in
            guard let self else { return }
            feed.reload(animated: false)
            // On to the channel that has taken its place.
            let rows = canvas.rowsOnScreen
            _ = accessibilityElements
            // A heading can be in its place, which isn't one to land on.
            let here = elements, next = rows.first { $0 >= index && here[$0] != nil } ?? rows.last { here[$0] != nil }
            UIAccessibility.post(notification: .layoutChanged, argument: next.flatMap { here[$0] })
        }) { [weak self] in self?.onRequest?(.editOrder) }
    }

    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        let guide = canvas.guide
        let evening = max(120, bounds.width - guide.pinnedWidth)
        let page = max(guide.rowHeight, bounds.height - guide.headerHeight - guide.rowsBottomInset)
        var target = position
        switch direction {
        case .left: target.x += isMirrored ? -evening : evening
        case .right: target.x -= isMirrored ? -evening : evening
        case .up: target.y += page
        case .down: target.y -= page
        default: return false
        }
        let before = position
        scroll(to: target, animated: false)
        guard position != before else { return false }
        scrollSettled()
        let minutes = guide.pointsPerMinute > 0 ? position.x / guide.pointsPerMinute : 0
        UIAccessibility.post(notification: .pageScrolled, argument: LiveGuideText.time(Date.now.addingTimeInterval(Double(minutes) * 60)))
        return true
    }
}
#endif
