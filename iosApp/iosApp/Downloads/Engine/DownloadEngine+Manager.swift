import Foundation
import Observation
#if canImport(UIKit)
import UIKit
#endif

/// The single coordinator of downloads for the active server and profile.
/// It owns the scope's saved state, the background transfers and every step
/// between asking the server for a download and playing it offline.
@Observable @MainActor
final class DownloadManager {
    static let shared = DownloadManager()

    // MARK: Scope state (observed)

    /// The active scope's saved state. Every assignment, from any file,
    /// refreshes the derived values below and the Live Activity.
    var file: DownloadStoreFile = .empty {
        didSet { scopeStateChanged() }
    }

    /// The scope's capability is enabled and allowed.
    private(set) var downloadsEnabled = false
    /// A capability is stored for the scope.
    private(set) var hasDownloadAnswer = false
    /// The last capability check failed while none was known, or the active
    /// scope's saved downloads couldn't be read.
    private(set) var hasFailedCheck = false
    /// The last check got a 404 or 501 from a server that has downloads, as
    /// from a proxy while the server is stopped. What's saved stays usable,
    /// but nothing is asked of the server until a check succeeds.
    @ObservationIgnored private(set) var serverLostDownloads = false
    /// Bytes used by the scope's folder.
    private(set) var bytesOnDisk: Int64 = 0
    private(set) var currentScope: DownloadScope?
    private var checksInFlight = 0
    /// Registration keys in flight (episode id, else content id) and their tokens.
    var registrationKeys: [String: UUID] = [:]
    /// Leaf ids of every download with a file on the device. Replaced only
    /// when it changes, so poster badges don't redraw on progress.
    private var downloadedIndex: Set<String> = []
    /// Smoothed transfer rates in bytes per second, by record id.
    var transferRates: [String: Double] = [:]

    // MARK: The waiting list's state (kept file)

    @ObservationIgnored var waitingTask: Task<Void, Never>?
    @ObservationIgnored var isStartingWaiting = false

    // MARK: Work in flight

    let transfers: DownloadEngine.Transfers
    let store: DownloadEngine.Store
    @ObservationIgnored private let notifications: NotificationCenter
    @ObservationIgnored private let activeScope: @MainActor () async -> DownloadScope
    #if os(iOS)
    let liveActivity: DownloadLiveActivityController
    #endif
    /// Raised whenever the scope is invalidated or replaced. Work captured
    /// under an older value must not change the current scope.
    @ObservationIgnored var generation: UInt64 = 0
    /// On from moving to the background until active again: no slot limit.
    @ObservationIgnored var handOffMode = false
    /// Above 0 while a list of episodes registers; the queue waits.
    @ObservationIgnored var queueHold = 0
    @ObservationIgnored var preparations: [String: DownloadEngine.Running] = [:]
    @ObservationIgnored var retryTimers: [String: DownloadEngine.Running] = [:]
    @ObservationIgnored var heldRetries: [DownloadEngine.HeldRetry] = []
    @ObservationIgnored var preparationPoll: DownloadEngine.Running?
    @ObservationIgnored var pausePending: Set<String> = []
    @ObservationIgnored var resumeRequested: Set<String> = []
    /// Task identifiers whose cancellation the app asked for.
    @ObservationIgnored var intentionalCancels: Set<Int> = []
    @ObservationIgnored var lookedAtPreparing: Set<String> = []
    @ObservationIgnored var preparingLookFailures: [String: Int] = [:]
    @ObservationIgnored var deletedSinceDeactivation: Set<String> = []
    @ObservationIgnored var rateSamples: [String: DownloadEngine.RateSample] = [:]
    @ObservationIgnored var progressPublishedAt: [String: Date] = [:]
    @ObservationIgnored var rateWatches: [String: DownloadEngine.Running] = [:]
    /// How often a moving transfer is looked at. Ten looks with no new sample
    /// drop its rate.
    @ObservationIgnored var rateWatchInterval: Duration = .seconds(1)
    @ObservationIgnored var hasUnsavedProgress = false
    @ObservationIgnored var lastSaveAt = Date.distantPast
    @ObservationIgnored var flushingProgress = false
    @ObservationIgnored var flushProgressAgain = false
    @ObservationIgnored var pullingProgress = false
    /// Sends queued viewing once the connection is back and has settled.
    @ObservationIgnored var progressAfterOutage: Task<Void, Never>?
    /// The connection came back while a player had a download open, so the
    /// queue is sent once it closes.
    @ObservationIgnored var owesProgressAfterPlayback = false
    @ObservationIgnored var lastProgressAfterOutage: ContinuousClock.Instant?
    /// How long the connection has to last first, and the shortest time
    /// between two sends. Tests pass their own.
    @ObservationIgnored var progressAfterOutageWaits: (settle: Duration, spacing: Duration) = (.seconds(5), .seconds(60))
    @ObservationIgnored var sendProgressAfterOutage: @MainActor (DownloadManager) async -> Void = { await $0.flushProgressQueue() }
    /// The send running now. Reading watch history waits for it.
    @ObservationIgnored var progressAfterOutageSend: Task<Void, Never>?
    @ObservationIgnored var liveTransfer: @MainActor (DownloadManager, DownloadRecord) async
        -> DownloadEngine.Transfers.LiveTransfer? = { manager, record in
            guard let task = record.taskIdentifier else { return nil }
            return await manager.transfers.live(task, description: manager.transferTag(forRecord: record.id))
        }
    /// Reads the server's places back once a send after an outage is done.
    @ObservationIgnored var readPlacesAfterOutage: @MainActor (DownloadManager) async -> Void = { await $0.pullProgress() }
    /// The look for downloads that Download over Wi-Fi Only no longer holds,
    /// and whether another is due after it.
    @ObservationIgnored var wifiOnlyLook: Task<Void, Never>?
    @ObservationIgnored var wantsWiFiOnlyLook = false
    /// The profile open here is the one in use, and its Download over Wi-Fi
    /// Only is off.
    @ObservationIgnored var wifiOnlyIsOff: @MainActor (DownloadManager) -> Bool = {
        $0.loadedScope != nil && $0.loadedScope == DownloadScope.activeNow() && $0.transfersMayUseCellular()
    }
    @ObservationIgnored var isServerReachable: @MainActor () -> Bool = { ConnectionMonitor.shared.isServerReachable }
    @ObservationIgnored var isOnMobileData: @MainActor () -> Bool = { ConnectionMonitor.shared.isOnMobileData }
    @ObservationIgnored var isOnCellular: @MainActor () -> Bool = { ConnectionMonitor.shared.isOnCellular }
    /// Use Mobile Data chosen while the server had stopped offering downloads.
    @ObservationIgnored var mobileDataWhenBack: [String: MobileDataQuestion] = [:]
    /// The download each open player is playing, which series monitoring
    /// never deletes from under it.
    @ObservationIgnored var playbackHolds: [ObjectIdentifier: String] = [:]
    /// A watched download was kept because a player had it open; it's judged
    /// again once that player lets go.
    @ObservationIgnored var deviceRetentionDeferred = false
    @ObservationIgnored var deviceMonitoringRunning = false
    @ObservationIgnored var deviceMonitoringAgain = false
    /// The pass asked for while one ran should read watched state first.
    @ObservationIgnored var deviceMonitoringAgainRefreshes = false
    /// The pass asked for while one ran came from the download sync, which
    /// announces the episodes it queues.
    @ObservationIgnored var deviceMonitoringAgainAnnounces = false
    @ObservationIgnored var deviceMonitoringSoon: Task<Void, Never>?
    /// The waiting pass would have read the watched state first.
    @ObservationIgnored var deviceMonitoringSoonRefreshes = false
    /// A pass is sending progress and reading watched state.
    @ObservationIgnored var deviceMonitoringRefreshing = false
    @ObservationIgnored private var scopeActivation = DownloadEngine.ScopeActivation()
    @ObservationIgnored private var holdingEvents = true
    @ObservationIgnored private var heldEvents: [DownloadEngine.TransferEvent] = []
    /// Changes to scopes that weren't loaded, in the order asked. Each stays
    /// until a file with it is written, so a failed read or write loses none.
    @ObservationIgnored private var heldChanges: [DownloadScope: [DownloadEngine.HeldChange]] = [:]
    @ObservationIgnored private var completionHandler: (() -> Void)?
    @ObservationIgnored private var scopeLoad: DownloadEngine.ScopeLoad?
    @ObservationIgnored private var storageScans = DownloadEngine.StorageScans()
    @ObservationIgnored private var saveChain: Task<Void, Never>?
    @ObservationIgnored private var backgroundHolds = 0
    #if canImport(UIKit)
    @ObservationIgnored private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    #endif

    /// The app uses `shared`. Tests pass their own files, session and viewer.
    init(store: DownloadEngine.Store = .shared, transfers: DownloadEngine.Transfers = DownloadEngine.Transfers(),
         activeScope: @escaping @MainActor () async -> DownloadScope = { await DownloadScope.current() },
         notifications: NotificationCenter = .default) {
        self.store = store
        self.notifications = notifications
        self.transfers = transfers
        self.activeScope = activeScope
        #if os(iOS)
        liveActivity = DownloadLiveActivityController()
        #endif
        // Drained for the life of the process; nothing sent before is lost.
        let events = transfers.events
        Task { @MainActor [self] in
            for await event in events { receive(event) }
        }
        watchConnection(notifications)
    }

    /// An open title page took its place from the server before offline
    /// viewing reached it, so it reads it again.
    func refreshOpenTitlePages() {
        notifications.post(name: .titlePagesShouldRefresh, object: nil)
    }

    /// Both are posted on the main thread, by the connection monitor.
    private func watchConnection(_ center: NotificationCenter) {
        center.addObserver(forName: .vividConnectionReturned, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.connectionReturned()
                self?.followWiFiOnlyTurnedOff()
            }
        }
        #if os(iOS)
        // The Live Activity says when a download waits for Wi-Fi.
        center.addObserver(forName: .vividMobileDataChanged, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.syncRunningLiveActivity()
                self?.followWiFiOnlyTurnedOff()
            }
        }
        #endif
    }

    // MARK: Derived state

    var capability: DownloadCapability? { file.capability }

    /// Every record of the scope, newest registration first.
    var records: [DownloadRecord] { DownloadEngine.Shelf.newestFirst(Array(file.records.values)) }

    var hasServerPreparingDownloads: Bool {
        file.records.values.contains { $0.localStatus == .preparing }
    }

    var isCheckingDownloads: Bool { checksInFlight > 0 }

    func isDownloaded(contentId: String) -> Bool {
        downloadedIndex.contains(contentId) && downloadsEnabled
    }

    private func scopeStateChanged() {
        let index = Set(file.records.values.lazy
            .filter(\.isPlayableOffline)
            .map(\.leafMediaItemId))
        if index != downloadedIndex { downloadedIndex = index }
        let enabled = file.capability?.isUsable == true
        if enabled != downloadsEnabled { downloadsEnabled = enabled }
        let known = file.capability != nil
        if known != hasDownloadAnswer { hasDownloadAnswer = known }
        #if os(iOS)
        syncLiveActivity()
        #endif
    }

    #if os(iOS)
    func syncLiveActivity() {
        liveActivity.sync(
            active: unfinishedRecords,
            completedIds: Set(file.records.values.lazy.filter { $0.localStatus == .completed }.map(\.id)),
            waitingForWiFi: Set(file.records.values.lazy.filter { self.isWaitingForWiFi($0) }.map(\.id)),
            totalRate: transferRates.values.reduce(0, +),
            hidesTitles: { DownloadEngine.hidesTitles(of: self.currentScope) }
        )
    }

    /// A PIN may have been set while downloads run. Without any, nothing is
    /// synced: that would end the Live Activity kept from the last launch
    /// before the saved records can claim it.
    func profilePINsMayHaveChanged() {
        syncRunningLiveActivity()
    }

    private func syncRunningLiveActivity() {
        guard loadedScope != nil, file.records.values.contains(where: { $0.localStatus.isActive }) else { return }
        syncLiveActivity()
    }
    #endif

    // MARK: Saving

    /// Saves the scope state as it is now. Saves finish in the order asked.
    /// Nothing is saved while the scope's file is still being read: the state
    /// in memory isn't that scope's yet and would replace it.
    func persist() {
        guard let scope = loadedScope else { return }
        hasUnsavedProgress = false
        lastSaveAt = Date()
        let state = file
        let held = heldChanges[scope] ?? []
        let previous = saveChain
        saveChain = Task { @MainActor in
            await previous?.value
            if await store.save(state, to: scope) { heldChangesWritten(held, to: scope) }
        }
    }

    /// Saves progress shown since the last save, before the app goes to the
    /// background or the scope's state leaves memory.
    private func saveUnsavedProgress() {
        if hasUnsavedProgress, loadedScope != nil { persist() }
    }

    /// Changes one scope's saved state, such as the scope a monitoring
    /// request was sent for. Once that scope is current and loaded (waiting
    /// for a load in progress), the change goes into memory; otherwise into
    /// its file, after the saves already asked for, as every save is ordered.
    /// A file that can't be read is left alone and the change waits for it.
    func changeState(of scope: DownloadScope, _ change: @escaping @Sendable (inout DownloadStoreFile) -> Void) async {
        while currentScope == scope, loadedScope != scope { await activateScopeIfNeeded() }
        if loadedScope == scope {
            change(&file)
            persist()
            return
        }
        let previous = saveChain
        saveChain = Task { @MainActor in
            await previous?.value
            heldChanges[scope, default: []].append(DownloadEngine.HeldChange(make: change))
            guard var state = await store.loadForActivation(scope) else { return }
            let held = heldChanges[scope] ?? []
            for change in held { change.make(&state) }
            if await store.save(state, to: scope) { heldChangesWritten(held, to: scope) }
        }
    }

    /// The scope's file has these changes now, so they mustn't be made again.
    private func heldChangesWritten(_ written: [DownloadEngine.HeldChange], to scope: DownloadScope) {
        guard !written.isEmpty else { return }
        let ids = Set(written.map(\.id))
        heldChanges[scope]?.removeAll { ids.contains($0.id) }
    }

    /// The same ordered write, throwing its failure. Used by the Silo
    /// progress snapshot, which may write a staged copy of the state.
    func checkedSave(_ state: DownloadStoreFile) async throws {
        guard let scope = loadedScope else { throw HTTPError.requestIdentityChanged }
        let held = heldChanges[scope] ?? []
        let previous = saveChain
        let write = Task { @MainActor () async throws -> Void in
            await previous?.value
            try await store.write(state, to: scope)
            heldChangesWritten(held, to: scope)
        }
        saveChain = Task { @MainActor in _ = try? await write.value }
        try await write.value
    }

    // MARK: Scope

    /// Loads the active scope's saved state. False without a server or
    /// profile, when the scope was left meanwhile, and when its file can't be
    /// read: the scope then stays unloaded, the Downloads page offers Try
    /// Again, and every later activation reads the file again.
    @discardableResult
    func activateScopeIfNeeded() async -> Bool {
        let target = await activeScope()
        guard scopeActivation.request() else { return false }
        guard !target.serverId.isEmpty, !target.profileId.isEmpty else {
            deactivate()
            releaseHeldEvents()
            return false
        }
        if target == loadedScope {
            releaseHeldEvents()
            return true
        }
        if target != currentScope {
            saveUnsavedProgress()
            invalidatePendingRegistrations()
            deviceMonitoringSoon?.cancel()
            deviceMonitoringSoon = nil
            deviceRetentionDeferred = false
            // The previous scope's records and total must not show, or be
            // changed, under this scope while its own file is read. Without
            // a previous scope the state is empty already, and assigning it
            // again would end the Live Activity kept from the last launch
            // before the saved records can claim it.
            if currentScope != nil { file = .empty }
            hasUnsavedProgress = false
            currentScope = target
            hasFailedCheck = false
            serverLostDownloads = false
            mobileDataWhenBack = [:]
            holdingEvents = true
            storageScans.invalidate()
            bytesOnDisk = 0
        }
        var load: DownloadEngine.ScopeLoad
        if let pending = scopeLoad, pending.scope == target {
            load = pending
        } else {
            scopeLoad?.task.cancel()
            load = DownloadEngine.ScopeLoad(target, from: store, after: saveChain)
            scopeLoad = load
        }
        var installedHere = false
        while true {
            let state = await load.task.value
            guard currentScope == target else { return false }
            guard let pending = scopeLoad, pending.scope == target else { break }
            if pending.id == load.id {
                guard var state else {
                    deactivate()
                    hasFailedCheck = true
                    releaseHeldEvents()
                    return false
                }
                scopeLoad = nil
                // Made once per load, as only a load reads a file without them.
                let held = heldChanges[target] ?? []
                for change in held { change.make(&state) }
                file = state
                if !held.isEmpty { persist() }
                installedHere = true
                break
            }
            // A newer read of the same scope replaced this one.
            load = pending
        }
        releaseHeldEvents()
        if installedHere {
            refreshStorageUsage()
            followWiFiOnlyTurnedOff()
            await fillMissingDetails()
        }
        return loadedScope == target
    }

    /// Leaves the scope: stops its work and empties the state. Files on disk
    /// stay, and running transfers carry on into their own scope's file.
    func deactivate() {
        saveUnsavedProgress()
        preparationPoll?.task.cancel()
        preparationPoll = nil
        deviceMonitoringSoon?.cancel()
        deviceMonitoringSoon = nil
        deviceRetentionDeferred = false
        waitingTask?.cancel()
        waitingTask = nil
        for timer in retryTimers.values { timer.task.cancel() }
        retryTimers = [:]
        scopeLoad?.task.cancel()
        scopeLoad = nil
        pausePending = []
        resumeRequested = []
        lookedAtPreparing = []
        preparingLookFailures = [:]
        deletedSinceDeactivation = []
        invalidatePendingRegistrations()
        hasUnsavedProgress = false
        currentScope = nil
        hasFailedCheck = false
        serverLostDownloads = false
        mobileDataWhenBack = [:]
        for watch in rateWatches.values { watch.task.cancel() }
        rateWatches = [:]
        rateSamples = [:]
        transferRates = [:]
        file = .empty
        storageScans.invalidate()
        bytesOnDisk = 0
    }

    /// The scope whose saved state is in memory: nil without a scope and
    /// while its file is being read.
    var loadedScope: DownloadScope? {
        DownloadEngine.ScopeCheck.loadedScope(current: currentScope, loading: scopeLoad?.scope)
    }

    /// Removes every download of the scope the person confirmed for. Checks
    /// the active server and profile again first, so nothing is removed
    /// unless they are the ones the confirmation was shown for. True when it
    /// removed.
    @discardableResult
    func removeAllDownloads(confirmedFor scope: DownloadScope) async -> Bool {
        guard await activateScopeIfNeeded() else { return false }
        // No suspension from here: the state checked is the state removed.
        // The activation above read the profile before it suspended, so the
        // saved profile is read once more here.
        let ids = DownloadEngine.ScopeCheck.removeAllIds(
            confirmedFor: scope, loaded: loadedScope, active: DownloadScope.activeNow(),
            recordIds: Array(file.records.keys)
        )
        guard !ids.isEmpty else { return false }
        remove(recordIds: ids)
        return true
    }

    /// Whether a transfer handed to the session now may use mobile data.
    /// The active profile's preferences are loaded first, so a profile change
    /// whose own reload hasn't run yet can't lend the previous profile's
    /// Download over Wi-Fi only setting.
    func transfersMayUseCellular() -> Bool {
        DownloadSettings.shared.reloadForCurrentProfile()
        return !DownloadSettings.shared.wifiOnlyTransfers
    }

    /// The same for one download, which may have been allowed it by itself.
    func mayUseMobileData(_ record: DownloadRecord) -> Bool {
        transfersMayUseCellular() || record.usesMobileData == true
    }

    /// Any registration finishing after this fails, and every preparation stops.
    func invalidatePendingRegistrations() {
        generation &+= 1
        for preparation in preparations.values { preparation.task.cancel() }
        preparations = [:]
        registrationKeys = [:]
    }

    /// The token store's identity, only when it is this scope's account and profile.
    func scopeIdentity() async -> CapturedOrdinaryRequestAuth? {
        guard let scope = currentScope,
              let identity = await TokenStore.shared.captureOrdinaryRequestAuth(),
              identity.account.serverId == scope.serverId,
              identity.profileId == scope.profileId else { return nil }
        return identity
    }

    // MARK: Foreground and background

    /// The full foreground refresh.
    func onAppActive() async {
        guard await activateScopeIfNeeded() else { return }
        await refreshDownloadCheck()
        guard downloadsEnabled, !serverLostDownloads else { return }
        await reconcile(runningQueue: true)
        await startWaitingDownloads()
        scheduleWaitingDownloads()
        await syncMonitoringAndProgress()
        await backfillAssets()
    }

    /// Waits for a server switch to settle, loads the scope and makes sure
    /// the capability is known. True when downloads are available.
    func prepareForDownload() async -> Bool {
        guard await HTTPClient.shared.waitForRequestDispatchOpen() else { return false }
        guard await activateScopeIfNeeded() else { return false }
        if file.capability == nil || hasFailedCheck || serverLostDownloads {
            await refreshDownloadCheck()
        }
        return downloadsEnabled && !serverLostDownloads
    }

    /// Asks the server what this profile may download.
    func refreshDownloadCheck() async {
        guard let scope = currentScope else { return }
        let generation = self.generation
        checksInFlight += 1
        defer { checksInFlight -= 1 }
        // Mid-switch there's no identity; the next account's activation checks.
        guard let identity = await scopeIdentity() else { return }
        let result: Result<DownloadCapability, Error>
        do {
            result = .success(try await VividAPI.shared.downloadCapability(auth: identity))
        } catch {
            result = .failure(error)
        }
        guard currentScope == scope, self.generation == generation else { return }
        takeDownloadCheck(result)
    }

    /// Saves the server's answer. A failed check keeps the last one, and so
    /// does a missing downloads API once the server has allowed downloads.
    func takeDownloadCheck(_ result: Result<DownloadCapability, Error>) {
        let answer: DownloadCapability
        switch result {
        case .success(let capability):
            answer = capability
        case .failure(let error):
            let status = (error as? HTTPError)?.statusCode
            guard status == 404 || status == 501 else {
                if file.capability == nil { hasFailedCheck = true }
                DownloadEngine.log.debug("Downloads capability check failed: \(DiagLog.publicLogText(error), privacy: .public)")
                return
            }
            guard file.capability?.isUsable != true else {
                serverLostDownloads = true
                return
            }
            // No downloads API on this server.
            answer = .unsupported
        }
        let wasLost = serverLostDownloads
        serverLostDownloads = false
        defer { if wasLost { downloadsReturned() } }
        var state = file
        state.capability = answer
        state.capabilityFetchedAt = Date()
        file = state
        hasFailedCheck = false
        persist()
    }

    /// The app is going to the background: hand every queued download to the
    /// background session now, before the app is suspended.
    func handOffQueuedTransfers() {
        saveUnsavedProgress()
        guard currentScope != nil, downloadsEnabled, !serverLostDownloads else { return }
        handOffMode = true
        runQueue()
    }

    func resumeNormalPreparation() {
        handOffMode = false
    }

    /// Order background completions with saves and sign-out so a late
    /// read-modify-write cannot put a stopped task back in the queue.
    func enqueueStoreChange(_ change: @escaping @MainActor () async -> Void) {
        let previous = saveChain
        saveChain = Task { @MainActor in
            await previous?.value
            await change()
        }
    }

    /// A switch may have selected the departing scope without loading its
    /// records yet. Read its own file after pending saves, never the previous
    /// profile's in-memory task identifiers.
    func clearForSignOut(scope: DownloadScope?) async {
        scopeActivation.beginSignOut()
        defer {
            let replay = scopeActivation.endSignOut()
            if !scopeActivation.isSigningOut { releaseHeldEvents() }
            if replay {
                // Expiry can overlap a new sign-in. Explicit sign-out still
                // owns the identity transition here, so wait for its tokens
                // to be cleared before looking up the current viewer again.
                Task {
                    guard await HTTPClient.shared.waitForRequestDispatchOpen() else { return }
                    await onAppActive()
                }
            }
        }
        deactivate()
        guard let scope else { return }
        enqueueStoreChange { [transfers, store] in
            let tasks = await store.stopForSignOut(scope)
            await transfers.cancelForSignOut(scope, legacyTasks: tasks)
        }
        await saveChain?.value
    }

    /// The system's handler for a background session relaunch, called once
    /// every event is delivered and pending saves have finished.
    func setBackgroundCompletionHandler(_ handler: @escaping () -> Void) {
        completionHandler = handler
    }

    // MARK: Transfer events

    private func receive(_ event: DownloadEngine.TransferEvent) {
        if holdingEvents {
            heldEvents.append(event)
        } else {
            handle(event)
        }
    }

    /// Feeds an event back through the normal path, held while events are.
    func redeliver(_ event: DownloadEngine.TransferEvent) {
        receive(event)
    }

    /// Keeps the event of a transfer whose own scope's file can't be read.
    /// The next activation, of any scope, tries it again.
    func holdUntilReadable(_ event: DownloadEngine.TransferEvent) {
        heldEvents.append(event)
    }

    private func releaseHeldEvents() {
        holdingEvents = false
        while !heldEvents.isEmpty, !holdingEvents {
            handle(heldEvents.removeFirst())
        }
    }

    private func handle(_ event: DownloadEngine.TransferEvent) {
        switch event {
        case let .progress(task, written, expected, tag):
            transferProgressed(task: task, written: written, expected: expected, tag: tag)
        case let .finished(task, staged, status, tag):
            transferFinished(task: task, staged: staged, status: status, tag: tag)
        case let .failed(task, status, resumeData, message, urlErrorCode, tag):
            transferFailed(task: task, status: status, resumeData: resumeData, message: message,
                           urlErrorCode: urlErrorCode, tag: tag)
        case .endOfDelivery:
            guard let handler = completionHandler else { return }
            completionHandler = nil
            let pending = saveChain
            Task { @MainActor in
                await pending?.value
                handler()
            }
        }
    }

    // MARK: Storage usage

    /// Walks the scope's folder off the main actor and publishes the total,
    /// unless the scope changed or a newer scan started meanwhile. Finished
    /// downloads whose video is gone are noticed on the way.
    func refreshStorageUsage() {
        guard let scope = currentScope else {
            storageScans.invalidate()
            bytesOnDisk = 0
            return
        }
        let scan = storageScans.begin(scope)
        let videos = file.savedVideos
        Task.detached(priority: .utility) { [weak self] in
            let folder = DownloadEngine.Disk.scopeDirectory(scope)
            let total = DownloadEngine.Disk.bytesUnder(folder)
            let missing = DownloadEngine.Disk.missingMedia(videos, in: folder)
            await self?.publishStorage(total, missing: missing, scan: scan)
        }
    }

    private func publishStorage(_ total: Int64, missing: [String: String], scan: DownloadEngine.StorageScans.Scan) {
        guard storageScans.accepts(scan, currentScope: currentScope) else { return }
        bytesOnDisk = total
        // Files only move on this actor, together with their records, so the
        // second look can't meet one halfway.
        let state = file.markingMissingMedia(missing) {
            DownloadEngine.Disk.missingMedia($0, in: DownloadEngine.Disk.scopeDirectory(scan.scope))
        }
        guard let state else { return }
        file = state
        persist()
    }

    // MARK: Background time

    /// Keeps the app running briefly after it leaves the foreground, so work
    /// started just before reaches the background session.
    func holdBackgroundTime() {
        backgroundHolds += 1
        #if canImport(UIKit)
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Vivid downloads") {
            // The count stays, so a later hold starts a new task.
            MainActor.assumeIsolated { DownloadManager.shared.endBackgroundTask() }
        }
        #endif
    }

    func releaseBackgroundTime() {
        backgroundHolds = max(0, backgroundHolds - 1)
        if backgroundHolds == 0 { endBackgroundTask() }
    }

    private func endBackgroundTask() {
        #if canImport(UIKit)
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
        #endif
    }

    // MARK: Files

    /// A file to write in the record's folder, which is made. Nil without a scope.
    func fileURL(named name: String, forRecord id: String) -> URL? {
        guard let scope = currentScope else { return nil }
        return DownloadEngine.Disk.file(name, scope: scope, downloadId: id)
    }

    /// The same file only to read or show; nothing on disk is touched.
    func savedFileURL(named name: String, forRecord id: String) -> URL? {
        currentScope.map { DownloadEngine.Disk.savedFile(name, scope: $0, downloadId: id) }
    }

    func mediaFileURL(for record: DownloadRecord) -> URL? {
        record.mediaFilename.flatMap { savedFileURL(named: $0, forRecord: record.id) }
    }

    /// Removes a download's folder. Nothing without a scope.
    func deleteFolder(ofRecord id: String) {
        guard let scope = currentScope else { return }
        DownloadEngine.Disk.remove(DownloadEngine.Disk.downloadDirectory(scope, downloadId: id))
    }

    /// The transfer tag for a record of the current scope.
    func transferTag(forRecord id: String) -> String? {
        currentScope.map { DownloadTaskTag(serverId: $0.serverId, profileId: $0.profileId, recordId: id).taskDescription }
    }

    var scopeProvider: MediaServerProvider {
        MediaServerProvider.forServerID(currentScope?.serverId)
    }
}

extension DownloadEngine {
    /// A piece of work the manager may cancel or replace, with its own id so
    /// a finished task only clears its own entry.
    struct Running {
        let id: UUID
        let task: Task<Void, Never>

        init(_ operation: @escaping @MainActor @Sendable (UUID) async -> Void) {
            let id = UUID()
            self.id = id
            task = Task { @MainActor in await operation(id) }
        }
    }

    /// Coalesce activations that arrive while sign-out is draining transfers.
    struct ScopeActivation {
        private var cleanups = 0
        private var pending = false
        var isSigningOut: Bool { cleanups > 0 }

        mutating func beginSignOut() { cleanups += 1 }

        mutating func request() -> Bool {
            if isSigningOut { pending = true }
            return !isSigningOut
        }

        mutating func endSignOut() -> Bool {
            cleanups -= 1
            guard !isSigningOut else { return false }
            defer { pending = false }
            return pending
        }
    }

    /// A shared read of one scope's file, once the changes already asked for
    /// are saved, so none of them is missing from it.
    struct ScopeLoad {
        let scope: DownloadScope
        let id = UUID()
        let task: Task<DownloadStoreFile?, Never>

        init(_ scope: DownloadScope, from store: Store, after saves: Task<Void, Never>?) {
            self.scope = scope
            task = Task {
                await saves?.value
                return await store.loadForActivation(scope)
            }
        }
    }

    /// A change waiting to reach its scope's file.
    struct HeldChange: Sendable {
        let id = UUID()
        let make: @Sendable (inout DownloadStoreFile) -> Void
    }

    struct RateSample {
        let bytes: Int64
        let at: Date
    }
}
