import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// A hidden row turned back on without the server is still there, with the
/// Spotlight it feeds, on the next launch. Each test has its own layout,
/// Spotlight choice, held rows and folder.
@MainActor
final class SpotlightRowBackOnTests: XCTestCase {
    func testARowTurnedBackOnOfflineFeedsTheSpotlightAfterARelaunch() async throws {
        let rig = try makeRig(hidden: ["b"], choice: ["b"])
        let rows = [try row("a"), try row("c")]
        rig.held.sections = [rows[0], try row("b", items: 3), rows[1]]
        let slides = rig.held.sections[1].items.map { TVHomeSpotlightSlide(item: $0, rowID: "b", rowTitle: "b") }
        // Home saved the hidden row's slides, not the row.
        try rig.save(rows, spotlight: slides)
        let cache = rig.open()
        cache.activate()

        // As an edit here or on another device leaves the layout.
        rig.hide([])
        XCTAssertEqual(rig.home.reloadAfterSync(), ["b"])
        XCTAssertEqual(rig.slidesAtLaunch(cache).map(\.rowID), ["a", "c"], "Without the row, the first Home rows stand in")
        cache.reconcilePreferences(turnedOn: ["b"])
        _ = await rig.writer.read { @Sendable in true }
        cache.deactivate()

        let relaunched = rig.open()
        relaunched.activate()
        // The whole row, where Home had it.
        XCTAssertEqual(relaunched.snapshot.rows.map(\.section), rig.held.sections)
        XCTAssertEqual(rig.slidesAtLaunch(relaunched), slides)
        relaunched.deactivate()
        _ = await rig.writer.read { @Sendable in true }
    }

    func testASyncedLayoutReportsOnlyRowsItTurnedOnForTheSameProfile() throws {
        let rig = try makeRig(hidden: ["b", "c"], choice: [])
        XCTAssertEqual(rig.home.reloadAfterSync(), [])
        rig.hide(["a", "c"])
        XCTAssertEqual(rig.home.reloadAfterSync(), ["b"])
        // Another profile hides nothing, which isn't a row turned on.
        rig.held.layoutKey = "other"
        XCTAssertEqual(rig.home.reloadAfterSync(), [])
        XCTAssertTrue(rig.home.hiddenSectionIds.isEmpty)
    }

    /// A watchlist change in the same sync empties Home's rows first.
    func testARowIsSavedFromRowsTakenBeforeTheyWereDropped() async throws {
        let rig = try makeRig(hidden: [], choice: [])
        try rig.save([try row("a")])
        let cache = rig.open()
        cache.activate()
        let held = [try row("a"), try row("b")]
        rig.held.isDropped = true
        cache.reconcilePreferences(turnedOn: ["b"])
        XCTAssertEqual(cache.snapshot.rows.map(\.section.id), ["a"])
        cache.reconcilePreferences(turnedOn: ["b"], held: held)
        XCTAssertEqual(cache.snapshot.rows.map(\.section), held)
        cache.deactivate()
        _ = await rig.writer.read { @Sendable in true }
    }

    func testOnlyTheRowTurnedOnIsAdded() async throws {
        let rig = try makeRig(hidden: [], choice: [])
        let saved = [try row("c")]
        try rig.save(saved)
        let cache = rig.open()
        cache.activate()
        // Row a was cleared in Home Cache, so it stays out. A row Home doesn't
        // hold can't be added, and one already saved is left as it is.
        rig.held.sections = [try row("a"), try row("c", items: 2)]
        cache.reconcilePreferences(turnedOn: ["b", "c"])
        XCTAssertEqual(cache.snapshot.rows.map(\.section), saved)
        cache.reconcilePreferences()
        XCTAssertEqual(cache.snapshot.rows.map(\.section), saved)
        cache.deactivate()
        _ = await rig.writer.read { @Sendable in true }
    }

    func testAnotherProfilesRowsAreNeverSaved() async throws {
        let rig = try makeRig(hidden: [], choice: [])
        try rig.save([try row("a")])
        let cache = rig.open()
        cache.activate()
        rig.held.scope = "second"
        rig.held.sections = [try row("a"), try row("b")]
        cache.reconcilePreferences(turnedOn: ["b"])
        XCTAssertEqual(cache.snapshot.rows.map(\.section.id), ["a"])
        cache.deactivate()
        _ = await rig.writer.read { @Sendable in true }
    }

    // MARK: Fixture

    @MainActor
    private final class Held {
        var sections: [ResolvedSection] = []
        var isDropped = false
        var scope = "first"
        var layoutKey = "layout"
    }

    @MainActor
    private struct Rig {
        let directory: URL
        let defaults: SharedDefaults
        let held: Held
        let home: HomeSectionPreferences
        let spotlight: TVHomeSpotlightPreferences
        let writer = HomeMetadataWriter()

        func open() -> TVHomeMetadataCache {
            TVHomeMetadataCache(writer: writer, snapshotDirectory: directory, currentScope: { [held] in held.scope },
                                homePreferences: { [home] in home }, spotlightPreferences: { [spotlight] in spotlight },
                                heldSections: { [held] in held.isDropped ? nil : held.sections })
        }

        func save(_ rows: [ResolvedSection], spotlight slides: [TVHomeSpotlightSlide] = []) throws {
            let date = Date(timeIntervalSince1970: 1_791_000_000)
            var snapshot = TVHomeMetadataCache.Snapshot()
            snapshot.rows = rows.map { TVHomeMetadataCache.Row(section: $0, updatedAt: date) }
            snapshot.spotlight = slides
            snapshot.spotlightUpdatedAt = date
            try JSONEncoder().encode(snapshot).write(to: directory.appendingPathComponent(held.scope + ".json"))
        }

        func hide(_ ids: [String]) {
            SpotlightRowBackOnTests.hide(ids, in: defaults)
        }

        /// The Spotlight as `hydrate()` gives it to Home.
        func slidesAtLaunch(_ cache: TVHomeMetadataCache) -> [TVHomeSpotlightSlide] {
            spotlight.slides(from: TVHomeMetadataCache.rebuildingHiddenRows(
                from: cache.snapshot.spotlight, into: cache.snapshot.rows.map(\.section), home: home))
        }
    }

    private static func hide(_ ids: [String], in defaults: SharedDefaults) {
        let layout = #"{"orderedSectionIds":[],"hiddenSectionIds":\#(ids),"seenSectionIds":["a","b","c"]}"#
        defaults.set(Data(layout.utf8), forKey: "layout")
    }

    private func makeRig(hidden: [String], choice: [String]) throws -> Rig {
        let suiteName = "spotlight-row-back-on-tests.\(UUID().uuidString)"
        let suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suiteName) }
        let defaults = SharedDefaults(suite: suite, standard: suite)
        Self.hide(hidden, in: defaults)
        defaults.set(try JSONEncoder().encode(choice), forKey: "choice")
        let held = Held()
        let home = HomeSectionPreferences(defaults: defaults, storageKey: { held.layoutKey })
        let spotlight = TVHomeSpotlightPreferences(defaults: defaults, home: { home }, provider: { .silo }, storageKey: { "choice" })
        return Rig(directory: try temporaryDirectory(), defaults: defaults, held: held, home: home, spotlight: spotlight)
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func row(_ id: String, items count: Int = 1) throws -> ResolvedSection {
        let items = try (0..<count).map { index in
            try JSONDecoder().decode(SectionItem.self, from: Data(#"{"contentId":"\#(id)-\#(index)","type":"movie","title":"Test"}"#.utf8))
        }
        return ResolvedSection(id: id, sectionType: "latest", title: id, featured: false, itemLimit: nil, totalCount: count,
                               isCustom: false, customized: false, items: items)
    }
}
