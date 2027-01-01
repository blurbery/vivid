#if os(iOS)
import SwiftUI
import UIKit

/// The brief note after a category or channel is hidden, with Undo: "Sport
/// hidden". It stands at the bottom of the window above the tab bar, where
/// the sidebar's refresh says how it went, over the panel if that's open. One
/// at a time: a newer one takes its place. With nothing pressed it goes by
/// itself, and what was hidden stays hidden.
@MainActor
enum LiveTouchUndoNote {
    private static var showing: (view: UIView, host: UIViewController)?
    private static var leaving: Task<Void, Never>?
    /// From its bottom edge to the window's.
    private static var rise: NSLayoutConstraint?
    private static let fade: TimeInterval = 0.26

    static func show(_ undo: LiveSidebarUndo, take: @escaping () -> Void) {
        hide(animated: false)
        guard let window = LiveToast.keyWindow else { return }
        let words = LiveTouchSidebarWords.hidden(undo.name)
        let host = UIHostingController(rootView: LiveTouchUndoPill(words: words) {
            hide()
            // Someone else may be about to watch.
            guard !TVSavedAccountStore.shared.showsSelector else { return }
            take()
        })
        host.safeAreaRegions = []
        host.sizingOptions = .intrinsicContentSize
        let view: UIView = host.view
        view.backgroundColor = .clear
        view.translatesAutoresizingMaskIntoConstraints = false
        window.addSubview(view)
        LiveToast.settle(in: window)
        let rise = view.bottomAnchor.constraint(equalTo: window.bottomAnchor, constant: -LiveToast.lowRoom(in: window, above: LiveToast.lowTop(in: window)))
        self.rise = rise
        NSLayoutConstraint.activate([
            view.centerXAnchor.constraint(equalTo: window.centerXAnchor),
            view.widthAnchor.constraint(lessThanOrEqualTo: window.widthAnchor, constant: -32),
            rise
        ])
        window.layoutIfNeeded()
        showing = (view, host)
        view.alpha = 0
        view.transform = UIAccessibility.isReduceMotionEnabled ? .identity : CGAffineTransform(translationX: 0, y: 14)
        let arrive = UIViewPropertyAnimator(
            duration: fade, timingParameters: UICubicTimingParameters(controlPoint1: CGPoint(x: 0.22, y: 0.8), controlPoint2: CGPoint(x: 0.24, y: 1)))
        arrive.addAnimations {
            view.alpha = 1
            view.transform = .identity
        }
        arrive.startAnimation()
        // After what VoiceOver says of the row it has moved on to.
        UIAccessibility.post(notification: .announcement,
                             argument: NSAttributedString(string: words, attributes: [.accessibilitySpeechQueueAnnouncement: true]))

        // Long enough to find by ear or with a switch.
        let stay: Duration = UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning ? .seconds(20) : .seconds(5)
        let end = ContinuousClock.now + stay, scope = LiveScope.current
        leaving = Task {
            // It goes at once if someone else starts watching.
            while ContinuousClock.now < end, LiveScope.current == scope, !TVSavedAccountStore.shared.showsSelector {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
            }
            hide()
        }
    }

    /// Also for when a picture takes the whole screen.
    static func hide(animated: Bool = true) {
        leaving?.cancel()
        leaving = nil
        guard let (view, _) = showing else { return }
        showing = nil
        guard animated else { return view.removeFromSuperview() }
        // Nothing left to press while it fades.
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        UIView.animate(withDuration: fade, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            view.alpha = 0
        } completion: { _ in
            view.removeFromSuperview()
        }
    }

    /// Puts it back where it stands with no other note under it.
    static func settle(in window: UIWindow) {
        guard showing?.view.window === window else { return }
        rise?.constant = -LiveToast.lowInset
        window.layoutIfNeeded()
    }

    /// Its top edge on `window`, for a refresh's note to stand above. Not its
    /// frame, which moves as it arrives.
    static func top(in window: UIWindow) -> CGFloat? {
        guard let view = showing?.view, view.window === window else { return nil }
        return view.center.y - view.bounds.height / 2
    }
}

/// Drawn as the Undo after Remove from Continue Watching is.
private struct LiveTouchUndoPill: View {
    let words: String
    let onUndo: () -> Void

    var body: some View {
        HStack(spacing: 18) {
            HStack(spacing: 9) {
                Image(systemName: LiveTouchSidebarWords.hideSymbol)
                    .font(.system(size: 16, weight: .semibold))
                // A long name gives way in its middle, so it still says what
                // happened.
                Text(verbatim: words)
                    .vividFont(size: 15, weight: .semibold)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .foregroundStyle(Color.vividSecondaryText)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: words))
            Button(action: onUndo) {
                Text("Undo", comment: "Button on the brief note after a Live category or channel is hidden")
                    .vividFont(size: 15, weight: .semibold)
                    .lineLimit(1)
                    .foregroundStyle(Color.vividTextPrimary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
            .layoutPriority(1)
        }
        .padding(.horizontal, 18)
        .frame(minHeight: 44)
        .vividGlass(in: Capsule())
        .environment(\.colorScheme, .dark)
    }
}
#endif
