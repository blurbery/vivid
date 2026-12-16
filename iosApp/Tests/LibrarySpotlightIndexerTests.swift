#if os(iOS)
import CoreSpotlight
import UniformTypeIdentifiers
import XCTest
@testable import Vivid

/// Spotlight holds the active profile's library only while Show Library in
/// iPhone Search (iPad Search) is on and the Home Screen rules allow the viewer. These cover
/// when items are removed or added, what an item holds, and that a tapped
/// item opens only for the viewer it was added for.
@MainActor
final class LibrarySpotlightIndexerTests: XCTestCase {
    // MARK: Removing

    func testTimeAwayLaunchSettingKeepsSpotlightEmpty() {
        let viewer = HomeScreenViewer(serverID: "server", savedAccountID: "account", profileID: "profile", accountEpoch: "epoch")
        XCTAssertEqual(LibrarySpotlightPlan.spotlightViewer(.success(viewer), launchBehavior: .afterOneHour), .failure(.awayLock))
        XCTAssertEqual(LibrarySpotlightPlan.spotlightViewer(.success(viewer), launchBehavior: .afterTwelveHours), .failure(.awayLock))
        XCTAssertEqual(LibrarySpotlightPlan.spotlightViewer(.success(viewer), launchBehavior: .automatic), .success(viewer))
        XCTAssertEqual(LibrarySpotlightPlan.spotlightViewer(.failure(.launchAsks), launchBehavior: .automatic), .failure(.launchAsks))
    }

    func testRunStopsUnmarkedWhenItsFirstRemovalFails() async throws {
        let harness = try Harness()
        defer { harness.tearDown() }
        harness.index.deleteSucceeds = false
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        XCTAssertEqual(harness.index.calls, [.deleteAll], "nothing is added over items that weren't removed")
        XCTAssertNil(harness.defaults.string(forKey: LibrarySpotlightIndexer.markerKey))

        harness.index.deleteSucceeds = true
        harness.index.clearCalls()
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        XCTAssertEqual(harness.index.calls.first, .deleteAll)
        XCTAssertEqual(harness.index.batchSizes, [1])
        XCTAssertNotNil(harness.defaults.string(forKey: LibrarySpotlightIndexer.markerKey))
    }

    func testFailedRemovalIsTriedAgainOnTheNextCheck() async throws {
        let harness = try Harness(enabled: false)
        defer { harness.tearDown() }
        harness.index.deleteSucceeds = false
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        XCTAssertEqual(harness.index.calls, [.deleteAll])

        harness.index.deleteSucceeds = true
        harness.index.clearCalls()
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        XCTAssertEqual(harness.index.calls, [.deleteAll], "a removal that failed is tried again")

        harness.index.clearCalls()
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        XCTAssertEqual(harness.index.calls, [])
    }


    func testFailedRemovalIsRetriedWhileVividIsOpen() async throws {
        let harness = try Harness(enabled: false, removalRetryDelays: [.milliseconds(1), .milliseconds(1)])
        defer { harness.tearDown() }
        harness.index.deleteSucceeds = false
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        XCTAssertTrue(harness.defaults.bool(forKey: LibrarySpotlightIndexer.removalPendingKey))
        XCTAssertTrue(harness.indexer.isRetryScheduled)

        harness.index.deleteSucceeds = true
        await harness.indexer.waitForRetry()
        XCTAssertEqual(harness.index.calls, [.deleteAll, .deleteAll], "retried without waiting for another check")
        XCTAssertFalse(harness.defaults.bool(forKey: LibrarySpotlightIndexer.removalPendingKey))
        XCTAssertFalse(harness.indexer.isRetryScheduled)
    }

    func testRetriesStopAfterTheLastDelay() async throws {
        let harness = try Harness(enabled: false, removalRetryDelays: [.milliseconds(1)])
        defer { harness.tearDown() }
        harness.index.deleteSucceeds = false
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        await harness.indexer.waitForRetry()
        XCTAssertEqual(harness.index.calls, [.deleteAll, .deleteAll])
        XCTAssertFalse(harness.indexer.isRetryScheduled)
        XCTAssertTrue(harness.defaults.bool(forKey: LibrarySpotlightIndexer.removalPendingKey),
                      "still pending, so the next check tries again")
    }

    func testRunThatLeftItemsIsRetried() async throws {
        let harness = try Harness(removalRetryDelays: [.milliseconds(1)])
        defer { harness.tearDown() }
        harness.index.deleteSucceeds = false
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        XCTAssertTrue(harness.defaults.bool(forKey: LibrarySpotlightIndexer.removalPendingKey))

        harness.index.deleteSucceeds = true
        await harness.indexer.waitForRetry()
        XCTAssertEqual(harness.index.batchSizes, [1])
        XCTAssertNotNil(harness.defaults.string(forKey: LibrarySpotlightIndexer.markerKey))
        XCTAssertFalse(harness.defaults.bool(forKey: LibrarySpotlightIndexer.removalPendingKey))
    }

    /// A retry whose check can't start, as before the Keychain answers,
    /// moves on to the next delay, and the retries still stop after the last.
    func testRetryThatStartsNothingMovesToTheNextDelay() async throws {
        let harness = try Harness(removalRetryDelays: [.milliseconds(1), .milliseconds(1)])
        defer { harness.tearDown() }
        harness.index.deleteSucceeds = false
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        XCTAssertTrue(harness.indexer.isRetryScheduled)

        harness.viewerResult = .failure(.keychainUnavailable)
        harness.index.clearCalls()
        await harness.indexer.waitForRetry()
        XCTAssertEqual(harness.index.calls, [], "nothing runs while the Keychain can't answer")
        XCTAssertTrue(harness.indexer.isRetryScheduled, "the second delay is still to come")

        await harness.indexer.waitForRetry()
        XCTAssertFalse(harness.indexer.isRetryScheduled, "no retries past the last delay")
        XCTAssertTrue(harness.defaults.bool(forKey: LibrarySpotlightIndexer.removalPendingKey))

        harness.viewerResult = .success(Harness.viewer)
        harness.index.deleteSucceeds = true
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        XCTAssertEqual(harness.index.batchSizes, [1], "the next check runs it")
        XCTAssertFalse(harness.defaults.bool(forKey: LibrarySpotlightIndexer.removalPendingKey))
    }

    /// A new removal from a user or viewer change gets its own retries, even
    /// after an earlier failure used them all.
    func testNewRemovalGetsItsOwnRetries() async throws {
        // One retry, which never fires during the test.
        let harness = try Harness(enabled: false, removalRetryDelays: [.seconds(60)])
        defer { harness.tearDown() }
        harness.index.deleteSucceeds = false
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        XCTAssertEqual(harness.indexer.retriesUsed, 1, "the only retry is waiting")

        harness.indexer.setEnabled(true)
        harness.indexer.setEnabled(false)
        await harness.indexer.waitUntilIdle()
        XCTAssertEqual(harness.indexer.retriesUsed, 1, "turning it off again starts a new set of retries")
        XCTAssertTrue(harness.indexer.isRetryScheduled)
    }

    /// A removal that worked doesn't count as done when the run it cancelled
    /// then failed to remove what it had added.
    func testRemovalAfterACancelledRunThatLeftItemsStaysPending() async throws {
        let titles = (0..<1_200).map {
            StudioLibraryDatabase.SearchTitle(contentId: "id-\($0)", type: "Movie", title: "Title \($0)", year: nil)
        }
        let harness = try Harness(titles: titles, removalRetryDelays: [.seconds(60)])
        defer { harness.tearDown() }
        // The run's first removal and the purge work; the run's clean-up fails.
        harness.index.queueDeleteResults([true, true, false])
        harness.index.afterIndex = { [harness] in
            await MainActor.run { harness.viewerResult = .failure(.savedProfileLocked) }
        }

        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        XCTAssertEqual(harness.index.calls.filter { $0 == .deleteAll }.count, 3)
        XCTAssertTrue(harness.defaults.bool(forKey: LibrarySpotlightIndexer.removalPendingKey))
        XCTAssertTrue(harness.indexer.isRetryScheduled)
    }

    /// Turning it off saves the choice at once; the removal counts as done
    /// only once Spotlight confirms it, even across a restart.
    func testPendingRemovalIsKeptUntilConfirmedAcrossARestart() async throws {
        let harness = try Harness()
        defer { harness.tearDown() }
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        XCTAssertFalse(harness.defaults.bool(forKey: LibrarySpotlightIndexer.removalPendingKey))

        harness.index.deleteSucceeds = false
        harness.indexer.setEnabled(false)
        await harness.indexer.waitUntilIdle()
        XCTAssertEqual(harness.defaults.object(forKey: LibrarySpotlightPreferences.storageKey) as? Bool, false)
        XCTAssertTrue(harness.defaults.bool(forKey: LibrarySpotlightIndexer.removalPendingKey))
        XCTAssertFalse(harness.index.items.isEmpty)

        harness.index.deleteSucceeds = true
        harness.index.clearCalls()
        let relaunched = harness.makeIndexer()
        relaunched.revalidate()
        await relaunched.waitUntilIdle()
        XCTAssertEqual(harness.index.calls, [.deleteAll])
        XCTAssertTrue(harness.index.items.isEmpty)
        XCTAssertFalse(harness.defaults.bool(forKey: LibrarySpotlightIndexer.removalPendingKey))
    }

    func testOffRemovesEverythingOnceAndNeverIndexes() async throws {
        let harness = try Harness(enabled: false)
        defer { harness.tearDown() }

        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        // Nothing says what an earlier launch left, so it's removed.
        XCTAssertEqual(harness.index.calls, [.deleteAll])

        harness.index.clearCalls()
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        XCTAssertEqual(harness.index.calls, [], "nothing indexed since, so nothing to remove")
        XCTAssertNil(harness.defaults.string(forKey: LibrarySpotlightIndexer.markerKey))
    }

    func testRefusedViewerRemovesEverything() async throws {
        let harness = try Harness()
        defer { harness.tearDown() }
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        XCTAssertFalse(harness.index.items.isEmpty)

        harness.index.clearCalls()
        harness.viewerResult = .failure(.savedProfileLocked)
        harness.indexer.revalidate()
        // The removal starts before anything is awaited.
        XCTAssertEqual(harness.index.calls, [.deleteAll])
        await harness.indexer.waitUntilIdle()
        XCTAssertEqual(harness.index.calls, [.deleteAll])
        XCTAssertTrue(harness.index.items.isEmpty)
        XCTAssertNil(harness.defaults.string(forKey: LibrarySpotlightIndexer.markerKey))
    }

    func testLibraryOfAnotherProfileIsNotIndexed() async throws {
        let harness = try Harness()
        defer { harness.tearDown() }
        harness.library = Harness.libraryFile(profile: "other-profile")

        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        XCTAssertEqual(harness.index.calls, [.deleteAll])
        XCTAssertTrue(harness.index.items.isEmpty)
    }

    func testTurningOffRemovesEverything() async throws {
        let harness = try Harness()
        defer { harness.tearDown() }
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()

        harness.index.clearCalls()
        harness.indexer.setEnabled(false)
        await harness.indexer.waitUntilIdle()
        XCTAssertFalse(harness.preferences.isEnabled)
        XCTAssertEqual(harness.defaults.object(forKey: LibrarySpotlightPreferences.storageKey) as? Bool, false)
        XCTAssertEqual(harness.index.calls, [.deleteAll])
        XCTAssertTrue(harness.index.items.isEmpty)
        XCTAssertNil(harness.defaults.string(forKey: LibrarySpotlightIndexer.markerKey))
    }

    /// On when nothing is saved, as on a device updating from a build where
    /// it was off by default and never touched. Turning it off sticks.
    func testPreferenceIsOnUntilTurnedOff() throws {
        let suiteName = "vivid.tests.spotlight-preference.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertTrue(LibrarySpotlightPreferences(defaults: defaults).isEnabled)
        XCTAssertNil(defaults.object(forKey: LibrarySpotlightPreferences.storageKey))
        LibrarySpotlightPreferences(defaults: defaults).setEnabled(false)
        XCTAssertFalse(LibrarySpotlightPreferences(defaults: defaults).isEnabled)
        LibrarySpotlightPreferences(defaults: defaults).setEnabled(true)
        XCTAssertTrue(LibrarySpotlightPreferences(defaults: defaults).isEnabled)
    }

    // MARK: Adding

    func testAllowedViewerGetsScopedItemsWithOnlyTitleDescriptionAndType() async throws {
        let harness = try Harness(titles: [
            .init(contentId: "movie-1", type: "Movie", title: "Interstellar", year: 2014),
            .init(contentId: "series-1", type: "series", title: "Severance", year: nil),
            .init(contentId: "blank", type: "Movie", title: "  ", year: 2020),
        ])
        defer { harness.tearDown() }

        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()

        let domain = LibrarySpotlightPlan.domain(for: Harness.viewer)
        XCTAssertEqual(domain.count, 64, "a SHA-256 in hex")
        for raw in [Harness.viewer.serverID, Harness.viewer.savedAccountID, Harness.viewer.profileID] {
            XCTAssertFalse(domain.contains(raw), "no raw ID in the domain")
        }
        XCTAssertEqual(harness.index.calls, [.deleteAll, .index(["\(domain)|movie-1", "\(domain)|series-1"])])

        let entries = harness.index.items
        XCTAssertEqual(entries.map(\.title), ["Interstellar", "Severance"])
        XCTAssertEqual(entries.map(\.description), ["Movie · 2014", "Series"])
        XCTAssertEqual(entries.map(\.kind), [.movie, .series])
        XCTAssertTrue(entries.allSatisfy { $0.domainIdentifier == domain })

        let item = LibrarySpotlightPlan.searchableItem(for: entries[0])
        XCTAssertEqual(item.uniqueIdentifier, "\(domain)|movie-1")
        XCTAssertEqual(item.domainIdentifier, domain)
        XCTAssertEqual(item.expirationDate, Date.distantFuture)
        let attributes = item.attributeSet
        XCTAssertEqual(attributes.title, "Interstellar")
        XCTAssertEqual(attributes.displayName, "Interstellar")
        XCTAssertEqual(attributes.contentDescription, "Movie · 2014")
        XCTAssertEqual(attributes.contentType, UTType.movie.identifier)
        XCTAssertNil(attributes.thumbnailData)
        XCTAssertNil(attributes.thumbnailURL)
        XCTAssertNil(attributes.contentURL)
        XCTAssertNil(attributes.keywords)
        XCTAssertEqual(LibrarySpotlightPlan.searchableItem(for: entries[1]).attributeSet.contentType,
                       UTType.content.identifier)

        guard case .index(let target) = LibrarySpotlightPlan.decide(
            isEnabled: true, viewer: .success(Harness.viewer), library: harness.library
        ) else { return XCTFail("the viewer is allowed") }
        XCTAssertEqual(harness.defaults.string(forKey: LibrarySpotlightIndexer.markerKey),
                       harness.indexer.storedMarker(for: target))
        XCTAssertNotEqual(harness.indexer.storedMarker(for: target), target.marker,
                          "the marker names this device's copy of the index")
    }

    func testLargeLibraryIsAddedInBatches() async throws {
        let titles = (0..<1_201).map {
            StudioLibraryDatabase.SearchTitle(contentId: "id-\($0)", type: "Movie", title: "Title \($0)", year: 2000)
        }
        let harness = try Harness(titles: titles)
        defer { harness.tearDown() }

        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        XCTAssertEqual(harness.index.batchSizes, [500, 500, 201])
        XCTAssertEqual(harness.index.items.count, 1_201)
    }

    func testViewerChangeRemovesThenIndexesTheNewViewer() async throws {
        let harness = try Harness()
        defer { harness.tearDown() }
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()

        let other = HomeScreenViewer(serverID: Harness.viewer.serverID, savedAccountID: "account-2",
                                     profileID: "profile-2", accountEpoch: "epoch-2")
        harness.viewerResult = .success(other)
        harness.library = Harness.libraryFile(profile: "profile-2")
        harness.index.clearCalls()
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()

        let domain = LibrarySpotlightPlan.domain(for: other)
        XCTAssertNotEqual(domain, LibrarySpotlightPlan.domain(for: Harness.viewer))
        XCTAssertEqual(harness.index.calls.first, .deleteAll)
        XCTAssertEqual(harness.index.calls.count, 2)
        XCTAssertFalse(harness.index.items.isEmpty)
        XCTAssertTrue(harness.index.items.allSatisfy { $0.uniqueIdentifier.hasPrefix("\(domain)|") })
    }

    func testViewerChangeDuringARunStopsItAndRemovesWhatItAdded() async throws {
        let titles = (0..<1_200).map {
            StudioLibraryDatabase.SearchTitle(contentId: "id-\($0)", type: "Movie", title: "Title \($0)", year: nil)
        }
        let harness = try Harness(titles: titles)
        defer { harness.tearDown() }
        // The profile gets a PIN once the first batch is in.
        harness.index.afterIndex = { [harness] in
            await MainActor.run { harness.viewerResult = .failure(.savedProfileLocked) }
        }

        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        XCTAssertEqual(harness.index.batchSizes, [500], "the next batch checks the viewer first")
        XCTAssertTrue(harness.index.items.isEmpty)
        XCTAssertNil(harness.defaults.string(forKey: LibrarySpotlightIndexer.markerKey))
    }

    func testSameViewerAndLibraryAreNotIndexedAgain() async throws {
        let harness = try Harness()
        defer { harness.tearDown() }
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()

        harness.index.clearCalls()
        harness.indexer.revalidate()
        harness.indexer.libraryDidChange()
        await harness.indexer.waitUntilIdle()
        XCTAssertEqual(harness.index.calls, [])

        // A later launch reads the marker this one saved.
        let relaunched = harness.makeIndexer()
        relaunched.revalidate()
        await relaunched.waitUntilIdle()
        XCTAssertEqual(harness.index.calls, [])

        // A library read that replaces the file indexes it again.
        harness.library = Harness.libraryFile(modified: Date(timeIntervalSince1970: 2_000_000))
        harness.indexer.libraryDidChange()
        await harness.indexer.waitUntilIdle()
        XCTAssertEqual(harness.index.calls.first, .deleteAll)
        XCTAssertEqual(harness.index.calls.count, 2)
    }

    // MARK: Opening

    func testOnlyAnIdentifierOfTheCurrentDomainOpens() {
        let domain = LibrarySpotlightPlan.domain(for: Harness.viewer)
        let otherDomain = LibrarySpotlightPlan.hash(["server", "account-2", "profile-2"])

        XCTAssertEqual(LibrarySpotlightIndexer.deepLink(forSpotlightIdentifier: "\(domain)|movie-1", currentDomain: domain),
                       URL(string: "vivid://item/movie-1"))
        XCTAssertEqual(LibrarySpotlightIndexer.deepLink(forSpotlightIdentifier: "\(domain)|a/b", currentDomain: domain),
                       URL(string: "vivid://item/a%2Fb"), "the ID stays one path segment")
        XCTAssertNil(LibrarySpotlightIndexer.deepLink(forSpotlightIdentifier: "\(otherDomain)|movie-1", currentDomain: domain))
        XCTAssertNil(LibrarySpotlightIndexer.deepLink(forSpotlightIdentifier: "\(domain)|movie-1", currentDomain: nil))
        XCTAssertNil(LibrarySpotlightIndexer.deepLink(forSpotlightIdentifier: "\(domain)|", currentDomain: domain))
        XCTAssertNil(LibrarySpotlightIndexer.deepLink(forSpotlightIdentifier: "movie-1", currentDomain: domain))
    }

    func testCurrentDomainNeedsTheSwitchAndAnAllowedViewer() throws {
        let harness = try Harness()
        defer { harness.tearDown() }
        XCTAssertEqual(harness.indexer.currentDomain(), LibrarySpotlightPlan.domain(for: Harness.viewer))

        harness.viewerResult = .failure(.launchAsks)
        XCTAssertNil(harness.indexer.currentDomain())

        harness.viewerResult = .success(Harness.viewer)
        harness.preferences.setEnabled(false)
        XCTAssertNil(harness.indexer.currentDomain())
    }
}

// MARK: Test doubles

/// Records what reaches Spotlight and keeps the items as Spotlight would.
private final class RecordingSpotlightIndex: LibrarySpotlightIndexing, @unchecked Sendable {
    enum Call: Equatable {
        case deleteAll
        case index([String])
    }

    private let lock = NSLock()
    private var recorded: [Call] = []
    private var stored: [LibrarySpotlightEntry] = []
    private var hook: (@Sendable () async -> Void)?

    var calls: [Call] { lock.withLock { recorded } }
    var items: [LibrarySpotlightEntry] { lock.withLock { stored } }
    var batchSizes: [Int] {
        calls.compactMap { call in
            if case .index(let ids) = call { return ids.count }
            return nil
        }
    }

    /// Runs after each batch is added.
    var afterIndex: (@Sendable () async -> Void)? {
        get { lock.withLock { hook } }
        set { lock.withLock { hook = newValue } }
    }

    func clearCalls() {
        lock.withLock { recorded = [] }
    }

    func index(_ entries: [LibrarySpotlightEntry]) async throws {
        lock.withLock {
            recorded.append(.index(entries.map(\.uniqueIdentifier)))
            stored.append(contentsOf: entries)
        }
        await afterIndex?()
    }

    private var deleteResult = true
    var deleteSucceeds: Bool {
        get { lock.withLock { deleteResult } }
        set { lock.withLock { deleteResult = newValue } }
    }

    private var queuedDeleteResults: [Bool] = []
    /// Results for the next removals, in order, before `deleteSucceeds`.
    func queueDeleteResults(_ results: [Bool]) {
        lock.withLock { queuedDeleteResults = results }
    }

    func deleteAll(completion: @escaping @Sendable (Bool) -> Void) {
        let succeeds = lock.withLock {
            recorded.append(.deleteAll)
            let result = queuedDeleteResults.isEmpty ? deleteResult : queuedDeleteResults.removeFirst()
            if result { stored = [] }
            return result
        }
        completion(succeeds)
    }
}

/// An indexer with its viewer, library and defaults in the test's hands.
@MainActor
private final class Harness {
    static let viewer = HomeScreenViewer(serverID: "server", savedAccountID: "account-1",
                                         profileID: "profile-1", accountEpoch: "epoch-1")

    static func libraryFile(
        profile: String = "profile-1",
        modified: Date = Date(timeIntervalSince1970: 1_000_000)
    ) -> LibrarySpotlightPlan.LibraryFile {
        LibrarySpotlightPlan.LibraryFile(server: "server", profile: profile,
                                         url: URL(fileURLWithPath: "/tmp/library-\(profile).sqlite"), modified: modified)
    }

    let index = RecordingSpotlightIndex()
    let suiteName: String
    let defaults: UserDefaults
    let preferences: LibrarySpotlightPreferences
    let titles: [StudioLibraryDatabase.SearchTitle]
    let removalRetryDelays: [Duration]
    var viewerResult: Result<HomeScreenViewer, TopShelfAccess.Refusal>
    var library: LibrarySpotlightPlan.LibraryFile?
    private(set) var indexer: LibrarySpotlightIndexer!

    /// No retries unless a test asks, so a failed removal waits for the
    /// next check.
    init(enabled: Bool = true, titles: [StudioLibraryDatabase.SearchTitle] = [
        .init(contentId: "movie-1", type: "Movie", title: "Interstellar", year: 2014),
    ], removalRetryDelays: [Duration] = []) throws {
        self.removalRetryDelays = removalRetryDelays
        let suiteName = "vivid.tests.spotlight.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let preferences = LibrarySpotlightPreferences(defaults: defaults)
        preferences.setEnabled(enabled)
        self.suiteName = suiteName
        self.defaults = defaults
        self.preferences = preferences
        self.titles = titles
        viewerResult = .success(Harness.viewer)
        library = Harness.libraryFile()
        indexer = makeIndexer()
    }

    func makeIndexer() -> LibrarySpotlightIndexer {
        let titles = titles
        return LibrarySpotlightIndexer(
            index: index,
            defaults: defaults,
            preferences: preferences,
            viewer: { [unowned self] in self.viewerResult },
            libraryFile: { [unowned self] in self.library },
            loadTitles: { _ in titles },
            removalRetryDelays: removalRetryDelays
        )
    }

    func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
    }
}
#endif
