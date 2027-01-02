#if os(iOS)
import UIKit

/// Round from the end of a guide to its top, on iPhone and iPad.
///
/// A scroll that reaches the end stops there, as any list's does. A pull that
/// starts with the last channel in sight fills the ring under it, and letting
/// go of a full one goes to the first. Thrown, or let go of early, it only
/// springs back.
@MainActor
final class LiveTouchLoop: UIView {
    /// How far past the end is enough. The list gives about half of what the
    /// finger does.
    static let pull: CGFloat = 60
    /// Faster than this and it was thrown, in points a millisecond.
    static let thrown: CGFloat = 0.8

    private weak var scroll: UIScrollView?
    /// What the guide keeps clear under its last row, which is where this is.
    private var room: CGFloat = 0
    private var isArmed = false
    private(set) var progress: CGFloat = 0
    private let circle = UIView()
    private let arrow = UIImageView(image: UIImage(systemName: "arrow.up", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)))
    private let ring = CAShapeLayer()
    private let label = UILabel()
    private let tick = UIImpactFeedbackGenerator(style: .light)

    private static let side: CGFloat = 44

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 260, height: Self.side + 28))
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        alpha = 0
        circle.frame = CGRect(x: (bounds.width - Self.side) / 2, y: 0, width: Self.side, height: Self.side)
        circle.layer.cornerRadius = Self.side / 2
        addSubview(circle)
        arrow.contentMode = .center
        arrow.frame = circle.bounds
        circle.addSubview(arrow)
        let middle = CGPoint(x: Self.side / 2, y: Self.side / 2)
        ring.path = UIBezierPath(arcCenter: middle, radius: Self.side / 2 - 1.25, startAngle: -.pi / 2, endAngle: .pi * 1.5, clockwise: true).cgPath
        ring.fillColor = nil
        ring.strokeColor = UIColor.white.cgColor
        ring.lineWidth = 2.5
        ring.lineCap = .round
        ring.strokeEnd = 0
        circle.layer.addSublayer(ring)
        label.frame = CGRect(x: 0, y: Self.side + 8, width: bounds.width, height: 20)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.adjustsFontSizeToFitWidth = true
        label.textAlignment = .center
        label.textColor = UIColor(white: 1, alpha: 0.6)
        addSubview(label)
        show(0)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private static func end(of scroll: UIScrollView) -> CGFloat { scroll.contentSize.height - scroll.bounds.height }

    /// A finger has started to move the list. Only one that's standing with its
    /// last channel wholly in sight, which looks like its end, and that there's
    /// something to go back through, can be pulled.
    func dragBegan(in scroll: UIScrollView, room: CGFloat, isAllowed: Bool = true) {
        self.scroll = scroll
        self.room = room
        let end = Self.end(of: scroll)
        isArmed = isAllowed && !scroll.isDecelerating && end > 1 && scroll.contentOffset.y >= end - max(1, room)
        guard isArmed else { return }
        if superview !== scroll { scroll.addSubview(self) }
        tick.prepare()
    }

    /// Follows the list, for as long as it's past its end.
    func scrolled() {
        guard let scroll, isArmed || progress > 0 else { return }
        let past = scroll.contentOffset.y - Self.end(of: scroll)
        center = CGPoint(x: scroll.contentOffset.x + scroll.bounds.width / 2, y: scroll.contentSize.height - room + 14 + bounds.height / 2)
        let next = min(1, max(0, past / Self.pull))
        // On its way back it empties, and says nothing.
        if isArmed, next >= 1, progress < 1 { tick.impactOccurred() }
        show(next)
    }

    /// The finger has let go. True when the guide goes round to its top.
    func dragEnds(velocity: CGPoint) -> Bool {
        defer { isArmed = false }
        return isArmed && progress >= 1 && abs(velocity.y) < Self.thrown
    }

    /// The guide is at its top, or has changed.
    func reset() {
        isArmed = false
        show(0)
    }

    private func show(_ next: CGFloat) {
        progress = next
        let isFull = next >= 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ring.strokeEnd = next
        CATransaction.commit()
        alpha = min(1, next * 2)
        circle.backgroundColor = isFull ? .white : UIColor(white: 1, alpha: 0.09)
        arrow.tintColor = isFull ? .black : UIColor(white: 1, alpha: 0.72)
        label.text = isFull ? Self.letGo : Self.keepPulling
    }

    private static var keepPulling: String {
        String(localized: "Pull for the top", comment: "Live on iPhone and iPad: under the last channel while the guide is pulled past its end")
    }

    private static var letGo: String {
        String(localized: "Let go for the top", comment: "Live on iPhone and iPad: under the last channel once the guide has been pulled far enough. Letting go shows the first channel")
    }

    /// The guide changes places rather than flying past thousands of channels.
    static func goRound(_ guide: UIView, _ change: @escaping () -> Void) {
        UIView.transition(with: guide, duration: 0.3, options: [.transitionCrossDissolve, .allowUserInteraction], animations: change)
    }
}
#endif
