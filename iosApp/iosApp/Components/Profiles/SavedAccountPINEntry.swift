#if os(tvOS) || os(iOS)
import SwiftUI

/// Asks for a saved profile's Vivid PIN on the shared PIN pad, then switches
/// to it. On iPhone and iPad a profile that turned on Face ID or Touch ID
/// tries that first, and the pad stays for typing the PIN.
struct SavedAccountPINEntry: View {
    let account: TVSavedAccount
    let onClose: () -> Void

    @State private var store = TVSavedAccountStore.shared
    @Environment(AppRouter.self) private var router

    var body: some View {
        PINEntryView(account: account, biometric: biometric, onCancel: onClose) { pin in
            guard store.unlock(account.id, pin: pin) else { return .rejected(refusal()) }
            open()
            return .accepted
        }
        #if os(iOS)
        .pinEntrySheet()
        #else
        // The pad's dimmed card sits over the selected theme's canvas.
        .background { TVAppBackdrop() }
        #endif
    }

    /// Why the store refused the PIN. Taken from the store so the page
    /// under the pad doesn't show it a second time.
    private func refusal() -> String {
        let reason = store.error ?? String(localized: "Incorrect PIN. Try again.")
        store.error = nil
        return reason
    }

    private func open() {
        let router = router
        onClose()
        // Another profile's video doesn't carry on in Picture in Picture.
        if store.activeAccount?.id != account.id { PlayerIdentityBoundary.endEngagedVideoPictureInPicture() }
        Task { await store.select(account, router: router) }
    }

    #if os(iOS)
    private var biometric: PINEntryBiometric? {
        guard let kind = store.biometricUnlockKind(for: account.id) else { return nil }
        return PINEntryBiometric(kind: kind) {
            let reason = String(localized: "Unlock \(account.displayName)")
            switch await store.unlockWithBiometrics(account.id, reason: reason) {
            case .unlocked:
                open()
                return .accepted
            case .cancelled:
                return .dismissed
            case .blocked:
                return .rejected(refusal())
            case .turnedOff:
                return .rejected(String(localized: "\(kind.name) was turned off for this profile. Enter the PIN."))
            }
        }
    }
    #else
    private var biometric: PINEntryBiometric? { nil }
    #endif
}
#endif
