import Foundation
import OSLog

// MARK: - Token refresh

extension HTTPClient {
    private enum RefreshKind {
        case ordinary
        case scoped

        var logPrefix: String {
            switch self {
            case .ordinary: "Refresh"
            case .scoped: "Scoped refresh"
            }
        }
    }

    /// Refreshes a captured-identity request's account, joining any flight
    /// already running for it. True when that account now has different
    /// credentials (whoever refreshed them).
    func refreshScopedTokens(auth: CapturedHTTPRequestAuth, expected: HTTPRequestIdentity, dispatchRevision: UInt64) async -> Bool {
        guard isDispatchOpen(at: dispatchRevision) else { return false }
        guard auth.credentialOwner == .persistentServer(serverId: expected.serverId),
              auth.account.serverId == expected.serverId,
              auth.account.serverURL == ServerRegistry.normalize(url: expected.serverURL),
              let refreshValue = auth.refreshToken, !refreshValue.isEmpty,
              URL(string: auth.serverURL + "/api/v1/auth/refresh") != nil
        else { return false }
        if await scopedCredentialsChanged(since: auth, expected: expected) { return true }
        guard isDispatchOpen(at: dispatchRevision) else { return false }

        await runRefreshFlight(for: auth.account, joining: .scoped) {
            [tokenStore, session, decoder, encoder, apiDiscovery, refusedRefreshRetryDelays] in
            await Self.performScopedRefresh(
                auth: auth, tokenStore: tokenStore, session: session, decoder: decoder, encoder: encoder,
                apiDiscovery: apiDiscovery, retryDelays: refusedRefreshRetryDelays
            )
        }
        return await scopedCredentialsChanged(since: auth, expected: expected)
    }

    private func scopedCredentialsChanged(since auth: CapturedHTTPRequestAuth, expected: HTTPRequestIdentity) async -> Bool {
        guard let current = try? await tokenStore.captureRequestAuth(expected: expected),
              current.account == auth.account,
              current.credentialOwner == auth.credentialOwner,
              current.accessToken != nil
        else { return false }
        return current.accessToken != auth.accessToken || current.refreshToken != auth.refreshToken
    }

    /// Refreshes at most once per wave of 401s for an account. If the stored
    /// token already differs from the one this request sent, another request
    /// refreshed it and that's used; otherwise this joins or starts the
    /// account's flight. Each check reads the account, profile and token
    /// together, so a token another flight rotated is only used while the
    /// rest of this request's identity is still current.
    func refreshTokens(expected: CapturedOrdinaryRequestAuth, dispatchRevision: UInt64) async -> CapturedOrdinaryRequestAuth? {
        guard isDispatchOpen(at: dispatchRevision),
              let current = await tokenStore.currentOrdinaryRequestAuth(matchingIdentityOf: expected)
        else { return nil }
        if current.accessToken != expected.accessToken, current.accessToken != nil { return current }
        guard isDispatchOpen(at: dispatchRevision) else { return nil }

        await runRefreshFlight(for: expected.account, joining: .ordinary) {
            [tokenStore, session, decoder, encoder, apiDiscovery, refusedRefreshRetryDelays] in
            await Self.performRefresh(
                expected: expected.account, tokenStore: tokenStore, session: session, decoder: decoder,
                encoder: encoder, apiDiscovery: apiDiscovery, retryDelays: refusedRefreshRetryDelays
            )
        }
        return await refreshedOrdinaryAuth(since: expected)
    }

    /// The current credentials when they still match the request's identity
    /// and carry a different (non-nil) access token.
    private func refreshedOrdinaryAuth(since expected: CapturedOrdinaryRequestAuth) async -> CapturedOrdinaryRequestAuth? {
        guard let current = await tokenStore.currentOrdinaryRequestAuth(matchingIdentityOf: expected),
              current.accessToken != expected.accessToken,
              current.accessToken != nil
        else { return nil }
        return current
    }

    /// Joins the account's running refresh, or starts one and clears it when
    /// it finishes, so the next wave of 401s starts afresh.
    private func runRefreshFlight(
        for key: RefreshAccountIdentity,
        joining kind: RefreshFlightJoinKind,
        start: @escaping @Sendable () async -> Bool
    ) async {
        if let existing = inFlightRefreshes[key] {
            refreshFlightJoinObserver?(kind)
            _ = await existing.task.value
            return
        }
        let task = Task<Bool, Never> { await start() }
        let flightID = UUID()
        inFlightRefreshes[key] = RefreshFlight(id: flightID, task: task)
        _ = await task.value
        if inFlightRefreshes[key]?.id == flightID { inFlightRefreshes.removeValue(forKey: key) }
    }

    private static func performScopedRefresh(
        auth: CapturedHTTPRequestAuth,
        tokenStore: TokenStore,
        session: URLSession,
        decoder: JSONDecoder,
        encoder: JSONEncoder,
        apiDiscovery: SiloAPIDiscovery,
        retryDelays: [Duration]
    ) async -> Bool {
        guard let refreshValue = auth.refreshToken,
              let url = URL(string: auth.serverURL + "/api/v1/auth/refresh")
        else { return false }
        let captured = CapturedRefreshCredential(account: auth.account, refreshToken: refreshValue, owner: auth.credentialOwner)
        guard await tokenStore.captureRefreshCredential(expected: auth.account) == captured else { return false }
        return await sendRefresh(
            captured, url: url, kind: .scoped, tokenStore: tokenStore, session: session,
            decoder: decoder, encoder: encoder, apiDiscovery: apiDiscovery, retryDelays: retryDelays
        )
    }

    private static func performRefresh(
        expected: RefreshAccountIdentity,
        tokenStore: TokenStore,
        session: URLSession,
        decoder: JSONDecoder,
        encoder: JSONEncoder,
        apiDiscovery: SiloAPIDiscovery,
        retryDelays: [Duration]
    ) async -> Bool {
        guard let captured = await tokenStore.captureRefreshCredential(expected: expected) else {
            logger.error("Refresh skipped: no refresh token stored")
            return false
        }
        guard let url = URL(string: expected.serverURL + "/api/v1/auth/refresh") else {
            logger.error("Refresh skipped: invalid server URL")
            return false
        }
        return await sendRefresh(
            captured, url: url, kind: .ordinary, tokenStore: tokenStore, session: session,
            decoder: decoder, encoder: encoder, apiDiscovery: apiDiscovery, retryDelays: retryDelays
        )
    }

    /// Sends the refresh and saves the new tokens against the captured
    /// credential. A refusal is sent again after each retry delay while the
    /// same token is still stored, then clears the session and posts its
    /// expiry (once, and only while it still describes the active
    /// credentials). Anything retryable (a 5xx, 429 or network failure)
    /// keeps the credentials. A response that arrives after the flight was
    /// cancelled (by a switch) is dropped rather than saved into what may be
    /// another server's slot.
    private static func sendRefresh(
        _ captured: CapturedRefreshCredential,
        url: URL,
        kind: RefreshKind,
        tokenStore: TokenStore,
        session: URLSession,
        decoder: JSONDecoder,
        encoder: JSONEncoder,
        apiDiscovery: SiloAPIDiscovery,
        retryDelays: [Duration]
    ) async -> Bool {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let prefix = kind.logPrefix
        do {
            request.httpBody = try encoder.encode(RefreshRequest(refreshToken: captured.refreshToken))
        } catch {
            switch kind {
            case .ordinary:
                logger.error("Refresh encode failed: \(DiagLog.publicLogText(error), privacy: .public)")
            case .scoped:
                logger.error("Scoped refresh threw: \(DiagLog.publicLogText(error), privacy: .public)")
            }
            return false
        }

        do {
            var retriesSent = 0
            while true {
                let (data, response) = try await performRefreshTransport(request: request, session: session, apiDiscovery: apiDiscovery)
                if Task.isCancelled {
                    if kind == .ordinary { logger.info("Refresh cancelled post-response; skipping token save") }
                    return false
                }
                guard let http = response as? HTTPURLResponse else {
                    logger.error("\(prefix, privacy: .public): non-HTTP response")
                    return false
                }
                // The refresh doesn't go through `perform`, so it reports
                // reachability itself.
                await MainActor.run { ConnectionMonitor.shared.noteServerResponded() }
                if (200..<300).contains(http.statusCode) {
                    let tokens = try decoder.decode(RefreshResponse.self, from: data)
                    return await tokenStore.saveRefreshedTokens(tokens.accessToken, tokens.refreshToken, replacing: captured)
                }

                let body = String(data: data, encoding: .utf8) ?? ""
                logger.error("\(prefix, privacy: .public) failed: status=\(http.statusCode, privacy: .public) body=\(body, privacy: .private)")
                switch refreshFailureDecision(statusCode: http.statusCode, retriesSent: retriesSent, retryDelays: retryDelays) {
                case .retry(let delay):
                    guard await waitToRetryRefusedRefresh(
                        captured, after: delay, request: request, status: http.statusCode,
                        nextAttempt: retriesSent + 2, tokenStore: tokenStore
                    ) else { return false }
                    retriesSent += 1
                case .preserveCredentials:
                    return false
                case .invalidate:
                    await expireSession(captured, tokenStore: tokenStore)
                    return false
                }
            }
        } catch {
            await noteServerUnreachable(for: error)
            logger.error("\(prefix, privacy: .public) threw: \(DiagLog.publicLogText(error), privacy: .public)")
            return false
        }
    }

    /// Clears the refused session and tells the app (which routes to the
    /// account selector, keeping the saved server), unless the flight was
    /// cancelled or the credentials have moved on.
    private static func expireSession(_ captured: CapturedRefreshCredential, tokenStore: TokenStore) async {
        guard let disposition = await tokenStore.invalidateRejectedRefresh(captured) else { return }
        let event = SessionExpiryEvent(account: captured.account, disposition: disposition)
        guard !Task.isCancelled,
              await tokenStore.shouldConsumeSessionExpiryEvent(event),
              !Task.isCancelled
        else { return }
        await MainActor.run {
            guard !Task.isCancelled else { return }
            NotificationCenter.default.post(name: .vividSessionExpired, object: event)
        }
    }

    /// Android's refresh-failure rule: a client or auth refusal is terminal;
    /// rate limits, gateway failures and server faults keep the credentials.
    static func shouldInvalidateSessionAfterRefreshFailure(_ statusCode: Int) -> Bool {
        statusCode == 400 || statusCode == 401 || statusCode == 403
    }

    /// What a failed refresh means for the stored credentials.
    enum RefreshFailureDecision: Equatable {
        /// Not a refusal: keep the credentials for the next wave of 401s.
        case preserveCredentials
        /// A refusal that may not last: wait, then send the same token again.
        case retry(after: Duration)
        /// The refusal outlasted every retry: drop the session.
        case invalidate
    }

    /// Three seconds after the first refusal, then six after the second. A
    /// Silo server whose database was briefly down refused a good refresh
    /// token with 401 for about six seconds during crash recovery. The nine
    /// seconds also leave room for the round trips inside the managed stream
    /// reader's 15-second refresh wait.
    static let defaultRefusedRefreshRetryDelays: [Duration] = [.seconds(3), .seconds(6)]

    /// A terminal refusal only ends the session once the same token has been
    /// refused again after each of `retryDelays`, since one refusal can be
    /// the server failing to look the token up. Anything retryable keeps the
    /// credentials straight away, including a 5xx or 429 on a retry.
    /// `retriesSent` is 0 for the first refusal.
    static func refreshFailureDecision(statusCode: Int, retriesSent: Int, retryDelays: [Duration]) -> RefreshFailureDecision {
        guard shouldInvalidateSessionAfterRefreshFailure(statusCode) else { return .preserveCredentials }
        guard retryDelays.indices.contains(retriesSent) else { return .invalidate }
        return .retry(after: retryDelays[retriesSent])
    }

    /// Waits one delay before a refused refresh is sent again, inside the
    /// account's flight, so every 401 meanwhile joins this refresh. False,
    /// leaving the credentials alone, when the flight is cancelled or the
    /// stored refresh token is no longer the one refused (checked before and
    /// after the wait).
    private static func waitToRetryRefusedRefresh(
        _ captured: CapturedRefreshCredential,
        after delay: Duration,
        request: URLRequest,
        status: Int,
        nextAttempt: Int,
        tokenStore: TokenStore
    ) async -> Bool {
        guard !Task.isCancelled,
              await tokenStore.captureRefreshCredential(expected: captured.account) == captured
        else { return false }
        logger.notice(
            "Refresh refused: status=\(status, privacy: .public); retrying in \(String(describing: delay), privacy: .public) (attempt \(nextAttempt, privacy: .public))"
        )
        #if os(iOS) || os(tvOS)
        DiagTrace.log(
            .essential,
            level: .warning,
            category: .network,
            tag: "Auth",
            message: "refresh refusal retry scheduled",
            attrs: [
                "method": .string(request.httpMethod ?? "POST"),
                "path": .string(HTTPDiagnosticsPath.attribute(for: request.url)),
                "status": .int(status),
                "attempt": .int(nextAttempt),
            ]
        )
        #endif
        do {
            try await Task.sleep(for: delay)
        } catch {
            return false
        }
        guard !Task.isCancelled else { return false }
        return await tokenStore.captureRefreshCredential(expected: captured.account) == captured
    }

    /// One refresh round trip, classified like an ordinary request. It only
    /// observes: errors are rethrown and any response is returned, so the
    /// callers' rules are unchanged. The refresh token is in the request
    /// body and new tokens in a 2xx body, so neither body nor the headers are
    /// ever read here; keep the attribute lists literal.
    static func performRefreshTransport(
        request: URLRequest,
        session: URLSession,
        apiDiscovery: SiloAPIDiscovery
    ) async throws -> (Data, URLResponse) {
        var request = request
        if let url = request.url, try await apiDiscovery.usesV2(for: url, session: session) {
            request = try SiloAPICompatibility.request(request)
        }
        #if os(iOS) || os(tvOS)
        let method = request.httpMethod ?? "POST"
        let path = HTTPDiagnosticsPath.attribute(for: request.url)
        let startedAt = ContinuousClock.now
        #endif
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            #if os(iOS) || os(tvOS)
            let isCancellation = (error as? URLError)?.code == .cancelled
            DiagTrace.log(
                isCancellation ? .verbose : .essential,
                level: isCancellation ? .debug : .error,
                category: .network,
                tag: "Auth",
                message: isCancellation ? "refresh cancelled" : "refresh transport failure",
                attrs: [
                    "method": .string(method),
                    "path": .string(path),
                    "duration_ms": .int(elapsedMilliseconds(since: startedAt)),
                    "outcome": .string(isCancellation ? HTTPDiagnosticsOutcome.cancelled : HTTPDiagnosticsOutcome.transportError),
                    "error_code": .string(HTTPDiagnosticsErrorCode.classify(transport: error)),
                ]
            )
            #endif
            throw error
        }
        #if os(iOS) || os(tvOS)
        // Unlike an ordinary response, nothing downstream judges the status,
        // so this line carries the verdict: a refusal is essential, success
        // verbose.
        let status = (response as? HTTPURLResponse)?.statusCode
        let isSuccess = status.map { (200..<300).contains($0) } ?? false
        var attrs: [String: DiagLogAttributeValue] = [
            "method": .string(method),
            "path": .string(path),
            "duration_ms": .int(elapsedMilliseconds(since: startedAt)),
        ]
        if let status {
            attrs["status"] = .int(status)
            attrs["outcome"] = .string(isSuccess ? HTTPDiagnosticsOutcome.success : HTTPDiagnosticsOutcome.httpError)
            if !isSuccess { attrs["error_code"] = .string(HTTPDiagnosticsErrorCode.http(status: status)) }
        } else {
            attrs["outcome"] = .string(HTTPDiagnosticsOutcome.invalidResponse)
            attrs["error_code"] = .string(HTTPDiagnosticsOutcome.invalidResponse)
        }
        DiagTrace.log(
            isSuccess ? .verbose : .essential,
            level: isSuccess ? .debug : .error,
            category: .network,
            tag: "Auth",
            message: status == nil ? "refresh non-http response" : isSuccess ? "refresh succeeded" : "refresh rejected",
            attrs: attrs
        )
        #endif
        return (data, response)
    }
}
