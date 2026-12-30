#if os(tvOS)
import Observation
import SwiftUI
import UIKit

/// Back from a Who's watching page that holding the avatar opened. The page
/// replaces the shell, so this is kept outside both.
@MainActor
@Observable
final class WhosWatchingReturn {
    static let shared = WhosWatchingReturn()

    private var openedOver: TVProfileInUse?
    private var isChecking = false

    private init() {
        // Coming back to the app asks who's watching, however it was left.
        // Kept here and not on the page, which goes while a sign-in runs.
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { WhosWatchingReturn.shared.forget() }
        }
    }

    func opened(over store: TVSavedAccountStore) {
        openedOver = Self.inUse(store)
    }

    /// Whether the page is up because the avatar was held.
    var isOpen: Bool { openedOver != nil }

    func forget() {
        if openedOver != nil { openedOver = nil }
    }

    func isAllowed(_ store: TVSavedAccountStore) -> Bool {
        guard openedOver != nil, !store.busy, let account = store.activeAccount else { return false }
        // Silo's own profile PIN counts as well as Vivid's. Who's watching
        // reads the live profile again, which can know of one before the
        // saved profile does.
        let live = CurrentProfileStore.shared.profile
        let hasServerPIN = account.profile?.hasPin == true || live?.hasPin == true
        let isLocked = hasServerPIN ? true : store.knownPIN(account.id)
        return tvWhosWatchingBackReturns(
            openedOver: openedOver,
            current: Self.inUse(store),
            isLocked: isLocked,
            sessionIsLive: !store.needsLogin(account) && !store.needsRestore(account)
        )
    }

    /// Asked as Back is pressed, and used once. Silo is asked again, because
    /// a PIN set on another device may not have reached this one. A second
    /// press stops waiting for its answer and stays on the page.
    func confirm(_ store: TVSavedAccountStore) async -> Bool {
        guard !isChecking, isAllowed(store) else {
            forget()
            return false
        }
        if MediaServerProvider.active == .silo {
            isChecking = true
            defer { isChecking = false }
            let opening = openedOver
            let profiles = try? await AuthService.shared.getProfiles()
            // Another page opened meanwhile, so Back still counts afterwards.
            guard !Task.isCancelled, openedOver == opening else { return false }
            guard tvSiloProfileIsUnlocked(AuthService.shared.profileId, in: profiles) else {
                forget()
                return false
            }
        }
        // Read again: a PIN may have arrived from iCloud, or another profile
        // been chosen, meanwhile.
        defer { forget() }
        return isAllowed(store)
    }

    private static func inUse(_ store: TVSavedAccountStore) -> TVProfileInUse {
        TVProfileInUse(accountID: store.activeID, authority: MainTabLibraryAuthority(
            serverId: ServerRegistry.shared.activeServerId,
            profileId: AuthService.shared.profileId
        ))
    }
}

/// Goes on Who's watching's own page, inside its navigation stack, so a page
/// pushed over it keeps its own Back.
struct WhosWatchingBack: ViewModifier {
    @State private var store = TVSavedAccountStore.shared
    @State private var opening = WhosWatchingReturn.shared
    @State private var goingBack: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            // Without an action the press goes to tvOS, as at launch.
            .onExitCommand(perform: opening.isAllowed(store) ? { goBack() } : nil)
            // A page opened over this one while Silo is asked stays open.
            .onDisappear { goingBack?.cancel() }
    }

    private func goBack() {
        goingBack = Task {
            guard await opening.confirm(store), !Task.isCancelled else { return }
            store.showsSelector = false
            // A link that waited behind the page can open now, as after a choice.
            NotificationCenter.default.post(name: .vividSavedProfileChosen, object: nil)
        }
    }
}
#endif
