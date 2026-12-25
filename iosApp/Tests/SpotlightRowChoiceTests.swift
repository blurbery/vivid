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
            rig.server(others)
            XCTAssertEqual(rig.spotlight.slides(from: others).map(\.rowID), ["a", "b", "c"], provider.name)
            XCTAssertEqual(rig.spotlight.selectedRowIDs, ["resume"], provider.name)
            XCTAssertEqual(try rig.saved(), ["resume"], provider.name)

            // Emby and Jellyfin send the row with nothing in it.
            let empty = [try row("resume", type: "continue_watching", items: 0)] + others
            rig.server(empty)
            XCTAssertEqual(rig.spotlight.slides(from: empty).map(\.rowID), ["a", "b", "c"], provider.name)
            XCTAssertEqual(try rig.saved(), ["resume"], provider.name)

            let refilled = [try row("resume", type: "continue_watching", items: 2)] + others
            rig.server(refilled)
            XCTAssertEqual(rig.spotlight.slides(from: refilled).map(\.rowID), ["resume", "resume"], provider.name)
        }
    }

    func testChosenRowsThatStillHaveItemsAreNotPadded() throws {
        let rig = try makeRig(.silo, choice: ["resume", "c"])
        let rows = try ["a", "b", "c"].map { try row($0) }
        rig.server(rows)
        XCTAssertEqual(rig.spotlight.slides(from: rows).map(\.rowID), ["c"])
        XCTAssertEqual(try rig.saved(), ["resume", "c"])
    }

    func testSpotlightTurnedOffStaysOff() throws {
        for provider in Self.providers {
            let rig = try makeRig(provider, choice: [])
            let rows = try ["a", "b"].map { try row($0) }
            rig.server(rows)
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

    /// An empty answer from Jellyfin's library list looks as if every library
    /// row had been deleted, so no list replaces a choice.
    func testAListWithoutTheChosenRowsNeverReplacesThem() throws {
        for provider in Self.providers {
            let choice = ["latestmedia_1", "latestmedia_2", "latestmedia_3"]
            let rig = try makeRig(provider, choice: choice)
            let rows = [try row("continue_watching", type: "continue_watching"), try row("next_up", type: "next_up")]
            rig.server(rows)
            XCTAssertEqual(rig.spotlight.slides(from: rows).map(\.rowID), ["continue_watching", "next_up"], provider.name)
            XCTAssertEqual(try rig.saved(), choice, provider.name)
        }
    }

    func testTheCombinedRowKeepsItsNameWhileContinueWatchingIsLeftOut() throws {
        let rig = try makeRig(.silo, choice: ["silo-resume"], combined: true)
        let others = try ["a", "b"].map { try row($0) }
        let nextUp = try row("silo-next", type: "next_up")
        let both = [try row("silo-resume", type: "continue_watching"), nextUp] + others
        rig.server(both)

        // The next launch finds nothing in Continue Watching.
        let relaunched = rig.reopened()
        relaunched.initializeIfNeeded(from: [nextUp] + others)
        XCTAssertEqual(relaunched.slides(from: [nextUp] + others).map(\.id), ["silo-next-0"])
        XCTAssertEqual(relaunched.sourceSections(from: [nextUp] + others).map(\.id), ["silo-resume", "a", "b"])
        XCTAssertEqual(try rig.saved(), ["silo-resume"])
    }

    func testHomesCombinedRowKeepsItsPlaceWhileContinueWatchingIsLeftOut() throws {
        let nextUp = try row("silo-next", type: "next_up")
        let others = try ["a", "b"].map { try row($0) }
        for hidden in [[], ["silo-resume"]] {
            let defaults = try makeDefaults()
            let order = ["silo-resume", "a", "b"]
            let layout: [String: Any] = [
                "orderedSectionIds": order, "hiddenSectionIds": hidden, "seenSectionIds": order,
                "combineSiloNextUp": true, "combineEmbyNextUp": true, "combineJellyfinNextUp": true,
            ]
            defaults.set(try JSONSerialization.data(withJSONObject: layout), forKey: "tvos.homeSections.v2.server.profile")
            let open = { HomeSectionPreferences(defaults: defaults, storageKey: { "tvos.homeSections.v2.server.profile" }) }
            let first = open()
            TVHomeSpotlightPreferences(defaults: defaults, home: { first }, provider: { .silo },
                                       storageKey: { "tvos.homeSpotlight.v1.server.profile" })
                .rememberResumeRow(in: [try row("silo-resume", type: "continue_watching"), nextUp] + others)

            // The next launch finds nothing in Continue Watching.
            let home = open()
            let rows = others + [nextUp]
            home.enforceVisibleRowLimit(in: rows, provider: .silo)
            XCTAssertEqual(home.resumeRowID(for: .silo), "silo-resume")
            // Emby always sends the row, and names a lone Next Up itself.
            XCTAssertNil(home.resumeRowID(for: .emby))
            try XCTSkipUnless(MediaServerProvider.active == .silo, "Home's rows follow the active server")
            XCTAssertEqual(home.editorSections(rows).map(\.id), order)
            XCTAssertEqual(home.feedSections(rows).map(\.id), order.filter { !hidden.contains($0) })
            XCTAssertEqual(home.orderedSectionIds, order)
            XCTAssertEqual(home.hiddenSectionIds, Set(hidden))
        }
    }

    func testAChosenNextUpRowBecomesTheCombinedRowUnderTheServersName() throws {
        let rig = try makeRig(.silo, choice: ["silo-next", "a"], combined: true)
        let nextUp = try row("silo-next", type: "next_up")
        let other = try row("a")
        // Silo left out an empty Continue Watching, so its name isn't known.
        rig.server([nextUp, other])
        XCTAssertEqual(rig.spotlight.slides(from: [nextUp, other]).map(\.id), ["silo-next-0", "a-0"])

        let both = [try row("silo-resume", type: "continue_watching"), nextUp, other]
        // Rows still on screen can be another server's, so they name nothing.
        rig.spotlight.initializeIfNeeded(from: [try row("other-resume", type: "continue_watching"), other])
        XCTAssertFalse(try XCTUnwrap(rig.saved()).contains("other-resume"))

        rig.server(both)
        XCTAssertEqual(rig.spotlight.slides(from: both).map(\.id), ["silo-resume-0", "a-0", "silo-next-0"])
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

    // MARK: The saved Home

    func testAHiddenCombinedRowKeepsItsSavedSlides() throws {
        let home = try makeHome(hidden: ["continue_watching"], combined: true)
        let rig = try makeRig(.jellyfin, choice: ["continue_watching"], combined: true)
        let resume = try row("continue_watching", type: "continue_watching", items: 3)
        // Next Up came back empty, or with titles of its own.
        for count in [0, 2] {
            let nextUp = try row("next_up", type: "next_up", items: count)
            let other = try row("a")
            let slides = rig.spotlight.slides(from: [resume, nextUp, other])
            XCTAssertEqual(slides.count, 3 + count)

            // Home saved the rows it shows, and Next Up isn't hidden itself.
            let sections = TVHomeMetadataCache.rebuildingHiddenRows(from: slides, into: [nextUp, other], home: home)
            XCTAssertEqual(rig.spotlight.slides(from: sections), slides)
            XCTAssertEqual(home.arrangedSections(sections).map(\.id), ["a"])
            // Home Sections lists each row once.
            XCTAssertEqual(home.arrangedSections(sections, includingHidden: true).map(\.id).sorted(), ["a", "continue_watching"])
        }
    }

    // MARK: Emby's hidden rows

    func testSettingsOffersAHiddenRowEmbyDidNotLoad() throws {
        let home = try makeHome(hidden: ["hidden"], combined: false)
        let spotlight = TVHomeSpotlightPreferences(defaults: try makeDefaults(), home: { home }, provider: { .emby },
                                                   storageKey: { "spotlight" })
        let rows = [try row("a"), try row("hidden", items: 0), try row("empty", items: 0)]
        XCTAssertEqual(spotlight.candidates(from: rows).map(\.id), ["a", "hidden"])
        // It can be picked, but never becomes an automatic choice.
        spotlight.initializeIfNeeded(from: spotlight.candidates(from: rows))
        XCTAssertEqual(spotlight.selectedRowIDs, ["a"])
    }

    func testAMissingChoiceLoadsHiddenRowsOnlyWhenTheOthersCannotFillIn() async throws {
        let ids = ["a", "b", "c", "hidden"]
        // Three visible rows have titles, on every refresh.
        for _ in 0..<2 {
            let loaded = try await Self.loadedEmbyRows(ids, choice: ["removed"])
            XCTAssertEqual(loaded, ["a", "b", "c"])
        }
        let short = try await Self.loadedEmbyRows(ids, empty: ["b"], choice: ["removed"])
        XCTAssertEqual(short, ["a", "b", "c", "hidden"])
        // A listed choice with nothing in it borrows from the visible rows.
        let listed = try await Self.loadedEmbyRows(ids, empty: ["a", "b"], choice: ["a"])
        XCTAssertEqual(listed, ["a", "b", "c"])
        let first = try await Self.loadedEmbyRows(ids, choice: nil)
        XCTAssertEqual(first, ["a", "b", "c", "hidden"])
    }

    private nonisolated static func loadedEmbyRows(_ ids: [String], empty: Set<String> = [], choice: [String]?) async throws -> [String] {
        let loaded = LoadedRows()
        let adapter = EmbyAdapter(connection: EmbyConnection(
            serverURL: "https://media.example.test", token: nil, userID: "spotlight-choice", identity: nil
        ))
        let requests = ids.map { id in
            EmbyAdapter.HomeSectionRequest(section: ["id": id, "sectionType": id, "title": id]) {
                await loaded.append(id)
                return empty.contains(id) ? ["items": [[String: Any]](), "total": 0] : ["items": [["contentId": id]], "total": 1]
            }
        }
        _ = try await adapter.loadHomeSections(requests, hidden: ["hidden"], spotlight: choice, combine: false,
                                               shown: HomeRowRecovery.ShownRows.none)
        return await loaded.ids.sorted()
    }

    private actor LoadedRows {
        private(set) var ids: [String] = []
        func append(_ id: String) { ids.append(id) }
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

        /// The active server's own answer, as `fetchHomeSections()` takes it.
        func server(_ sections: [ResolvedSection]) {
            spotlight.rememberResumeRow(in: sections)
            spotlight.initializeIfNeeded(from: sections)
        }

        func saved() throws -> [String]? {
            try defaults.data(forKey: key.value).map { try JSONDecoder().decode([String].self, from: $0) }
        }

        func save(_ ids: [String]) throws {
            defaults.set(try JSONEncoder().encode(ids), forKey: key.value)
        }
    }

    private func makeDefaults() throws -> SharedDefaults {
        let suiteName = "spotlight-row-choice-tests.\(UUID().uuidString)"
        let suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suiteName) }
        return SharedDefaults(suite: suite, standard: suite)
    }

    /// Combines on every server, so the active one doesn't matter.
    private func makeHome(hidden: [String] = [], combined: Bool) throws -> HomeSectionPreferences {
        let defaults = try makeDefaults()
        let layout: [String: Any] = [
            "orderedSectionIds": [String](), "hiddenSectionIds": hidden, "seenSectionIds": hidden,
            "combineSiloNextUp": combined, "combineEmbyNextUp": combined, "combineJellyfinNextUp": combined,
        ]
        defaults.set(try JSONSerialization.data(withJSONObject: layout), forKey: "layout")
        return HomeSectionPreferences(defaults: defaults, storageKey: { "layout" })
    }

    private func makeRig(_ provider: MediaServerProvider, choice: [String]?, combined: Bool = false) throws -> Rig {
        let defaults = try makeDefaults()
        let home = try makeHome(combined: combined)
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
