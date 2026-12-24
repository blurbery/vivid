#if os(iOS)
import Foundation
import UserNotifications

enum EpisodeAlertMode: Hashable {
    case off, air, available, both

    init(air: Bool, available: Bool) {
        self = air ? (available ? .both : .air) : (available ? .available : .off)
    }

    var air: Bool { self == .air || self == .both }
    var available: Bool { self == .available || self == .both }
}

extension EpisodeAirScope {
    var availableKey: String { "vivid.available.episodes." + identifierComponent }
    var requestsKey: String { "vivid.available.requests." + identifierComponent }
    var episodeStateKey: String { availableKey + ".state" }
    var requestStateKey: String { requestsKey + ".state" }
}

struct AvailabilityHit: Codable, Hashable, Sendable {
    let contentID: String
    let seriesID: String?
    let season: Int?
    let episode: Int?
    var requestedTMDbID: Int?
    var requestKey: String?
    /// For an alert's text only. None of these is saved.
    var title: String?
    var requesterID: String?
    var isDeclined = false

    private enum CodingKeys: String, CodingKey {
        case contentID, seriesID, season, episode, requestedTMDbID, requestKey
    }

    // Routing identifies a screen. Deduplication identifies a delivery.
    var deliveryKey: String { requestKey.map { "request:" + $0 } ?? destination }

    var destination: String { requestedTMDbID == nil ? contentID : (seriesID ?? contentID) }

    static func groups(_ hits: [Self]) -> [[Self]] {
        Dictionary(grouping: Set(hits)) { hit in
            hit.seriesID.map { "series:" + $0 } ?? "movie:" + hit.contentID
        }.values.map { group in
            group.sorted { ($0.season ?? 0, $0.episode ?? 0, $0.contentID) < ($1.season ?? 0, $1.episode ?? 0, $1.contentID) }
        }
    }
}

/// An alert's link carries only a random route token, and only a request alert
/// may name a title. A tap needs the same account,
/// profile, enabled channel and a fresh watch detail after unlocking.
@MainActor
final class AvailabilityNotifications {
    static let shared = AvailabilityNotifications(Dependencies())
    nonisolated static let prefix = "vivid.available."
    /// Keep system calls at the boundary so a test can switch profiles or
    /// revoke permission at exactly the point a delivery suspends.
    @MainActor
    struct Dependencies {
        var defaults = UserDefaults.standard
        var currentScope: @MainActor () -> EpisodeAirScope? = { EpisodeAirNotifications.activeScope() }
        var account: @MainActor (EpisodeAirScope) -> String? = { (scope: EpisodeAirScope) in VividCacheScope.accountID(for: scope.serverID) }
        var locked: @MainActor () -> Bool = { TVSavedAccountStore.shared.selectionIsPending || ProfileLaunchPreferences.shared.requiresSelectionAfterBackground() }
        var source: @MainActor () -> String? = { RequestAlertScanner.sourceID }
        var pending: @MainActor () -> Bool = { RequestAlertScanner.sourcePending }
        var authorised: @MainActor () async -> Bool = {
            LocalNotificationAuthorization.allowsAlerts(await UNUserNotificationCenter.current().notificationSettings().authorizationStatus)
        }
        var delivered: @MainActor () async -> [String] = { await UNUserNotificationCenter.current().deliveredNotifications().map(\.request.identifier) }
        var remove: @MainActor ([String]) -> Void = { (ids: [String]) in
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
        }
        /// As New Episode Alerts read it: nil when it can't be told, which
        /// counts as a PIN for a new alert.
        var hasPIN: @MainActor (EpisodeAirScope) -> Bool? = { (scope: EpisodeAirScope) in
            ProfilePINCheck.current.hasPIN(serverID: scope.serverID, profileID: scope.profileID)
        }
        var scopesWithPIN: @MainActor () -> [EpisodeAirScope] = { ProfilePINCheck.current.profilesWithPIN }
        var anyNamesTitle: @MainActor () async -> Bool = { await RequestAlert.anyNamesTitle() }
        var hideTitles: @MainActor (Set<String>) async -> Void = { (components: Set<String>) in await RequestAlert.hideTitles(ofScopes: components) }
        var post: @MainActor (UNNotificationRequest) async throws -> Void = { (request: UNNotificationRequest) in try await UNUserNotificationCenter.current().add(request) }
        var capture: @MainActor () async -> CapturedOrdinaryRequestAuth? = { await TokenStore.shared.captureOrdinaryRequestAuth() }
        var current: @MainActor (CapturedOrdinaryRequestAuth) async -> Bool = { (auth: CapturedOrdinaryRequestAuth) in
            await TokenStore.shared.currentOrdinaryRequestAuth(matchingIdentityOf: auth) != nil
        }
        var scan: @MainActor (Bool, Data?, CapturedOrdinaryRequestAuth) async -> (Data, [AvailabilityHit], Bool)? = { (requests: Bool, previous: Data?, auth: CapturedOrdinaryRequestAuth) in
            if requests { return await RequestAlertScanner.scan(previous: previous, auth: auth) }
            return await EpisodeAvailability.scan(previous: previous, auth: auth)
        }
        var playable: @MainActor (AvailabilityHit, CapturedOrdinaryRequestAuth) async -> Bool = { (hit: AvailabilityHit, auth: CapturedOrdinaryRequestAuth) in
            await EpisodeAvailability.playable(hit, auth: auth)
        }
        var requestItem: @MainActor (String, CapturedOrdinaryRequestAuth) async -> ItemDetail? = { (id: String, auth: CapturedOrdinaryRequestAuth) in
            try? await VividAPI.shared.itemDetail(contentId: id, expectedAuth: auth)
        }
        /// The episode the series page's Play would start.
        var episodeToPlay: @MainActor (String, CapturedOrdinaryRequestAuth) async -> String? = { (series: String, auth: CapturedOrdinaryRequestAuth) in
            await SeriesPlayEpisode.find(series: series, library: .live(auth))
        }
    }

    private let env: Dependencies
    private var defaults: UserDefaults { env.defaults }
    init(_ dependencies: Dependencies) { env = dependencies }

    private var work: Task<Void, Never>?
    private var last: (EpisodeAirScope, Date, String?)?
    private var posting: [String: [UUID: CheckedContinuation<Void, Never>]] = [:]

    var pendingTapCount: Int { posting.values.reduce(0) { $0 + $1.count } }
    private var queuedRefresh: Task<Void, Never>?

    func pause() {
        queuedRefresh?.cancel()
        work?.cancel()
        last = nil
    }

    /// A PIN may have been set, here, on another device or in Silo. Alerts
    /// for a profile with one stop naming titles, whoever is signed in.
    /// Removing a PIN changes nothing here. This runs on every profile and
    /// app-state change, so PINs are read only when an alert names something.
    /// One still being posted checks the PIN itself once it's in.
    @discardableResult
    func profilePINsMayHaveChanged() -> Task<Void, Never> {
        Task {
            guard await env.anyNamesTitle() else { return }
            let components = Set(env.scopesWithPIN().map(\.identifierComponent))
            guard !components.isEmpty else { return }
            await env.hideTitles(components)
        }
    }

    private func finishPosting(_ token: String) {
        posting.removeValue(forKey: token)?.values.forEach { $0.resume() }
    }

    struct Route: Codable {
        let hit: AvailabilityHit
        let created: Date
        let items: Set<String>
        var requestKeys: Set<String>?
        var alternatives: [AvailabilityHit]?
        /// The alert covers several titles or a decline.
        var opensRequests: Bool?
    }

    struct State: Codable {
        let owner: String
        var accountKey: String?
        var previous: Data?
        var otherBaselines: [String: Data]?
        var routes: [String: Route] = [:]

        func route(for url: URL, owner current: String, now: Date) -> Route? {
            guard owner == current, let token = UUID(uuidString: url.lastPathComponent),
                  url.absoluteString == "vivid://availability/" + token.uuidString,
                  let route = routes[token.uuidString],
                  now.timeIntervalSince(route.created) < 30 * 86400 else { return nil }
            return route
        }
    }

    private func accountKey(_ scope: EpisodeAirScope) -> String? {
        guard env.currentScope() == scope, let account = env.account(scope), !account.isEmpty else { return nil }
        return VividCacheScope.key(serverID: scope.serverID, accountID: account, profileID: scope.profileID)
    }

    private func owner(_ scope: EpisodeAirScope, requests: Bool) -> String? {
        guard let account = accountKey(scope),
              defaults.bool(forKey: requests ? scope.requestsKey : scope.availableKey) else { return nil }
        guard requests else { return account }
        guard let source = env.source() else { return nil }
        return EpisodeAirNotifications.shortHash(account + "|" + source)
    }

    private func state(_ key: String, owner: String) -> State {
        guard let data = defaults.data(forKey: key),
              let saved = try? JSONDecoder().decode(State.self, from: data) else { return State(owner: owner) }
        if saved.owner == owner { return saved }
        // Only the baseline survives a source switch. Routes belong to
        // the active source and all baselines clear together on opt-out.
        guard let scope = env.currentScope(), key == scope.requestStateKey,
              let account = accountKey(scope), account == saved.accountKey else { return State(owner: owner) }
        var baselines = saved.otherBaselines ?? [:]
        baselines[saved.owner] = saved.previous
        let now = Date()
        baselines = baselines.compactMapValues { data in
            guard var snapshot = try? JSONDecoder().decode(RequestAlertSnapshot.self, from: data) else { return nil }
            snapshot.prune(now: now)
            return try? JSONEncoder().encode(snapshot)
        }
        let previous = baselines.removeValue(forKey: owner)
        return State(owner: owner, accountKey: account, previous: previous, otherBaselines: baselines)
    }

    @discardableResult
    func refresh(scope: EpisodeAirScope?, force: Bool) -> Task<Void, Never> {
        queuedRefresh?.cancel()
        queuedRefresh = nil
        // Let an in-flight post finish its identity check and save its route
        // before a replacement reads the snapshot. Pause still cancels it.
        if !posting.isEmpty, let current = work {
            let queued = Task {
                await current.value
                guard !Task.isCancelled else { return }
                queuedRefresh = nil
                await refresh(scope: scope, force: force).value
            }
            queuedRefresh = queued
            return queued
        }
        work?.cancel()
        let task = Task {
            let allowed = await env.authorised()
            guard !Task.isCancelled else { return }
            if allowed, let scope {
                guard !env.locked(), accountKey(scope) != nil else { last = nil; return }
                if !force, let last, last.0 == scope, last.2 == env.source(), (-1800...0).contains(last.1.timeIntervalSinceNow) { return }
            }
            last = nil
            let delivered = await env.delivered()
            guard !Task.isCancelled else { return }
            var keep = Set<String>()
            // A retained notification for an unavailable source cannot stand
            // in for a new delivery. Deduplicate only equivalent destinations.
            var announced = Set<String>()
            if allowed, let scope {
                for requests in [false, true] {
                    // A failed Silo status read is not a source switch.
                    let saved: State
                    if requests, env.pending(), defaults.bool(forKey: scope.requestsKey),
                       let data = defaults.data(forKey: scope.requestStateKey),
                       let prior = try? JSONDecoder().decode(State.self, from: data),
                       let account = accountKey(scope), prior.accountKey == account {
                        saved = prior
                    } else {
                        guard let id = owner(scope, requests: requests) else { continue }
                        saved = state(requests ? scope.requestStateKey : scope.episodeStateKey, owner: id)
                    }
                    for (token, route) in saved.routes where route.created.timeIntervalSinceNow > -30 * 86400 {
                        keep.insert(Self.prefix + token)
                        if !requests || !env.pending() {
                            if requests {
                                announced.formUnion(route.requestKeys ?? [route.hit.deliveryKey])
                            } else {
                                announced.formUnion(route.items)
                            }
                        }
                    }
                }
            }
            let remove = delivered.filter { $0.hasPrefix(Self.prefix) && !keep.contains($0) }
            if !remove.isEmpty { env.remove(remove) }
            guard allowed, let scope, !env.locked(), defaults.bool(forKey: scope.availableKey)
                    || defaults.bool(forKey: scope.requestsKey),
                  let auth = await env.capture(),
                  auth.account.serverId == scope.serverID, auth.profileId == scope.profileID,
                  !Task.isCancelled else { return }
            var retry = env.pending() && defaults.bool(forKey: scope.requestsKey)
            for requests in [false, true] {
                guard !Task.isCancelled, !env.locked(), let id = owner(scope, requests: requests) else { continue }
                let key = requests ? scope.requestStateKey : scope.episodeStateKey
                var record = state(key, owner: id)
                record.accountKey = accountKey(scope)
                guard let (next, hits, needsRetry) = await env.scan(requests, record.previous, auth),
                      await valid(scope, requests: requests, id: id, auth: auth) else {
                    retry = true
                    continue
                }
                retry = retry || needsRetry
                record.routes = record.routes.filter { $0.value.created.timeIntervalSinceNow > -30 * 86400 }
                var complete = true
                let fresh = hits.filter { !announced.contains($0.deliveryKey) }
                let deliveries: [(hits: [AvailabilityHit], alert: RequestAlert?)] = requests
                    ? RequestAlert.plan(fresh).map { ($0.hits, $0) }
                    : AvailabilityHit.groups(fresh).map { ($0, nil) }
                for (group, alert) in deliveries {
                    guard let hit = group.first else { continue }
                    let token = UUID().uuidString
                    let content = UNMutableNotificationContent()
                    content.userInfo = [NotificationDeepLinkCoordinator.urlUserInfoKey: "vivid://availability/" + token]
                    if let alert {
                        alert.write(to: content, scope: scope, namesTitles: mayName(alert, scope: scope))
                    } else {
                        content.body = group.count > 1 ? String(localized: "New episodes are ready to watch.")
                            : String(localized: "A new episode is ready to watch.")
                    }
                    content.sound = .default
                    let identifier = Self.prefix + token
                    // A tap can arrive during post or its final identity check.
                    // Wait for that delivery only, without persisting a phantom route.
                    posting[token] = [:]
                    defer { finishPosting(token) }
                    do {
                        try await env.post(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
                    } catch {
                        complete = false
                        guard await valid(scope, requests: requests, id: id, auth: auth) else { return }
                        continue
                    }
                    guard await valid(scope, requests: requests, id: id, auth: auth) else {
                        env.remove([identifier])
                        return
                    }
                    // A PIN set while this was posted. The next check posts it
                    // again without the title.
                    if let alert, !content.title.isEmpty, !mayName(alert, scope: scope) {
                        env.remove([identifier])
                        complete = false
                        continue
                    }
                    // Commit only accepted deliveries, individually so a later
                    // cancellation cannot cause earlier groups to be repeated.
                    let keys = Set(group.map(\.deliveryKey))
                    record.routes[token] = Route(hit: hit, created: Date(), items: Set(group.map(\.contentID)),
                                                 requestKeys: requests ? keys : nil,
                                                 alternatives: group.count > 1 && alert?.opensRequests != true ? Array(group.dropFirst()) : nil,
                                                 opensRequests: alert?.opensRequests == true ? true : nil)
                    defaults.set(try? JSONEncoder().encode(record), forKey: key)
                    announced.formUnion(keys)
                }
                if complete { record.previous = next } else { retry = true }
                defaults.set(try? JSONEncoder().encode(record), forKey: key)
            }
            if !retry && !Task.isCancelled { last = (scope, Date(), env.source()) }
        }
        work = task
        return task
    }

    private func valid(_ scope: EpisodeAirScope, requests: Bool, id: String, auth: CapturedOrdinaryRequestAuth) async -> Bool {
        guard await env.authorised(), await env.current(auth) else { return false }
        return !Task.isCancelled && !env.locked() && owner(scope, requests: requests) == id
    }

    /// Nobody the alert is about has a PIN, or might have one.
    private func mayName(_ alert: RequestAlert, scope: EpisodeAirScope) -> Bool {
        alert.profiles(for: scope).allSatisfy { env.hasPIN($0) == false }
    }

    private func matchesRequest(_ hit: AvailabilityHit, auth: CapturedOrdinaryRequestAuth) async -> Bool {
        guard let tmdb = hit.requestedTMDbID else { return true }
        let id = hit.seriesID ?? hit.contentID
        guard let detail = await env.requestItem(id, auth) else { return false }
        return detail.contentId == id && detail.tmdbId == String(tmdb)
            && detail.type.lowercased() == (hit.seriesID == nil ? "movie" : "series")
    }

    /// What an alert opens, checked now. The Play button goes through every
    /// check a tap does, and opens the title's page when there is no episode
    /// to play.
    func resolve(_ link: URL) async -> AvailabilityTarget? {
        let plays = RequestAlert.asksToPlay(link)
        let url = RequestAlert.savedLink(link)
        let token = url.lastPathComponent
        if posting[token] != nil {
            let waiter = UUID()
            await withTaskCancellationHandler {
                await withCheckedContinuation { posting[token]?[waiter] = $0 }
            } onCancel: {
                Task { @MainActor in self.posting[token]?.removeValue(forKey: waiter)?.resume() }
            }
        }
        guard !Task.isCancelled, !env.locked(), let scope = env.currentScope(),
              let auth = await env.capture(),
              auth.account.serverId == scope.serverID, auth.profileId == scope.profileID else { return nil }
        for requests in [false, true] {
            if requests, env.pending(), defaults.bool(forKey: scope.requestsKey) {
                // A cold tap can precede the session's normal status check.
                for _ in 0..<50 where env.pending() {
                    guard !Task.isCancelled, !env.locked(), env.currentScope() == scope else { return nil }
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }
            let key = requests ? scope.requestStateKey : scope.episodeStateKey
            guard let id = owner(scope, requests: requests),
                  let route = state(key, owner: id).route(for: url, owner: id, now: Date()) else { continue }
            func stillCurrent() async -> Bool {
                await valid(scope, requests: requests, id: id, auth: auth)
                    && state(key, owner: id).route(for: url, owner: id, now: Date()) != nil
            }
            if route.opensRequests == true { return await stillCurrent() ? .myRequests : nil }
            for hit in [route.hit] + (route.alternatives ?? []) {
                guard await stillCurrent() else { return nil }
                guard await matchesRequest(hit, auth: auth), await env.playable(hit, auth) else { continue }
                guard await stillCurrent() else { return nil }
                guard plays, requests else { return .item(hit.destination) }
                guard let series = hit.seriesID else { return .play(hit.contentID) }
                let episode = await env.episodeToPlay(series, auth)
                guard await stillCurrent() else { return nil }
                return episode.map { .play($0) } ?? .item(hit.destination)
            }
        }
        return nil
    }
}
#endif
