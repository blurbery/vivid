import Foundation
import Network

extension SiloDirectConnection {
    // MARK: - Stopping

    /// A failure of the path or the engine: the engine stops and direct
    /// connections pause, for longer each time, up to an hour.
    func fail(_ reason: SiloDirectReason) async {
        // The pause is in place before anything suspends, so an intent that
        // arrives while the engine is stopping finds it and starts nothing.
        live.withLock { $0 = nil }
        strike(reason)
        await stopEngine()
    }

    /// Counts one failure of the path or the engine and pauses: a minute,
    /// ten minutes, then an hour each time. Nothing here lasts until the app
    /// is relaunched.
    func strike(_ reason: SiloDirectReason) {
        fadeStrikes()
        failures += 1
        let cooldowns = environment.timing.cooldowns
        let pause = cooldowns[min(failures, cooldowns.count) - 1]
        let now = environment.now()
        lastStrike = (now, pause)
        let until = now.addingTimeInterval(pause)
        setState(.coolingDown(until: until, reason: reason), reason: reason, cooldown: Int(pause), isFailure: true)
        // The record says "cooling down" only while that is true.
        cooldownTask?.cancel()
        let sleep = environment.sleep
        cooldownTask = Task { [weak self] in
            do { try await sleep(pause) } catch { return }
            await self?.cooldownEnded(until: until)
        }
    }

    /// The pause is over and nothing has happened since: direct connections
    /// are simply off until the next intent to play.
    private func cooldownEnded(until: Date) {
        guard case .coolingDown(let end, let reason) = state, end == until else { return }
        cooldownTask = nil
        setState(.off, reason: reason)
    }

    /// Stops everything and, with `withdraw`, tells the server this device
    /// has left. Sign-out calls this without `withdraw`: Silo withdraws a
    /// login session's enrollments itself when the session ends, so signing
    /// out never waits on a second request.
    ///
    /// The withdrawal is sent when this run enrolled the device, and also
    /// when a node key for the signed-in account exists from an earlier run,
    /// since that enrollment may still be live. A device that never enrolled
    /// sends nothing.
    func stop(reason: SiloDirectReason, withdraw: Bool, signingOut: RefreshAccountIdentity? = nil) async {
        beginTeardown()
        defer { endTeardown() }
        restartTask?.cancel()
        restartTask = nil
        let hadActivity = running != nil || startTask != nil
        var withdrawContext = withdraw ? enrolledContext : nil
        var signedOutOwners: Set<String> = []
        var currentKeyOwner: SiloDirectKeyOwner?
        var cleanupContext: SiloDirectContext?
        if reason == .signOut, let account = signingOut {
            // The account sign-out authorised, whatever is current by now:
            // its keys go, and no other account's.
            cleanupContext = SiloDirectContext(identity: account, profileId: "", route: account.serverURL)
        } else if withdraw || reason == .signOut, environment.isSiloActive() {
            switch await environment.currentContext() {
            case .success(let context):
                cleanupContext = context
            case .failure:
                // Signing out from profile selection has no viewing profile,
                // but the account's keys still go.
                cleanupContext = reason == .signOut ? await environment.accountContext() : nil
            }
        }
        if let context = cleanupContext {
            if let enrolled = enrolledContext, enrolled != context {
                // That enrollment was another account's or address's. Its
                // withdrawal would be refused before it was sent, and it
                // lapses by itself; what counts now is the account in use.
                enrolledContext = nil
                withdrawContext = nil
            }
            // Worked out now, while the account is still signed in. The index
            // finds the account's keys however their owner was named when
            // they were made.
            let tags = await environment.accountTags(context)
            var owners = Set(SiloDirectKeyIndex.owners(in: environment.keyIndex.read(), accountTags: tags))
            currentKeyOwner = await environment.keyOwner(context)
            if let current = currentKeyOwner?.owner, environment.keys.has(current) {
                owners.insert(current)
            }
            if let running, running.context == context { owners.insert(running.keyOwner) }
            if withdraw, withdrawContext == nil, !owners.isEmpty,
               SiloDirectEligibility.addressRefusal(route: context.route) == nil {
                withdrawContext = context
            }
            if reason == .signOut {
                // The keys found must be the signed-out account's: if another
                // account took over on this server while they were looked up,
                // none are removed now (they stay indexed for the prune).
                if let account = signingOut, await environment.accountContext()?.identity != account {
                    signedOutOwners = []
                } else {
                    signedOutOwners = owners
                    // The current owner's key is deleted even when the
                    // Keychain couldn't confirm it exists: a key it can't
                    // read now may be readable at the next sign-in. Deleting
                    // a key that isn't there succeeds.
                    if let current = currentKeyOwner?.owner { signedOutOwners.insert(current) }
                }
            }
        }
        let stillOwner = await stopEngine()
        if !signedOutOwners.isEmpty {
            // Signing out removes the account's node keys from this device.
            var index = environment.keyIndex.read()
            for owner in signedOutOwners {
                if environment.keys.remove(owner) {
                    index[owner] = nil
                } else if index[owner] != nil {
                    // The Keychain wouldn't delete it: the entry stays,
                    // marked, so every prune and the next start try again,
                    // even while the signed-out account's card is listed.
                    index[owner]?.pendingRemoval = true
                } else if let tagged = currentKeyOwner, tagged.owner == owner {
                    // A key that never made it into the index gets an entry
                    // now, so it can be found and tried again.
                    index[owner] = .init(serverTag: tagged.serverTag, accountTag: tagged.accountTag, pendingRemoval: true)
                }
            }
            environment.keyIndex.write(index)
        }
        if reason == .signOut {
            // Ending the login session withdraws every enrollment it made or
            // renewed, on the server's side.
            enrolledContext = nil
        }
        if let context = withdrawContext {
            enrolledContext = nil
            // Best effort and bounded, so turning the switch off never waits
            // long on a server that doesn't answer. The lease lapses by
            // itself within ten minutes either way.
            let send = environment.withdraw
            let sleep = environment.sleep
            let limit = environment.timing.withdrawLimit
            let status = await withTaskGroup(of: Int?.self) { group -> Int? in
                group.addTask { (try? await send(context))?.statusCode }
                group.addTask {
                    try? await sleep(limit)
                    return nil
                }
                let first = await group.next() ?? nil
                group.cancelAll()
                return first
            }
            diagnostics.withdrawn(status: status)
        }
        // With nothing starting or running there was nothing to stop: a
        // state that says why direct isn't in use (the switch, the address,
        // a build without the engine) stays, and so does a pause.
        // The switch's own state is set by whoever turned it off.
        guard hadActivity, reason != .rowOff else { return }
        // A start that began while this stopped (or withdrew) owns the
        // state now: it is left as that start set it.
        guard stillOwner, running == nil, startTask == nil else { return }
        switch state {
        case .coolingDown, .disabledForRun:
            break
        default:
            setState(.off, reason: reason)
        }
    }

    /// Remembers whose key this is, so it can be found again.
    func recordKey(_ owner: SiloDirectKeyOwner) {
        var index = environment.keyIndex.read()
        let entry = SiloDirectKeyIndex.Entry(serverTag: owner.serverTag, accountTag: owner.accountTag)
        guard index[owner.owner] != entry else { return }
        index[owner.owner] = entry
        environment.keyIndex.write(index)
    }

    /// Removes the keys of accounts and servers that no longer exist on this
    /// device, such as a saved profile deleted without signing out.
    func pruneOrphanedKeys() async {
        let index = environment.keyIndex.read()
        guard !index.isEmpty else { return }
        let inUse = running?.keyOwner
        // A key signing out couldn't delete is tried again whatever the
        // registry says; the rest wait for a registry that can be trusted.
        let pending = index.filter { $0.value.pendingRemoval == true }.keys
        let live = await environment.liveAccounts()
        let candidates = live.map { SiloDirectKeyIndex.orphans(in: index, live: $0) } ?? Array(pending)
        let orphans = Set(candidates).filter { $0 != inUse }.sorted()
        guard !orphans.isEmpty else { return }
        var remaining = environment.keyIndex.read()
        for owner in orphans where environment.keys.remove(owner) {
            remaining[owner] = nil
        }
        environment.keyIndex.write(remaining)
    }

    private func beginTeardown() { teardownsInFlight += 1 }

    private func endTeardown() {
        teardownsInFlight -= 1
        guard teardownsInFlight == 0 else { return }
        let waiters = teardownWaiters
        teardownWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    func waitForTeardowns() async {
        while teardownsInFlight > 0 {
            await withCheckedContinuation { teardownWaiters.append($0) }
        }
    }

    /// Returns whether nothing newer took over while the native stop ran: a
    /// caller only records its own outcome then, so a start that began
    /// meanwhile (a profile switch and a new intent) keeps its state.
    @discardableResult
    func stopEngine() async -> Bool {
        epoch &+= 1
        let stoppingEpoch = epoch
        startTask?.cancel()
        startTask = nil
        startingContext = nil
        renewalTask?.cancel()
        renewalTask = nil
        renewalRetryDelay = nil
        renewing?.cancel()
        renewing = nil
        statusTask?.cancel()
        statusTask = nil
        idleTask?.cancel()
        idleTask = nil
        pathMonitor?.cancel()
        pathMonitor = nil
        networkChangeTask?.cancel()
        networkChangeTask = nil
        lastNetworkSignature = nil
        live.withLock { $0 = nil }
        active.withLock { $0 = false }
        guard let stopping = running else { return true }
        running = nil
        await stopSession(stopping.session, since: stopping.lastEventSequence)
        return epoch == stoppingEpoch && running == nil && startTask == nil
    }

    /// Stops one engine session. Stopping discards the session's events and
    /// counts, and they are what says why it is being stopped (a path that
    /// never came, a stream cut off, a refused ticket), so its status and
    /// unread events are read into diagnostics first, in the same hop.
    func stopSession(_ session: any SiloDirectEngineSession, since: UInt64) async {
        let (status, page) = await Self.blocking { () -> (SiloDirectEngineStatus, SiloDirectEngineEventPage) in
            let last = (session.status(), session.events(since: since))
            // Closes the gateway, so anything still reading through it fails
            // at once and the player's own recovery takes over.
            session.stop()
            return last
        }
        // Its events always go to the record. Its status and "stopped" only
        // when no newer engine has started meanwhile, so they never describe
        // that one.
        diagnostics.engineEvents(page.events)
        if let current = running, current.session !== session { return }
        diagnostics.engineStatus(status)
        diagnostics.engineStopped()
    }

    func setState(_ next: State, reason: SiloDirectReason?, cooldown: Int? = nil, isFailure: Bool = false) {
        state = next
        diagnostics.transition(to: next.token, reason: reason, failures: failures, cooldownSeconds: cooldown, isFailure: isFailure)
    }
}
