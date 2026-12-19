#if os(iOS)
import CoreSpotlight
import Foundation
import Observation
import os

/// Whether Spotlight, the device's built-in search on the Home Screen, may
/// find titles from the active profile's library. Settings calls it Show
/// Library in iPhone Search (iPad Search on iPad).
///
/// On by default: with nothing saved it's on, so a device that never touched
/// the switch gets it too, and only a saved `false` (the switch turned off)
/// keeps it off. Saved in the app's standard defaults on this device only:
/// it isn't a server or profile setting, it isn't in the App Group, and
/// iCloud preference sync leaves it alone.
@Observable
@MainActor
final class LibrarySpotlightPreferences {
    static let shared = LibrarySpotlightPreferences()

    // Keep this key stable across app versions.
    static let storageKey = "vivid.spotlight.library.v1"

    @ObservationIgnored private let defaults: UserDefaults

    private(set) var isEnabled: Bool

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // `bool(forKey:)` reads a missing value as false, so check for one.
        isEnabled = defaults.object(forKey: Self.storageKey) as? Bool ?? true
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        defaults.set(enabled, forKey: Self.storageKey)
    }
}

/// Where Spotlight's library items go. Tests stand in for Core Spotlight.
protocol LibrarySpotlightIndexing: Sendable {
    /// Adds the entries, each in place of any item with its identifier.
    func index(_ entries: [LibrarySpotlightEntry]) async throws
    /// Removes the items with these identifiers and leaves the rest.
    func delete(identifiers: [String]) async throws
    /// Starts removing every item straight away; `completion` runs once
    /// they're gone (true) or the removal failed (false).
    func deleteAll(completion: @escaping @Sendable (Bool) -> Void)
    /// Sets what runs when Spotlight asks for items again because it no
    /// longer has what it was given. `handler` returns once that's noted,
    /// and says whether the note is safely on the device. Only then is the
    /// request acknowledged; otherwise Spotlight asks again.
    func onItemsLost(_ handler: @escaping @Sendable () async -> Bool)
}

extension LibrarySpotlightIndexing {
    @discardableResult
    func deleteAll() async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            deleteAll { continuation.resume(returning: $0) }
        }
    }
}

/// Vivid's own named Spotlight index, so removing the library touches
/// nothing else the app may add to Spotlight.
///
/// Unchecked because `CSSearchableIndex` isn't marked Sendable; it is safe
/// to call from any thread.
final class CoreSpotlightLibraryIndex: LibrarySpotlightIndexing, @unchecked Sendable {
    static let name = "VividLibrary"

    private let searchableIndex = CSSearchableIndex(name: CoreSpotlightLibraryIndex.name)
    /// Kept here because the index holds its delegate weakly.
    private let lossObserver = LossObserver()

    func index(_ entries: [LibrarySpotlightEntry]) async throws {
        let items = entries.map(LibrarySpotlightPlan.searchableItem(for:))
        let searchableIndex = self.searchableIndex
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            searchableIndex.indexSearchableItems(items) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    func delete(identifiers: [String]) async throws {
        let searchableIndex = self.searchableIndex
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            searchableIndex.deleteSearchableItems(withIdentifiers: identifiers) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    func deleteAll(completion: @escaping @Sendable (Bool) -> Void) {
        searchableIndex.deleteAllSearchableItems { error in completion(error == nil) }
    }

    func onItemsLost(_ handler: @escaping @Sendable () async -> Bool) {
        lossObserver.setHandler(handler)
        // Only now can Spotlight ask, so a request that was waiting for
        // Vivid to open never arrives before there's a handler to note it.
        searchableIndex.indexDelegate = lossObserver
    }

    /// Hears Spotlight ask for items again. It asks when it has lost its
    /// index, or couldn't keep items it had accepted, and it asks again
    /// after a crash until the request is acknowledged. Either way Vivid
    /// stops trusting its list of what's there.
    final class LossObserver: NSObject, CSSearchableIndexDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var handler: (@Sendable () async -> Bool)?

        func setHandler(_ handler: @escaping @Sendable () async -> Bool) {
            lock.withLock { self.handler = handler }
        }

        func searchableIndex(
            _ searchableIndex: CSSearchableIndex,
            reindexAllSearchableItemsWithAcknowledgementHandler acknowledgementHandler: @escaping () -> Void
        ) {
            itemsLost(acknowledgementHandler)
        }

        func searchableIndex(
            _ searchableIndex: CSSearchableIndex,
            reindexSearchableItemsWithIdentifiers identifiers: [String],
            acknowledgementHandler: @escaping () -> Void
        ) {
            itemsLost(acknowledgementHandler)
        }

        private func itemsLost(_ acknowledge: @escaping () -> Void) {
            // Never acknowledged without a handler to note it, so Spotlight
            // asks again.
            guard let handler = lock.withLock({ self.handler }) else { return }
            // Core Spotlight's block isn't marked Sendable; it's only called.
            struct Acknowledgement: @unchecked Sendable { let call: () -> Void }
            let acknowledgement = Acknowledgement(call: acknowledge)
            Task {
                // Acknowledged only once the loss is recorded on the device
                // and the saved list is gone, so a crash before then, or a
                // record that couldn't be written, gets the request again.
                if await handler() { acknowledgement.call() }
            }
        }
    }
}

/// Adds the active profile's library to Spotlight on iPhone and iPad, when
/// Show Library in iPhone Search (iPad Search) is on and the Home Screen rules allow the viewer
/// (see `HomeScreenViewer`): the same rules as the Apple TV Top Shelf, so a
/// profile with a PIN, or one Vivid asks for when it opens, is never there.
///
/// `revalidate()` runs whenever the viewer may have changed. Anything other
/// than an allowed viewer with a library removes every item at once. An
/// allowed viewer whose library isn't the one last indexed gets a run, off
/// the main actor, in batches that each check the viewer first. The last
/// complete run is remembered by a marker (a hash of the viewer and the
/// library file's date) in this device's standard defaults.
///
/// A run after a library read for the same viewer changes only the titles
/// that were added, changed or removed since the last complete run, which
/// left a list of what it put in Spotlight (`LibrarySpotlightSnapshot`).
/// Without a list that is certain to describe what Spotlight holds, the run
/// removes everything and adds the library from scratch: the first run, a
/// different viewer or sign-in, a new item version, a restored device, a
/// list that's missing or unreadable, a run or removal that didn't finish,
/// or Spotlight asking for its items again. A run that stops early always
/// removes everything, so Spotlight never keeps part of an update.
///
/// The list's file is what makes that certain, because defaults reach the
/// disk some time after they're set and a crash can bring old ones back.
/// The file is deleted before a run, a removal or anything else changes
/// Spotlight, and written only when a run has finished.
///
/// Turning the switch off saves the choice at once, but the items are only
/// gone once Core Spotlight confirms the removal. Until then a pending
/// removal is saved in the same defaults, so it's tried again on the next
/// check even after Vivid quits, and a removal that fails is retried while
/// Vivid stays open, a few times with growing waits.
@MainActor
final class LibrarySpotlightIndexer {
    static let shared = LibrarySpotlightIndexer(
        index: CoreSpotlightLibraryIndex(),
        defaults: .standard,
        preferences: .shared,
        viewer: {
            LibrarySpotlightPlan.spotlightViewer(
                HomeScreenViewer.current(),
                launchBehavior: ProfileLaunchState.load(from: .shared).behavior
            )
        },
        libraryFile: { LibrarySpotlightIndexer.currentLibraryFile() },
        loadTitles: { url in LibrarySpotlightIndexer.loadLibraryTitles(url) }
    )

    // Keep this key stable across app versions.
    static let markerKey = "vivid.spotlight.library.marker.v1"
    /// Set before a removal starts, and cleared only once Spotlight confirms
    /// that nothing from Vivid is left. Keep this key stable too.
    static let removalPendingKey = "vivid.spotlight.library.removalPending.v1"
    /// The stamp of the list the marked run saved of what it left in
    /// Spotlight, set and removed with the marker. Keep this key stable too.
    static let snapshotKey = "vivid.spotlight.library.snapshot.v1"

    /// How long to wait before each retry of a failed removal while Vivid is
    /// open. After the last one, the next check (Vivid coming to the front,
    /// or a viewer change) tries again.
    static let defaultRemovalRetryDelays: [Duration] = [.seconds(5), .seconds(30), .seconds(120), .seconds(600)]

    /// The activity Spotlight opens Vivid with when an item is tapped.
    nonisolated static let openActivityType: String = CSSearchableItemActionType

    typealias TitleLoader = @Sendable (URL) -> [StudioLibraryDatabase.SearchTitle]?

    private let index: any LibrarySpotlightIndexing
    private let defaults: UserDefaults
    private let preferences: LibrarySpotlightPreferences
    private let viewer: @MainActor () -> Result<HomeScreenViewer, TopShelfAccess.Refusal>
    private let libraryFile: @MainActor () -> LibrarySpotlightPlan.LibraryFile?
    private let loadTitles: TitleLoader
    /// Names this device's copy of the Spotlight index. Kept in Caches, which
    /// backups leave out, so a restored device, whose Spotlight starts empty,
    /// doesn't find a marker saying the library is already there.
    private let indexToken: String
    /// Where the list of what the last complete run left in Spotlight is
    /// kept, in Caches like the index token. Nil keeps none, and every run
    /// then replaces everything.
    private let snapshotURL: URL?
    /// Where a request from Spotlight for its items again is recorded until
    /// a run has replaced everything or a removal is confirmed.
    private let lossURL: URL?

    /// Bumped by every purge or run, so an older run knows it's been replaced.
    private var generation = 0
    /// The latest purge or run. Each waits for the one before it.
    private var work: Task<Void, Never>?
    /// The marker of the run in progress, if one is.
    private var runningMarker: String?
    /// Whether this launch has purged or indexed yet. Until then Spotlight may
    /// hold items an earlier launch left partway through.
    private var stateKnown = false
    private let removalRetryDelays: [Duration]
    /// The scheduled retry of a failed removal, if one is waiting.
    private var retryTask: Task<Void, Never>?
    /// Retries used since the last removal that worked, or since a check
    /// other than a retry started a removal or run.
    private var retryAttempt = 0
    /// Whether the check in progress was started by a retry.
    private var isRetrying = false
    /// Whether Spotlight has asked for items again since the latest run
    /// started, so the list that run saves can't be trusted either.
    private var snapshotForgotten = false
    /// Requests from Spotlight for its items again, counted as each arrives,
    /// on whatever thread it came on. The main actor hears of one a moment
    /// later, in `forgetSnapshot`, and a run that ends in between must
    /// already count it.
    private nonisolated let lossRequests = OSAllocatedUnfairLock(initialState: 0)
    /// `lossRequests` as the latest run started.
    private var lossRequestsAtRunStart = 0

    init(
        index: any LibrarySpotlightIndexing,
        defaults: UserDefaults,
        preferences: LibrarySpotlightPreferences,
        viewer: @escaping @MainActor () -> Result<HomeScreenViewer, TopShelfAccess.Refusal>,
        libraryFile: @escaping @MainActor () -> LibrarySpotlightPlan.LibraryFile?,
        loadTitles: @escaping TitleLoader,
        indexToken: String = LibrarySpotlightIndexer.localIndexToken(),
        snapshotURL: URL? = LibrarySpotlightIndexer.localSnapshotURL(),
        removalRetryDelays: [Duration] = LibrarySpotlightIndexer.defaultRemovalRetryDelays
    ) {
        self.indexToken = indexToken
        self.snapshotURL = snapshotURL
        let lossURL = LibrarySpotlightLossRecord.url(beside: snapshotURL)
        self.lossURL = lossURL
        self.removalRetryDelays = removalRetryDelays
        self.index = index
        self.defaults = defaults
        self.preferences = preferences
        self.viewer = viewer
        self.libraryFile = libraryFile
        self.loadTitles = loadTitles
        index.onItemsLost { [weak self, snapshotURL, lossRequests] in
            let recorded = Self.noteItemsLost(lossRequests, lossURL: lossURL, snapshotURL: snapshotURL)
            guard let self else { return recorded }
            return await self.forgetSnapshot()
        }
    }

    /// The part of a request from Spotlight for its items again that comes
    /// before the main actor hears of it: the request is counted, then the
    /// loss recorded, then the list deleted, on whatever thread Spotlight
    /// called from and whatever else is going on. Returns whether the record
    /// is there.
    private nonisolated static func noteItemsLost(
        _ requests: OSAllocatedUnfairLock<Int>, lossURL: URL?, snapshotURL: URL?
    ) -> Bool {
        requests.withLock { $0 += 1 }
        let recorded = LibrarySpotlightLossRecord.write(at: lossURL)
        LibrarySpotlightSnapshot.discard(at: snapshotURL)
        return recorded
    }

    /// That part alone, so a test can end a run between it and
    /// `forgetSnapshot`. For tests.
    @discardableResult
    nonisolated func noteItemsLost() -> Bool {
        Self.noteItemsLost(lossRequests, lossURL: LibrarySpotlightLossRecord.url(beside: snapshotURL), snapshotURL: snapshotURL)
    }

    // MARK: Changes

    /// Turns Show Library in iPhone Search (iPad Search) on or off. Off
    /// removes every item.
    func setEnabled(_ enabled: Bool) {
        preferences.setEnabled(enabled)
        revalidate()
    }

    /// Brings Spotlight in line with who's watching now: removes everything,
    /// indexes this viewer's library, or leaves the items as they are.
    func revalidate() {
        // A Keychain that can't answer yet, as before the first unlock after
        // a restart, changes nothing rather than throwing the index away.
        if preferences.isEnabled, case .failure(.keychainUnavailable) = viewer() { return }
        switch currentDecision() {
        case .purge:
            // A request for items again doesn't mean Spotlight is empty: it
            // may have kept some, and those are removed too.
            if runningMarker != nil || !stateKnown || defaults.string(forKey: Self.markerKey) != nil
                || defaults.bool(forKey: Self.removalPendingKey) || lossRecorded {
                purge()
            }
        case .index(let target):
            if runningMarker == target.marker { return }
            // A removal still owed, or a request from Spotlight for its
            // items again, means Spotlight isn't known to hold the library,
            // whatever the marker says.
            if runningMarker == nil, !defaults.bool(forKey: Self.removalPendingKey), !lossRecorded,
               defaults.string(forKey: Self.markerKey) == storedMarker(for: target),
               stateKnown || listOnDiskMatches(target) {
                stateKnown = true
                return
            }
            startIndexing(target)
        }
    }

    /// The marker saved once `target` is fully indexed on this device.
    func storedMarker(for target: LibrarySpotlightPlan.Target) -> String {
        "\(target.marker)|\(indexToken)"
    }

    /// This device's index token, made the first time it's needed.
    nonisolated static func localIndexToken() -> String {
        let manager = FileManager.default
        guard let caches = manager.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return UUID().uuidString
        }
        let file = caches.appendingPathComponent("SpotlightLibraryIndexToken")
        if let data = try? Data(contentsOf: file), let token = String(data: data, encoding: .utf8), !token.isEmpty {
            return token
        }
        let token = UUID().uuidString
        try? Data(token.utf8).write(to: file, options: .atomic)
        return token
    }

    /// Where this device's list of Spotlight's items is kept.
    nonisolated static func localSnapshotURL() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("SpotlightLibrarySnapshot")
    }

    /// A completed library read replaced the library file.
    func libraryDidChange() {
        revalidate()
    }

    /// Whether Spotlight has asked for items again and nothing has replaced
    /// or removed everything since. Read from the device each time: the
    /// record is what a crash leaves, when the defaults may not be.
    /// Whether the list on disk is the one the saved marker's run left. The
    /// first check of a launch asks before it trusts the marker: settings
    /// reach the disk some time after they're set, so a crash during a
    /// viewer change can bring back the last viewer's marker while
    /// Spotlight holds part of the new viewer's library. That run deleted
    /// the list, and any list a run saves carries its own stamp and viewer,
    /// so only the matching list counts. A library whose list couldn't be
    /// saved is added again once a launch.
    private func listOnDiskMatches(_ target: LibrarySpotlightPlan.Target) -> Bool {
        guard let snapshotURL, let stamp = defaults.string(forKey: Self.snapshotKey),
              let header = LibrarySpotlightSnapshot.header(at: snapshotURL)
        else { return false }
        return header.stamp == stamp
            && header.scope == LibrarySpotlightPlan.snapshotScope(for: target, indexToken: indexToken)
    }

    private var lossRecorded: Bool {
        LibrarySpotlightLossRecord.exists(at: lossURL)
    }

    /// Spotlight asked for items again, so it no longer has everything the
    /// list says, and may still have some of it. The loss is recorded on the
    /// device and the list deleted before the request is acknowledged.
    /// Nothing starts here, so a request that keeps coming can't loop: the
    /// next check adds the whole library again, or removes everything when
    /// Spotlight may not show it. Returns whether the record is there.
    @discardableResult
    func forgetSnapshot() -> Bool {
        // Written again here, in case a run that ended between the request
        // and now took the first one for its own.
        let recorded = LibrarySpotlightLossRecord.write(at: lossURL)
        defaults.removeObject(forKey: Self.snapshotKey)
        LibrarySpotlightSnapshot.discard(at: snapshotURL)
        // Nor is the last run counted as done. The record says so for good;
        // this says so sooner, for a device with nowhere to keep one.
        defaults.removeObject(forKey: Self.markerKey)
        // A run in progress may be adding to items that are gone, so the
        // list it saves isn't kept either.
        snapshotForgotten = true
        // Spotlight may still hold some items, whether or not the record
        // could be kept, so a check that may not show them removes them.
        stateKnown = false
        return recorded
    }

    // MARK: Opening

    /// Opens the title a tapped Spotlight item names, when it belongs to the
    /// viewer Vivid would open as now. Anything else does nothing.
    func open(_ activity: NSUserActivity) {
        guard activity.activityType == Self.openActivityType,
              let identifier = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
              let url = Self.deepLink(forSpotlightIdentifier: identifier, currentDomain: currentDomain())
        else { return }
        NotificationCenter.default.post(name: .vividDeepLink, object: nil, userInfo: ["url": url])
    }

    /// `vivid://item/<id>` for an identifier of `currentDomain`, else nil.
    nonisolated static func deepLink(forSpotlightIdentifier identifier: String, currentDomain: String?) -> URL? {
        LibrarySpotlightPlan.deepLink(forSpotlightIdentifier: identifier, currentDomain: currentDomain)
    }

    /// The allowed viewer's domain, or nil when Spotlight may not show them.
    func currentDomain() -> String? {
        guard preferences.isEnabled, case .success(let allowed) = viewer() else { return nil }
        return LibrarySpotlightPlan.domain(for: allowed)
    }

    // MARK: Work

    private func currentDecision() -> LibrarySpotlightPlan.Decision {
        // The Keychain and the file system are only read when it's on.
        guard preferences.isEnabled else { return .purge }
        return LibrarySpotlightPlan.decide(isEnabled: true, viewer: viewer(), library: libraryFile())
    }

    /// Removes every item. The removal starts here rather than in a task, so
    /// a sign-out or lock never leaves items behind while work queues.
    private func purge() {
        generation &+= 1
        let token = generation
        let previous = work
        previous?.cancel()
        runningMarker = nil
        stateKnown = true
        defaults.removeObject(forKey: Self.markerKey)
        defaults.removeObject(forKey: Self.snapshotKey)
        // The list goes before the items do. A run this cancels deletes any
        // list it was still saving when it ends. A list that can't be
        // deleted is recorded as a loss: the record is a file, so it still
        // says not to trust the list if a crash brings the marker back.
        if !LibrarySpotlightSnapshot.discard(at: snapshotURL) { _ = LibrarySpotlightLossRecord.write(at: lossURL) }
        defaults.set(true, forKey: Self.removalPendingKey)
        startRemovalAttempt()
        let removal = AsyncStream<Bool>.makeStream()
        index.deleteAll { succeeded in
            removal.continuation.yield(succeeded)
            removal.continuation.finish()
        }
        work = Task { [weak self] in
            var succeeded = false
            for await result in removal.stream { succeeded = result }
            // A cancelled run removes anything it added after this removal.
            await previous?.value
            // If that clean-up failed, the run's items may still be there,
            // so this removal doesn't count as done either.
            self?.removalEnded(token, succeeded: succeeded && self?.stateKnown == true)
            self?.workEnded(token)
        }
    }

    private func startIndexing(_ target: LibrarySpotlightPlan.Target) {
        generation &+= 1
        let token = generation
        let previous = work
        previous?.cancel()
        // Read before the marker goes.
        let snapshot = snapshotToUpdate(for: target)
        snapshotForgotten = false
        lossRequestsAtRunStart = lossRequests.withLock { $0 }
        runningMarker = target.marker
        stateKnown = true
        // Neither is kept while a run is under way. The run deletes the
        // list's file too, before its first change to Spotlight.
        defaults.removeObject(forKey: Self.markerKey)
        defaults.removeObject(forKey: Self.snapshotKey)
        // A run that replaces everything starts by removing it, and one that
        // stops early ends by removing it, so a removal is owed until the
        // run ends cleanly.
        defaults.set(true, forKey: Self.removalPendingKey)
        startRemovalAttempt()
        let index = self.index
        let loadTitles = self.loadTitles
        let snapshots = SnapshotFile(url: snapshotURL, lossURL: lossURL, stamp: snapshot,
                                     scope: LibrarySpotlightPlan.snapshotScope(for: target, indexToken: indexToken))
        work = Task.detached(priority: .utility) {
            // The run before cleans up after itself first.
            await previous?.value
            let outcome = await self.run(target, token: token, index: index, loadTitles: loadTitles, snapshots: snapshots)
            var completed = false
            var savedSnapshot: String?
            if case .completed(let snapshot) = outcome {
                completed = true
                savedSnapshot = snapshot
            }
            await self.runEnded(token, marker: completed ? target.marker : nil, snapshot: savedSnapshot,
                                leftItems: outcome == .stoppedWithItemsLeft)
        }
    }

    /// The stamp of the saved list this run may change Spotlight from, or
    /// nil when it must replace everything. The marker says a run finished
    /// for this viewer, item version and copy of the index and nothing has
    /// touched Spotlight since: every purge and run removes it as it starts.
    /// The run then checks that the list's file is still there and carries
    /// this stamp, which no saved setting can stand in for.
    private func snapshotToUpdate(for target: LibrarySpotlightPlan.Target) -> String? {
        guard runningMarker == nil, !defaults.bool(forKey: Self.removalPendingKey), !lossRecorded,
              let marker = defaults.string(forKey: Self.markerKey),
              LibrarySpotlightPlan.marker(marker, isForViewerOf: target, indexToken: indexToken)
        else { return nil }
        return defaults.string(forKey: Self.snapshotKey)
    }

    /// The saved list a run reads and replaces, off the main actor.
    private struct SnapshotFile: Sendable {
        let url: URL?
        /// Where a list that couldn't be deleted is recorded as a loss.
        let lossURL: URL?
        /// The stamp the saved list must carry to be used, if any may be.
        let stamp: String?
        let scope: String

        /// What the last complete run left in Spotlight, when the saved list
        /// is the one that run wrote for this viewer and copy of the index.
        /// Nil without the file, whatever the stamp.
        func itemsToUpdate() -> [String: UInt64]? {
            guard let url, let stamp, let snapshot = LibrarySpotlightSnapshot.load(from: url),
                  snapshot.stamp == stamp, snapshot.scope == scope
            else { return nil }
            return snapshot.items
        }

        /// Deletes the saved list, and says whether none is left. One that
        /// can't be deleted is recorded as a loss, so nothing trusts it
        /// after the run has changed or emptied Spotlight, whatever settings
        /// a crash brings back.
        func discard() -> Bool {
            if LibrarySpotlightSnapshot.discard(at: url) { return true }
            _ = LibrarySpotlightLossRecord.write(at: lossURL)
            return false
        }

        /// Saves what this run left, and returns the new list's stamp, or
        /// nil when it couldn't be saved.
        func save(_ items: [String: UInt64]) -> String? {
            guard let url else { return nil }
            let snapshot = LibrarySpotlightSnapshot(stamp: UUID().uuidString, scope: scope, items: items)
            return snapshot.save(to: url) ? snapshot.stamp : nil
        }
    }

    enum RunOutcome: Equatable, Sendable {
        /// Spotlight holds the target's library for a viewer who is still
        /// current. `snapshot` is the stamp of the saved list of it, or nil
        /// when none could be saved.
        case completed(snapshot: String?)
        /// The run stopped and Spotlight holds nothing.
        case stopped
        /// The run stopped and removing the items failed, so some may remain.
        case stoppedWithItemsLeft
    }

    /// Brings Spotlight's items in line with the target's library: from
    /// what the last complete run left, when its list can be used, and from
    /// nothing otherwise. The list's file is deleted before the run's first
    /// change to Spotlight, and a new one is saved only when the run
    /// completes. A run that stops early removes every item, and says when
    /// that removal failed.
    private nonisolated func run(
        _ target: LibrarySpotlightPlan.Target,
        token: Int,
        index: any LibrarySpotlightIndexing,
        loadTitles: TitleLoader,
        snapshots: SnapshotFile
    ) async -> RunOutcome {
        // Whether the saved list is gone. While it's there, Spotlight holds
        // exactly what it lists.
        var listDiscarded = false
        func discardList() -> Bool {
            if !listDiscarded { listDiscarded = snapshots.discard() }
            return listDiscarded
        }
        func stop() async -> RunOutcome {
            _ = discardList()
            return await index.deleteAll() ? .stopped : .stoppedWithItemsLeft
        }
        // Whether Spotlight may be changed now: checked before every change,
        // and the saved list is deleted before the first.
        func mayChange() async -> Bool {
            guard !Task.isCancelled, await isCurrent(token, target) else { return false }
            return discardList()
        }
        // Whatever cancelled this run has already removed every item, or is
        // a run that starts by removing them.
        guard !Task.isCancelled else { return .stopped }
        // Each item the last complete run left and this library hasn't
        // accounted for yet, read before the list is deleted. Nil when
        // everything is replaced.
        var left = snapshots.itemsToUpdate()
        let updating = left != nil
        if !updating {
            guard discardList() else { return await stop() }
            // The library replaces whatever is there, so a failed removal
            // stops the run unmarked and the next check starts again.
            guard await index.deleteAll() else { return .stoppedWithItemsLeft }
        }
        // An unreadable library, or one an older version wrote, leaves
        // nothing and isn't marked done, so the next check tries again.
        guard let titles = loadTitles(target.libraryURL) else { return updating ? await stop() : .stopped }
        var items = [String: UInt64](minimumCapacity: titles.count)
        var batch: [LibrarySpotlightEntry] = []
        for title in titles {
            guard !Task.isCancelled else { return await stop() }
            guard let entry = LibrarySpotlightPlan.entry(for: title, domain: target.domain) else { continue }
            let fingerprint = LibrarySpotlightPlan.fingerprint(of: entry)
            items[title.contentId] = fingerprint
            // Already there as it is now.
            if left?.removeValue(forKey: title.contentId) == fingerprint { continue }
            batch.append(entry)
            guard batch.count == LibrarySpotlightPlan.batchSize else { continue }
            // Left without a marker, so the next check starts again.
            guard await mayChange(), (try? await index.index(batch)) != nil else { return await stop() }
            batch.removeAll(keepingCapacity: true)
        }
        if !batch.isEmpty {
            guard await mayChange(), (try? await index.index(batch)) != nil else { return await stop() }
        }
        // What's left is no longer in the library. Its identifiers are made
        // a batch at a time.
        var removed: [String] = []
        for contentID in (left ?? [:]).keys {
            guard !Task.isCancelled else { return await stop() }
            removed.append("\(target.domain)|\(contentID)")
            guard removed.count == LibrarySpotlightPlan.batchSize else { continue }
            guard await mayChange(), (try? await index.delete(identifiers: removed)) != nil else { return await stop() }
            removed.removeAll(keepingCapacity: true)
        }
        if !removed.isEmpty {
            guard await mayChange(), (try? await index.delete(identifiers: removed)) != nil else { return await stop() }
        }
        guard !Task.isCancelled, await isCurrent(token, target) else { return await stop() }
        // Nothing was added, changed or removed, so the saved list is still
        // there, still describes Spotlight and isn't written again.
        if !listDiscarded { return .completed(snapshot: snapshots.stamp) }
        return .completed(snapshot: snapshots.save(items))
    }

    /// Whether a run may add its next batch: it's still the latest work, and
    /// the viewer, setting and library are as it started. A change found
    /// here, before anything else noticed it, is acted on straight away.
    private func isCurrent(_ token: Int, _ target: LibrarySpotlightPlan.Target) -> Bool {
        guard token == generation else { return false }
        if currentDecision() == .index(target) { return true }
        revalidate()
        return false
    }

    private func runEnded(_ token: Int, marker: String?, snapshot: String?, leftItems: Bool) {
        // Whatever comes next must remove everything again before it
        // counts Spotlight as clean.
        if leftItems {
            stateKnown = false
            defaults.set(true, forKey: Self.removalPendingKey)
        }
        guard token == generation else {
            // Replaced before it could be marked done. Whatever replaced it
            // starts from nothing, and waits for this run to end before it
            // saves anything, so a list this run saved is deleted here.
            LibrarySpotlightSnapshot.discard(at: snapshotURL)
            return
        }
        work = nil
        runningMarker = nil
        // A request Spotlight made while this run was finishing counts
        // against it, even when the main actor hasn't heard of it yet.
        let forgotten = snapshotForgotten || lossRequests.withLock { $0 } != lossRequestsAtRunStart
        // The list is saved by now. Its stamp is next and the marker last:
        // a list or a stamp without a marker only means the next run
        // replaces everything.
        if marker != nil, let snapshot, !forgotten {
            defaults.set(snapshot, forKey: Self.snapshotKey)
        } else {
            // A run that stopped, couldn't save its list, or ran while
            // Spotlight asked for its items again leaves no list behind.
            defaults.removeObject(forKey: Self.snapshotKey)
            LibrarySpotlightSnapshot.discard(at: snapshotURL)
        }
        if let marker, !forgotten {
            defaults.set("\(marker)|\(indexToken)", forKey: Self.markerKey)
            // The run replaced everything after any request from Spotlight
            // for its items again, so that's answered, once the marker is
            // set. A run that only stopped doesn't answer it.
            LibrarySpotlightLossRecord.remove(at: lossURL)
        }
        if leftItems {
            scheduleRetry()
        } else if forgotten {
            // Spotlight asked for items again during this run, so it isn't
            // counted as done and a removal stays owed, whether the run
            // finished or stopped at a later batch and removed what it had
            // added. The library is added again by a retry rather than at
            // the next check, and the retries, which only a clean run or
            // removal renews, keep a request that comes during every run
            // from repeating for ever.
            scheduleRetry()
        } else {
            // Nothing the run didn't mean to leave is there: it finished, or
            // its last removal worked.
            removalConfirmed()
        }
    }

    private func removalEnded(_ token: Int, succeeded: Bool) {
        guard token == generation else { return }
        if succeeded {
            removalConfirmed()
            // Nothing is left, whatever Spotlight had lost or kept. The
            // record goes only once the list has: one that still can't be
            // deleted mustn't be trusted again.
            if LibrarySpotlightSnapshot.discard(at: snapshotURL) { LibrarySpotlightLossRecord.remove(at: lossURL) }
        } else {
            // A failed removal may have left items, so the next check
            // removes everything again, and a retry is scheduled.
            stateKnown = false
            scheduleRetry()
        }
    }

    private func removalConfirmed() {
        defaults.removeObject(forKey: Self.removalPendingKey)
        retryAttempt = 0
        cancelRetry()
    }

    /// Checks again after the next retry delay, unless other work starts
    /// first. Retries stop after the last delay until a removal works.
    private func scheduleRetry() {
        cancelRetry()
        guard retryAttempt < removalRetryDelays.count else { return }
        let delay = removalRetryDelays[retryAttempt]
        retryAttempt += 1
        let token = generation
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.generation == token else { return }
            self.retryTask = nil
            self.isRetrying = true
            self.revalidate()
            self.isRetrying = false
            // A check that started nothing, as when the Keychain can't answer
            // yet, still counts as a retry, and the next one waits longer.
            if self.generation == token, self.defaults.bool(forKey: Self.removalPendingKey) {
                self.scheduleRetry()
            }
        }
    }

    /// A removal or run is starting. One started by any check other than a
    /// retry (the switch, a viewer change, a library read, Vivid coming to
    /// the front) gets the full set of retries again; one a retry started
    /// keeps counting.
    private func startRemovalAttempt() {
        if !isRetrying { retryAttempt = 0 }
        cancelRetry()
    }

    private func cancelRetry() {
        retryTask?.cancel()
        retryTask = nil
    }

    private func workEnded(_ token: Int) {
        guard token == generation else { return }
        work = nil
    }

    /// Waits for a scheduled retry to fire and the work it starts. For tests.
    func waitForRetry() async {
        await retryTask?.value
        await waitUntilIdle()
    }

    /// Whether a retry of a failed removal is waiting. For tests.
    var isRetryScheduled: Bool { retryTask != nil }

    /// Retries used in the current set. For tests.
    var retriesUsed: Int { retryAttempt }

    /// Waits for the purge or run in progress, and any that follow it. For
    /// tests.
    func waitUntilIdle() async {
        while let current = work {
            await current.value
            if work == current { return }
        }
    }

    // MARK: Library

    /// The active profile's complete library file and when it was saved.
    static func currentLibraryFile() -> LibrarySpotlightPlan.LibraryFile? {
        guard let scope = StudiosNetworksStore.Scope.current, let url = scope.libraryURL,
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let modified = attributes[.modificationDate] as? Date
        else { return nil }
        return LibrarySpotlightPlan.LibraryFile(server: scope.server, profile: scope.profile, url: url, modified: modified)
    }

    /// Every title in a library file, or nil when it can't be read or an
    /// older version wrote it. Synchronous, so it runs off the main actor.
    nonisolated static func loadLibraryTitles(_ url: URL) -> [StudioLibraryDatabase.SearchTitle]? {
        guard let database = try? StudioLibraryDatabase(url: url, writable: false) else { return nil }
        defer { database.close() }
        guard database.meta("revision") == String(StudiosNetworksStore.indexRevision) else { return nil }
        // Nil when the read stops before the end, so part of a library is
        // never taken for all of it.
        return database.everySearchTitle()
    }
}
#endif
