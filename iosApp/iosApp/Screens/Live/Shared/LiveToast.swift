import SwiftUI
import UIKit

/// The short message after Add to Live or Remove from Live is used away from
/// the Live tab. It's drawn on the window, above whatever page, sheet or
/// cover is showing, and never takes a touch or the focus. VoiceOver reads
/// it out instead of landing on it.
@MainActor
enum LiveToast {
    private static var showing: UIView?
    private static var leaving: Task<Void, Never>?

    #if os(tvOS)
    private static let stay: TimeInterval = 2.6
    private static let fade: TimeInterval = 0.3
    private static let travel: CGFloat = 20
    #else
    private static let stay: TimeInterval = 2.4
    private static let fade: TimeInterval = 0.26
    private static let travel: CGFloat = -14
    #endif

    /// Whether the one showing stands at the bottom of an iPhone or iPad.
    private static var isLow = false

    /// `staying` keeps the note until the next one takes its place, for work
    /// that's under way. `low` stands it at the bottom centre on iPhone and
    /// iPad, above the tab bar; Apple TV's is always there. Both are off for
    /// every note there was before these.
    static func show(_ text: String, staying: Bool = false, low: Bool = false) {
        UIAccessibility.post(notification: .announcement, argument: text)
        guard let window = keyWindow else { return }
        leaving?.cancel()
        showing?.removeFromSuperview()
        isLow = low

        let host = UIHostingController(rootView: LiveToastPill(text: text))
        host.safeAreaRegions = []
        let view: UIView = host.view
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        let room = CGSize(width: window.bounds.width - 32, height: window.bounds.height)
        let size = host.sizeThatFits(in: room)
        #if os(tvOS)
        let top = window.bounds.height - 70 - size.height
        let rises = false
        #else
        // Down to where it stands by itself, as what it stood on may be this
        // note's last one.
        if low { LiveTouchUndoNote.settle(in: window) }
        let top = low ? window.bounds.height - lowRoom(in: window, above: LiveTouchUndoNote.top(in: window)) - size.height : top(in: window, below: CardUndo.bottom(in: window))
        let rises = low
        #endif
        view.frame = CGRect(x: ((window.bounds.width - size.width) / 2).rounded(), y: top, width: size.width, height: size.height)
        view.autoresizingMask = rises ? [.flexibleLeftMargin, .flexibleRightMargin, .flexibleTopMargin] : [.flexibleLeftMargin, .flexibleRightMargin]
        window.addSubview(view)
        showing = view

        let still = UIAccessibility.isReduceMotionEnabled
        view.alpha = 0
        view.transform = still ? .identity : CGAffineTransform(translationX: 0, y: rises ? abs(travel) : travel)
        let arrive = UIViewPropertyAnimator(
            duration: fade,
            timingParameters: UICubicTimingParameters(controlPoint1: CGPoint(x: 0.22, y: 0.8), controlPoint2: CGPoint(x: 0.24, y: 1)))
        arrive.addAnimations {
            view.alpha = 1
            view.transform = .identity
        }
        arrive.startAnimation()

        leaving = staying ? nil : Task {
            try? await Task.sleep(for: .seconds(stay))
            guard !Task.isCancelled else { return }
            UIView.animate(withDuration: fade, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
                view.alpha = 0
            } completion: { _ in
                view.removeFromSuperview()
                if showing === view { showing = nil }
            }
        }
    }

    /// Takes away a note that was staying, when what it spoke of has nothing
    /// more to say.
    static func hide() {
        leaving?.cancel()
        guard let view = showing else { return }
        showing = nil
        UIView.animate(withDuration: fade, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            view.alpha = 0
        } completion: { _ in
            view.removeFromSuperview()
        }
    }

    #if os(iOS)
    /// The place for a note, under the other one when that's already there:
    /// this message and a card's Undo share it.
    static func top(in window: UIWindow, below other: CGFloat?) -> CGFloat {
        other.map { $0 + 8 } ?? max(62, window.safeAreaInsets.top + 8)
    }

    /// From the window's bottom edge to a low note, which clears the tab bar.
    static let lowInset: CGFloat = 84

    /// The room under a low note, above the other one when that's already
    /// there: this message and the Undo after something in Live is hidden
    /// share the place.
    static func lowRoom(in window: UIWindow, above other: CGFloat?) -> CGFloat {
        other.map { window.bounds.height - $0 + 8 } ?? lowInset
    }

    /// Puts a low note back where it stands with no other under it.
    static func settle(in window: UIWindow) {
        guard let showing, showing.window === window, isLow else { return }
        showing.center.y = window.bounds.height - lowInset - showing.bounds.height / 2
    }

    /// The top edge of a low note.
    static func lowTop(in window: UIWindow) -> CGFloat? {
        guard let showing, showing.window === window, isLow else { return nil }
        return showing.center.y - showing.bounds.height / 2
    }

    static func bottom(in window: UIWindow) -> CGFloat? {
        // A low note is nowhere near what stacks under this one.
        guard let showing, showing.window === window, !isLow else { return nil }
        return showing.center.y + showing.bounds.height / 2
    }
    #endif

    static var keyWindow: UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let active = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return active?.windows.first(where: \.isKeyWindow) ?? active?.windows.first
    }
}

private struct LiveToastPill: View {
    let text: String

    var body: some View {
        #if os(tvOS)
        label(symbol: 30, words: 28, gap: 16)
            .padding(.horizontal, 34)
            .frame(height: 72)
            .background(Color(.sRGB, red: 24 / 255, green: 24 / 255, blue: 26 / 255, opacity: 0.96), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
        #else
        label(symbol: 17, words: 15, gap: 9)
            .padding(.horizontal, 18)
            .frame(minHeight: 44)
            .vividGlass(in: Capsule())
        #endif
    }

    private func label(symbol: CGFloat, words: CGFloat, gap: CGFloat) -> some View {
        HStack(spacing: gap) {
            Image(systemName: AppTab.live.icon)
                .font(.system(size: symbol, weight: .semibold))
            Text(verbatim: text)
                .vividFont(size: words, weight: .semibold)
                .lineLimit(1)
        }
        .foregroundStyle(Color.vividTextPrimary)
    }
}
