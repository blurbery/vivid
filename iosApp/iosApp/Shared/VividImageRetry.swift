import Foundation

/// An artwork response outside 200 to 299.
struct VividImageHTTPError: Error {
    let statusCode: Int

    /// The answers an expired or replaced link gets: Silo's signed artwork
    /// route answers 404, S3 and Cloudflare token links 403. A timeout (408)
    /// or rate limit (429) is temporary, and a fresh link wouldn't help.
    static let rejectedLinkStatuses: Set<Int> = [403, 404, 410]
}

extension Notification.Name {
    /// Posted when a server turns down an artwork link (see
    /// `VividImageHTTPError.rejectedLinkStatuses`), with the link as the
    /// object, on the thread that downloaded it. Lists that keep signed links,
    /// which expire, can read theirs again.
    static let vividArtworkLinkRejected = Notification.Name("vivid.artwork.linkRejected")
}

/// Retry rules for artwork. `load` gives a dropped connection one more try;
/// `recover` lets a visible image ride out a short outage.
enum VividImageRetry {
    private static let transportRetryDelay: Duration = .milliseconds(500)
    private static let recoveryDelays: [Duration] = [.seconds(2), .seconds(5), .seconds(15)]
    private static let recoverableStatuses: Set<Int> = [408, 500, 502, 503, 504]
    private static let transientURLErrorCodes: Set<Int> = [
        NSURLErrorTimedOut,
        NSURLErrorCannotFindHost,
        NSURLErrorCannotConnectToHost,
        NSURLErrorNetworkConnectionLost,
        NSURLErrorDNSLookupFailed,
        NSURLErrorNotConnectedToInternet,
    ]

    /// At most two calls. Only a transient transport failure is retried, after
    /// a short wait.
    static func load<Value>(operation: () async throws -> Value) async throws -> Value {
        do {
            return try await operation()
        } catch {
            try Task.checkCancellation()
            guard isTransientTransportError(error) else { throw error }
            try await Task.sleep(for: transportRetryDelay)
            try Task.checkCancellation()
            return try await operation()
        }
    }

    /// At most four calls, waiting longer before each retry. Only recoverable
    /// failures are retried.
    ///
    /// The retries start again if the connection came back while the last call
    /// was failing: a view only answers `vividConnectionReturned` once it shows
    /// an error, so it would have missed that one. Runs on the caller's actor,
    /// so a view records the error before it can miss another.
    static func recover<Value>(
        isolation: isolated (any Actor)? = #isolation,
        reconnects: () -> Int = { ConnectionMonitor.reconnectCountSnapshot },
        delays: [Duration] = recoveryDelays,
        operation: () async throws -> Value
    ) async throws -> Value {
        var retries = 0
        while true {
            try Task.checkCancellation()
            let reconnectsBefore = reconnects()
            do {
                return try await operation()
            } catch {
                try Task.checkCancellation()
                guard isRecoverable(error) else { throw error }
                if retries == delays.count {
                    guard reconnects() != reconnectsBefore else { throw error }
                    retries = 0
                }
                try await Task.sleep(for: delays[retries])
                retries += 1
            }
        }
    }

    static func isRecoverable(_ error: Error) -> Bool {
        if let status = error as? VividImageHTTPError {
            return recoverableStatuses.contains(status.statusCode)
        }
        return isTransientTransportError(error)
    }

    private static func isTransientTransportError(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == NSURLErrorDomain && transientURLErrorCodes.contains(error.code)
    }
}
