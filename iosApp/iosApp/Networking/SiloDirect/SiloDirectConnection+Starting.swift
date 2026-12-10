import Foundation

extension SiloDirectConnection {
    // MARK: - Starting

    /// Brings the engine up if everything allows it. Returns at once when it
    /// is already starting or ready for the current account, cooling down,
    /// or refused; the work itself runs in its own task.
    func ensureStarted() async {
        guard environment.isSiloActive() else {
            if state != .off { await stop(reason: .notSilo, withdraw: false) }
            return
        }
        guard environment.engine.isAvailable() else {
            // A build without the engine asks the server nothing and keeps
            // no record: not a line, not a section in a report.
            state = .ineligible(.noEngine)
            return
        }
        guard SiloDirectFeature.isEnabled else {
            // Off means off: no capability read, no engine.
            if state != .ineligible(.rowOff) {
                if running != nil || startTask != nil { await stop(reason: .rowOff, withdraw: true) }
                setState(.ineligible(.rowOff), reason: .rowOff)
            }
            return
        }
        if case .disabledForRun = state { return }
        // Nothing starts for an app that is in the background with nothing
        // playing: a restart that was waiting when it left is dropped.
        if isInBackground, openPlayers == 0, running == nil, startTask == nil { return }

        let context: SiloDirectContext
        switch await environment.currentContext() {
        case .success(let current):
            context = current
        case .failure(let failure):
            if running != nil || startTask != nil { await stop(reason: .identityChanged, withdraw: false) }
            // A signed-out or profile-less moment isn't worth recording on a
            // device that has never used the direct path.
            state = .ineligible(failure.reason)
            return
        }
        // A stop still under way (the switch turned off, sign-out) finishes
        // first, so its withdrawal can't hit an engine started now.
        await waitForTeardowns()
        // Another call may have started or stopped things while the context
        // was read, so everything is looked at afresh from here.
        if running != nil || startTask != nil {
            if (running?.context ?? startingContext) == context { return }
            await stop(reason: .identityChanged, withdraw: false)
            // A stop or withdrawal that began while the old engine stopped
            // (the switch turned off and on) finishes first too.
            await waitForTeardowns()
            // Another intent may have started an engine while the old one
            // stopped: that start owns things now.
            if running != nil || startTask != nil { return }
        }
        if case .disabledForRun = state { return }
        // The switch or the scene may have changed while the context was
        // read: a start the row no longer wants, or that would run in the
        // background with nothing playing, is not begun.
        guard SiloDirectFeature.isEnabled else { return }
        if isInBackground, openPlayers == 0 { return }
        if let counted = strikeContext, counted != context {
            // Those failures belonged to another account or address, and so
            // did any pause they left.
            failures = 0
            lastStrike = nil
            strikeContext = nil
        } else if case .coolingDown(let until, _) = state, environment.now() < until {
            return
        }
        fadeStrikes()
        if let refusal, refusal.context == context, environment.now() < refusal.until { return }

        if let reason = SiloDirectEligibility.addressRefusal(route: context.route) {
            refuse(reason, context: context, lifetime: .infinity)
            return
        }
        diagnostics.engineAvailability(embedded: true)

        epoch &+= 1
        let startEpoch = epoch
        startingContext = context
        strikeContext = context
        active.withLock { $0 = true }
        // The state stays as it is until the server has said yes: a server
        // that keeps saying no then changes nothing, and writes nothing, each
        // time it is asked again.
        startTask = Task { [weak self] in
            await self?.runStart(context: context, epoch: startEpoch)
        }
    }

    private func runStart(context: SiloDirectContext, epoch startEpoch: UInt64) async {
        let began = environment.now()
        let deadline = began.addingTimeInterval(environment.timing.startBudget)
        func remaining() -> TimeInterval { deadline.timeIntervalSince(environment.now()) }
        func isCurrent() -> Bool { epoch == startEpoch && !Task.isCancelled }

        // 1. What the server offers.
        let plan: SiloDirectPlan
        switch await readCapability(context: context, remaining: remaining) {
        case .success(let value): plan = value
        case .failure(let outcome):
            guard isCurrent() else { return }
            finishStart(outcome, context: context)
            return
        }
        guard isCurrent() else { return }
        setState(.starting, reason: nil)

        // 2. The engine. Loading is the one step that can't be undone, so it
        // comes only after the server said yes.
        let engine: any SiloDirectEngine
        let provider = environment.engine
        switch await Self.blocking({ provider.load() }) {
        case .success(let loaded):
            engine = loaded
            if !recordedEngineLoad {
                recordedEngineLoad = true
                diagnostics.engineLoaded(version: loaded.version, loadMs: SiloDirectEngineLoader.loadDurationMs)
            }
        case .failure(let failure):
            guard isCurrent() else { return }
            diagnostics.engineLoadFailed(reason: failure.reason, detail: failure.detail)
            // The library is opened once per process, so a refusal to open
            // stands for this run. Asking too early is the one that doesn't.
            finishStart(failure.reason == .engineLoadTooEarly
                ? .retryLater(failure.reason, after: nil) : .disabled(failure.reason), context: context)
            return
        }
        guard isCurrent() else { return }
        if let problem = engine.version.incompatibility {
            // An engine whose API or status Vivid can't read is never used.
            diagnostics.engineLoadFailed(reason: .engineAPIMismatch, detail: problem)
            finishStart(.disabled(.engineAPIMismatch), context: context)
            return
        }
        guard engine.version.protocolRevisions.contains(plan.protocolRevision) else {
            finishStart(.refused(.unknownRevision), context: context)
            return
        }

        // 3. The node key for this server and account.
        guard let keyOwner = await environment.keyOwner(context), isCurrent() else {
            if isCurrent() { finishStart(.retryLater(.keyUnavailable, after: nil), context: context) }
            return
        }
        let owner = keyOwner.owner
        if environment.keyIndex.read()[owner]?.pendingRemoval == true {
            // Signing out couldn't delete this account's old key: it goes
            // before a new one is made, or nothing starts.
            guard environment.keys.remove(owner) else {
                finishStart(.retryLater(.keyUnavailable, after: nil), context: context)
                return
            }
            var index = environment.keyIndex.read()
            index[owner] = nil
            environment.keyIndex.write(index)
        }
        guard var key = environment.keys.key(owner), var publicKey = engine.publicNodeKey(privateKey: key.privateKey) else {
            finishStart(.retryLater(.keyUnavailable, after: nil), context: context)
            return
        }
        recordKey(keyOwner)

        // 4. Enrollment, with one new key if another device holds this one.
        var replacedKey = false
        // The explicit `isolated` parameter (always `self`) doesn't change
        // where this runs: it already runs on this actor. Without it the
        // compiler's region check treats the local function as concurrent
        // and warns about the `var`s it shares with this method.
        func enrollForStart(_ isolation: isolated SiloDirectConnection) async -> SiloDirectEnrollment? {
            var tries = 0
            while true {
                tries += 1
                let answer = await enroll(publicKey: publicKey, context: context, renewal: false, timeLimit: remaining())
                guard isCurrent() else { return nil }
                switch answer {
                case .enrolled(let value):
                    enrolledContext = context
                    diagnostics.enrolled(
                        renewal: false,
                        leaseSeconds: max(0, Int(value.expiresAt.timeIntervalSince(environment.now()))),
                        publicNodeKey: publicKey, keyStored: key.stored)
                    return value
                case .nodeKeyConflict where !replacedKey:
                    replacedKey = true
                    guard let fresh = environment.keys.replace(owner),
                          let freshPublic = engine.publicNodeKey(privateKey: fresh.privateKey) else {
                        finishStart(.retryLater(.keyUnavailable, after: nil), context: context)
                        return nil
                    }
                    key = fresh
                    publicKey = freshPublic
                case .nodeKeyConflict:
                    finishStart(.retryLater(.nodeKeyConflict, after: nil), context: context)
                    return nil
                case .retry(let after, let named) where named && tries < 3 && after < remaining():
                    // The server said when to ask again, and it is soon.
                    do { try await environment.sleep(after) } catch { return nil }
                    guard isCurrent() else { return nil }
                case .retry(let after, let named):
                    finishStart(.retryLater(.enrollFailed, after: named ? after : nil), context: context)
                    return nil
                case .stop(let outcome):
                    finishStart(outcome, context: context)
                    return nil
                }
            }
        }

        // 5. The engine itself. A start the server refuses the ticket for
        // (another session of the account enrolled this device meanwhile)
        // enrolls again, once.
        var started: (session: any SiloDirectEngineSession, plan: SiloDirectPlan, expiresAt: Date)?
        var enrolledAgain = false
        while started == nil {
            guard let enrollment = await enrollForStart(self) else { return }
            // The enrollment's own coordination URL wins when it gives a
            // usable one.
            var enginePlan = plan
            if let named = SiloDirectEligibility.coordinationURL(enrollment.coordinationURL, route: context.route) {
                enginePlan = SiloDirectPlan(
                    protocolRevision: plan.protocolRevision, coordinationURL: named, apiNodeKey: plan.apiNodeKey,
                    tlsPin: plan.tlsPin, stunServers: plan.stunServers, ackDecimation: plan.ackDecimation,
                    receiveWindowMiB: plan.receiveWindowMiB, upstreamHost: plan.upstreamHost, basePath: plan.basePath)
            }
            let startTimeout = min(environment.timing.engineStartTimeout, max(1, remaining()))
            let config = SiloDirectEngineConfig(
                plan: enginePlan, ticket: enrollment.ticket, privateKey: key.privateKey,
                startTimeoutMs: Int(startTimeout * 1000))
            diagnostics.engineStarting(receiveWindowMiB: enginePlan.receiveWindowMiB)
            let result: Result<any SiloDirectEngineSession, SiloDirectEngineError> = await Self.blocking {
                do {
                    return .success(try engine.start(config))
                } catch let error as SiloDirectEngineError {
                    return .failure(error)
                } catch {
                    return .failure(SiloDirectEngineError(code: "internal", message: ""))
                }
            }
            switch result {
            case .success(let value):
                started = (value, enginePlan, enrollment.expiresAt)
            case .failure(let error):
                diagnostics.engineStartFailed(error)
                guard isCurrent() else { return }
                if error.isTicketRejection {
                    if !enrolledAgain, remaining() > 1, mayEnrollAfterTicketRejection(context: context) {
                        enrolledAgain = true
                        continue
                    }
                    finishStart(ticketRejectedOutcome(context: context), context: context)
                    return
                }
                finishStart(startFailureOutcome(error), context: context)
                return
            }
        }
        guard let started else { return }
        let session = started.session
        let enginePlan = started.plan
        guard isCurrent() else {
            // Stopped while the engine was starting: this one is nobody's.
            await stopSession(session, since: 0)
            return
        }

        let generation = Self.generations.withLock { value -> UInt64 in
            value &+= 1
            return value
        }
        let gateway = SiloDirectGateway(baseURL: session.baseURL, generation: generation)
        running = Running(
            context: context, plan: enginePlan, session: session, gateway: gateway, keyOwner: owner,
            publicKey: publicKey, keyStored: key.stored, expiresAt: started.expiresAt,
            lastCapabilityCheck: environment.now())
        live.withLock { $0 = Live(context: context, gateway: gateway, isReady: false, pathIsDirect: false) }
        diagnostics.engineGatewayUp(afterMs: Self.milliseconds(from: began, to: environment.now()))
        // The lease runs from now whether or not the path comes up.
        startRenewal(epoch: startEpoch)
        startNetworkWatch()

        // 6. A confirmed direct path, within what is left of the budget.
        let readyTimeout = Int32(max(1, remaining()) * 1000)
        let waitBegan = environment.now()
        let isReady = await Self.blocking { session.waitUntilReady(timeoutMs: readyTimeout) }
        guard isCurrent() else { return }
        // A wait that lasted far longer than it was given means the process
        // was suspended in the middle of it.
        let sleptThroughWait = environment.now().timeIntervalSince(waitBegan)
            > Double(readyTimeout) / 1000 + environment.timing.statusInterval * 3
        let status = await Self.blocking { session.status() }
        guard isCurrent() else { return }
        diagnostics.engineStatus(status)
        guard isReady, status.isDirect else {
            // Why not is in the session's events and counts, not in its last
            // error: a wait for the path that ran out is always the last
            // thing that went wrong, whatever caused it.
            let page = await Self.blocking { session.events(since: 0) }
            guard isCurrent() else { return }
            diagnostics.engineEvents(page.events)
            running?.lastEventSequence = page.lastSequence
            if status.isGatewayClosed {
                await restartEngine(reason: .gatewayClosed)
                return
            }
            switch Self.unreadyStartReason(status: status, events: page.events) {
            case _ where sleptThroughWait:
                // The probes ran out while the app was suspended, which says
                // nothing about the path. The next intent starts afresh.
                guard await stopEngine() else { return }
                finishStart(.hold(.startInterrupted, for: environment.timing.restartDelay), context: context)
            case .notReady:
                // Coordination worked and no direct path came up: the
                // networks between this device and the server don't allow it.
                await fail(.notReady)
            case .ticketRejected:
                guard await stopEngine() else { return }
                finishStart(ticketRejectedOutcome(context: context), context: context)
            case let reason:
                // The engine couldn't keep up with the coordination service,
                // so no path was ever tried. Not the path's failure.
                guard await stopEngine() else { return }
                finishStart(.retryLater(reason, after: nil), context: context)
            }
            return
        }
        startTask = nil
        startingContext = nil
        softFailures = 0
        running?.healthyTransportFailures = status.transportFailures
        running?.lastEventSequence = 0
        live.withLock { $0?.isReady = true; $0?.pathIsDirect = true }
        diagnostics.engineReady(afterMs: Self.milliseconds(from: began, to: environment.now()))
        setState(.ready, reason: nil)
        startStatusPolling(epoch: startEpoch)
        scheduleIdleCheck()
    }

    /// Why an engine that started never confirmed a direct path, from what
    /// its coordination did after the start: `.ticketRejected` when the
    /// server refused the ticket, `.coordinationFailed` when the engine
    /// names a coordination or signalling failure as the cause or its
    /// signalling never opened (a reverse proxy that doesn't upgrade
    /// WebSockets, say), and `.notReady` when coordination worked and the
    /// path still didn't come. Only the last is the path's fault.
    ///
    /// The engine's `cause` is believed first: it is the failure behind the
    /// missing path, cleared when what failed works again. Its last `error`
    /// can't be used alone, since a wait that ran out replaces it. The
    /// counts and events decide for an engine that reports no cause.
    static func unreadyStartReason(status: SiloDirectEngineStatus, events: [SiloDirectEngineEvent]) -> SiloDirectReason {
        func isCoordination(_ code: Int) -> Bool {
            code != SiloDirectEngineCode.stopped && SiloDirectEngineCode.coordination.contains(code)
        }
        if let cause = status.cause?.code ?? events.last(where: { $0.causeCode != nil })?.causeCode {
            if cause == SiloDirectEngineCode.ticketRejected { return .ticketRejected }
            if isCoordination(cause) { return .coordinationFailed }
        } else {
            if (status.counters["coordination.ticket_rejections"] ?? 0) > 0
                || status.error?.code == SiloDirectEngineCode.ticketRejected
                || events.contains(where: \.isTicketRejection) {
                return .ticketRejected
            }
            if let code = status.error?.code, isCoordination(code) { return .coordinationFailed }
        }
        // Peers find each other over the signalling stream. One that never
        // opened means no path was ever tried.
        if status.counters["coordination.signal.opens"] == 0 { return .coordinationFailed }
        return .notReady
    }

    enum StartOutcome: Error {
        /// The server or the address says no for now.
        case refused(SiloDirectReason)
        /// The engine or the path failed: a strike, then a pause.
        case failed(SiloDirectReason)
        /// Something that isn't the path's fault: wait and ask again, without
        /// a strike. `after` is the server's own wait when it named one.
        case retryLater(SiloDirectReason, after: TimeInterval?)
        /// A wait with its own length and its own cause (the device limit,
        /// tickets that keep being refused): no strike, nothing added to the
        /// soft back-off, and a return from the background doesn't end it.
        case hold(SiloDirectReason, for: TimeInterval)
        /// No more attempts this run.
        case disabled(SiloDirectReason)
        /// The account changed under the request.
        case identityChanged
    }

    /// Whether a failed engine start counts against the engine or the path,
    /// by the engine's own code for it. A start that couldn't reach or was
    /// turned away by the coordination service says nothing about either, so
    /// it waits instead.
    private func startFailureOutcome(_ error: SiloDirectEngineError) -> StartOutcome {
        if SiloDirectEngineCode.coordination.contains(error.number) { return .retryLater(.coordinationFailed, after: nil) }
        return .failed(.engineFailed)
    }

    func finishStart(_ outcome: StartOutcome, context: SiloDirectContext) {
        startTask = nil
        startingContext = nil
        if running == nil { active.withLock { $0 = false } }
        switch outcome {
        case .refused(let reason):
            let lifetime = reason == .serverUnsupported ? environment.timing.refusalLifetime * 6 : environment.timing.refusalLifetime
            refuse(reason, context: context, lifetime: lifetime)
        case .failed(let reason):
            strike(reason)
        case .retryLater(let reason, let after):
            softFailures += 1
            let timing = environment.timing
            // A coordination service that keeps failing costs an enrollment
            // and an engine start each time, so its wait grows further.
            let limit = reason == .coordinationFailed ? timing.coordinationBackoffLimit : timing.softBackoffLimit
            let backoff = min(timing.softBackoff * pow(2, Double(min(softFailures, 8) - 1)), limit)
            refuse(reason, context: context, lifetime: after ?? backoff)
        case .hold(let reason, let pause):
            refuse(reason, context: context, lifetime: pause, isHeld: true)
        case .disabled(let reason):
            setState(.disabledForRun(reason), reason: reason, isFailure: true)
        case .identityChanged:
            setState(.off, reason: .identityChanged)
        }
    }

    func refuse(_ reason: SiloDirectReason, context: SiloDirectContext, lifetime: TimeInterval, isHeld: Bool = false) {
        refusal = Refusal(
            context: context,
            until: lifetime.isFinite ? environment.now().addingTimeInterval(lifetime) : .distantFuture,
            isHeld: isHeld)
        setState(.ineligible(reason), reason: reason)
    }
}
