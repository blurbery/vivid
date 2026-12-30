#if os(iOS)
import SwiftUI
import UIKit

/// The brief Undo after a card's Remove from Continue Watching or Mark as
/// Watched. One at a time: a newer change takes the older one's place, and
/// with nothing pressed it goes by itself, leaving the change as it is.
@Observable @MainActor
final class CardUndo {
    static let shared = CardUndo(presents: true)

    enum Change {
        case removed, watched

        var text: String {
            switch self {
            case .removed: String(localized: "Removed", comment: "Brief note beside Undo, after a title is taken off Continue Watching")
            case .watched: String(localized: "Watched")
            }
        }

        var symbol: String {
            switch self {
            case .removed: "xmark.circle"
            case .watched: "checkmark.circle"
            }
        }
    }

    struct Offer {
        let id = UUID()
        let contentId: String
        let change: Change
        /// The server, user and profile the change was made in.
        let scope: String?
        let undo: @MainActor () async throws -> Void

        init(contentId: String, change: Change, scope: String?, undo: @escaping @MainActor () async throws -> Void) {
            self.contentId = contentId
            self.change = change
            self.scope = scope
            self.undo = undo
        }
    }

    private(set) var offer: Offer?
    /// The last change or Undo didn't reach the server.
    private(set) var hasFailed = false
    private(set) var isUndoing = false
    var isShowing: Bool { offer != nil || hasFailed }

    @ObservationIgnored private var leaving: Task<Void, Never>?
    @ObservationIgnored private let presents: Bool
    @ObservationIgnored private let stay: @MainActor () -> Duration
    @ObservationIgnored private let currentScope: @MainActor () -> String?

    init(
        presents: Bool = false,
        stay: @escaping @MainActor () -> Duration = {
            // Long enough to find by ear or with a switch.
            UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning ? .seconds(20) : .seconds(5)
        },
        currentScope: @escaping @MainActor () -> String? = { VividCacheScope.current }
    ) {
        self.presents = presents
        self.stay = stay
        self.currentScope = currentScope
    }

    func show(_ offer: Offer) {
        guard offer.scope == currentScope() else { return }
        self.offer = offer
        hasFailed = false
        isUndoing = false
        arrive(saying: offer.change.text, for: stay())
    }

    /// A change that didn't reach the server, with nothing to undo.
    func showFailure() {
        offer = nil
        hasFailed = true
        isUndoing = false
        arrive(saying: String(localized: "Couldn\u{2019}t Update Item"), for: stay())
    }

    /// The title is being changed again, so its earlier Undo no longer fits.
    func withdraw(contentId: String) {
        if offer?.contentId == contentId, !isUndoing { dismiss() }
    }

    func undo() async {
        guard let offer, !isUndoing else { return }
        // Never for whoever is watching now.
        guard offer.scope == currentScope() else { return dismiss() }
        isUndoing = true
        leaving?.cancel()
        do {
            try await offer.undo()
            if self.offer?.id == offer.id { dismiss() }
        } catch {
            guard self.offer?.id == offer.id else { return }
            guard offer.scope == currentScope() else { return dismiss() }
            // Undo stays, and for longer: with the mark already taken back,
            // it can be all that still knows the title's place.
            isUndoing = false
            hasFailed = true
            arrive(saying: String(localized: "Couldn\u{2019}t Update Item"), for: max(stay(), .seconds(30)))
        }
    }

    func dismiss() {
        leaving?.cancel()
        leaving = nil
        offer = nil
        hasFailed = false
        isUndoing = false
        if presents { CardUndoWindow.leave() }
    }

    private func arrive(saying text: String, for stay: Duration) {
        if presents {
            UIAccessibility.post(notification: .announcement, argument: text)
            CardUndoWindow.arrive()
        }
        leaving?.cancel()
        let scope = currentScope()
        let end = ContinuousClock.now + stay
        leaving = Task { [weak self] in
            // It goes early if someone else starts watching.
            while ContinuousClock.now < end {
                try? await Task.sleep(until: min(end, ContinuousClock.now + .milliseconds(250)), clock: .continuous)
                guard !Task.isCancelled, let self else { return }
                if self.currentScope() != scope { break }
            }
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
    }
}

extension CardUndo.Offer {
    /// Undo for a card just removed from Continue Watching. `nextUp` says
    /// which of the two removals took it off.
    @MainActor static func removal(
        of contentId: String, nextUp: Bool, auth: CapturedOrdinaryRequestAuth, scope: String?,
        send: @escaping @MainActor (_ contentId: String, _ nextUp: Bool, _ auth: CapturedOrdinaryRequestAuth) async throws -> Void = {
            try await VividAPI.shared.undoDismissal(contentId: $0, nextUp: $1, expectedAuth: $2)
        },
        undone: @escaping @MainActor () -> Void
    ) -> Self {
        Self(contentId: contentId, change: .removed, scope: scope) {
            let refreshHome = StartupContentPrefetcher.homeRefreshAfterPlaybackWrite()
            // A failed one can have put some versions' places back already.
            defer {
                if scope == VividCacheScope.current {
                    refreshHome()
                    refreshWidgets()
                }
            }
            try await send(contentId, nextUp, auth)
            if scope == VividCacheScope.current { undone() }
        }
    }

    /// The widgets and Resume Watching follow Home's rows, and Home is gone
    /// while another tab is open, so they're handed the server's rows here.
    /// With Home there it's the one request Home has just made.
    @MainActor static func refreshWidgets() {
        guard HomeScreenSurfaces.isEnabled else { return }
        let session = HomeWidgetPublisher.currentSession()
        Task {
            guard let response = try? await StartupContentPrefetcher.fetchHomeSections() else { return }
            HomeScreenSurfaces.homeSectionsDidChange(response.sections.filter { !$0.items.isEmpty }, readFor: session)
        }
    }
}

/// Puts the pill on the window, where Live's own note goes, so it shows over
/// whatever page the card is on and no page has to make room for it.
@MainActor
private enum CardUndoWindow {
    private static var host: UIHostingController<CardUndoPill>?
    private static let fade: TimeInterval = 0.26
    private static let travel: CGFloat = -14

    static func arrive() {
        if let host, host.view.window != nil, host.view.alpha > 0 {
            host.view.layer.removeAllAnimations()
            host.view.alpha = 1
            host.view.transform = .identity
            return
        }
        host?.view.removeFromSuperview()
        guard let window = keyWindow else { return }
        let host = UIHostingController(rootView: CardUndoPill(undo: .shared))
        host.safeAreaRegions = []
        host.sizingOptions = .intrinsicContentSize
        let view: UIView = host.view
        view.backgroundColor = .clear
        view.translatesAutoresizingMaskIntoConstraints = false
        window.addSubview(view)
        NSLayoutConstraint.activate([
            view.centerXAnchor.constraint(equalTo: window.centerXAnchor),
            view.widthAnchor.constraint(lessThanOrEqualTo: window.widthAnchor, constant: -32),
            view.topAnchor.constraint(equalTo: window.topAnchor, constant: max(62, window.safeAreaInsets.top + 8)),
        ])
        window.layoutIfNeeded()
        self.host = host

        view.alpha = 0
        view.transform = UIAccessibility.isReduceMotionEnabled ? .identity : CGAffineTransform(translationX: 0, y: travel)
        let animator = UIViewPropertyAnimator(
            duration: fade,
            timingParameters: UICubicTimingParameters(controlPoint1: CGPoint(x: 0.22, y: 0.8), controlPoint2: CGPoint(x: 0.24, y: 1)))
        animator.addAnimations {
            view.alpha = 1
            view.transform = .identity
        }
        animator.startAnimation()
    }

    static func leave() {
        guard let leaving = host else { return }
        host = nil
        // Nothing left to press while it fades.
        leaving.view.isUserInteractionEnabled = false
        leaving.view.accessibilityElementsHidden = true
        UIView.animate(withDuration: fade, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            leaving.view.alpha = 0
        } completion: { _ in
            leaving.view.removeFromSuperview()
        }
    }

    private static var keyWindow: UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let active = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return active?.windows.first(where: \.isKeyWindow) ?? active?.windows.first
    }
}

/// Drawn as Live's note is: the same glass, height and type.
private struct CardUndoPill: View {
    let undo: CardUndo
    /// What it last said, kept while it fades out.
    @State private var last: (text: String, symbol: String, offersUndo: Bool)?

    private var words: (text: String, symbol: String, offersUndo: Bool)? {
        if undo.hasFailed {
            return (String(localized: "Couldn\u{2019}t Update Item"), "exclamationmark.circle", undo.offer != nil)
        }
        return undo.offer.map { ($0.change.text, $0.change.symbol, true) }
    }

    var body: some View {
        let shown = words ?? last
        HStack(spacing: 18) {
            if let shown {
                HStack(spacing: 9) {
                    Image(systemName: shown.symbol)
                        .font(.system(size: 17, weight: .semibold))
                    Text(verbatim: shown.text)
                        .vividFont(size: 15, weight: .semibold)
                        .lineLimit(1)
                }
                .foregroundStyle(shown.offersUndo ? Color.vividSecondaryText : Color.vividTextPrimary)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: shown.text))
                if shown.offersUndo {
                    Button {
                        Task { await undo.undo() }
                    } label: {
                        Text("Undo")
                            .vividFont(size: 15, weight: .semibold)
                            .lineLimit(1)
                            .foregroundStyle(Color.vividTextPrimary)
                            .opacity(undo.isUndoing ? 0.5 : 1)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(undo.isUndoing)
                }
            }
        }
        .padding(.horizontal, 18)
        .frame(minHeight: 44)
        .vividGlass(in: Capsule())
        .environment(\.colorScheme, .dark)
        .onChange(of: words?.text, initial: true) {
            if let words { last = words }
        }
    }
}
#endif
