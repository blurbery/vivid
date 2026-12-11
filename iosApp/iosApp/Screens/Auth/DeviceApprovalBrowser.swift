#if os(iOS)
import AuthenticationServices
import UIKit

/// The system browser sheet a Silo device sign-in is approved in on iPhone
/// and iPad. It shares Safari's cookies and passkeys, so someone already
/// signed in to their Silo server there only has to approve. The page never
/// redirects back to Vivid: the sign-in's own polling sees the approval, and
/// the sheet is closed then. Closing it by hand leaves the sign-in waiting.
@MainActor
final class DeviceApprovalBrowser: NSObject, ASWebAuthenticationPresentationContextProviding {
    /// Silo never redirects here, so the session only ends when it is closed.
    private static let unusedCallbackScheme = "vivid-device-sign-in"

    private var session: ASWebAuthenticationSession?
    /// Tells the sheet that is up from one closed earlier.
    private var sessionID: UUID?

    /// Opens the approval page of a code that has just arrived, and closes
    /// the sheet once that code is no longer waiting.
    func follow(_ approval: SiloDeviceSignIn.Approval?) {
        if let approval {
            open(approval.page)
        } else {
            close()
        }
    }

    /// Opens `page`, replacing a sheet that is already up. Falls back to the
    /// default browser when the sheet can't start.
    func open(_ page: URL) {
        close()
        // The sheet only takes web addresses, and raises an exception for
        // anything else.
        guard ["http", "https"].contains(page.scheme?.lowercased() ?? "") else { return }
        let id = UUID()
        let session = ASWebAuthenticationSession(url: page, callbackURLScheme: Self.unusedCallbackScheme) { @Sendable [weak self] _, _ in
            // Runs when the sheet is closed by hand or by `close()`.
            Task { @MainActor in
                guard let self, self.sessionID == id else { return }
                self.session = nil
            }
        }
        session.presentationContextProvider = self
        session.prefersEphemeralWebBrowserSession = false
        self.session = session
        sessionID = id
        if !session.start() {
            self.session = nil
            UIApplication.shared.open(page)
        }
    }

    func close() {
        session?.cancel()
        session = nil
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            let windows = scenes.flatMap(\.windows)
            return windows.first(where: \.isKeyWindow) ?? windows.first ?? ASPresentationAnchor()
        }
    }
}
#endif
