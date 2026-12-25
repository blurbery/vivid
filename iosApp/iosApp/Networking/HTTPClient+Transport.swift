import Foundation
import OSLog

// MARK: - Transport

extension HTTPClient {
    /// Sends a request, through Silo's v2 adaptation when the server has v2.
    /// Every ordinary request reaches the network through here and
    /// `performTransport`; the token refresh has its own
    /// `performRefreshTransport`. Nothing else in HTTPClient may call
    /// `session.data(for:)`, so every network round trip gets exactly one
    /// diagnostics line. One Silo v2 request can make several round trips.
    func perform(
        request: URLRequest,
        timeout: HTTPTimeout = .standard,
        dispatchRevision: UInt64,
        reportReachability: Bool = true,
        keepsFinishedReply: Bool = false
    ) async throws -> (Data, HTTPURLResponse) {
        try ensureRequestDispatchAllowed(expectedRevision: dispatchRevision)
        let transport = { (request: URLRequest) in
            try await self.performTransport(request: Self.escapingPlusSigns(in: request), timeout: timeout,
                                            dispatchRevision: dispatchRevision, reportReachability: reportReachability, keepsFinishedReply: keepsFinishedReply)
        }
        guard let url = request.url, let legacyPath = SiloAPICompatibility.legacyPath(url) else {
            return try await transport(request)
        }
        let usesV2: Bool
        var discoveryFirstFailureEpoch: Int?
        do {
            do {
                usesV2 = try await discoversV2(for: url)
            } catch let error as URLError {
                // After a long time away the discovery request is the first
                // one out, so it meets the stale socket. It is a GET whatever
                // the request it's for, and gets the same second attempt.
                guard reportReachability, isDispatchOpen(at: dispatchRevision),
                      let epoch = await TransientRequestRetry.retryEpoch(method: "GET", error: error) else { throw error }
                try await Task.sleep(for: TransientRequestRetry.backoff())
                try ensureRequestDispatchAllowed(expectedRevision: dispatchRevision)
                discoveryFirstFailureEpoch = epoch
                usesV2 = try await discoversV2(for: url)
            }
        } catch let error as URLError {
            try ensureRequestDispatchAllowed(expectedRevision: dispatchRevision)
            if reportReachability { await Self.noteServerUnreachable(for: error, askedTwiceSince: discoveryFirstFailureEpoch) }
            throw HTTPError.network(underlying: error)
        } catch let error as HTTPError {
            // As a reply to the request itself would be, it's dropped if the
            // account or server changed meanwhile.
            try ensureRequestDispatchAllowed(expectedRevision: dispatchRevision)
            throw error
        }
        try ensureRequestDispatchAllowed(expectedRevision: dispatchRevision)
        guard usesV2 else {
            if request.httpMethod == "DELETE", request.httpBody != nil, legacyPath.hasPrefix("/api/v1/playback/") {
                return try await performV1Stop(request, transport: transport)
            }
            return try await transport(request)
        }
        return try await performSiloV2(
            original: request, url: url, legacyPath: legacyPath, timeout: timeout,
            dispatchRevision: dispatchRevision, reportReachability: reportReachability, transport: transport
        )
    }

    /// Whether the server at `url` speaks Silo's v2 API. Discovery is the
    /// first request to reach a server after a while, so it's the one that
    /// meets a proxy whose server is down or restarting. That answer is
    /// thrown as the `HTTPError.http` the request itself would have met: it
    /// still never falls back to v1. Any other status stays a
    /// `SiloAPICompatibility.Failure`: a proxy's 401 or 403 mustn't read as an
    /// expired sign-in or a refusal by Silo, nor a 501 as Silo saying it lacks
    /// the feature that was asked for.
    func discoversV2(for url: URL) async throws -> Bool {
        do {
            return try await apiDiscovery.usesV2(for: url, session: session)
        } catch SiloAPICompatibility.Failure.unsupportedStatus(let code)
            where code == 408 || code == 429 || (code >= 500 && code != 501) {
            throw HTTPError.http(statusCode: code, body: nil)
        }
    }

    /// One network round trip, with its diagnostics line. A request is
    /// refused if the gate has closed since it was captured (a cancellation
    /// pass snapshots each session in turn, so one sent in between could
    /// escape it), and a response is dropped if it closed while it was out.
    /// A GET that fails in a way `TransientRequestRetry` allows makes one
    /// more round trip, with its own line. Only the second failure is
    /// reported to the connection monitor, as a server asked twice. A
    /// request that reports no reachability (one sent before sign-in, or to
    /// another saved server) isn't sent again: its caller has its own rules,
    /// and the monitor's state says nothing about that server.
    private func performTransport(
        request: URLRequest,
        timeout: HTTPTimeout = .standard,
        dispatchRevision: UInt64,
        reportReachability: Bool = true,
        keepsFinishedReply: Bool = false,
        firstFailureEpoch: Int? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        #if os(iOS) || os(tvOS)
        // The URL holds the host and query, so only its template is kept
        // where the lines below can see it.
        let trace = RequestTrace(
            method: request.httpMethod ?? "GET",
            path: HTTPDiagnosticsPath.attribute(for: request.url),
            startedAt: ContinuousClock.now
        )
        #endif
        do {
            try ensureRequestDispatchAllowed(expectedRevision: dispatchRevision)
        } catch {
            #if os(iOS) || os(tvOS)
            trace.identityChanged("request rejected", includesDuration: false)
            #endif
            throw error
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await (timeout == .extended ? longWaitSession : session).data(for: request)
        } catch {
            if !isDispatchOpen(at: dispatchRevision) {
                #if os(iOS) || os(tvOS)
                trace.identityChanged("request rejected", includesDuration: true)
                #endif
                throw HTTPError.requestIdentityChanged
            }
            // A GET that got no reply for a reason that passes (a stale
            // socket after resuming, a network still coming back) goes out
            // once more before anyone hears about it.
            if firstFailureEpoch == nil, reportReachability,
               let epoch = await TransientRequestRetry.retryEpoch(
                   method: request.httpMethod, error: error, retriesTimeout: timeout == .standard) {
                #if os(iOS) || os(tvOS)
                trace.transportFailureBeforeRetry(error)
                #endif
                do {
                    try await Task.sleep(for: TransientRequestRetry.backoff())
                } catch {
                    throw HTTPError.network(underlying: URLError(.cancelled))
                }
                return try await performTransport(
                    request: request, timeout: timeout, dispatchRevision: dispatchRevision,
                    reportReachability: reportReachability, keepsFinishedReply: keepsFinishedReply, firstFailureEpoch: epoch
                )
            }
            // Every transport failure, apart from a cancellation, tells the
            // connection monitor the server may be down. A second attempt
            // that failed too has already asked it twice.
            if reportReachability { await Self.noteServerUnreachable(for: error, askedTwiceSince: firstFailureEpoch) }
            #if os(iOS) || os(tvOS)
            trace.transportFailure(error)
            #endif
            throw HTTPError.network(underlying: error)
        }
        if let responseReceivedBarrier { await responseReceivedBarrier() }
        // Cancelling a task is best effort, so a finished response can race a
        // switch. Drop it before it reaches reachability or any cache.
        // `keepsFinishedReply` is only for a request that carries no account
        // and reports no reachability, so there is nothing it could mix up.
        do {
            if !keepsFinishedReply { try ensureRequestDispatchAllowed(expectedRevision: dispatchRevision) }
        } catch {
            #if os(iOS) || os(tvOS)
            trace.identityChanged("response rejected", includesDuration: true)
            #endif
            throw error
        }
        guard let http = response as? HTTPURLResponse else {
            #if os(iOS) || os(tvOS)
            trace.nonHTTPResponse()
            #endif
            throw HTTPError.invalidResponse
        }
        // Any HTTP status proves the server is up.
        if reportReachability {
            await MainActor.run { ConnectionMonitor.shared.noteServerResponded() }
        }
        #if os(iOS) || os(tvOS)
        trace.responseReceived(status: http.statusCode)
        #endif
        return (data, http)
    }

    /// The only signal that a server is unreachable is having no HTTP
    /// response, and a cancellation says nothing either way.
    static func noteServerUnreachable(for error: Error, askedTwiceSince firstFailureEpoch: Int? = nil) async {
        guard let urlError = error as? URLError, urlError.code != .cancelled else { return }
        await MainActor.run { ConnectionMonitor.shared.noteServerUnreachable(askedTwiceSince: firstFailureEpoch) }
    }

    /// Throws `HTTPError.http` with the body for a non-2xx. A status in
    /// `quietStatuses` is expected (an existence probe's 404), so it's logged
    /// at debug level and traced as `quiet`, never as an error.
    func ensureSuccess(_ data: Data, _ response: HTTPURLResponse, method: String, quietStatuses: Set<Int> = []) throws {
        guard !(200..<300).contains(response.statusCode) else { return }
        let body = String(data: data, encoding: .utf8)
        let isQuiet = quietStatuses.contains(response.statusCode)
        if isQuiet {
            Self.logger.debug("HTTP \(response.statusCode, privacy: .public) \(method, privacy: .public)")
        } else {
            Self.logger.error("HTTP \(response.statusCode, privacy: .public) \(method, privacy: .public)")
        }
        #if os(iOS) || os(tvOS)
        // The only essential line for a real HTTP failure (the per-response
        // line is verbose), so it stands on its own. The URL goes through the
        // path template, which drops the host and query.
        DiagTrace.log(
            isQuiet ? .verbose : .essential,
            level: isQuiet ? .debug : .error,
            category: .network,
            tag: "HTTP",
            message: isQuiet ? "expected status" : "http error",
            attrs: [
                "method": .string(method),
                "path": .string(HTTPDiagnosticsPath.attribute(for: response.url)),
                "status": .int(response.statusCode),
                "outcome": .string(isQuiet ? HTTPDiagnosticsOutcome.quiet : HTTPDiagnosticsOutcome.httpError),
                "error_code": .string(HTTPDiagnosticsErrorCode.http(status: response.statusCode, body: body)),
            ]
        )
        #endif
        throw HTTPError.http(statusCode: response.statusCode, body: body)
    }
}
