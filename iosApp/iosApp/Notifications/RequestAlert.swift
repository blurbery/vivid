#if os(iOS)
import Foundation
import UserNotifications

/// What a tapped availability alert opens.
enum AvailabilityTarget: Equatable, Sendable {
    /// The title's page, or an episode's.
    case item(String)
    /// The player, from the alert's Play button.
    case play(String)
    case myRequests
}

/// One alert for what a check of My Requests found. However many requests it
/// found, it makes at most two: one for those ready to watch, one for those
/// declined.
struct RequestAlert: Equatable {
    let hits: [AvailabilityHit]
    let isDeclined: Bool
    /// One title that is ready opens its own page and offers Play. Anything
    /// else opens My Requests.
    let opensRequests: Bool

    static func plan(_ hits: [AvailabilityHit]) -> [RequestAlert] {
        let ready = hits.filter { !$0.isDeclined }
        let declined = hits.filter(\.isDeclined)
        let titles = AvailabilityHit.groups(ready)
        var alerts: [RequestAlert] = []
        if titles.count == 1, let title = titles.first {
            alerts.append(RequestAlert(hits: title, isDeclined: false, opensRequests: false))
        } else if !titles.isEmpty {
            alerts.append(RequestAlert(hits: ready, isDeclined: false, opensRequests: true))
        }
        if !declined.isEmpty { alerts.append(RequestAlert(hits: declined, isDeclined: true, opensRequests: true)) }
        return alerts
    }

    /// The profile the alert is for, and any other profile on its Silo account
    /// that made one of the requests. When Silo didn't record who did, that's
    /// a profile with an empty ID, whose PIN can't be told.
    func profiles(for scope: EpisodeAirScope) -> Set<EpisodeAirScope> {
        Set(hits.compactMap(\.requesterID)
            .map { EpisodeAirScope(serverID: scope.serverID, profileID: $0) }).union([scope])
    }

    // MARK: Text

    /// The titles in the order they were found, or nil when one is unknown.
    private var titles: [String]? {
        var names: [String] = []
        for hit in hits {
            guard let name = hit.title?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
            if !names.contains(name) { names.append(name) }
        }
        return names
    }

    /// Two requests for one ready title are one thing to watch.
    private var count: Int { opensRequests ? hits.count : 1 }

    /// The text that names nothing, for a profile with a PIN.
    private var plainBody: String {
        switch (isDeclined, count) {
        case (false, 1):
            String(localized: "A request is ready to watch.")
        case (false, _):
            String(localized: "\(count) requests are ready to watch.", comment: "Request Alerts: several requests are ready at once")
        case (true, 1):
            String(localized: "A request was declined.", comment: "Request Alerts: body of an alert that doesn't name the title, for a profile with a PIN")
        case (true, _):
            String(localized: "\(count) requests were declined.", comment: "Request Alerts: several requests were declined at once")
        }
    }

    /// The text under the title, or titles.
    private var namedBody: String {
        guard count == 1 else { return plainBody }
        return isDeclined
            ? String(localized: "Your request was declined.", comment: "Request Alerts: body of an alert whose heading is the title")
            : String(localized: "Your request is ready to watch.", comment: "Request Alerts: body of an alert whose heading is the title")
    }

    /// Fills the alert in for `scope`. Without `namesTitles` it has no
    /// heading, which is how an alert that names something is told apart later.
    func write(to content: UNMutableNotificationContent, scope: EpisodeAirScope, namesTitles: Bool) {
        content.body = plainBody
        content.userInfo[Self.plainBodyKey] = plainBody
        content.threadIdentifier = scope.requestsKey
        if !opensRequests { content.categoryIdentifier = Self.playCategory }
        if namesTitles, let titles {
            content.title = titles.formatted(.list(type: .and))
            content.body = namedBody
            content.userInfo[Self.profilesKey] = profiles(for: scope).map(\.identifierComponent).sorted()
        }
    }

    // MARK: A PIN set later

    private static let plainBodyKey = "vivid_available_plain"
    private static let profilesKey = "vivid_available_profiles"

    private static func namesTitle(_ request: UNNotificationRequest) -> Bool {
        request.identifier.hasPrefix(AvailabilityNotifications.prefix) && !request.content.title.isEmpty
    }

    /// Whether any alert, pending or shown, names a title. Pending ones are
    /// read first, so one delivered between the two reads is still found.
    static func anyNamesTitle() async -> Bool {
        let center = UNUserNotificationCenter.current()
        if await center.pendingNotificationRequests().contains(where: namesTitle) { return true }
        return await center.deliveredNotifications().contains { namesTitle($0.request) }
    }

    /// The alerts that name a title and are about anyone not in `open`, the
    /// profiles known to have no PIN. One that doesn't say who counts too.
    static func named(_ requests: [UNNotificationRequest], unlessAllIn open: Set<String>) -> [UNNotificationRequest] {
        requests.filter { request in
            guard namesTitle(request) else { return false }
            guard let profiles = request.content.userInfo[profilesKey] as? [String], !profiles.isEmpty else { return true }
            return !open.isSuperset(of: profiles)
        }
    }

    /// The same alert with the text of a profile with a PIN.
    static func hidingTitles(in request: UNNotificationRequest) -> UNNotificationRequest? {
        guard let content = request.content.mutableCopy() as? UNMutableNotificationContent,
              let body = content.userInfo[plainBodyKey] as? String else { return nil }
        content.title = ""
        content.body = body
        return UNNotificationRequest(identifier: request.identifier, content: content, trigger: request.trigger)
    }

    /// As New Episode Alerts do: an alert still pending becomes plain, or goes
    /// when iOS won't replace it, and one already shown goes. Theirs keep a
    /// shown name while a PIN can't be read; these don't.
    static func hideTitles(unlessAllIn open: Set<String>) async {
        let center = UNUserNotificationCenter.current()
        for request in named(await center.pendingNotificationRequests(), unlessAllIn: open) {
            do {
                guard let plain = hidingTitles(in: request) else { throw CancellationError() }
                try await center.add(plain)
            } catch {
                center.removePendingNotificationRequests(withIdentifiers: [request.identifier])
            }
        }
        // Last, so one that was delivered meanwhile goes too.
        let shown = named(await center.deliveredNotifications().map(\.request), unlessAllIn: open).map(\.identifier)
        if !shown.isEmpty { center.removeDeliveredNotifications(withIdentifiers: shown) }
    }

    // MARK: Play

    static let playAction = "vivid.available.play"
    private static let playCategory = "vivid.available.playable"
    private static let playSuffix = "?play"

    /// The Play button. Opening the app for it makes iOS ask for the device's
    /// passcode first, as a tap on the alert does.
    static var categories: Set<UNNotificationCategory> {
        let play = UNNotificationAction(identifier: playAction, title: String(localized: "Play"), options: .foreground)
        return [UNNotificationCategory(identifier: playCategory, actions: [play], intentIdentifiers: [])]
    }

    /// An alert's own link, marked as coming from its Play button.
    static func playLink(_ url: URL) -> URL {
        guard url.host == "availability", !asksToPlay(url) else { return url }
        return URL(string: url.absoluteString + playSuffix) ?? url
    }

    static func asksToPlay(_ url: URL) -> Bool {
        url.host?.lowercased() == "availability" && url.absoluteString.hasSuffix(playSuffix)
    }

    /// The link the alert was saved under.
    static func savedLink(_ url: URL) -> URL {
        guard asksToPlay(url) else { return url }
        return URL(string: String(url.absoluteString.dropLast(playSuffix.count))) ?? url
    }
}

/// The episode a series page's Play starts, found without opening the page.
@MainActor
enum SeriesPlayEpisode {
    @MainActor
    struct Library {
        var seasons: @MainActor (String) async throws -> [Season]
        var episodes: @MainActor (String, Int) async throws -> [EpisodeListItem]
        var playable: @MainActor (AvailabilityHit) async -> Bool
        var watchDates: @MainActor (String) async -> [SeriesCarryOn.Watch]? = { _ in nil }
        var unavailable: SeriesCarryOn.Unavailable = { _ in [] }

        static func live(_ auth: CapturedOrdinaryRequestAuth) -> Self {
            Self(seasons: { try await VividAPI.shared.seasons(seriesId: $0, expectedAuth: auth).seasons },
                 episodes: { try await VividAPI.shared.episodes(seriesId: $0, seasonNumber: $1, expectedAuth: auth).episodes },
                 playable: { await EpisodeAvailability.playable($0, auth: auth) },
                 watchDates: { await SeriesWatchDates.recent(seriesId: $0, expectedAuth: auth) },
                 unavailable: SeriesCarryOn.siloUnavailable(as: auth))
        }
    }

    /// The page's own rules for the season it opens on and the episode it
    /// offers. Nil when anything is missing, so the page can open instead.
    static func find(series: String, library: Library) async -> String? {
        guard let seasons = try? await library.seasons(series).sortedForDisplay() else { return nil }
        let lists = SeasonLists { try await library.episodes(series, $0) }
        var carryOn: SeriesCarryOn?
        if SeriesCarryOn.isWorthAsking(seasons), let dates = await library.watchDates(series) {
            carryOn = await SeriesCarryOn.findInTime(dates, seasons: seasons, unavailable: library.unavailable) { await lists.page($0) }
        }
        guard let number = carryOn?.season ?? ItemDetailViewModel.openingSeason(of: seasons)?.seasonNumber,
              let page = await lists.page(number),
              let episode = page.first(where: { $0.contentId == carryOn?.episodeId })
                ?? MobileDetailSession.defaultEpisode(ItemDetailViewModel.sortedEpisodes(page)),
              await library.playable(AvailabilityHit(contentID: episode.contentId, seriesID: series,
                                                     season: episode.seasonNumber, episode: episode.episodeNumber))
        else { return nil }
        return episode.contentId
    }
}
#endif
