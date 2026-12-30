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
        /// The film, or an episode's series, as its card names it.
        let title: String
        let change: Change
        /// The server, user and profile the change was made in.
        let scope: String?
        let undo: @MainActor () async throws -> Void

        init(contentId: String, title: String, change: Change, scope: String?, undo: @escaping @MainActor () async throws -> Void) {
            self.contentId = contentId
            self.title = title
            self.change = change
            self.scope = scope
            self.undo = undo
        }
    }

    /// One change made from a card. Only the newest may offer Undo, however
    /// late an older one's answer arrives.
    struct Press: Equatable {
        fileprivate let id: Int
    }

    private(set) var offer: Offer?
    /// The last Undo didn't reach the server. It stays, to be tried again.
    private(set) var hasFailed = false
    private(set) var isUndoing = false
    var isShowing: Bool { offer != nil }

    /// Undos that failed and then gave way to something newer, the last one
    /// at the end. Each can be all that still knows its title's place, so
    /// they're shown again after.
    @ObservationIgnored private var owed: [Offer] = []
    /// Failed Undos a newer change to their title set aside, until the server
    /// has taken that change. If it doesn't, they're still needed.
    @ObservationIgnored private var held: [(press: Int, offer: Offer)] = []
    @ObservationIgnored private var presses = 0
    @ObservationIgnored private var leaving: Task<Void, Never>?
    @ObservationIgnored private let isCurrent: @MainActor @Sendable (_ serverId: String, _ profileId: String) -> Bool
    @ObservationIgnored private var observer: (any NSObjectProtocol)?
    @ObservationIgnored private let presents: Bool
    @ObservationIgnored private let stay: @MainActor () -> Duration
    @ObservationIgnored private let currentScope: @MainActor () -> String?
    /// Who's watching is up, so it's nobody's until someone chooses.
    @ObservationIgnored var isChoosing: @MainActor () -> Bool

    init(
        presents: Bool = false,
        center: NotificationCenter = .default,
        stay: @escaping @MainActor () -> Duration = {
            // Long enough to find by ear or with a switch.
            UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning ? .seconds(20) : .seconds(5)
        },
        currentScope: @escaping @MainActor () -> String? = { VividCacheScope.current },
        isChoosing: @escaping @MainActor () -> Bool = { TVSavedAccountStore.shared.showsSelector },
        isCurrent: @escaping @MainActor @Sendable (_ serverId: String, _ profileId: String) -> Bool = {
            ServerRegistry.activeServerIDSnapshot == $0 && AuthService.shared.profileId == $1
        }
    ) {
        self.presents = presents
        self.isCurrent = isCurrent
        self.stay = stay
        self.currentScope = currentScope
        self.isChoosing = isChoosing
        // Marked again on its own page, or finished in the player.
        observer = center.addObserver(forName: .watchedMarkDidChange, object: nil, queue: .main) { [weak self] notification in
            guard let change = notification.object as? WatchedMarkChange, let server = change.serverId,
                  let profile = change.profileId else { return }
            MainActor.assumeIsolated {
                // A late one can be for whoever was watching before.
                guard let self, self.isCurrent(server, profile) else { return }
                self.titleChanged(change.contentId)
            }
        }
    }

    /// Call as a card's change is chosen, before it's sent.
    func press(_ contentId: String) -> Press {
        presses += 1
        held += owed.filter { $0.contentId == contentId }.map { (presses, $0) }
        owed.removeAll { $0.contentId == contentId }
        if hasFailed, !isUndoing, let offer, offer.contentId == contentId { held.append((presses, offer)) }
        // A failed one stays until there's another to show.
        if !hasFailed || isUndoing || offer?.contentId == contentId { dismiss() }
        return Press(id: presses)
    }

    /// The server didn't take the change after all.
    func failed(_ press: Press) {
        let kept = held.filter { $0.press == press.id }.map(\.offer)
        held.removeAll { $0.press == press.id }
        guard !kept.isEmpty else { return }
        owed += kept
        if offer == nil { dismiss() }
    }

    func show(_ offer: Offer, for press: Press) {
        // A removal says nothing about a mark whose place is still to go back.
        owed += held.filter { $0.press == press.id && $0.offer.change != offer.change }.map(\.offer)
        held.removeAll { $0.press == press.id }
        guard press.id == presses, offer.scope == currentScope(), !isChoosing() else { return }
        if hasFailed, let failed = self.offer, failed.contentId != offer.contentId { owed.append(failed) }
        present(offer, failed: false, for: stay())
    }

    /// The last of an Undo's work failed after the pill had gone, so it's
    /// back to be tried again, or waits for the one showing.
    func failedLate(_ offer: Offer) {
        guard offer.scope == currentScope(), !isChoosing() else { return }
        if self.offer == nil {
            present(offer, failed: true, for: max(stay(), .seconds(30)))
        } else if self.offer?.contentId != offer.contentId || self.offer?.change != offer.change {
            owed.append(offer)
        }
    }

    private func titleChanged(_ contentId: String) {
        owed.removeAll { $0.contentId == contentId }
        held.removeAll { $0.offer.contentId == contentId }
        if offer?.contentId == contentId, !isUndoing { dismiss() }
    }

    func undo() async {
        guard let offer, !isUndoing else { return }
        // Never for whoever is watching now.
        guard offer.scope == currentScope(), !isChoosing() else { return dismiss() }
        isUndoing = true
        do {
            try await offer.undo()
            if self.offer?.id == offer.id { dismiss() }
        } catch {
            let isStillShown = self.offer?.id == offer.id
            guard offer.scope == currentScope(), !isChoosing() else {
                if isStillShown { dismiss() }
                return
            }
            // Longer than the first time: with the mark already taken back,
            // it can be all that still knows the title's place.
            if isStillShown || self.offer == nil {
                present(offer, failed: true, for: max(stay(), .seconds(30)))
            } else {
                owed.append(offer)
            }
        }
    }

    func dismiss() {
        leave()
        let scope = currentScope()
        owed.removeAll { $0.scope != scope }
        if isChoosing() { owed = [] }
        if let last = owed.popLast() { present(last, failed: true, for: max(stay(), .seconds(30))) }
    }

    private func leave() {
        leaving?.cancel()
        leaving = nil
        offer = nil
        hasFailed = false
        isUndoing = false
        if presents { CardUndoWindow.leave() }
    }

    private func present(_ offer: Offer, failed: Bool, for stay: Duration) {
        self.offer = offer
        hasFailed = failed
        isUndoing = false
        if presents {
            UIAccessibility.post(notification: .announcement, argument: CardUndoPill.words(for: offer, failed: failed))
            CardUndoWindow.arrive()
        }
        leaving?.cancel()
        let end = ContinuousClock.now + stay
        leaving = Task { [weak self] in
            // It waits for an Undo being sent, and goes at once if someone
            // else starts watching.
            while ContinuousClock.now < end || self?.isUndoing == true {
                let pause = ContinuousClock.now + .milliseconds(250)
                try? await Task.sleep(until: ContinuousClock.now < end ? min(end, pause) : pause, clock: .continuous)
                guard !Task.isCancelled, let self else { return }
                if self.currentScope() != offer.scope || self.isChoosing() { break }
            }
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
    }

    /// Where the pill is on `window`, for Live's note to keep clear of.
    static func bottom(in window: UIWindow) -> CGFloat? { CardUndoWindow.bottom(in: window) }
}

extension CardUndo.Offer {
    /// Undo for a card just removed from Continue Watching. `nextUp` says
    /// which of the two removals took it off.
    @MainActor static func removal(
        of item: SectionItem, auth: CapturedOrdinaryRequestAuth, scope: String?,
        send: @escaping @MainActor (_ contentId: String, _ nextUp: Bool, _ auth: CapturedOrdinaryRequestAuth) async throws -> Void = {
            try await VividAPI.shared.undoDismissal(contentId: $0, nextUp: $1, expectedAuth: $2)
        }
    ) -> Self {
        let contentId = item.contentId
        let nextUp = item.dismissalStamp == nil
        return Self(contentId: contentId, title: item.markedCard.title, change: .removed, scope: scope) {
            let refreshHome = StartupContentPrefetcher.homeRefreshAfterPlaybackWrite()
            try await CardWatchedMark.ordered(contentId: contentId) { try await send(contentId, nextUp, auth) }
            guard scope == VividCacheScope.current else { return }
            refreshHome()
            refreshWidgets()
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

    static func bottom(in window: UIWindow) -> CGFloat? {
        guard let view = host?.view, view.window === window else { return nil }
        // Not its frame, which moves with the animation.
        return view.center.y + view.bounds.height / 2
    }

    static func arrive() {
        if let host, host.view.window != nil { return }
        host?.view.removeFromSuperview()
        guard let window = LiveToast.keyWindow else { return }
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
            view.topAnchor.constraint(equalTo: window.topAnchor, constant: LiveToast.top(in: window, below: LiveToast.bottom(in: window))),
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
}

/// Drawn as Live's note is: the same glass, height and type.
private struct CardUndoPill: View {
    private struct Words: Equatable {
        let text: String
        let symbol: String
    }

    let undo: CardUndo
    /// What it last said, kept while it fades out.
    @State private var last: Words?

    static func words(for offer: CardUndo.Offer, failed: Bool) -> String {
        let note = failed ? String(localized: "Couldn\u{2019}t Update Item") : offer.change.text
        return offer.title.isEmpty ? note : note + " \u{00B7} " + offer.title
    }

    private var words: Words? {
        undo.offer.map {
            Words(text: Self.words(for: $0, failed: undo.hasFailed),
                  symbol: undo.hasFailed ? "exclamationmark.circle" : $0.change.symbol)
        }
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
                .foregroundStyle(Color.vividSecondaryText)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: shown.text))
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
                .layoutPriority(1)
            }
        }
        .padding(.horizontal, 18)
        .frame(minHeight: 44)
        .vividGlass(in: Capsule())
        .environment(\.colorScheme, .dark)
        .onChange(of: words, initial: true) {
            if let words { last = words }
        }
    }
}
#endif
