import XCTest
@testable import Vivid

final class HomeFeedBehaviourTests: XCTestCase {
    private static let progressStamp = "2026-07-10T12:00:00Z"

    // MARK: Fixtures

    private func makeItem(
        _ contentId: String,
        type: String = "movie",
        progressUpdatedAt: String? = "2026-07-10T12:00:00Z",
        seriesId: String? = nil,
        posterUrl: String? = nil,
        extra: [String: Any] = [:]
    ) throws -> SectionItem {
        var json: [String: Any] = ["contentId": contentId, "type": type, "title": "Test Item"]
        if let progressUpdatedAt { json["progressUpdatedAt"] = progressUpdatedAt }
        if let seriesId { json["seriesId"] = seriesId }
        if let posterUrl { json["posterUrl"] = posterUrl }
        json.merge(extra) { _, new in new }
        let data = try JSONSerialization.data(withJSONObject: json)
        return try JSONDecoder().decode(SectionItem.self, from: data)
    }

    private func makeRow(_ id: String, type: String, total: Int?, items: [SectionItem]) -> ResolvedSection {
        ResolvedSection(
            id: id,
            sectionType: type,
            title: id,
            featured: false,
            itemLimit: nil,
            totalCount: total,
            isCustom: false,
            customized: false,
            items: items
        )
    }

    private func oneItemRow(_ id: String) throws -> ResolvedSection {
        makeRow(id, type: "latest", total: 1, items: [try makeItem("\(id)-item")])
    }

    private func layoutKey() -> String {
        "test.home-\(UUID().uuidString)"
    }

    @MainActor
    private func makeLayoutStore(key: String) -> HomeSectionPreferences {
        HomeSectionPreferences(defaults: SharedDefaults.shared, storageKey: { key })
    }

    @MainActor
    private func storedJSON(_ key: String) throws -> [String: Any] {
        let data = try XCTUnwrap(SharedDefaults.shared.data(forKey: key))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @MainActor
    private func prime(_ rows: [ResolvedSection]) {
        ResponseCache.shared.set(SectionsResponse(sections: rows), for: CacheKey.homeSections)
    }

    @MainActor
    private func cachedItemIDs() -> [[String]]? {
        ResponseCache.shared.get(CacheKey.homeSections, as: SectionsResponse.self)?
            .sections.map { $0.items.map(\.contentId) }
    }

    private struct StubFailure: Error {}

    // MARK: Layout store

    @MainActor
    func testHiddenEmptyRowIsListedOnlyWhenIncludingHidden() throws {
        let key = layoutKey()
        defer { SharedDefaults.shared.removeObject(forKey: key) }
        let stored = #"{"orderedSectionIds":["hidden"],"hiddenSectionIds":["hidden"],"seenSectionIds":["hidden"]}"#
        SharedDefaults.shared.set(Data(stored.utf8), forKey: key)
        let store = makeLayoutStore(key: key)
        let row = makeRow("hidden", type: "latest", total: 0, items: [])

        XCTAssertFalse(store.arrangedSections([row]).contains { $0.id == "hidden" })
        XCTAssertTrue(store.arrangedSections([row], includingHidden: true).contains { $0.id == "hidden" })
    }

    @MainActor
    func testRowsBeyondTwelveStartHidden() throws {
        let key = layoutKey()
        let otherKey = layoutKey()
        defer {
            SharedDefaults.shared.removeObject(forKey: key)
            SharedDefaults.shared.removeObject(forKey: otherKey)
        }
        let store = makeLayoutStore(key: key)
        let twelve = try (1...12).map { try oneItemRow(String($0)) }
        store.enforceVisibleRowLimit(in: twelve)
        XCTAssertEqual(store.arrangedSections(twelve).map(\.id), twelve.map(\.id))

        let withNew = [try oneItemRow("new")] + twelve
        store.enforceVisibleRowLimit(in: withNew)
        XCTAssertFalse(store.isVisible("new"))
        XCTAssertEqual(store.arrangedSections(withNew).map(\.id), twelve.map(\.id))

        store.enforceVisibleRowLimit(in: Array(twelve[2...]))
        store.enforceVisibleRowLimit(in: withNew)
        XCTAssertEqual(store.arrangedSections(withNew).map(\.id), twelve.map(\.id))

        let fresh = makeLayoutStore(key: otherKey)
        let fourteen = try (1...14).map { try oneItemRow(String($0)) }
        fresh.enforceVisibleRowLimit(in: fourteen)
        XCTAssertEqual(fresh.arrangedSections(fourteen).map(\.id), (1...12).map(String.init))
        XCTAssertFalse(fresh.isVisible("13"))
    }

    @MainActor
    func testShowHomeSectionsTurnsOnHiddenRowsUpToTheLimit() throws {
        let key = layoutKey()
        defer { SharedDefaults.shared.removeObject(forKey: key) }
        let store = makeLayoutStore(key: key)
        let rows = try (1...14).map { try oneItemRow(String($0)) }
        store.enforceVisibleRowLimit(in: rows)
        for row in rows { store.setVisible(false, sectionId: row.id) }
        XCTAssertTrue(store.arrangedSections(rows).isEmpty)

        XCTAssertEqual(store.hiddenRowsToShow(in: rows), (1...12).map(String.init))
        store.showHiddenRows(in: rows)
        XCTAssertEqual(store.arrangedSections(rows).map(\.id), (1...12).map(String.init))
        XCTAssertEqual(store.hiddenSectionIds, ["13", "14"])
        // No room left under the limit, so there is nothing more to show.
        XCTAssertEqual(store.hiddenRowsToShow(in: rows), [])

        let reopened = makeLayoutStore(key: key)
        reopened.enforceVisibleRowLimit(in: rows)
        XCTAssertEqual(reopened.arrangedSections(rows).map(\.id), (1...12).map(String.init))
    }

    @MainActor
    func testShowHomeSectionsSkipsEmptyRowsAndCountsShownOnes() throws {
        let key = layoutKey()
        defer { SharedDefaults.shared.removeObject(forKey: key) }
        // Every row with titles is hidden; an empty row is still turned on
        // and counts towards the limit, and an empty hidden row has nothing
        // to show.
        let populated = try (1...12).map { try oneItemRow("p\($0)") }
        let hiddenIds = populated.map(\.id) + ["empty-hidden"]
        let stored = """
        {"orderedSectionIds":[],"hiddenSectionIds":\(hiddenIds),"seenSectionIds":\(hiddenIds + ["empty-shown"])}
        """
        SharedDefaults.shared.set(Data(stored.utf8), forKey: key)
        let store = makeLayoutStore(key: key)
        let rows = [
            makeRow("empty-shown", type: "latest", total: 0, items: []),
            makeRow("empty-hidden", type: "latest", total: 0, items: []),
        ] + populated
        XCTAssertTrue(store.arrangedSections(rows).isEmpty)

        XCTAssertEqual(store.hiddenRowsToShow(in: rows), populated.prefix(11).map(\.id))
        store.showHiddenRows(in: rows)
        XCTAssertEqual(store.arrangedSections(rows).map(\.id), populated.prefix(11).map(\.id))
        XCTAssertEqual(store.hiddenSectionIds, ["p12", "empty-hidden"])
    }

    @MainActor
    func testShowHomeSectionsCountsEmptyRowsHomeLeavesOut() throws {
        let key = layoutKey()
        defer { SharedDefaults.shared.removeObject(forKey: key) }
        let store = makeLayoutStore(key: key)
        // As Home does: the limit sees the server's whole list, and Home
        // keeps only the rows with titles.
        let empty = [
            makeRow("continue", type: "continue_watching", total: 0, items: []),
            makeRow("next", type: "next_up", total: 0, items: []),
        ]
        let populated = try (1...12).map { try oneItemRow("p\($0)") }
        store.enforceVisibleRowLimit(in: empty + populated)
        for row in populated { store.setVisible(false, sectionId: row.id) }

        XCTAssertEqual(store.hiddenRowsToShow(in: populated), populated.prefix(10).map(\.id))
        store.showHiddenRows(in: populated)
        XCTAssertEqual(store.visibleRowCount, HomeSectionPreferences.maximumVisibleRows)
        XCTAssertEqual(store.arrangedSections(populated).map(\.id), populated.prefix(10).map(\.id))
    }

    @MainActor
    func testShowHomeSectionsCountsSeenRowsBeforeTheServerListIsBack() throws {
        let key = layoutKey()
        defer { SharedDefaults.shared.removeObject(forKey: key) }
        // A reload (from iCloud, say) before the next fetch: the store knows
        // the saved layout but not the server's whole list, and Home still
        // shows only its rows with titles. The two empty rows still shown
        // must count.
        let populated = try (1...12).map { try oneItemRow("p\($0)") }
        let hidden = populated.map(\.id)
        let stored = """
        {"orderedSectionIds":[],"hiddenSectionIds":\(hidden),"seenSectionIds":\(hidden + ["continue", "next"])}
        """
        SharedDefaults.shared.set(Data(stored.utf8), forKey: key)
        let store = makeLayoutStore(key: key)

        XCTAssertEqual(store.hiddenRowsToShow(in: populated), populated.prefix(10).map(\.id))
        store.showHiddenRows(in: populated)
        XCTAssertEqual(store.hiddenSectionIds, ["p11", "p12"])
    }

    @MainActor
    func testShowHomeSectionsChangesNothingWithoutHiddenRows() throws {
        let key = layoutKey()
        defer { SharedDefaults.shared.removeObject(forKey: key) }
        let store = makeLayoutStore(key: key)
        let rows = [makeRow("empty", type: "latest", total: 0, items: [])]
        store.enforceVisibleRowLimit(in: rows)
        let revision = store.layoutRevision

        XCTAssertEqual(store.hiddenRowsToShow(in: rows), [])
        store.showHiddenRows(in: rows)
        XCTAssertEqual(store.layoutRevision, revision)
    }

    @MainActor
    func testOnlySiloKeepsTheFirstSeenOrder() throws {
        let siloKey = layoutKey()
        let embyKey = layoutKey()
        defer {
            SharedDefaults.shared.removeObject(forKey: siloKey)
            SharedDefaults.shared.removeObject(forKey: embyKey)
        }
        let a = try oneItemRow("a")
        let b = try oneItemRow("b")
        let c = try oneItemRow("c")

        let silo = makeLayoutStore(key: siloKey)
        silo.enforceVisibleRowLimit(in: [a, b, c], provider: .silo)
        let reordered = [try oneItemRow("new"), c, a, b]
        silo.enforceVisibleRowLimit(in: reordered, provider: .silo)
        XCTAssertEqual(silo.arrangedSections(reordered).map(\.id), ["a", "b", "c", "new"])

        let emby = makeLayoutStore(key: embyKey)
        emby.enforceVisibleRowLimit(in: [a, b, c], provider: .emby)
        XCTAssertEqual(emby.arrangedSections([c, a, b]).map(\.id), ["c", "a", "b"])
    }

    /// Silo leaves a row out while it's empty, so the editors arrange Home
    /// without it.
    @MainActor
    func testARowTheServerLeftOutKeepsItsPlaceWhileHomeIsArranged() throws {
        let key = layoutKey()
        defer { SharedDefaults.shared.removeObject(forKey: key) }
        let resume = makeRow("resume", type: "continue_watching", total: 1, items: [try makeItem("resume-item")])
        let others = try ["a", "b", "c"].map { try oneItemRow($0) }
        let store = makeLayoutStore(key: key)
        store.enforceVisibleRowLimit(in: [resume] + others, provider: .silo)
        store.enforceVisibleRowLimit(in: others, provider: .silo)

        let saved = SmartHomeRow(id: "smart:films", name: "Films", libraryId: 7,
                                 libraryName: "Films", filters: .none, mediaType: .movie)
        XCTAssertNil(store.saveSmartRow(saved, expectedKey: key))
        XCTAssertEqual(store.orderedSectionIds, ["resume", "a", "b", "c", saved.id])

        store.setOrder(["b", "a", "c", saved.id])
        XCTAssertEqual(store.orderedSectionIds, ["resume", "b", "a", "c", saved.id])

        let reopened = makeLayoutStore(key: key)
        reopened.enforceVisibleRowLimit(in: [resume] + others, provider: .silo)
        XCTAssertEqual(reopened.editorSections([resume] + others).map(\.id), ["resume", "b", "a", "c", saved.id])
    }

    @MainActor
    func testUnchangedLayoutWritesIdenticalBytesAndKeepsOutsideChanges() throws {
        let key = layoutKey()
        let sharedKey = layoutKey()
        defer {
            SharedDefaults.shared.removeObject(forKey: key)
            SharedDefaults.shared.removeObject(forKey: sharedKey)
        }
        let nine = try (1...9).map { try oneItemRow("row-\($0)") }

        makeLayoutStore(key: key).enforceVisibleRowLimit(in: nine)
        let firstBytes = try XCTUnwrap(SharedDefaults.shared.data(forKey: key))
        SharedDefaults.shared.removeObject(forKey: key)
        makeLayoutStore(key: key).enforceVisibleRowLimit(in: nine)
        XCTAssertEqual(SharedDefaults.shared.data(forKey: key), firstBytes)

        let store = makeLayoutStore(key: sharedKey)
        store.enforceVisibleRowLimit(in: nine)
        var edited = try storedJSON(sharedKey)
        edited["combineEmbyNextUp"] = true
        SharedDefaults.shared.set(try JSONSerialization.data(withJSONObject: edited), forKey: sharedKey)

        store.enforceVisibleRowLimit(in: nine + [try oneItemRow("new")])
        let saved = try storedJSON(sharedKey)
        XCTAssertEqual(saved["combineEmbyNextUp"] as? Bool, true)
        XCTAssertTrue(store.combineEmbyNextUp)
        XCTAssertTrue((saved["seenSectionIds"] as? [String])?.contains("new") == true)
    }

    @MainActor
    func testSixRowRefreshCannotHideSeventhRowAfterLayoutUpgrade() throws {
        let server = "test-server-\(UUID().uuidString)"
        let oldKey = "tvos.homeSections.v1.\(server).profile"
        let key = "tvos.homeSections.v2.\(server).profile"
        let defaults = SharedDefaults.shared
        defer {
            defaults.removeObject(forKey: oldKey)
            defaults.removeObject(forKey: key)
        }
        let legacy = #"{"orderedSectionIds":["b","a"],"hiddenSectionIds":["x"],"seenSectionIds":["a","b","c","d","e","f","x"]}"#
        defaults.set(Data(legacy.utf8), forKey: oldKey)
        let store = makeLayoutStore(key: key)
        let rows = try ["a", "b", "c", "d", "e", "f", "x"].map(oneItemRow)
        store.enforceVisibleRowLimit(in: rows)
        XCTAssertNotNil(defaults.data(forKey: key))
        XCTAssertEqual(defaults.data(forKey: oldKey), Data(legacy.utf8))
        let overflow = #"{"orderedSectionIds":["b","a"],"hiddenSectionIds":["x","g"],"seenSectionIds":["a","b","c","d","e","f","x","g"]}"#
        defaults.set(Data(overflow.utf8), forKey: oldKey)
        let reopened = makeLayoutStore(key: key)
        let updated = rows + [try oneItemRow("g")]
        reopened.enforceVisibleRowLimit(in: updated)
        XCTAssertEqual(reopened.arrangedSections(updated).map(\.id), ["b", "a", "c", "d", "e", "f", "g"])
        XCTAssertEqual(HomeSectionPreferences.hiddenSections(server: server, profile: "profile"), ["x"])
    }

    @MainActor
    func testLayoutSavedBeforeSeenRowsResetsItsHiddenRowsOnce() throws {
        let server = "test-server-\(UUID().uuidString)"
        let key = "tvos.homeSections.v1.\(server).profile"
        defer { SharedDefaults.shared.removeObject(forKey: key) }
        let stored = #"{"orderedSectionIds":["b","a"],"hiddenSectionIds":["a","c","d"],"combineEmbyNextUp":true}"#
        SharedDefaults.shared.set(Data(stored.utf8), forKey: key)

        XCTAssertEqual(HomeSectionPreferences.hiddenSections(server: server, profile: "profile"), [])
        let store = makeLayoutStore(key: key)
        XCTAssertEqual(store.hiddenSectionIds, [])
        XCTAssertEqual(store.orderedSectionIds, ["b", "a"])
        XCTAssertTrue(store.combineEmbyNextUp)

        let rows = try ["a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l", "m", "n"].map(oneItemRow)
        store.enforceVisibleRowLimit(in: rows)
        XCTAssertEqual(store.arrangedSections(rows).map(\.id), ["b", "a", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l"])
        XCTAssertFalse(store.isVisible("m"))
        XCTAssertFalse(store.isVisible("n"))

        store.setVisible(false, sectionId: "c")
        let reopened = makeLayoutStore(key: key)
        reopened.enforceVisibleRowLimit(in: rows)
        XCTAssertEqual(reopened.hiddenSectionIds, ["c", "m", "n"])
        XCTAssertEqual(reopened.arrangedSections(rows).map(\.id), ["b", "a", "d", "e", "f", "g", "h", "i", "j", "k", "l"])
        XCTAssertEqual(HomeSectionPreferences.hiddenSections(server: server, profile: "profile"), ["c", "m", "n"])
        XCTAssertTrue(reopened.combineEmbyNextUp)
    }

    // MARK: Combining Continue Watching and Next Up

    func testSpotlightInterleavesWhileHomeKeepsResumeItemsFirst() throws {
        let resume = try (0..<12).map { try makeItem("resume-\($0)") }
        let nextUp = try (0..<12).map { try makeItem("next-\($0)", progressUpdatedAt: nil) }
        let rows = [
            makeRow("resume", type: "continue_watching", total: 12, items: resume),
            makeRow("next", type: "next_up", total: 12, items: nextUp),
        ]

        for provider in [MediaServerProvider.jellyfin, .emby, .silo] {
            let spotlight = TVHomeSpotlightPreferences.projectedSources(rows, combined: true, provider: provider)
            XCTAssertEqual(spotlight.map(\.id), ["resume"])
            XCTAssertEqual(
                spotlight.first?.items.prefix(4).map(\.contentId),
                ["resume-0", "next-0", "resume-1", "next-1"]
            )
            let home = HomeSectionPreferences.combinedSections(rows, enabled: true, provider: provider)
            XCTAssertEqual(home.first?.items.dropFirst().first?.contentId, "resume-1")
            XCTAssertEqual(TVHomeSpotlightPreferences.projectedSources(rows, combined: false, provider: provider), rows)
        }
    }

    func testEmbyMergesNextUpIntoContinueWatching() throws {
        try assertMergesDuplicateEpisode(provider: .emby)
    }

    func testJellyfinMergesNextUpIntoContinueWatching() throws {
        try assertMergesDuplicateEpisode(provider: .jellyfin)
    }

    private func assertMergesDuplicateEpisode(provider: MediaServerProvider) throws {
        let rows = [
            makeRow("resume", type: "continue_watching", total: 1, items: [try makeItem("episode")]),
            makeRow("next-up", type: "next_up", total: 2, items: [
                try makeItem("episode", progressUpdatedAt: nil),
                try makeItem("next", progressUpdatedAt: nil),
            ]),
        ]
        let combined = HomeSectionPreferences.combinedSections(rows, enabled: true, provider: provider)
        XCTAssertEqual(combined.count, 1)
        let row = try XCTUnwrap(combined.first)
        XCTAssertEqual(row.id, "resume")
        XCTAssertEqual(row.title, "Continue Watching")
        XCTAssertEqual(row.items.map(\.contentId), ["episode", "next"])
        XCTAssertEqual(row.items.first?.progressUpdatedAt, Self.progressStamp)
    }

    func testSiloRowsCombineWhenTheServerKeepsThemSeparate() throws {
        let rows = [
            makeRow("silo-resume", type: "continue_watching", total: 1, items: [try makeItem("resume-episode")]),
            makeRow("silo-next", type: "next_up", total: 1, items: [try makeItem("next-episode", progressUpdatedAt: nil)]),
        ]
        let combined = HomeSectionPreferences.combinedSections(rows, enabled: true, provider: .silo)
        XCTAssertEqual(combined.map(\.id), ["silo-resume"])
        XCTAssertEqual(combined.first?.items.map(\.contentId), ["resume-episode", "next-episode"])
    }

    func testTheMergedRowKeepsTheServersResumeIDWhenItsRowWasDroppedEmpty() throws {
        // Home drops an empty Continue Watching row before merging; the editor
        // doesn't. Both must name the merged row the same.
        let nextUp = makeRow("silo-next", type: "next_up", total: 1, items: [try makeItem("next-episode", progressUpdatedAt: nil)])
        let feed = HomeSectionPreferences.combinedSections([nextUp], enabled: true, provider: .silo, resumeID: "silo-resume")
        let editor = HomeSectionPreferences.combinedSections(
            [makeRow("silo-resume", type: "continue_watching", total: 0, items: []), nextUp], enabled: true, provider: .silo
        )
        XCTAssertEqual(feed.map(\.id), ["silo-resume"])
        XCTAssertEqual(editor.map(\.id), ["silo-resume"])
        // Paging still only goes to the rows the feed actually has.
        XCTAssertNil(feed.first?.mergedFrom?.resume)
        XCTAssertEqual(feed.first?.mergedFrom?.nextUp, "silo-next")
    }

    func testSpotlightNamesTheMergedRowLikeHome() throws {
        // Continue Watching came back empty and Home dropped it: Spotlight's
        // merged row keeps the server's ID, so a saved source still matches.
        let nextUp = makeRow("silo-next", type: "next_up", total: 1, items: [try makeItem("next-episode", progressUpdatedAt: nil)])
        let spotlight = TVHomeSpotlightPreferences.projectedSources([nextUp], combined: true, provider: .silo,
                                                                    resumeID: "silo-resume")
        XCTAssertEqual(spotlight.map(\.id), ["silo-resume"])
    }

    func testCombinedRowTakesTheFirstResumeRowsPlace() throws {
        let rows = [
            makeRow("next", type: "next_up", total: 1, items: [try makeItem("next-episode", progressUpdatedAt: nil)]),
            makeRow("latest", type: "latest", total: 1, items: [try makeItem("movie")]),
            makeRow("resume", type: "continue_watching", total: 1, items: [try makeItem("resume-episode")]),
        ]
        let combined = HomeSectionPreferences.combinedSections(rows, enabled: true, provider: .emby)
        XCTAssertEqual(combined.map(\.id), ["latest", "resume"])
        XCTAssertEqual(combined.last?.items.map(\.contentId), ["resume-episode", "next-episode"])
    }

    func testCombiningIsOffWhenDisabled() throws {
        let rows = [makeRow("next", type: "next_up", total: 1, items: [try makeItem("next-episode", progressUpdatedAt: nil)])]
        XCTAssertEqual(HomeSectionPreferences.combinedSections(rows, enabled: false, provider: .silo), rows)
        XCTAssertEqual(HomeSectionPreferences.combinedSections(rows, enabled: false, provider: .emby), rows)
        XCTAssertEqual(HomeSectionPreferences.combinedSections(rows, enabled: false, provider: .jellyfin), rows)
    }

    func testNextUpAloneBecomesContinueWatching() throws {
        let rows = [makeRow("next", type: "next_up", total: 1, items: [try makeItem("next-episode", progressUpdatedAt: nil)])]
        let combined = HomeSectionPreferences.combinedSections(rows, enabled: true, provider: .emby)
        let row = try XCTUnwrap(combined.first)
        XCTAssertEqual(combined.count, 1)
        XCTAssertEqual(row.id, "continue_watching")
        XCTAssertEqual(row.sectionType, "continue_watching")
        XCTAssertEqual(row.title, "Continue Watching")
        XCTAssertEqual(row.items.count, 1)
    }

    // MARK: Model refresh

    @MainActor
    func testCachedRowsShowAtOnceAndReturnsWaitAMinute() async throws {
        let row = makeRow("latest", type: "latest", total: 1, items: [try makeItem("movie")])
        prime([row])
        defer { ResponseCache.shared.remove(CacheKey.homeSections) }
        var requests = 0
        let model = HomeViewModel(
            fetchHomeSections: {
                requests += 1
                return SectionsResponse(sections: [row])
            },
            recentHomeSections: { nil }
        )
        XCTAssertEqual(model.sections.map(\.id), ["latest"])
        XCTAssertFalse(model.isLoading)

        let entry = Date()
        await model.refreshForHomeEntry(sinceLastHidden: nil, now: entry)
        XCTAssertEqual(requests, 1)
        // Past the fresh window, Apple TV's return still waits a minute away.
        let now = entry.addingTimeInterval(120)
        await model.refreshForHomeEntry(sinceLastHidden: now.addingTimeInterval(-59), now: now)
        XCTAssertEqual(requests, 1)
        await model.refreshForHomeEntry(sinceLastHidden: now.addingTimeInterval(-60), now: now)
        XCTAssertEqual(requests, 2)
    }

    @MainActor
    func testFetchedRowsReplaceCachedArtworkLinks() async throws {
        let oldPoster = "https://server.example/api/v2/artwork/poster?exp=100&sig=old"
        let newPoster = "https://server.example/api/v2/artwork/poster?exp=200&sig=new"
        prime([makeRow("latest", type: "latest", total: 1, items: [try makeItem("movie", posterUrl: oldPoster)])])
        defer { ResponseCache.shared.remove(CacheKey.homeSections) }
        let fresh = makeRow("latest", type: "latest", total: 1, items: [try makeItem("movie", posterUrl: newPoster)])
        let model = HomeViewModel(fetchHomeSections: { SectionsResponse(sections: [fresh]) })

        XCTAssertEqual(model.sections.first?.items.first?.posterUrl, oldPoster)
        await model.loadSections()
        XCTAssertEqual(model.sections.first?.items.first?.posterUrl, newPoster)

        let size = CGSize(width: 180, height: 270)
        XCTAssertNotEqual(
            PosterImageCache.displayRequest(url: try XCTUnwrap(URL(string: oldPoster)), pixelSize: size),
            PosterImageCache.displayRequest(url: try XCTUnwrap(URL(string: newPoster)), pixelSize: size)
        )
    }

    @MainActor
    func testPlaybackRefreshesWhileHiddenWaitForTheNextEntry() async throws {
        ResponseCache.shared.remove(CacheKey.homeSections)
        let original = makeRow("latest", type: "latest", total: 1, items: [try makeItem("original")])
        let updated = makeRow("latest", type: "latest", total: 1, items: [try makeItem("updated")])
        var requests = 0
        let model = HomeViewModel(
            fetchHomeSections: {
                requests += 1
                return SectionsResponse(sections: [requests == 1 ? original : updated])
            },
            recentHomeSections: { nil }
        )

        await model.refreshForHomeEntry(sinceLastHidden: nil)
        XCTAssertEqual(requests, 1)
        await model.refreshPlaybackSections(refreshImmediately: false)
        await model.refreshPlaybackSections(refreshImmediately: false)
        XCTAssertEqual(requests, 1)

        await model.refreshForHomeEntry(sinceLastHidden: Date())
        XCTAssertEqual(requests, 2)
        XCTAssertEqual(model.sections.first?.items.map(\.contentId), ["updated"])

        await model.refreshForHomeEntry(sinceLastHidden: Date())
        XCTAssertEqual(requests, 2)
    }

    // MARK: Row edits

    func testContinueWatchingRemovalLeavesOtherRowsAlone() throws {
        let target = try makeItem("target")
        let rows = [
            makeRow("continue", type: "continue_watching", total: 2, items: [target, try makeItem("other")]),
            makeRow("watchlist", type: "watchlist", total: 1, items: [target]),
        ]
        let edited = HomeSectionsMutation.removingContinueWatchingItem(contentId: "target", from: rows)
        XCTAssertEqual(edited[0].items.map(\.contentId), ["other"])
        XCTAssertEqual(edited[0].totalCount, 1)
        XCTAssertEqual(edited[1].items.map(\.contentId), ["target"])
        XCTAssertEqual(edited[1].totalCount, 1)
    }

    func testInProgressRowLosesTheItem() throws {
        let rows = [makeRow("progress", type: "in_progress", total: 1, items: [try makeItem("target")])]
        let edited = HomeSectionsMutation.removingContinueWatchingItem(contentId: "target", from: rows)
        XCTAssertEqual(edited[0].items, [])
        XCTAssertEqual(edited[0].totalCount, 0)
    }

    func testTotalCountNeverGoesBelowZero() throws {
        let rows = [makeRow("continue", type: "continue_watching", total: 0, items: [try makeItem("target")])]
        let edited = HomeSectionsMutation.removingContinueWatchingItem(contentId: "target", from: rows)
        XCTAssertEqual(edited[0].totalCount, 0)
    }

    func testUnknownItemChangesNothing() throws {
        let rows = [makeRow("continue", type: "continue_watching", total: 2, items: [try makeItem("a"), try makeItem("b")])]
        let edited = HomeSectionsMutation.removingContinueWatchingItem(contentId: "missing", from: rows)
        XCTAssertEqual(edited[0].items.map(\.contentId), ["a", "b"])
        XCTAssertEqual(edited[0].totalCount, 2)
    }

    func testCompletedItemLeavesResumeAndNextUpRowsOnly() throws {
        let target = try makeItem("target")
        let rows = [
            makeRow("continue", type: "continue_watching", total: 2, items: [target, try makeItem("other")]),
            makeRow("next", type: "next_up", total: 1, items: [target]),
            makeRow("trending", type: "trending", total: 1, items: [target]),
        ]
        let edited = HomeSectionsMutation.removingCompletedItem(contentId: "target", from: rows)
        XCTAssertEqual(edited.map { $0.items.map(\.contentId) }, [["other"], [], ["target"]])
        XCTAssertEqual(edited.map(\.totalCount), [1, 0, 1])
    }

    // MARK: Card actions

    @MainActor
    func testDismissingAStartedItemUpdatesRowsAndCache() async throws {
        let target = try makeItem("target")
        prime([makeRow("continue", type: "continue_watching", total: 2, items: [target, try makeItem("other")])])
        defer { ResponseCache.shared.remove(CacheKey.homeSections) }
        var received: (contentId: String, stamp: String)?
        let model = HomeViewModel(
            dismissContinueWatching: { id, stamp, _ in received = (id, stamp) },
            dismissNextUp: { _, _, _ in XCTFail("Next Up dismissal should not be sent") },
            fetchHomeSections: { throw StubFailure() }
        )

        await model.dismissContinueWatchingItem(target)
        XCTAssertEqual(received?.contentId, "target")
        XCTAssertEqual(received?.stamp, Self.progressStamp)
        XCTAssertEqual(model.sections.map { $0.items.map(\.contentId) }, [["other"]])
        XCTAssertEqual(cachedItemIDs(), [["other"]])
        XCTAssertNil(model.actionError)
    }

    @MainActor
    func testDismissingANextUpCardUsesItsSeries() async throws {
        let target = try makeItem("target", progressUpdatedAt: nil, seriesId: "series-1")
        prime([
            makeRow("continue", type: "continue_watching", total: 2, items: [target, try makeItem("other")]),
            makeRow("next", type: "next_up", total: 1, items: [target]),
            makeRow("trending", type: "trending", total: 1, items: [target]),
        ])
        defer { ResponseCache.shared.remove(CacheKey.homeSections) }
        var received: (contentId: String, seriesId: String)?
        let model = HomeViewModel(
            dismissContinueWatching: { _, _, _ in XCTFail("Continue Watching dismissal should not be sent") },
            dismissNextUp: { id, series, _ in received = (id, series) },
            fetchHomeSections: { throw StubFailure() }
        )

        await model.dismissContinueWatchingItem(target)
        XCTAssertEqual(received?.contentId, "target")
        XCTAssertEqual(received?.seriesId, "series-1")
        XCTAssertEqual(model.sections.map { $0.items.map(\.contentId) }, [["other"], [], ["target"]])
        XCTAssertEqual(cachedItemIDs(), [["other"], [], ["target"]])
        XCTAssertNil(model.actionError)
    }

    @MainActor
    func testSiloDismissalRemovesSiblingEpisodesAndSeriesOnlyFromPlaybackRows() async throws {
        let target = try makeItem("one", type: "episode", seriesId: "show")
        let sibling = try makeItem("two", type: "episode", progressUpdatedAt: nil, seriesId: "show")
        prime([
            makeRow("resume", type: "continue_watching", total: 2, items: [target, try makeItem("other")]),
            makeRow("next", type: "next_up", total: 2, items: [sibling, try makeItem("show", type: "series")]),
            makeRow("latest", type: "latest", total: 1, items: [sibling])
        ])
        defer { ResponseCache.shared.remove(CacheKey.homeSections) }
        let model = HomeViewModel(dismissContinueWatching: { _, _, _ in }, fetchHomeSections: { throw StubFailure() })
        await model.dismissContinueWatchingItem(target)
        // Which servers hide the whole show is the app's rule for its active
        // server, and this simulator may be signed in to any of them.
        if MediaServerProvider.active == .silo { XCTAssertTrue(target.dismissesShow) }
        let nextUp = target.dismissesShow ? [] : ["two", "show"]
        XCTAssertEqual(model.sections.map { $0.items.map(\.contentId) }, [["other"], nextUp, ["two"]])
        XCTAssertEqual(model.sections.map(\.totalCount), [1, nextUp.count, 1])
        XCTAssertEqual(cachedItemIDs(), [["other"], nextUp, ["two"]])
    }

    @MainActor
    func testItemWithoutStampOrSeriesIsNotDismissed() async throws {
        let target = try makeItem("target", progressUpdatedAt: nil)
        prime([makeRow("continue", type: "continue_watching", total: 2, items: [target, try makeItem("other")])])
        defer { ResponseCache.shared.remove(CacheKey.homeSections) }
        let model = HomeViewModel(
            dismissContinueWatching: { _, _, _ in XCTFail("Continue Watching dismissal should not be sent") },
            dismissNextUp: { _, _, _ in XCTFail("Next Up dismissal should not be sent") },
            fetchHomeSections: { throw StubFailure() }
        )

        await model.dismissContinueWatchingItem(target)
        XCTAssertEqual(model.sections.map { $0.items.map(\.contentId) }, [["target", "other"]])
        XCTAssertEqual(cachedItemIDs(), [["target", "other"]])
        XCTAssertNil(model.actionError)
    }

    @MainActor
    func testFailedDismissalKeepsRowsAndShowsAnError() async throws {
        let target = try makeItem("target")
        prime([makeRow("continue", type: "continue_watching", total: 2, items: [target, try makeItem("other")])])
        defer { ResponseCache.shared.remove(CacheKey.homeSections) }
        let model = HomeViewModel(
            dismissContinueWatching: { _, _, _ in throw StubFailure() },
            fetchHomeSections: { throw StubFailure() }
        )

        await model.dismissContinueWatchingItem(target)
        XCTAssertEqual(model.sections.map { $0.items.map(\.contentId) }, [["target", "other"]])
        XCTAssertEqual(cachedItemIDs(), [["target", "other"]])
        XCTAssertNotNil(model.actionError)
        XCTAssertTrue(model.isShowingActionError)
    }

    @MainActor
    func testWatchedItemLeavesNextUpEvenWhenTheRefreshFails() async throws {
        let target = try makeItem("target")
        prime([
            makeRow("next", type: "next_up", total: 2, items: [target, try makeItem("other")]),
            makeRow("trending", type: "trending", total: 1, items: [target]),
        ])
        defer { ResponseCache.shared.remove(CacheKey.homeSections) }
        var received: (contentId: String, played: Bool)?
        let model = HomeViewModel(
            setWatched: { id, played, _ in received = (id, played) },
            fetchHomeSections: { throw StubFailure() }
        )

        let saved = await model.setWatched(target, played: true)
        XCTAssertTrue(saved)
        XCTAssertEqual(received?.contentId, "target")
        XCTAssertEqual(received?.played, true)
        XCTAssertEqual(model.sections.map { $0.items.map(\.contentId) }, [["other"], ["target"]])
        XCTAssertEqual(model.sections.first?.totalCount, 1)
        XCTAssertEqual(cachedItemIDs(), [["other"], ["target"]])
        XCTAssertEqual(
            ResponseCache.shared.get(CacheKey.homeSections, as: SectionsResponse.self)?.sections.first?.totalCount, 1
        )
        XCTAssertNil(model.actionError)
    }

    @MainActor
    func testFailedWatchedChangeKeepsRowsAndShowsAnError() async throws {
        let target = try makeItem("target")
        prime([makeRow("next", type: "next_up", total: 2, items: [target, try makeItem("other")])])
        defer { ResponseCache.shared.remove(CacheKey.homeSections) }
        let model = HomeViewModel(
            setWatched: { _, _, _ in throw StubFailure() },
            fetchHomeSections: { throw StubFailure() }
        )

        let saved = await model.setWatched(target, played: true)
        XCTAssertFalse(saved)
        XCTAssertEqual(model.sections.map { $0.items.map(\.contentId) }, [["target", "other"]])
        XCTAssertEqual(cachedItemIDs(), [["target", "other"]])
        XCTAssertNotNil(model.actionError)
        XCTAssertTrue(model.isShowingActionError)
    }

    @MainActor
    func testPlaybackWriteRefreshShowsTheNewPosition() async throws {
        for (contentId, position) in [("episode-one", 450.0), ("episode-two", 30.0)] {
            try await assertPlaybackWriteRefresh(contentId: contentId, position: position)
        }
    }

    @MainActor
    private func assertPlaybackWriteRefresh(contentId: String, position: Double) async throws {
        prime([makeRow("continue", type: "continue_watching", total: 1, items: [try makeItem("episode-one", type: "episode")])])
        defer { ResponseCache.shared.remove(CacheKey.homeSections) }
        let fresh = makeRow("continue", type: "continue_watching", total: 1, items: [
            try makeItem(contentId, type: "episode", extra: [
                "title": "Synthetic episode",
                "positionSeconds": position,
                "durationSeconds": 1200,
            ]),
        ])
        let model = HomeViewModel(fetchHomeSections: { SectionsResponse(sections: [fresh]) })
        let refreshAfterWrite = StartupContentPrefetcher.homeRefreshAfterPlaybackWrite()
        XCTAssertEqual(model.sections.first?.items.first?.contentId, "episode-one")
        XCTAssertNotNil(cachedItemIDs())

        let refreshed = expectation(description: "Home refreshed")
        refreshed.assertForOverFulfill = false
        let observer = NotificationCenter.default.addObserver(
            forName: .homeSectionsShouldRefresh, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                XCTAssertNil(ResponseCache.shared.get(CacheKey.homeSections, as: SectionsResponse.self))
                Task { @MainActor in
                    await model.refreshPlaybackSections()
                    refreshed.fulfill()
                }
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        refreshAfterWrite()
        await fulfillment(of: [refreshed], timeout: 2)
        let first = model.sections.first?.items.first
        XCTAssertEqual(first?.contentId, contentId)
        XCTAssertEqual(first?.positionSeconds, position)
    }

    @MainActor
    func testPlaybackWriteFromAnotherProfileChangesNothing() async throws {
        let refreshAfterWrite = StartupContentPrefetcher.homeRefreshAfterPlaybackWrite()
        StartupContentPrefetcher.resetProfileScopedPrefetches()
        prime([makeRow("continue", type: "continue_watching", total: 1, items: [try makeItem("episode-one", type: "episode")])])
        defer { ResponseCache.shared.remove(CacheKey.homeSections) }
        let posted = expectation(forNotification: .homeSectionsShouldRefresh, object: nil)
        posted.isInverted = true

        refreshAfterWrite()
        // The callback invalidates synchronously. Check it before yielding
        // to the host app, which can hydrate its own profile's disk snapshot.
        XCTAssertEqual(cachedItemIDs(), [["episode-one"]])
        await fulfillment(of: [posted], timeout: 0.2)
    }

    @MainActor
    func testWatchRefreshDuringAnOlderFetchKeepsTheNewState() async throws {
        for played in [true, false] {
            try await assertRefreshDuringOlderFetch(played: played)
        }
    }

    @MainActor
    private func assertRefreshDuringOlderFetch(played: Bool) async throws {
        let stale = makeRow("movies", type: "recently_added", total: 1, items: [try watchedMovie(played: !played)])
        let fresh = makeRow("movies", type: "recently_added", total: 1, items: [try watchedMovie(played: played)])
        prime([stale])
        defer { ResponseCache.shared.remove(CacheKey.homeSections) }

        var requests = 0
        var heldFetch: CheckedContinuation<SectionsResponse, Never>?
        let started = expectation(description: "first fetch started")
        let model = HomeViewModel(fetchHomeSections: {
            requests += 1
            guard requests == 1 else { return SectionsResponse(sections: [fresh]) }
            return await withCheckedContinuation { continuation in
                heldFetch = continuation
                started.fulfill()
            }
        })

        let load = Task { await model.loadSections() }
        await fulfillment(of: [started], timeout: 2)
        await model.refreshPlaybackSections()
        await model.refreshPlaybackSections()
        heldFetch?.resume(returning: SectionsResponse(sections: [stale]))
        await load.value

        XCTAssertEqual(requests, 2)
        XCTAssertEqual(model.sections.first?.items.first?.userState?.played, played)
        XCTAssertFalse(model.isLoading)
        XCTAssertFalse(model.isRefreshing)
    }

    private func watchedMovie(played: Bool) throws -> SectionItem {
        let state = MediaItemUserState(played: played, isFavorite: false, inWatchlist: false)
        let stateJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(state))
        return try makeItem("target", extra: ["title": "Test", "userState": stateJSON])
    }
}

extension HomeFeedBehaviourTests {
    @MainActor
    func testSmartRowsCountEmptyResultsAndKeepServerRowsAcrossProfiles() throws {
        let key = layoutKey()
        let other = layoutKey()
        defer {
            SharedDefaults.shared.removeObject(forKey: key)
            SharedDefaults.shared.removeObject(forKey: other)
        }
        let store = makeLayoutStore(key: key)
        let limit = HomeSectionPreferences.maximumVisibleRows
        let serverRows = try (1..<limit).map { try oneItemRow("server-\($0)") }
        store.enforceVisibleRowLimit(in: serverRows)
        var filters = CatalogFilterState()
        filters.sort = .addedAt
        filters.watchStatus = .unwatched
        filters.genres = ["Horror", "Action"]
        var row = SmartHomeRow(id: "smart:first", name: "Latest", libraryId: 7,
                               libraryName: "Films", filters: filters, mediaType: .movie)
        XCTAssertNil(store.saveSmartRow(row, expectedKey: key))
        XCTAssertEqual(store.visibleRowCount, limit)
        XCTAssertEqual(store.feedSections(serverRows), serverRows)
        XCTAssertEqual(store.editorSections(serverRows).last?.id, row.id)
        let extra = SmartHomeRow(id: "smart:second", name: "Other", libraryId: 8,
                                 libraryName: "Films", filters: filters, mediaType: .movie)
        XCTAssertNotNil(store.saveSmartRow(extra, expectedKey: key))
        XCTAssertTrue(store.hiddenSectionIds.isEmpty)
        let reopened = makeLayoutStore(key: key)
        XCTAssertEqual(reopened.smartRows, [row])
        XCTAssertTrue(makeLayoutStore(key: other).smartRows.isEmpty)
        XCTAssertFalse(reopened.removeSmartRow(row, expectedKey: other, revision: reopened.smartRevision(row.id)))
        XCTAssertEqual(reopened.smartRows, [row])
        reopened.enforceVisibleRowLimit(in: serverRows)
        reopened.setVisible(false, sectionId: row.id)
        XCTAssertEqual(reopened.visibleRowCount, limit - 1)
        let duplicate = SmartHomeRow(id: "smart:duplicate", name: "Copy", libraryId: 7,
                                     libraryName: "Films", filters: filters, mediaType: .movie)
        XCTAssertNotNil(reopened.saveSmartRow(duplicate, expectedKey: key))
        let original = row
        row.name = "New name"
        XCTAssertNil(reopened.saveSmartRow(row, expectedKey: key, original: original, revision: reopened.smartRevision(row.id)))
        XCTAssertFalse(reopened.isVisible(row.id))
        XCTAssertFalse(store.removeSmartRow(original, expectedKey: key, revision: store.smartRevision(original.id)))
        XCTAssertEqual(makeLayoutStore(key: key).smartRows, [row])
        XCTAssertTrue(reopened.removeSmartRow(row, expectedKey: key, revision: reopened.smartRevision(row.id)))
        XCTAssertNotNil(store.saveSmartRow(original, expectedKey: key, original: original))
        XCTAssertEqual(reopened.editorSections(serverRows), serverRows)
        XCTAssertFalse(reopened.orderedSectionIds.contains(row.id))
        XCTAssertFalse(reopened.hiddenSectionIds.contains(row.id))
        XCTAssertTrue(makeLayoutStore(key: key).smartRows.isEmpty)
    }

    @MainActor
    func testRestoredValuesDoNotAuthoriseAStaleRowEditor() throws {
        let key = layoutKey()
        defer { SharedDefaults.shared.removeObject(forKey: key) }
        let store = makeLayoutStore(key: key)
        store.enforceVisibleRowLimit(in: [try oneItemRow("a")])
        let row = SmartHomeRow(id: "smart:test", name: "Films", libraryId: 7,
                               libraryName: "Films", filters: .none, mediaType: .movie)
        XCTAssertNil(store.saveSmartRow(row, expectedKey: key))
        let opened = try XCTUnwrap(store.smartRevision(row.id))
        let other = makeLayoutStore(key: key)
        var edited = row
        edited.name = "Changed"
        XCTAssertNil(other.saveSmartRow(edited, expectedKey: key, original: row, revision: opened))
        XCTAssertNil(other.saveSmartRow(row, expectedKey: key, original: edited, revision: other.smartRevision(row.id)))
        XCTAssertFalse(store.removeSmartRow(row, expectedKey: key, revision: opened))
        XCTAssertNotNil(store.saveSmartRow(edited, expectedKey: key, original: row, revision: opened))
        XCTAssertEqual(makeLayoutStore(key: key).smartRows, [row])
    }

    @MainActor
    func testReturningServerRowDoesNotDisplaceSavedRowAfterRelaunch() throws {
        let key = layoutKey()
        defer { SharedDefaults.shared.removeObject(forKey: key) }
        let store = makeLayoutStore(key: key)
        let limit = HomeSectionPreferences.maximumVisibleRows
        let full = try (0..<limit).map { try oneItemRow("server-\($0)") }
        store.enforceVisibleRowLimit(in: full)
        store.enforceVisibleRowLimit(in: Array(full.dropFirst()))
        let row = SmartHomeRow(id: "smart:saved", name: "Films", libraryId: 7,
                               libraryName: "Films", filters: .none, mediaType: .movie)
        XCTAssertNil(store.saveSmartRow(row, expectedKey: key))
        let reopened = makeLayoutStore(key: key)
        reopened.enforceVisibleRowLimit(in: full)
        XCTAssertEqual(reopened.visibleRowCount, limit)
        XCTAssertFalse(reopened.isVisible(full[0].id))
        XCTAssertTrue(reopened.isVisible(row.id))
    }

    @MainActor
    func testThreeDeviceAdditionsConvergeAndRespectExplicitOrder() throws {
        let keys = [layoutKey(), layoutKey(), layoutKey(), layoutKey()]
        let defaults = SharedDefaults.shared
        defer { for key in keys { defaults.removeObject(forKey: key) } }
        func snapshot(_ index: Int, rowID: String) throws -> VividCloudPreference {
            let key = keys[index]
            let store = makeLayoutStore(key: key)
            store.enforceVisibleRowLimit(in: [])
            let row = SmartHomeRow(id: rowID, name: rowID, libraryId: 7,
                                   libraryName: "Films", filters: .none, mediaType: .movie)
            XCTAssertNil(store.saveSmartRow(row, expectedKey: key))
            // Give each fixture its own device's creation counter.
            let bytes = try XCTUnwrap(defaults.data(forKey: key))
            let json = String(decoding: bytes, as: UTF8.self)
                .replacingOccurrences(of: VividCloudPreferences.shared.writer, with: key)
            let value = try PropertyListSerialization.data(
                fromPropertyList: ["value": Data(json.utf8)], format: .binary, options: 0)
            return VividCloudPreference(value: value, modifiedAt: Date(timeIntervalSince1970: Double(3 - index)), writer: key)
        }
        let a = try snapshot(0, rowID: "smart:a")
        let b = try snapshot(1, rowID: "smart:b")
        let c = try snapshot(2, rowID: "smart:c")
        let abc = HomeLayoutSync.merge(HomeLayoutSync.merge(a, b), c)
        XCTAssertEqual(abc, HomeLayoutSync.merge(HomeLayoutSync.merge(a, c), b))
        XCTAssertEqual(abc, HomeLayoutSync.merge(a, HomeLayoutSync.merge(b, c)))
        let data = try XCTUnwrap(abc.value)
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        let key = keys[3]
        defaults.set(try XCTUnwrap((plist as? [String: Data])?["value"]), forKey: key)
        let combined = makeLayoutStore(key: key)
        XCTAssertEqual(combined.orderedSectionIds, ["smart:a", "smart:b", "smart:c"])
        combined.setOrder(["smart:c", "smart:b", "smart:a"])
        let ordered = try PropertyListSerialization.data(
            fromPropertyList: ["value": try XCTUnwrap(defaults.data(forKey: key))], format: .binary, options: 0)
        let explicit = VividCloudPreference(value: ordered, modifiedAt: Date(), writer: key)
        XCTAssertEqual(HomeLayoutSync.merge(explicit, abc), explicit)
    }

    @MainActor
    func testImportedAndHiddenRowsRespectCapacityBeforeServerReload() throws {
        let key = layoutKey()
        defer { SharedDefaults.shared.removeObject(forKey: key) }
        let store = makeLayoutStore(key: key)
        let limit = HomeSectionPreferences.maximumVisibleRows
        let sections = try (1..<limit).map { try oneItemRow("s-\($0)") }
        store.enforceVisibleRowLimit(in: sections)
        let row = SmartHomeRow(id: "smart:first", name: "Films", libraryId: 7,
                               libraryName: "Films", filters: .none, mediaType: .movie)
        XCTAssertNil(store.saveSmartRow(row, expectedKey: key))
        var imported = try storedJSON(key)
        imported["seenSectionIds"] = sections.map(\.id)
        SharedDefaults.shared.set(try JSONSerialization.data(withJSONObject: imported), forKey: key)
        store.refresh(force: true)
        XCTAssertEqual(store.visibleRowCount, limit)
        let extra = SmartHomeRow(id: "smart:extra", name: "TV", libraryId: 8,
                                 libraryName: "TV", filters: .none, mediaType: .movie)
        XCTAssertNotNil(store.saveSmartRow(extra, expectedKey: key))
        store.enforceVisibleRowLimit(in: sections)
        XCTAssertTrue(store.isVisible(row.id))
        store.setVisible(false, sectionId: row.id)
        store.enforceVisibleRowLimit(in: sections + [try oneItemRow("last")])
        store.refresh(force: true)
        store.setVisible(true, sectionId: row.id)
        XCTAssertFalse(store.isVisible(row.id))
        XCTAssertEqual(store.visibleRowCount, limit)
        store.enforceVisibleRowLimit(in: sections)
        store.setVisible(true, sectionId: row.id)
        XCTAssertTrue(store.isVisible(row.id))
    }

    func testDeletedProfileRetryDoesNotRecaptureLateHomeWrites() {
        let key = "tvos.homeSections.v2.server.deleted"
        let other = "tvos.homeSections.v2.server.active"
        let name = "defaults|" + key
        let deletion = VividCloudPreference(value: nil, modifiedAt: .distantPast, writer: "phone")
        let late = VividCloudPreference(value: Data([1]), modifiedAt: Date(), writer: "phone")
        let result = VividCloudPreferencePolicy.refreshingHomeLayouts(
            [name: late], keys: [key, other], writer: "phone", deletedLayouts: [name: deletion]
        ) { requested in
            XCTAssertEqual(requested, other)
            return Data([2])
        }
        XCTAssertEqual(result[name], deletion)
        XCTAssertEqual(result["defaults|" + other]?.value, Data([2]))
    }

    func testRemovalHistoryTracksWritersInsteadOfDeletedRows() throws {
        var history = HomeLayoutSync()
        history.recordEdit("smart:first", creating: true, writer: "phone")
        var stale = history
        history.recordRemoval("smart:first")
        for index in 1...10000 {
            let id = "smart:\(index)"
            history.recordEdit(id, creating: true, writer: "phone")
            history.recordRemoval(id)
        }
        stale.recordEdit("smart:first", creating: false, writer: "tv")
        stale.recordEdit("smart:other", creating: true, writer: "tv")
        let stored = try JSONEncoder().encode(history)
        XCTAssertLessThan(stored.count, 256)
        let reopened = try JSONDecoder().decode(HomeLayoutSync.self, from: stored)
        XCTAssertTrue(reopened.hasRemoved("smart:first", createdBy: stale))
        XCTAssertFalse(reopened.hasRemoved("smart:other", createdBy: stale))
        XCTAssertEqual(reopened.observed, ["phone": 10001])
        XCTAssertTrue(reopened.removed.isEmpty)
        XCTAssertTrue(reopened.edits.isEmpty)
    }

    @MainActor
    func testProfileResetSeparatesReusedCreationSequencesFromOfflineRows() throws {
        let key = layoutKey()
        defer { SharedDefaults.shared.removeObject(forKey: key) }
        let name = "defaults|tvos.homeSections.v2.server.profile"
        func snapshot(_ ids: [Int]) throws -> Data {
            SharedDefaults.shared.removeObject(forKey: key)
            let store = makeLayoutStore(key: key)
            store.enforceVisibleRowLimit(in: [])
            for id in ids {
                let row = SmartHomeRow(id: "smart:\(id)", name: "Row \(id)", libraryId: id,
                                       libraryName: "Films", filters: .none, mediaType: .movie)
                XCTAssertNil(store.saveSmartRow(row, expectedKey: key))
            }
            let raw = try XCTUnwrap(SharedDefaults.shared.data(forKey: key))
            return try PropertyListSerialization.data(fromPropertyList: ["value": raw], format: .binary, options: 0)
        }
        let stale = VividCloudPreference(value: try snapshot([1, 2]), modifiedAt: .distantFuture, writer: "tv")
        let deletion = VividCloudPreference.homeDeletion(at: Date(), writer: "phone")
        let fresh = deletion.replacingHomeValue(try snapshot([3]), writer: "phone")
        let restored = try JSONDecoder().decode(VividCloudPreference.self, from: JSONEncoder().encode(fresh))
        XCTAssertEqual(restored.homeLifetime, deletion.homeLifetime)
        XCTAssertGreaterThan(restored.homeLifetime, stale.homeLifetime)
        for current in [deletion, restored] {
            XCTAssertEqual(VividCloudPreferencePolicy.merge([name: stale], [name: current])[name], current)
            XCTAssertEqual(VividCloudPreferencePolicy.merge([name: current], [name: stale])[name], current)
        }
        let late = VividCloudPreferencePolicy.refreshingHomeLayouts(
            [name: deletion], keys: [String(name.dropFirst(9))], writer: "other"
        ) { _ in fresh.value }
        XCTAssertEqual(late[name]?.homeLifetime, deletion.homeLifetime)
        XCTAssertEqual(VividCloudPreferencePolicy.merge([name: stale], late), late)
    }

    func testHomeBudgetDefersGrowthWithoutBlockingDeletionsOrRevivingOldRows() throws {
        let name = "defaults|tvos.homeSections.v2.server.profile"
        let old = VividCloudPreference(value: Data([1]), modifiedAt: Date(), writer: "tv")
        let large = old.replacingHomeValue(Data(repeating: 1, count: 4096), writer: "phone")
        let deletion = VividCloudPreference.homeDeletion(at: Date(), writer: "phone")
        let proposed = [name: large, name + "2": deletion, "setting|other": large]
        let previous = [name: old, name + "2": old]
        let upload = try VividCloudPreferencePolicy.homeUpload(proposed, previous: previous, budget: 512)
        XCTAssertEqual(upload[name], old)
        XCTAssertEqual(upload[name + "2"], deletion)
        XCTAssertEqual(upload["setting|other"], large)
        XCTAssertEqual(try VividCloudPreferencePolicy.homeUpload(proposed, previous: upload), proposed)
        let fresh = deletion.replacingHomeValue(large.value, writer: "phone")
        let deferred = try VividCloudPreferencePolicy.homeUpload([name: fresh], previous: previous, budget: 512)
        XCTAssertNil(deferred[name]?.value)
        XCTAssertEqual(deferred[name]?.homeLifetime, deletion.homeLifetime)
        let replay = VividCloudPreferencePolicy.merge(deferred, previous)
        XCTAssertEqual(replay[name], deferred[name])
        XCTAssertEqual(replay[name + "2"], old)
        XCTAssertEqual(VividCloudPreferencePolicy.merge(deferred, [name: fresh])[name], fresh)
    }

    @MainActor
    func testCloudLayoutEditsPreserveIndependentRowChangesAndRemoval() throws {
        let phone = layoutKey(), tv = layoutKey(), result = layoutKey()
        let defaults = SharedDefaults.shared
        defer { for key in [phone, tv, result] { defaults.removeObject(forKey: key) } }
        let sections = try ["a", "b"].map(oneItemRow)
        let first = makeLayoutStore(key: phone)
        let second = makeLayoutStore(key: tv)
        first.enforceVisibleRowLimit(in: sections)
        second.enforceVisibleRowLimit(in: sections)
        var row = SmartHomeRow(id: "smart:test", name: "Films", libraryId: 7,
                               libraryName: "Films", filters: .none, mediaType: .movie)
        XCTAssertNil(first.saveSmartRow(row, expectedKey: phone))
        second.setVisible(false, sectionId: "b")
        second.setOrder(["b", "a"])

        let name = "defaults|tvos.homeSections.v2.server.profile"
        func snapshot(_ key: String, _ time: Double) throws -> VividCloudPreference {
            let value = try XCTUnwrap(defaults.data(forKey: key))
            let data = try PropertyListSerialization.data(fromPropertyList: ["value": value], format: .binary, options: 0)
            return VividCloudPreference(value: data, modifiedAt: Date(timeIntervalSince1970: time), writer: key)
        }
        func reconcile(_ a: VividCloudPreference, _ b: VividCloudPreference) throws -> Data {
            let left = [name: a], right = [name: b]
            let merged = VividCloudPreferencePolicy.merge(left, right)
            XCTAssertEqual(merged, VividCloudPreferencePolicy.merge(right, left))
            XCTAssertEqual(merged, VividCloudPreferencePolicy.merge(merged, left))
            XCTAssertEqual(merged, VividCloudPreferencePolicy.merge(merged, right))
            let data = try XCTUnwrap(merged[name]?.value)
            let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
            return try XCTUnwrap((plist as? [String: Data])?["value"])
        }
        for time in [1.0, 3.0] {
            let data = try reconcile(snapshot(phone, time), snapshot(tv, 2))
            defaults.set(data, forKey: result)
            let combined = makeLayoutStore(key: result)
            XCTAssertEqual(combined.smartRows, [row])
            XCTAssertEqual(combined.orderedSectionIds, ["b", "a", row.id])
            XCTAssertFalse(combined.isVisible("b"))
        }

        // A save during the await in profile cleanup is absent from the ledger.
        let key = String(name.dropFirst("defaults|".count))
        let saved = try snapshot(phone, 1)
        let captured = try snapshot(tv, 2)
        let refreshed = VividCloudPreferencePolicy.refreshingHomeLayouts(
            [name: captured], keys: [key, "unrelated"], writer: phone
        ) { requested in
            XCTAssertEqual(requested, key)
            return saved.value
        }
        XCTAssertEqual(refreshed[name]?.value, saved.value)
        defaults.set(try reconcile(XCTUnwrap(refreshed[name]), captured), forKey: result)
        XCTAssertEqual(makeLayoutStore(key: result).smartRows, [row])
        let shared = try XCTUnwrap(defaults.data(forKey: result))
        defaults.set(shared, forKey: tv)
        defaults.set(shared, forKey: phone)
        first.refresh(force: true)
        second.refresh(force: true)
        let original = row
        row.name = "New name"
        XCTAssertNil(first.saveSmartRow(row, expectedKey: phone, original: original, revision: first.smartRevision(row.id)))
        second.setOrder(["a", "b", row.id])
        let stale = try snapshot(tv, 5)
        defaults.set(try reconcile(snapshot(phone, 4), stale), forKey: result)
        XCTAssertEqual(makeLayoutStore(key: result).smartRows, [row])
        XCTAssertTrue(first.removeSmartRow(row, expectedKey: phone, revision: first.smartRevision(row.id)))
        let removed = try snapshot(phone, 4.5)
        let refreshedRemoval = VividCloudPreferencePolicy.refreshingHomeLayouts(
            [name: stale], keys: [key], writer: phone
        ) { _ in removed.value }
        defaults.set(try reconcile(XCTUnwrap(refreshedRemoval[name]), stale), forKey: result)
        let reopened = makeLayoutStore(key: result)
        XCTAssertTrue(reopened.smartRows.isEmpty)
        XCTAssertEqual(reopened.orderedSectionIds, ["a", "b"])
        let deleted = VividCloudPreference(value: nil, modifiedAt: .distantFuture, writer: tv)
        XCTAssertEqual(VividCloudPreferencePolicy.merge([name: removed], [name: deleted])[name], deleted)
    }

    @MainActor
    func testDistinctSmartFiltersKeepOrderAcrossReload() throws {
        let key = layoutKey()
        defer { SharedDefaults.shared.removeObject(forKey: key) }
        let store = makeLayoutStore(key: key)
        store.enforceVisibleRowLimit(in: [])
        var ids = [String]()
        let limit = HomeSectionPreferences.maximumVisibleRows
        for index in 1...limit {
            var filters = CatalogFilterState()
            filters.genres = ["Genre \(index)"]
            filters.order = index.isMultiple(of: 2) ? .desc : .asc
            let row = SmartHomeRow(id: "smart:\(index)", name: "Row \(index)", libraryId: 1,
                                   libraryName: "Movies", filters: filters, mediaType: .movie)
            XCTAssertNil(store.saveSmartRow(row, expectedKey: key))
            ids.insert(row.id, at: 0)
        }
        store.setOrder(ids)
        let restored = makeLayoutStore(key: key)
        XCTAssertEqual(restored.editorSections([]).map(\.id), ids)
        XCTAssertEqual(restored.visibleRowCount, limit)
        XCTAssertEqual(Set(restored.smartRows.map(\.filters)).count, limit)
        XCTAssertEqual(restored.smartRows.first?.filters.order, .asc)
    }

    @MainActor
    func testSmartRowRejectsMissingLibraryAndUnsupportedProviderFilters() async throws {
        var row = SmartHomeRow(id: "smart:test", name: "UHD", libraryId: 7,
                               libraryName: "Films", filters: .none, mediaType: .movie)
        row.filters.resolutions = ["4K"]
        XCTAssertTrue(SmartHomeQuery.supports(row, provider: .silo))
        for provider in [MediaServerProvider.emby, .jellyfin] {
            XCTAssertFalse(SmartHomeQuery.supports(row, provider: provider))
        }
        do {
            _ = try await SmartHomeQuery.load(row, provider: .silo, libraries: LibrariesResponse(libraries: []))
            XCTFail("A missing library must not become an all-library query")
        } catch SmartHomeQuery.Failure.unavailable {}
    }
}

extension HomeFeedBehaviourTests {
    @MainActor
    func testSmartRowPagesUseServerSortSnapshotAndRawOffsets() async throws {
        var filters = CatalogFilterState()
        filters.sort = .addedAt
        filters.genres = ["Horror"]
        filters.watchStatus = .unwatched
        let row = SmartHomeRow(id: "smart:test", name: "New", libraryId: 7,
                               libraryName: "Movies", filters: filters, mediaType: .movie)
        for provider in [MediaServerProvider.silo, .emby, .jellyfin] {
            var offsets: [String] = []
            let cards = try await SmartHomeQuery.collect(row, provider: provider) { query in
                offsets.append(try XCTUnwrap(query["offset"]))
                XCTAssertEqual(query["library_id"], "7")
                XCTAssertEqual(query["sort"], "added_at")
                XCTAssertEqual(query["order"], "desc")
                if offsets.count > 1 { XCTAssertEqual(query["snapshot"], "snap") }
                if provider.usesNativeUser {
                    XCTAssertEqual(query["genre"], "Horror")
                    XCTAssertEqual(query[provider == .emby ? "emby_watch_status" : "jellyfin_watch_status"], "unwatched")
                } else {
                    XCTAssertTrue(query.values.contains("Horror"))
                }
                let items = try [makeItem("repeat"), makeItem("item-\(offsets.count)")]
                return SmartHomeQuery.Page(items: items, hasMore: true, snapshot: "snap")
            }
            XCTAssertEqual(offsets, ["0", "2", "4"])
            XCTAssertEqual(cards.map(\.contentId), ["repeat", "item-1", "item-2", "item-3"])
        }
    }
}
