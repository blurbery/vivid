import Foundation
import Network

extension SiloDirectConnection {
    // MARK: - While running

    func startStatusPolling(epoch pollEpoch: UInt64) {
        statusTask?.cancel()
        let interval = environment.timing.statusInterval
        let sleep = environment.sleep
        statusTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.pollWillWait(epoch: pollEpoch)
                do { try await sleep(interval) } catch { return }
                guard await self?.pollStatus(epoch: pollEpoch) == true else { return }
            }
        }
    }

    /// Reads the engine's status and new events into diagnostics, keeps the
    /// snapshot's path flag current, renews at once when the engine says its
    /// ticket was refused, and gives up on an engine whose path stays gone.
    private func pollWillWait(epoch pollEpoch: UInt64) {
        guard epoch == pollEpoch else { return }
        running?.pollSleepBegan = environment.now()
    }

    private func pollStatus(epoch pollEpoch: UInt64) async -> Bool {
        guard epoch == pollEpoch, let current = running else { return false }
        // The wait took far longer than it asked for: the process was
        // suspended, and its timers ran as it resumed. The engine hasn't
        // had time to notice a path that died meanwhile, so what it says in
        // this read isn't believed, and the return to the foreground
        // rebinds its sockets.
        let wasSuspended = isOverdue(current.pollSleepBegan, now: environment.now())
        running?.pollSleepBegan = nil
        if wasSuspended {
            running?.suspectedSuspension = true
            live.withLock { $0?.pathIsDirect = false }
        }
        let rebinds = current.rebinds
        let session = current.session
        let since = current.lastEventSequence
        var (status, page) = await Self.blocking { (session.status(), session.events(since: since)) }
        guard epoch == pollEpoch, running != nil else { return false }
        if status.needsReadiness {
            // The engine withdraws its "ready" whenever the path drops (a
            // rebind after a network change, a refused ticket) and gives it
            // back only when asked. The path is direct again, so ask: the
            // answer comes at once when both directions still work.
            let timeout = Int32(min(environment.timing.statusInterval, 2) * 1000)
            if await Self.blocking({ session.waitUntilReady(timeoutMs: timeout) }) {
                status = await Self.blocking { session.status() }
            }
            guard epoch == pollEpoch, running != nil else { return false }
        }
        let events = record(status, page)

        // The gateway stopped listening, which the system can do to a
        // suspended app's sockets. Its URLs are dead: nothing is handed it
        // again, and the engine is started afresh.
        if status.isGatewayClosed || status.state != "running" || events.contains(where: \.isGatewayClosed) {
            await restartEngine(reason: .gatewayClosed)
            return false
        }

        let isDirect = status.isDirect
        if wasSuspended || running?.rebinds != rebinds {
            // Read too soon after a suspension, or from before a rebind:
            // the next read decides.
            live.withLock { $0?.pathIsDirect = false }
        } else {
            live.withLock { $0?.pathIsDirect = isDirect }
            // The process has run for a whole interval since any suspension
            // and the engine still has its path: the sockets survived.
            if isDirect { running?.suspectedSuspension = false }
        }
        let now = environment.now()
        if isDirect, failures > 0, let since = running?.playingSince,
           now.timeIntervalSince(since) >= environment.timing.successReset {
            // A direct plan has played for a while: the path is good.
            failures = 0
            lastStrike = nil
        }
        if now.timeIntervalSince(current.lastCapabilityCheck) >= environment.timing.capabilityInterval {
            guard await recheckCapability(epoch: pollEpoch) else { return false }
        }

        // A refused ticket means another session of the account enrolled this
        // device, or the enrollment was withdrawn: enroll again (contract
        // rule 2). Only events no read has seen before are looked at, so one
        // rejection is acted on once however long the engine keeps its last
        // error.
        if events.contains(where: \.isTicketRejection), ticketRejectionIsDue(now) {
            return await renewAfterTicketRejection(epoch: pollEpoch)
        }

        if isDirect {
            running?.pathLostSince = nil
        } else if let since = running?.pathLostSince {
            if now.timeIntervalSince(since) >= environment.timing.pathLossLimit {
                await restartEngine(reason: .pathLost)
                return false
            }
        } else {
            running?.pathLostSince = now
        }
        return true
    }

    /// Stops an engine whose gateway has closed or whose path has stayed
    /// gone, and starts another after a short wait. The first time costs
    /// nothing. A second within `restartWindow` means the restart didn't
    /// help, and counts as a failure of the path.
    func restartEngine(reason: SiloDirectReason) async {
        let now = environment.now()
        recentRestarts.removeAll { now.timeIntervalSince($0) > environment.timing.restartWindow }
        guard recentRestarts.isEmpty else {
            recentRestarts = []
            await fail(reason)
            return
        }
        recentRestarts.append(now)
        guard let context = running?.context ?? startingContext else { return }
        live.withLock { $0 = nil }
        guard await stopEngine() else { return }
        let delay = environment.timing.restartDelay
        refuse(reason, context: context, lifetime: delay)
        // Something is playing or was about to: don't wait for the next
        // detail page.
        let recentIntent = lastIntentAt.map { now.timeIntervalSince($0) < 120 } ?? false
        guard openPlayers > 0 || recentIntent else { return }
        let sleep = environment.sleep
        restartTask?.cancel()
        restartTask = Task { [weak self] in
            do { try await sleep(delay) } catch { return }
            await self?.ensureStarted()
        }
    }

    /// `static_network` is on, so the engine learns about network changes
    /// from here: it rebinds its sockets and probes again.
    func startNetworkWatch() {
        guard environment.watchesNetwork, pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        let first = SiloDirectLocked(true)
        monitor.pathUpdateHandler = { [weak self] path in
            // What matters to the engine: whether there is a network, and
            // which interfaces carry it.
            let signature = "\(path.status)|" + path.availableInterfaces.map { "\($0.name):\($0.type)" }.joined(separator: ",")
            // The first update only reports the path as it already is.
            let isFirst = first.withLock { value -> Bool in
                defer { value = false }
                return value
            }
            Task { await self?.networkPathUpdated(signature, isFirst: isFirst) }
        }
        monitor.start(queue: DispatchQueue(label: "com.blurbery.vivid.silodirect.path", qos: .utility))
        pathMonitor = monitor
    }

    /// The monitor reports several updates for one change, and some that
    /// change nothing the engine uses. Each rebind drops the path for a
    /// moment, so the engine is told once, after the updates have settled,
    /// and only when the interfaces really differ.
    private func networkPathUpdated(_ signature: String, isFirst: Bool) {
        if isFirst || lastNetworkSignature == nil {
            lastNetworkSignature = signature
            return
        }
        networkChangeTask?.cancel()
        let sleep = environment.sleep
        let wait = environment.timing.networkDebounce
        networkChangeTask = Task { [weak self] in
            do { try await sleep(wait) } catch { return }
            await self?.networkPathSettled(signature)
        }
    }

    private func networkPathSettled(_ signature: String) async {
        networkChangeTask = nil
        guard signature != lastNetworkSignature else { return }
        lastNetworkSignature = signature
        guard let session = running?.session else { return }
        await rebind(session)
    }

    /// Asks a running engine's server whether it still offers direct
    /// connections (contract rule 1), with the validator from the last read.
    /// A server that has turned them off, or whose host is draining, stops
    /// the engine at once and without a strike; a title playing over it then
    /// fails over through the player's own recovery. A read that fails
    /// changes nothing. False means the engine was stopped.
    func recheckCapability(epoch checkEpoch: UInt64) async -> Bool {
        guard epoch == checkEpoch, let current = running else { return false }
        running?.lastCapabilityCheck = environment.now()
        let cached = capabilityCache.flatMap {
            $0.serverID == current.context.identity.serverId && $0.route == current.context.route ? $0 : nil
        }
        guard let answer = try? await environment.capability(cached?.etag, current.context),
              epoch == checkEpoch, running != nil else { return epoch == checkEpoch && running != nil }
        let refused: SiloDirectReason?
        let document: SiloDirectCapability?
        switch answer.statusCode {
        case 200:
            guard let decoded = try? JSONDecoder().decode(SiloDirectCapability.self, from: answer.data) else { return true }
            capabilityCache = CachedCapability(
                serverID: current.context.identity.serverId, route: current.context.route,
                etag: answer.header("ETag"), document: decoded)
            diagnostics.capabilityRead(decoded, httpStatus: 200)
            document = decoded
        case 304:
            // Unchanged since the last read, which may have come while a
            // title was playing and so not been acted on yet.
            guard let cached else { return true }
            document = cached.document
        case 403:
            document = nil
        case 404, 405, 501:
            document = nil
        default:
            // An answer that says nothing about the capability.
            return true
        }
        if let document {
            switch SiloDirectEligibility.evaluate(document, route: current.context.route) {
            case .failure(let refusal):
                refused = refusal.reason
            case .success(let plan):
                // The values the engine was started with can't be changed
                // while it runs. New ones take effect at the next start,
                // which is now when nothing is playing.
                let unchanged = plan.apiNodeKey == current.plan.apiNodeKey && plan.tlsPin == current.plan.tlsPin
                    && plan.protocolRevision == current.plan.protocolRevision
                    && plan.stunServers == current.plan.stunServers
                    && plan.ackDecimation == current.plan.ackDecimation
                    && plan.receiveWindowMiB == current.plan.receiveWindowMiB
                guard !unchanged, openPlayers == 0 else { return true }
                await stop(reason: .capabilityChanged, withdraw: false)
                await ensureStarted()
                return false
            }
        } else {
            refused = answer.statusCode == 403 ? .notAllowed : .serverUnsupported
        }
        guard let refused else { return true }
        guard await stopEngine() else { return false }
        refuse(refused, context: current.context, lifetime: environment.timing.refusalLifetime)
        return false
    }

    func directFailed(_ gateway: SiloDirectGateway, reason: SiloDirectReason) async {
        guard running?.gateway == gateway else { return }
        await fail(reason)
    }

    /// A direct plan reached its first frame. The count of failures clears
    /// once it has kept playing for `successReset`, not at once: a path that
    /// starts and then dies every time must still add up.
    func directSucceeded(_ gateway: SiloDirectGateway) async {
        guard let current = running, current.gateway == gateway else { return }
        running?.playingSince = environment.now()
        let session = current.session
        let status = await Self.blocking { session.status() }
        guard running?.gateway == gateway else { return }
        if status.isDirect { running?.healthyTransportFailures = status.transportFailures }
    }

    /// The count starts again when no path failure has followed the last
    /// pause for `strikeDecay`.
    func fadeStrikes() {
        guard failures > 0, let last = lastStrike,
              environment.now().timeIntervalSince(last.at) >= last.pause + environment.timing.strikeDecay else { return }
        failures = 0
        lastStrike = nil
    }
}
