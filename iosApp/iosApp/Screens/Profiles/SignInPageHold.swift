import SwiftUI

/// Tells the saved profiles that a page in Settings has a sign-in on it, so
/// Always Ask Who's Watching doesn't close it after a short time away.
struct SignInPageHold: ViewModifier {
    let isSigningIn: Bool
    @State private var id = UUID()
    @State private var isShown = false

    func body(content: Content) -> some View {
        content
            .onAppear { isShown = true }
            .onDisappear { isShown = false; tell(false) }
            .onChange(of: isShown && isSigningIn, initial: true) { _, isOpen in tell(isOpen) }
    }

    private func tell(_ isOpen: Bool) {
        TVSavedAccountStore.shared.setSignInPage(id, isOpen: isOpen)
    }
}
