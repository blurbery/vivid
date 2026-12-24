import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// A hidden row turned back on without the server is still there, with the
/// Spotlight it feeds, on the next launch. Row IDs are made up for each test,
/// so the simulator's own layout never hides them.
@MainActor
final class SpotlightRowBackOnTests: XCTestCase {
    private let a = "a-\(UUID().uuidString)"
    private let hidden = "hidden-\(UUID().uuidString)"
    private let c = "c-\(UUID().uuidString)"

    func testARowTurnedBackOnOfflineFeedsTheSpotlightAfterARelaunch() async throws {
        let directory = try temporaryDirectory()
        let rows = [try row(a), try row(c)]
        let held = [rows[0], try row(hidden, items: 3), rows[1]]
        // What Home saved while the row was hidden: its slides, not the row.
        let slides = held[1].items.map { TVHomeSpotlightSlide(item: $0, rowID: hidden, rowTitle: hidden) }
        try save(rows, spotlight: slides, scope: "test", in: directory)
        let spotlight = try makeSpotlight(choice: [hidden])
        let home = try makeHome()
        func slidesAtLaunch(_ saved: [ResolvedSection]) -> [TVHomeSpotlightSlide] {
            spotlight.slides(from: TVHomeMetadataCache.rebuildingHiddenRows(from: slides, into: saved, home: home))
        }
        // Without the row the first Home rows stand in.
        XCTAssertEqual(slidesAtLaunch(rows).map(\.rowID), [a, c])

        let writer = HomeMetadataWriter()
        let cache = TVHomeMetadataCache(writer: writer, snapshotDirectory: directory, currentScope: { "test" })
        cache.activate()
        holding(held) { cache.reconcilePreferences(turnedOn: [hidden]) }
        _ = await writer.read { @Sendable in true }
        cache.deactivate()

        let relaunched = TVHomeMetadataCache(writer: writer, snapshotDirectory: directory, currentScope: { "test" })
        relaunched.activate()
        // The whole row, where Home had it.
        let saved = relaunched.snapshot.rows.map(\.section)
        XCTAssertEqual(saved, held)
        XCTAssertEqual(slidesAtLaunch(saved), slides)
        relaunched.deactivate()
        _ = await writer.read { @Sendable in true }
    }

    func testOnlyTheRowTurnedOnIsAdded() async throws {
        let directory = try temporaryDirectory()
        let saved = [try row(c)]
        try save(saved, scope: "test", in: directory)
        let writer = HomeMetadataWriter()
        let cache = TVHomeMetadataCache(writer: writer, snapshotDirectory: directory, currentScope: { "test" })
        cache.activate()
        // Row a was cleared in Home Cache, so it stays out. A row Home doesn't
        // hold can't be added, and one already saved is left as it is.
        let held = [try row(a), try row(c, items: 2)]
        holding(held) {
            cache.reconcilePreferences(turnedOn: [hidden, c])
            XCTAssertEqual(cache.snapshot.rows.map(\.section), saved)
            cache.reconcilePreferences()
            XCTAssertEqual(cache.snapshot.rows.map(\.section), saved)
        }
        cache.deactivate()
        _ = await writer.read { @Sendable in true }
    }

    func testAnotherProfilesRowsAreNeverSaved() async throws {
        let directory = try temporaryDirectory()
        try save([try row(a)], scope: "first", in: directory)
        var scope = "first"
        let writer = HomeMetadataWriter()
        let cache = TVHomeMetadataCache(writer: writer, snapshotDirectory: directory, currentScope: { scope })
        cache.activate()
        scope = "second"
        let held = [try row(a), try row(hidden)]
        holding(held) { cache.reconcilePreferences(turnedOn: [hidden]) }
        XCTAssertEqual(cache.snapshot.rows.map(\.section.id), [a])
        cache.deactivate()
        _ = await writer.read { @Sendable in true }
    }

    // MARK: Fixture

    /// Runs `body` with these as the rows Home holds, then puts back the
    /// app's own.
    private func holding(_ sections: [ResolvedSection], _ body: () -> Void) {
        let cache = ResponseCache.shared
        let own = cache.get(CacheKey.homeSections, as: SectionsResponse.self)
        cache.set(SectionsResponse(sections: sections), for: CacheKey.homeSections)
        defer {
            if let own {
                cache.set(own, for: CacheKey.homeSections)
            } else {
                cache.remove(CacheKey.homeSections)
            }
        }
        body()
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func save(_ rows: [ResolvedSection], spotlight: [TVHomeSpotlightSlide] = [], scope: String, in directory: URL) throws {
        let date = Date(timeIntervalSince1970: 1_791_000_000)
        var snapshot = TVHomeMetadataCache.Snapshot()
        snapshot.rows = rows.map { TVHomeMetadataCache.Row(section: $0, updatedAt: date) }
        snapshot.spotlight = spotlight
        snapshot.spotlightUpdatedAt = date
        try JSONEncoder().encode(snapshot).write(to: directory.appendingPathComponent(scope + ".json"))
    }

    private func makeDefaults() throws -> SharedDefaults {
        let suiteName = "spotlight-row-back-on-tests.\(UUID().uuidString)"
        let suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suiteName) }
        return SharedDefaults(suite: suite, standard: suite)
    }

    private func makeHome() throws -> HomeSectionPreferences {
        HomeSectionPreferences(defaults: try makeDefaults(), storageKey: { "layout" })
    }

    private func makeSpotlight(choice: [String]) throws -> TVHomeSpotlightPreferences {
        let defaults = try makeDefaults()
        let home = try makeHome()
        defaults.set(try JSONEncoder().encode(choice), forKey: "choice")
        return TVHomeSpotlightPreferences(defaults: defaults, home: { home }, provider: { .silo }, storageKey: { "choice" })
    }

    private func row(_ id: String, items count: Int = 1) throws -> ResolvedSection {
        let items = try (0..<count).map { index in
            try JSONDecoder().decode(SectionItem.self, from: Data(#"{"contentId":"\#(id)-\#(index)","type":"movie","title":"Test"}"#.utf8))
        }
        return ResolvedSection(id: id, sectionType: "latest", title: id, featured: false, itemLimit: nil, totalCount: count,
                               isCustom: false, customized: false, items: items)
    }
}
