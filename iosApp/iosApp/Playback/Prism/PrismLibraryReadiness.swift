import Foundation

/// Whether the viewer's library can be used to join a Prism session.
enum PrismLibraryReadiness: Equatable, Sendable {
    case ready
    /// Vivid is still reading the saved login or switching profiles.
    case starting
    /// Who's Watching, with or without a PIN, is in front of the library.
    case locked
    /// No server account is signed in.
    case signedOut

    /// Works it out from the app's state, in order: still starting, then
    /// the profile picker, then sign-in.
    static func evaluate(
        authState: AppRouter.AuthState?,
        accountsBusy: Bool,
        showsSelector: Bool,
        requiresSelectionAfterBackground: Bool,
        isLoggedIn: Bool,
        hasProfile: Bool
    ) -> PrismLibraryReadiness {
        if authState == .loading || accountsBusy { return .starting }
        if showsSelector || requiresSelectionAfterBackground { return .locked }
        switch authState {
        case .needsServerSetup?, .needsLogin?:
            return .signedOut
        case .needsProfile?:
            return .locked
        case .loading?, .authenticated?, nil:
            break
        }
        guard isLoggedIn else { return .signedOut }
        guard hasProfile else { return .locked }
        return .ready
    }
}

/// A join waiting for the library, and what the banner asks for.
enum PrismPendingJoin: Equatable, Sendable {
    case chooseProfile
    case signIn

    /// The banner for a readiness, or nil when there's nothing to ask (the
    /// library is ready, or Vivid is still starting).
    init?(readiness: PrismLibraryReadiness) {
        switch readiness {
        case .locked: self = .chooseProfile
        case .signedOut: self = .signIn
        case .ready, .starting: return nil
        }
    }

    var message: LocalizedStringResource {
        switch self {
        case .chooseProfile:
            LocalizedStringResource("Choose a profile to join Prism", comment: "Prism: banner over Who's Watching while a SharePlay join waits")
        case .signIn:
            LocalizedStringResource("Sign in to join Prism", comment: "Prism: banner over sign-in while a SharePlay join waits")
        }
    }
}
