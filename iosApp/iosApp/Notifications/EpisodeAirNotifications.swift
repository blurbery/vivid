#if os(iOS)
import CryptoKit
import Foundation
import Observation
import UserNotifications

/// The server and viewing profile that New Episode Alerts belong to. Each
/// one has its own switch, and only the active one's alerts are ever
/// scheduled.
struct EpisodeAirScope: Hashable, Sendable {
    let serverID: String
    let profileID: String

    /// The key `MobileProfilePreferenceKeys.key("vivid.calendar.newEpisodeAlerts")`
    /// gives for this server and profile. It stays on this device, because
    /// notification permission is per device.
    var preferenceKey: String {
        "vivid.calendar.newEpisodeAlerts.profile." + Data("\(serverID)|\(profileID)".utf8).base64EncodedString()
    }

    /// The episodes this profile's alerts have announced, and when, kept on
    /// this device.
    var announcedKey: String { "vivid.calendar.newEpisodeAlerts.announced." + identifierComponent }

    /// A short hash, so request identifiers name the profile without its IDs.
    var identifierComponent: String { EpisodeAirNotifications.shortHash("\(serverID)|\(profileID)") }
}

/// One planned local notification: a series' episode, or every episode of
/// it that comes out at the same moment.
struct EpisodeAirAlert: Hashable, Sendable {
    let identifier: String
    let title: String
    let body: String
    let threadIdentifier: String
    let fireDate: Date
    /// A `vivid://item/<series>` link to the series page.
    let link: String
    /// The numbered episodes it announces, so one already announced isn't
    /// announced again when its time changes.
    var episodeKeys: [String] = []
    /// False for 9:00 on a day-only date, which stays 9:00 local wherever
    /// the device is.
    var isExactTime = true

    /// Saved with the request, so a pending one whose text changed is replaced.
    var fingerprint: String { Self.fingerprint(title: title, body: body, link: link) }

    static func fingerprint(title: String, body: String, link: String) -> String {
        [title, body, link].joined(separator: "\n")
    }
}

/// A request already pending, as the diff needs it.
struct EpisodeAirPending: Hashable, Sendable {
    let identifier: String
    let fingerprint: String?
}

/// What a reschedule changes: our stale requests to remove, and new or
/// changed ones to add. Adding replaces a pending request with the same ID.
struct EpisodeAirDiff: Equatable, Sendable {
    var remove: [String]
    var add: [EpisodeAirAlert]
}

/// The parts of `UNUserNotificationCenter` New Episode Alerts use, so tests
/// can use a fake.
protocol EpisodeAirNotificationScheduling: Sendable {
    func pendingRequests() async -> [EpisodeAirPending]
    func add(_ alert: EpisodeAirAlert) async
    func removePendingRequests(withIdentifiers identifiers: [String]) async
    /// Clears our alerts already shown for any other profile, whose links
    /// would open a series this profile can't find.
    func removeDeliveredRequests(outside scopeComponent: String?) async
    /// Takes the series and episode names out of these profiles' alerts:
    /// pending ones become plain, and shown ones that name a series go.
    func hideTitles(ofScopes components: Set<String>) async
    /// Takes the episode's name, but not its series or number, out of this
    /// profile's pending alerts. Ones already shown stay as they are.
    func hideEpisodeNames(ofScope component: String) async
    /// The episodes our alerts already shown announced, with when.
    func deliveredEpisodeKeys() async -> [String: Date]
    func authorizationStatus() async -> UNAuthorizationStatus
    /// Asks for permission when nobody has been asked yet.
    func requestAuthorization() async -> UNAuthorizationStatus
}

struct SystemEpisodeAirNotificationCenter: EpisodeAirNotificationScheduling {
    func pendingRequests() async -> [EpisodeAirPending] {
        await UNUserNotificationCenter.current().pendingNotificationRequests().map {
            EpisodeAirPending(
                identifier: $0.identifier,
                fingerprint: $0.content.userInfo[EpisodeAirNotifications.fingerprintKey] as? String
            )
        }
    }

    func add(_ alert: EpisodeAirAlert) async {
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.body = alert.body
        content.sound = .default
        content.threadIdentifier = alert.threadIdentifier
        content.userInfo = [
            NotificationDeepLinkCoordinator.urlUserInfoKey: alert.link,
            EpisodeAirNotifications.fingerprintKey: alert.fingerprint,
            EpisodeAirNotifications.episodesKey: alert.episodeKeys,
        ]
        // An exact time keeps its time zone, so it fires at that moment
        // wherever the device is; a day-only alert stays 9:00 local.
        var units: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute, .second]
        if alert.isExactTime { units.insert(.timeZone) }
        let parts = Calendar.current.dateComponents(units, from: alert.fireDate)
        let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
        try? await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: alert.identifier, content: content, trigger: trigger)
        )
    }

    func removePendingRequests(withIdentifiers identifiers: [String]) async {
        guard !identifiers.isEmpty else { return }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    func deliveredEpisodeKeys() async -> [String: Date] {
        var keys: [String: Date] = [:]
        for notification in await UNUserNotificationCenter.current().deliveredNotifications()
        where notification.request.identifier.hasPrefix(EpisodeAirNotifications.identifierPrefix) {
            for key in notification.request.content.userInfo[EpisodeAirNotifications.episodesKey] as? [String] ?? [] {
                keys[key] = notification.date
            }
        }
        return keys
    }

    func hideTitles(ofScopes components: Set<String>) async {
        let center = UNUserNotificationCenter.current()
        await EpisodeAirNotifications.replaceTitled(
            in: await center.pendingNotificationRequests(), ofScopes: components,
            add: { try await center.add($0) },
            remove: { center.removePendingNotificationRequests(withIdentifiers: [$0]) }
        )
        // Last, so one that fired meanwhile goes too.
        let shown = EpisodeAirNotifications.titled(
            await center.deliveredNotifications().map(\.request), ofScopes: components
        ).map(\.identifier)
        guard !shown.isEmpty else { return }
        center.removeDeliveredNotifications(withIdentifiers: shown)
    }

    func hideEpisodeNames(ofScope component: String) async {
        let center = UNUserNotificationCenter.current()
        // Adding replaces the pending one with the same ID. One iOS won't
        // replace stays, so no alert is lost, and the next plan tries again.
        for request in EpisodeAirNotifications.hidingEpisodeNames(
            in: await center.pendingNotificationRequests(), ofScope: component
        ) {
            try? await center.add(request)
        }
    }

    func removeDeliveredRequests(outside scopeComponent: String?) async {
        let delivered = await UNUserNotificationCenter.current().deliveredNotifications().map(\.request.identifier)
        let stale = EpisodeAirNotifications.identifiers(delivered, outside: scopeComponent)
        guard !stale.isEmpty else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: stale)
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    func requestAuthorization() async -> UNAuthorizationStatus {
        await LocalNotificationAuthorization.requestStatus()
    }
}

/// Settings > General > Calendar > New Episode Alerts, on iPhone and iPad.
///
/// Turns the Calendar's Upcoming list into local notifications for the
/// active server and profile: an episode with a TVmaze time fires then, and
/// one with only a day fires at 9:00 that morning. Several episodes of a
/// series at the same moment, such as a season drop, become one alert.
/// Only the next 14 days are scheduled, at most 20 alerts, leaving room in
/// iOS's 64 pending requests for downloads.
///
/// Every change reschedules by diffing the pending requests whose IDs start
/// with `identifierPrefix`, so nothing is duplicated and requests that
/// aren't ours are never touched. Signing out, switching server or profile
/// and turning the switch off all remove our requests, and the next profile
/// gets its own if its switch is on. There's no background refresh: the list
/// is brought up to date when Vivid opens or comes back to the foreground.
@Observable @MainActor
final class EpisodeAirNotifications {
    static let shared: EpisodeAirNotifications = {
        let alerts = EpisodeAirNotifications(
            center: SystemEpisodeAirNotificationCenter(),
            defaults: .standard,
            scope: { EpisodeAirNotifications.activeScope() },
            episodes: { CalendarStore.shared.upcomingIsCurrent ? CalendarStore.shared.upcoming : nil },
            refreshCalendar: { await CalendarStore.shared.loadUpcoming() },
            now: { Date() },
            isPrivate: { ProfilePINCheck.current.hasPIN(serverID: $0.serverID, profileID: $0.profileID) },
            privateScopes: { ProfilePINCheck.current.profilesWithPIN },
            hidesEpisodeNames: { PlayerSettings.savedHidesEpisodeTitles(scopeID: PlayerSettings.currentScopeIdentifier) }
        )
        alerts.observeCalendar()
        return alerts
    }()

    /// Starts every request ID New Episode Alerts schedule. Downloads use
    /// their own IDs.
    nonisolated static let identifierPrefix = "vivid.episodeAir."
    nonisolated static let fingerprintKey = "vivid_episode_air"
    nonisolated static let episodesKey = "vivid_episode_air_episodes"
    nonisolated static let windowDays = 14
    nonisolated static let limit = 20
    /// When an episode with only a day fires, local time.
    nonisolated static let morningHour = 9
    /// Coming back to Vivid more often than this doesn't read the profile's
    /// series again.
    nonisolated static let refreshInterval: TimeInterval = 30 * 60

    // Keep the saved choices independent of system permission. A viewer can
    // disable saved alerts even while system delivery is blocked.
    private(set) var isEnabled = false
    private var availableEnabled = false
    private var savedRequests = false
    private var pendingMode: EpisodeAlertMode?
    private var requestingAlerts = false
    @ObservationIgnored private var requestChanges = 0

    var mode: EpisodeAlertMode {
        return pendingMode ?? EpisodeAlertMode(air: isEnabled, available: availableEnabled)
    }

    var requestsEnabled: Bool { requestingAlerts || savedRequests }

    func setRequests(_ enabled: Bool) async {
        guard let scope else { return }
        requestChanges += 1
        let change = requestChanges
        requestingAlerts = enabled
        if enabled {
            let status = await center.requestAuthorization()
            guard change == requestChanges else { return }
            requestingAlerts = false
            guard self.scope == scope else { return }
            authorization = status
            guard LocalNotificationAuthorization.allowsAlerts(status) else {
                updateAvailability(force: true)
                await reschedule().value
                return
            }
        }
        savedRequests = enabled
        defaults.set(enabled, forKey: scope.requestsKey)
        if !enabled {
            if defaults === UserDefaults.standard { AvailabilityNotifications.shared.pause() }
            defaults.removeObject(forKey: scope.requestStateKey)
        }
        updateAvailability(force: true)
    }

    private func updateAvailability(force: Bool) {
        guard defaults === UserDefaults.standard else { return }
        AvailabilityNotifications.shared.refresh(scope: scope, force: force)
    }
    private(set) var authorization: UNAuthorizationStatus = .notDetermined

    /// What the switch shows: off when notifications are off for Vivid.
    var isOn: Bool { isEnabled && authorization != .denied }
    var notificationsDenied: Bool { authorization == .denied }

    @ObservationIgnored private let center: any EpisodeAirNotificationScheduling
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let currentScope: @MainActor () -> EpisodeAirScope?
    /// `nil` while the Calendar still holds another profile's list.
    @ObservationIgnored private let currentEpisodes: @MainActor () -> [UpcomingEpisode]?
    @ObservationIgnored private let refreshCalendar: @MainActor () async -> Void
    @ObservationIgnored private let now: @MainActor () -> Date
    /// The profile has a PIN, so alerts don't name what it watches. Nil when
    /// that isn't known, which counts as one for new alerts.
    @ObservationIgnored private let isPrivate: @MainActor (EpisodeAirScope) -> Bool?
    /// Every profile known to have a PIN.
    @ObservationIgnored private let privateScopes: @MainActor () -> [EpisodeAirScope]
    /// Hide Episode Titles Too is on for the active profile.
    @ObservationIgnored private let hidesEpisodeNames: @MainActor () -> Bool
    @ObservationIgnored private var observesTitleHiding = false
    @ObservationIgnored private var isSignedIn = false
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var lastRefresh: (scope: EpisodeAirScope, at: Date)?
    /// Counts switch changes, so a newer one wins over an older one still
    /// waiting on the permission answer.
    @ObservationIgnored private var switchChanges = 0
    /// The profile the last reschedule was for.
    @ObservationIgnored private var lastAppliedScope: EpisodeAirScope?
    /// The profile signed in last, so a server switch that lands on the
    /// profile picker still removes the old server's alerts.
    @ObservationIgnored private var lastSignedInScope: EpisodeAirScope?

    init(
        center: any EpisodeAirNotificationScheduling,
        defaults: UserDefaults,
        scope: @escaping @MainActor () -> EpisodeAirScope?,
        episodes: @escaping @MainActor () -> [UpcomingEpisode]?,
        refreshCalendar: @escaping @MainActor () async -> Void,
        now: @escaping @MainActor () -> Date,
        isPrivate: @escaping @MainActor (EpisodeAirScope) -> Bool? = { _ in false },
        privateScopes: @escaping @MainActor () -> [EpisodeAirScope] = { [] },
        hidesEpisodeNames: @escaping @MainActor () -> Bool = { false }
    ) {
        self.center = center
        self.defaults = defaults
        self.currentScope = scope
        self.currentEpisodes = episodes
        self.refreshCalendar = refreshCalendar
        self.now = now
        self.isPrivate = isPrivate
        self.privateScopes = privateScopes
        self.hidesEpisodeNames = hidesEpisodeNames
    }

    static func activeScope() -> EpisodeAirScope? {
        guard let server = ServerRegistry.shared.activeServerId, !server.isEmpty,
              let profile = AuthService.shared.profileId, !profile.isEmpty else { return nil }
        return EpisodeAirScope(serverID: server, profileID: profile)
    }

    private var scope: EpisodeAirScope? { isSignedIn ? currentScope() : nil }

    // MARK: Session

    /// Sign-in, sign-out, or a server or profile switch: removes the last
    /// profile's alerts and schedules this one's when its switch is on.
    func sessionChanged(isAuthenticated: Bool) async {
        switchChanges += 1
        requestChanges += 1
        requestingAlerts = false
        pendingMode = nil
        isSignedIn = isAuthenticated
        if isAuthenticated, let scope = currentScope() {
            lastSignedInScope = scope
            // Not before a sign-in, so this never creates the player's
            // settings while there is no profile to read them for.
            if defaults === UserDefaults.standard, !observesTitleHiding {
                observesTitleHiding = true
                observeTitleHiding()
            }
        }
        lastRefresh = nil
        reloadPreference()
        updateAvailability(force: true)
        await center.removeDeliveredRequests(outside: scope?.identifierComponent)
        await reschedule().value
        await refreshCalendarIfDue()
    }

    /// The profile picker is up. The return lock on the same server keeps
    /// the alerts; another server's picker removes the old server's.
    func profilePickerShown(serverID: String?) async {
        guard let last = lastSignedInScope, last.serverID != serverID else { return }
        await sessionChanged(isAuthenticated: false)
    }

    /// Vivid came to the foreground: picks up a permission change made in
    /// the Settings app and brings the Calendar up to date.
    func appBecameActive() async {
        // Before the first sign-in check, `sessionChanged` does this.
        guard isSignedIn else { return }
        reloadPreference()
        await reschedule().value
        updateAvailability(force: false)
        await refreshCalendarIfDue()
    }

    /// Settings shows whether notifications are off for Vivid.
    func refreshAuthorization() async {
        authorization = await center.authorizationStatus()
    }

    func setEnabled(_ enabled: Bool) async {
        await setMode(enabled ? .air : .off)
    }

    func setMode(_ mode: EpisodeAlertMode) async {
        guard let scope else { return }
        switchChanges += 1
        let change = switchChanges
        pendingMode = mode == .off ? nil : mode
        if mode != .off {
            let status = await center.requestAuthorization()
            guard switchChanges == change else { return }
            pendingMode = nil
            guard self.scope == scope else { return }
            authorization = status
            guard LocalNotificationAuthorization.allowsAlerts(status) else {
                updateAvailability(force: true)
                await reschedule().value
                return
            }
        }
        if mode.air {
            defaults.set(true, forKey: scope.preferenceKey)
        } else {
            defaults.removeObject(forKey: scope.preferenceKey)
        }
        isEnabled = mode.air
        availableEnabled = mode.available
        defaults.set(availableEnabled, forKey: scope.availableKey)
        if !availableEnabled {
            if defaults === UserDefaults.standard { AvailabilityNotifications.shared.pause() }
            defaults.removeObject(forKey: scope.episodeStateKey)
        }
        updateAvailability(force: true)
        lastRefresh = nil
        await reschedule().value
        await refreshCalendarIfDue()
    }

    /// Forgets a deleted profile's switch.
    nonisolated static func removePreference(serverID: String, profileID: String) {
        let scope = EpisodeAirScope(serverID: serverID, profileID: profileID)
        UserDefaults.standard.removeObject(forKey: scope.preferenceKey)
        UserDefaults.standard.removeObject(forKey: scope.announcedKey)
        for key in [scope.availableKey, scope.requestsKey, scope.episodeStateKey, scope.requestStateKey] {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    private func announcedRecord(_ scope: EpisodeAirScope) -> [String: Date] {
        (defaults.dictionary(forKey: scope.announcedKey) as? [String: Double] ?? [:]).mapValues(Date.init(timeIntervalSince1970:))
    }

    private func saveAnnouncedRecord(_ record: [String: Date], scope: EpisodeAirScope) {
        if record.isEmpty {
            defaults.removeObject(forKey: scope.announcedKey)
        } else {
            defaults.set(record.mapValues(\.timeIntervalSince1970), forKey: scope.announcedKey)
        }
    }

    /// Announced episodes are kept for 30 days; ones not yet announced are
    /// replaced by what's scheduled now, so a removed alert isn't counted.
    nonisolated static func announced(_ record: [String: Date], planned: [EpisodeAirAlert], now: Date) -> [String: Date] {
        var kept = record.filter { $0.value <= now && now.timeIntervalSince($0.value) < 30 * 24 * 60 * 60 }
        for alert in planned {
            for key in alert.episodeKeys { kept[key] = alert.fireDate }
        }
        return kept
    }

    private func reloadPreference() {
        availableEnabled = scope.map { defaults.bool(forKey: $0.availableKey) } ?? false
        savedRequests = scope.map { defaults.bool(forKey: $0.requestsKey) } ?? false
        isEnabled = scope.map { defaults.bool(forKey: $0.preferenceKey) } ?? false
    }

    private func refreshCalendarIfDue() async {
        guard isEnabled, LocalNotificationAuthorization.allowsAlerts(authorization), let scope else { return }
        // A Calendar still holding another context's list (a cold launch, or
        // its TMDb context moved) is brought up to date at once.
        if let lastRefresh, lastRefresh.scope == scope, now().timeIntervalSince(lastRefresh.at) < Self.refreshInterval,
           currentEpisodes() != nil {
            return
        }
        lastRefresh = (scope, now())
        await refreshCalendar()
        await reschedule().value
    }

    // MARK: Scheduling

    /// Runs after any reschedule already on its way, so two never interleave.
    @discardableResult
    func reschedule() -> Task<Void, Never> {
        let previous = work
        let task = Task { [weak self] in
            await previous?.value
            await self?.apply()
        }
        work = task
        return task
    }

    /// A PIN may have been set, here, on another device or in Silo. Alerts
    /// already scheduled or shown for a profile with one stop naming what it
    /// watches. It needs neither the Calendar nor a signed-in profile, and
    /// only touches those profiles' alerts. Removing a PIN does nothing here:
    /// the names come back when the alerts are next planned.
    @discardableResult
    func profilePINsMayHaveChanged() -> Task<Void, Never> {
        let previous = work
        let task = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            let components = Set(self.privateScopes().map(\.identifierComponent))
            guard !components.isEmpty else { return }
            await self.center.hideTitles(ofScopes: components)
        }
        work = task
        return task
    }

    private func apply() async {
        let status = await center.authorizationStatus()
        authorization = status
        let pending = await center.pendingRequests()
        let diff: EpisodeAirDiff
        if let scope, defaults.bool(forKey: scope.preferenceKey), LocalNotificationAuthorization.allowsAlerts(status) {
            // Read with the scope, before anything waits: the profile can
            // change meanwhile, and the next one's choice isn't this one's.
            let hidesNames = hidesEpisodeNames()
            if let episodes = currentEpisodes() {
                let now = now()
                let record = announcedRecord(scope)
                // Shown alerts, and scheduled ones whose time has passed, even
                // if they were swiped away.
                let announced = record.filter { $0.value <= now }
                    .merging(await center.deliveredEpisodeKeys()) { _, delivered in delivered }
                let planned = Self.plan(episodes, scope: scope, now: now, calendar: .current, announced: announced,
                                        isPrivate: isPrivate(scope) != false, hidesEpisodeNames: hidesNames)
                saveAnnouncedRecord(Self.announced(record, planned: planned, now: now), scope: scope)
                diff = Self.diff(planned: planned, pending: pending)
            } else {
                // The Calendar hasn't loaded this profile's list yet, which
                // doesn't mean nothing is coming: keep this profile's alerts
                // and remove only other profiles'. Names to hide go now, as
                // the list may not load for a while.
                if hidesNames { await center.hideEpisodeNames(ofScope: scope.identifierComponent) }
                diff = EpisodeAirDiff(remove: Self.identifiers(pending.map(\.identifier), outside: scope.identifierComponent), add: [])
            }
        } else {
            if let scope { saveAnnouncedRecord(Self.announced(announcedRecord(scope), planned: [], now: now()), scope: scope) }
            diff = Self.diff(planned: [], pending: pending)
        }
        // Leaving a profile removes its alerts, so its record forgets the
        // ones that won't fire now.
        if let previous = lastAppliedScope, previous != scope {
            saveAnnouncedRecord(Self.announced(announcedRecord(previous), planned: [], now: now()), scope: previous)
        }
        lastAppliedScope = scope
        await center.removePendingRequests(withIdentifiers: diff.remove)
        for alert in diff.add { await center.add(alert) }
    }

    /// Reschedules whenever the Calendar's list changes, such as after a
    /// visit or a refresh.
    private func observeCalendar() {
        withObservationTracking {
            _ = CalendarStore.shared.upcoming
        } onChange: { [weak self] in
            // Called before the new value is stored, and only once.
            Task { @MainActor [weak self] in
                if let self, self.isSignedIn, self.isEnabled { self.reschedule() }
                self?.observeCalendar()
            }
        }
    }

    /// Hide Episode Titles Too may have changed. The alerts already scheduled
    /// are planned again: their IDs and times stay, so each one's text is
    /// replaced and none is added twice or lost.
    func titleHidingMayHaveChanged() async {
        guard isSignedIn, isEnabled else { return }
        await reschedule().value
        // Names can only come back from the Calendar's list.
        if currentEpisodes() == nil { await refreshCalendarIfDue() }
    }

    private func observeTitleHiding() {
        withObservationTracking {
            _ = PlayerSettings.shared.hidesEpisodeTitles
        } onChange: { [weak self] in
            // Called before the new value is stored, and only once.
            Task { @MainActor [weak self] in
                self?.observeTitleHiding()
                await self?.titleHidingMayHaveChanged()
            }
        }
    }

    // MARK: Planning

    /// The alerts for `episodes`: those firing after `now` and within
    /// `windowDays`, one per series and moment, soonest first, at most
    /// `limit`.
    nonisolated static func plan(
        _ episodes: [UpcomingEpisode], scope: EpisodeAirScope, now: Date, calendar: Calendar,
        windowDays: Int = EpisodeAirNotifications.windowDays, limit: Int = EpisodeAirNotifications.limit,
        announced: [String: Date] = [:], isPrivate: Bool = false, hidesEpisodeNames: Bool = false
    ) -> [EpisodeAirAlert] {
        guard limit > 0, let end = calendar.date(byAdding: .day, value: windowDays, to: now) else { return [] }
        struct Moment: Hashable {
            let seriesContentId: String
            let fireDate: Date
        }
        var groups: [Moment: [UpcomingEpisode]] = [:]
        var seen = Set<String>()
        for episode in episodes where seen.insert(episode.id).inserted {
            guard let fireDate = fireDate(for: episode, calendar: calendar), fireDate > now, fireDate <= end else { continue }
            // An episode an alert already announced around then, such as a
            // 9:00 alert before TVmaze gave its time, or the same alert seen
            // from another time zone, isn't announced again. One postponed
            // by days is.
            if let key = episodeKey(episode), let at = announced[key], abs(fireDate.timeIntervalSince(at)) < announcedSpan { continue }
            groups[Moment(seriesContentId: episode.seriesContentId, fireDate: fireDate), default: []].append(episode)
        }
        let moments = groups.keys.sorted { lhs, rhs in
            if lhs.fireDate != rhs.fireDate { return lhs.fireDate < rhs.fireDate }
            let lhsTitle = groups[lhs]?.first?.seriesTitle ?? "", rhsTitle = groups[rhs]?.first?.seriesTitle ?? ""
            if lhsTitle != rhsTitle { return lhsTitle.localizedStandardCompare(rhsTitle) == .orderedAscending }
            return lhs.seriesContentId < rhs.seriesContentId
        }
        return moments.prefix(limit).compactMap { moment in
            guard let episodes = groups[moment] else { return nil }
            return alert(for: episodes, seriesContentId: moment.seriesContentId, fireDate: moment.fireDate, scope: scope,
                         isPrivate: isPrivate, hidesEpisodeNames: hidesEpisodeNames)
        }
    }

    /// The exact time when there is one, otherwise 9:00 on the day.
    nonisolated static func fireDate(for episode: UpcomingEpisode, calendar: Calendar) -> Date? {
        if let airsAt = episode.airsAt { return airsAt }
        return calendar.date(bySettingHour: morningHour, minute: 0, second: 0, of: episode.day)
    }

    /// A numbered episode, the same whatever day or time it's listed at.
    nonisolated static func episodeKey(_ episode: UpcomingEpisode) -> String? {
        guard let season = episode.season, let number = episode.number else { return nil }
        return "\(shortHash(episode.seriesContentId)):\(season):\(number)"
    }

    /// How near an earlier announcement an episode's new time counts as the
    /// same airing: a changed time on the day, or a time-zone change.
    nonisolated static let announcedSpan: TimeInterval = 36 * 60 * 60

    /// The same series, profile and moment always give the same ID.
    nonisolated static func identifier(scope: EpisodeAirScope, seriesContentId: String, fireDate: Date) -> String {
        identifierPrefix + "\(scope.identifierComponent).\(shortHash(seriesContentId)).\(Int(fireDate.timeIntervalSince1970))"
    }

    nonisolated private static func alert(
        for episodes: [UpcomingEpisode], seriesContentId: String, fireDate: Date, scope: EpisodeAirScope,
        isPrivate: Bool, hidesEpisodeNames: Bool
    ) -> EpisodeAirAlert {
        let ordered = episodes.sorted {
            ($0.season ?? .max, $0.number ?? .max) < ($1.season ?? .max, $1.number ?? .max)
        }
        return EpisodeAirAlert(
            identifier: identifier(scope: scope, seriesContentId: seriesContentId, fireDate: fireDate),
            // A profile with a PIN gets a plain alert: no series or episode
            // names on the Lock Screen. It still opens the series once the
            // profile is unlocked.
            title: isPrivate ? privateTitle : ordered.first?.seriesTitle ?? "",
            body: isPrivate ? privateBody(count: ordered.count) : body(for: ordered, hidesEpisodeNames: hidesEpisodeNames),
            threadIdentifier: identifierPrefix + "\(scope.identifierComponent).\(shortHash(seriesContentId))",
            fireDate: fireDate,
            link: link(seriesContentId: seriesContentId),
            episodeKeys: ordered.compactMap(episodeKey),
            isExactTime: ordered.contains { $0.airsAt != nil }
        )
    }

    nonisolated static var privateTitle: String {
        String(localized: "New episode", comment: "New Episode Alerts: an alert that doesn't name the episode, for a profile with a PIN or an episode with no number or name")
    }

    /// Puts the plain text in place of these profiles' alerts that name a
    /// series. One iOS won't replace is removed, so its name never shows.
    nonisolated static func replaceTitled(
        in requests: [UNNotificationRequest], ofScopes components: Set<String>,
        add: (UNNotificationRequest) async throws -> Void, remove: (String) -> Void
    ) async {
        for request in hidingTitles(in: requests, ofScopes: components) {
            do {
                try await add(request)
            } catch {
                remove(request.identifier)
            }
        }
    }

    /// Whether an alert already has the text of a profile with a PIN. The
    /// title alone can't say: a series can be called "New episode". The count
    /// is read from the text, since episodes with no number have no key.
    nonisolated private static func isPlain(_ content: UNNotificationContent) -> Bool {
        guard content.title == privateTitle else { return false }
        let count = Int(content.body.compactMap(\.wholeNumberValue).map(String.init).joined()) ?? 1
        return content.body == privateBody(count: count)
    }

    /// The alerts of these profiles that name a series.
    nonisolated static func titled(_ requests: [UNNotificationRequest], ofScopes components: Set<String>) -> [UNNotificationRequest] {
        requests.filter { request in
            !isPlain(request.content)
                && components.contains { request.identifier.hasPrefix(identifierPrefix + $0 + ".") }
        }
    }

    /// Those alerts again with the plain text of a profile with a PIN. Each
    /// keeps its ID, time, link and episodes, and gets the fingerprint the
    /// next plan gives it, so that plan leaves it alone.
    nonisolated static func hidingTitles(
        in requests: [UNNotificationRequest], ofScopes components: Set<String>
    ) -> [UNNotificationRequest] {
        titled(requests, ofScopes: components).compactMap { request in
            let episodes = request.content.userInfo[episodesKey] as? [String] ?? []
            return replacingText(of: request, title: privateTitle, body: privateBody(count: episodes.count))
        }
    }

    /// The alerts of this profile that name an episode, again with only its
    /// number. An alert for several episodes names none of them, and can have
    /// fewer keys than episodes, as one with no number has none. The number
    /// comes from the episode's key, so one that has no number is left with
    /// "New episode" until the next plan.
    nonisolated static func hidingEpisodeNames(
        in requests: [UNNotificationRequest], ofScope component: String
    ) -> [UNNotificationRequest] {
        titled(requests, ofScopes: [component]).compactMap { request in
            let episodes = request.content.userInfo[episodesKey] as? [String] ?? []
            guard episodes.count < 2, !isForSeveral(request.content.body) else { return nil }
            let numbers = episodes.first?.split(separator: ":").dropFirst().compactMap { Int($0) } ?? []
            let line = numbers.count == 2
                ? UpcomingEpisode.episodeLine(season: numbers[0], number: numbers[1], name: nil) : ""
            let hidden = body(forLine: line)
            guard hidden != request.content.body else { return nil }
            return replacingText(of: request, title: request.content.title, body: hidden)
        }
    }

    /// Whether this is the text of an alert for several episodes. The count and
    /// season are read from the text, as in `isPlain`.
    nonisolated private static func isForSeveral(_ body: String) -> Bool {
        let numbers = body.split { !$0.isWholeNumber }.compactMap { digits in
            Int(digits.compactMap(\.wholeNumberValue).map(String.init).joined())
        }
        let seasons: [Int?] = [nil] + numbers.map(Optional.some)
        return numbers.contains { count in
            count > 1 && seasons.contains { severalBody(count: count, season: $0) == body }
        }
    }

    /// The same request, saying something else, with the fingerprint a plan
    /// would give that text.
    nonisolated private static func replacingText(
        of request: UNNotificationRequest, title: String, body: String
    ) -> UNNotificationRequest? {
        guard let content = request.content.mutableCopy() as? UNMutableNotificationContent else { return nil }
        let link = content.userInfo[NotificationDeepLinkCoordinator.urlUserInfoKey] as? String ?? ""
        content.title = title
        content.body = body
        content.userInfo[fingerprintKey] = EpisodeAirAlert.fingerprint(title: title, body: body, link: link)
        return UNNotificationRequest(identifier: request.identifier, content: content, trigger: request.trigger)
    }

    nonisolated static func privateBody(count: Int) -> String {
        guard count > 1 else {
            return String(localized: "A new episode is out.", comment: "New Episode Alerts: body of an alert for a profile with a PIN, without the series or episode name")
        }
        return String(localized: "\(count) new episodes", comment: "New Episode Alerts: several episodes of a series out at once")
    }

    nonisolated static func body(for episodes: [UpcomingEpisode], hidesEpisodeNames: Bool = false) -> String {
        guard episodes.count == 1, let episode = episodes.first else {
            let seasons = Set(episodes.map(\.season))
            return severalBody(count: episodes.count, season: seasons.count == 1 ? seasons.first ?? nil : nil)
        }
        return body(forLine: episode.episodeLine(hidingName: hidesEpisodeNames))
    }

    nonisolated private static func severalBody(count: Int, season: Int?) -> String {
        if let season {
            return String(localized: "\(count) new episodes of Season \(String(season))",
                          comment: "New Episode Alerts: several episodes of one season out at once")
        }
        return String(localized: "\(count) new episodes",
                      comment: "New Episode Alerts: several episodes of a series out at once")
    }

    nonisolated private static func body(forLine line: String) -> String {
        guard !line.isEmpty else {
            return String(localized: "New episode", comment: "New Episode Alerts: an alert that doesn't name the episode, for a profile with a PIN or an episode with no number or name")
        }
        return String(localized: "New episode: \(line)",
                      comment: "New Episode Alerts: the episode code and name, e.g. New episode: S1 · E2 · Pilot")
    }

    /// `vivid://item/<series>`, with the ID escaped to stay one path segment.
    nonisolated static func link(seriesContentId: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        let segment = seriesContentId.addingPercentEncoding(withAllowedCharacters: allowed) ?? seriesContentId
        return "vivid://item/\(segment)"
    }

    /// Removes our requests that aren't planned, and adds planned ones that
    /// are missing or whose text changed. Requests without our prefix stay.
    nonisolated static func diff(planned: [EpisodeAirAlert], pending: [EpisodeAirPending]) -> EpisodeAirDiff {
        let ours = pending.filter { $0.identifier.hasPrefix(identifierPrefix) }
        let plannedIDs = Set(planned.map(\.identifier))
        let fingerprints = Dictionary(ours.map { ($0.identifier, $0.fingerprint) }, uniquingKeysWith: { first, _ in first })
        return EpisodeAirDiff(
            remove: ours.map(\.identifier).filter { !plannedIDs.contains($0) }.sorted(),
            add: planned.filter { alert in
                guard let existing = fingerprints[alert.identifier] else { return true }
                return existing != alert.fingerprint
            }
        )
    }

    /// Our IDs that belong to another profile than `scopeComponent`, or all
    /// of ours when there's none.
    nonisolated static func identifiers(_ identifiers: [String], outside scopeComponent: String?) -> [String] {
        identifiers.filter { identifier in
            guard identifier.hasPrefix(identifierPrefix) else { return false }
            guard let scopeComponent else { return true }
            return !identifier.hasPrefix(identifierPrefix + scopeComponent + ".")
        }.sorted()
    }

    nonisolated static func shortHash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}

extension AppRootModel {
    /// Reschedules New Episode Alerts for whoever is signed in now. Nothing
    /// changes while the launch check is still deciding, so a cold launch
    /// doesn't remove alerts only to add them back, or while the profile
    /// picker is up (the return lock, or a launch that asks): the account is
    /// still signed in, and choosing another profile reschedules then.
    func episodeAlertsSessionChanged() {
        let state = router.authState
        guard state != .loading else { return }
        guard state != .needsProfile else {
            let server = ServerRegistry.shared.activeServerId
            Task { await EpisodeAirNotifications.shared.profilePickerShown(serverID: server) }
            return
        }
        Task { await EpisodeAirNotifications.shared.sessionChanged(isAuthenticated: state == .authenticated) }
    }
}
#endif
