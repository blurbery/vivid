#if os(iOS)
import SwiftUI
import UIKit

/// What a finger does on a picture, or on a channel that can be added: a tap,
/// a hold for the system's menu, and a drag. It's drawn clear over them.
///
/// It's UIKit's, as a drag has to give way to the row's own scrolling, and a
/// held picture has to stay where it is while its menu opens.
struct LiveMultiviewTouchHand: UIViewRepresentable {
    enum Drag: Equatable {
        /// Any way, for a small picture.
        case free
        /// Only up, out of a row that scrolls sideways.
        case up
    }

    /// Where a drag is, in the window.
    struct Move: Equatable {
        var by: CGSize
        var finger: CGPoint
        /// What's dragged, where it stood as the drag began.
        var from: CGRect
    }

    var drag: Drag?
    /// Told where it is in the window.
    var onTap: (CGRect) -> Void = { _ in }
    var onPress: (Bool) -> Void = { _ in }
    var onDrag: (Move) -> Void = { _ in }
    /// `isCancelled` when something else took the touch away.
    var onDrop: (Move, _ isCancelled: Bool) -> Void = { _, _ in }
    /// Nil for nothing to hold it for. Made as the menu opens.
    var menu: (() -> UIMenu?)?

    func makeUIView(context: Context) -> Surface { Surface() }

    func updateUIView(_ view: Surface, context: Context) { view.take(self) }

    final class Surface: UIView, UIGestureRecognizerDelegate, UIContextMenuInteractionDelegate {
        private var hand = LiveMultiviewTouchHand()
        private let pan = UIPanGestureRecognizer()
        private var interaction: UIContextMenuInteraction?
        private var start = CGRect.zero
        private var last: Move?

        init() {
            super.init(frame: .zero)
            backgroundColor = .clear
            isAccessibilityElement = false
            addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
            pan.addTarget(self, action: #selector(panned))
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            addGestureRecognizer(pan)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        func take(_ hand: LiveMultiviewTouchHand) {
            self.hand = hand
            // One that's under way is finished, whatever has become of the
            // picture.
            if pan.isEnabled != (hand.drag != nil), pan.state == .possible || pan.state == .failed { pan.isEnabled.toggle() }
            if hand.menu != nil, interaction == nil {
                let made = UIContextMenuInteraction(delegate: self)
                addInteraction(made)
                interaction = made
            } else if hand.menu == nil, let interaction {
                removeInteraction(interaction)
                self.interaction = nil
            }
        }

        @objc private func tapped() { hand.onTap(convert(bounds, to: nil)) }

        @objc private func panned() {
            switch pan.state {
            case .began:
                start = convert(bounds, to: nil)
                // From here, so it doesn't jump by what it took to be a drag.
                pan.setTranslation(.zero, in: window)
                move()
            case .changed: move()
            case .ended, .cancelled, .failed:
                // Where it was let go, which can be a step further on.
                if pan.state == .ended, last != nil { last = place() }
                guard let last else { return }
                self.last = nil
                hand.onDrop(last, pan.state != .ended)
            default: break
            }
        }

        private func move() {
            let move = place()
            last = move
            hand.onDrag(move)
        }

        /// In the window, as the picture under the finger moves with it.
        private func place() -> Move {
            let by = pan.translation(in: window)
            return Move(by: CGSize(width: by.x, height: by.y), finger: pan.location(in: window), from: start)
        }

        override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard gesture === pan else { return super.gestureRecognizerShouldBegin(gesture) }
            switch hand.drag {
            case nil: return false
            case .free: return true
            // Which way it's going: how far it has come is still nothing here.
            case .up: return Self.leavesRow(pan.velocity(in: window))
            }
        }

        /// The row's own scrolling waits to hear whether a card is being taken
        /// out of it, which is known as soon as the finger moves.
        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            gesture === pan && hand.drag == .up && other is UIPanGestureRecognizer && other.view is UIScrollView
        }

        /// Up more than along, so a row still scrolls under a finger that's
        /// a little unsteady.
        static func leavesRow(_ speed: CGPoint) -> Bool { speed.y < 0 && -speed.y > abs(speed.x) }

        // A card looks pressed while a finger is on it, as a button does.

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            super.touchesBegan(touches, with: event)
            hand.onPress(true)
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            super.touchesEnded(touches, with: event)
            hand.onPress(false)
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            super.touchesCancelled(touches, with: event)
            hand.onPress(false)
        }

        // MARK: The menu

        func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
            guard let menu = hand.menu?(), !menu.children.isEmpty else { return nil }
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu }
        }

        /// Nothing is lifted: the picture plays on in its place, and the menu
        /// stands beside it.
        private var still: UITargetedPreview? {
            guard window != nil else { return nil }
            let parameters = UIPreviewParameters()
            parameters.backgroundColor = .clear
            parameters.shadowPath = UIBezierPath()
            return UITargetedPreview(view: self, parameters: parameters)
        }

        func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
                                    highlightPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? { still }

        func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
                                    dismissalPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? { still }
    }
}
#endif
