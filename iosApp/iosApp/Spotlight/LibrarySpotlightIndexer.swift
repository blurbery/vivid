#if os(iOS)
import CoreSpotlight
import Foundation
import Observation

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
    func index(_ entries: [LibrarySpotlightEntry]) async throws
    /// Starts removing every item straight away; `completion` runs once
    /// they're gone (true) or the removal failed (false).
    func deleteAll(completion: @escaping @Sendable (Bool) -> Void)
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

    func deleteAll(completion: @escaping @Sendable (Bool) -> Void) {
        searchableIndex.deleteAllSearchableItems { error in completion(error == nil) }
    }
}

/// Adds the active profile's library to Spotlight on iPhone and iPad, when
/// Show Library in iPhone Search (iPad Search) is on and the Home Screen rules allow the viewer
/// (see `HomeScreenViewer`): the same rules as the Apple TV Top Shelf, so a
/// profile with a PIN, or one Vivid asks for when it opens, is never there.
///
/// `revalidate()` runs whenever the viewer may have changed. Anything other
/// than an allowed viewer with a library removes every item at once. An
/// allowed viewer whose library isn't the one last indexed is indexed again
/// from scratch, off the main actor, in batches that each check the viewer
/// first. The last complete index is remembered by a marker (a hash of the
/// viewer and the library file's date) in this device's standard defaults.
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

    init(
        index: any LibrarySpotlightIndexing,
        defaults: UserDefaults,
        preferences: LibrarySpotlightPreferences,
        viewer: @escaping @MainActor () -> Result<HomeScreenViewer, TopShelfAccess.Refusal>,
        libraryFile: @escaping @MainActor () -> LibrarySpotlightPlan.LibraryFile?,
        loadTitles: @escaping TitleLoader,
        indexToken: String = LibrarySpotlightIndexer.localIndexToken(),
        removalRetryDelays: [Duration] = LibrarySpotlightIndexer.defaultRemovalRetryDelays
    ) {
        self.indexToken = indexToken
        self.removalRetryDelays = removalRetryDelays
        self.index = index
        self.defaults = defaults
        self.preferences = preferences
        self.viewer = viewer
        self.libraryFile = libraryFile
        self.loadTitles = loadTitles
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
            if runningMarker != nil || !stateKnown || defaults.string(forKey: Self.markerKey) != nil
                || defaults.bool(forKey: Self.removalPendingKey) {
                purge()
            }
        case .index(let target):
            if runningMarker == target.marker { return }
            if runningMarker == nil, defaults.string(forKey: Self.markerKey) == storedMarker(for: target) {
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

    /// A completed library read replaced the library file.
    func libraryDidChange() {
        revalidate()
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
        runningMarker = target.marker
        stateKnown = true
        defaults.removeObject(forKey: Self.markerKey)
        // The run starts by removing everything, so a removal is owed until
        // that works.
        defaults.set(true, forKey: Self.removalPendingKey)
        startRemovalAttempt()
        let index = self.index
        let loadTitles = self.loadTitles
        work = Task.detached(priority: .utility) {
            // The run before cleans up after itself first.
            await previous?.value
            let outcome = await self.run(target, token: token, index: index, loadTitles: loadTitles)
            await self.runEnded(token, marker: outcome == .completed ? target.marker : nil,
                                leftItems: outcome == .stoppedWithItemsLeft)
        }
    }

    enum RunOutcome: Equatable, Sendable {
        /// Every title was added for a viewer who is still current.
        case completed
        /// The run stopped and Spotlight holds none of its items.
        case stopped
        /// The run stopped and removing its items failed, so some may remain.
        case stoppedWithItemsLeft
    }

    /// Replaces Spotlight's items with the target's library. A run that stops
    /// early removes what it added, and says when that removal failed.
    private nonisolated func run(
        _ target: LibrarySpotlightPlan.Target,
        token: Int,
        index: any LibrarySpotlightIndexing,
        loadTitles: TitleLoader
    ) async -> RunOutcome {
        func stop() async -> RunOutcome {
            await index.deleteAll() ? .stopped : .stoppedWithItemsLeft
        }
        // Whatever cancelled this run has already removed every item.
        guard !Task.isCancelled else { return .stopped }
        // The library replaces whatever is there, so a failed removal stops
        // the run unmarked and the next check starts again.
        guard await index.deleteAll() else { return .stoppedWithItemsLeft }
        // An unreadable library, or one an older version wrote, adds nothing
        // and isn't marked done, so the next check tries again.
        guard let titles = loadTitles(target.libraryURL) else { return .stopped }
        var start = titles.startIndex
        while start < titles.endIndex {
            guard !Task.isCancelled, await isCurrent(token, target) else { return await stop() }
            let end = min(start + LibrarySpotlightPlan.batchSize, titles.endIndex)
            let batch = titles[start..<end].compactMap { LibrarySpotlightPlan.entry(for: $0, domain: target.domain) }
            do {
                try await index.index(batch)
            } catch {
                // Left without a marker, so the next check starts again.
                return await stop()
            }
            start = end
        }
        guard !Task.isCancelled, await isCurrent(token, target) else { return await stop() }
        return .completed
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

    private func runEnded(_ token: Int, marker: String?, leftItems: Bool) {
        // Whatever comes next must remove everything again before it
        // counts Spotlight as clean.
        if leftItems {
            stateKnown = false
            defaults.set(true, forKey: Self.removalPendingKey)
        }
        guard token == generation else { return }
        work = nil
        runningMarker = nil
        if let marker { defaults.set("\(marker)|\(indexToken)", forKey: Self.markerKey) }
        if leftItems {
            scheduleRetry()
        } else {
            // The run's first removal worked, so nothing it didn't add is left.
            removalConfirmed()
        }
    }

    private func removalEnded(_ token: Int, succeeded: Bool) {
        guard token == generation else { return }
        if succeeded {
            removalConfirmed()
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
        return database.searchTitles()
    }
}
#endif
