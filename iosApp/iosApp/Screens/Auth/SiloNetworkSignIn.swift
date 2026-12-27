import SwiftUI

/// Silo's one-tap sign-in for someone on the server's private network, such
/// as Tailscale. The network already knows who owns this device, so there is
/// no password, code or browser. Silo lists it only to a request that came
/// through that network, so on any other address, and on a server without
/// it, there is nothing to offer.
struct SiloNetworkSignIn: Equatable, Sendable {
    /// The provider's name, such as "Tailscale".
    let provider: String
    /// Who the network says owns this device. It's only a label: Silo asks
    /// the network again at sign-in.
    let owner: String?
    let path: String

    /// Nil unless the entry is a network provider with a path that has the
    /// expected shape. Nothing else the server names is ever posted to.
    init?(_ entry: SiloAuthProvider) {
        guard entry.mode == "network", let provider = Self.text(entry.displayName),
              let pieces = entry.networkSignInPath?.split(separator: "/", omittingEmptySubsequences: false),
              pieces.count == 7, pieces[..<5] == ["", "api", "v2", "auth", "network"], pieces[6] == "sign-in",
              !pieces[5].isEmpty, pieces[5].allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        self.provider = provider
        owner = Self.text(entry.networkIdentity?.displayName) ?? Self.text(entry.networkIdentity?.username)
        // `SiloAPICompatibility` maps it back for the v2 server.
        path = "/api/v1/auth/network/\(pieces[5])/sign-in"
    }

    private static func text(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    /// Asks the server at `serverURL` for a session. Sent once: Silo opens a
    /// session for each request it accepts.
    func signIn(serverURL: String) async throws -> LoginResponse {
        try await HTTPClient.shared.postUnauthenticated(serverURL: serverURL, path: path, body: EmptyBody())
    }

    /// Silo takes an empty JSON object here, and refuses a request without one.
    private struct EmptyBody: Encodable {}

    /// What to show when Silo refuses. Anything else reads as it does for
    /// the other sign-ins.
    func message(for error: Error) -> String {
        switch (error as? HTTPError)?.serverErrorCode {
        case "network_identity_required":
            String(localized: "Connect this device to \(provider), then try again.")
        case "not_permitted":
            String(localized: "\(provider) doesn’t allow this device to sign in to this server.")
        case "account_required":
            String(localized: "You don’t have an account on this server yet. Ask the server’s owner to add you.")
        case "email_in_use":
            String(localized: "An account with your email already exists. Sign in with your password, then connect \(provider) in Silo.")
        default:
            error.localizedDescription
        }
    }
}

/// The label of the network sign-in button: who it signs in, over the
/// network that says so.
struct SiloNetworkSignInLabel: View {
    let signIn: SiloNetworkSignIn
    let isBusy: Bool

    #if os(tvOS)
    private static let captionSize: CGFloat = 18
    #else
    private static let captionSize: CGFloat = 12
    #endif

    var body: some View {
        if isBusy {
            Text("Signing in…")
        } else if let owner = signIn.owner {
            VStack(spacing: 2) {
                Text("Continue as \(owner)")
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("via \(signIn.provider)")
                    .vividFont(size: Self.captionSize, weight: .medium)
                    .opacity(0.75)
            }
            .padding(.vertical, 6)
        } else {
            Text("Continue with \(signIn.provider)")
        }
    }
}
