#if os(iOS)
import CoreSpotlight
import CryptoKit
import SQLite3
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

        // A library read that replaces the file with the same titles is
        // checked again, and changes nothing.
        harness.library = Harness.libraryFile(modified: Date(timeIntervalSince1970: 2_000_000))
        harness.indexer.libraryDidChange()
        await harness.indexer.waitUntilIdle()
        XCTAssertEqual(harness.index.calls, [])
        XCTAssertEqual(harness.defaults.string(forKey: LibrarySpotlightIndexer.markerKey), harness.storedMarker())
    }

    // MARK: Updating

    /// A library read changes Spotlight only for the titles that were added,
    /// changed or removed since the last complete run.
    func testLibraryReadChangesOnlyTheTitlesThatChanged() async throws {
        let harness = try Harness(titles: [
            .init(contentId: "kept", type: "Movie", title: "Kept", year: 2001),
            .init(contentId: "renamed", type: "Movie", title: "Old Name", year: 2002),
            .init(contentId: "redated", type: "Movie", title: "Redated", year: 2003),
            .init(contentId: "retyped", type: "Movie", title: "Retyped", year: 2004),
            .init(contentId: "removed", type: "Series", title: "Removed", year: 2005),
        ])
        defer { harness.tearDown() }
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        XCTAssertEqual(harness.index.calls.first, .deleteAll, "the first run replaces whatever is there")
        XCTAssertEqual(harness.index.batchSizes, [5])

        harness.titles = [
            .init(contentId: "kept", type: "Movie", title: "Kept", year: 2001),
            .init(contentId: "renamed", type: "Movie", title: "New Name", year: 2002),
            .init(contentId: "redated", type: "Movie", title: "Redated", year: 2013),
            .init(contentId: "retyped", type: "Series", title: "Retyped", year: 2004),
            .init(contentId: "added", type: "Series", title: "Added", year: 2020),
        ]
        harness.library = Harness.libraryFile(modified: Date(timeIntervalSince1970: 2_000_000))
        harness.index.clearCalls()
        harness.indexer.libraryDidChange()
        await harness.indexer.waitUntilIdle()

        let domain = LibrarySpotlightPlan.domain(for: Harness.viewer)
        XCTAssertEqual(harness.index.calls, [
            .index(["renamed", "redated", "retyped", "added"].map { "\(domain)|\($0)" }),
            .delete(["\(domain)|removed"]),
        ])
        XCTAssertEqual(harness.index.items.map(\.title), ["Kept", "New Name", "Redated", "Retyped", "Added"])
        XCTAssertEqual(harness.index.items.map(\.description),
                       ["Movie · 2001", "Movie · 2002", "Movie · 2013", "Series · 2004", "Series · 2020"])
        XCTAssertEqual(harness.defaults.string(forKey: LibrarySpotlightIndexer.markerKey), harness.storedMarker())
        XCTAssertFalse(harness.defaults.bool(forKey: LibrarySpotlightIndexer.removalPendingKey))

        // The list this run saved is what the next read is compared with.
        harness.titles = Array(harness.titles.dropLast())
        harness.library = Harness.libraryFile(modified: Date(timeIntervalSince1970: 3_000_000))
        harness.index.clearCalls()
        let relaunched = harness.makeIndexer()
        relaunched.revalidate()
        await relaunched.waitUntilIdle()
        XCTAssertEqual(harness.index.calls, [.delete(["\(domain)|added"])], "a later launch updates too")
    }

    /// A read that only replaced the file leaves Spotlight and the saved
    /// list alone, and marks the new file done.
    func testUnchangedLibraryWithANewDateChangesNothing() async throws {
        let harness = try Harness()
        defer { harness.tearDown() }
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        let saved = try Data(contentsOf: harness.snapshotURL)
        let stamp = try XCTUnwrap(harness.defaults.string(forKey: LibrarySpotlightIndexer.snapshotKey))

        harness.library = Harness.libraryFile(modified: Date(timeIntervalSince1970: 2_000_000))
        harness.index.clearCalls()
        harness.indexer.libraryDidChange()
        await harness.indexer.waitUntilIdle()
        XCTAssertEqual(harness.index.calls, [])
        XCTAssertEqual(harness.defaults.string(forKey: LibrarySpotlightIndexer.markerKey), harness.storedMarker())
        XCTAssertEqual(try Data(contentsOf: harness.snapshotURL), saved, "the list isn't written again")
        XCTAssertEqual(harness.defaults.string(forKey: LibrarySpotlightIndexer.snapshotKey), stamp)

        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        XCTAssertEqual(harness.index.calls, [], "the new file is marked done")

        harness.titles.append(.init(contentId: "movie-2", type: "Movie", title: "Arrival", year: 2016))
        harness.library = Harness.libraryFile(modified: Date(timeIntervalSince1970: 3_000_000))
        harness.indexer.libraryDidChange()
        await harness.indexer.waitUntilIdle()
        XCTAssertEqual(harness.index.batchSizes, [1], "the list still stands for what's there")
        XCTAssertFalse(harness.index.calls.contains(.deleteAll))
    }

    /// The counts behind the change: a read that touched 20 of 10,000 titles
    /// used to remove everything and add all 10,000 again.
    func testTwentyChangesInTenThousandTitles() async throws {
        func title(_ number: Int, name: String? = nil) -> StudioLibraryDatabase.SearchTitle {
            .init(contentId: "id-\(number)", type: "Movie", title: name ?? "Title \(number)", year: 2000)
        }
        let harness = try Harness(titles: (0..<10_000).map { title($0) })
        defer { harness.tearDown() }
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        // What every library read cost before, and the first one still does.
        XCTAssertEqual(harness.index.counts, .init(deleteAll: 1, indexCalls: 20, indexed: 10_000, deleteCalls: 0, deleted: 0))
        print("Spotlight full run, 10,000 titles: \(harness.index.counts)")

        // 7 renamed, 5 removed, 8 added.
        var titles = harness.titles
        for number in stride(from: 100, to: 800, by: 100) { titles[number] = title(number, name: "Renamed \(number)") }
        titles.removeAll { ["id-1500", "id-2500", "id-3500", "id-4500", "id-5500"].contains($0.contentId) }
        titles.append(contentsOf: (10_000..<10_008).map { title($0) })
        harness.titles = titles
        harness.library = Harness.libraryFile(modified: Date(timeIntervalSince1970: 2_000_000))
        harness.index.clearCalls()
        harness.indexer.libraryDidChange()
        await harness.indexer.waitUntilIdle()
        XCTAssertEqual(harness.index.counts, .init(deleteAll: 0, indexCalls: 1, indexed: 15, deleteCalls: 1, deleted: 5))
        print("Spotlight update, 20 changes in 10,000 titles: \(harness.index.counts)")
        XCTAssertEqual(harness.index.items.count, 10_003)
        XCTAssertEqual(Set(harness.index.items.map(\.title)), Set(titles.map(\.title)))
    }

    /// An update that fails partway removes everything, and the next check
    /// starts from nothing rather than from a mix of two libraries.
    func testUpdateThatFailsPartwayIsFollowedByAFullReindex() async throws {
        let harness = try Harness(titles: (0..<1_200).map {
            .init(contentId: "id-\($0)", type: "Movie", title: "Title \($0)", year: nil)
        })
        defer { harness.tearDown() }
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()

        harness.titles = (0..<1_200).map { .init(contentId: "id-\($0)", type: "Movie", title: "Renamed \($0)", year: nil) }
        harness.library = Harness.libraryFile(modified: Date(timeIntervalSince1970: 2_000_000))
        harness.index.clearCalls()
        // The first batch goes in and the second fails.
        harness.index.queueIndexResults([true, false])
        harness.indexer.libraryDidChange()
        await harness.indexer.waitUntilIdle()
        XCTAssertEqual(harness.index.batchSizes, [500, 500])
        XCTAssertEqual(harness.index.calls.last, .deleteAll)
        XCTAssertTrue(harness.index.items.isEmpty)
        XCTAssertNil(harness.defaults.string(forKey: LibrarySpotlightIndexer.markerKey))
        XCTAssertNil(harness.defaults.string(forKey: LibrarySpotlightIndexer.snapshotKey))
        XCTAssertFalse(harness.snapshotExists, "a run that failed leaves no list")

        try await harness.assertNextRunReplacesEverything()
    }

    /// Defaults reach the disk some time after they're set, so a crash can
    /// bring back the marker and stamp of the last complete run. After an
    /// update that changed part of Spotlight and then removed everything,
    /// those would still match each other. The list's file is what's gone.
    func testStaleDefaultsAfterAPartialUpdateDoNotStandForSpotlight() async throws {
        let harness = try Harness(titles: (0..<1_200).map {
            .init(contentId: "id-\($0)", type: "Movie", title: "Title \($0)", year: nil)
        })
        defer { harness.tearDown() }
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        let marker = try XCTUnwrap(harness.defaults.string(forKey: LibrarySpotlightIndexer.markerKey))
        let stamp = try XCTUnwrap(harness.defaults.string(forKey: LibrarySpotlightIndexer.snapshotKey))
        XCTAssertEqual(LibrarySpotlightSnapshot.load(from: harness.snapshotURL)?.stamp, stamp)

        harness.titles = (0..<1_200).map { .init(contentId: "id-\($0)", type: "Movie", title: "Renamed \($0)", year: nil) }
        harness.library = Harness.libraryFile(modified: Date(timeIntervalSince1970: 2_000_000))
        harness.index.queueIndexResults([true, false])
        let seen = SavedState()
        harness.index.afterIndex = { [harness] in await MainActor.run { seen.record(harness) } }
        harness.indexer.libraryDidChange()
        await harness.indexer.waitUntilIdle()
        XCTAssertEqual(seen.recorded, [.init(marker: nil, snapshot: nil, fileExists: false)],
                       "the list is gone by the first change to Spotlight")
        XCTAssertTrue(harness.index.items.isEmpty)
        XCTAssertFalse(harness.snapshotExists)

        // What a crash before the defaults were saved would leave.
        harness.defaults.set(marker, forKey: LibrarySpotlightIndexer.markerKey)
        harness.defaults.set(stamp, forKey: LibrarySpotlightIndexer.snapshotKey)
        harness.defaults.removeObject(forKey: LibrarySpotlightIndexer.removalPendingKey)
        harness.index.afterIndex = nil
        try await harness.assertNextRunReplacesEverything(relaunch: true)
        XCTAssertEqual(harness.index.items.count, 1_200)
    }

    /// Removing the titles that left the library can fail too.
    func testFailedRemovalOfTitlesRemovesEverythingAndIsFollowedByAFullReindex() async throws {
        let harness = try Harness(titles: [
            .init(contentId: "kept", type: "Movie", title: "Kept", year: 2001),
            .init(contentId: "added-to", type: "Movie", title: "Old Name", year: 2002),
            .init(contentId: "removed", type: "Movie", title: "Removed", year: 2003),
        ])
        defer { harness.tearDown() }
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        let marker = try XCTUnwrap(harness.defaults.string(forKey: LibrarySpotlightIndexer.markerKey))
        let stamp = try XCTUnwrap(harness.defaults.string(forKey: LibrarySpotlightIndexer.snapshotKey))

        harness.titles = [
            .init(contentId: "kept", type: "Movie", title: "Kept", year: 2001),
            .init(contentId: "added-to", type: "Movie", title: "New Name", year: 2002),
        ]
        harness.library = Harness.libraryFile(modified: Date(timeIntervalSince1970: 2_000_000))
        harness.index.clearCalls()
        harness.index.queueDeleteIdentifiersResults([false])
        harness.indexer.libraryDidChange()
        await harness.indexer.waitUntilIdle()
        let domain = LibrarySpotlightPlan.domain(for: Harness.viewer)
        XCTAssertEqual(harness.index.calls, [.index(["\(domain)|added-to"]), .delete(["\(domain)|removed"]), .deleteAll])
        XCTAssertTrue(harness.index.items.isEmpty)
        XCTAssertNil(harness.defaults.string(forKey: LibrarySpotlightIndexer.markerKey))
        XCTAssertNil(harness.defaults.string(forKey: LibrarySpotlightIndexer.snapshotKey))
        XCTAssertFalse(harness.snapshotExists)

        // Even with the defaults a crash would bring back.
        harness.defaults.set(marker, forKey: LibrarySpotlightIndexer.markerKey)
        harness.defaults.set(stamp, forKey: LibrarySpotlightIndexer.snapshotKey)
        try await harness.assertNextRunReplacesEverything(relaunch: true)
        XCTAssertEqual(harness.index.items.map(\.title), ["Kept", "New Name"])
    }

    func testRemovedTitlesAreRemovedInBatches() async throws {
        let harness = try Harness(titles: (0..<1_201).map {
            .init(contentId: "id-\($0)", type: "Movie", title: "Title \($0)", year: nil)
        })
        defer { harness.tearDown() }
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()

        harness.titles = [harness.titles[0]]
        harness.library = Harness.libraryFile(modified: Date(timeIntervalSince1970: 2_000_000))
        harness.index.clearCalls()
        harness.indexer.libraryDidChange()
        await harness.indexer.waitUntilIdle()
        XCTAssertEqual(harness.index.calls.map { call -> Int in
            if case .delete(let ids) = call { return ids.count }
            return -1
        }, [500, 500, 200])
        XCTAssertEqual(harness.index.items.map(\.title), ["Title 0"])
        XCTAssertEqual(LibrarySpotlightSnapshot.load(from: harness.snapshotURL)?.items.count, 1)
    }

    /// While an update changes Spotlight, nothing on the device says it's
    /// complete: no marker, no stamp and no list. So if Vivid quits partway,
    /// the next launch replaces everything, even if the defaults come back
    /// as they were before the update.
    func testUpdateCutShortByQuittingIsFollowedByAFullReindex() async throws {
        let harness = try Harness()
        defer { harness.tearDown() }
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        let marker = try XCTUnwrap(harness.defaults.string(forKey: LibrarySpotlightIndexer.markerKey))
        let stamp = try XCTUnwrap(harness.defaults.string(forKey: LibrarySpotlightIndexer.snapshotKey))
        XCTAssertTrue(harness.snapshotExists)

        harness.titles.append(.init(contentId: "movie-2", type: "Movie", title: "Arrival", year: 2016))
        harness.library = Harness.libraryFile(modified: Date(timeIntervalSince1970: 2_000_000))
        let seen = SavedState()
        harness.index.afterIndex = { [harness] in await MainActor.run { seen.record(harness) } }
        harness.indexer.libraryDidChange()
        await harness.indexer.waitUntilIdle()
        XCTAssertEqual(seen.recorded, [.init(marker: nil, snapshot: nil, fileExists: false)],
                       "nothing is marked while the update runs")

        // A launch that ended there never saved a list, and its defaults
        // may be the ones from before the update.
        try FileManager.default.removeItem(at: harness.snapshotURL)
        harness.defaults.set(marker, forKey: LibrarySpotlightIndexer.markerKey)
        harness.defaults.set(stamp, forKey: LibrarySpotlightIndexer.snapshotKey)
        harness.index.afterIndex = nil
        try await harness.assertNextRunReplacesEverything(relaunch: true)
    }

    /// A profile that gets a PIN during an update loses everything, the
    /// saved list included.
    func testViewerChangeDuringAnUpdateRemovesEverything() async throws {
        let harness = try Harness(titles: (0..<1_200).map {
            .init(contentId: "id-\($0)", type: "Movie", title: "Title \($0)", year: nil)
        })
        defer { harness.tearDown() }
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        XCTAssertTrue(FileManager.default.fileExists(atPath: harness.snapshotURL.path))

        harness.titles = (0..<1_200).map { .init(contentId: "id-\($0)", type: "Movie", title: "Renamed \($0)", year: nil) }
        harness.library = Harness.libraryFile(modified: Date(timeIntervalSince1970: 2_000_000))
        harness.index.clearCalls()
        harness.index.afterIndex = { [harness] in
            await MainActor.run { harness.viewerResult = .failure(.savedProfileLocked) }
        }
        harness.indexer.libraryDidChange()
        await harness.indexer.waitUntilIdle()
        XCTAssertEqual(harness.index.batchSizes, [500], "the next batch checks the viewer first")
        XCTAssertTrue(harness.index.items.isEmpty)
        XCTAssertNil(harness.defaults.string(forKey: LibrarySpotlightIndexer.markerKey))
        XCTAssertNil(harness.defaults.string(forKey: LibrarySpotlightIndexer.snapshotKey))
        XCTAssertFalse(harness.snapshotExists, "a run that was cancelled leaves no list")
    }

    func testTurningOffDiscardsTheSavedList() async throws {
        let harness = try Harness()
        defer { harness.tearDown() }
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        XCTAssertTrue(FileManager.default.fileExists(atPath: harness.snapshotURL.path))

        harness.indexer.setEnabled(false)
        // Before the removal has been awaited, as the removal itself starts.
        XCTAssertFalse(harness.snapshotExists)
        XCTAssertNil(harness.defaults.string(forKey: LibrarySpotlightIndexer.snapshotKey))
        await harness.indexer.waitUntilIdle()
        XCTAssertFalse(harness.snapshotExists)
    }

    /// Signing in again keeps the viewer's domain but not their key, so the
    /// library is added from scratch.
    func testSigningInAgainReindexesInFull() async throws {
        let harness = try Harness()
        defer { harness.tearDown() }
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()

        let again = HomeScreenViewer(serverID: Harness.viewer.serverID, savedAccountID: Harness.viewer.savedAccountID,
                                     profileID: Harness.viewer.profileID, accountEpoch: "epoch-2")
        XCTAssertEqual(LibrarySpotlightPlan.domain(for: again), LibrarySpotlightPlan.domain(for: Harness.viewer))
        harness.viewerResult = .success(again)
        harness.library = Harness.libraryFile(modified: Date(timeIntervalSince1970: 2_000_000))
        try await harness.assertNextRunReplacesEverything()
    }

    /// A build from before the saved list writes a v1 marker and never
    /// touches the list. Going back to one and forward again leaves that
    /// marker beside a list and a stamp that still match each other, and
    /// the marker mustn't vouch for them.
    func testMarkerOfAnOlderBuildReindexesInFull() async throws {
        let harness = try Harness()
        defer { harness.tearDown() }
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()

        XCTAssertEqual(LibrarySpotlightPlan.markerVersion, "v2")
        let marker = try XCTUnwrap(harness.defaults.string(forKey: LibrarySpotlightIndexer.markerKey))
        XCTAssertTrue(marker.hasPrefix("v2|"))
        let olderMarker = "v1" + marker.dropFirst(2)
        func leaveOlderMarker() throws {
            harness.defaults.set(olderMarker, forKey: LibrarySpotlightIndexer.markerKey)
            let stamp = try XCTUnwrap(harness.defaults.string(forKey: LibrarySpotlightIndexer.snapshotKey))
            XCTAssertEqual(LibrarySpotlightSnapshot.load(from: harness.snapshotURL)?.stamp, stamp, "the list looks valid")
        }

        // For the same library file.
        try leaveOlderMarker()
        try await harness.assertNextRunReplacesEverything(relaunch: true)

        // And for a newer one, which a marker of this version would update.
        try leaveOlderMarker()
        harness.library = Harness.libraryFile(modified: Date(timeIntervalSince1970: 2_000_000))
        try await harness.assertNextRunReplacesEverything(relaunch: true)
    }

    /// Another copy of the index, as on a restored device, starts empty.
    func testAnotherIndexTokenReindexesInFull() async throws {
        let harness = try Harness()
        defer { harness.tearDown() }
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()

        harness.indexToken = "another-device"
        try await harness.assertNextRunReplacesEverything(relaunch: true)
    }

    func testMissingSnapshotReindexesInFull() async throws {
        let harness = try Harness()
        defer { harness.tearDown() }
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()

        try FileManager.default.removeItem(at: harness.snapshotURL)
        harness.library = Harness.libraryFile(modified: Date(timeIntervalSince1970: 2_000_000))
        try await harness.assertNextRunReplacesEverything()

        // As on a device that updated from a build that kept no list.
        harness.defaults.removeObject(forKey: LibrarySpotlightIndexer.snapshotKey)
        harness.library = Harness.libraryFile(modified: Date(timeIntervalSince1970: 3_000_000))
        try await harness.assertNextRunReplacesEverything()

        // Each of those runs saved a list, so the one after updates.
        harness.library = Harness.libraryFile(modified: Date(timeIntervalSince1970: 4_000_000))
        harness.index.clearCalls()
        harness.indexer.libraryDidChange()
        await harness.indexer.waitUntilIdle()
        XCTAssertEqual(harness.index.calls, [])
    }

    func testUnreadableSnapshotReindexesInFull() async throws {
        let harness = try Harness()
        defer { harness.tearDown() }
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()

        var data = try Data(contentsOf: harness.snapshotURL)
        data[data.count / 2] ^= 0x01
        try data.write(to: harness.snapshotURL)
        harness.library = Harness.libraryFile(modified: Date(timeIntervalSince1970: 2_000_000))
        try await harness.assertNextRunReplacesEverything()

        try Data(contentsOf: harness.snapshotURL).dropLast(3).write(to: harness.snapshotURL)
        harness.library = Harness.libraryFile(modified: Date(timeIntervalSince1970: 3_000_000))
        try await harness.assertNextRunReplacesEverything()

        // Larger than any list Vivid saves.
        try Data(count: LibrarySpotlightSnapshot.maximumBytes + 1).write(to: harness.snapshotURL)
        harness.library = Harness.libraryFile(modified: Date(timeIntervalSince1970: 4_000_000))
        try await harness.assertNextRunReplacesEverything()

        // Claiming more items than any list Vivid saves, with the right
        // stamp and a checksum that holds.
        let saved = try Data(contentsOf: harness.snapshotURL)
        let valid = try XCTUnwrap(LibrarySpotlightSnapshot(encoded: saved))
        let countOffset = 5 + 2 + valid.stamp.utf8.count + 2 + valid.scope.utf8.count
        XCTAssertEqual(Array(saved[countOffset..<countOffset + 4]), [1, 0, 0, 0], "one item, where the count is kept")
        var claiming = Data(saved.dropLast(32))
        claiming.replaceSubrange(countOffset..<countOffset + 4, with: [0x41, 0x42, 0x0F, 0x00])
        try resealed(claiming).write(to: harness.snapshotURL)
        harness.library = Harness.libraryFile(modified: Date(timeIntervalSince1970: 5_000_000))
        try await harness.assertNextRunReplacesEverything()
    }

    /// A list that isn't the one the marked run saved, as a run that was
    /// replaced before it could be marked leaves behind.
    func testSnapshotOfAnotherRunReindexesInFull() async throws {
        let harness = try Harness()
        defer { harness.tearDown() }
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()

        let saved = try XCTUnwrap(LibrarySpotlightSnapshot.load(from: harness.snapshotURL))
        XCTAssertEqual(saved.stamp, harness.defaults.string(forKey: LibrarySpotlightIndexer.snapshotKey))
        XCTAssertTrue(LibrarySpotlightSnapshot(stamp: "another-run", scope: saved.scope, items: [:]).save(to: harness.snapshotURL))
        harness.library = Harness.libraryFile(modified: Date(timeIntervalSince1970: 2_000_000))
        try await harness.assertNextRunReplacesEverything()

        let next = try XCTUnwrap(LibrarySpotlightSnapshot.load(from: harness.snapshotURL))
        XCTAssertTrue(LibrarySpotlightSnapshot(stamp: next.stamp, scope: "another-scope", items: next.items)
            .save(to: harness.snapshotURL))
        harness.library = Harness.libraryFile(modified: Date(timeIntervalSince1970: 3_000_000))
        try await harness.assertNextRunReplacesEverything()
    }

    /// A removal still owed means Spotlight isn't known to be clean, even
    /// when the marker says this library is done.
    func testPendingRemovalIsNeverCountedAsClean() async throws {
        let harness = try Harness()
        defer { harness.tearDown() }
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        XCTAssertEqual(harness.defaults.string(forKey: LibrarySpotlightIndexer.markerKey), harness.storedMarker())

        // The same library, on this launch and on a later one.
        harness.defaults.set(true, forKey: LibrarySpotlightIndexer.removalPendingKey)
        try await harness.assertNextRunReplacesEverything()
        XCTAssertFalse(harness.defaults.bool(forKey: LibrarySpotlightIndexer.removalPendingKey))
        harness.defaults.set(true, forKey: LibrarySpotlightIndexer.removalPendingKey)
        try await harness.assertNextRunReplacesEverything(relaunch: true)

        // A new library isn't compared with the saved list either.
        harness.defaults.set(true, forKey: LibrarySpotlightIndexer.removalPendingKey)
        harness.library = Harness.libraryFile(modified: Date(timeIntervalSince1970: 2_000_000))
        try await harness.assertNextRunReplacesEverything()
        XCTAssertFalse(harness.defaults.bool(forKey: LibrarySpotlightIndexer.removalPendingKey))
    }

    /// Spotlight loses its index and asks for the items again. Vivid records
    /// the loss on the device, deletes its list and stops counting the last
    /// run as done before it acknowledges, starts nothing on the request
    /// itself, and the next check puts everything back, without waiting for
    /// a library read.
    func testLostIndexIsReplacedInFullAtTheNextCheck() async throws {
        let harness = try Harness()
        defer { harness.tearDown() }
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        XCTAssertTrue(harness.snapshotExists)
        XCTAssertFalse(harness.lossRecorded)

        harness.index.clearCalls()
        let seen = SavedState()
        await harness.index.loseItems(acknowledged: { [harness] in await MainActor.run { seen.record(harness) } })
        await harness.indexer.waitUntilIdle()
        XCTAssertTrue(harness.index.items.isEmpty)
        XCTAssertNil(harness.defaults.string(forKey: LibrarySpotlightIndexer.markerKey))
        XCTAssertEqual(seen.recorded, [.init(marker: nil, snapshot: nil, fileExists: false, lossRecorded: true)],
                       "the loss is recorded and the list and marker are gone before the request is acknowledged")
        XCTAssertEqual(harness.index.calls, [], "nothing starts on the request, so a request that keeps coming can't loop")

        // The same library, at the next check.
        try await harness.assertNextRunReplacesEverything()
        XCTAssertEqual(harness.index.items.map(\.title), ["Interstellar"])
        XCTAssertTrue(harness.snapshotExists)
        XCTAssertFalse(harness.lossRecorded, "answered by the run that replaced everything")
    }

    /// Defaults reach the disk some time after they're set, so a crash just
    /// after a loss was acknowledged can bring back the marker and stamp of
    /// the last complete run. The record of the loss is a file, and it's
    /// what the next launch goes by.
    func testLossRecordOutlivesDefaultsACrashBringsBack() async throws {
        let harness = try Harness()
        defer { harness.tearDown() }
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        let marker = try XCTUnwrap(harness.defaults.string(forKey: LibrarySpotlightIndexer.markerKey))
        let stamp = try XCTUnwrap(harness.defaults.string(forKey: LibrarySpotlightIndexer.snapshotKey))

        await harness.index.loseItems()
        XCTAssertTrue(harness.lossRecorded)
        harness.defaults.set(marker, forKey: LibrarySpotlightIndexer.markerKey)
        harness.defaults.set(stamp, forKey: LibrarySpotlightIndexer.snapshotKey)
        XCTAssertEqual(marker, harness.storedMarker(), "the marker says this library is done")

        try await harness.assertNextRunReplacesEverything(relaunch: true)
        XCTAssertEqual(harness.index.items.map(\.title), ["Interstellar"])
        XCTAssertFalse(harness.lossRecorded)

        harness.index.clearCalls()
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        XCTAssertEqual(harness.index.calls, [], "and only once")
    }

    /// Spotlight asking for some items again doesn't mean it lost the rest.
    /// With Search turned off, or a viewer the rules refuse, what it kept is
    /// removed, though nothing else says anything is there.
    func testTitleThatSurvivedALossIsRemovedWhenSearchIsTurnedOff() async throws {
        let harness = try Harness(titles: [
            .init(contentId: "movie-1", type: "Movie", title: "Interstellar", year: 2014),
            .init(contentId: "movie-2", type: "Movie", title: "Arrival", year: 2016),
        ])
        defer { harness.tearDown() }
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()

        let domain = LibrarySpotlightPlan.domain(for: Harness.viewer)
        await harness.index.loseItems(keeping: ["\(domain)|movie-2"])
        XCTAssertEqual(harness.index.items.map(\.title), ["Arrival"])
        XCTAssertNil(harness.defaults.string(forKey: LibrarySpotlightIndexer.markerKey))
        XCTAssertFalse(harness.defaults.bool(forKey: LibrarySpotlightIndexer.removalPendingKey))
        XCTAssertTrue(harness.lossRecorded)

        harness.index.clearCalls()
        harness.indexer.setEnabled(false)
        await harness.indexer.waitUntilIdle()
        XCTAssertEqual(harness.index.calls, [.deleteAll])
        XCTAssertTrue(harness.index.items.isEmpty)
        XCTAssertFalse(harness.lossRecorded, "a confirmed removal answers the loss")

        harness.index.clearCalls()
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        XCTAssertEqual(harness.index.calls, [], "and nothing more is owed")
    }

    /// The record of a loss is kept until a removal is confirmed, not just
    /// tried.
    func testLossRecordIsKeptUntilARemovalIsConfirmed() async throws {
        let harness = try Harness()
        defer { harness.tearDown() }
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        await harness.index.loseItems(keeping: [harness.index.items[0].uniqueIdentifier])

        harness.index.deleteSucceeds = false
        harness.viewerResult = .failure(.savedProfileLocked)
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        XCTAssertFalse(harness.index.items.isEmpty)
        XCTAssertTrue(harness.lossRecorded)

        harness.index.deleteSucceeds = true
        harness.index.clearCalls()
        let relaunched = harness.makeIndexer()
        relaunched.revalidate()
        await relaunched.waitUntilIdle()
        XCTAssertEqual(harness.index.calls, [.deleteAll])
        XCTAssertTrue(harness.index.items.isEmpty)
        XCTAssertFalse(harness.lossRecorded)
    }

    /// A loss that can't be recorded on the device isn't acknowledged, so
    /// Spotlight asks again.
    func testLossThatCannotBeRecordedIsNotAcknowledged() async throws {
        let harness = try Harness()
        defer { harness.tearDown() }
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()

        // Nowhere to write the record.
        try FileManager.default.removeItem(at: harness.snapshotURL.deletingLastPathComponent())
        let seen = SavedState()
        await harness.index.loseItems(acknowledged: { [harness] in await MainActor.run { seen.record(harness) } })
        XCTAssertEqual(seen.recorded, [], "not acknowledged")
        XCTAssertFalse(harness.lossRecorded)
        XCTAssertNil(harness.defaults.string(forKey: LibrarySpotlightIndexer.markerKey), "still not counted as done")

        // Asked again once there's somewhere to write it.
        try FileManager.default.createDirectory(at: harness.snapshotURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        await harness.index.loseItems(acknowledged: { [harness] in await MainActor.run { seen.record(harness) } })
        XCTAssertEqual(seen.recorded, [.init(marker: nil, snapshot: nil, fileExists: false, lossRecorded: true)])
    }

    /// Spotlight may keep some titles after asking for them again, so they
    /// go when Search is turned off even if the loss couldn't be recorded.
    func testUnrecordedLossStillRemovesSurvivorsWhenSearchIsTurnedOff() async throws {
        let harness = try Harness(titles: [
            .init(contentId: "movie-1", type: "Movie", title: "Interstellar", year: 2014),
            .init(contentId: "movie-2", type: "Movie", title: "Arrival", year: 2016),
        ])
        defer { harness.tearDown() }
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()

        try FileManager.default.removeItem(at: harness.snapshotURL.deletingLastPathComponent())
        let domain = LibrarySpotlightPlan.domain(for: Harness.viewer)
        await harness.index.loseItems(keeping: ["\(domain)|movie-2"])
        XCTAssertFalse(harness.lossRecorded)
        XCTAssertEqual(harness.index.items.map(\.title), ["Arrival"])

        harness.index.clearCalls()
        harness.indexer.setEnabled(false)
        await harness.indexer.waitUntilIdle()
        XCTAssertEqual(harness.index.calls, [.deleteAll])
        XCTAssertTrue(harness.index.items.isEmpty)
    }

    /// A crash during a viewer change can bring back the last viewer's
    /// settings while Spotlight holds the new viewer's titles. The first
    /// check of the next launch trusts the marker only with the list it
    /// saved, which the new viewer's run deleted or replaced with its own.
    func testCrashDuringAViewerChangeDoesNotTrustTheLastViewersMarker() async throws {
        let harness = try Harness()
        defer { harness.tearDown() }
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        let marker = try XCTUnwrap(harness.defaults.string(forKey: LibrarySpotlightIndexer.markerKey))
        let stamp = try XCTUnwrap(harness.defaults.string(forKey: LibrarySpotlightIndexer.snapshotKey))
        let library = harness.library

        let other = HomeScreenViewer(serverID: Harness.viewer.serverID, savedAccountID: "account-2",
                                     profileID: "profile-2", accountEpoch: "epoch-2")
        harness.viewerResult = .success(other)
        harness.library = Harness.libraryFile(profile: "profile-2")
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        let otherDomain = LibrarySpotlightPlan.domain(for: other)
        XCTAssertTrue(harness.index.items.allSatisfy { $0.uniqueIdentifier.hasPrefix("\(otherDomain)|") })

        // The first viewer's settings come back, and so does that viewer.
        harness.defaults.set(marker, forKey: LibrarySpotlightIndexer.markerKey)
        harness.defaults.set(stamp, forKey: LibrarySpotlightIndexer.snapshotKey)
        harness.viewerResult = .success(Harness.viewer)
        harness.library = library
        try await harness.assertNextRunReplacesEverything(relaunch: true)
        let domain = LibrarySpotlightPlan.domain(for: Harness.viewer)
        XCTAssertTrue(harness.index.items.allSatisfy { $0.uniqueIdentifier.hasPrefix("\(domain)|") })

        // With its own list there, the next launch trusts the marker.
        harness.index.clearCalls()
        let relaunched = harness.makeIndexer()
        relaunched.revalidate()
        await relaunched.waitUntilIdle()
        XCTAssertEqual(harness.index.calls, [])
    }

    /// A run that was under way when Spotlight asked doesn't leave a list
    /// to update from, or count as done, either.
    func testSpotlightAskingDuringARunLeavesNoListToUpdateFrom() async throws {
        let harness = try Harness()
        defer { harness.tearDown() }
        harness.index.afterIndex = { [index = harness.index] in await index.loseItems() }
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        XCTAssertNil(harness.defaults.string(forKey: LibrarySpotlightIndexer.markerKey), "nor counted as done")
        XCTAssertNil(harness.defaults.string(forKey: LibrarySpotlightIndexer.snapshotKey))
        XCTAssertFalse(harness.snapshotExists)
        XCTAssertTrue(harness.lossRecorded, "a run that didn't answer the loss doesn't clear its record")
        XCTAssertFalse(harness.indexer.isRetryScheduled, "this harness has no retries")

        harness.index.afterIndex = nil
        harness.library = Harness.libraryFile(modified: Date(timeIntervalSince1970: 2_000_000))
        try await harness.assertNextRunReplacesEverything()
        XCTAssertFalse(harness.lossRecorded)
    }

    /// While Vivid stays open, a loss during a run is put right by a retry
    /// rather than waiting for Vivid to come to the front again.
    func testLossDuringARunIsReplacedByARetry() async throws {
        let harness = try Harness(holdRetry: true)
        defer { harness.tearDown() }
        let lost = EventLog()
        harness.index.afterIndex = { [index = harness.index] in
            // Only during the first run.
            guard lost.all.isEmpty else { return }
            lost.add("lost")
            await index.loseItems()
        }
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        XCTAssertTrue(harness.index.items.isEmpty)
        XCTAssertNil(harness.defaults.string(forKey: LibrarySpotlightIndexer.markerKey))
        XCTAssertTrue(harness.lossRecorded)
        XCTAssertTrue(harness.indexer.isRetryScheduled)

        harness.index.clearCalls()
        harness.releaseRetry()
        await harness.indexer.waitForRetry()
        XCTAssertEqual(harness.index.counts, .init(deleteAll: 1, indexCalls: 1, indexed: 1, deleteCalls: 0, deleted: 0))
        XCTAssertEqual(harness.index.items.map(\.title), ["Interstellar"])
        XCTAssertEqual(harness.defaults.string(forKey: LibrarySpotlightIndexer.markerKey), harness.storedMarker())
        XCTAssertNotNil(harness.defaults.string(forKey: LibrarySpotlightIndexer.snapshotKey))
        XCTAssertFalse(harness.lossRecorded)
        XCTAssertFalse(harness.defaults.bool(forKey: LibrarySpotlightIndexer.removalPendingKey))
        XCTAssertFalse(harness.indexer.isRetryScheduled)
        XCTAssertEqual(harness.indexer.retriesUsed, 0, "a clean run renews the retries")
    }

    /// A request that comes during every run is retried only as often as a
    /// failed removal is, and then waits for the next check.
    func testLossDuringEveryRunStopsAtTheRetryLimit() async throws {
        let harness = try Harness(removalRetryDelays: [.milliseconds(1), .milliseconds(1)])
        defer { harness.tearDown() }
        harness.index.afterIndex = { [index = harness.index] in await index.loseItems() }
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        // More waits than there are retries; one with nothing to wait for
        // returns at once.
        for _ in 0..<5 {
            await harness.indexer.waitForRetry()
        }
        XCTAssertFalse(harness.indexer.isRetryScheduled, "no retries past the last delay")
        XCTAssertEqual(harness.index.counts.deleteAll, 3, "the first run and one for each of the two retries")
        XCTAssertNil(harness.defaults.string(forKey: LibrarySpotlightIndexer.markerKey))
        XCTAssertTrue(harness.lossRecorded)
        XCTAssertTrue(harness.defaults.bool(forKey: LibrarySpotlightIndexer.removalPendingKey), "so the next check tries again")

        harness.index.afterIndex = nil
        try await harness.assertNextRunReplacesEverything()
        XCTAssertFalse(harness.lossRecorded)
    }

    /// A request from Spotlight counts against a run from the moment it
    /// arrives, on whatever thread, though the main actor hears of it a
    /// moment later. A run that ends in between isn't marked done and
    /// doesn't clear the record of the loss, and a retry adds the library
    /// again.
    func testLossNotedAsARunEndsIsNotClearedByThatRun() async throws {
        let harness = try Harness(holdRetry: true)
        defer { harness.tearDown() }
        let noted = EventLog()
        harness.index.afterIndex = { [index = harness.index] in
            // Only during the first run, and only the part that doesn't
            // wait for the main actor.
            guard noted.all.isEmpty else { return }
            noted.add("noted")
            index.noteItemsLost()
        }
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        XCTAssertEqual(noted.all, ["noted"])
        XCTAssertNil(harness.defaults.string(forKey: LibrarySpotlightIndexer.markerKey), "not counted as done")
        XCTAssertNil(harness.defaults.string(forKey: LibrarySpotlightIndexer.snapshotKey))
        XCTAssertFalse(harness.snapshotExists)
        XCTAssertTrue(harness.lossRecorded, "the run that ended didn't clear it")
        XCTAssertTrue(harness.indexer.isRetryScheduled)

        // Now the main actor hears of it.
        XCTAssertTrue(harness.index.finishLoss())
        XCTAssertTrue(harness.indexer.isRetryScheduled)
        harness.index.clearCalls()
        harness.releaseRetry()
        await harness.indexer.waitForRetry()
        XCTAssertEqual(harness.index.counts, .init(deleteAll: 1, indexCalls: 1, indexed: 1, deleteCalls: 0, deleted: 0))
        XCTAssertEqual(harness.defaults.string(forKey: LibrarySpotlightIndexer.markerKey), harness.storedMarker())
        XCTAssertFalse(harness.lossRecorded)
        XCTAssertFalse(harness.indexer.isRetryScheduled)
    }

    /// Deliver a loss after the stamp is saved but before the run can
    /// publish its marker. The main actor hasn't processed the request yet.
    func testLossWhileSavingTheStampPreventsCompletion() async throws {
        let harness = try Harness(holdRetry: true)
        defer { harness.tearDown() }
        let stampKey = LibrarySpotlightIndexer.snapshotKey
        harness.defaults.didSetValue = { [index = harness.index] key in
            if key == stampKey { index.noteItemsLost() }
        }
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        harness.defaults.didSetValue = nil
        XCTAssertNil(harness.defaults.string(forKey: LibrarySpotlightIndexer.markerKey))
        XCTAssertNil(harness.defaults.string(forKey: stampKey))
        XCTAssertFalse(harness.snapshotExists)
        XCTAssertTrue(harness.lossRecorded)
        XCTAssertTrue(harness.defaults.bool(forKey: LibrarySpotlightIndexer.removalPendingKey))
        XCTAssertTrue(harness.indexer.isRetryScheduled)
        XCTAssertTrue(harness.index.finishLoss())

        harness.index.clearCalls()
        harness.releaseRetry()
        await harness.indexer.waitForRetry()
        XCTAssertEqual(harness.index.counts, .init(deleteAll: 1, indexCalls: 1, indexed: 1))
        XCTAssertEqual(harness.defaults.string(forKey: LibrarySpotlightIndexer.markerKey), harness.storedMarker())
        XCTAssertFalse(harness.lossRecorded)
        XCTAssertFalse(harness.indexer.isRetryScheduled)
    }

    /// A run that Spotlight interrupts with a request and that then stops at
    /// a later batch is still run again by a retry, though removing what it
    /// had added worked.
    func testLossDuringARunThatThenStopsIsStillRetried() async throws {
        let titles: [StudioLibraryDatabase.SearchTitle] = (0..<501).map {
            .init(contentId: "id-\($0)", type: "Movie", title: "Title \($0)", year: nil)
        }
        let harness = try Harness(titles: titles, holdRetry: true)
        defer { harness.tearDown() }
        let lost = EventLog()
        harness.index.afterIndex = { [index = harness.index] in
            guard lost.all.isEmpty else { return }
            lost.add("lost")
            await index.loseItems()
        }
        // The first batch goes in, Spotlight asks, and the second fails.
        harness.index.queueIndexResults([true, false])
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        XCTAssertEqual(harness.index.calls.last, .deleteAll)
        XCTAssertTrue(harness.index.items.isEmpty)
        XCTAssertNil(harness.defaults.string(forKey: LibrarySpotlightIndexer.markerKey))
        XCTAssertTrue(harness.lossRecorded)
        XCTAssertTrue(harness.indexer.isRetryScheduled, "not left for the next check")

        harness.index.clearCalls()
        harness.releaseRetry()
        await harness.indexer.waitForRetry()
        XCTAssertEqual(harness.index.counts, .init(deleteAll: 1, indexCalls: 2, indexed: 501, deleteCalls: 0, deleted: 0))
        XCTAssertEqual(harness.defaults.string(forKey: LibrarySpotlightIndexer.markerKey), harness.storedMarker())
        XCTAssertFalse(harness.lossRecorded)
        XCTAssertFalse(harness.indexer.isRetryScheduled)

        // With no request from Spotlight, a run that stops and removes what
        // it added still waits for the next check.
        let plain = try Harness(titles: titles, holdRetry: true)
        defer { plain.tearDown() }
        plain.index.queueIndexResults([true, false])
        plain.indexer.revalidate()
        await plain.indexer.waitUntilIdle()
        XCTAssertTrue(plain.index.items.isEmpty)
        XCTAssertFalse(plain.indexer.isRetryScheduled)
        XCTAssertFalse(plain.defaults.bool(forKey: LibrarySpotlightIndexer.removalPendingKey))
    }

    /// A list that can't be deleted is recorded as a loss, in a file, so a
    /// crash that brings the old settings back can't make it stand for a
    /// Spotlight that was emptied since. The record stays until the list is
    /// gone.
    func testListThatCannotBeDeletedIsNotTrustedAfterARemoval() async throws {
        let harness = try Harness()
        defer { harness.tearDown() }
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        let marker = try XCTUnwrap(harness.defaults.string(forKey: LibrarySpotlightIndexer.markerKey))
        let stamp = try XCTUnwrap(harness.defaults.string(forKey: LibrarySpotlightIndexer.snapshotKey))
        try harness.setSnapshotLocked(true)
        defer { try? harness.setSnapshotLocked(false) }

        harness.indexer.setEnabled(false)
        await harness.indexer.waitUntilIdle()
        XCTAssertTrue(harness.index.items.isEmpty)
        XCTAssertTrue(harness.snapshotExists)
        XCTAssertTrue(harness.lossRecorded, "kept while the list is there, though the removal worked")

        // A crash brings back the settings from before Search was turned off.
        harness.preferences.setEnabled(true)
        harness.defaults.set(marker, forKey: LibrarySpotlightIndexer.markerKey)
        harness.defaults.set(stamp, forKey: LibrarySpotlightIndexer.snapshotKey)
        harness.defaults.removeObject(forKey: LibrarySpotlightIndexer.removalPendingKey)
        XCTAssertEqual(marker, harness.storedMarker(), "the marker says this library is done")
        harness.index.clearCalls()
        let relaunched = harness.makeIndexer()
        relaunched.revalidate()
        await relaunched.waitUntilIdle()
        XCTAssertEqual(harness.index.calls, [.deleteAll], "not taken as done, and nothing is added over a list that can't go")
        XCTAssertNil(harness.defaults.string(forKey: LibrarySpotlightIndexer.markerKey))
        XCTAssertTrue(harness.lossRecorded)

        try harness.setSnapshotLocked(false)
        try await harness.assertNextRunReplacesEverything(relaunch: true)
        XCTAssertEqual(harness.index.items.map(\.title), ["Interstellar"])
        XCTAssertFalse(harness.lossRecorded)
    }

    /// The same for a run that stops because it can't delete its list: it
    /// empties Spotlight, and the list it leaves is never updated from.
    func testUpdateThatCannotDeleteItsListIsFollowedByAFullReindex() async throws {
        let harness = try Harness()
        defer { harness.tearDown() }
        harness.indexer.revalidate()
        await harness.indexer.waitUntilIdle()
        let marker = try XCTUnwrap(harness.defaults.string(forKey: LibrarySpotlightIndexer.markerKey))
        let stamp = try XCTUnwrap(harness.defaults.string(forKey: LibrarySpotlightIndexer.snapshotKey))
        try harness.setSnapshotLocked(true)
        defer { try? harness.setSnapshotLocked(false) }

        harness.titles.append(.init(contentId: "movie-2", type: "Movie", title: "Arrival", year: 2016))
        harness.library = Harness.libraryFile(modified: Date(timeIntervalSince1970: 2_000_000))
        harness.index.clearCalls()
        harness.indexer.libraryDidChange()
        await harness.indexer.waitUntilIdle()
        XCTAssertEqual(harness.index.calls, [.deleteAll], "nothing is changed while the list is there")
        XCTAssertTrue(harness.index.items.isEmpty)
        XCTAssertTrue(harness.lossRecorded)

        // A crash brings back the settings of the last complete run, which
        // match the list still on disk.
        harness.defaults.set(marker, forKey: LibrarySpotlightIndexer.markerKey)
        harness.defaults.set(stamp, forKey: LibrarySpotlightIndexer.snapshotKey)
        harness.defaults.removeObject(forKey: LibrarySpotlightIndexer.removalPendingKey)
        try harness.setSnapshotLocked(false)
        try await harness.assertNextRunReplacesEverything(relaunch: true)
        XCTAssertEqual(harness.index.items.map(\.title), ["Interstellar", "Arrival"])
        XCTAssertFalse(harness.lossRecorded)
    }

    /// A library file that can only be read partway isn't taken for the
    /// library, or the titles past that point would be removed from
    /// Spotlight and the rest saved as all of it.
    func testLibraryThatCannotBeReadToTheEndIsNotRead() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("vivid.tests.spotlight.\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func write(_ count: Int, to url: URL) throws {
            let library = try StudioLibraryDatabase(url: url, writable: true)
            let entries = try (0..<count).map { number in
                let fields: [String: Any] = [
                    "contentId": "m\(number)", "type": "movie", "title": "Film \(number) " + String(repeating: "x", count: 200),
                ]
                let item = try JSONDecoder().decode(BrowseItem.self, from: JSONSerialization.data(withJSONObject: fields))
                return StudioLibraryDatabase.Entry(item: item, tmdbId: nil)
            }
            try library.add(entries, media: .movie, progress: .init(offset: count, isDone: true))
            try library.setMeta("revision", value: String(StudiosNetworksStore.indexRevision))
            try library.commit()
            library.close()
        }
        let empty = folder.appendingPathComponent("empty.sqlite")
        try write(0, to: empty)
        XCTAssertEqual(LibrarySpotlightIndexer.loadLibraryTitles(empty)?.count, 0, "a library with no titles is still read")

        let url = folder.appendingPathComponent("library.sqlite")
        try write(3_000, to: url)
        XCTAssertEqual(LibrarySpotlightIndexer.loadLibraryTitles(url)?.count, 3_000)

        // The last third of the file is overwritten, so a read in order
        // reaches some titles and then fails.
        var bytes = try Data(contentsOf: url)
        let start = bytes.count * 2 / 3 / 4_096 * 4_096
        bytes.replaceSubrange(start..<bytes.count, with: Data(repeating: 0xA5, count: bytes.count - start))
        try bytes.write(to: url)
        var connection: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(url.path, &connection, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        defer { sqlite3_close(connection) }
        var query: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(connection, "SELECT content_id FROM titles ORDER BY id", -1, &query, nil), SQLITE_OK)
        var read = 0
        var result = sqlite3_step(query)
        while result == SQLITE_ROW {
            read += 1
            result = sqlite3_step(query)
        }
        sqlite3_finalize(query)
        XCTAssertGreaterThan(read, 0, "some titles can still be read")
        XCTAssertLessThan(read, 3_000)
        XCTAssertNotEqual(result, SQLITE_DONE)

        XCTAssertNil(LibrarySpotlightIndexer.loadLibraryTitles(url), "part of a library is never returned as all of it")
    }

    /// Neither callback can defer counting until the main actor is free.
    func testBothDelegateRequestsCountBeforeReturning() {
        let observer = CoreSpotlightLibraryIndex.LossObserver()
        let index = CSSearchableIndex(name: "VividTestsLossObserver")
        let events = EventLog()
        observer.setHandler {
            events.add("received")
            return {
                events.add("invalidated")
                return true
            }
        }
        observer.searchableIndex(index, reindexAllSearchableItemsWithAcknowledgementHandler: { events.add("acknowledged") })
        XCTAssertEqual(events.all, ["received"])
        observer.searchableIndex(index, reindexSearchableItemsWithIdentifiers: ["domain|id"], acknowledgementHandler: {
            events.add("acknowledged")
        })
        XCTAssertEqual(events.all, ["received", "received"])
    }

    /// The object Core Spotlight calls: a request is acknowledged only after
    /// the handler has returned and said the loss is recorded, and never
    /// before there is a handler.
    nonisolated func testLossIsNotedBeforeItIsAcknowledged() async {
        let observer = CoreSpotlightLibraryIndex.LossObserver()
        let index = CSSearchableIndex(name: "VividTestsLossObserver")
        let events = EventLog()

        observer.searchableIndex(index, reindexAllSearchableItemsWithAcknowledgementHandler: { events.add("acknowledged") })
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(events.all, [], "left for Spotlight to ask again")

        observer.setHandler {
            return {
                events.add("noted")
                return true
            }
        }
        let all = XCTestExpectation(description: "the whole index was asked for and acknowledged")
        observer.searchableIndex(index, reindexAllSearchableItemsWithAcknowledgementHandler: {
            events.add("acknowledged")
            all.fulfill()
        })
        await fulfillment(of: [all], timeout: 10)
        XCTAssertEqual(events.all, ["noted", "acknowledged"])

        let some = XCTestExpectation(description: "some items were asked for and acknowledged")
        observer.searchableIndex(index, reindexSearchableItemsWithIdentifiers: ["domain|id"], acknowledgementHandler: {
            events.add("acknowledged")
            some.fulfill()
        })
        await fulfillment(of: [some], timeout: 10)
        XCTAssertEqual(events.all, ["noted", "acknowledged", "noted", "acknowledged"])

        // A loss that couldn't be recorded isn't acknowledged.
        let unrecorded = XCTestExpectation(description: "the handler ran and said the loss wasn't recorded")
        observer.setHandler {
            return {
                events.add("not recorded")
                unrecorded.fulfill()
                return false
            }
        }
        observer.searchableIndex(index, reindexAllSearchableItemsWithAcknowledgementHandler: { events.add("acknowledged") })
        await fulfillment(of: [unrecorded], timeout: 10)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(events.all, ["noted", "acknowledged", "noted", "acknowledged", "not recorded"])
    }

    func testFingerprintCoversNameDescriptionAndType() {
        func entry(_ title: String, _ description: String?, _ kind: LibrarySpotlightEntry.Kind) -> LibrarySpotlightEntry {
            LibrarySpotlightEntry(uniqueIdentifier: "domain|id", domainIdentifier: "domain",
                                  title: title, description: description, kind: kind)
        }
        let fingerprint = LibrarySpotlightPlan.fingerprint(of: entry("Dune", "Movie · 2021", .movie))
        XCTAssertEqual(fingerprint, LibrarySpotlightPlan.fingerprint(of: entry("Dune", "Movie · 2021", .movie)))
        // The first eight bytes of the SHA-256 of `Dune`, 0xFF, `Movie · 2021`,
        // 0xFF, 0x00, worked out apart from the app. A saved list is compared
        // with this on later launches, so it must never change by accident.
        XCTAssertEqual(fingerprint, 0xBA5F_911B_12DF_1D60)
        let others = [
            entry("Dune 2", "Movie · 2021", .movie), entry("Dune", "Movie · 1984", .movie),
            entry("Dune", "Movie · 2021", .other), entry("Dune", nil, .movie), entry("Dune", "", .movie),
            entry("DuneMovie · 2021", nil, .movie),
        ].map(LibrarySpotlightPlan.fingerprint(of:))
        XCTAssertEqual(Set(others + [fingerprint]).count, others.count + 1)
    }

    /// A list past the limits, or with bytes that aren't text, reads as
    /// nothing, and a file past the size limit isn't opened.
    func testSnapshotPastTheLimitsOrWithInvalidTextReadsAsNothing() throws {
        let snapshot = LibrarySpotlightSnapshot(stamp: "stamp", scope: "v1|viewer|token",
                                                items: ["movie-1": 1, "movie-2": 2, "0a0b": 3])
        let encoded = try XCTUnwrap(snapshot.encoded())
        XCTAssertEqual(LibrarySpotlightSnapshot(encoded: resealed(encoded.dropLast(32))), snapshot,
                       "a checksum worked out here is the one the list carries")

        XCTAssertEqual(LibrarySpotlightSnapshot(encoded: encoded, maximumItems: 3), snapshot)
        XCTAssertNil(LibrarySpotlightSnapshot(encoded: encoded, maximumItems: 2))
        XCTAssertEqual(LibrarySpotlightSnapshot(encoded: encoded, maximumBytes: encoded.count), snapshot)
        XCTAssertNil(LibrarySpotlightSnapshot(encoded: encoded, maximumBytes: encoded.count - 1))

        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("vivid.tests.spotlight.\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("SpotlightLibrarySnapshot")
        XCTAssertNil(LibrarySpotlightSnapshot.load(from: url), "no file")
        XCTAssertTrue(snapshot.save(to: url))
        XCTAssertEqual(LibrarySpotlightSnapshot.load(from: url), snapshot)
        XCTAssertEqual(LibrarySpotlightSnapshot.load(from: url, maximumBytes: encoded.count), snapshot)
        XCTAssertNil(LibrarySpotlightSnapshot.load(from: url, maximumBytes: encoded.count - 1))
        XCTAssertTrue(LibrarySpotlightSnapshot.discard(at: url))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertTrue(LibrarySpotlightSnapshot.discard(at: url), "already gone")

        // 0xFF is never part of UTF-8. The checksum is made to hold, so only
        // the text is wrong.
        for text in ["movie-1", "stamp", "viewer"] {
            var body = Data(encoded.dropLast(32))
            let range = try XCTUnwrap(body.range(of: Data(text.utf8)))
            body[range.lowerBound] = 0xFF
            XCTAssertNil(LibrarySpotlightSnapshot(encoded: resealed(body)), "invalid text in \(text)")
        }
    }

    /// The saved list reads back as it was written, anything damaged reads
    /// as nothing, and a very large library's list stays a few megabytes.
    func testSnapshotRoundTripsAndStaysSmall() throws {
        let small = LibrarySpotlightSnapshot(stamp: "stamp", scope: "v1|viewer|token", items: [
            "0123456789abcdef0123456789abcdef": 1, "00ff": .max, "123456": 3, "12345": 4, "ABCDEF": 5,
            "movie-1": 6, "a|b/c é": 7, "": 8,
        ])
        let encoded = try XCTUnwrap(small.encoded())
        XCTAssertEqual(LibrarySpotlightSnapshot(encoded: encoded), small)
        XCTAssertNil(LibrarySpotlightSnapshot(encoded: Data()))
        XCTAssertNil(LibrarySpotlightSnapshot(encoded: encoded.dropLast()))
        XCTAssertNil(LibrarySpotlightSnapshot(encoded: encoded + [0]))
        var damaged = encoded
        damaged[encoded.count - 40] ^= 0x80
        XCTAssertNil(LibrarySpotlightSnapshot(encoded: damaged))
        XCTAssertNil(LibrarySpotlightSnapshot(stamp: "stamp", scope: "scope", items: [String(repeating: "x", count: 40_000): 1])
            .encoded(), "too long for the format, so no list is kept")

        // 150,000 titles, with IDs shaped as each kind of server's are.
        let count = 150_000
        func hex(_ number: Int) -> String {
            // Multiplying by an odd number never gives two numbers the same ID.
            [UInt64(number) &* 0x9E37_79B9_7F4A_7C15, UInt64(number) &* 0xC2B2_AE3D_27D4_EB4F].map {
                let digits = String($0, radix: 16)
                return String(repeating: "0", count: 16 - digits.count) + digits
            }.joined()
        }
        let shapes: [(name: String, id: (Int) -> String)] = [
            ("32 hex characters", { hex($0) }),
            ("numbers", { String(1_000 + $0 * 3) }),
            ("UUIDs with dashes", { number in
                let digits = hex(number)
                return [digits.prefix(8), digits.dropFirst(8).prefix(4), digits.dropFirst(12).prefix(4),
                        digits.dropFirst(16).prefix(4), digits.dropFirst(20)].joined(separator: "-")
            }),
        ]
        for shape in shapes {
            var items = [String: UInt64](minimumCapacity: count)
            for number in 0..<count { items[shape.id(number)] = UInt64(number) &* 0x9E37_79B9_7F4A_7C15 }
            XCTAssertEqual(items.count, count)
            let scope = "v1|\(LibrarySpotlightPlan.hash(["viewer"]))|\(UUID().uuidString)"
            let snapshot = LibrarySpotlightSnapshot(stamp: UUID().uuidString, scope: scope, items: items)
            let started = Date()
            let data = try XCTUnwrap(snapshot.encoded())
            let written = Date()
            XCTAssertEqual(LibrarySpotlightSnapshot(encoded: data), snapshot)
            print("Spotlight snapshot, \(count) titles, \(shape.name): \(data.count) bytes, "
                + "encoded in \(Int(written.timeIntervalSince(started) * 1_000)) ms, "
                + "decoded in \(Int(Date().timeIntervalSince(written) * 1_000)) ms")
            XCTAssertLessThan(data.count, 8_000_000)
        }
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

/// `body` with the checksum a saved list ends with, so a test can change
/// one thing in a list and leave the checksum right.
private func resealed(_ body: Data) -> Data {
    body + Data(SHA256.hash(data: body))
}

// MARK: Test doubles

/// Records what reaches Spotlight and keeps the items as Spotlight would.
private final class RecordingSpotlightIndex: LibrarySpotlightIndexing, @unchecked Sendable {
    enum Call: Equatable {
        case deleteAll
        case index([String])
        /// Sorted, because the order isn't part of the behaviour.
        case delete([String])
    }

    /// How much work Spotlight was given.
    struct Counts: Equatable {
        var deleteAll = 0
        var indexCalls = 0
        var indexed = 0
        var deleteCalls = 0
        var deleted = 0
    }

    struct Failure: Error {}

    private let lock = NSLock()
    private var recorded: [Call] = []
    private var stored: [LibrarySpotlightEntry] = []
    private var hook: (@Sendable () async -> Void)?
    private var lostHandler: LibrarySpotlightLossHandler?
    private var pendingLoss: (@MainActor @Sendable () -> Bool)?

    var calls: [Call] { lock.withLock { recorded } }
    var items: [LibrarySpotlightEntry] { lock.withLock { stored } }
    var batchSizes: [Int] {
        calls.compactMap { call in
            if case .index(let ids) = call { return ids.count }
            return nil
        }
    }

    var counts: Counts {
        calls.reduce(into: Counts()) { counts, call in
            switch call {
            case .deleteAll:
                counts.deleteAll += 1
            case .index(let ids):
                counts.indexCalls += 1
                counts.indexed += ids.count
            case .delete(let ids):
                counts.deleteCalls += 1
                counts.deleted += ids.count
            }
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

    private var queuedIndexResults: [Bool] = []
    /// Whether the next batches go in, in order. Those after them do.
    func queueIndexResults(_ results: [Bool]) {
        lock.withLock { queuedIndexResults = results }
    }

    func index(_ entries: [LibrarySpotlightEntry]) async throws {
        let succeeds = lock.withLock {
            recorded.append(.index(entries.map(\.uniqueIdentifier)))
            guard queuedIndexResults.isEmpty || queuedIndexResults.removeFirst() else { return false }
            // An item takes the place of one with the same identifier.
            var positions: [String: Int] = [:]
            for (position, entry) in stored.enumerated() { positions[entry.uniqueIdentifier] = position }
            for entry in entries {
                if let position = positions[entry.uniqueIdentifier] {
                    stored[position] = entry
                } else {
                    positions[entry.uniqueIdentifier] = stored.count
                    stored.append(entry)
                }
            }
            return true
        }
        guard succeeds else { throw Failure() }
        await afterIndex?()
    }

    private var queuedDeleteIdentifiersResults: [Bool] = []
    /// Whether the next removals of some items work, in order. Those after
    /// them do.
    func queueDeleteIdentifiersResults(_ results: [Bool]) {
        lock.withLock { queuedDeleteIdentifiersResults = results }
    }

    func delete(identifiers: [String]) async throws {
        let succeeds = lock.withLock {
            recorded.append(.delete(identifiers.sorted()))
            guard queuedDeleteIdentifiersResults.isEmpty || queuedDeleteIdentifiersResults.removeFirst() else { return false }
            let gone = Set(identifiers)
            stored.removeAll { gone.contains($0.uniqueIdentifier) }
            return true
        }
        guard succeeds else { throw Failure() }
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

    func onItemsLost(_ handler: @escaping LibrarySpotlightLossHandler) {
        lock.withLock { lostHandler = handler }
    }

    /// Hold back the main-actor step so a run can finish in between.
    func noteItemsLost() {
        let handler = lock.withLock { lostHandler }
        let invalidate = handler?()
        lock.withLock { pendingLoss = invalidate }
    }

    @MainActor
    func finishLoss() -> Bool {
        let invalidate = lock.withLock {
            defer { pendingLoss = nil }
            return pendingLoss
        }
        return invalidate?() == true
    }

    /// Spotlight loses its items, apart from any in `keeping`, and asks for
    /// them again. As Core Spotlight's delegate does, it waits for the
    /// handler, and acknowledges only if the handler says the loss is
    /// recorded.
    func loseItems(keeping kept: Set<String> = [], acknowledged: @Sendable () async -> Void = {}) async {
        let handler = lock.withLock {
            stored.removeAll { !kept.contains($0.uniqueIdentifier) }
            return lostHandler
        }
        if let invalidate = handler?(), await invalidate() { await acknowledged() }
    }
}

/// What happened, in order, from any thread.
private final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [String] = []

    var all: [String] { lock.withLock { events } }

    func add(_ event: String) {
        lock.withLock { events.append(event) }
    }
}

/// What the device held each time it was asked: the marker and stamp in
/// the defaults, and whether the list's file was there.
private final class SavedState: @unchecked Sendable {
    struct State: Equatable {
        let marker: String?
        let snapshot: String?
        let fileExists: Bool
        var lossRecorded = false
    }

    private let lock = NSLock()
    private var states: [State] = []

    var recorded: [State] { lock.withLock { states } }

    @MainActor
    func record(_ harness: Harness) {
        let state = State(marker: harness.defaults.string(forKey: LibrarySpotlightIndexer.markerKey),
                          snapshot: harness.defaults.string(forKey: LibrarySpotlightIndexer.snapshotKey),
                          fileExists: harness.snapshotExists, lossRecorded: harness.lossRecorded)
        lock.withLock { states.append(state) }
    }
}

/// The library's titles, read off the main actor by a run.
private final class TitleBox: @unchecked Sendable {
    private let lock = NSLock()
    private var titles: [StudioLibraryDatabase.SearchTitle]

    init(_ titles: [StudioLibraryDatabase.SearchTitle]) {
        self.titles = titles
    }

    var value: [StudioLibraryDatabase.SearchTitle] {
        get { lock.withLock { titles } }
        set { lock.withLock { titles = newValue } }
    }
}

/// Lets a test deliver a request at the exact point the stamp is saved.
private final class SpotlightDefaults: UserDefaults {
    var didSetValue: (@Sendable (String) -> Void)?

    override func set(_ value: Any?, forKey key: String) {
        super.set(value, forKey: key)
        didSetValue?(key)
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
    let defaults: SpotlightDefaults
    let preferences: LibrarySpotlightPreferences
    private let titleBox: TitleBox
    /// What the library file holds now.
    var titles: [StudioLibraryDatabase.SearchTitle] {
        get { titleBox.value }
        set { titleBox.value = newValue }
    }
    let removalRetryDelays: [Duration]
    private let retryGate: (stream: AsyncStream<Void>, continuation: AsyncStream<Void>.Continuation)?

    func releaseRetry() {
        retryGate?.continuation.finish()
    }

    /// The list of what the last complete run left, in a folder of its own
    /// rather than the app's Caches.
    let snapshotURL: URL
    var snapshotExists: Bool { FileManager.default.fileExists(atPath: snapshotURL.path) }
    /// Whether the record that Spotlight asked for its items again is on
    /// the device, beside the list.
    var lossRecorded: Bool {
        FileManager.default.fileExists(atPath: snapshotURL.appendingPathExtension("lost").path)
    }
    /// This device's copy of the index. A new one stands for another device.
    var indexToken = "this-device"
    var viewerResult: Result<HomeScreenViewer, TopShelfAccess.Refusal>
    var library: LibrarySpotlightPlan.LibraryFile?
    private(set) var indexer: LibrarySpotlightIndexer!

    /// No retries unless a test asks, so a failed removal waits for the
    /// next check.
    init(enabled: Bool = true, titles: [StudioLibraryDatabase.SearchTitle] = [
        .init(contentId: "movie-1", type: "Movie", title: "Interstellar", year: 2014),
    ], removalRetryDelays: [Duration] = [], holdRetry: Bool = false) throws {
        retryGate = holdRetry ? AsyncStream<Void>.makeStream() : nil
        self.removalRetryDelays = holdRetry ? [.zero] : removalRetryDelays
        let suiteName = "vivid.tests.spotlight.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(SpotlightDefaults(suiteName: suiteName))
        let preferences = LibrarySpotlightPreferences(defaults: defaults)
        preferences.setEnabled(enabled)
        self.suiteName = suiteName
        self.defaults = defaults
        self.preferences = preferences
        titleBox = TitleBox(titles)
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("vivid.tests.spotlight.\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        snapshotURL = folder.appendingPathComponent("SpotlightLibrarySnapshot")
        viewerResult = .success(Harness.viewer)
        library = Harness.libraryFile()
        indexer = makeIndexer()
    }

    /// A new indexer over the same Spotlight, defaults and files, as a later
    /// launch has.
    func makeIndexer() -> LibrarySpotlightIndexer {
        let titleBox = titleBox
        return LibrarySpotlightIndexer(
            index: index,
            defaults: defaults,
            preferences: preferences,
            viewer: { [unowned self] in self.viewerResult },
            libraryFile: { [unowned self] in self.library },
            loadTitles: { _ in titleBox.value },
            indexToken: indexToken,
            snapshotURL: snapshotURL,
            removalRetryDelays: removalRetryDelays,
            waitForRetryDelay: { [retryGate] delay in
                if let retryGate {
                    for await _ in retryGate.stream {}
                } else {
                    try? await Task.sleep(for: delay)
                }
            }
        )
    }

    /// The marker a complete run saves for the viewer and library as they
    /// are now.
    func storedMarker(file: StaticString = #filePath, line: UInt = #line) -> String? {
        guard case .index(let target) = LibrarySpotlightPlan.decide(isEnabled: true, viewer: viewerResult, library: library)
        else {
            XCTFail("the viewer is allowed", file: file, line: line)
            return nil
        }
        return indexer.storedMarker(for: target)
    }

    /// Runs the next check and expects it to remove everything, add every
    /// title and mark the library done.
    func assertNextRunReplacesEverything(
        relaunch: Bool = false, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        if relaunch { indexer = makeIndexer() }
        index.clearCalls()
        indexer.revalidate()
        await indexer.waitUntilIdle()
        XCTAssertEqual(index.calls.first, .deleteAll, file: file, line: line)
        let batches = (titles.count + LibrarySpotlightPlan.batchSize - 1) / LibrarySpotlightPlan.batchSize
        XCTAssertEqual(index.counts, .init(deleteAll: 1, indexCalls: batches, indexed: titles.count, deleteCalls: 0, deleted: 0),
                       file: file, line: line)
        XCTAssertEqual(defaults.string(forKey: LibrarySpotlightIndexer.markerKey), storedMarker(file: file, line: line),
                       file: file, line: line)
        XCTAssertNotNil(defaults.string(forKey: LibrarySpotlightIndexer.snapshotKey), file: file, line: line)
    }

    /// Makes the list's file one that can't be deleted, or lets it go again.
    func setSnapshotLocked(_ locked: Bool) throws {
        try FileManager.default.setAttributes([.immutable: locked], ofItemAtPath: snapshotURL.path)
    }

    func tearDown() {
        releaseRetry()
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: snapshotURL.deletingLastPathComponent())
    }
}
#endif
