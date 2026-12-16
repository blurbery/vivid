import Foundation

/// The rule for giving an API request that got no reply one quiet second
/// attempt, shared by the Silo, Emby and Jellyfin transports.
///
/// A socket the system closed while the app was suspended fails the first
/// request sent down it, and a network that is still coming back can drop a
/// connection or a name lookup. Without a second attempt each of those shows
/// a full error panel for a server that is fine. Only a GET is sent again: it
/// changes nothing on the server, so sending it twice is safe.
enum TransientRequestRetry {
    /// A dropped connection, a request that timed out and a name that didn't
    /// resolve. A refused connection or a TLS failure would only fail again.
    static let retryableCodes: Set<URLError.Code> = [
        .networkConnectionLost, .timedOut, .cannotFindHost, .dnsLookupFailed,
    ]

    /// Whether `error` on a `method` request is the kind a second attempt can
    /// fix. `retriesTimeout` is false where the first attempt's timeout is
    /// already long (Silo's 90 second requests, Emby and Jellyfin's 30
    /// seconds), so a dead server's error isn't held back twice as long.
    static func isRetryable(method: String?, error: Error, retriesTimeout: Bool = true) -> Bool {
        guard (method ?? "GET").uppercased() == "GET", let code = (error as? URLError)?.code else { return false }
        if code == .timedOut, !retriesTimeout { return false }
        return retryableCodes.contains(code)
    }

    /// Non-nil when the request should go out again: it is `isRetryable`,
    /// and the connection monitor has nothing against it (the device is
    /// online and the server isn't already failing, when a second attempt
    /// would only double the wait for the error). The value is the
    /// monitor's `failureEpoch` at this first failure, to hand back with
    /// the second one.
    static func retryEpoch(method: String?, error: Error, retriesTimeout: Bool = true) async -> Int? {
        guard isRetryable(method: method, error: error, retriesTimeout: retriesTimeout) else { return nil }
        return await MainActor.run {
            ConnectionMonitor.shared.allowsTransientRetry ? ConnectionMonitor.shared.failureEpoch : nil
        }
    }

    /// 200 to 500 ms, spread out so requests that failed together don't all
    /// go again at the same instant.
    static func backoff() -> Duration {
        .milliseconds(Int.random(in: 200...500))
    }
}
