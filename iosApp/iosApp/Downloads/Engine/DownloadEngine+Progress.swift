import Foundation

extension DownloadStoreFile {
    /// A confirmed detail-page change clears the download's resume point too.
    /// An offline viewing still waiting to sync owns its position.
    mutating func applyWatchedChange(_ target: ItemDetailRequests.WatchedTarget, played: Bool) {
        let pending = Set(progressQueue.map(\.mediaItemId))
        let now = Date()
        for record in records.values {
            let id = record.leafMediaItemId
            guard !pending.contains(id), var saved = localProgress[id] else { continue }
            if let seriesId = target.seriesId {
                guard OfflineNextUp.seriesKey(record) == seriesId,
                      target.seasonNumber == nil || record.seasonNumber == target.seasonNumber else { continue }
            } else if id != target.contentId {
                continue
            }
            saved.position = 0
            saved.completed = played
            saved.updatedAt = now
            localProgress[id] = saved
        }
    }

    /// An event the server took stays queued while its watched mark is owed.
    func hasUnsentPosition(for mediaItemId: String) -> Bool {
        progressQueue.contains { $0.mediaItemId == mediaItemId && $0.positionSent != true }
    }

    /// Replace the position, but keep an unsent completion until the server accepts it.
    /// Returns whether the title became watched locally.
    /// `watchedAt` is when a viewing that waited for this file was watched. It
    /// keeps that time, and gives way to a later one still queued. One that
    /// finished the title then only marks it watched.
    @discardableResult
    mutating func recordOfflineProgress(mediaItemId: String, position: Double, duration: Double, completed: Bool,
                                        watchedAt: Date? = nil) -> Bool {
        guard !mediaItemId.isEmpty, position.isFinite, position >= 0 else { return false }
        if let watchedAt,
           let later = progressQueue.firstIndex(where: { $0.mediaItemId == mediaItemId && $0.updatedAt > watchedAt }) {
            return completed && finishBefore(later)
        }
        let now = watchedAt ?? Date()
        var entry = localProgress[mediaItemId]
            ?? SavedProgress(position: 0, duration: duration, completed: false, updatedAt: now)
        let newlyCompleted = completed && !entry.completed
        let previous = progressQueue.first { $0.mediaItemId == mediaItemId }
        let pending = previous?.requiresWatchedWrite(saved: entry) == true
        entry.position = position
        if duration.isFinite, duration > 0 { entry.duration = duration }
        entry.completed = entry.completed || completed
        entry.updatedAt = now
        localProgress[mediaItemId] = entry
        progressQueue.removeAll { $0.mediaItemId == mediaItemId }
        progressQueue.append(DownloadEngine.QueuedProgress(
            id: UUID(), mediaItemId: mediaItemId, position: position, duration: duration, updatedAt: now,
            attempts: 0, positionSent: nil, needsWatchedWrite: completed || pending,
            finishedThisViewing: completed,
            watchedWriteOwner: completed || !pending ? nil : previous?.watchedWriteID
        ))
        return newlyCompleted
    }

    /// Marks a queued viewing's title watched by an earlier one that finished
    /// it, leaving the queued position and time. Returns whether the title
    /// became watched locally.
    private mutating func finishBefore(_ index: Int) -> Bool {
        var queued = progressQueue[index]
        var entry = localProgress[queued.mediaItemId] ?? SavedProgress(
            position: queued.position, duration: queued.duration, completed: false, updatedAt: queued.updatedAt
        )
        if !queued.requiresWatchedWrite(saved: entry) {
            // A new event, so a sync already sending the old one can't settle it.
            queued.id = UUID()
            queued.needsWatchedWrite = true
            queued.watchedWriteOwner = nil
            progressQueue[index] = queued
        }
        let newlyCompleted = !entry.completed
        entry.completed = true
        localProgress[queued.mediaItemId] = entry
        return newlyCompleted
    }
}

extension DownloadEngine.QueuedProgress {
    fileprivate func requiresWatchedWrite(saved: SavedProgress?) -> Bool {
        positionSent == true || (needsWatchedWrite ?? (saved?.completed == true))
    }

    /// Whether the server took the watched mark this stop carried, leaving
    /// only the position to send.
    fileprivate var isWatchedWriteSent: Bool { needsWatchedWrite == false && watchedWriteOwner != nil }

    /// This finish, with a newer place the server has as the viewing that
    /// came after it.
    fileprivate func finishedBefore(_ place: ProgressPullItem) -> Self {
        var event = self
        event.position = place.positionSeconds
        event.updatedAt = place.updatedAt ?? updatedAt
        event.positionSent = nil
        event.needsWatchedWrite = true
        event.finishedThisViewing = false
        event.earlierFinish = watchedMarkDate
        return event
    }

    /// Whether this stop, which owes a watched mark, is from a viewing after
    /// the one that finished the title. Vivid 1.0.3 and older didn't say, so
    /// theirs counts only in the title's first half, never near its credits.
    fileprivate var startedAgain: Bool {
        finishedThisViewing.map { !$0 } ?? (position < duration / 2)
    }

    /// The time MDBList, Simkl and Trakt get for the watched mark this stop
    /// owes: when its viewing ended, and never later than now, in case the
    /// device's clock was ahead. A finish carried over from an earlier viewing
    /// didn't keep its own time, so that one is dated now.
    var watchedMarkDate: Date {
        let now = Date()
        if let earlierFinish { return min(earlierFinish, now) }
        return finishedThisViewing == true ? min(updatedAt, now) : now
    }
}

extension DownloadManager {
    /// `scope` is the one the download was opened in. A viewing that ends
    /// after a switch is saved to that profile's own file.
    func recordOfflineProgress(mediaItemId: String, position: Double, duration: Double, completed: Bool,
                               scope: DownloadScope? = nil) {
        guard !mediaItemId.isEmpty, position.isFinite, position >= 0 else { return }
        if let scope, scope != loadedScope {
            let watchedAt = Date()
            Task {
                await changeState(of: scope) { state in
                    state.recordOfflineProgress(
                        mediaItemId: mediaItemId, position: position, duration: duration, completed: completed,
                        watchedAt: watchedAt
                    )
                }
            }
            return
        }
        let newlyCompleted = file.recordOfflineProgress(
            mediaItemId: mediaItemId, position: position, duration: duration, completed: completed
        )
        persist()
        if newlyCompleted { noteWatchedStateChanged() }
    }

    // MARK: Flushing

    /// Sends queued offline progress. A call while one is sending asks for
    /// one more pass afterwards.
    func flushProgressQueue() async {
        guard !file.progressQueue.isEmpty else { return }
        guard !flushingProgress else {
            flushProgressAgain = true
            return
        }
        flushingProgress = true
        flushProgressAgain = false
        let generation = self.generation
        await sendProgressQueue(generation: generation)
        flushingProgress = false
        if generation != self.generation, currentScope != nil {
            // The scope switched: flush the new one once it's loaded.
            flushProgressAgain = false
            Task { if await self.activateScopeIfNeeded() { await self.flushProgressQueue() } }
        } else if flushProgressAgain {
            flushProgressAgain = false
            // Waited for, so a watch history isn't read before it has ended.
            await flushProgressQueue()
        }
    }

    private func sendProgressQueue(generation: UInt64) async {
        // Only under this scope's own sign-in and profile. Mid-switch it stays
        // queued for the scope's next flush.
        guard let identity = await scopeIdentity(), generation == self.generation else { return }
        let batch = file.progressQueue
        let completed = DownloadEngine.ProgressRules.watchedWrites(batch, local: file.localProgress)
        await Self.sendProgressQueue(
            batch, completed: completed, isCurrent: { generation == self.generation },
            readQueue: { self.file.progressQueue },
            saveQueue: { self.file.progressQueue = $0; self.persist() },
            confirmSaved: { try await self.checkedSave(self.file) },
            serverPlaces: { try await VividAPI.shared.serverPlaces(for: $0, auth: identity) },
            keepPlaces: { self.takeServerPlaces($0) },
            watchedOnServer: { try await VividAPI.shared.watchedOnServer($0, auth: identity) },
            finishEarlier: { try await VividAPI.shared.finishEarlier($0, auth: identity) },
            noteWatched: { try await VividAPI.shared.noteServerHasWatch(contentId: $0, watchedAt: $1, expectedAuth: identity) },
            markWatched: { try await VividAPI.shared.setWatched(contentId: $0, played: true, watchedAt: $1, expectedAuth: identity) },
            sendPositions: { try await VividAPI.shared.syncProgressBatch(items: $0, auth: identity) }
        )
    }

    /// The server had these from another device since, so what waited here
    /// was dropped. Kept with that, or a copy played before the next read
    /// would start at the older place and send it as the newest.
    func takeServerPlaces(_ places: [ProgressPullItem]) {
        let updates = DownloadEngine.ProgressRules.currentStateUpdates(
            places, local: file.localProgress, pending: Set(file.progressQueue.map(\.mediaItemId)), now: Date()
        )
        guard !updates.isEmpty else { return }
        file.localProgress.merge(updates) { _, server in server }
        persist()
    }

    static func sendProgressQueue(
        _ batch: [DownloadEngine.QueuedProgress], completed: Set<String>,
        isCurrent: @MainActor () -> Bool,
        readQueue: @MainActor () -> [DownloadEngine.QueuedProgress],
        saveQueue: @MainActor ([DownloadEngine.QueuedProgress]) -> Void,
        confirmSaved: @MainActor () async throws -> Void = {},
        serverPlaces: @MainActor ([DownloadEngine.QueuedProgress]) async throws -> [ProgressPullItem] = { _ in [] },
        keepPlaces: @MainActor ([ProgressPullItem]) -> Void = { _ in },
        watchedOnServer: @MainActor ([DownloadEngine.QueuedProgress]) async throws -> Set<String> = { _ in [] },
        finishEarlier: @MainActor ([DownloadEngine.QueuedProgress]) async throws -> DownloadEngine.EarlierFinishes = { _ in .init() },
        noteWatched: @MainActor (String, Date) async throws -> Void = { _, _ in },
        markWatched: @MainActor (String, Date) async throws -> Void,
        sendPositions: @MainActor ([SyncProgressItem]) async throws -> [SyncProgressResult]
    ) async {
        // Emby and Jellyfin take a stop as happening now, so one that would
        // replace a newer place from another device isn't sent. When the
        // server can't say, the queue waits for the next flush.
        let places: [ProgressPullItem]
        do {
            places = try await serverPlaces(batch)
        } catch {
            return
        }
        guard isCurrent() else { return }
        let newer = DownloadEngine.ProgressRules.newerPlaces(places, than: batch)
        var batch = batch
        // Watched on the server since, so nothing is left to send.
        var finishedSince = Set<String>()
        // The server has the newer place, so the queued one counts as sent.
        var overtaken = Set<String>()
        for (index, event) in batch.enumerated() {
            guard let place = newer[event.mediaItemId] else { continue }
            guard completed.contains(event.mediaItemId), !place.completed else {
                overtaken.insert(event.mediaItemId)
                if place.completed { finishedSince.insert(event.mediaItemId) }
                continue
            }
            // The mark is still owed and clears the server's position, so
            // the newer place goes back after it. On disk first, so a sync
            // cut off between the two still puts it back.
            batch[index] = event.finishedBefore(place)
            var queue = readQueue()
            if let queued = queue.firstIndex(where: { $0.id == event.id }) {
                queue[queued] = batch[index]
                saveQueue(queue)
            }
        }
        // One from an earlier flush counts too: that flush may have stopped
        // here because it couldn't be saved.
        if batch.contains(where: { $0.earlierFinish != nil && completed.contains($0.mediaItemId) }) {
            do { try await confirmSaved() } catch { return }
            guard isCurrent() else { return }
        }
        // Marking watched can reset the server's position. Settle an earlier
        // viewing first, including legacy events whose viewing is unknown.
        var blocked = Set<String>()
        var remaining = completed
        let earlier = batch.filter {
            $0.finishedThisViewing != true && $0.positionSent != true && completed.contains($0.mediaItemId)
                && !overtaken.contains($0.mediaItemId)
        }
        // A mark can also clear a newer position from another device, so one
        // the server doesn't need isn't sent. When it can't say, the event
        // waits whole for the next flush: nothing is cleared and nothing lost.
        var settled = Set<String>()
        if !earlier.isEmpty {
            do {
                settled = try await watchedOnServer(earlier)
            } catch {
                blocked = Set(earlier.map(\.mediaItemId))
            }
        }
        // A mark is dated when it's sent, so the stop of a title started
        // again since would be older than it and be ignored. The finish goes
        // with a time before that stop instead, where the server takes one.
        let restarted = earlier.filter {
            $0.startedAgain && !settled.contains($0.mediaItemId) && !blocked.contains($0.mediaItemId)
        }
        if !restarted.isEmpty {
            guard isCurrent() else { return }
            do {
                let finishes = try await finishEarlier(restarted)
                settled.formUnion(finishes.settled)
                blocked.formUnion(finishes.waiting)
            } catch {
                blocked.formUnion(restarted.map(\.mediaItemId))
            }
        }
        for event in earlier where !blocked.contains(event.mediaItemId) {
            guard isCurrent() else { return }
            do {
                if settled.contains(event.mediaItemId) {
                    try await noteWatched(event.mediaItemId, event.watchedMarkDate)
                } else {
                    try await markWatched(event.mediaItemId, event.watchedMarkDate)
                }
            } catch {
                blocked.insert(event.mediaItemId)
                continue
            }
            guard isCurrent() else { return }
            remaining.remove(event.mediaItemId)
            // Save this acknowledgement before attempting the newer stop.
            // A replacement may already owe one for another viewing.
            var queue = readQueue()
            if let index = queue.firstIndex(where: { $0.mediaItemId == event.mediaItemId }),
               queue[index].watchedWriteID == event.watchedWriteID {
                queue[index].needsWatchedWrite = false
                queue[index].watchedWriteOwner = event.watchedWriteID
                saveQueue(queue)
            }
        }
        guard isCurrent() else { return }
        batch.removeAll { blocked.contains($0.mediaItemId) }
        guard !batch.isEmpty else { return }
        // Emby and Jellyfin turn each into a stop report, so an acknowledged
        // position is never sent again.
        let items = batch.filter { $0.positionSent != true && !overtaken.contains($0.mediaItemId) }.map {
            SyncProgressItem(mediaItemId: $0.mediaItemId, position: $0.position, duration: $0.duration,
                             forceOverwrite: false, updatedAt: $0.updatedAt)
        }
        var results = overtaken.map { SyncProgressResult(mediaItemId: $0, status: "ok", error: nil) }
        do {
            if !items.isEmpty { results += try await sendPositions(items) }
        } catch {
            return
        }
        guard isCurrent() else { return }
        var resultsById: [String: SyncProgressResult] = [:]
        for result in results where resultsById[result.mediaItemId] == nil { resultsById[result.mediaItemId] = result }
        let acknowledged = Set(batch.filter { $0.positionSent == true || resultsById[$0.mediaItemId]?.isOK == true }.map(\.mediaItemId))
        // Position sync alone can't say the credits were reached. It can have
        // finished the title though, so what the server has is read after it.
        var watchedFailed: Set<String> = []
        let owed = batch.filter { remaining.contains($0.mediaItemId) && acknowledged.contains($0.mediaItemId) }
        settled = []
        if !owed.isEmpty {
            do {
                settled = try await watchedOnServer(owed)
            } catch {
                watchedFailed = Set(owed.map(\.mediaItemId))
            }
            settled.formUnion(finishedSince)
        }
        for event in owed.sorted(by: { $0.mediaItemId < $1.mediaItemId }) where !watchedFailed.contains(event.mediaItemId) {
            let id = event.mediaItemId
            guard isCurrent() else { return }
            do {
                if settled.contains(id) {
                    try await noteWatched(id, event.watchedMarkDate)
                } else {
                    try await markWatched(id, event.watchedMarkDate)
                }
            } catch {
                watchedFailed.insert(id)
            }
        }
        guard isCurrent() else { return }
        saveQueue(DownloadEngine.ProgressRules.queueAfterFlush(
            readQueue(), sent: batch, results: resultsById, watchedFailed: watchedFailed,
            completed: remaining, retryLimit: 4
        ))
        keepPlaces(overtaken.compactMap { newer[$0] })
    }

    // MARK: After an outage

    /// Viewing queued while the network or the server was away is sent now
    /// rather than at the next foreground. A connection that comes and goes
    /// starts the wait again, so it sends once, when it has settled.
    func connectionReturned() {
        progressAfterOutage?.cancel()
        let settled = ContinuousClock.now + progressAfterOutageWaits.settle
        let due = lastProgressAfterOutage.map { max(settled, $0 + progressAfterOutageWaits.spacing) } ?? settled
        progressAfterOutage = Task { @MainActor [weak self] in
            try? await Task.sleep(until: due, clock: .continuous)
            guard !Task.isCancelled else { return }
            await self?.sendProgressNowConnected()
        }
    }

    private func sendProgressNowConnected() async {
        progressAfterOutage = nil
        // Away again: its return asks again.
        guard isServerReachable() else { return }
        // An open download's progress waits for the player to close, so a
        // finish isn't marked watched twice on a server that counts each mark.
        owesProgressAfterPlayback = !playbackHolds.isEmpty
        guard playbackHolds.isEmpty, loadedScope != nil, downloadsEnabled, !serverLostDownloads,
              !file.progressQueue.isEmpty || file.owesPlaces == true else { return }
        // A history being read may have been taken before this send, and
        // only what's still queued keeps its place over it.
        guard !pullingProgress, !flushingProgress, progressAfterOutageSend == nil else {
            connectionReturned()
            return
        }
        lastProgressAfterOutage = .now
        let generation = self.generation
        if !file.progressQueue.isEmpty {
            let before = file.progressQueue
            let send = Task { await sendProgressAfterOutage(self) }
            progressAfterOutageSend = send
            await send.value
            progressAfterOutageSend = nil
            guard generation == self.generation else { return }
            // Its position taken, or the watched mark it still owed.
            let isSettled = before.contains { event in
                guard let left = file.progressQueue.first(where: { $0.mediaItemId == event.mediaItemId }) else { return true }
                return event.positionSent != true && left.positionSent == true
            }
            if isSettled {
                file.owesPlaces = true
                // One left half read is from before the send, and nothing
                // queued keeps the newer place over it any more.
                file.progressBootstrap = nil
                persist()
            }
        }
        guard file.owesPlaces == true else { return }
        // Another device can have gone further meanwhile. The server then
        // keeps its place and the queued one is dropped, so the downloaded
        // copy takes the server's, as after a foreground sync. When it can't
        // be read now, the next reconnect tries again, after a relaunch too.
        await readPlacesAfterOutage(self)
        guard generation == self.generation else { return }
        refreshOpenTitlePages()
    }

    /// Offline viewing the server hasn't been asked to take yet. One it has
    /// turned down doesn't count, so it can't ask for refreshes for ever.
    var hasUnsentViewing: Bool { file.progressQueue.contains { $0.attempts == 0 } }

    // MARK: Pulling

    /// Brings watch progress from the server into the local entries. Errors
    /// end it quietly; it runs again on the next foreground.
    func pullProgress() async {
        // Read any sooner, the server's place could be from before the send.
        await progressAfterOutageSend?.value
        guard !pullingProgress else { return }
        pullingProgress = true
        let generation = self.generation
        do {
            if try await performPull(), generation == self.generation, file.owesPlaces != nil {
                file.owesPlaces = nil
                persist()
            }
        } catch {
            DownloadEngine.log.debug("Downloads progress pull ended: \(error.localizedDescription, privacy: .private)")
        }
        pullingProgress = false
        if generation != self.generation, currentScope != nil {
            Task { if await self.activateScopeIfNeeded() { await self.pullProgress() } }
        }
    }

    /// False when the server's places weren't read, though nothing went wrong.
    private func performPull() async throws -> Bool {
        // Only under this scope's own sign-in and profile, so another
        // profile's progress never lands in this scope.
        let generation = self.generation
        guard let identity = await scopeIdentity(), generation == self.generation else { return false }
        let provider = MediaServerProvider.forServerID(identity.account.serverId)
        if provider == .silo {
            let server = identity.account.serverURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if let url = URL(string: server + "/api/v1/progress"),
               try await SiloAPIDiscovery.shared.usesV2(for: url, session: .shared) {
                guard generation == self.generation else { return false }
                // The snapshot is the profile's whole history, which only
                // downloads use.
                guard !file.hasNoUseForHistory else {
                    if file.forgetHistory() { persist() }
                    return true
                }
                return try await pullSiloSnapshot(identity)
            }
            // Leaving the profile and coming back during that wait makes the
            // identity valid again before its own list is back in memory.
            guard generation == self.generation else { return false }
        } else if DownloadEngine.ProgressRules.readsCurrentState(provider) {
            try await pullCurrentState(identity)
            return true
        }
        try await pullChangeFeed(identity)
        return true
    }

    /// A profile's first download asks Silo for its place and watched state,
    /// which aren't read while there are no downloads.
    func pullHistoryForFirstDownload() {
        guard scopeProvider == .silo, !file.records.isEmpty else { return }
        Task { await pullProgress() }
    }

    /// Silo's v1 change feed since the stored cursor.
    private func pullChangeFeed(_ identity: CapturedOrdinaryRequestAuth) async throws {
        let generation = self.generation
        let response = try await VividAPI.shared.pullProgressDeltas(since: file.progressCursor, auth: identity)
        guard generation == self.generation else { return }
        var state = file
        for item in response.progress {
            let serverTime = item.updatedAt ?? Date()
            var entry = state.localProgress[item.mediaItemId] ?? SavedProgress(
                position: item.positionSeconds, duration: item.durationSeconds, completed: item.completed,
                updatedAt: serverTime
            )
            guard serverTime >= entry.updatedAt else { continue }
            entry.position = item.positionSeconds
            if item.durationSeconds > 0 { entry.duration = item.durationSeconds }
            entry.completed = entry.completed || item.completed
            entry.updatedAt = serverTime
            state.localProgress[item.mediaItemId] = entry
        }
        if let next = response.nextCursor, !next.isEmpty { state.progressCursor = next }
        file = state
        persist()
    }

    /// Emby and Jellyfin: the current state of every downloaded item.
    private func pullCurrentState(_ identity: CapturedOrdinaryRequestAuth) async throws {
        let ids = Set(file.records.values.map(\.leafMediaItemId)).sorted()
        guard !ids.isEmpty else { return }
        let generation = self.generation
        // One sent while this was being read may be missing from it.
        let queued = Set(file.progressQueue.map(\.mediaItemId))
        let items = try await VividAPI.shared.currentProgress(mediaItemIds: ids, auth: identity)
        guard generation == self.generation else { return }
        let updates = DownloadEngine.ProgressRules.currentStateUpdates(
            items, local: file.localProgress, pending: queued.union(file.progressQueue.map(\.mediaItemId)), now: Date()
        )
        guard !updates.isEmpty else { return }
        var state = file
        state.localProgress.merge(updates) { _, server in server }
        file = state
        persist()
    }

    /// The Downloads page's refresh of watched state (Emby and Jellyfin).
    func refreshWatchedState() async {
        guard downloadsEnabled, let scope = currentScope,
              DownloadEngine.ProgressRules.readsCurrentState(MediaServerProvider.forServerID(scope.serverId)) else { return }
        await pullProgress()
    }

    // MARK: Silo progress snapshot

    /// Replaces local progress with Silo's full snapshot, page by page. The
    /// stage is saved as it grows, so an interrupted pull resumes. Each save
    /// writes every row so far again, so pages wait for one until
    /// `saveInterval` has passed. Tests pass their own client and sign-in.
    /// False when Silo can't give one now.
    @discardableResult
    func pullSiloSnapshot(_ identity: CapturedOrdinaryRequestAuth, http: HTTPClient = .shared,
                          tokens: TokenStore = .shared, saveInterval: Duration = .seconds(5)) async throws -> Bool {
        guard let scope = currentScope else { return false }
        let generation = self.generation
        func stillCurrent() async -> Bool {
            guard generation == self.generation, identity.account.serverId == scope.serverId,
                  identity.profileId == scope.profileId else { return false }
            return await tokens.currentOrdinaryRequestAuth(matchingIdentityOf: identity) != nil
        }
        let capabilitiesPath = "/api/v2/sync/progress/capabilities"

        let capabilities: DownloadEngine.SnapshotCapabilities = try await http.get(capabilitiesPath, expectedAuth: identity)
        guard await stillCurrent(), capabilities.state == "available", capabilities.allowed,
              capabilities.mode == "full_replace", !capabilities.incremental,
              let installationId = capabilities.installationId, let serverGeneration = capabilities.generation else { return false }

        let user: AuthUser = try await http.get("/api/v1/auth/me", expectedAuth: identity)
        let accountId = String(user.id)
        guard await stillCurrent() else { throw HTTPError.requestIdentityChanged }

        var stage = file.progressBootstrap
        if let saved = stage, saved.installationId != installationId || saved.generation != serverGeneration
            || saved.accountId != accountId || saved.profileId != scope.profileId
            || Date().timeIntervalSince(saved.createdAt) > 900 {
            stage = nil
        }
        if stage == nil {
            stage = DownloadEngine.SnapshotStage(
                requestId: UUID().uuidString, createdAt: Date(), installationId: installationId, accountId: accountId,
                profileId: scope.profileId, generation: serverGeneration, page: nil, items: [:]
            )
        }
        file.progressBootstrap = stage
        // Saved before asking for anything, so a retry reuses the request id.
        try await checkedSave(file)
        guard await stillCurrent(), file.progressBootstrap != nil else { throw HTTPError.requestIdentityChanged }

        var pagesWait = false
        var savedAt = ContinuousClock.now
        do {
            var seenCursors: Set<String> = []
            var pages = 0
            while true {
                guard var stage = file.progressBootstrap else { throw HTTPError.requestIdentityChanged }
                if stage.page?.complete == true { break }
                try Task.checkCancellation()
                pages += 1
                guard pages <= 2_000 else { throw HTTPError.invalidResponse }
                let page: DownloadEngine.SnapshotPage
                if let previous = stage.page {
                    guard previous.expiresAt > Date(), let cursor = previous.page.nextCursor, !cursor.isEmpty,
                          !seenCursors.contains(cursor) else { throw HTTPError.invalidResponse }
                    seenCursors.insert(cursor)
                    page = try await http.get(
                        "/api/v2/sync/progress/snapshots/\(previous.snapshotId)", query: ["cursor": cursor], expectedAuth: identity
                    )
                    guard page.snapshotId == previous.snapshotId, page.itemCount == previous.itemCount,
                          page.capturedAt == previous.capturedAt else { throw HTTPError.invalidResponse }
                } else {
                    page = try await http.post(
                        "/api/v2/sync/progress/snapshots",
                        body: DownloadEngine.SnapshotRequest(requestId: stage.requestId, limit: 200),
                        timeout: .extended, expectedAuth: identity
                    )
                }
                guard await stillCurrent(), page.installationId == stage.installationId,
                      page.generation == stage.generation, page.accountId == stage.accountId,
                      page.profileId == stage.profileId, page.mode == "full_replace", page.expiresAt > Date(),
                      page.itemCount <= 100_000, page.complete != page.page.hasMore else { throw HTTPError.invalidResponse }
                for item in page.items {
                    guard stage.items[item.mediaItemId] == nil else { throw HTTPError.invalidResponse }
                    stage.items[item.mediaItemId] = item
                }
                guard stage.items.count <= page.itemCount else { throw HTTPError.invalidResponse }
                stage.page = page
                file.progressBootstrap = stage
                if !page.complete, savedAt.duration(to: .now) >= saveInterval {
                    try await checkedSave(file)
                    pagesWait = false
                    savedAt = .now
                } else {
                    pagesWait = true
                    // Leaving the profile or the app saves them.
                    hasUnsavedProgress = true
                }
                guard await stillCurrent() else { throw HTTPError.requestIdentityChanged }
            }

            guard let stage = file.progressBootstrap, let last = stage.page, last.complete, !last.page.hasMore,
                  let token = last.completionToken, !token.isEmpty,
                  stage.items.count == last.itemCount else { throw HTTPError.invalidResponse }
            let again: DownloadEngine.SnapshotCapabilities = try await http.get(capabilitiesPath, expectedAuth: identity)
            guard await stillCurrent(), again.state == "available", again.allowed,
                  again.installationId == stage.installationId, again.generation == stage.generation else {
                throw HTTPError.requestIdentityChanged
            }
            var replacement = stage.items.mapValues { item in
                SavedProgress(position: item.positionSeconds, duration: item.durationSeconds, completed: item.completed,
                              updatedAt: item.updatedAt ?? last.capturedAt)
            }
            // Unsent local events stay authoritative until acknowledged.
            for queued in file.progressQueue {
                if let local = file.localProgress[queued.mediaItemId] { replacement[queued.mediaItemId] = local }
            }
            guard last.expiresAt > Date() else { throw HTTPError.invalidResponse }
            var copy = file
            copy.localProgress = replacement
            copy.progressCursor = nil
            copy.progressBootstrap = nil
            // Leaving now mustn't save the old history over this one, even
            // when an earlier pull or a transfer left something to save. It
            // waits again if this save fails.
            pagesWait = pagesWait || hasUnsavedProgress
            hasUnsavedProgress = false
            try await checkedSave(copy)
            pagesWait = false
            guard await stillCurrent() else { throw HTTPError.requestIdentityChanged }
            for queued in file.progressQueue {
                if let local = file.localProgress[queued.mediaItemId] { replacement[queued.mediaItemId] = local }
            }
            var state = file
            state.localProgress = replacement
            state.progressCursor = nil
            state.progressBootstrap = nil
            file = state
            persist()
            return true
        } catch {
            if let status = (error as? HTTPError)?.statusCode, [404, 409, 413].contains(status), await stillCurrent() {
                file.progressBootstrap = nil
                try? await checkedSave(file)
            } else if pagesWait, generation == self.generation {
                hasUnsavedProgress = true
                try? await checkedSave(file)
            }
            throw error
        }
    }
}

extension DownloadStoreFile {
    /// Nothing is downloaded and no offline viewing waits to be sent.
    var hasNoUseForHistory: Bool { records.isEmpty && progressQueue.isEmpty }

    /// Drops the server's history from the file. It's no longer kept current,
    /// and an old watched mark could delete an episode downloaded again.
    /// False when there was none.
    mutating func forgetHistory() -> Bool {
        guard !localProgress.isEmpty || progressBootstrap != nil else { return false }
        localProgress = [:]
        progressBootstrap = nil
        progressCursor = nil
        return true
    }
}

extension DownloadEngine {
    struct SnapshotCapabilities: Decodable, Sendable {
        let state: String
        let allowed: Bool
        let mode: String
        let incremental: Bool
        let installationId: String?
        let generation: SnapshotGeneration?
    }

    /// What came of finishes sent for titles started again since.
    struct EarlierFinishes: Sendable {
        /// The server has the title watched, without a mark.
        var settled = Set<String>()
        /// The server couldn't say, so the title waits for the next flush.
        var waiting = Set<String>()
    }

    /// One page of Silo v2's progress list, newest change first.
    struct ProgressListPage: Decodable, Sendable {
        let items: [ProgressPullItem]
        let page: SnapshotPage.Paging?
    }

    struct SnapshotRequest: Encodable, Sendable {
        let requestId: String
        let limit: Int
    }

    /// Pure rules for offline progress, kept apart so they can be checked
    /// without a server.
    enum ProgressRules {
        /// Emby and Jellyfin read the current state of downloaded items; Silo
        /// keeps its change feed or snapshot.
        static func readsCurrentState(_ provider: MediaServerProvider) -> Bool {
            provider == .emby || provider == .jellyfin
        }

        /// The local entries the server's current progress replaces. Items
        /// with an unsent local event, items never started anywhere and
        /// items that match are left alone; watching can be undone.
        static func currentStateUpdates(_ items: [ProgressPullItem], local: [String: SavedProgress],
                                        pending: Set<String>, now: Date) -> [String: SavedProgress] {
            var updates: [String: SavedProgress] = [:]
            for item in items {
                guard !pending.contains(item.mediaItemId) else { continue }
                let existing = local[item.mediaItemId]
                if existing == nil, !item.completed, item.positionSeconds <= 0 { continue }
                let duration = item.durationSeconds > 0 ? item.durationSeconds : (existing?.duration ?? 0)
                if let existing, existing.position == item.positionSeconds, existing.duration == duration,
                   existing.completed == item.completed { continue }
                updates[item.mediaItemId] = SavedProgress(
                    position: item.positionSeconds, duration: duration, completed: item.completed, updatedAt: now
                )
            }
            return updates
        }

        /// Only legacy events infer completion from the title's history.
        static func watchedWrites(_ batch: [QueuedProgress], local: [String: SavedProgress]) -> Set<String> {
            Set(batch.compactMap { event in
                let completed = event.requiresWatchedWrite(saved: local[event.mediaItemId])
                return completed ? event.mediaItemId : nil
            })
        }

        /// The titles that owe a watched mark Silo doesn't need: it has them
        /// completed, with no position or one newer than the event. Silo takes
        /// a mark on a completed title with a position as a rewatch being
        /// finished, so it adds a play and clears the position. A position
        /// that isn't newer is this event's own, from a rewatch that reached
        /// only the credits, and still needs its mark.
        static func watchedOnServer(_ owed: [QueuedProgress], completed: [ProgressPullItem]) -> Set<String> {
            let rows = Dictionary(completed.map { ($0.mediaItemId, $0) }, uniquingKeysWith: { newest, _ in newest })
            return Set(owed.compactMap { event in
                guard let row = rows[event.mediaItemId], row.completed,
                      row.positionSeconds <= 0 || (row.updatedAt ?? .distantPast) > event.updatedAt else { return nil }
                return event.mediaItemId
            })
        }

        /// How much later the server's date has to be to count as newer. Its
        /// clock and the device's can differ a little.
        static let clockAllowance: TimeInterval = 60

        /// The server's places that queued viewings mustn't replace, by item:
        /// played clearly later, and further on or finished. A place that's
        /// later but no further on doesn't count for a viewing that stopped
        /// partway, so a server clock that runs fast can't cost the device's
        /// newer progress. One without a date never counts.
        static func newerPlaces(_ places: [ProgressPullItem], than queue: [QueuedProgress]) -> [String: ProgressPullItem] {
            let rows = Dictionary(places.map { ($0.mediaItemId, $0) }, uniquingKeysWith: { first, _ in first })
            return rows.filter { id, place in
                guard let event = queue.first(where: { $0.mediaItemId == id }), let playedAt = place.updatedAt,
                      playedAt > event.updatedAt.addingTimeInterval(clockAllowance) else { return false }
                // A watched title with no place can be this event's own mark,
                // even one whose answer never arrived.
                if place.positionSeconds <= 0 {
                    return place.completed && !event.isWatchedWriteSent && event.earlierFinish == nil
                }
                // This event's own stop, sent earlier without its answer
                // being saved, leaves the server where the event is.
                if abs(place.positionSeconds - event.position) < 5 { return false }
                return event.finishedThisViewing == true || place.positionSeconds > event.position
            }
        }

        /// The queue after a flush. A replacement keeps its newer position
        /// but no longer owes a watched write just acknowledged for the item.
        /// An acknowledged entry leaves
        /// unless marking it watched failed; a rejected one gets another try
        /// until the limit, except a completed item, which is never dropped.
        /// A failure the server calls temporary isn't an attempt: the entry
        /// waits, as it was, for the next flush.
        static func queueAfterFlush(_ queue: [QueuedProgress], sent: [QueuedProgress],
                                    results: [String: SyncProgressResult], watchedFailed: Set<String>,
                                    completed: Set<String>, retryLimit: Int) -> [QueuedProgress] {
            let sentIds = Set(sent.map(\.id))
            let watched = Set(sent.compactMap { event -> UUID? in
                let id = event.mediaItemId
                guard completed.contains(id), !watchedFailed.contains(id),
                      event.positionSent == true || results[id]?.isOK == true else { return nil }
                return event.watchedWriteID
            })
            return queue.compactMap { entry in
                var entry = entry
                guard sentIds.contains(entry.id) else {
                    // The older entry's watched write settles it only when
                    // this entry carried that same one over, not one from a
                    // later viewing.
                    if watched.contains(entry.watchedWriteID) {
                        entry.needsWatchedWrite = false
                    }
                    return entry
                }
                let result = results[entry.mediaItemId]
                if entry.positionSent == true || result?.isOK == true {
                    guard watchedFailed.contains(entry.mediaItemId) else { return nil }
                    entry.positionSent = true
                    entry.attempts += 1
                    return entry
                }
                guard let refusal = result, !refusal.isTemporaryFailure else { return entry }
                if entry.attempts >= retryLimit, !completed.contains(entry.mediaItemId) { return nil }
                entry.attempts += 1
                return entry
            }
        }
    }
}
