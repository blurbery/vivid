import Foundation

/// The exclusive lease for an identity switch, from its first cancellation
/// to the final defaults and `TokenStore` commit. Requests are refused while
/// one is held, so none can read a half-switched set of credentials.
struct HTTPIdentityTransitionLease: Hashable, Sendable {
    fileprivate let id: UUID
}

// MARK: - Identity transitions

extension HTTPClient {
    /// Cancels every in-flight request and refresh, and closes the gate until
    /// the pass finishes. The registry calls this before retargeting
    /// `TokenStore`, so an old server's answer can't land in the new server's
    /// slot. Passes queue behind each other, and the caller waits for its own.
    ///
    /// `keepingSiloPlaybackSessions` is only for a move to another address of
    /// the same server, with the same account and profile: a stream reopened
    /// there keeps its session, whose progress must go on counting up. The
    /// installation is still read again at the new address. Every other
    /// caller may be changing the identity, so the counts go.
    func cancelInFlightRequests(keepingSiloPlaybackSessions: Bool = false) async {
        requestDispatchRevision &+= 1
        let previous = cancellationTail?.task
        let flightID = UUID()
        let task = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            await self.performCancellationPass(keepingSiloPlaybackSessions: keepingSiloPlaybackSessions)
        }
        cancellationTail = CancellationFlight(id: flightID, task: task)
        await task.value
        if cancellationTail?.id == flightID { cancellationTail = nil }
        resumeRequestDispatchWaitersIfOpen()
    }

    /// Waits until the gate opens, for a caller that hasn't captured any
    /// identity yet (so waiting is safe). False when cancelled.
    func waitForRequestDispatchOpen() async -> Bool {
        guard !Task.isCancelled else { return false }
        guard isRequestDispatchBlocked else { return true }
        let waiterID = UUID()
        let opened = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                } else if !isRequestDispatchBlocked {
                    continuation.resume(returning: true)
                } else {
                    requestDispatchWaiters.append(RequestDispatchWaiter(id: waiterID, continuation: continuation))
                }
            }
        } onCancel: {
            Task { await self.cancelRequestDispatchWaiter(id: waiterID) }
        }
        return opened && !Task.isCancelled
    }

    /// Takes the exclusive lease for a whole server or account switch.
    /// Switches queue in order, and requests, refreshes and dispatch stay
    /// closed until the holder releases it. Nil when cancelled.
    func beginIdentityTransition() async -> HTTPIdentityTransitionLease? {
        guard !Task.isCancelled else { return nil }
        let lease = HTTPIdentityTransitionLease(id: UUID())
        guard activeIdentityTransitionLease != nil else {
            requestDispatchRevision &+= 1
            activeIdentityTransitionLease = lease
            if Task.isCancelled {
                endIdentityTransition(lease)
                return nil
            }
            return lease
        }
        let waiterID = UUID()
        let granted = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<HTTPIdentityTransitionLease?, Never>) in
                if Task.isCancelled {
                    continuation.resume(returning: nil)
                } else {
                    identityTransitionWaiters.append(IdentityTransitionWaiter(id: waiterID, lease: lease, continuation: continuation))
                }
            }
        } onCancel: {
            Task { await self.cancelIdentityTransitionWaiter(id: waiterID) }
        }
        guard let granted else { return nil }
        if Task.isCancelled {
            endIdentityTransition(granted)
            return nil
        }
        return granted
    }

    /// Releases the lease to the next waiting switch, or opens the gate.
    func endIdentityTransition(_ lease: HTTPIdentityTransitionLease) {
        guard activeIdentityTransitionLease == lease else { return }
        guard !identityTransitionWaiters.isEmpty else {
            activeIdentityTransitionLease = nil
            resumeRequestDispatchWaitersIfOpen()
            // The account, profile or address may be another one now. Silo's
            // direct connection belongs to the one it was started for; this
            // costs one lock when no engine is running.
            SiloDirectConnection.shared.identityTransitionEnded()
            return
        }
        let next = identityTransitionWaiters.removeFirst()
        activeIdentityTransitionLease = next.lease
        next.continuation.resume(returning: next.lease)
    }

    func isIdentityTransitionActive(_ lease: HTTPIdentityTransitionLease) -> Bool {
        activeIdentityTransitionLease == lease
    }

    func pendingIdentityTransitionCount() -> Int {
        identityTransitionWaiters.count
    }

    func pendingRequestDispatchWaiterCount() -> Int {
        requestDispatchWaiters.count
    }

    private func cancelIdentityTransitionWaiter(id: UUID) {
        guard let index = identityTransitionWaiters.firstIndex(where: { $0.id == id }) else { return }
        identityTransitionWaiters.remove(at: index).continuation.resume(returning: nil)
    }

    private func cancelRequestDispatchWaiter(id: UUID) {
        guard let index = requestDispatchWaiters.firstIndex(where: { $0.id == id }) else { return }
        requestDispatchWaiters.remove(at: index).continuation.resume(returning: false)
    }

    private func resumeRequestDispatchWaitersIfOpen() {
        guard !isRequestDispatchBlocked, !requestDispatchWaiters.isEmpty else { return }
        let waiters = requestDispatchWaiters
        requestDispatchWaiters.removeAll()
        for waiter in waiters { waiter.continuation.resume(returning: true) }
    }

    private func performCancellationPass(keepingSiloPlaybackSessions: Bool) async {
        siloCatalogWindows.removeAll()
        siloPlaybackInstallations.removeAll()
        if keepingSiloPlaybackSessions {
            for id in siloPlaybackSessions.keys { siloPlaybackSessions[id]?.installation = nil }
        } else {
            siloPlaybackSessions.removeAll()
        }
        if let cancellationPassBarrier { await cancellationPassBarrier() }
        inFlightRefreshes.values.forEach { $0.task.cancel() }
        inFlightRefreshes.removeAll()
        for (index, session) in [session, longWaitSession].enumerated() {
            await withCheckedContinuation { continuation in
                session.getAllTasks { tasks in
                    for task in tasks { task.cancel() }
                    continuation.resume()
                }
            }
            if let cancellationSessionBarrier { await cancellationSessionBarrier(index + 1) }
        }
    }

    private var isRequestDispatchBlocked: Bool {
        cancellationTail != nil || activeIdentityTransitionLease != nil
    }

    func captureRequestDispatchRevision() throws -> UInt64 {
        try ensureRequestDispatchAllowed(expectedRevision: requestDispatchRevision)
        return requestDispatchRevision
    }

    func ensureRequestDispatchAllowed(expectedRevision: UInt64) throws {
        guard !isRequestDispatchBlocked, requestDispatchRevision == expectedRevision else {
            throw HTTPError.requestIdentityChanged
        }
    }

    /// Whether the gate is still open at the revision a request captured.
    func isDispatchOpen(at revision: UInt64) -> Bool {
        !isRequestDispatchBlocked && requestDispatchRevision == revision
    }
}
