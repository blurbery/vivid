import XCTest
@testable import Vivid

/// The iPhone and iPad widgets: when their snapshot may be shown, how their
/// timelines end, what the app saves for them, and the Siri intents that
/// share their rules.
@MainActor
final class HomeWidgetTests: XCTestCase {
    private struct IDs {
        let serverID = "emby:server-a"
        let savedAccountID = "account-1"
        let profileID = "user-a"
        let accountEpoch = "epoch-a"
    }
    private let ids = IDs()
    private var owner: HomeWidgetSnapshot.Owner {
        HomeWidgetSnapshot.Owner(serverID: ids.serverID, savedAccountID: ids.savedAccountID,
                                 profileID: ids.profileID, accountEpoch: ids.accountEpoch)
    }
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    // MARK: Fixtures

    private func title(_ id: String, playable: Bool = true, artwork: String? = nil) -> HomeWidgetSnapshot.Title {
        HomeWidgetSnapshot.Title(contentID: id, name: "Title \(id)", episodeName: nil, season: nil, episode: nil,
                                 year: 2024, progress: 0.4, isPlayable: playable, artwork: artwork)
    }

    private func airing(_ id: String, day: Date) -> HomeWidgetSnapshot.Airing {
        HomeWidgetSnapshot.Airing(seriesContentID: id, seriesName: "Series \(id)", episodeName: nil,
                                  season: 1, episode: 2, day: day, airsAt: nil, artwork: nil)
    }

    private func snapshot(titles: [HomeWidgetSnapshot.Title] = [], airings: [HomeWidgetSnapshot.Airing] = [],
                          owner: HomeWidgetSnapshot.Owner? = nil) -> HomeWidgetSnapshot {
        HomeWidgetSnapshot(owner: owner ?? self.owner, savedAt: now, continueWatching: titles, upcoming: airings,
                           upcomingKnown: true)
    }

    private func accountsData(requiresLogin: Bool = false, pinEnabled: Bool = false) -> Data {
        let rows: [[String: Any]] = [[
            "id": ids.savedAccountID, "serverID": ids.serverID,
            "requiresLogin": requiresLogin, "pinEnabled": pinEnabled,
        ]]
        return try! JSONSerialization.data(withJSONObject: rows)
    }

    /// A viewer who passes every rule, with the remembered profile tied to
    /// the snapshot's sign-in.
    private func viewer(
        behavior: ProfileLaunchBehavior = .automatic,
        backgroundedAt: Date? = nil,
        requiredPIN: Bool = false,
        requiresLogin: Bool = false,
        pinEnabled: Bool = false,
        rememberedEpoch: String? = nil,
        profileID: String? = nil
    ) -> TopShelfAccess.Snapshot {
        var state = ProfileLaunchState()
        state.behavior = behavior
        state.backgroundedAt = backgroundedAt
        state.rememberedByServerID[ids.serverID] = RememberedProfile(
            profileID: ids.profileID, requiredPINAtSelection: requiredPIN,
            accountEpoch: rememberedEpoch ?? ids.accountEpoch
        )
        return TopShelfAccess.Snapshot(
            serverID: ids.serverID,
            activeProfileID: profileID ?? ids.profileID,
            activeSavedAccountID: ids.savedAccountID,
            accountEpoch: nil,
            savedAccountsData: accountsData(requiresLogin: requiresLogin, pinEnabled: pinEnabled),
            viewingProfilesData: nil,
            launchState: state
        )
    }

    private func sectionItem(_ id: String, type: String = "movie", seriesTitle: String? = nil,
                             position: Double? = nil, artwork: Bool = true) throws -> SectionItem {
        var json: [String: Any] = ["contentId": id, "type": type, "title": "Name \(id)",
                                   "seasonNumber": 2, "episodeNumber": 4, "year": 2020]
        if artwork { json["backdropUrl"] = "https://server.example/art/\(id).jpg?api_key=secret" }
        if let seriesTitle { json["seriesTitle"] = seriesTitle; json["seriesId"] = "series-\(id)" }
        if let position { json["positionSeconds"] = position; json["durationSeconds"] = 100.0 }
        return try JSONDecoder().decode(SectionItem.self, from: JSONSerialization.data(withJSONObject: json))
    }

    private func section(_ type: String, _ items: [SectionItem]) -> ResolvedSection {
        ResolvedSection(id: type, sectionType: type, title: type, featured: nil, itemLimit: nil, totalCount: nil,
                        isCustom: nil, customized: nil, items: items)
    }

    // MARK: Privacy rules

    func testSnapshotShowsForTheViewerVividWouldOpenAs() {
        let shown = HomeWidgetTimeline.hiddenReason(snapshot: snapshot(titles: [title("a")]), viewer: viewer(), now: now)
        XCTAssertNil(shown)
    }

    func testNoSnapshotShowsThePlaceholder() {
        XCTAssertEqual(HomeWidgetTimeline.hiddenReason(snapshot: nil, viewer: viewer(), now: now), .noSnapshot)
    }

    func testAnotherProfilesSnapshotIsHidden() {
        let other = HomeWidgetSnapshot.Owner(serverID: ids.serverID, savedAccountID: ids.savedAccountID,
                                             profileID: "user-b", accountEpoch: ids.accountEpoch)
        XCTAssertEqual(HomeWidgetTimeline.hiddenReason(snapshot: snapshot(owner: other), viewer: viewer(), now: now),
                       .viewerChanged)
        XCTAssertEqual(HomeWidgetTimeline.hiddenReason(snapshot: snapshot(), viewer: viewer(profileID: "user-b"), now: now),
                       .viewerChanged)
    }

    func testEachTopShelfRuleHidesTheRows() {
        let cases: [(TopShelfAccess.Snapshot, TopShelfAccess.Refusal)] = [
            (viewer(requiresLogin: true), .savedProfileSignedOut),
            (viewer(pinEnabled: true), .savedProfileLocked),
            (viewer(behavior: .askEveryLaunch), .launchAsks),
            (viewer(behavior: .afterOneHour, backgroundedAt: now.addingTimeInterval(-3_601)), .awayLock),
            (viewer(requiredPIN: true), .viewingProfileLocked),
            (viewer(rememberedEpoch: "epoch-b"), .accountChanged),
        ]
        for (viewer, refusal) in cases {
            XCTAssertEqual(HomeWidgetTimeline.hiddenReason(snapshot: snapshot(titles: [title("a")]), viewer: viewer, now: now),
                           .refused(refusal))
            let plan = HomeWidgetTimeline.plan(kind: .continueWatching, snapshot: snapshot(titles: [title("a")]),
                                               viewer: viewer, now: now)
            XCTAssertEqual(plan.entries.map(\.content), [.hidden(.refused(refusal))])
        }
    }

    func testSiloSnapshotNeedsTheSavedViewingProfileList() {
        let silo = HomeWidgetSnapshot.Owner(serverID: "silo-server", savedAccountID: "account-1",
                                            profileID: "kid", accountEpoch: "epoch-a")
        var state = ProfileLaunchState()
        state.rememberedByServerID["silo-server"] = RememberedProfile(profileID: "kid", requiredPINAtSelection: false,
                                                                      accountEpoch: "epoch-a")
        let rows: [[String: Any]] = [["id": "account-1", "serverID": "silo-server", "requiresLogin": false]]
        func viewer(_ records: [String: TopShelfAccess.ViewingProfiles]?) -> TopShelfAccess.Snapshot {
            TopShelfAccess.Snapshot(serverID: "silo-server", activeProfileID: "kid", activeSavedAccountID: "account-1",
                                    accountEpoch: nil, savedAccountsData: try! JSONSerialization.data(withJSONObject: rows),
                                    viewingProfilesData: records.map { try! JSONEncoder().encode($0) }, launchState: state)
        }
        let saved = snapshot(owner: silo)
        XCTAssertEqual(HomeWidgetTimeline.hiddenReason(snapshot: saved, viewer: viewer(nil), now: now),
                       .refused(.viewingProfilesUnknown))
        let locked = TopShelfAccess.ViewingProfiles(accountEpoch: "epoch-a", profileIDs: ["kid"], lockedProfileIDs: ["kid"])
        XCTAssertEqual(HomeWidgetTimeline.hiddenReason(snapshot: saved, viewer: viewer(["silo-server": locked]), now: now),
                       .refused(.viewingProfileLocked))
        let open = TopShelfAccess.ViewingProfiles(accountEpoch: "epoch-a", profileIDs: ["kid"], lockedProfileIDs: [])
        XCTAssertNil(HomeWidgetTimeline.hiddenReason(snapshot: saved, viewer: viewer(["silo-server": open]), now: now))
    }

    func testKeychainPINRefusesInTheAppsFullCheck() {
        var checked = viewer()
        checked.accountEpoch = ids.accountEpoch
        let refused = HomeScreenViewer.decide(checked, hasStoredPIN: { _ in true }, now: now)
        XCTAssertEqual(refused, .failure(.savedProfileLocked))
        let allowed = HomeScreenViewer.decide(checked, hasStoredPIN: { _ in false }, now: now)
        XCTAssertEqual(try allowed.get().widgetOwner, owner)
        var noEpoch = viewer()
        noEpoch.accountEpoch = nil
        XCTAssertEqual(HomeScreenViewer.decide(noEpoch, hasStoredPIN: { _ in false }, now: now), .failure(.accountChanged))
    }

    // MARK: Timelines

    func testTimeAwayLockEndsTheRowsAtItsDeadline() {
        let backgrounded = now.addingTimeInterval(-600)
        let plan = HomeWidgetTimeline.plan(kind: .continueWatching, snapshot: snapshot(titles: [title("a")]),
                                           viewer: viewer(behavior: .afterOneHour, backgroundedAt: backgrounded), now: now)
        XCTAssertEqual(plan.entries.count, 2)
        XCTAssertEqual(plan.entries[0].date, now)
        XCTAssertEqual(plan.entries[0].content, .titles([title("a")]))
        XCTAssertEqual(plan.entries[1].date, backgrounded.addingTimeInterval(3_600))
        XCTAssertEqual(plan.entries[1].content, .hidden(.refused(.awayLock)))
    }

    func testAutomaticLaunchKeepsTheRowsWithoutADeadline() {
        let plan = HomeWidgetTimeline.plan(kind: .continueWatching,
                                           snapshot: snapshot(titles: (0..<6).map { title("\($0)") }),
                                           viewer: viewer(backgroundedAt: now), now: now)
        XCTAssertEqual(plan.entries.count, 1)
        guard case .titles(let shown) = plan.entries[0].content else { return XCTFail("Expected titles") }
        XCTAssertEqual(shown.count, HomeWidgetTimeline.maxCards)
        XCTAssertEqual(plan.refreshAt, now.addingTimeInterval(HomeWidgetTimeline.refreshInterval))
    }

    func testUpcomingDropsPastDaysAtMidnight() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Australia/Sydney")!
        let today = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today)!
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)!
        let saved = snapshot(airings: [airing("past", day: yesterday), airing("today", day: today),
                                       airing("next", day: tomorrow)])
        let plan = HomeWidgetTimeline.plan(kind: .upcoming, snapshot: saved, viewer: viewer(), now: now, calendar: calendar)
        XCTAssertEqual(plan.entries.count, 2)
        XCTAssertEqual(plan.entries[0].content, .airings([airing("today", day: today), airing("next", day: tomorrow)]))
        XCTAssertEqual(plan.entries[1].date, tomorrow)
        XCTAssertEqual(plan.entries[1].content, .airings([airing("next", day: tomorrow)]))
        XCTAssertEqual(plan.refreshAt, min(tomorrow, now.addingTimeInterval(HomeWidgetTimeline.refreshInterval)))
    }

    // MARK: What the app saves

    func testRowsTakeContinueWatchingThenNextUpOnce() throws {
        let sections = [
            section("next_up", [try sectionItem("b", type: "episode", seriesTitle: "Show"), try sectionItem("a")]),
            section("continue_watching", [try sectionItem("a", position: 40), try sectionItem("c", type: "music")]),
            section("recently_added", [try sectionItem("z")]),
        ]
        XCTAssertEqual(HomeWidgetPublisher.continueWatching(from: sections).map(\.contentId), ["a", "b"])
    }

    func testSavedRowsHoldNoLinksOrCredentials() throws {
        let items = [try sectionItem("ep", type: "episode", seriesTitle: "Show", position: 25), try sectionItem("film")]
        let built = HomeWidgetPublisher.titles(from: items, owner: owner)
        let episode = built[0].title
        XCTAssertEqual(episode.name, "Show")
        XCTAssertEqual(episode.episodeName, "Name ep")
        XCTAssertEqual(episode.season, 2)
        XCTAssertEqual(episode.episode, 4)
        XCTAssertNil(episode.year)
        XCTAssertEqual(episode.progress ?? 0, 0.25, accuracy: 0.0001)
        XCTAssertTrue(episode.isPlayable)
        XCTAssertEqual(built[1].title.year, 2020)

        let encoded = String(decoding: try JSONEncoder().encode(snapshot(titles: built.map(\.title))), as: UTF8.self)
        XCTAssertFalse(encoded.contains("secret"))
        XCTAssertFalse(encoded.contains("server.example"))
        XCTAssertFalse(encoded.contains("http"))
        // The owner is hashed: an Emby or Jellyfin server ID carries the address.
        XCTAssertFalse(encoded.contains(ids.serverID))
        XCTAssertFalse(encoded.contains(ids.savedAccountID))
        XCTAssertFalse(encoded.contains(ids.profileID))
        let artwork = try XCTUnwrap(episode.artwork)
        XCTAssertTrue(artwork.hasSuffix(".jpg"))
        XCTAssertTrue(HomeWidgetStore.isPlainFileName(artwork))
    }

    func testArtworkNamesDifferPerProfile() {
        let other = HomeWidgetSnapshot.Owner(serverID: ids.serverID, savedAccountID: ids.savedAccountID,
                                             profileID: "user-b", accountEpoch: ids.accountEpoch)
        let link = "https://server.example/art.jpg"
        XCTAssertEqual(HomeWidgetPublisher.artworkName(for: link, owner: owner),
                       HomeWidgetPublisher.artworkName(for: link, owner: owner))
        XCTAssertNotEqual(HomeWidgetPublisher.artworkName(for: link, owner: owner),
                          HomeWidgetPublisher.artworkName(for: link, owner: other))
    }

    func testAiringsSkipPastDaysAndSortSoonestFirst() {
        let calendar = Calendar(identifier: .gregorian)
        let today = calendar.startOfDay(for: now)
        func episode(_ id: String, _ day: Date) -> UpcomingEpisode {
            UpcomingEpisode(seriesContentId: id, seriesTitle: id, posterUrl: "poster/\(id)", posterThumbhash: nil,
                            season: 1, number: 3, name: nil, day: day, airsAt: nil, source: .watchlist)
        }
        let built = HomeWidgetPublisher.airings(
            from: [episode("later", today.addingTimeInterval(3 * 86_400)), episode("old", today.addingTimeInterval(-86_400)),
                   episode("soon", today)],
            owner: owner, now: now, seriesBackdrops: ["soon": "backdrop/soon"], calendar: calendar
        )
        XCTAssertEqual(built.map(\.airing.seriesContentID), ["soon", "later"])
        XCTAssertEqual(built[0].link, "backdrop/soon")
        XCTAssertEqual(built[1].link, "poster/later")
    }

    // MARK: Store

    func testStoreSavesClearsAndRejectsPathsOutsideItsFolder() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("HomeWidgetTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = HomeWidgetStore(folder: folder)
        XCTAssertTrue(store.saveArtwork(Data([1, 2, 3]), named: "kept.jpg"))
        XCTAssertTrue(store.saveArtwork(Data([4]), named: "stale.jpg"))
        XCTAssertFalse(store.saveArtwork(Data([5]), named: "../escape.jpg"))
        let saved = snapshot(titles: [title("a", artwork: "kept.jpg")])
        XCTAssertTrue(store.save(saved))
        XCTAssertEqual(store.load(), saved)
        XCTAssertTrue(store.hasArtwork(named: "kept.jpg"))
        XCTAssertFalse(store.hasArtwork(named: "stale.jpg"))
        XCTAssertNil(store.artworkURL(named: "../snapshot.json"))
        XCTAssertTrue(store.clear())
        XCTAssertNil(store.load())
        XCTAssertFalse(store.hasSnapshot)
    }

    func testStoreKeepsEachWidgetsSelectionOnlyBesideASnapshot() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("HomeWidgetTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = HomeWidgetStore(folder: folder)
        XCTAssertFalse(store.saveSelection(.init(id: "a", first: "a"), for: .continueWatching),
                       "No selection without rows to point into")
        XCTAssertTrue(store.save(snapshot(titles: [title("a"), title("b")])))
        XCTAssertTrue(store.saveSelection(.init(id: "b", first: "a"), for: .continueWatching))
        XCTAssertTrue(store.saveSelection(.init(id: "x", first: "w"), for: .upcoming))
        XCTAssertEqual(store.selection(for: .continueWatching), .init(id: "b", first: "a"))
        XCTAssertEqual(store.selection(for: .upcoming), .init(id: "x", first: "w"))
        XCTAssertTrue(store.save(snapshot(titles: [title("c"), title("a"), title("b")])))
        XCTAssertEqual(store.selection(for: .continueWatching), .init(id: "b", first: "a"),
                       "Saving new rows keeps the file; the widget decides whether it still applies")
        XCTAssertTrue(store.clear())
        XCTAssertNil(store.selection(for: .continueWatching), "Clearing the rows clears the selection")
    }

    func testSelectionAppliesOnlyWhileTheSameCardLeadsTheList() {
        let selection = HomeWidgetStore.Selection(id: "b", first: "a")
        XCTAssertEqual(selection.cardID(in: ["a", "b", "c"]), "b")
        XCTAssertEqual(selection.cardID(in: ["a", "c"]), "b", "A card that left the list is page(of:selected:)'s to handle")
        XCTAssertNil(selection.cardID(in: ["c", "a", "b"]), "Something new leads the list, so the widget starts from it")
        XCTAssertNil(selection.cardID(in: []))
        XCTAssertEqual(HomeWidgetTimeline.page(of: ["c", "a", "b"], selected: selection.cardID(in: ["c", "a", "b"]))?.index, 0)
    }

    // MARK: Paging

    func testPageWrapsAroundAndFallsBackToTheFirstCard() {
        let ids = ["a", "b", "c"]
        XCTAssertNil(HomeWidgetTimeline.page(of: [], selected: "a"))
        XCTAssertEqual(HomeWidgetTimeline.page(of: ["a"], selected: nil),
                       .init(index: 0, count: 1, previousID: nil, nextID: nil))
        XCTAssertEqual(HomeWidgetTimeline.page(of: ids, selected: nil),
                       .init(index: 0, count: 3, previousID: "c", nextID: "b"))
        XCTAssertEqual(HomeWidgetTimeline.page(of: ids, selected: "b"),
                       .init(index: 1, count: 3, previousID: "a", nextID: "c"))
        XCTAssertEqual(HomeWidgetTimeline.page(of: ids, selected: "c"),
                       .init(index: 2, count: 3, previousID: "b", nextID: "a"))
        XCTAssertEqual(HomeWidgetTimeline.page(of: ids, selected: "gone")?.index, 0,
                       "A card that left the list shows the first one")
        XCTAssertEqual(HomeWidgetTimeline.page(of: ["a", "b"], selected: "a"),
                       .init(index: 0, count: 2, previousID: "b", nextID: "b"))
    }

    func testPublisherClearsTheSnapshotWhenTheViewerIsRefused() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("HomeWidgetTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = HomeWidgetStore(folder: folder)
        XCTAssertTrue(store.save(snapshot(titles: [title("a")])))
        var reloads = 0
        var decision: Result<HomeScreenViewer, TopShelfAccess.Refusal> = .success(
            HomeScreenViewer(serverID: ids.serverID, savedAccountID: ids.savedAccountID,
                             profileID: ids.profileID, accountEpoch: ids.accountEpoch)
        )
        let publisher = HomeWidgetPublisher(store: store, reloadWidgets: { reloads += 1 }, viewer: { decision })

        publisher.revalidate()
        XCTAssertNotNil(store.load(), "The same allowed viewer keeps the rows")
        XCTAssertEqual(reloads, 1)

        decision = .success(HomeScreenViewer(serverID: ids.serverID, savedAccountID: ids.savedAccountID,
                                             profileID: "user-b", accountEpoch: ids.accountEpoch))
        publisher.revalidate()
        XCTAssertNil(store.load(), "Another profile never sees the rows")

        XCTAssertTrue(store.save(snapshot(titles: [title("a")])))
        decision = .failure(.savedProfileLocked)
        publisher.revalidate()
        XCTAssertNil(store.load(), "A PIN clears the rows at once")
        XCTAssertEqual(reloads, 3)
    }

    // MARK: Links and intents

    func testCardLinksResumePlayableTitlesAndOpenEverythingElse() {
        XCTAssertEqual(HomeWidgetLink.url(for: title("a/b")), URL(string: "vivid://play/a%2Fb"))
        XCTAssertEqual(HomeWidgetLink.url(for: title("series", playable: false)), URL(string: "vivid://item/series"))
        XCTAssertEqual(HomeWidgetLink.url(for: airing("show", day: now)), URL(string: "vivid://item/show"))
        XCTAssertNil(HomeWidgetLink.link("item", "  "))
    }

    func testResumeIntentFollowsTheWidgetRules() {
        let allowed: Result<HomeScreenViewer, TopShelfAccess.Refusal> = .success(
            HomeScreenViewer(serverID: ids.serverID, savedAccountID: ids.savedAccountID,
                             profileID: ids.profileID, accountEpoch: ids.accountEpoch)
        )
        let saved = snapshot(titles: [title("first"), title("second")])
        XCTAssertEqual(ResumeVividIntent.link(snapshot: saved, viewer: allowed), URL(string: "vivid://play/first"))
        XCTAssertNil(ResumeVividIntent.link(snapshot: saved, viewer: .failure(.launchAsks)))
        XCTAssertNil(ResumeVividIntent.link(snapshot: nil, viewer: allowed))
        XCTAssertNil(ResumeVividIntent.link(snapshot: snapshot(), viewer: allowed))
        let otherViewer: Result<HomeScreenViewer, TopShelfAccess.Refusal> = .success(
            HomeScreenViewer(serverID: ids.serverID, savedAccountID: ids.savedAccountID,
                             profileID: "user-b", accountEpoch: ids.accountEpoch)
        )
        XCTAssertNil(ResumeVividIntent.link(snapshot: saved, viewer: otherViewer))
    }

    func testSearchLinkRoundTripsTheSpokenWords() throws {
        let url = try XCTUnwrap(IntentDeepLink.searchURL(for: "the bear & co"))
        XCTAssertEqual(url.scheme, "vivid")
        XCTAssertEqual(url.host, "search")
        XCTAssertEqual(IntentDeepLink.term(from: url), "the bear & co")
        XCTAssertEqual(IntentDeepLink.term(from: try XCTUnwrap(IntentDeepLink.searchURL(for: "   "))), "")
        XCTAssertNil(IntentDeepLink.term(from: try XCTUnwrap(URL(string: "vivid://item/abc"))))
    }

    func testDeepLinkKeepsAnEscapedIDWhole() throws {
        XCTAssertEqual(AppRootModel.contentID(fromDeepLink: try XCTUnwrap(URL(string: "vivid://play/a%2Fb"))), "a/b")
        XCTAssertEqual(AppRootModel.contentID(fromDeepLink: try XCTUnwrap(URL(string: "vivid://item/abc"))), "abc")
        XCTAssertNil(AppRootModel.contentID(fromDeepLink: try XCTUnwrap(URL(string: "vivid://open"))))
        XCTAssertNil(AppRootModel.contentID(fromDeepLink: try XCTUnwrap(URL(string: "vivid://item/%20"))))
    }

    func testRowsReadWhileRefusedAreSavedOnceTheViewerIsAllowed() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("HomeWidgetTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = HomeWidgetStore(folder: folder)
        var decision: Result<HomeScreenViewer, TopShelfAccess.Refusal> = .failure(.viewingProfilesUnknown)
        let session = HomeWidgetPublisher.Session(serverID: ids.serverID, savedAccountID: ids.savedAccountID,
                                                  profileID: ids.profileID, accountEpoch: ids.accountEpoch)
        let publisher = HomeWidgetPublisher(store: store, reloadWidgets: {}, viewer: { decision }, session: { session })

        // Home loads before the Silo profile list says the profile has no PIN.
        publisher.homeSectionsDidChange([section("continue_watching", [try sectionItem("a", position: 10, artwork: false)])])
        XCTAssertNil(store.load())

        decision = .success(HomeScreenViewer(serverID: ids.serverID, savedAccountID: ids.savedAccountID,
                                             profileID: ids.profileID, accountEpoch: ids.accountEpoch))
        publisher.revalidate()
        for _ in 0..<50 where store.load() == nil { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertEqual(store.load()?.continueWatching.map(\.contentID), ["a"])
        XCTAssertEqual(store.load()?.owner, owner)

        // Another profile's session never reuses those rows.
        decision = .success(HomeScreenViewer(serverID: ids.serverID, savedAccountID: ids.savedAccountID,
                                             profileID: "user-b", accountEpoch: ids.accountEpoch))
        publisher.revalidate()
        XCTAssertNil(store.load())
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertNil(store.load())
    }

    func testForegroundPlanUnderATimeAwaySettingAsksAgainWithinOneLockPeriod() {
        let plan = HomeWidgetTimeline.plan(kind: .continueWatching, snapshot: snapshot(titles: [title("a")]),
                                           viewer: viewer(behavior: .afterOneHour), now: now)
        XCTAssertEqual(plan.entries.map(\.content), [.titles([title("a")])])
        XCTAssertEqual(plan.refreshAt, now.addingTimeInterval(3_600))
    }

    func testPassedDeadlineHidesAtOnce() {
        let plan = HomeWidgetTimeline.plan(kind: .upcoming, snapshot: snapshot(airings: [airing("a", day: now)]),
                                           viewer: viewer(behavior: .afterOneHour, backgroundedAt: now.addingTimeInterval(-7_200)),
                                           now: now)
        XCTAssertEqual(plan.entries.map(\.content), [.hidden(.refused(.awayLock))])
    }

    func testUpcomingShowsThePlaceholderUntilTheCalendarHasLoaded() {
        var saved = snapshot(airings: [])
        saved.upcomingKnown = false
        let plan = HomeWidgetTimeline.plan(kind: .upcoming, snapshot: saved, viewer: viewer(), now: now)
        XCTAssertEqual(plan.entries.map(\.content), [.hidden(.noSnapshot)])
        saved.upcomingKnown = true
        let known = HomeWidgetTimeline.plan(kind: .upcoming, snapshot: saved, viewer: viewer(), now: now)
        XCTAssertEqual(known.entries.first?.content, .airings([]))
    }

    func testRowsFetchedForAnotherSessionAreDropped() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("HomeWidgetTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = HomeWidgetStore(folder: folder)
        let allowed = HomeScreenViewer(serverID: ids.serverID, savedAccountID: ids.savedAccountID,
                                       profileID: ids.profileID, accountEpoch: ids.accountEpoch)
        let current = HomeWidgetPublisher.Session(serverID: ids.serverID, savedAccountID: ids.savedAccountID,
                                                  profileID: ids.profileID, accountEpoch: ids.accountEpoch)
        let earlier = HomeWidgetPublisher.Session(serverID: ids.serverID, savedAccountID: ids.savedAccountID,
                                                  profileID: "locked-profile", accountEpoch: ids.accountEpoch)
        let publisher = HomeWidgetPublisher(store: store, reloadWidgets: {}, viewer: { .success(allowed) },
                                            session: { current })
        publisher.homeSectionsDidChange([section("continue_watching", [try sectionItem("theirs", artwork: false)])], readFor: earlier)
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertNil(store.load(), "rows asked for before a switch never reach the new profile's widget")
    }

    func testUnavailableKeychainLeavesTheSnapshotAlone() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("HomeWidgetTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = HomeWidgetStore(folder: folder)
        XCTAssertTrue(store.save(snapshot(titles: [title("a")])))
        var reloads = 0
        let publisher = HomeWidgetPublisher(store: store, reloadWidgets: { reloads += 1 },
                                            viewer: { .failure(.keychainUnavailable) })
        publisher.revalidate()
        XCTAssertNotNil(store.load())
        XCTAssertEqual(reloads, 0)
    }

    func testWidgetsReloadOnlyWhenWhatTheyReadChanged() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("HomeWidgetTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = HomeWidgetStore(folder: folder)
        XCTAssertTrue(store.save(snapshot(titles: [title("a")])))
        var reloads = 0
        var inputs = viewer()
        let allowed = HomeScreenViewer(serverID: ids.serverID, savedAccountID: ids.savedAccountID,
                                       profileID: ids.profileID, accountEpoch: ids.accountEpoch)
        let publisher = HomeWidgetPublisher(store: store, reloadWidgets: { reloads += 1 }, viewer: { .success(allowed) },
                                            viewerInputs: { inputs })
        publisher.revalidate()
        publisher.revalidate()
        publisher.revalidate()
        XCTAssertEqual(reloads, 1)
        inputs.launchState.backgroundedAt = now
        publisher.revalidate()
        XCTAssertEqual(reloads, 2, "the time-away stamp is something the widgets read")
    }

    func testStrayFilesGoEvenAfterARestart() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("HomeWidgetTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = HomeWidgetStore(folder: folder)
        XCTAssertTrue(store.saveArtwork(Data([1]), named: "kept.jpg"))
        XCTAssertTrue(store.save(snapshot(titles: [title("a", artwork: "kept.jpg")])))
        // A file a failed removal left behind, as a new launch would find it.
        XCTAssertTrue(store.saveArtwork(Data([2]), named: "left.jpg"))
        XCTAssertTrue(HomeWidgetStore(folder: folder).removeStrayFiles())
        XCTAssertTrue(store.hasArtwork(named: "kept.jpg"))
        XCTAssertFalse(store.hasArtwork(named: "left.jpg"))

        // With no snapshot, nothing at all stays.
        try FileManager.default.removeItem(at: folder.appendingPathComponent("snapshot.json"))
        XCTAssertTrue(store.removeStrayFiles())
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testSaveThatWaitedForTheKeychainIsMadeWhenItAnswers() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("HomeWidgetTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = HomeWidgetStore(folder: folder)
        XCTAssertTrue(store.save(snapshot(titles: [title("old")])))
        let allowed = HomeScreenViewer(serverID: ids.serverID, savedAccountID: ids.savedAccountID,
                                       profileID: ids.profileID, accountEpoch: ids.accountEpoch)
        var decision: Result<HomeScreenViewer, TopShelfAccess.Refusal> = .success(allowed)
        let session = HomeWidgetPublisher.Session(serverID: ids.serverID, savedAccountID: ids.savedAccountID,
                                                  profileID: ids.profileID, accountEpoch: ids.accountEpoch)
        let publisher = HomeWidgetPublisher(store: store, reloadWidgets: {}, viewer: { decision }, session: { session })
        publisher.homeSectionsDidChange([section("continue_watching", [try sectionItem("new", artwork: false)])])
        decision = .failure(.keychainUnavailable)
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(store.load()?.continueWatching.map(\.contentID), ["old"])

        decision = .success(allowed)
        publisher.revalidate()
        for _ in 0..<30 where store.load()?.continueWatching.first?.contentID != "new" {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(store.load()?.continueWatching.map(\.contentID), ["new"])
    }

    func testStrayCleanupWaitsForTheKeychainAndForASaveInProgress() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("HomeWidgetTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = HomeWidgetStore(folder: folder)
        XCTAssertTrue(store.save(snapshot(titles: [title("a")])))
        XCTAssertTrue(store.saveArtwork(Data([1]), named: "fetched.jpg"))
        let allowed = HomeScreenViewer(serverID: ids.serverID, savedAccountID: ids.savedAccountID,
                                       profileID: ids.profileID, accountEpoch: ids.accountEpoch)
        var decision: Result<HomeScreenViewer, TopShelfAccess.Refusal> = .failure(.keychainUnavailable)
        let session = HomeWidgetPublisher.Session(serverID: ids.serverID, savedAccountID: ids.savedAccountID,
                                                  profileID: ids.profileID, accountEpoch: ids.accountEpoch)
        let publisher = HomeWidgetPublisher(store: store, reloadWidgets: {}, viewer: { decision }, session: { session })

        publisher.revalidate()
        XCTAssertTrue(store.hasArtwork(named: "fetched.jpg"), "nothing is decided before the Keychain answers")

        // A save is on its way: the file may be artwork it hasn't named yet.
        decision = .success(allowed)
        publisher.homeSectionsDidChange([section("continue_watching", [try sectionItem("b", artwork: false)])])
        publisher.revalidate()
        XCTAssertTrue(store.hasArtwork(named: "fetched.jpg"))
    }

    func testStrayCleanupRunsForAnAllowedViewerWithNoSaveInProgress() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("HomeWidgetTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = HomeWidgetStore(folder: folder)
        XCTAssertTrue(store.save(snapshot(titles: [title("a")])))
        XCTAssertTrue(store.saveArtwork(Data([1]), named: "left.jpg"))
        let allowed = HomeScreenViewer(serverID: ids.serverID, savedAccountID: ids.savedAccountID,
                                       profileID: ids.profileID, accountEpoch: ids.accountEpoch)
        let publisher = HomeWidgetPublisher(store: store, reloadWidgets: {}, viewer: { .success(allowed) })
        publisher.revalidate()
        XCTAssertFalse(store.hasArtwork(named: "left.jpg"))
        XCTAssertNotNil(store.load())
    }
}
