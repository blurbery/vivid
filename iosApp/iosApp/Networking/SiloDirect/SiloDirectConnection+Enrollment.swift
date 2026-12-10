import Foundation

extension SiloDirectConnection {
    // MARK: - Refused tickets

    /// Whether one more enrollment may answer a refused ticket for this
    /// account, and if so counts it. A refused ticket means another session
    /// of the account enrolled this device, or the enrollment was withdrawn,
    /// and a new enrollment is the answer (contract rule 2). When each new
    /// enrollment is accepted and its ticket refused again (two devices that
    /// share a device ID, or a server fault), enrolling yet again only takes
    /// the path from whoever holds it, so the answers are counted in a
    /// window of time: at a start or while running, and whatever the path
    /// did in between.
    func mayEnrollAfterTicketRejection(context: SiloDirectContext) -> Bool {
        let now = environment.now()
        var times = ticketRejections?.context == context ? ticketRejections?.at ?? [] : []
        times.removeAll { now.timeIntervalSince($0) >= environment.timing.ticketRejectionWindow }
        defer { ticketRejections = (context, times) }
        guard times.count < environment.timing.ticketRejectionLimit else { return false }
        times.append(now)
        return true
    }

    /// What follows a start whose ticket was refused: a short wait and
    /// another enrollment, or the long wait once that has been tried too
    /// often.
    func ticketRejectedOutcome(context: SiloDirectContext) -> StartOutcome {
        mayEnrollAfterTicketRejection(context: context)
            ? .retryLater(.ticketRejected, after: environment.timing.authRetry)
            : ticketRejectionHold(context: context)
    }

    /// The wait after too many refused tickets. It doubles each time the
    /// limit is reached again soon after the last wait ended, up to an hour.
    /// Nothing was learnt about the path, so nothing is counted against it.
    private func ticketRejectionHold(context: SiloDirectContext) -> StartOutcome {
        let now = environment.now()
        let timing = environment.timing
        var count = 1
        if let last = ticketRejectionHolds, last.context == context,
           now.timeIntervalSince(last.at) < last.pause + timing.ticketRejectionWindow {
            count = last.count + 1
        }
        let pause = min(timing.ticketRejectionBackoff * pow(2, Double(min(count, 8) - 1)), timing.ticketRejectionBackoffLimit)
        ticketRejectionHolds = (context, count, now, pause)
        return .hold(.ticketRejectedRepeatedly, for: pause)
    }

    func ticketRejectionIsDue(_ now: Date) -> Bool {
        running?.lastTicketRenewalForRejection.map { now.timeIntervalSince($0) >= 10 } ?? true
    }

    /// Answers a ticket the engine says was refused while it runs. False
    /// means the engine was stopped.
    func renewAfterTicketRejection(epoch renewalEpoch: UInt64) async -> Bool {
        guard epoch == renewalEpoch, let current = running else { return false }
        guard mayEnrollAfterTicketRejection(context: current.context) else {
            guard await stopEngine() else { return false }
            finishStart(ticketRejectionHold(context: current.context), context: current.context)
            return false
        }
        running?.lastTicketRenewalForRejection = environment.now()
        running?.pathLostSince = nil
        if await renew(epoch: renewalEpoch) { startRenewal(epoch: renewalEpoch) }
        return epoch == renewalEpoch && running != nil
    }

    // MARK: - Capability

    func readCapability(
        context: SiloDirectContext, remaining: () -> TimeInterval
    ) async -> Result<SiloDirectPlan, StartOutcome> {
        let cached = capabilityCache.flatMap {
            $0.serverID == context.identity.serverId && $0.route == context.route ? $0 : nil
        }
        var tries = 0
        while true {
            tries += 1
            let answer: HTTPRawResponse?
            do {
                // Bounded by what is left of the start's budget in total,
                // not only by the client's quiet-gap timeout.
                let capability = environment.capability
                let etag = cached?.etag
                answer = try await Self.withinTimeLimit(max(1, remaining())) { try await capability(etag, context) }
            } catch HTTPError.requestIdentityChanged {
                return .failure(.identityChanged)
            } catch {
                // No network, or no answer: nothing about the path.
                diagnostics.capabilityRead(nil, httpStatus: nil)
                return .failure(.retryLater(.capabilityFailed, after: nil))
            }
            guard let answer else { return .failure(.refused(.v1Server)) }
            switch answer.statusCode {
            case 200:
                guard let document = try? JSONDecoder().decode(SiloDirectCapability.self, from: answer.data) else {
                    diagnostics.capabilityRead(nil, httpStatus: 200)
                    return .failure(.refused(.invalidCapability))
                }
                capabilityCache = CachedCapability(
                    serverID: context.identity.serverId, route: context.route,
                    etag: answer.header("ETag"), document: document)
                diagnostics.capabilityRead(document, httpStatus: 200)
                return evaluate(document, context: context)
            case 304:
                guard let cached else { return .failure(.retryLater(.capabilityFailed, after: nil)) }
                diagnostics.capabilityRead(cached.document, httpStatus: 304)
                return evaluate(cached.document, context: context)
            case 404, 405, 501:
                diagnostics.capabilityRead(nil, httpStatus: answer.statusCode)
                return .failure(.refused(.serverUnsupported))
            case 403:
                diagnostics.capabilityRead(nil, httpStatus: 403)
                return .failure(.refused(.notAllowed))
            case 401:
                // The access token has expired and this request never renews
                // it. An ordinary request will have by the next intent.
                diagnostics.capabilityRead(nil, httpStatus: 401)
                return .failure(.retryLater(.capabilityFailed, after: environment.timing.authRetry))
            case 429, 503:
                diagnostics.capabilityRead(nil, httpStatus: answer.statusCode)
                let named = SiloDirectEligibility.retryAfter(answer.header("Retry-After"))
                guard tries < 2, let wait = named, wait < remaining() else {
                    return .failure(.retryLater(.capabilityFailed, after: named))
                }
                do { try await environment.sleep(wait) } catch { return .failure(.identityChanged) }
            default:
                diagnostics.capabilityRead(nil, httpStatus: answer.statusCode)
                return .failure(.retryLater(.capabilityFailed, after: nil))
            }
        }
    }

    private func evaluate(_ document: SiloDirectCapability, context: SiloDirectContext) -> Result<SiloDirectPlan, StartOutcome> {
        switch SiloDirectEligibility.evaluate(document, route: context.route) {
        case .success(let plan): return .success(plan)
        case .failure(let refusal): return .failure(.refused(refusal.reason))
        }
    }

    // MARK: - Enrollment

    enum EnrollAnswer {
        case enrolled(SiloDirectEnrollment)
        case nodeKeyConflict
        /// Ask again after this many seconds. `named` is true when the wait
        /// is the server's own `Retry-After`.
        case retry(after: TimeInterval, named: Bool)
        case stop(StartOutcome)
    }

    /// `timeLimit` bounds the whole request; a start passes what is left of
    /// its budget, a renewal nothing.
    /// Runs `operation`, and gives up with `SiloDirectTimeLimit` (cancelling
    /// it) once `seconds` have passed in real time.
    static func withinTimeLimit<T: Sendable>(
        _ seconds: TimeInterval, _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: .seconds(seconds))
                throw SiloDirectTimeLimit()
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw SiloDirectTimeLimit() }
            return first
        }
    }

    func enroll(
        publicKey: String, context: SiloDirectContext, renewal: Bool, timeLimit: TimeInterval? = nil
    ) async -> EnrollAnswer {
        let answer: HTTPRawResponse?
        do {
            let request = environment.enroll
            if let timeLimit {
                answer = try await Self.withinTimeLimit(max(1, timeLimit)) { try await request(publicKey, context) }
            } else {
                answer = try await request(publicKey, context)
            }
        } catch HTTPError.requestIdentityChanged {
            return .stop(.identityChanged)
        } catch {
            diagnostics.enrollmentFailed(renewal: renewal, status: nil, code: nil)
            return .retry(after: environment.timing.renewalRetry, named: false)
        }
        guard let answer else { return .stop(.refused(.v1Server)) }
        if answer.statusCode == 200 {
            guard let enrollment = try? JSONDecoder().decode(SiloDirectEnrollment.self, from: answer.data),
                  !enrollment.ticket.isEmpty else {
                diagnostics.enrollmentFailed(renewal: renewal, status: 200, code: "invalid_response")
                return .stop(.retryLater(.enrollFailed, after: nil))
            }
            return .enrolled(enrollment)
        }
        let code = HTTPError.http(statusCode: answer.statusCode, body: String(data: answer.data, encoding: .utf8)).serverErrorCode
        diagnostics.enrollmentFailed(renewal: renewal, status: answer.statusCode, code: code)
        let retryAfter = SiloDirectEligibility.retryAfter(answer.header("Retry-After"))
        switch answer.statusCode {
        case 401:
            // The login session ended, or its token was rotated while the
            // request was out. Ordinary requests renew it; this one never does.
            return renewal
                ? .retry(after: environment.timing.renewalRetry, named: false)
                : .stop(.retryLater(.sessionExpired, after: environment.timing.authRetry))
        case 403:
            return .stop(.refused(.notAllowed))
        case 404:
            // The capability route exists, so this is the contract's other
            // 404: the profile was deleted while the request ran.
            return .stop(.retryLater(.enrollFailed, after: nil))
        case 405, 501:
            return .stop(.refused(.serverUnsupported))
        case 409:
            switch code {
            case "direct_node_key_conflict": return .nodeKeyConflict
            // Contract: show the limit. Vivid has no place to show it, so it
            // stays on the regular path and asks again once a lease could
            // have lapsed and freed a slot. Like every refusal it holds for
            // this account on this server only.
            case "direct_device_limit":
                return .stop(.hold(.deviceLimit, for: environment.timing.deviceLimitRetry))
            default:
                capabilityCache = nil
                return .stop(.refused(.serverDisabled))
            }
        case 422:
            // The server found the request wrong. Asking again soon won't
            // help, and it says nothing about the path.
            return .stop(.retryLater(.enrollRefused, after: environment.timing.softBackoffLimit))
        case 408, 429, 500...599:
            return .retry(after: retryAfter ?? environment.timing.renewalRetry, named: retryAfter != nil)
        default:
            return .stop(.retryLater(.enrollFailed, after: nil))
        }
    }

    /// Renews at half of what is left of the lease and hands each new ticket
    /// to the engine, for as long as this engine runs.
    func startRenewal(epoch renewalEpoch: UInt64) {
        renewalTask?.cancel()
        let sleep = environment.sleep
        renewalTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let delay = await self?.nextRenewalDelay(epoch: renewalEpoch) else { return }
                do { try await sleep(delay) } catch { return }
                guard await self?.renew(epoch: renewalEpoch) == true else { return }
            }
        }
    }

    private func nextRenewalDelay(epoch renewalEpoch: UInt64) -> TimeInterval? {
        guard epoch == renewalEpoch, let running else { return nil }
        if let retry = renewalRetryDelay {
            renewalRetryDelay = nil
            return retry
        }
        return SiloDirectEligibility.renewalDelay(expiresAt: running.expiresAt, now: environment.now())
    }

    /// One renewal. False ends the loop.
    ///
    /// The renewal loop, a return to the foreground and a refused ticket can
    /// all want one at the same moment: a process that was suspended runs
    /// its overdue timers as it resumes, just before the scene becomes
    /// active. They share one request. It runs in a task of its own, so
    /// replacing the loop doesn't cancel a request that is already out;
    /// only stopping the engine does.
    func renew(epoch renewalEpoch: UInt64) async -> Bool {
        guard epoch == renewalEpoch, running != nil else { return false }
        if let renewing { return await renewing.value && epoch == renewalEpoch && running != nil }
        let task = Task { await self.performRenewal(epoch: renewalEpoch) }
        renewing = task
        let result = await task.value
        if renewing == task { renewing = nil }
        return result
    }

    private func performRenewal(epoch renewalEpoch: UInt64) async -> Bool {
        guard epoch == renewalEpoch, let current = running else { return false }
        // The renewal is pinned to the account it was started for, here and
        // again where the request is signed.
        guard case .success(let context) = await environment.currentContext(), context == current.context else {
            if epoch == renewalEpoch { await stop(reason: .identityChanged, withdraw: false) }
            return false
        }
        let answer = await enroll(publicKey: current.publicKey, context: current.context, renewal: true)
        // A request that was cancelled says nothing about the server or the
        // lease, and must not stop the engine as if it had.
        guard epoch == renewalEpoch, running != nil, !Task.isCancelled else { return false }
        switch answer {
        case .enrolled(let enrollment):
            let leaseAlreadyOver = enrollment.expiresAt.timeIntervalSince(environment.now()) <= 1
            if leaseAlreadyOver {
                // The server's lease is already over by this device's clock,
                // which runs ahead of the server's. The ticket is still good
                // to the server, so the engine takes it, and the next renewal
                // waits two minutes instead of going at once.
                // Two minutes keeps the ten-minute lease alive without a
                // request every few seconds.
                running?.expiresAt = environment.now().addingTimeInterval(240)
                renewalRetryDelay = 120
            } else {
                running?.expiresAt = enrollment.expiresAt
            }
            let session = current.session
            let ticket = enrollment.ticket
            _ = await Self.blocking { session.setTicket(ticket) }
            diagnostics.enrolled(
                renewal: true,
                leaseSeconds: max(0, Int(enrollment.expiresAt.timeIntervalSince(environment.now()))),
                publicNodeKey: current.publicKey, keyStored: current.keyStored)
            // After the renewal is recorded, so the record keeps the code.
            if leaseAlreadyOver { diagnostics.renewalLeaseAlreadyOver() }
            return epoch == renewalEpoch
        case .nodeKeyConflict:
            // Another device took this key. The engine can't change keys
            // while it runs, so it starts again with a new one.
            _ = environment.keys.replace(current.keyOwner)
            await stop(reason: .nodeKeyConflict, withdraw: false)
            if openPlayers > 0 { await ensureStarted() }
            return false
        case .retry(let after, _):
            guard environment.now().addingTimeInterval(after) < (running?.expiresAt ?? current.expiresAt) else {
                // The server couldn't be reached for the whole lease. That
                // is the network or the server, not the path: stop, and ask
                // again later without counting it.
                guard await stopEngine() else { return false }
                finishStart(.retryLater(.leaseExpired, after: nil), context: current.context)
                return false
            }
            renewalRetryDelay = after
            return true
        case .stop(let outcome):
            guard await stopEngine() else { return false }
            finishStart(outcome, context: current.context)
            return false
        }
    }
}
