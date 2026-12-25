import UserNotifications
import XCTest
@testable import Vivid

/// New Episode Alerts: planning from the Calendar's Upcoming list, the diff
/// against pending requests, and removal when the switch, server or profile
/// changes.
@MainActor
final class EpisodeAirNotificationTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Australia/Sydney")!
        return calendar
    }()
    private let scope = EpisodeAirScope(serverID: "server-a", profileID: "profile-1")
    /// 10:00 on 1 March 2027 in Sydney.
    private var now: Date { calendar.date(from: DateComponents(year: 2027, month: 3, day: 1, hour: 10))! }

    private func day(_ offset: Int) -> Date {
        calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now))!
    }

    private func episode(
        _ series: String = "show-1", title: String? = nil, season: Int? = 1, number: Int? = 1, name: String? = nil,
        day offset: Int, at time: Date? = nil
    ) -> UpcomingEpisode {
        UpcomingEpisode(
            seriesContentId: series, seriesTitle: title ?? series, posterUrl: nil, posterThumbhash: nil,
            season: season, number: number, name: name, day: day(offset), airsAt: time, source: .watchlist
        )
    }

    private func plan(_ episodes: [UpcomingEpisode], limit: Int = EpisodeAirNotifications.limit) -> [EpisodeAirAlert] {
        EpisodeAirNotifications.plan(episodes, scope: scope, now: now, calendar: calendar, limit: limit)
    }

    // MARK: Planning

    func testExactTimeFiresThenAndDateOnlyFiresAtNineInTheMorning() {
        let exact = day(2).addingTimeInterval(20 * 60 * 60 + 30 * 60)
        let alerts = plan([
            episode("timed", day: 2, at: exact),
            episode("dated", day: 3),
        ])
        XCTAssertEqual(alerts.map(\.fireDate), [exact, calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day(3))!])
    }

    func testSkipsWhatHasAlreadyFiredIncludingThisMorning() {
        let alerts = plan([
            episode("earlier", day: 0, at: now.addingTimeInterval(-60)),
            episode("this-morning", day: 0),
            episode("tonight", day: 0, at: now.addingTimeInterval(60 * 60)),
            episode("yesterday", day: -1),
        ])
        XCTAssertEqual(alerts.map(\.title), ["tonight"])
    }

    func testKeepsToTheNextTwoWeeks() {
        let alerts = plan([episode("soon", day: 13), episode("later", day: 15)])
        XCTAssertEqual(alerts.map(\.title), ["soon"])
    }

    func testKeepsTheSoonestUpToTheLimit() {
        let episodes = (1...30).reversed().map { episode("show-\($0)", day: 1, at: now.addingTimeInterval(Double($0) * 60)) }
        let alerts = plan(episodes)
        XCTAssertEqual(alerts.count, EpisodeAirNotifications.limit)
        XCTAssertLessThan(EpisodeAirNotifications.limit, 64)
        XCTAssertEqual(alerts.first?.title, "show-1")
        XCTAssertEqual(alerts.last?.title, "show-\(EpisodeAirNotifications.limit)")
        XCTAssertEqual(plan(episodes, limit: 3).map(\.title), ["show-1", "show-2", "show-3"])
    }

    func testOneEpisodeNamesItsSeasonAndEpisode() {
        let alerts = plan([episode(title: "Severance", season: 2, number: 5, name: "Trojan's Horse", day: 1)])
        XCTAssertEqual(alerts.first?.title, "Severance")
        XCTAssertEqual(alerts.first?.body, "New episode: S2 · E5 · Trojan's Horse")
        XCTAssertEqual(plan([episode(season: nil, number: nil, day: 1)]).first?.body, "New episode")
    }

    func testLinksToTheSeriesPage() {
        let alert = plan([episode("a1b2c3", day: 1)]).first
        XCTAssertEqual(alert?.link, "vivid://item/a1b2c3")
        XCTAssertEqual(NotificationDeepLinkCoordinator.deepLinkURL(
            from: [NotificationDeepLinkCoordinator.urlUserInfoKey: alert?.link ?? ""]
        )?.host, "item")
        // An ID with a slash or space stays one path segment.
        XCTAssertEqual(EpisodeAirNotifications.link(seriesContentId: "abc 123/x"), "vivid://item/abc%20123%2Fx")
    }

    // MARK: Grouping

    func testASeasonDropBecomesOneAlert() {
        let alerts = plan([
            episode("drop", season: 3, number: 2, day: 4),
            episode("drop", season: 3, number: 1, day: 4),
            episode("drop", season: 3, number: 3, day: 4),
            episode("other", day: 4),
        ])
        XCTAssertEqual(alerts.count, 2)
        let drop = alerts.first { $0.title == "drop" }
        XCTAssertEqual(drop?.body, "3 new episodes of Season 3")
    }

    func testEpisodesAcrossSeasonsAtOneMomentStillGroup() {
        let time = now.addingTimeInterval(3 * 60 * 60)
        let alerts = plan([
            episode("mixed", season: 1, number: 10, day: 0, at: time),
            episode("mixed", season: 2, number: 1, day: 0, at: time),
        ])
        XCTAssertEqual(alerts.map(\.body), ["2 new episodes"])
    }

    func testTheSameEpisodeListedTwiceIsOneAlertAndDifferentTimesStaySeparate() {
        let first = now.addingTimeInterval(60 * 60)
        let alerts = plan([
            episode("weekly", number: 1, day: 0, at: first),
            episode("weekly", number: 1, day: 0, at: first),
            episode("weekly", number: 2, day: 7, at: first.addingTimeInterval(7 * 86_400)),
        ])
        XCTAssertEqual(alerts.count, 2)
        XCTAssertTrue(alerts.allSatisfy { $0.body.hasPrefix("New episode: ") })
        XCTAssertEqual(Set(alerts.map(\.threadIdentifier)).count, 1)
    }

    // MARK: Identifiers

    func testIdentifiersAreStableAndScoped() {
        let episodes = [episode("show", day: 2), episode("other", day: 3)]
        let first = plan(episodes).map(\.identifier)
        XCTAssertEqual(first, plan(episodes).map(\.identifier))
        XCTAssertEqual(first, plan(Array(episodes.reversed())).map(\.identifier))
        XCTAssertTrue(first.allSatisfy { $0.hasPrefix(EpisodeAirNotifications.identifierPrefix) })
        XCTAssertEqual(Set(first).count, 2)

        let otherProfile = EpisodeAirScope(serverID: "server-a", profileID: "profile-2")
        let other = EpisodeAirNotifications.plan(episodes, scope: otherProfile, now: now, calendar: calendar).map(\.identifier)
        XCTAssertTrue(Set(first).isDisjoint(with: other))
        XCTAssertFalse(first.contains { $0.contains("server-a") || $0.contains("profile-1") })
    }

    // MARK: Diff

    func testDiffRemovesStaleKeepsUnchangedReplacesChangedAndLeavesForeignRequests() {
        let unchanged = alert("unchanged", body: "New episode: S1 · E1")
        let changed = alert("changed", body: "New episode: S1 · E2 · Renamed")
        let missing = alert("missing", body: "New episode: S1 · E3")
        let pending = [
            EpisodeAirPending(identifier: unchanged.identifier, fingerprint: unchanged.fingerprint),
            EpisodeAirPending(identifier: changed.identifier, fingerprint: "old text"),
            EpisodeAirPending(identifier: EpisodeAirNotifications.identifierPrefix + "stale", fingerprint: "x"),
            EpisodeAirPending(identifier: "downloads-monitoring-1", fingerprint: nil),
        ]
        let diff = EpisodeAirNotifications.diff(planned: [unchanged, changed, missing], pending: pending)
        XCTAssertEqual(diff.remove, [EpisodeAirNotifications.identifierPrefix + "stale"])
        XCTAssertEqual(diff.add.map(\.identifier), [changed.identifier, missing.identifier])
    }

    func testDiffWithNothingPlannedRemovesOnlyOurs() {
        let diff = EpisodeAirNotifications.diff(planned: [], pending: [
            EpisodeAirPending(identifier: EpisodeAirNotifications.identifierPrefix + "a", fingerprint: nil),
            EpisodeAirPending(identifier: "download-finished-42", fingerprint: nil),
        ])
        XCTAssertEqual(diff.remove, [EpisodeAirNotifications.identifierPrefix + "a"])
        XCTAssertTrue(diff.add.isEmpty)
    }

    private func alert(_ series: String, body: String) -> EpisodeAirAlert {
        let fireDate = day(1)
        return EpisodeAirAlert(
            identifier: EpisodeAirNotifications.identifier(scope: scope, seriesContentId: series, fireDate: fireDate),
            title: series, body: body, threadIdentifier: series, fireDate: fireDate,
            link: EpisodeAirNotifications.link(seriesContentId: series)
        )
    }

    // MARK: Switching and turning off

    @MainActor private final class Session {
        var scope: EpisodeAirScope?
        var episodes: [EpisodeAirScope: [UpcomingEpisode]] = [:]
        var calendarRefreshes = 0
        var now = Date()
        /// Whether the profile has a PIN; nil when that can't be told.
        var hasPIN: [EpisodeAirScope: Bool?] = [:]
        /// Hide Episode Titles Too.
        var hidesNames = false
    }

    /// Uses the real clock and calendar, as the app does, so these episodes
    /// air a day from now.
    private func makeAlerts(center: FakeEpisodeAirCenter, session: Session, defaults: UserDefaults) -> EpisodeAirNotifications {
        EpisodeAirNotifications(
            center: center, defaults: defaults,
            scope: { session.scope },
            episodes: { session.scope.flatMap { session.episodes[$0] } },
            refreshCalendar: { session.calendarRefreshes += 1 },
            now: { session.now },
            isPrivate: { session.hasPIN[$0] ?? false },
            privateScopes: { session.hasPIN.filter { $0.value == true }.map(\.key) },
            hidesEpisodeNames: { session.hidesNames }
        )
    }

    private func freshDefaults() -> UserDefaults {
        let name = "EpisodeAirNotificationTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    func testLegacyPreferenceAndIndependentAvailabilityChoices() async {
        let defaults = freshDefaults()
        defaults.set(true, forKey: scope.preferenceKey)
        let session = Session()
        session.scope = scope
        let alerts = makeAlerts(center: FakeEpisodeAirCenter(foreign: []), session: session, defaults: defaults)
        await alerts.sessionChanged(isAuthenticated: true)
        XCTAssertEqual(alerts.mode, .air)
        XCTAssertFalse(alerts.requestsEnabled)
        await alerts.setMode(.both)
        await alerts.setRequests(true)
        XCTAssertEqual(alerts.mode, .both)
        await alerts.setMode(.available)
        XCTAssertFalse(defaults.bool(forKey: scope.preferenceKey))
        XCTAssertTrue(alerts.requestsEnabled)
        defaults.set(Data([1]), forKey: scope.episodeStateKey)
        await alerts.setMode(.off)
        XCTAssertNil(defaults.data(forKey: scope.episodeStateKey))
        XCTAssertTrue(alerts.requestsEnabled)
        session.scope = EpisodeAirScope(serverID: "other", profileID: scope.profileID)
        await alerts.sessionChanged(isAuthenticated: true)
        XCTAssertFalse(alerts.requestsEnabled)
        XCTAssertEqual(alerts.mode, .off)
    }

    func testSeasonDropUsesOneRouteToTheFirstEpisode() {
        let first = AvailabilityHit(contentID: "one", seriesID: "series", season: 1, episode: 1)
        let next = AvailabilityHit(contentID: "two", seriesID: "series", season: 1, episode: 2)
        XCTAssertEqual(AvailabilityHit.groups([next, first, next]), [[first, next]])
    }

    func testEachProfileHasItsOwnSwitchAndAlerts() async {
        let center = FakeEpisodeAirCenter(foreign: ["downloads-monitoring-1"])
        let other = EpisodeAirScope(serverID: "server-b", profileID: "profile-9")
        let session = Session()
        session.scope = scope
        session.episodes = [
            scope: [episode("mine", day: 1, at: Date().addingTimeInterval(86_400))],
            other: [episode("theirs", day: 1, at: Date().addingTimeInterval(86_400))],
        ]
        let alerts = makeAlerts(center: center, session: session, defaults: freshDefaults())

        await alerts.sessionChanged(isAuthenticated: true)
        XCTAssertFalse(alerts.isOn)
        let none = await center.ourTitles()
        XCTAssertEqual(none, [])

        await alerts.setEnabled(true)
        XCTAssertTrue(alerts.isOn)
        let mine = await center.ourTitles()
        XCTAssertEqual(mine, ["mine"])
        XCTAssertEqual(session.calendarRefreshes, 1)

        // Another server and profile, whose switch is off.
        session.scope = other
        await alerts.sessionChanged(isAuthenticated: true)
        XCTAssertFalse(alerts.isOn)
        let afterSwitch = await center.ourTitles()
        XCTAssertEqual(afterSwitch, [])

        // Back again: its own switch is still on.
        session.scope = scope
        await alerts.sessionChanged(isAuthenticated: true)
        XCTAssertTrue(alerts.isOn)
        let restored = await center.ourTitles()
        XCTAssertEqual(restored, ["mine"])

        let foreign = await center.foreignIdentifiers()
        XCTAssertEqual(foreign, ["downloads-monitoring-1"])
    }

    func testTurningOffAndSigningOutRemoveOurAlerts() async {
        let center = FakeEpisodeAirCenter(foreign: ["download-finished-42"])
        let session = Session()
        session.scope = scope
        session.episodes = [scope: [episode("mine", day: 1, at: Date().addingTimeInterval(86_400))]]
        let alerts = makeAlerts(center: center, session: session, defaults: freshDefaults())
        await alerts.sessionChanged(isAuthenticated: true)
        await alerts.setEnabled(true)
        let scheduled = await center.ourTitles()
        XCTAssertEqual(scheduled, ["mine"])

        await alerts.setEnabled(false)
        let afterOff = await center.ourTitles()
        XCTAssertEqual(afterOff, [])

        await alerts.setEnabled(true)
        await alerts.sessionChanged(isAuthenticated: false)
        XCTAssertFalse(alerts.isOn)
        let afterSignOut = await center.ourTitles()
        XCTAssertEqual(afterSignOut, [])
        let foreign = await center.foreignIdentifiers()
        XCTAssertEqual(foreign, ["download-finished-42"])
    }

    func testDeniedPermissionLeavesTheSwitchOff() async {
        let center = FakeEpisodeAirCenter(status: .denied)
        let session = Session()
        session.scope = scope
        session.episodes = [scope: [episode("mine", day: 1, at: Date().addingTimeInterval(86_400))]]
        let defaults = freshDefaults()
        let alerts = makeAlerts(center: center, session: session, defaults: defaults)
        await alerts.sessionChanged(isAuthenticated: true)

        await alerts.setEnabled(true)
        XCTAssertFalse(alerts.isOn)
        XCTAssertTrue(alerts.notificationsDenied)
        XCTAssertFalse(defaults.bool(forKey: scope.preferenceKey))
        let titles = await center.ourTitles()
        XCTAssertEqual(titles, [])
    }

    func testPermissionPromptShowsRequestedChoiceAndDenialDoesNotOptIn() async {
        for mode in [EpisodeAlertMode.available, .both] {
            let center = FakeEpisodeAirCenter(status: .notDetermined)
            let session = Session()
            session.scope = scope
            let defaults = freshDefaults()
            let alerts = makeAlerts(center: center, session: session, defaults: defaults)
            await alerts.sessionChanged(isAuthenticated: true)
            await center.onRequest {
                XCTAssertEqual(alerts.mode, mode)
                return .denied
            }
            await alerts.setMode(mode)
            XCTAssertEqual(alerts.mode, .off)
            XCTAssertTrue(alerts.notificationsDenied)
            XCTAssertFalse(defaults.bool(forKey: scope.preferenceKey))
            XCTAssertFalse(defaults.bool(forKey: scope.availableKey))
        }
        let center = FakeEpisodeAirCenter(status: .notDetermined)
        let session = Session()
        session.scope = scope
        let defaults = freshDefaults()
        let alerts = makeAlerts(center: center, session: session, defaults: defaults)
        await alerts.sessionChanged(isAuthenticated: true)
        await center.onRequest {
            XCTAssertTrue(alerts.requestsEnabled)
            return .denied
        }
        await alerts.setRequests(true)
        XCTAssertFalse(alerts.requestsEnabled)
        XCTAssertTrue(alerts.notificationsDenied)
        XCTAssertFalse(defaults.bool(forKey: scope.requestsKey))
    }

    func testRevocationShowsBothChoicesAndRestoringPermissionKeepsHistory() async {
        let center = FakeEpisodeAirCenter(foreign: ["download-completed-1"])
        let session = Session()
        session.scope = scope
        session.episodes = [scope: [episode("mine", day: 1, at: Date().addingTimeInterval(86_400))]]
        let defaults = freshDefaults()
        let alerts = makeAlerts(center: center, session: session, defaults: defaults)
        await alerts.sessionChanged(isAuthenticated: true)
        await alerts.setMode(.both)
        await alerts.setRequests(true)
        defaults.set(Data([1]), forKey: scope.episodeStateKey)
        defaults.set(Data([2]), forKey: scope.requestStateKey)

        await center.setStatus(.denied)
        await alerts.appBecameActive()
        XCTAssertEqual(alerts.mode, .both)
        XCTAssertTrue(alerts.requestsEnabled)
        let scheduled = await center.ourTitles()
        XCTAssertTrue(scheduled.isEmpty)
        let foreign = await center.foreignIdentifiers()
        XCTAssertEqual(foreign, ["download-completed-1"])
        await alerts.setMode(.available)
        await alerts.setRequests(true)
        XCTAssertEqual(alerts.mode, .both)
        XCTAssertTrue(alerts.requestsEnabled)
        XCTAssertEqual(defaults.data(forKey: scope.episodeStateKey), Data([1]))
        XCTAssertEqual(defaults.data(forKey: scope.requestStateKey), Data([2]))

        await center.setStatus(.authorized)
        await alerts.appBecameActive()
        XCTAssertEqual(alerts.mode, .both)
        XCTAssertTrue(alerts.requestsEnabled)
        let restored = await center.ourTitles()
        XCTAssertEqual(restored, ["mine"])
        await center.setStatus(.denied)
        await alerts.appBecameActive()
        await alerts.setMode(.off)
        await alerts.setRequests(false)
        XCTAssertEqual(alerts.mode, .off)
        XCTAssertFalse(alerts.requestsEnabled)
    }

    func testPermissionAnswerCannotEnableAlertsOnAnotherProfile() async {
        let center = FakeEpisodeAirCenter(status: .notDetermined)
        let session = Session()
        session.scope = scope
        let defaults = freshDefaults()
        let alerts = makeAlerts(center: center, session: session, defaults: defaults)
        await alerts.sessionChanged(isAuthenticated: true)
        let other = EpisodeAirScope(serverID: scope.serverID, profileID: "other")
        let switchProfile: @MainActor @Sendable () async -> UNAuthorizationStatus = {
            session.scope = other
            await alerts.sessionChanged(isAuthenticated: true)
            return .authorized
        }
        await center.onRequest(switchProfile)
        await alerts.setMode(.both)
        XCTAssertEqual(alerts.mode, .off)
        XCTAssertFalse(defaults.bool(forKey: scope.availableKey))
        XCTAssertFalse(defaults.bool(forKey: other.availableKey))
        session.scope = scope
        await alerts.sessionChanged(isAuthenticated: true)
        await center.onRequest(switchProfile)
        await alerts.setRequests(true)
        XCTAssertFalse(alerts.requestsEnabled)
        XCTAssertFalse(defaults.bool(forKey: scope.requestsKey))
        XCTAssertFalse(defaults.bool(forKey: other.requestsKey))
    }

    func testAListStillFromTheLastProfileSchedulesNothing() async {
        let center = FakeEpisodeAirCenter()
        let session = Session()
        session.scope = scope
        let defaults = freshDefaults()
        defaults.set(true, forKey: scope.preferenceKey)
        // `nil` stands for the Calendar not having loaded this profile yet.
        let alerts = makeAlerts(center: center, session: session, defaults: defaults)
        await alerts.sessionChanged(isAuthenticated: true)
        XCTAssertTrue(alerts.isOn)
        let titles = await center.ourTitles()
        XCTAssertEqual(titles, [])
    }

    func testACalendarNotYetCaughtUpKeepsThisProfilesAlertsAndRefreshesAtOnce() async {
        let center = FakeEpisodeAirCenter(foreign: ["download-finished-7"])
        let session = Session()
        session.scope = scope
        session.episodes = [scope: [episode("mine", day: 1, at: Date().addingTimeInterval(86_400))]]
        let alerts = makeAlerts(center: center, session: session, defaults: freshDefaults())
        await alerts.sessionChanged(isAuthenticated: true)
        await alerts.setEnabled(true)
        let scheduled = await center.ourTitles()
        XCTAssertEqual(scheduled, ["mine"])
        let refreshes = session.calendarRefreshes

        // The same profile, but the Calendar's context moved (a TMDb revision
        // or synced preference change), so its list isn't current yet.
        session.episodes = [:]
        await alerts.appBecameActive()
        let kept = await center.ourTitles()
        XCTAssertEqual(kept, ["mine"])
        // Not held back by the 30-minute limit.
        XCTAssertEqual(session.calendarRefreshes, refreshes + 1)
        let foreign = await center.foreignIdentifiers()
        XCTAssertEqual(foreign, ["download-finished-7"])
    }

    func testASessionChangeClearsOtherProfilesDeliveredAlerts() async {
        let center = FakeEpisodeAirCenter()
        let session = Session()
        session.scope = scope
        let alerts = makeAlerts(center: center, session: session, defaults: freshDefaults())
        await alerts.sessionChanged(isAuthenticated: true)
        await alerts.sessionChanged(isAuthenticated: false)
        let removals = await center.deliveredRemovals
        XCTAssertEqual(removals, [scope.identifierComponent, nil])
    }

    func testAnEpisodeAlreadyAnnouncedIsntAnnouncedAgainAtItsNewTime() {
        let now = Date()
        let calendar = Calendar.current
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
        let listed = UpcomingEpisode(seriesContentId: "show", seriesTitle: "Show", posterUrl: nil, posterThumbhash: nil,
                                     season: 2, number: 3, name: nil, day: tomorrow,
                                     airsAt: tomorrow.addingTimeInterval(20 * 3600), source: .watchlist)
        let first = EpisodeAirNotifications.plan([listed], scope: scope, now: now, calendar: calendar)
        XCTAssertEqual(first.count, 1)
        let keys = Set(first.flatMap(\.episodeKeys))
        XCTAssertEqual(keys, [EpisodeAirNotifications.episodeKey(listed)!])
        let announced = Dictionary(uniqueKeysWithValues: keys.map { ($0, first[0].fireDate) })
        XCTAssertTrue(EpisodeAirNotifications.plan([listed], scope: scope, now: now, calendar: calendar, announced: announced).isEmpty)
        // Postponed by a week, it's a new airing and is announced.
        let postponed = UpcomingEpisode(seriesContentId: "show", seriesTitle: "Show", posterUrl: nil, posterThumbhash: nil,
                                        season: 2, number: 3, name: nil, day: tomorrow.addingTimeInterval(7 * 86_400),
                                        airsAt: nil, source: .watchlist)
        let later = EpisodeAirNotifications.plan([postponed], scope: scope, now: now, calendar: calendar, announced: announced)
        XCTAssertEqual(later.count, 1)
        XCTAssertFalse(later[0].isExactTime, "A day-only alert floats at 9:00 local")
        XCTAssertTrue(first[0].isExactTime)
    }

    func testAnAlertSwipedAwayIsntRepeatedWhenTheEpisodesTimeChanges() async {
        let center = FakeEpisodeAirCenter()
        let session = Session()
        session.scope = scope
        let calendar = Calendar.current
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: session.now))!
        func listed(at hour: Int) -> UpcomingEpisode {
            UpcomingEpisode(seriesContentId: "show", seriesTitle: "Show", posterUrl: nil, posterThumbhash: nil,
                            season: 1, number: 4, name: nil, day: tomorrow,
                            airsAt: tomorrow.addingTimeInterval(TimeInterval(hour) * 3600), source: .watchlist)
        }
        session.episodes = [scope: [listed(at: 9)]]
        let defaults = freshDefaults()
        let alerts = makeAlerts(center: center, session: session, defaults: defaults)
        await alerts.sessionChanged(isAuthenticated: true)
        await alerts.setEnabled(true)
        let scheduled = await center.ourTitles()
        XCTAssertEqual(scheduled, ["Show"])

        // The 9:00 alert fired and was swiped away; then the episode moved to 20:00.
        session.now = tomorrow.addingTimeInterval(10 * 3600)
        session.episodes = [scope: [listed(at: 20)]]
        await alerts.reschedule().value
        let afterMove = await center.ourTitles()
        XCTAssertEqual(afterMove, [], "Already announced, so not announced again")
        XCTAssertNotNil(defaults.dictionary(forKey: scope.announcedKey))
    }

    func testAProfileWithAPINGetsAlertsThatDontNameTheShow() {
        let now = Date()
        let calendar = Calendar.current
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
        func listed(_ number: Int) -> UpcomingEpisode {
            UpcomingEpisode(seriesContentId: "secret-show", seriesTitle: "Secret Show", posterUrl: nil, posterThumbhash: nil,
                            season: 1, number: number, name: "Private Episode", day: tomorrow,
                            airsAt: tomorrow.addingTimeInterval(20 * 3600), source: .watchlist)
        }
        let open = EpisodeAirNotifications.plan([listed(1)], scope: scope, now: now, calendar: calendar)
        let locked = EpisodeAirNotifications.plan([listed(1)], scope: scope, now: now, calendar: calendar, isPrivate: true)
        XCTAssertEqual(open.first?.title, "Secret Show")
        let alert = try? XCTUnwrap(locked.first)
        XCTAssertFalse(alert?.title.contains("Secret Show") ?? true)
        XCTAssertFalse(alert?.body.contains("Private Episode") ?? true)
        XCTAssertEqual(alert?.body, EpisodeAirNotifications.privateBody(count: 1))
        XCTAssertEqual(alert?.link, open.first?.link, "Tapping it still opens the series once the profile is unlocked")
        XCTAssertNotEqual(alert?.fingerprint, open.first?.fingerprint, "Adding or removing a PIN replaces pending alerts")
        let drop = EpisodeAirNotifications.plan([listed(1), listed(2)], scope: scope, now: now, calendar: calendar, isPrivate: true)
        XCTAssertEqual(drop.first?.body, EpisodeAirNotifications.privateBody(count: 2))
        XCTAssertFalse(drop.first?.body.contains("Season") ?? true)
    }

    // MARK: A PIN set after alerts were scheduled

    func testANewPINHidesScheduledAndShownTitlesWithNoCalendarLoaded() async {
        let center = FakeEpisodeAirCenter(foreign: ["download-completed-1"])
        let session = Session()
        session.scope = scope
        let airing = [scope: [episode("mine", day: 1, at: Date().addingTimeInterval(86_400))]]
        session.episodes = airing
        let alerts = makeAlerts(center: center, session: session, defaults: freshDefaults())
        await alerts.sessionChanged(isAuthenticated: true)
        await alerts.setEnabled(true)
        let other = EpisodeAirScope(serverID: "server-b", profileID: "profile-9")
        await center.show(shown("shown", for: scope))
        await center.show(shown("theirs", for: other))
        await center.show(shown(EpisodeAirNotifications.privateTitle, for: scope,
                                body: EpisodeAirNotifications.privateBody(count: 1)))

        // No PIN: nothing changes.
        await alerts.profilePINsMayHaveChanged().value
        let before = await center.ourTitles()
        XCTAssertEqual(before, ["mine"])

        session.episodes = [:]
        session.hasPIN = [scope: true]
        await alerts.profilePINsMayHaveChanged().value
        let pending = await center.ourAlerts()
        XCTAssertEqual(pending.map(\.title), [EpisodeAirNotifications.privateTitle])
        XCTAssertEqual(pending.map(\.body), [EpisodeAirNotifications.privateBody(count: 1)])
        XCTAssertEqual(pending.map(\.link), ["vivid://item/mine"])
        let left = await center.shownTitles()
        XCTAssertEqual(left, [EpisodeAirNotifications.privateTitle, "theirs"].sorted())
        let foreign = await center.foreignIdentifiers()
        XCTAssertEqual(foreign, ["download-completed-1"])

        // The Calendar catches up: the same text, so nothing is scheduled again.
        let added = await center.addCount
        session.episodes = airing
        await alerts.reschedule().value
        let addedAfter = await center.addCount
        XCTAssertEqual(addedAfter, added)

        // Planning again without the PIN brings the name back.
        session.hasPIN = [:]
        await alerts.reschedule().value
        let restored = await center.ourTitles()
        XCTAssertEqual(restored, ["mine"])
    }

    /// A PIN can arrive through iCloud while the profile picker is up or
    /// before the launch check, when nobody counts as signed in.
    func testANewPINBeforeSignInKeepsTheAlertsAndOnlyHidesTheirTitles() async {
        let center = FakeEpisodeAirCenter()
        let session = Session()
        session.hasPIN = [scope: true]
        let mine = shown("mine", for: scope)
        let theirs = shown("theirs", for: EpisodeAirScope(serverID: "server-b", profileID: "profile-9"))
        await center.add(mine)
        await center.add(theirs)
        let alerts = makeAlerts(center: center, session: session, defaults: freshDefaults())
        await alerts.profilePINsMayHaveChanged().value
        let titles = await center.ourTitles()
        XCTAssertEqual(titles, [EpisodeAirNotifications.privateTitle, "theirs"].sorted())
    }

    func testAPINThatCantBeReadPlansPlainAlertsAndRemovesNothing() async {
        let center = FakeEpisodeAirCenter()
        let session = Session()
        session.scope = scope
        session.episodes = [scope: [episode("mine", day: 1, at: Date().addingTimeInterval(86_400))]]
        session.hasPIN = [scope: nil]
        await center.show(shown("shown", for: scope))
        let alerts = makeAlerts(center: center, session: session, defaults: freshDefaults())
        await alerts.sessionChanged(isAuthenticated: true)
        await alerts.setEnabled(true)
        await alerts.profilePINsMayHaveChanged().value
        let pending = await center.ourTitles()
        XCTAssertEqual(pending, [EpisodeAirNotifications.privateTitle])
        let left = await center.shownTitles()
        XCTAssertEqual(left, ["shown"])
    }

    func testHidingTitlesKeepsTheRequestsTimeLinkAndEpisodes() throws {
        let content = UNMutableNotificationContent()
        content.title = "Secret Show"
        content.body = "2 new episodes of Season 1"
        content.threadIdentifier = "thread"
        content.userInfo = [
            NotificationDeepLinkCoordinator.urlUserInfoKey: "vivid://item/secret",
            EpisodeAirNotifications.fingerprintKey: "old",
            EpisodeAirNotifications.episodesKey: ["a:1:1", "a:1:2"],
        ]
        let trigger = UNCalendarNotificationTrigger(dateMatching: DateComponents(year: 2030, month: 1, day: 2, hour: 9), repeats: false)
        let identifier = EpisodeAirNotifications.identifier(scope: scope, seriesContentId: "secret", fireDate: now)
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
        let download = UNNotificationRequest(identifier: "download-completed-1", content: content, trigger: nil)

        let hidden = EpisodeAirNotifications.hidingTitles(in: [request, download], ofScopes: [scope.identifierComponent])
        XCTAssertEqual(hidden.map(\.identifier), [identifier])
        let result = try XCTUnwrap(hidden.first)
        XCTAssertEqual(result.content.title, EpisodeAirNotifications.privateTitle)
        XCTAssertEqual(result.content.body, EpisodeAirNotifications.privateBody(count: 2))
        XCTAssertEqual(result.content.threadIdentifier, "thread")
        XCTAssertEqual(result.content.userInfo[NotificationDeepLinkCoordinator.urlUserInfoKey] as? String, "vivid://item/secret")
        XCTAssertEqual(result.content.userInfo[EpisodeAirNotifications.episodesKey] as? [String], ["a:1:1", "a:1:2"])
        XCTAssertEqual((result.trigger as? UNCalendarNotificationTrigger)?.dateComponents, trigger.dateComponents)
        XCTAssertTrue(EpisodeAirNotifications.hidingTitles(in: hidden, ofScopes: [scope.identifierComponent]).isEmpty)
        XCTAssertTrue(EpisodeAirNotifications.hidingTitles(in: [request], ofScopes: ["another"]).isEmpty)
    }

    private struct Rejected: Error {}

    nonisolated func testAReplacementIOSRejectsRemovesOnlyThatAlert() async {
        let secret = Self.request("vivid.episodeAir.mine.a.1", title: "Secret Show", body: "New episode: S1 · E1")
        let accepted = Self.request("vivid.episodeAir.mine.b.1", title: "Other Secret", body: "New episode: S1 · E1")
        let theirs = Self.request("vivid.episodeAir.theirs.a.1", title: "Their Show", body: "New episode: S1 · E1")
        let download = Self.request("download-completed-1", title: "", body: "Secret Show is ready to watch offline")
        var pending = Dictionary(uniqueKeysWithValues: [secret, accepted, theirs, download].map { ($0.identifier, $0.content.title) })
        await EpisodeAirNotifications.replaceTitled(
            in: [secret, accepted, theirs, download], ofScopes: ["mine"],
            add: { request in
                if request.identifier == secret.identifier { throw Rejected() }
                pending[request.identifier] = request.content.title
            },
            remove: { pending[$0] = nil }
        )
        XCTAssertEqual(pending, [
            accepted.identifier: EpisodeAirNotifications.privateTitle,
            theirs.identifier: "Their Show",
            download.identifier: "",
        ])
    }

    func testASeriesCalledNewEpisodeStillLosesItsEpisodeName() {
        let title = EpisodeAirNotifications.privateTitle
        let named = Self.request("vivid.episodeAir.mine.a.1", title: title, body: "New episode: S1 · E2 · Private Name")
        let hidden = EpisodeAirNotifications.hidingTitles(in: [named], ofScopes: ["mine"])
        XCTAssertEqual(hidden.map(\.content.body), [EpisodeAirNotifications.privateBody(count: 1)])
        // Alerts that are already plain, one or several episodes, are left alone.
        let plain = [1, 3, 12].map {
            Self.request("vivid.episodeAir.mine.b.\($0)", title: title, body: EpisodeAirNotifications.privateBody(count: $0))
        }
        XCTAssertTrue(EpisodeAirNotifications.titled(plain, ofScopes: ["mine"]).isEmpty)
    }

    // MARK: Hide Episode Titles Too

    /// Turning the switch on and off changes what's already scheduled, with
    /// the same requests at the same times throughout.
    func testHidingEpisodeTitlesRewritesScheduledAlertsInPlace() async {
        let center = FakeEpisodeAirCenter(foreign: ["download-finished-7"])
        let session = Session()
        session.scope = scope
        let soon = Date().addingTimeInterval(86_400)
        session.episodes = [scope: [
            episode("one", number: 5, name: "The Long Way Home", day: 1, at: soon),
            episode("drop", season: 2, number: 1, name: "Pilot", day: 1, at: soon),
            episode("drop", season: 2, number: 2, name: "Second", day: 1, at: soon),
        ]]
        let alerts = makeAlerts(center: center, session: session, defaults: freshDefaults())
        await alerts.sessionChanged(isAuthenticated: true)
        await alerts.setEnabled(true)
        func scheduled() async -> [String: EpisodeAirAlert] {
            Dictionary(uniqueKeysWithValues: await center.ourAlerts().map { ($0.title, $0) })
        }
        let named = await scheduled()
        XCTAssertEqual(named["one"]?.body, "New episode: S1 · E5 · The Long Way Home")

        session.hidesNames = true
        await alerts.titleHidingMayHaveChanged()
        let hidden = await scheduled()
        XCTAssertEqual(hidden["one"]?.body, "New episode: S1 · E5")
        XCTAssertEqual(hidden["drop"], named["drop"], "an alert for several episodes never named them")
        for title in ["one", "drop"] {
            XCTAssertEqual(hidden[title]?.identifier, named[title]?.identifier)
            XCTAssertEqual(hidden[title]?.fireDate, named[title]?.fireDate)
            XCTAssertEqual(hidden[title]?.link, named[title]?.link)
        }
        XCTAssertEqual(hidden.count, 2)

        // Asked again with nothing changed, nothing is scheduled again.
        let added = await center.addCount
        await alerts.titleHidingMayHaveChanged()
        let addedAfter = await center.addCount
        XCTAssertEqual(addedAfter, added)

        session.hidesNames = false
        await alerts.titleHidingMayHaveChanged()
        let restored = await scheduled()
        XCTAssertEqual(restored, named)
        let foreign = await center.foreignIdentifiers()
        XCTAssertEqual(foreign, ["download-finished-7"])
    }

    /// The names go even while the Calendar has no list for this profile, the
    /// alert stays scheduled, and the list's return doesn't add it again.
    func testHidingEpisodeTitlesWorksBeforeTheCalendarHasLoaded() async {
        let center = FakeEpisodeAirCenter()
        let session = Session()
        session.scope = scope
        let airing = [scope: [episode("mine", number: 3, name: "Pilot", day: 1, at: Date().addingTimeInterval(86_400))]]
        session.episodes = airing
        let alerts = makeAlerts(center: center, session: session, defaults: freshDefaults())
        await alerts.sessionChanged(isAuthenticated: true)
        await alerts.setEnabled(true)
        let before = await center.ourAlerts()

        session.episodes = [:]
        session.hidesNames = true
        let refreshes = session.calendarRefreshes
        await alerts.titleHidingMayHaveChanged()
        let pending = await center.ourAlerts()
        XCTAssertEqual(pending.map(\.body), ["New episode: S1 · E3"])
        XCTAssertEqual(pending.map(\.title), ["mine"])
        XCTAssertEqual(pending.map(\.identifier), before.map(\.identifier))
        XCTAssertEqual(pending.map(\.fireDate), before.map(\.fireDate))
        XCTAssertEqual(session.calendarRefreshes, refreshes + 1)

        let added = await center.addCount
        session.episodes = airing
        await alerts.reschedule().value
        let addedAfter = await center.addCount
        XCTAssertEqual(addedAfter, added)
    }

    /// A profile switch while an alert is being planned doesn't bring back
    /// the names the profile it's for hides.
    func testTitleHidingStaysWithTheProfileBeingPlannedFor() async {
        let center = FakeEpisodeAirCenter()
        let session = Session()
        session.scope = scope
        session.hidesNames = true
        session.episodes = [scope: [episode("mine", number: 3, name: "Pilot", day: 1, at: Date().addingTimeInterval(86_400))]]
        let alerts = makeAlerts(center: center, session: session, defaults: freshDefaults())
        await alerts.sessionChanged(isAuthenticated: true)
        await alerts.setEnabled(true)
        await center.onReadingDelivered {
            session.scope = EpisodeAirScope(serverID: "server-a", profileID: "profile-2")
            session.hidesNames = false
        }
        await alerts.reschedule().value
        XCTAssertFalse(session.hidesNames, "the profile didn't change while planning")
        let bodies = await center.ourAlerts().map(\.body)
        XCTAssertEqual(bodies, ["New episode: S1 · E3"])
    }

    /// Only this profile's own alerts lose a name, a profile with a PIN keeps
    /// its plain wording, and several episodes at once name none.
    func testOnlyAlertsThatNameAnEpisodeAreRewritten() {
        func request(_ identifier: String, body: String, episodes: [String]) -> UNNotificationRequest {
            let content = UNMutableNotificationContent()
            content.title = "Show"
            content.body = body
            content.userInfo = [EpisodeAirNotifications.episodesKey: episodes]
            return UNNotificationRequest(identifier: "vivid.episodeAir." + identifier, content: content, trigger: nil)
        }
        let requests = [
            request("mine.a.1", body: "New episode: S1 · E2 · Pilot", episodes: ["a:1:2"]),
            request("mine.b.1", body: "New episode: Special Day", episodes: []),
            request("mine.c.1", body: "New episode: S1 · E4", episodes: ["c:1:4"]),
            request("mine.d.1", body: "2 new episodes of Season 1", episodes: ["d:1:1", "d:1:2"]),
            // An episode with no number has no key.
            request("mine.f.1", body: "2 new episodes of Season 1", episodes: ["f:1:1"]),
            request("mine.g.1", body: "3 new episodes", episodes: []),
            request("other.a.1", body: "New episode: S1 · E2 · Pilot", episodes: ["a:1:2"]),
            Self.request("vivid.episodeAir.mine.e.1", title: EpisodeAirNotifications.privateTitle,
                         body: EpisodeAirNotifications.privateBody(count: 1)),
        ]
        let hidden = EpisodeAirNotifications.hidingEpisodeNames(in: requests, ofScope: "mine")
        XCTAssertEqual(hidden.map(\.identifier), ["vivid.episodeAir.mine.a.1", "vivid.episodeAir.mine.b.1"])
        XCTAssertEqual(hidden.map(\.content.body), ["New episode: S1 · E2", "New episode"])
        XCTAssertEqual(hidden.map(\.content.title), ["Show", "Show"])
    }

    nonisolated private static func request(_ identifier: String, title: String, body: String) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        return UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
    }

    private func shown(_ title: String, for scope: EpisodeAirScope, body: String = "New episode: S1 · E1") -> EpisodeAirAlert {
        EpisodeAirAlert(
            identifier: EpisodeAirNotifications.identifier(scope: scope, seriesContentId: title, fireDate: now),
            title: title, body: body, threadIdentifier: "", fireDate: now, link: "vivid://item/\(title)",
            episodeKeys: ["\(title):1:1"]
        )
    }

    func testIdentifiersOutsideAScopeLeaveItsOwnAndForeignOnesAlone() {
        let other = EpisodeAirScope(serverID: "server-b", profileID: "profile-9")
        let date = Date(timeIntervalSince1970: 2_000_000_000)
        let mine = EpisodeAirNotifications.identifier(scope: scope, seriesContentId: "a", fireDate: date)
        let theirs = EpisodeAirNotifications.identifier(scope: other, seriesContentId: "a", fireDate: date)
        let all = [mine, theirs, "download-finished-1"]
        XCTAssertEqual(EpisodeAirNotifications.identifiers(all, outside: scope.identifierComponent), [theirs])
        XCTAssertEqual(EpisodeAirNotifications.identifiers(all, outside: nil), [mine, theirs].sorted())
    }
}

/// Keeps requests in memory. Adding with an ID already pending replaces it,
/// as `UNUserNotificationCenter` does.
private actor FakeEpisodeAirCenter: EpisodeAirNotificationScheduling {
    private var ours: [String: EpisodeAirAlert] = [:]
    private var foreign: Set<String>
    private var status: UNAuthorizationStatus

    init(foreign: Set<String> = [], status: UNAuthorizationStatus = .authorized) {
        self.foreign = foreign
        self.status = status
    }

    func pendingRequests() -> [EpisodeAirPending] {
        ours.values.map { EpisodeAirPending(identifier: $0.identifier, fingerprint: $0.fingerprint) }
            + foreign.map { EpisodeAirPending(identifier: $0, fingerprint: nil) }
    }

    private(set) var addCount = 0
    private var delivered: [EpisodeAirAlert] = []

    func add(_ alert: EpisodeAirAlert) {
        addCount += 1
        ours[alert.identifier] = alert
    }

    func show(_ alert: EpisodeAirAlert) { delivered.append(alert) }
    func shownTitles() -> [String] { delivered.map(\.title).sorted() }
    func ourAlerts() -> [EpisodeAirAlert] { Array(ours.values) }

    /// The real rules, on requests made from the alerts held here.
    func hideTitles(ofScopes components: Set<String>) {
        for request in EpisodeAirNotifications.hidingTitles(in: ours.values.map(Self.request), ofScopes: components) {
            guard let old = ours[request.identifier] else { continue }
            ours[request.identifier] = EpisodeAirAlert(
                identifier: old.identifier, title: request.content.title, body: request.content.body,
                threadIdentifier: old.threadIdentifier, fireDate: old.fireDate, link: old.link, episodeKeys: old.episodeKeys
            )
        }
        let titled = Set(EpisodeAirNotifications.titled(delivered.map(Self.request), ofScopes: components).map(\.identifier))
        delivered.removeAll { titled.contains($0.identifier) }
    }

    func hideEpisodeNames(ofScope component: String) {
        for request in EpisodeAirNotifications.hidingEpisodeNames(in: ours.values.map(Self.request), ofScope: component) {
            guard let old = ours[request.identifier] else { continue }
            ours[request.identifier] = EpisodeAirAlert(
                identifier: old.identifier, title: request.content.title, body: request.content.body,
                threadIdentifier: old.threadIdentifier, fireDate: old.fireDate, link: old.link, episodeKeys: old.episodeKeys
            )
        }
    }

    private static func request(_ alert: EpisodeAirAlert) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.body = alert.body
        content.userInfo = [NotificationDeepLinkCoordinator.urlUserInfoKey: alert.link,
                            EpisodeAirNotifications.episodesKey: alert.episodeKeys]
        return UNNotificationRequest(identifier: alert.identifier, content: content, trigger: nil)
    }

    func removePendingRequests(withIdentifiers identifiers: [String]) {
        for identifier in identifiers {
            ours[identifier] = nil
            foreign.remove(identifier)
        }
    }

    private var readingDelivered: (@MainActor @Sendable () -> Void)?

    /// Runs `change` once, while the shown alerts are being read.
    func onReadingDelivered(_ change: @escaping @MainActor @Sendable () -> Void) { readingDelivered = change }

    func deliveredEpisodeKeys() async -> [String: Date] {
        if let change = readingDelivered {
            readingDelivered = nil
            await change()
        }
        return [:]
    }

    func removeDeliveredRequests(outside scopeComponent: String?) {
        deliveredRemovals.append(scopeComponent)
    }

    func authorizationStatus() -> UNAuthorizationStatus { status }
    private var prompt: (@MainActor @Sendable () async -> UNAuthorizationStatus)?

    func setStatus(_ status: UNAuthorizationStatus) { self.status = status }

    func onRequest(_ prompt: @escaping @MainActor @Sendable () async -> UNAuthorizationStatus) {
        self.prompt = prompt
    }

    func requestAuthorization() async -> UNAuthorizationStatus {
        if let prompt {
            self.prompt = nil
            status = await prompt()
        }
        return status
    }

    private(set) var deliveredRemovals: [String?] = []

    func ourTitles() -> [String] { ours.values.map(\.title).sorted() }
    func foreignIdentifiers() -> [String] { foreign.sorted() }
}
