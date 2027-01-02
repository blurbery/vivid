#if os(iOS)
import SwiftUI
import UIKit

/// What the viewer asked the guide for.
enum LiveWideGuideRequest {
    /// A press on a channel's name or on what's on.
    case channel(String)
    /// A press on a later title.
    case programme(LiveProgramme)
    /// Edit Channel, from the channel's menu or VoiceOver's actions.
    case edit(String)
    case add
}

/// What the guide shows, as far as the page can tell a change from none.
/// The titles themselves are read from the store when one of these changes
/// and as the clock moves on.
struct LiveWideGuideContent: Equatable {
    struct Channel: Equatable {
        let channel: LiveChannel
        let status: LiveStore.Status
        let revision: Int
    }

    var channels: [Channel] = []
    var showsAdd = false
    /// The channel that's playing, which the one box on the page marks.
    var tunedChannelID: String?
    /// The title on it, at the times it's really on.
    var airing: LiveProgramme?

    @MainActor
    static func current() -> LiveWideGuideContent {
        let store = LiveStore.shared
        return LiveWideGuideContent(
            channels: store.channels.map { Channel(channel: $0, status: store.status($0.id), revision: store.revision($0.id)) },
            showsAdd: !store.isFull,
            tunedChannelID: LivePlayback.shared.channelID,
            airing: LivePlayback.shared.airing
        )
    }
}

/// Lets the page ask the guide where a title is and bring a channel into
/// view.
@MainActor
final class LiveWideGuideController {
    fileprivate weak var view: LiveWideGuideView?

    /// Where a title's words sit, in the window's coordinates, or nil when
    /// they're off screen.
    func titleFrame(for programmeID: LiveProgramme.ID) -> CGRect? {
        view?.canvas.titleFrame(for: programmeID)
    }

    /// A channel was just added: its row is drawn at once, back at now and
    /// scrolled into view, ready for its titles to land on it.
    func reveal(added channelID: String) {
        view?.reveal(added: channelID)
    }
}

/// The guide on iPad and the open iPhone Duo: the shared drawing under one
/// scroll view. The scroll view only measures the finger. It has no content
/// of its own, and hands its offset to the drawing, which keeps the names
/// and what's on now in place while the evening moves.
struct LiveWideGuide: UIViewRepresentable {
    let content: LiveWideGuideContent
    let pageWidth: CGFloat
    /// Room under the last row, so it scrolls clear of the tab bar.
    let bottomClearance: CGFloat
    let controller: LiveWideGuideController
    let onRequest: (LiveWideGuideRequest) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var settings = PlayerSettings.shared

    /// Hide Episode Spoilers, as far as the guide's episode names go.
    private var spoilers: String { "\(settings.episodeSpoilerScope) \(settings.hidesEpisodeTitles)" }

    func makeUIView(context: Context) -> LiveWideGuideView {
        let view = LiveWideGuideView(metrics: metrics)
        controller.view = view
        view.onRequest = onRequest
        view.update(spoilers: spoilers)
        view.update(content: content)
        return view
    }

    func updateUIView(_ view: LiveWideGuideView, context: Context) {
        controller.view = view
        view.onRequest = onRequest
        view.update(metrics: metrics)
        view.update(spoilers: spoilers)
        view.update(content: content)
    }

    static func dismantleUIView(_ view: LiveWideGuideView, coordinator: ()) {
        view.stopClock()
    }

    /// The design's sizes for this width. Larger text grows the guide by
    /// half as much as it grows the words above it: the names, what's on and
    /// the time left share one fixed column, and growing them all the way
    /// leaves no room for the title.
    private var metrics: LiveGuideMetrics {
        var metrics = pageWidth < LiveWideLayout.compactWidth
            ? LiveGuideMetrics.duo(width: pageWidth)
            : LiveGuideMetrics.pad(width: pageWidth)
        metrics.rowsBottomInset = bottomClearance
        let body = VividTextStyle(size: 17)
        let growth = body.scaledSize(for: dynamicTypeSize) / body.size
        if growth > 1 { metrics.grow(by: 1 + (growth - 1) / 2) }
        return metrics
    }
}

private extension LiveGuideMetrics {
    /// Larger text takes taller rows. Widths and the evening's scale stay,
    /// so the guide still lines up with the preview above it.
    mutating func grow(by factor: CGFloat) {
        func grown(_ value: CGFloat) -> CGFloat { (value * factor).rounded() }
        headerHeight = grown(headerHeight)
        rowHeight = grown(rowHeight)
        ringDiameter = grown(ringDiameter)
        lineFromBottom = grown(lineFromBottom)
        focusHeight = grown(focusHeight)
        nameSize = grown(nameSize)
        titleSize = grown(titleSize)
        titleLine = grown(titleLine)
        smallSize = grown(smallSize)
        smallLine = grown(smallLine)
        markSize = grown(markSize)
        clockSize = grown(clockSize)
    }
}

final class LiveWideGuideView: UIView, UIScrollViewDelegate, UIGestureRecognizerDelegate, UIContextMenuInteractionDelegate {
    let canvas: LiveGuideCanvas
    let scrollView = UIScrollView()
    private let loop = LiveTouchLoop()
    var onRequest: ((LiveWideGuideRequest) -> Void)?

    private var content = LiveWideGuideContent()
    /// How far past now the guide is scrolled, and how far down. The scroll
    /// view's own offset runs the other way on a mirrored page, so this is
    /// what's kept when its size changes.
    private var position: CGPoint = .zero
    private var clock: Timer?
    /// Between the app leaving the screen and coming back to it. The app's
    /// own state still reads background as it's told it's coming back.
    private var isBehind = UIApplication.shared.applicationState == .background
    private var rowsBuilt = Date.distantPast
    /// Every channel's titles from a moment on. Tests bring their own.
    var readTitles: (Date) -> [LiveGuideRow] = { LiveGuideRow.all(from: .shared, at: $0) }
    /// The later moment VoiceOver has gone to, while it's there.
    private var heldMoment: Date?
    private var hasOpened = false
    /// Set when a touch lands while the guide is still moving. That touch
    /// stops it, and mustn't also press what it stopped on.
    private var touchStoppedScroll = false
    /// Set once a touch has opened a channel's menu, so lifting the finger
    /// doesn't press the channel as well.
    private var touchOpenedMenu = false
    /// The row a menu lifted, kept so it can be set down where the row is
    /// by then.
    private var liftedPreview: UITargetedPreview?
    /// Edit Channel was chosen: its sheet opens once the menu has gone.
    private var editAfterMenu: String?
    private var isAdjustingOffset = false
    private var channelElements: [String: LiveWideGuideElement] = [:]
    private lazy var nowElement = LiveWideGuideElement(accessibilityContainer: self)
    private lazy var addElement = LiveWideGuideElement(accessibilityContainer: self)

    /// Where a hardware keyboard's focus can land, inside the scroll view
    /// so the system scrolls a focused channel into view by itself.
    private let focusColumn = UIView()
    private var focusTargets: [String: LiveWideGuideFocusTarget] = [:]
    private let addFocusTarget = LiveWideGuideFocusTarget()

    private let tap = UITapGestureRecognizer()

    /// The timetable is asked for again this often, so later titles keep
    /// arriving at the far end however long the page stays open. The
    /// drawing keeps what it has and only adds what's new.
    private static let rowsLifetime: TimeInterval = 60

    init(metrics: LiveGuideMetrics) {
        canvas = LiveGuideCanvas(metrics: metrics)
        super.init(frame: .zero)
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
        // The status bar returns a list to its top. Here it would fight the
        // clock, which returns the guide to now.
        scrollView.scrollsToTop = false
        addSubview(scrollView)
        scrollView.addSubview(focusColumn)
        focusGroupIdentifier = "vivid.live.guide"
        addFocusTarget.activate = { [weak self] in self?.onRequest?(.add) }

        tap.addTarget(self, action: #selector(tapped(_:)))
        tap.delegate = self
        scrollView.addGestureRecognizer(tap)
        // Press and hold, or a secondary click, opens the channel's menu,
        // the same native menu posters and episodes have.
        scrollView.addInteraction(UIContextMenuInteraction(delegate: self))

        let centre = NotificationCenter.default
        centre.addObserver(self, selector: #selector(cameToFront), name: UIApplication.willEnterForegroundNotification, object: nil)
        centre.addObserver(self, selector: #selector(wentBehind), name: UIApplication.didEnterBackgroundNotification, object: nil)
        centre.addObserver(self, selector: #selector(clockChanged), name: UIApplication.significantTimeChangeNotification, object: nil)
        centre.addObserver(self, selector: #selector(clockChanged), name: NSLocale.currentLocaleDidChangeNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: What it shows

    func update(metrics: LiveGuideMetrics) {
        guard metrics != canvas.metrics else { return }
        // The same moment and the same row stay under the now line and the
        // header when the sizes change, as when the device turns.
        let old = canvas.metrics
        let minutes = old.pointsPerMinute > 0 ? position.x / old.pointsPerMinute : 0
        let rows = old.rowHeight > 0 ? position.y / old.rowHeight : 0
        canvas.metrics = metrics
        position = CGPoint(x: minutes * metrics.pointsPerMinute, y: rows * metrics.rowHeight)
        syncScrollView()
        layoutFocusTargets()
    }

    private var spoilers: String?

    /// Draws the words again when Hide Episode Spoilers changes what an
    /// episode may be called.
    func update(spoilers next: String) {
        guard next != spoilers else { return }
        let isFirst = spoilers == nil
        spoilers = next
        if !isFirst { canvas.redrawWords() }
    }

    func update(content next: LiveWideGuideContent) {
        guard next != content else { return }
        let old = content
        content = next
        if next.channels != old.channels || next.showsAdd != old.showsAdd {
            let sameChannels = Set(next.channels.map(\.channel.id)) == Set(old.channels.map(\.channel.id))
            applyRows(animated: hasOpened && !old.channels.isEmpty)
            if sameChannels {
                // A new shuffle draws its line again.
                for channel in next.channels {
                    guard let before = old.channels.first(where: { $0.channel.id == channel.channel.id }),
                          before.channel.seed != channel.channel.seed else { continue }
                    canvas.play(.reshuffled(channel.channel.id))
                }
            }
        } else if next.airing != old.airing {
            readRows()
        }
        if next.tunedChannelID != old.tunedChannelID { applyTuned(animated: true) }
        open()
    }

    /// The channels, their order or a timetable changed.
    private func applyRows(animated: Bool) {
        readRows(animated: animated)
        applyTuned(animated: false)
        syncScrollView()
        layoutFocusTargets()
        rebuildAccessibility()
    }

    /// Hands the drawing every channel's titles from now to the guide's
    /// end.
    private func readRows(animated: Bool = false) {
        let now = Date.now
        rowsBuilt = now
        canvas.apply(rows: readTitles(now), showsAdd: content.showsAdd, now: now, animated: animated)
    }

    /// One target on each channel's box and one on Add Channel. They take
    /// no touches and draw nothing but the system's focus ring.
    private func layoutFocusTargets() {
        let metrics = canvas.metrics
        var targets: [String: LiveWideGuideFocusTarget] = [:]
        for (index, entry) in content.channels.enumerated() {
            let id = entry.channel.id
            let target = focusTargets[id] ?? LiveWideGuideFocusTarget()
            if target.superview == nil { focusColumn.addSubview(target) }
            target.activate = { [weak self] in self?.onRequest?(.channel(id)) }
            target.place(metrics.channelFocusFrame.offsetBy(dx: 0, dy: metrics.rowTop(index)), radius: metrics.channelFocusRadius)
            targets[id] = target
        }
        for (id, target) in focusTargets where targets[id] == nil { target.removeFromSuperview() }
        focusTargets = targets
        if content.showsAdd {
            if addFocusTarget.superview == nil { focusColumn.addSubview(addFocusTarget) }
            addFocusTarget.place(metrics.addFocusFrame.offsetBy(dx: 0, dy: metrics.rowTop(content.channels.count)),
                                 radius: metrics.channelFocusRadius)
        } else {
            addFocusTarget.removeFromSuperview()
        }
        placeFocusColumn()
    }

    /// The column stays over the names while the evening scrolls under it.
    private func placeFocusColumn() {
        let width = canvas.metrics.pinnedWidth
        let x = scrollView.contentOffset.x + (isMirrored ? scrollView.bounds.width - width : 0)
        focusColumn.frame = CGRect(x: x, y: 0, width: width, height: max(scrollView.contentSize.height, 1))
    }

    /// The channel that's playing has the row's own lighter shape behind it
    /// and still bars after its name, as a playlist's rows have. Nothing has
    /// focus on a touch screen, so there's no box.
    private func applyTuned(animated: Bool) {
        let tuned = content.tunedChannelID.flatMap { id in content.channels.contains { $0.channel.id == id } ? id : nil }
        canvas.tunedChannelID = tuned
        canvas.setFocus(nil, animated: animated)
        for (id, element) in channelElements {
            element.accessibilityTraits = Self.traits(isTuned: id == tuned)
        }
    }

    /// Live opens: the names arrive, then each line is drawn out of the now
    /// line. Once, the first time there's something to draw in a window.
    private func open() {
        guard !hasOpened, window != nil, bounds.width > 0, !content.channels.isEmpty else { return }
        hasOpened = true
        canvas.play(.opening)
    }

    fileprivate func reveal(added channelID: String) {
        heldMoment = nil
        content = .current()
        applyRows(animated: false)
        hasOpened = true
        if let frame = canvas.rowFrame(channelID) {
            // Back at now, with the new row a little below the header.
            let top = position.y + frame.minY - canvas.metrics.headerHeight
            scroll(to: CGPoint(x: 0, y: max(0, top - 60)), animated: false)
        }
        canvas.play(.added(channelID))
    }

    // MARK: The clock

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            stopClock()
        } else {
            startClock()
            open()
        }
    }

    private func startClock() {
        guard clock == nil, window != nil, !isBehind else { return }
        // One small step a second: the now line, the rings and the time left
        // follow the real clock, and a title that ends hands over.
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 0.2
        // Common modes, so the clock keeps going under a finger.
        RunLoop.main.add(timer, forMode: .common)
        clock = timer
        tick()
    }

    func stopClock() {
        clock?.invalidate()
        clock = nil
    }

    private func tick() {
        let now = Date.now
        if now.timeIntervalSince(rowsBuilt) >= Self.rowsLifetime {
            readRows()
        } else {
            canvas.tick(now)
        }
        keepHeldMoment()
    }

    @objc private func cameToFront() {
        // Hours may have gone by: everything is read again for now.
        isBehind = false
        readRows()
        keepHeldMoment()
        startClock()
    }

    @objc private func wentBehind() {
        isBehind = true
        stopClock()
    }

    @objc private func clockChanged() {
        // A new day, time zone or clock style changes every time shown.
        guard window != nil else { return }
        readRows()
        canvas.redrawTimes()
    }

    // MARK: Scrolling

    override func layoutSubviews() {
        super.layoutSubviews()
        // Set through bounds and centre: the drawing may be mid-bounce.
        canvas.bounds = CGRect(origin: .zero, size: bounds.size)
        canvas.center = CGPoint(x: bounds.midX, y: bounds.midY)
        // Set again, even to the same, it ends the give past either end.
        if scrollView.frame != bounds { scrollView.frame = bounds }
        syncScrollView()
        open()
    }

    private var isMirrored: Bool { canvas.isMirrored }

    private var furthest: CGPoint {
        CGPoint(x: max(0, scrollView.contentSize.width - scrollView.bounds.width),
                y: max(0, scrollView.contentSize.height - scrollView.bounds.height))
    }

    /// The scroll view's offset for a place in the guide.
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
        // Under a finger or its momentum the scroll view keeps leading, and
        // its next step brings the drawing along.
        if !scrollView.isDragging, !scrollView.isDecelerating {
            let wanted = scrollOffset(for: position)
            if scrollView.contentOffset != wanted { scrollView.contentOffset = wanted }
            canvas.transform = .identity
        }
        isAdjustingOffset = false
        canvas.setOffset(position, animated: false)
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
        loop.dragBegan(in: scrollView, room: canvas.metrics.rowsBottomInset)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !isAdjustingOffset else { return }
        loop.scrolled()
        heldMoment = nil
        let raw = scrollView.contentOffset
        let limit = furthest
        let held = CGPoint(x: min(max(0, raw.x), limit.x), y: min(max(0, raw.y), limit.y))
        position = CGPoint(x: isMirrored ? limit.x - held.x : held.x, y: held.y)
        canvas.setOffset(position, animated: false)
        // Past either end the whole guide gives with the finger, names and
        // header included, and springs back with the system's own bounce.
        let over = CGPoint(x: raw.x - held.x, y: raw.y - held.y)
        canvas.transform = over == .zero ? .identity : CGAffineTransform(translationX: -over.x, y: -over.y)
        if focusColumn.frame.minX != raw.x + (isMirrored ? scrollView.bounds.width - focusColumn.frame.width : 0) {
            placeFocusColumn()
        }
    }

    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        // Once the scroll view is done with this touch.
        if loop.dragEnds(velocity: velocity) { DispatchQueue.main.async { [weak self] in self?.goRound() } }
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
            canvas.setOffset(.zero, animated: false)
            placeFocusColumn()
            loop.reset()
        }
        scrollSettled()
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { scrollSettled() }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { scrollSettled() }
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) { scrollSettled() }

    private func scrollSettled() {
        UIAccessibility.post(notification: .layoutChanged, argument: nil)
    }

    // MARK: Touches

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === tap {
            // A new touch. If the guide is still moving, this one stops it.
            touchStoppedScroll = scrollView.isDecelerating
            touchOpenedMenu = false
        }
        return true
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === tap { return !touchStoppedScroll && !touchOpenedMenu }
        return true
    }

    @objc private func tapped(_ recogniser: UITapGestureRecognizer) {
        guard recogniser.state == .ended else { return }
        switch canvas.hit(at: recogniser.location(in: canvas)) {
        case .channel(let id): onRequest?(.channel(id))
        case .programme(let programme): onRequest?(.programme(programme))
        case .add: onRequest?(.add)
        case .clock: returnToNow()
        case nil: break
        }
    }

    // MARK: The channel's menu

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        // Never while the guide moves, nor from the touch that stopped it.
        guard !scrollView.isDragging, !scrollView.isDecelerating, !touchStoppedScroll,
              let id = channel(at: canvas.convert(location, from: scrollView)),
              let channel = LiveStore.shared.channel(id) else { return nil }
        touchOpenedMenu = true
        return UIContextMenuConfiguration(identifier: id as NSString, previewProvider: nil) { [weak self] _ in
            LiveChannelMenu.uiMenu(for: channel) { self?.editAfterMenu = id }
        }
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                previewForHighlightingMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        liftedPreview = (configuration.identifier as? String).flatMap(liftedRow)
        return liftedPreview
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                previewForDismissingMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        defer { liftedPreview = nil }
        // The menu may have moved or removed the channel. The guide takes
        // that in first, so the row is set down where it now belongs, and a
        // removed one just fades.
        update(content: .current())
        guard let id = configuration.identifier as? String, let lifted = liftedPreview,
              let centre = boxCentre(id) else { return nil }
        return lifted.retargetedPreview(with: UIPreviewTarget(container: self, center: centre))
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration,
                                animator: (any UIContextMenuInteractionAnimating)?) {
        guard let id = editAfterMenu else { return }
        editAfterMenu = nil
        let edit = { [weak self] in
            guard let self else { return }
            onRequest?(.edit(id))
        }
        if let animator { animator.addCompletion(edit) } else { edit() }
    }

    /// A picture of the channel's tile, its name and what's on, cut to the
    /// same rounded shape that marks what's playing, for the menu to lift.
    private func liftedRow(_ channelID: String) -> UITargetedPreview? {
        guard let box = canvas.frame(of: .channel(channelID)), let centre = boxCentre(channelID),
              box.width > 0, box.height > 0 else { return nil }
        let frame = CGRect(origin: .zero, size: box.size)
        let renderer = UIGraphicsImageRenderer(size: box.size)
        let words = renderer.image { _ in
            canvas.drawHierarchy(in: CGRect(x: -box.minX, y: -box.minY, width: canvas.bounds.width, height: canvas.bounds.height),
                                 afterScreenUpdates: false)
        }
        var picture = words
        if channelID != content.tunedChannelID {
            // The drawing is words on black. Screened over the box's own
            // colour the black drops out, so the row lifts as the same dark
            // box that marks what's playing, not as a black hole in the
            // dimmed page. The channel that's playing is already in its box.
            picture = renderer.image { context in
                LiveGuideTone.box.setFill()
                context.fill(frame)
                words.draw(in: frame, blendMode: .screen, alpha: 1)
            }
        }
        let lifted = UIImageView(image: picture)
        lifted.frame = frame
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = LiveGuideTone.box
        parameters.visiblePath = UIBezierPath(roundedRect: frame, cornerRadius: canvas.metrics.channelFocusRadius)
        return UITargetedPreview(view: lifted, parameters: parameters, target: UIPreviewTarget(container: self, center: centre))
    }

    /// The middle of a channel's box, in this view.
    private func boxCentre(_ channelID: String) -> CGPoint? {
        guard let box = canvas.frame(of: .channel(channelID)) else { return nil }
        return convert(CGPoint(x: box.midX, y: box.midY), from: canvas)
    }

    /// The channel whose row a point is in, anywhere along it.
    private func channel(at point: CGPoint) -> String? {
        guard point.y >= canvas.metrics.headerHeight else { return nil }
        return content.channels.first { entry in
            guard let frame = canvas.rowFrame(entry.channel.id) else { return false }
            return point.y >= frame.minY && point.y < frame.maxY
        }?.channel.id
    }

    private func returnToNow() {
        heldMoment = nil
        scroll(to: CGPoint(x: 0, y: position.y), animated: true)
    }

    // MARK: VoiceOver

    // Each channel is one element with its menu as actions. Swiping up or
    // down moves through its titles, and the guide with them, for every
    // channel at once: each says what's on at that moment, and a press opens
    // a later title's sheet. The clock is an element only while the guide is
    // scrolled on, when it returns to now.

    private static func traits(isTuned: Bool) -> UIAccessibilityTraits {
        isTuned ? [.button, .adjustable, .selected] : [.button, .adjustable]
    }

    /// The moment beside the now line while the guide is scrolled on, or nil
    /// at now.
    private var spokenMoment: Date? {
        if let heldMoment { return heldMoment > canvas.now ? heldMoment : nil }
        guard position.x > 2, canvas.metrics.pointsPerMinute > 0 else { return nil }
        return canvas.now.addingTimeInterval(Double(position.x / canvas.metrics.pointsPerMinute) * 60)
    }

    private func timeline(_ channelID: String) -> LivePhoneTimeline {
        LivePhoneTimeline(programmes: canvas.rows.first { $0.id == channelID }?.programmes ?? [])
    }

    /// What VoiceOver says is on a channel: at now, or at the moment the
    /// guide is scrolled to.
    private func spokenProgramme(_ channelID: String) -> LiveProgramme? {
        guard let moment = spokenMoment else { return canvas.currentProgramme(channelID) }
        let timeline = timeline(channelID)
        return timeline.index(at: moment).map { timeline.programmes[$0] }
    }

    private func step(later: Bool, on channelID: String) {
        let now = canvas.now
        let moment = spokenMoment ?? now
        if later {
            guard let start = timeline(channelID).start(after: moment, limit: .distantFuture) else { return }
            heldMoment = start
        } else {
            guard spokenMoment != nil else { return }
            heldMoment = timeline(channelID).start(before: moment, now: now)
        }
        scrollToHeldMoment()
        UIAccessibility.post(notification: .layoutChanged, argument: nil)
    }

    private func scrollToHeldMoment() {
        let distance = heldMoment.map { canvas.metrics.distance(from: canvas.now, to: $0) } ?? 0
        scroll(to: CGPoint(x: max(0, distance), y: position.y), animated: false)
    }

    /// The guide stays at the moment VoiceOver chose until it has passed, so
    /// what's on screen is what's said.
    private func keepHeldMoment() {
        guard let held = heldMoment, !scrollView.isDragging, !scrollView.isDecelerating else { return }
        scrollToHeldMoment()
        if held <= canvas.now { heldMoment = nil }
    }

    private func rebuildAccessibility() {
        var elements: [String: LiveWideGuideElement] = [:]
        for entry in content.channels {
            let id = entry.channel.id
            let element = channelElements[id] ?? LiveWideGuideElement(accessibilityContainer: self)
            element.accessibilityLabel = entry.channel.name
            element.accessibilityTraits = Self.traits(isTuned: id == content.tunedChannelID)
            element.frame = { [weak self] in self?.canvas.frame(of: .channel(id)).flatMap { self?.convert($0, from: self?.canvas) } }
            element.value = { [weak self] in self?.spokenValue(for: id, status: entry.status) }
            element.activate = { [weak self] in
                guard let self else { return }
                if let later = spokenProgramme(id), later.start > canvas.now {
                    onRequest?(.programme(later))
                } else {
                    onRequest?(.channel(id))
                }
            }
            element.step = { [weak self] later in self?.step(later: later, on: id) }
            element.actions = { [weak self] in self?.spokenActions(for: id) ?? [] }
            element.focused = { [weak self] in self?.bringIntoView(id) }
            elements[id] = element
        }
        channelElements = elements
        nowElement.accessibilityLabel = String(localized: "Now", comment: "Returns the Live guide to the present moment")
        nowElement.accessibilityTraits = .button
        nowElement.frame = { [weak self] in
            guard let self else { return nil }
            let width = canvas.metrics.pinnedWidth
            return CGRect(x: isMirrored ? bounds.width - width : 0, y: 0, width: width, height: canvas.metrics.headerHeight)
        }
        nowElement.activate = { [weak self] in self?.returnToNow() }
        addElement.accessibilityLabel = String(localized: "Add Channel")
        addElement.accessibilityTraits = .button
        addElement.frame = { [weak self] in self?.canvas.frame(of: .add).flatMap { self?.convert($0, from: self?.canvas) } }
        addElement.activate = { [weak self] in self?.onRequest?(.add) }
        UIAccessibility.post(notification: .layoutChanged, argument: nil)
    }

    override var isAccessibilityElement: Bool {
        get { false }
        set {}
    }

    override var accessibilityElements: [Any]? {
        get {
            var elements: [Any] = []
            if position.x > 2 { elements.append(nowElement) }
            elements += content.channels.compactMap { channelElements[$0.channel.id] }
            if content.showsAdd { elements.append(addElement) }
            return elements
        }
        set {}
    }

    private func spokenValue(for channelID: String, status: LiveStore.Status) -> String? {
        guard let programme = spokenProgramme(channelID) else { return LiveGuideText.message(for: status) }
        let now = canvas.now
        let when: String
        if programme.start > now {
            let day = LiveGuideText.dayIfAnother(programme.start, than: now)
            when = [day, LiveGuideText.time(programme.start)].compactMap { $0 }.joined(separator: " ")
        } else {
            when = LiveGuideText.left(minutes: LiveGuideText.minutesLeft(programme, at: now))
        }
        var parts = [LiveGuideText.title(programme), when]
        if programme.isTonightsFilm { parts.append(LiveGuideText.tonightsFilm) }
        return parts.formatted(.list(type: .and, width: .narrow))
    }

    /// The channel's menu, item for item, as VoiceOver actions.
    private func spokenActions(for channelID: String) -> [UIAccessibilityCustomAction] {
        guard let channel = LiveStore.shared.channel(channelID) else { return [] }
        let menu = LiveChannelMenu.uiMenu(for: channel) { [weak self] in self?.onRequest?(.edit(channelID)) }
        return Self.actions(in: menu).map { item in
            UIAccessibilityCustomAction(name: item.title) { _ in
                MainActor.assumeIsolated { item.performWithSender(nil, target: nil) }
                return true
            }
        }
    }

    private static func actions(in menu: UIMenu) -> [UIAction] {
        var found: [UIAction] = []
        for child in menu.children {
            if let action = child as? UIAction {
                found.append(action)
            } else if let submenu = child as? UIMenu {
                found += actions(in: submenu)
            }
        }
        return found
    }

    /// VoiceOver moved to a channel that's under the header or off the
    /// bottom: its row scrolls into view.
    private func bringIntoView(_ channelID: String) {
        guard let frame = canvas.rowFrame(channelID) else { return }
        let top = canvas.metrics.headerHeight
        let bottom = bounds.height - canvas.metrics.rowsBottomInset
        if frame.minY < top {
            scroll(to: CGPoint(x: position.x, y: position.y - (top - frame.minY)), animated: false)
        } else if frame.maxY > bottom {
            scroll(to: CGPoint(x: position.x, y: position.y + frame.maxY - bottom), animated: false)
        }
    }

    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        let evening = max(120, bounds.width - canvas.metrics.pinnedWidth)
        let page = max(canvas.metrics.rowHeight, bounds.height - canvas.metrics.headerHeight - canvas.metrics.rowsBottomInset)
        var target = position
        switch direction {
        case .left: target.x += isMirrored ? -evening : evening
        case .right: target.x -= isMirrored ? -evening : evening
        case .up: target.y += page
        case .down: target.y -= page
        default: return false
        }
        let before = position
        // Going up or down the channels keeps the moment VoiceOver chose.
        if target.x != position.x { heldMoment = nil }
        scroll(to: target, animated: false)
        guard position != before else { return false }
        // Says the moment now under the now line's edge.
        let minutes = canvas.metrics.pointsPerMinute > 0 ? position.x / canvas.metrics.pointsPerMinute : 0
        let moment = Date.now.addingTimeInterval(Double(minutes) * 60)
        UIAccessibility.post(notification: .pageScrolled, argument: LiveGuideText.time(moment))
        return true
    }
}

/// A place a hardware keyboard's focus can land. Return or Space presses it.
/// It takes no touches, so the guide under it scrolls and presses as ever.
private final class LiveWideGuideFocusTarget: UIView {
    var activate: (() -> Void)?

    override var canBecomeFocused: Bool { true }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { false }

    func place(_ frame: CGRect, radius: CGFloat) {
        guard frame != self.frame else { return }
        self.frame = frame
        focusEffect = UIFocusHaloEffect(roundedRect: bounds, cornerRadius: radius, curve: .continuous)
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        // Taken here so the press that began on this target also ends on it.
        if !presses.contains(where: { $0.type == .select }) { super.pressesBegan(presses, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.type == .select }) {
            activate?()
        } else {
            super.pressesEnded(presses, with: event)
        }
    }
}

/// One thing VoiceOver can land on in the guide. The guide is a drawing, so
/// each element asks where it is and what it says when VoiceOver needs it.
private final class LiveWideGuideElement: UIAccessibilityElement {
    var frame: (() -> CGRect?)?
    var value: (() -> String?)?
    var activate: (() -> Void)?
    var actions: (() -> [UIAccessibilityCustomAction])?
    var focused: (() -> Void)?
    /// Moves to the next title, or the one before.
    var step: ((_ later: Bool) -> Void)?

    override var accessibilityFrame: CGRect {
        get {
            guard let container = accessibilityContainer as? UIView, let frame = frame?() else { return .zero }
            return UIAccessibility.convertToScreenCoordinates(frame, in: container)
        }
        set {}
    }

    override var accessibilityValue: String? {
        get { value?() }
        set {}
    }

    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get { actions?() }
        set {}
    }

    override func accessibilityActivate() -> Bool {
        guard let activate else { return false }
        activate()
        return true
    }

    override func accessibilityIncrement() { step?(true) }
    override func accessibilityDecrement() { step?(false) }

    override func accessibilityElementDidBecomeFocused() {
        focused?()
    }
}
#endif
