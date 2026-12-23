import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// A Spotlight choice outlasts its rows being empty, hidden or not loaded.
/// Every store here has its own defaults, server and profile.
@MainActor
final class SpotlightRowChoiceTests: XCTestCase {
    private static let providers: [MediaServerProvider] = [.silo, .emby, .jellyfin]

    func testAnEmptiedRowKeepsTheChoiceWhileTheFirstRowsFillIn() throws {
        for provider in Self.providers {
            let rig = try makeRig(provider, choice: ["resume"])
            let others = try ["a", "b", "c", "d"].map { try row($0) }

            // Home drops empty rows, and so does Silo's own list.
            rig.spotlight.initializeIfNeeded(from: others)
            if provider == .silo { rig.spotlight.initializeIfNeeded(from: others, isServerList: true) }
            XCTAssertEqual(rig.spotlight.slides(from: others).map(\.rowID), ["a", "b", "c"], provider.name)
            XCTAssertEqual(rig.spotlight.selectedRowIDs, ["resume"], provider.name)
            XCTAssertEqual(try rig.saved(), ["resume"], provider.name)

            // Emby and Jellyfin send the row with nothing in it.
            let empty = [try row("resume", type: "continue_watching", items: 0)] + others
            rig.spotlight.initializeIfNeeded(from: empty, isServerList: true)
            XCTAssertEqual(rig.spotlight.slides(from: empty).map(\.rowID), ["a", "b", "c"], provider.name)
            XCTAssertEqual(try rig.saved(), ["resume"], provider.name)

            let refilled = [try row("resume", type: "continue_watching", items: 2)] + others
            rig.spotlight.initializeIfNeeded(from: refilled, isServerList: true)
            XCTAssertEqual(rig.spotlight.slides(from: refilled).map(\.rowID), ["resume", "resume"], provider.name)
        }
    }

    func testChosenRowsThatStillHaveItemsAreNotPadded() throws {
        let rig = try makeRig(.silo, choice: ["resume", "c"])
        let rows = try ["a", "b", "c"].map { try row($0) }
        rig.spotlight.initializeIfNeeded(from: rows, isServerList: true)
        XCTAssertEqual(rig.spotlight.slides(from: rows).map(\.rowID), ["c"])
        XCTAssertEqual(try rig.saved(), ["resume", "c"])
    }

    func testSpotlightTurnedOffStaysOff() throws {
        for provider in Self.providers {
            let rig = try makeRig(provider, choice: [])
            let rows = try ["a", "b"].map { try row($0) }
            rig.spotlight.initializeIfNeeded(from: rows)
            rig.spotlight.initializeIfNeeded(from: rows, isServerList: true)
            XCTAssertTrue(rig.spotlight.slides(from: rows).isEmpty, provider.name)
            XCTAssertEqual(try rig.saved(), [], provider.name)
        }
    }

    func testTheFirstChoiceIsTheFirstThreeRowsWithItems() throws {
        let rig = try makeRig(.silo, choice: nil)
        rig.spotlight.initializeIfNeeded(from: [])
        XCTAssertNil(try rig.saved())
        let rows = [try row("empty", items: 0)] + (try ["a", "b", "c", "d"].map { try row($0) })
        rig.spotlight.initializeIfNeeded(from: rows)
        XCTAssertEqual(try rig.saved(), ["a", "b", "c"])
    }

    func testOnlyJellyfinsWholeListStartsTheChoiceOver() throws {
        let rows = try ["a", "b", "c", "d"].map { try row($0) }
        for provider in Self.providers {
            let rig = try makeRig(provider, choice: ["removed"])
            rig.spotlight.initializeIfNeeded(from: rows)
            XCTAssertEqual(try rig.saved(), ["removed"], provider.name)
            rig.spotlight.initializeIfNeeded(from: rows, isServerList: true)
            XCTAssertEqual(try rig.saved(), provider == .jellyfin ? ["a", "b", "c"] : ["removed"], provider.name)
        }

        // A row saved in Vivid is never in a server's list.
        let local = try makeRig(.jellyfin, choice: ["removed", "smart:one"])
        local.spotlight.initializeIfNeeded(from: rows, isServerList: true)
        XCTAssertEqual(try local.saved(), ["removed", "smart:one"])
    }

    func testTheCombinedRowKeepsItsNameWhileContinueWatchingIsLeftOut() throws {
        let rig = try makeRig(.silo, choice: ["silo-resume"], combined: true)
        let others = try ["a", "b"].map { try row($0) }
        let nextUp = try row("silo-next", type: "next_up")
        let both = [try row("silo-resume", type: "continue_watching"), nextUp] + others
        rig.spotlight.initializeIfNeeded(from: both, isServerList: true)

        // The next launch finds nothing in Continue Watching.
        let relaunched = rig.reopened()
        relaunched.initializeIfNeeded(from: [nextUp] + others, isServerList: true)
        XCTAssertEqual(relaunched.slides(from: [nextUp] + others).map(\.id), ["silo-next-0"])
        XCTAssertEqual(relaunched.sourceSections(from: [nextUp] + others).map(\.id), ["silo-resume", "a", "b"])
        XCTAssertEqual(try rig.saved(), ["silo-resume"])
    }

    func testAChosenNextUpRowBecomesTheCombinedRowOnceItsNameIsKnown() throws {
        let rig = try makeRig(.silo, choice: ["silo-next", "a"], combined: true)
        let nextUp = try row("silo-next", type: "next_up")
        let other = try row("a")
        rig.spotlight.initializeIfNeeded(from: [nextUp, other], isServerList: true)
        XCTAssertEqual(rig.spotlight.slides(from: [nextUp, other]).map(\.id), ["silo-next-0", "a-0"])
        XCTAssertEqual(try rig.saved(), ["silo-next", "a"])

        let both = [try row("silo-resume", type: "continue_watching"), nextUp, other]
        rig.spotlight.initializeIfNeeded(from: both, isServerList: true)
        XCTAssertEqual(try rig.saved(), ["silo-resume", "a"])
    }

    func testAProfileSwitchKeepsBothChoices() throws {
        let rig = try makeRig(.jellyfin, choice: ["resume"])
        let rows = try ["a", "b"].map { try row($0) }
        let first = rig.key.value
        rig.key.value = first + ".other"
        try rig.save(["elsewhere"])
        // Rows still on screen from the first profile.
        rig.spotlight.initializeIfNeeded(from: rows)
        XCTAssertEqual(rig.spotlight.selectedRowIDs, ["elsewhere"])
        XCTAssertEqual(try rig.saved(), ["elsewhere"])
        rig.key.value = first
        rig.spotlight.initializeIfNeeded(from: rows)
        XCTAssertEqual(try rig.saved(), ["resume"])
    }

    // MARK: Fixture

    @MainActor
    private final class Key {
        var value = "tvos.homeSpotlight.v1.\(UUID().uuidString)"
    }

    @MainActor
    private struct Rig {
        let defaults: SharedDefaults
        let key: Key
        let reopened: () -> TVHomeSpotlightPreferences
        let spotlight: TVHomeSpotlightPreferences

        func saved() throws -> [String]? {
            try defaults.data(forKey: key.value).map { try JSONDecoder().decode([String].self, from: $0) }
        }

        func save(_ ids: [String]) throws {
            defaults.set(try JSONEncoder().encode(ids), forKey: key.value)
        }
    }

    private func makeRig(_ provider: MediaServerProvider, choice: [String]?, combined: Bool = false) throws -> Rig {
        let suiteName = "spotlight-row-choice-tests.\(UUID().uuidString)"
        let suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suiteName) }
        let defaults = SharedDefaults(suite: suite, standard: suite)
        let layout = #"{"orderedSectionIds":[],"hiddenSectionIds":[],"seenSectionIds":[],"combineSiloNextUp":\#(combined)}"#
        defaults.set(Data(layout.utf8), forKey: "layout")
        let home = HomeSectionPreferences(defaults: defaults, storageKey: { "layout" })
        let key = Key()
        if let choice { defaults.set(try JSONEncoder().encode(choice), forKey: key.value) }
        let open = {
            TVHomeSpotlightPreferences(defaults: defaults, home: { home }, provider: { provider }, storageKey: { key.value })
        }
        return Rig(defaults: defaults, key: key, reopened: open, spotlight: open())
    }

    private func row(_ id: String, type: String = "latest", items count: Int = 1) throws -> ResolvedSection {
        let items = try (0..<count).map { index in
            try JSONDecoder().decode(SectionItem.self, from: Data(#"{"contentId":"\#(id)-\#(index)","type":"movie","title":"Test"}"#.utf8))
        }
        return ResolvedSection(id: id, sectionType: type, title: id, featured: false, itemLimit: nil, totalCount: count,
                               isCustom: false, customized: false, items: items)
    }
}
