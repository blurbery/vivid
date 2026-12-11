import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Search keeps each saved profile's six most recent searches on the device.
/// These cover the list's order and limit, and that one profile never sees
/// another's searches or keeps them after it's gone.
@MainActor
final class RecentSearchesTests: XCTestCase {
    // Set in setUp and cleared in tearDown, which XCTest calls on the main
    // thread like the tests, but which override nonisolated methods.
    nonisolated(unsafe) private var defaults: UserDefaults!
    nonisolated(unsafe) private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "RecentSearchesTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    func testNewestFirstWithoutRepeatsAndOnlySix() {
        var list: [String] = []
        for query in ["one", "two", "three", "four", "five", "six", "seven"] {
            list = RecentSearches.adding(query, to: list)
        }
        XCTAssertEqual(list, ["seven", "six", "five", "four", "three", "two"])

        // Searching again moves it to the front, keeping the newer spelling.
        list = RecentSearches.adding("  Fóur ", to: list)
        XCTAssertEqual(list, ["Fóur", "seven", "six", "five", "three", "two"])

        // Blank text changes nothing.
        XCTAssertEqual(RecentSearches.adding("   ", to: list), list)
    }

    func testProfilesKeepTheirOwnSearches() {
        let store = RecentSearches(defaults: defaults)
        store.record("dune", for: "a")
        store.record("bluey", for: "b")
        store.record("ignored", for: nil)

        // Saved, so a relaunch reads the same lists.
        let reloaded = RecentSearches(defaults: defaults)
        XCTAssertEqual(reloaded.queries(for: "a"), ["dune"])
        XCTAssertEqual(reloaded.queries(for: "b"), ["bluey"])
        XCTAssertEqual(reloaded.queries(for: nil), [])

        reloaded.remove("dune", for: "a")
        XCTAssertEqual(reloaded.queries(for: "a"), [])
        reloaded.clear(for: "b")
        XCTAssertNil(defaults.object(forKey: RecentSearches.storageKey))
    }

    func testProfilesNoLongerSavedLoseTheirSearches() {
        let store = RecentSearches(defaults: defaults)
        store.record("dune", for: "kept")
        store.record("bluey", for: "deleted")
        store.keepOnly(profileIDs: ["kept"])
        XCTAssertEqual(RecentSearches(defaults: defaults).queries(for: "kept"), ["dune"])
        XCTAssertEqual(RecentSearches(defaults: defaults).queries(for: "deleted"), [])
    }
}
