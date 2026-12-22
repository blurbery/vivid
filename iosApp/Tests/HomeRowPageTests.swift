import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

@MainActor
final class HomeRowPageTests: XCTestCase {
    #if os(tvOS)
    func testLandscapeListFailureRollsBackToTheServerValue() {
        for saved in [true, false] {
            var toggle = LandscapeListToggle()
            let first = toggle.toggle(for: "episode", serverValue: saved)
            XCTAssertEqual(toggle.value(for: "episode", serverValue: saved), !saved)
            toggle.rollback(first)
            XCTAssertEqual(toggle.value(for: "episode", serverValue: saved), saved)

            let older = toggle.toggle(for: "episode", serverValue: saved)
            let newer = toggle.toggle(for: "episode", serverValue: saved)
            XCTAssertEqual(newer.value, saved)
            toggle.rollback(older)
            toggle.rollback(newer)
            XCTAssertEqual(toggle.value(for: "episode", serverValue: saved), saved)
        }
    }

    /// Saved to true, then a failed change back to false: the card shows the
    /// saved true, not the value it loaded with.
    func testLandscapeFailureRestoresTheLastSavedValue() {
        var toggle = LandscapeListToggle()
        let add = toggle.toggle(for: "episode", serverValue: false)
        toggle.confirm(add)
        let remove = toggle.toggle(for: "episode", serverValue: false)
        XCTAssertFalse(toggle.value(for: "episode", serverValue: false))
        toggle.rollback(remove)
        XCTAssertTrue(toggle.value(for: "episode", serverValue: false))

        // The other list's save only ever publishes a confirmed value.
        var pending = LandscapeListToggle()
        _ = pending.toggle(for: "episode", serverValue: false)
        XCTAssertTrue(pending.value(for: "episode", serverValue: false))
        XCTAssertFalse(pending.confirmedValue(for: "episode", serverValue: false))

        // An older tap's late success doesn't replace a newer saved value.
        var ordered = LandscapeListToggle()
        let first = ordered.toggle(for: "episode", serverValue: false)
        let second = ordered.toggle(for: "episode", serverValue: false)
        ordered.confirm(second)
        ordered.confirm(first)
        XCTAssertFalse(ordered.value(for: "episode", serverValue: false))
    }

    /// A refresh between two taps doesn't restart the order, so the first
    /// tap's late reply still loses to the second's.
    func testLandscapeTapOrderSurvivesARefreshedServerValue() {
        var toggle = LandscapeListToggle()
        let add = toggle.toggle(for: "episode", serverValue: false)
        toggle.serverValueChanged()
        XCTAssertTrue(toggle.value(for: "episode", serverValue: true))
        let remove = toggle.toggle(for: "episode", serverValue: true)
        toggle.confirm(remove)
        toggle.confirm(add)
        XCTAssertFalse(toggle.confirmedValue(for: "episode", serverValue: true))
    }

    @MainActor
    func testOneItemsSavesToAListRunInTheOrderAsked() async {
        var log: [String] = []
        let (gate, release) = AsyncStream.makeStream(of: Void.self)
        let add = Task { @MainActor in
            await PersonalListSync.inOrder(contentId: "episode", list: .favorites) {
                log.append("add starts")
                for await _ in gate { break }
                log.append("add ends")
                return true
            }
        }
        while log.isEmpty { await Task.yield() }
        let remove = Task { @MainActor in
            await PersonalListSync.inOrder(contentId: "episode", list: .favorites) {
                log.append("remove")
                return false
            }
        }
        // The other list doesn't wait.
        let watchlist = await PersonalListSync.inOrder(contentId: "episode", list: .watchlist) {
            log.append("watchlist")
            return true
        }
        XCTAssertTrue(watchlist)
        XCTAssertEqual(log, ["add starts", "watchlist"])
        release.yield()
        let results = await (add.value, remove.value)
        XCTAssertTrue(results.0)
        XCTAssertFalse(results.1)
        XCTAssertEqual(log, ["add starts", "watchlist", "add ends", "remove"])
    }

    func testLateLandscapeFailureCannotUndoANewerTapOrAnotherItemsChange() {
        var toggle = LandscapeListToggle()
        let original = toggle.toggle(for: "first", serverValue: false)
        _ = toggle.toggle(for: "first", serverValue: false)
        let latest = toggle.toggle(for: "first", serverValue: false)
        toggle.rollback(original)
        XCTAssertTrue(toggle.value(for: "first", serverValue: false))
        XCTAssertFalse(toggle.value(for: "second", serverValue: false))
        let other = toggle.toggle(for: "second", serverValue: false)
        toggle.rollback(latest)
        XCTAssertTrue(toggle.value(for: "second", serverValue: false))
        toggle.rollback(other)
        XCTAssertFalse(toggle.value(for: "second", serverValue: false))
    }

    func testLandscapeCardPersonalActionsRequireUserStateAndReflectBothLists() throws {
        let unknown = EpisodeThumbCard(item: try item("unknown", type: "episode"), action: {})
        XCTAssertNil(unknown.personalListItems)

        for favorite in [true, false] {
            let json = """
            {"contentId":"episode","type":"episode","title":"Episode",
             "userState":{"played":false,"isFavorite":\(favorite),"inWatchlist":\(!favorite)}}
            """
            let episode = try JSONDecoder().decode(SectionItem.self, from: Data(json.utf8))
            let menu = try XCTUnwrap(EpisodeThumbCard(item: episode, action: {}).personalListItems)
            XCTAssertEqual(menu.isFavorite, favorite)
            XCTAssertEqual(menu.inWatchlist, !favorite)
        }
    }
    #endif

    private func item(_ id: String, type: String = "movie") throws -> SectionItem {
        let data = try JSONSerialization.data(withJSONObject: ["contentId": id, "type": type, "title": id])
        return try JSONDecoder().decode(SectionItem.self, from: data)
    }

    private func row(_ id: String, type: String? = nil, count: Int = 20,
                     limit: Int? = nil, total: Int? = nil) throws -> ResolvedSection {
        ResolvedSection(id: id, sectionType: type ?? id, title: "Row", featured: false,
                        itemLimit: limit, totalCount: total, isCustom: nil, customized: nil,
                        items: try (0..<count).map { try item("seed-\($0)") })
    }

    func testSmartRowsNeedASupportedDefinitionAndAFullRow() throws {
        var smart = SmartHomeRow(id: "smart:1", name: "Row", libraryId: 9, libraryName: "Films",
                                 filters: .none, mediaType: .movie)
        smart.filters.genres = ["Horror"]
        let section = try row(smart.id, type: "smart")
        let short = try row(smart.id, type: "smart", count: 19)
        for server in ["silo", "emby:1", "jellyfin:1"] {
            XCTAssertNil(HomeRowPageRequest.make(for: short, serverID: server, smartRows: [smart]))
            XCTAssertNil(HomeRowPageRequest.make(for: section, serverID: server))
            let request = try XCTUnwrap(HomeRowPageRequest.make(for: section, serverID: server, smartRows: [smart]))
            XCTAssertEqual(request.seedItems, section.items)
            let query = request.query(offset: 60, snapshot: "window")
            XCTAssertEqual(query["limit"], "60")
            XCTAssertEqual(query["offset"], "60")
            XCTAssertEqual(query["snapshot"], "window")
            XCTAssertEqual(query["library_id"], "9")
            XCTAssertEqual(query[server == "silo" ? "groups[0][rules][0][value]" : "genre"], "Horror")
        }
        smart.filters.resolutions = ["4K"]
        XCTAssertNil(HomeRowPageRequest.make(for: section, serverID: "emby:1", smartRows: [smart]))
    }

    func testLatestRowsRequireAnUnambiguousParentAndUseDateAdded() throws {
        for (server, id, library) in [
            ("emby:1", "latest-12", 12), ("emby:1", "latestmedia_50", 50),
            ("jellyfin:1", "latestmedia_abc", JellyfinAdapter.numberID("abc")),
        ] {
            XCTAssertNil(HomeRowPageRequest.make(for: try row(id, count: 19), serverID: server))
            let request = try XCTUnwrap(HomeRowPageRequest.make(for: row(id), serverID: server))
            let query = request.query(offset: 0, snapshot: nil)
            XCTAssertEqual(query["library_id"], String(library))
            XCTAssertEqual(query["sort"], "added_at")
            XCTAssertEqual(query["order"], "desc")
        }
        for id in ["latestmedia_", "latestmedia_bad/id"] {
            XCTAssertNil(HomeRowPageRequest.make(for: try row(id), serverID: "emby:1"))
        }
        XCTAssertNil(HomeRowPageRequest.make(for: try row("latest-12"), serverID: "jellyfin:1"))
    }

    func testEmbysOtherRowsPageBySection() throws {
        // The server's own sections, whatever their type, and the older
        // Home's Recently Released Movies and Collections rows.
        for (id, type) in [("42", "LatestMedia"), ("43", "items"), ("collections", "collections"),
                           ("latestmoviereleases", "latestmoviereleases")] {
            XCTAssertNil(HomeRowPageRequest.make(for: try row(id, type: type, count: 19), serverID: "emby:1"))
            let request = try XCTUnwrap(HomeRowPageRequest.make(for: row(id, type: type), serverID: "emby:1"))
            XCTAssertEqual(request.source, .section)
            XCTAssertEqual(request.query(offset: 60, snapshot: nil)["section_id"], id)
            XCTAssertNil(HomeRowPageRequest.make(for: try row(id, type: type), serverID: "jellyfin:1"))
        }
        // An older-style row Vivid doesn't know, or an ID it can't put in a path.
        XCTAssertNil(HomeRowPageRequest.make(for: try row("folders"), serverID: "emby:1"))
        XCTAssertNil(HomeRowPageRequest.make(for: try row("bad/id", type: "items"), serverID: "emby:1"))
    }

    func testPlaybackRowsPageSeparatelyOrMergedOnNativeServers() throws {
        for server in ["emby:1", "jellyfin:1"] {
            for id in ["continue_watching", "next_up"] {
                XCTAssertNil(HomeRowPageRequest.make(for: try row(id, count: 10), serverID: server))
                XCTAssertNotNil(HomeRowPageRequest.make(for: try row(id, count: 10, total: 11), serverID: server))
                XCTAssertEqual(try HomeRowPageRequest.make(for: row(id), serverID: server)?.source, .section)
            }
            // Merged, Home shows one Continue Watching row built from both.
            let rows = [try row("continue_watching", count: 3), try row("next_up", type: "next_up", count: 20)]
            let home = HomeSectionPreferences.combinedSections(rows, enabled: true, provider: server == "emby:1" ? .emby : .jellyfin)
            let merged = try XCTUnwrap(HomeRowPageRequest.make(for: XCTUnwrap(home.first), serverID: server))
            XCTAssertEqual(merged.source, .combined(nextUp: "next_up"))
        }
        let modern = try row("server-row", type: "continue_watching")
        XCTAssertNotNil(HomeRowPageRequest.make(for: modern, serverID: "emby:1"))
        XCTAssertNil(HomeRowPageRequest.make(for: modern, serverID: "jellyfin:1"))
    }

    func testAMergedRowWithoutResumePagesNextUpAloneOnNativeServers() throws {
        // Older Emby with Resume turned off: Home's merged row is Next Up only.
        for (server, provider) in [("emby:1", MediaServerProvider.emby), ("jellyfin:1", .jellyfin)] {
            let merged = try XCTUnwrap(HomeSectionPreferences.combinedSections(
                [try row("next_up", type: "next_up", count: 20)], enabled: true, provider: provider
            ).first)
            let request = try XCTUnwrap(HomeRowPageRequest.make(for: merged, serverID: server))
            XCTAssertEqual(request.sectionId, "next_up")
            XCTAssertEqual(request.source, .section)
        }
    }

    func testSilosMergedPagerUsesItsOwnNextUpSection() async throws {
        var calls: [String] = []
        let pages = HomeRowCombinedPages(resumeID: "silo-resume", nextUpID: "silo-next") { section, offset in
            calls.append("\(section)@\(offset)")
            return try .init(items: [self.item("\(section)\(offset)")], hasMore: section == "silo-next", snapshot: nil)
        }
        _ = try await pages.fetch(offset: 0, snapshot: nil)
        _ = try await pages.fetch(offset: 2, snapshot: nil)
        XCTAssertEqual(calls, ["silo-resume@0", "silo-next@0", "silo-next@1"])
    }

    func testSilosMergedRowPagesItsOwnSections() throws {
        // Vivid merges Silo's rows only when Silo keeps them separate, and
        // pages Silo's own sections by their IDs.
        let resume = try row("silo-resume", type: "continue_watching", count: 4, limit: 4)
        let nextUp = try row("silo-next", type: "next_up", count: 3, limit: 10)
        let merged = try XCTUnwrap(HomeSectionPreferences.combinedSections([resume, nextUp], enabled: true, provider: .silo).first)
        let request = try XCTUnwrap(HomeRowPageRequest.make(for: merged, serverID: "silo"))
        // Continue Watching filled its own limit of 4, so the merged row is cut off.
        XCTAssertEqual(request.sectionId, "silo-resume")
        XCTAssertEqual(request.source, .combined(nextUp: "silo-next"))

        // No Continue Watching row: the merged row is Next Up alone.
        let fullNextUp = try row("silo-next", type: "next_up", count: 10, limit: 10)
        let alone = try XCTUnwrap(HomeSectionPreferences.combinedSections([fullNextUp], enabled: true, provider: .silo).first)
        let nextOnly = try XCTUnwrap(HomeRowPageRequest.make(for: alone, serverID: "silo"))
        XCTAssertEqual(nextOnly.sectionId, "silo-next")
        XCTAssertEqual(nextOnly.source, .section)

        // Neither part was cut off.
        let short = HomeSectionPreferences.combinedSections(
            [try row("silo-resume", type: "continue_watching", count: 2, limit: 4), nextUp], enabled: true, provider: .silo
        )
        XCTAssertNil(HomeRowPageRequest.make(for: try XCTUnwrap(short.first), serverID: "silo"))
    }

    func testWithoutANextUpRowNothingIsMerged() throws {
        // The server already folds Next Up in, so a stale switch changes nothing.
        let resume = try row("silo-resume", type: "continue_watching", count: 4, limit: 4)
        XCTAssertEqual(HomeSectionPreferences.combinedSections([resume], enabled: true, provider: .silo), [resume])
        XCTAssertTrue(EmbyAdapter.mergesNextUp(["smalllibrarytiles", "resume", "latestmedia"]))
        XCTAssertFalse(EmbyAdapter.mergesNextUp(["resume", "nextup"]))
        XCTAssertFalse(EmbyAdapter.mergesNextUp(["latestmedia"]))
    }

    func testSiloSectionsUseTheProfilesCatalogueWindow() throws {
        for type in ["recently_added", "continue_watching", "next_up", "custom_filter"] {
            let short = try row("abc", type: type, count: 3, limit: 4)
            XCTAssertNil(HomeRowPageRequest.make(for: short, serverID: "silo"))
            let full = try row("abc", type: type, count: 4, limit: 4)
            let request = try XCTUnwrap(HomeRowPageRequest.make(for: full, serverID: "silo"))
            let query = request.query(offset: 60, snapshot: "window")
            var url = URLComponents(string: "https://media.example.test/api/v1/catalog")!
            url.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
            let mapped = try SiloAPICompatibility.request(URLRequest(url: XCTUnwrap(url.url)))
            let v2 = try XCTUnwrap(URLComponents(url: XCTUnwrap(mapped.url), resolvingAgainstBaseURL: false))
            XCTAssertEqual(v2.path, "/api/v2/catalog")
            XCTAssertEqual(Dictionary(uniqueKeysWithValues: (v2.queryItems ?? []).map { ($0.name, $0.value ?? "") }),
                           ["source": "section", "scope": "home", "section_id": "abc",
                            "seek": "60", "limit": "60", "cursor": "window"])
        }
        XCTAssertNil(HomeRowPageRequest.make(for: try row("collection_posters", limit: 20), serverID: "silo"))
    }

    func testPagingDropsRepeatsAndUsesRawOffsetsAcrossFilteredPages() async throws {
        let request = try XCTUnwrap(HomeRowPageRequest.make(for: row("next_up", limit: 20), serverID: "silo"))
        var starts = [Int]()
        let model = HomeRowPageModel(request: request, isCurrent: { true }) { start, cursor in
            starts.append(start)
            XCTAssertEqual(cursor, start == 0 ? nil : "first")
            switch start {
            case 0: return try .init(items: [self.item("a"), self.item("a"), self.item("b", type: "book")],
                                     hasMore: true, snapshot: "first")
            case 3: return try .init(items: [self.item("a")], hasMore: true, snapshot: "second")
            default: return try .init(items: [self.item("a"), self.item("c")], hasMore: false, snapshot: nil)
            }
        }
        XCTAssertEqual(model.items, request.seedItems)
        await model.loadMore()
        await model.load()
        XCTAssertEqual(model.items.map(\.id), ["a"])
        await model.loadMore()
        await model.loadMore()
        XCTAssertEqual(model.items.map(\.id), ["a", "c"])
        XCTAssertFalse(model.hasMore)
        await model.refresh()
        XCTAssertEqual(starts, [0, 3, 4, 0])
        XCTAssertEqual(model.items.map(\.id), ["a"])
        XCTAssertTrue(model.hasMore)
    }

    func testReloadAfterRemovalRebuildsLoadedPagesBeforeContinuing() async throws {
        let request = try XCTUnwrap(HomeRowPageRequest.make(for: row("next_up", limit: 20), serverID: "silo"))
        var ids = ["a", "b", "c", "d", "e", "f"]
        var starts = [Int]()
        let model = HomeRowPageModel(request: request, isCurrent: { true }) { start, _ in
            starts.append(start)
            let page = try ids.dropFirst(start).prefix(2).map { try self.item($0) }
            return .init(items: page, hasMore: start + page.count < ids.count, snapshot: nil)
        }
        await model.load()
        await model.loadMore()
        ids.removeFirst()
        await model.refreshLoadedPages()
        XCTAssertEqual(model.items.map(\.id), ["b", "c", "d", "e"])
        await model.loadMore()
        XCTAssertEqual(model.items.map(\.id), ids)
        XCTAssertEqual(starts, [0, 2, 0, 2, 4])
    }

    func testAReloadQueuedBehindAPageKeepsThatPage() async throws {
        let request = try XCTUnwrap(HomeRowPageRequest.make(for: row("next_up", limit: 20), serverID: "silo"))
        let ids = ["a", "b", "c", "d", "e", "f"]
        weak var loading: HomeRowPageModel?
        var queued = false
        var starts = [Int]()
        let model = HomeRowPageModel(request: request, isCurrent: { true }) { start, _ in
            starts.append(start)
            if start == 2, !queued {
                queued = true
                await loading?.refreshLoadedPages()
            }
            let page = try ids.dropFirst(start).prefix(2).map { try self.item($0) }
            return .init(items: page, hasMore: start + page.count < ids.count, snapshot: nil)
        }
        loading = model
        await model.load()
        await model.loadMore()
        XCTAssertEqual(model.items.map(\.id), ["a", "b", "c", "d"])
        XCTAssertEqual(starts, [0, 2, 0, 2])
        XCTAssertTrue(model.hasMore)
    }

    func testAnEditDuringTheFirstLoadReloadsOnlyARowThatPages() async throws {
        let request = try XCTUnwrap(HomeRowPageRequest.make(for: row("next_up", limit: 20), serverID: "silo"))
        for pages in [true, false] {
            weak var loading: HomeRowPageModel?
            var starts = [Int]()
            let model = HomeRowPageModel(request: request, isCurrent: { true }) { start, _ in
                starts.append(start)
                // The first answer was made before the edit.
                let ids = !pages ? [] : starts.count == 1 ? ["old", "b"] : ["b", "c"]
                if starts.count == 1 { await loading?.refreshLoadedPages() }
                return .init(items: try ids.map { try self.item($0) }, hasMore: false, snapshot: nil)
            }
            loading = model
            let seed = model.items.map(\.id)
            await model.load()
            XCTAssertEqual(starts, pages ? [0, 0] : [0])
            XCTAssertEqual(model.items.map(\.id), pages ? ["b", "c"] : seed)
        }
    }

    func testAReloadPassesEmptyPagesInsideTheLoadedRange() async throws {
        let request = try XCTUnwrap(HomeRowPageRequest.make(for: row("next_up", limit: 20), serverID: "silo"))
        let ids = ["a", "b", "c", "d", "e", "f"]
        var repeats = false
        let model = HomeRowPageModel(request: request, isCurrent: { true }) { start, _ in
            // Titles that moved while the list reloads can repeat for pages.
            let id = repeats && (1...3).contains(start) ? "a" : ids[start]
            return .init(items: [try self.item(id)], hasMore: start + 1 < ids.count, snapshot: nil)
        }
        await model.load()
        for _ in 0..<4 { await model.loadMore() }
        repeats = true
        await model.refreshLoadedPages()
        XCTAssertEqual(model.items.map(\.id), ["a", "e"])
        XCTAssertTrue(model.hasMore)
    }

    func testOverlappingCallsAndAStaleServerCannotReplaceSeed() async throws {
        let request = try XCTUnwrap(HomeRowPageRequest.make(for: row("next_up", limit: 20), serverID: "silo"))
        var server = "silo"
        var calls = 0
        weak var loading: HomeRowPageModel?
        let model = HomeRowPageModel(request: request, isCurrent: { server == request.serverID }) { _, _ in
            calls += 1
            if calls == 1 {
                let page = try XCTUnwrap(loading)
                XCTAssertTrue(page.isLoading)
                await page.refresh()
                await page.load()
                await page.loadMore()
                server = "other"
            }
            return try .init(items: [self.item("late")], hasMore: false, snapshot: nil)
        }
        loading = model
        await model.load()
        XCTAssertEqual(calls, 1)
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(model.items, request.seedItems)
        XCTAssertNil(model.error)
    }

    func testAFailureKeepsTheCardsAndRetriesTheSameRequest() async throws {
        for count in [0, 1] {
            let request = HomeRowPageRequest(sectionId: "a", sectionType: "next_up", title: "A",
                                             seedItems: try row("a", count: count).items)
            var fails = true
            var starts: [Int] = []
            let model = HomeRowPageModel(request: request, isCurrent: { true }) { start, _ in
                starts.append(start)
                if fails { throw URLError(.timedOut) }
                return try .init(items: [self.item("loaded")], hasMore: false, snapshot: nil)
            }
            await model.load()
            XCTAssertEqual(model.items, request.seedItems)
            XCTAssertNotNil(model.error)
            // A failure isn't the end of the list.
            XCTAssertTrue(model.hasMore)
            fails = false
            await model.retry()
            XCTAssertEqual(model.items.map(\.contentId), ["loaded"])
            XCTAssertNil(model.error)
            XCTAssertEqual(starts, [0, 0])
        }
    }

    func testAFailedNextPageKeepsItsPlaceForTheRetry() async throws {
        let request = HomeRowPageRequest(sectionId: "a", sectionType: "trending", title: "A", seedItems: [])
        var fails = false
        var starts: [Int] = []
        let model = HomeRowPageModel(request: request, isCurrent: { true }) { start, _ in
            starts.append(start)
            if fails { throw URLError(.timedOut) }
            return try .init(items: [self.item("p\(start)")], hasMore: start == 0, snapshot: nil)
        }
        await model.load()
        fails = true
        await model.loadMore()
        XCTAssertEqual(model.items.map(\.contentId), ["p0"])
        XCTAssertNotNil(model.error)
        XCTAssertTrue(model.hasMore)
        // Paging waits for the retry rather than asking again by itself.
        await model.loadMore()
        XCTAssertEqual(starts, [0, 1])
        fails = false
        await model.retry()
        XCTAssertEqual(model.items.map(\.contentId), ["p0", "p1"])
        XCTAssertNil(model.error)
        XCTAssertEqual(starts, [0, 1, 1])
    }

    func testAWaitingRefreshStillRunsWhenThePageItWaitedOnIsCancelled() async throws {
        let request = HomeRowPageRequest(sectionId: "a", sectionType: "continue_watching", title: "A", seedItems: [])
        var starts: [Int] = []
        weak var loading: HomeRowPageModel?
        let model = HomeRowPageModel(request: request, isCurrent: { true }) { start, _ in
            starts.append(start)
            if start == 1 {
                try await XCTUnwrap(loading).refresh()
                withUnsafeCurrentTask { $0?.cancel() }
            }
            return try .init(items: [self.item(starts.count > 2 ? "fresh" : "p\(start)")],
                             hasMore: starts.count == 1, snapshot: nil)
        }
        loading = model
        await model.load()
        await Task { await model.loadMore() }.value
        for _ in 0..<100 where model.items.map(\.contentId) != ["fresh"] {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(starts, [0, 1, 0])
        XCTAssertEqual(model.items.map(\.contentId), ["fresh"])
    }

    func testRetryingAFailedRefreshReportsTheReplacement() async throws {
        let request = HomeRowPageRequest(sectionId: "a", sectionType: "continue_watching", title: "A", seedItems: [])
        var fails = false
        let model = HomeRowPageModel(request: request, isCurrent: { true }) { start, _ in
            if fails { throw URLError(.timedOut) }
            return try .init(items: [self.item("p\(start)")], hasMore: false, snapshot: nil)
        }
        await model.load()
        fails = true
        let failed = await model.refresh()
        XCTAssertFalse(failed)
        fails = false
        let retried = await model.retry()
        XCTAssertTrue(retried)
    }

    func testARefreshAskedForDuringPagingRunsWhenItEnds() async throws {
        let request = HomeRowPageRequest(sectionId: "a", sectionType: "continue_watching", title: "A", seedItems: [])
        var starts: [Int] = []
        var refreshed: Bool?
        weak var loading: HomeRowPageModel?
        let model = HomeRowPageModel(request: request, isCurrent: { true }) { start, _ in
            starts.append(start)
            if start == 1, refreshed == nil {
                refreshed = try await XCTUnwrap(loading).refresh()
            }
            return try .init(items: [self.item(starts.count > 2 ? "fresh" : "p\(start)")],
                             hasMore: start == 0 && starts.count == 1, snapshot: nil)
        }
        loading = model
        await model.load()
        await model.loadMore()
        // The refresh waited for the page, then replaced the list.
        XCTAssertEqual(refreshed, false)
        XCTAssertEqual(starts, [0, 1, 0])
        XCTAssertEqual(model.items.map(\.contentId), ["fresh"])
        // The first page and the queued refresh each replaced the list, so a
        // page watching the count resets after the queued one too.
        XCTAssertEqual(model.replacements, 2)
    }

    func testTheFirstPageKeepsTheRowsOwnCardsButARefreshDoesNot() async throws {
        let seed = try row("a", count: 2).items
        let request = HomeRowPageRequest(sectionId: "a", sectionType: "trending", title: "A", seedItems: seed)
        let reloaded = try JSONDecoder().decode(SectionItem.self, from: JSONSerialization.data(
            withJSONObject: ["contentId": "seed-0", "type": "movie", "title": "seed-0", "posterUrl": "https://new/0"]
        ))
        let model = HomeRowPageModel(request: request, isCurrent: { true }) { _, _ in
            try .init(items: [reloaded, self.item("new")], hasMore: false, snapshot: nil)
        }
        await model.load()
        XCTAssertEqual(model.items.map(\.contentId), ["seed-0", "new"])
        XCTAssertEqual(model.items.first, seed.first)
        await model.refresh()
        XCTAssertEqual(model.items.first?.posterUrl, "https://new/0")
    }

    func testTheMergedRowPagesContinueWatchingThenNextUp() async throws {
        var calls: [String] = []
        let pages = HomeRowCombinedPages(resumeID: "resume-row") { section, offset in
            calls.append("\(section)@\(offset)")
            switch (section, offset) {
            case ("resume-row", 0): return try .init(items: [self.item("r1"), self.item("r2")], hasMore: true, snapshot: nil)
            case ("resume-row", 2): return try .init(items: [self.item("r3")], hasMore: false, snapshot: nil)
            case ("next_up", 0): return try .init(items: [self.item("r3"), self.item("n1")], hasMore: true, snapshot: nil)
            case ("next_up", 2): return try .init(items: [self.item("n2")], hasMore: false, snapshot: nil)
            default: XCTFail("Unexpected \(section)@\(offset)"); return .init(items: [], hasMore: false, snapshot: nil)
            }
        }
        let request = HomeRowPageRequest(sectionId: "resume-row", sectionType: "continue_watching", title: "A",
                                         seedItems: [], source: .combined(nextUp: "next_up"))
        let model = HomeRowPageModel(request: request, isCurrent: { true }, fetch: pages.fetch)
        await model.load()
        XCTAssertEqual(model.items.map(\.contentId), ["r1", "r2"])
        // Continue Watching ends on this page, so Next Up's first page joins
        // it. Next Up repeats r3 from Continue Watching; it shows once.
        await model.loadMore()
        XCTAssertEqual(model.items.map(\.contentId), ["r1", "r2", "r3", "n1"])
        XCTAssertTrue(model.hasMore)
        await model.loadMore()
        XCTAssertEqual(model.items.map(\.contentId), ["r1", "r2", "r3", "n1", "n2"])
        XCTAssertFalse(model.hasMore)
        XCTAssertEqual(calls, ["resume-row@0", "resume-row@2", "next_up@0", "next_up@2"])

        // Refreshing starts again from Continue Watching.
        calls = []
        await model.refresh()
        XCTAssertEqual(calls, ["resume-row@0"])
    }

    func testAMergedRowWithoutContinueWatchingStartsInNextUp() async throws {
        var calls: [String] = []
        let pages = HomeRowCombinedPages(resumeID: "continue_watching") { section, offset in
            calls.append("\(section)@\(offset)")
            return section == "next_up"
                ? try .init(items: [self.item("n1")], hasMore: false, snapshot: nil)
                : .init(items: [], hasMore: false, snapshot: nil)
        }
        let page = try await pages.fetch(offset: 0, snapshot: nil)
        XCTAssertEqual(page.items?.map(\.contentId), ["n1"])
        XCTAssertEqual(calls, ["continue_watching@0", "next_up@0"])
    }

    func testAnEmptyFirstPageKeepsTheRowsCards() async throws {
        let request = HomeRowPageRequest(sectionId: "a", sectionType: "trending", title: "A",
                                         seedItems: try row("a", count: 3).items)
        let model = HomeRowPageModel(request: request, isCurrent: { true }) { _, _ in
            .init(items: [], hasMore: false, snapshot: nil)
        }
        await model.load()
        XCTAssertEqual(model.items, request.seedItems)
        XCTAssertFalse(model.hasMore)
        XCTAssertNil(model.error)
    }

    func testAnEmptyRefreshAfterAnEmptyFirstPageEmptiesThePage() async throws {
        let request = HomeRowPageRequest(sectionId: "a", sectionType: "trending", title: "A",
                                         seedItems: try row("a", count: 2).items)
        let model = HomeRowPageModel(request: request, isCurrent: { true }) { _, _ in
            .init(items: [], hasMore: false, snapshot: nil)
        }
        await model.load()
        XCTAssertEqual(model.items, request.seedItems)
        let replaced = await model.refresh()
        XCTAssertTrue(replaced)
        XCTAssertEqual(model.items, [])
    }

    func testTheMergedRowRetriesContinueWatchingAfterADiscardedPage() async throws {
        var calls: [String] = []
        let pages = HomeRowCombinedPages(resumeID: "resume") { section, offset in
            calls.append("\(section)@\(offset)")
            if section == "resume", offset == 60 {
                return try .init(items: [self.item("r60")], hasMore: false, snapshot: nil)
            }
            return try .init(items: [self.item("\(section)\(offset)")], hasMore: true, snapshot: nil)
        }
        _ = try await pages.fetch(offset: 60, snapshot: nil)
        // The model threw that page away, so it asks for offset 60 again.
        let page = try await pages.fetch(offset: 60, snapshot: nil)
        XCTAssertEqual(page.items?.map(\.contentId), ["r60", "next_up0"])
        _ = try await pages.fetch(offset: 62, snapshot: nil)
        XCTAssertEqual(calls, ["resume@60", "next_up@0", "resume@60", "next_up@0", "next_up@1"])
    }

    func testARefreshThatComesBackEmptyEmptiesTheLoadedPage() async throws {
        let request = HomeRowPageRequest(sectionId: "a", sectionType: "continue_watching", title: "A",
                                         seedItems: try row("a", count: 2).items)
        var empty = false
        let model = HomeRowPageModel(request: request, isCurrent: { true }) { _, _ in
            empty ? .init(items: [], hasMore: false, snapshot: nil)
                : try .init(items: [self.item("loaded")], hasMore: false, snapshot: nil)
        }
        await model.load()
        XCTAssertEqual(model.items.map(\.contentId), ["loaded"])
        empty = true
        await model.refresh()
        XCTAssertEqual(model.items, [])
        XCTAssertFalse(model.hasMore)
        XCTAssertNil(model.error)
    }

    func testCancellationDiscardsAResponseAndAllowsRetry() async throws {
        let request = try XCTUnwrap(HomeRowPageRequest.make(for: row("next_up"), serverID: "emby:1"))
        var calls = 0
        let model = HomeRowPageModel(request: request, isCurrent: { true }) { _, _ in
            calls += 1
            if calls == 1 { withUnsafeCurrentTask { $0?.cancel() } }
            return try .init(items: [self.item("ok")], hasMore: false, snapshot: nil)
        }
        await Task { await model.load() }.value
        XCTAssertEqual(model.items, request.seedItems)
        XCTAssertNil(model.error)
        await model.load()
        XCTAssertEqual(model.items.map(\.id), ["ok"])
    }
}

final class HomeRowPageAdapterTests: XCTestCase {
    func testPlaybackPagesKeepHomesOptionsAndPassThroughTheOffset() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HomePageStub.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        for (host, id, expected) in [
            ("legacy", "continue_watching", "resume"),
            ("separate", "continue_watching", "resume"),
            ("legacy", "next_up", "next"),
            ("modern", "server-row", "section"),
            ("legacy", "collections", "collections"),
            ("legacy", "latestmoviereleases", "releases"),
            ("modern", "next_up", "server-next"),
            ("bare", "next_up", "next"),
            ("jellyfin", "continue_watching", "resume"),
            ("jellyfin", "next_up", "next"),
        ] {
            let server = "https://\(host).example.test"
            let adapter: any MediaServerClient
            if host == "jellyfin" {
                adapter = JellyfinAdapter(connection: JellyfinConnection(
                    serverURL: server, token: nil, userID: "viewer", identity: nil, sessionOverride: session
                ))
            } else {
                adapter = EmbyAdapter(connection: EmbyConnection(
                    serverURL: server, token: nil, userID: "viewer", identity: nil, sessionOverride: session
                ))
            }
            let query = ["source": "section", "scope": "home", "section_id": id, "limit": "60", "offset": "60"]
            let result = try await adapter.route(method: "GET", path: "/api/v1/catalog", query: query, body: nil)
            let page = try JSONDecoder().decode(SmartHomeQuery.Page.self, from: JSONSerialization.data(withJSONObject: result))
            XCTAssertEqual(page.items?.map(\.contentId), [expected])
            XCTAssertEqual(page.hasMore, true)
        }
    }
}

private final class HomePageStub: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let host = url.host?.split(separator: ".").first
        let body: String
        switch url.path {
        case "/emby/System/Info/Public":
            body = host == "modern" || host == "bare" ? #"{"Version":"4.10.0.4"}"# : #"{"Version":"4.9.0.23"}"#
        case "/emby/Users/viewer/HomeSections":
            // "bare" has no Next Up section, so Home supplies its own.
            body = host == "bare" ? "[]" : #"[{"Id":"server-next","SectionType":"nextup","Name":"Next Up"}]"#
        case "/emby/usersettings/viewer":
            body = host == "separate" ? #"{"homesection3":"nextup"}"# : "{}"
        default:
            let pairs = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let query = Dictionary(uniqueKeysWithValues: pairs.map { ($0.name, $0.value ?? "") })
            XCTAssertEqual(query["StartIndex"], "60")
            XCTAssertEqual(query["Limit"], "60")
            XCTAssertEqual(query["UserId"], "viewer")
            XCTAssertEqual(query["EnableUserData"], "true")
            XCTAssertEqual(query["Fields"], host == "jellyfin" ? JellyfinAdapter.homeFields : EmbyAdapter.homeFields)
            let id: String
            switch url.path {
            case "/emby/Users/viewer/Items/Resume":
                XCTAssertEqual(query["IncludeNextUp"], host == "separate" ? "false" : "true")
                XCTAssertEqual(query["MediaTypes"], "Video")
                id = "resume"
            case "/emby/Shows/NextUp":
                XCTAssertEqual(query["LegacyNextUp"], "true")
                id = "next"
            case "/emby/Users/viewer/Sections/server-row/Items":
                id = "section"
            case "/emby/Users/viewer/Sections/server-next/Items":
                id = "server-next"
            case "/emby/Users/viewer/Items":
                id = query["IncludeItemTypes"] == "BoxSet" ? "collections" : "releases"
                XCTAssertEqual(query["IncludeItemTypes"], id == "collections" ? "BoxSet" : "Movie")
            case "/UserItems/Resume":
                XCTAssertEqual(query["MediaTypes"], "Video")
                XCTAssertNil(query["EnableResumable"])
                id = "resume"
            case "/Shows/NextUp":
                XCTAssertEqual(query["MediaTypes"], "Video")
                XCTAssertEqual(query["EnableResumable"], "false")
                id = "next"
            default:
                XCTFail("Unexpected path \(url.path)")
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            body = #"{"Items":[{"Id":"\#(id)","Name":"Film","Type":"Movie"}],"TotalRecordCount":65}"#
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
