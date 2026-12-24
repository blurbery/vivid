import Foundation

/// A failed request reduced to a status code and a message people can read.
struct ErrorState: Equatable {
    let statusCode: Int?
    let message: String
    /// The request got no reply. False for a 401 that couldn't be confirmed,
    /// though its message says the server can't be reached.
    let gotNoReply: Bool
    /// Emby's parental controls don't let the account in right now. It has no
    /// status, as the sign-in is still good and trying again later can work.
    let isAccountRestricted: Bool

    /// The sign-in is no longer accepted, so signing in again is the way on.
    var isAuthFailure: Bool { statusCode == 401 }
    /// The server knows who is asking and refuses: signing in again as the
    /// same person wouldn't change the answer.
    var isForbidden: Bool { statusCode == 403 }
    var isNotFound: Bool { statusCode == 404 }
    /// The server answered that this isn't there or isn't allowed, so titles
    /// it sent earlier shouldn't stay on screen.
    var isRefusal: Bool { isForbidden || isNotFound || isAccountRestricted }
    /// Worth retrying: no status at all, a server fault, a timeout or rate limiting.
    var isTransient: Bool {
        guard let statusCode else { return true }
        return statusCode >= 500 || statusCode == 408 || statusCode == 429
    }

    /// `isDeviceOnline` chooses between "you're offline" and "the server
    /// isn't answering" for a request that got no reply.
    init(_ error: Error, isDeviceOnline: Bool = ConnectionMonitor.isDeviceOnlineSnapshot) {
        var unanswered = error as? URLError
        if case HTTPError.network(let underlying) = error { unanswered = underlying as? URLError ?? URLError(.unknown) }
        gotNoReply = unanswered.map { $0.code != .cancelled && !$0.isUnconfirmedRefusal } ?? false
        if case EmbyError.accountRestricted = error { isAccountRestricted = true } else { isAccountRestricted = false }
        if let httpError = error as? HTTPError {
            statusCode = httpError.statusCode
            message = Self.message(for: httpError, isDeviceOnline: isDeviceOnline)
        } else if let apiError = error as? APIError, case .httpError(let code) = apiError {
            statusCode = code
            message = Self.statusMessage(code)
        } else if let urlError = error as? URLError {
            // Emby and Jellyfin's transports throw the system's error as it
            // is, where Silo's wraps it in `HTTPError.network`. Both read
            // the same here, never as the system's own text.
            statusCode = nil
            message = NetworkFailure(urlError, isDeviceOnline: isDeviceOnline).message
        } else {
            statusCode = nil
            if let localized = error as? LocalizedError, let description = localized.errorDescription {
                message = description
            } else {
                message = error.localizedDescription
            }
        }
    }

    /// Why a request got no reply, as far as the device can tell.
    enum NetworkFailure: Equatable {
        /// The device has no network, by the system's error or the path monitor.
        case deviceOffline
        /// TLS couldn't be set up, or the server's certificate was refused.
        case insecureConnection
        case timedOut
        /// Refused, unresolved, dropped or anything else: the device is
        /// online and the server didn't answer.
        case serverUnreachable

        private static let offlineCodes: Set<URLError.Code> = [
            .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff,
        ]
        private static let insecureCodes: Set<URLError.Code> = [
            .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
            .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
            .clientCertificateRejected, .clientCertificateRequired,
        ]

        init(_ error: Error, isDeviceOnline: Bool) {
            let code = (error as? URLError)?.code
            if let code, Self.offlineCodes.contains(code) {
                self = .deviceOffline
            } else if !isDeviceOnline {
                self = .deviceOffline
            } else if let code, Self.insecureCodes.contains(code) {
                self = .insecureConnection
            } else if code == .timedOut {
                self = .timedOut
            } else {
                self = .serverUnreachable
            }
        }

        var message: String {
            switch self {
            case .deviceOffline:
                String(localized: "You're offline. Connect to a network and try again.")
            case .insecureConnection:
                String(localized: "Couldn't make a secure connection to the server. Check its address and certificate.")
            case .timedOut:
                String(localized: "The server took too long to respond. Try again in a moment.")
            case .serverUnreachable:
                String(localized: "Can't reach the server. It may be offline, or not reachable from this network.")
            }
        }
    }

    private static func message(for error: HTTPError, isDeviceOnline: Bool) -> String {
        switch error {
        case .serverUrlNotConfigured:
            String(localized: "No server is configured.")
        case .requestIdentityChanged:
            String(localized: "The active server or profile changed. Try again.")
        case .invalidURL:
            String(localized: "The request URL was invalid.")
        case .invalidResponse:
            String(localized: "The server returned an unexpected response.")
        case .network(let underlying):
            NetworkFailure(underlying, isDeviceOnline: isDeviceOnline).message
        case .encodingFailed, .decodingFailed:
            String(localized: "The server response was in an unexpected format.")
        case .http(let statusCode, _):
            statusMessage(statusCode)
        }
    }

    private static func statusMessage(_ code: Int) -> String {
        switch code {
        case 401:
            String(localized: "Your session has expired. Sign in again to continue.")
        case 403:
            String(localized: "You don't have permission to view this.")
        case 404:
            String(localized: "We couldn't find what you were looking for. It may have been removed or moved.")
        case 408, 504:
            String(localized: "The server took too long to respond. Try again in a moment.")
        case 429:
            String(localized: "Too many requests. Please wait a moment and try again.")
        case 500...599:
            String(localized: "The server ran into a problem. Try again in a moment.")
        default:
            String(localized: "Something went wrong while talking to the server.")
        }
    }
}
