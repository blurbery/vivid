#if os(iOS)
import SwiftUI
import UIKit

/// Live's sidebar on iPhone, iPad and iPhone Duo: a slim grabber at the
/// page's leading edge, and a glass panel that opens out of it.
///
/// It's drawn in UIKit so the glass is one real effect view whose frame
/// follows the finger, and so its drags are told from the list's own scroll
/// by the system. What's in the panel is SwiftUI (`LiveTouchSidebarList`).
///
/// Closed, it takes touches only in a strip at the leading edge. Everything
/// else goes through to the page.
@MainActor
final class LiveTouchSidebarController: UIViewController, UIGestureRecognizerDelegate, UIPointerInteractionDelegate {
    var page: LiveTouchSidebarStage.Page {
        didSet { if page != oldValue, isViewLoaded { view.setNeedsLayout() } }
    }

    private let stage = LiveTouchSidebarStage.shared
    private let shadow = UIView()
    private let shadowMask = CAShapeLayer()
    private let glass = UIVisualEffectView(effect: nil)
    private let rim = UIView()
    private let grabber = UIView()
    private let handle = UIButton(type: .custom)
    private var contents: UIHostingController<LiveTouchSidebarList>?
    private let pan = UIPanGestureRecognizer()
    private let tap = UITapGestureRecognizer()

    private(set) var spring = LiveTouchSidebarSpring(p: 0, velocity: 0, target: 0)
    private(set) var metrics: LiveTouchSidebarMetrics?
    private var link: CADisplayLink?
    private var lastStep: CFTimeInterval = 0
    private var dragStart: CGFloat = 0
    private var hasGlass = false
    private var contentTop: CGFloat = -1
    /// With Reduce Motion the panel fades at its full size, and this is how
    /// much of it shows.
    private var fade: CGFloat = 0

    private static let shade = UIColor.black.withAlphaComponent(0.3)

    init(page: LiveTouchSidebarStage.Page) {
        self.page = page
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let root = LiveTouchSidebarRoot()
        root.takes = { [weak self] in self?.takes($0) ?? false }
        root.escape = { [weak self] in self?.escape() ?? false }
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        stage.controller = self

        shadow.isUserInteractionEnabled = false
        shadow.layer.shadowColor = UIColor.black.cgColor
        shadow.layer.shadowOffset = CGSize(width: 0, height: 24)
        shadow.layer.shadowRadius = 35
        shadow.layer.shadowOpacity = 0
        // The shadow falls around the glass, never under it, where it would
        // only darken what shows through.
        shadowMask.fillRule = .evenOdd
        shadow.layer.mask = shadowMask
        view.addSubview(shadow)

        glass.contentView.clipsToBounds = true
        view.addSubview(glass)

        rim.isUserInteractionEnabled = false
        rim.layer.borderColor = UIColor(white: 1, alpha: 0.12).cgColor
        rim.layer.borderWidth = 1
        rim.layer.cornerCurve = .continuous
        view.addSubview(rim)

        grabber.isUserInteractionEnabled = false
        grabber.backgroundColor = UIColor(white: 1, alpha: 0.6)
        grabber.layer.cornerRadius = LiveTouchSidebarMetrics.grabberSize.width / 2
        view.addSubview(grabber)

        // What a tap, VoiceOver and a keyboard's focus land on. It draws
        // nothing itself.
        handle.addTarget(self, action: #selector(toggle), for: .primaryActionTriggered)
        handle.focusEffect = UIFocusHaloEffect()
        view.addSubview(handle)

        pan.addTarget(self, action: #selector(panned))
        pan.delegate = self
        // Two fingers on a trackpad open it as a finger on the glass does.
        pan.allowedScrollTypesMask = .continuous
        view.addGestureRecognizer(pan)
        tap.addTarget(self, action: #selector(tapped))
        tap.delegate = self
        view.addGestureRecognizer(tap)
        view.addInteraction(UIPointerInteraction(delegate: self))
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        stopSpring()
        if stage.controller === self { stage.turned(open: false) }
    }

    // MARK: Layout

    private var isRightToLeft: Bool { view.effectiveUserInterfaceLayoutDirection == .rightToLeft }
    private var reducesMotion: Bool { UIAccessibility.isReduceMotionEnabled }
    private var isOpen: Bool { spring.target > 0.5 }

    /// Mirrors a frame laid out from the leading edge.
    private func place(_ frame: CGRect) -> CGRect {
        guard isRightToLeft else { return frame }
        return CGRect(x: view.bounds.width - frame.maxX, y: frame.minY, width: frame.width, height: frame.height)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let top = view.convert(CGPoint(x: 0, y: page.guideTop), from: nil).y
        let rows = view.convert(CGPoint(x: 0, y: page.rowsTop), from: nil).y
        let next = LiveTouchSidebarMetrics(
            size: view.bounds.size, leading: page.leading, safeTop: view.window?.safeAreaInsets.top ?? view.safeAreaInsets.top,
            guideTop: top, rowsTop: rows, isWide: page.isWide, isPhone: traitCollection.userInterfaceIdiom == .phone
        )
        guard next != metrics else { return }
        metrics = next
        if next.contentTop != contentTop {
            contentTop = next.contentTop
            showContents(top: contentTop)
        }
        apply()
    }

    private func showContents(top: CGFloat) {
        let list = LiveTouchSidebarList(contentTop: top) { [weak self] in self?.choose($0) }
        if let contents {
            contents.rootView = list
            return
        }
        let host = UIHostingController(rootView: list)
        host.safeAreaRegions = []
        host.view.backgroundColor = .clear
        addChild(host)
        glass.contentView.addSubview(host.view)
        host.didMove(toParent: self)
        contents = host
    }

    /// Draws everything where `p` puts it. It runs for every frame of a drag
    /// and of the spring, and lays nothing out again: the contents keep the
    /// open panel's size and are only uncovered.
    private func apply() {
        guard let metrics else { return }
        let still = reducesMotion
        let frame = LiveTouchSidebarFrame(metrics, p: still ? (fade > 0 ? 1 : 0) : spring.p)
        let shown = still ? fade : 1
        let glassFrame = place(frame.glass)
        glass.frame = glassFrame
        rim.frame = glassFrame
        rim.alpha = frame.glassOpacity * shown
        setRadius(frame.radius)
        setGlass(frame.glassOpacity > 0 && (!still || isOpen))

        let path = UIBezierPath(roundedRect: CGRect(origin: .zero, size: glassFrame.size), cornerRadius: frame.radius)
        shadow.frame = glassFrame
        shadow.layer.shadowPath = path.cgPath
        shadow.layer.shadowOpacity = Float(0.55 * frame.shadowOpacity * shown)
        let around = UIBezierPath(rect: CGRect(origin: .zero, size: glassFrame.size).insetBy(dx: -220, dy: -220))
        around.append(path)
        shadowMask.path = around.cgPath

        if let contents {
            let panel = place(metrics.panel)
            let shift = isRightToLeft ? -frame.contentShift : frame.contentShift
            contents.view.frame = CGRect(x: panel.minX - glassFrame.minX + shift, y: panel.minY - glassFrame.minY, width: panel.width, height: panel.height)
            contents.view.alpha = frame.contentOpacity * shown
            // Out of reach, and out of VoiceOver's, until it's there.
            contents.view.isHidden = frame.contentOpacity == 0
        }
        grabber.frame = place(frame.grabber)
        handle.frame = place(metrics.hitArea(around: frame.grabber))
        glass.accessibilityViewIsModal = isOpen
        handle.accessibilityLabel = isOpen
            ? String(localized: "Hide Sidebar", comment: "VoiceOver: closes Live's list of channel sections")
            : String(localized: "Show Sidebar", comment: "VoiceOver: opens Live's list of channel sections")
    }

    private func setRadius(_ radius: CGFloat) {
        rim.layer.cornerRadius = radius
        if #available(iOS 26, *) {
            let corners = UICornerConfiguration.uniformCorners(radius: .fixed(radius))
            glass.cornerConfiguration = corners
            glass.contentView.cornerConfiguration = corners
        } else {
            glass.layer.cornerRadius = radius
            glass.layer.cornerCurve = .continuous
            glass.clipsToBounds = true
        }
    }

    /// The glass comes and goes as the system's own does: the effect is set
    /// inside an animation, never faded by its opacity.
    private func setGlass(_ wanted: Bool) {
        guard wanted != hasGlass else { return }
        hasGlass = wanted
        let effect: UIVisualEffect?
        if !wanted {
            effect = nil
        } else if #available(iOS 26, *) {
            // The app's own glass: regular Liquid Glass under the shade that
            // brings it down to the platter's.
            effect = UIGlassEffect(style: .regular)
        } else {
            effect = UIBlurEffect(style: .systemUltraThinMaterialDark)
        }
        UIView.animate(withDuration: reducesMotion ? 0.2 : 0.12, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) { [glass] in
            glass.effect = effect
            glass.contentView.backgroundColor = wanted ? Self.shade : .clear
        }
    }

    // MARK: Opening and closing

    /// Sends it to open or closed from wherever it is, starting at
    /// `velocity`, in `p` a second.
    func settle(open: Bool, velocity: CGFloat = 0) {
        let wasOpen = isOpen
        spring.target = open ? 1 : 0
        spring.velocity = velocity
        stage.turned(open: open)
        if open != wasOpen { announce(open: open) }
        guard !reducesMotion else { return fadePanel(open: open) }
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(step))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        lastStep = 0
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func step(_ link: CADisplayLink) {
        let seconds = lastStep == 0 ? link.duration : link.targetTimestamp - lastStep
        lastStep = link.targetTimestamp
        spring.advance(by: seconds)
        apply()
        if spring.isSettled { stopSpring() }
    }

    private func stopSpring() {
        link?.invalidate()
        link = nil
    }

    /// Reduce Motion: no growing. The panel fades in at its full size and
    /// out the same way.
    private func fadePanel(open: Bool) {
        stopSpring()
        spring.p = spring.target
        spring.velocity = 0
        if open, fade == 0 {
            // In place, unseen, before it shows.
            fade = 0.001
            apply()
        }
        UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]) { [self] in
            fade = open ? 1 : 0.001
            apply()
        } completion: { [self] _ in
            guard !isOpen else { return }
            fade = 0
            apply()
        }
    }

    private func announce(open: Bool) {
        if open {
            becomeFirstResponder()
            UIAccessibility.post(notification: .screenChanged, argument: contents?.view)
        } else {
            resignFirstResponder()
            UIAccessibility.post(notification: .screenChanged, argument: handle)
        }
    }

    private func choose(_ row: LiveSidebarModel.Row) {
        // The guide changes under the panel as it goes.
        if let section = row.section {
            stage.model.choose(section)
        } else {
            stage.isAddingPlaylist = true
        }
        settle(open: false)
    }

    @objc private func toggle() { settle(open: !isOpen) }

    /// Escape on a keyboard, and VoiceOver's two-finger scrub.
    @discardableResult
    private func escape() -> Bool {
        guard isOpen else { return false }
        settle(open: false)
        return true
    }

    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        guard isOpen else { return nil }
        return [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(escapeKey))]
    }

    @objc private func escapeKey() { escape() }

    // MARK: Touches

    /// Closed, only the strip at the leading edge is the sidebar's. Open, a
    /// touch anywhere beside the panel closes it.
    private func takes(_ point: CGPoint) -> Bool {
        guard let metrics else { return false }
        if isOpen || spring.p > 0.5 { return true }
        return place(metrics.edge).contains(point) || handle.frame.contains(point)
    }

    @objc private func tapped() {
        settle(open: !isOpen)
    }

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        let side: CGFloat = isRightToLeft ? -1 : 1
        switch pan.state {
        case .began:
            beginDrag()
        case .changed:
            drag(by: pan.translation(in: view).x * side)
        case .ended, .cancelled, .failed:
            endDrag(by: pan.translation(in: view).x * side, velocity: pan.velocity(in: view).x * side)
        default:
            break
        }
    }

    // A drag is the handle's own, or a swipe on the page's guide that opens
    // the sidebar the same way. Travel and velocity are in points towards
    // the trailing side.

    /// False when there's nothing to drag yet.
    @discardableResult
    func beginDrag() -> Bool {
        guard metrics != nil else { return false }
        stopSpring()
        dragStart = spring.p
        // Its list is read before there's any of it to see.
        if !isOpen { stage.model.opened() }
        return true
    }

    func drag(by travel: CGFloat) {
        // With Reduce Motion nothing follows the finger: it opens or closes
        // when the finger lifts.
        guard let metrics, !reducesMotion else { return }
        spring.p = LiveTouchSidebarSpring.dragged(from: dragStart, by: travel, over: metrics.travel)
        spring.velocity = 0
        apply()
    }

    func endDrag(by travel: CGFloat, velocity: CGFloat) {
        guard let metrics else { return }
        let speed = velocity / metrics.travel
        let open: Bool
        if reducesMotion {
            open = travel > 0
        } else {
            open = LiveTouchSidebarSpring.target(p: spring.p, velocity: speed) > 0.5
        }
        settle(open: open, velocity: speed)
    }

    func gestureRecognizerShouldBegin(_ recogniser: UIGestureRecognizer) -> Bool {
        guard recogniser === pan else { return true }
        // Only a drag that starts sideways is the sidebar's. One that starts
        // up or down scrolls its list, or does nothing at the page's edge.
        let velocity = pan.velocity(in: view)
        guard abs(velocity.x) > abs(velocity.y) else { return false }
        if isOpen { return true }
        return velocity.x * (isRightToLeft ? -1 : 1) > 0
    }

    func gestureRecognizer(_ recogniser: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard recogniser === tap, let metrics, isOpen else { return true }
        // A tap in the panel is for what's in it.
        return !place(metrics.panel).contains(touch.location(in: view))
    }

    /// The list's own scroll waits to see whether a drag is the sidebar's.
    func gestureRecognizer(_ recogniser: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        guard recogniser === pan, let scroller = other.view as? UIScrollView, let contents else { return false }
        return other === scroller.panGestureRecognizer && scroller.isDescendant(of: contents.view)
    }

    // MARK: Pointer

    func pointerInteraction(_ interaction: UIPointerInteraction, regionFor request: UIPointerRegionRequest, defaultRegion: UIPointerRegion) -> UIPointerRegion? {
        handle.frame.contains(request.location) ? UIPointerRegion(rect: handle.frame) : nil
    }

    func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? {
        UIPointerStyle(shape: .roundedRect(handle.frame.insetBy(dx: 2, dy: 4), radius: 8))
    }
}

/// The sidebar's whole area, which lets through every touch the sidebar
/// doesn't want.
private final class LiveTouchSidebarRoot: UIView {
    var takes: (CGPoint) -> Bool = { _ in false }
    var escape: () -> Bool = { false }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { takes(point) }

    override func accessibilityPerformEscape() -> Bool { escape() }
}
#endif
