#if os(iOS)
import CryptoKit
import Foundation
import UIKit
import WidgetKit

/// Keeps the widgets' snapshot (`HomeWidgetSnapshot`) in step with Home's
/// Continue Watching and Next Up rows and the Calendar's Upcoming list.
///
/// Rows are saved only while `HomeScreenViewer` allows the viewer, and the
/// snapshot is cleared as soon as it stops allowing them or the viewer
/// changes. Artwork is fetched through Vivid's image pipeline and saved as
/// small JPEGs, so the widget never needs an image link or a credential.
@MainActor
final class HomeWidgetPublisher {
    static let shared = HomeWidgetPublisher()

    private let store: HomeWidgetStore
    private let reloadWidgets: () -> Void
    private let viewer: () -> Result<HomeScreenViewer, TopShelfAccess.Refusal>

    /// The rows last handed over, with the viewer they were read for.
    private var titles: (owner: HomeWidgetSnapshot.Owner, items: [SectionItem])?
    private var airings: (owner: HomeWidgetSnapshot.Owner, items: [UpcomingEpisode], isKnown: Bool)?
    /// The latest rows whoever was signed in had, kept in memory even while
    /// the rules refuse them, so a viewer who becomes allowed (a Silo profile
    /// list arriving, a PIN removed) gets them at once. Only used when the
    /// allowed viewer is the session they were read under.
    private var latestTitles: (session: Session, items: [SectionItem])?
    private var latestAirings: (session: Session, items: [UpcomingEpisode], isKnown: Bool)?
    private var publishTask: Task<Void, Never>?
    private var publishID = 0
    /// Moves on whenever the snapshot is cleared, so a save already on its
    /// way can't bring the old rows back.
    private var generation = 0
    /// What the widgets read when they were last asked to reload. Reloads
    /// have a budget, so they're asked only when one of these changed.
    private var reloadedInputs: ReloadInputs?
    /// Artwork that couldn't be fetched, and when, so a link that keeps
    /// failing isn't fetched again on every save.
    private var failedArtwork: [String: Date] = [:]
    /// A save that had to wait for the Keychain, made once it answers again.
    private var publishPending = false
    /// Failed snapshot writes in a row, retried a few times.
    private var saveFailures = 0
    private static let maxSaveRetries = 3
    private static let artworkRetryInterval: TimeInterval = 30 * 60

    /// The server, saved profile, profile and sign-in a session's rows
    /// belong to. The sign-in is the remembered profile's, so signing in
    /// again never reuses rows read before.
    struct Session: Equatable {
        let serverID: String?
        let savedAccountID: String?
        let profileID: String?
        let accountEpoch: String?

        func matches(_ owner: HomeWidgetSnapshot.Owner) -> Bool {
            owner.matches(serverID: serverID, savedAccountID: savedAccountID, profileID: profileID)
                && owner.matches(accountEpoch: accountEpoch)
        }
    }

    private struct ReloadInputs: Equatable {
        let viewer: TopShelfAccess.Snapshot
        let savedAt: Date?
        let generation: Int
    }

    private let session: () -> Session
    private let viewerInputs: () -> TopShelfAccess.Snapshot

    init(
        store: HomeWidgetStore = .shared,
        reloadWidgets: @escaping () -> Void = { WidgetCenter.shared.reloadAllTimelines() },
        viewer: @escaping () -> Result<HomeScreenViewer, TopShelfAccess.Refusal> = { HomeScreenViewer.current() },
        session: @escaping () -> Session = { HomeWidgetPublisher.currentSession() },
        viewerInputs: @escaping () -> TopShelfAccess.Snapshot = { .fromSharedDefaults(.shared) }
    ) {
        self.store = store
        self.reloadWidgets = reloadWidgets
        self.viewer = viewer
        self.session = session
        self.viewerInputs = viewerInputs
    }

    /// The live session, as the App Group defaults name it.
    static func currentSession(defaults: SharedDefaults = .shared) -> Session {
        let serverID = defaults.string(forKey: SharedStorage.activeServerIdKey)
        return Session(serverID: serverID,
                       savedAccountID: defaults.string(forKey: SharedStorage.activeSavedAccountKey),
                       profileID: defaults.string(forKey: SharedStorage.profileIdKey),
                       accountEpoch: serverID.flatMap {
                           ProfileLaunchState.load(from: defaults).rememberedByServerID[$0]?.accountEpoch
                       })
    }

    // MARK: Inputs

    /// Home loaded or changed its rows. `readFor` is the session the rows
    /// were asked for; rows that land after a switch are dropped.
    func homeSectionsDidChange(_ sections: [ResolvedSection], readFor requested: Session? = nil) {
        let now = session()
        if let requested, requested != now { return }
        let items = Self.continueWatching(from: sections)
        latestTitles = (now, items)
        switch viewer() {
        case .success(let current):
            titles = (current.widgetOwner, items)
            schedulePublish()
        case .failure(.keychainUnavailable):
            return
        case .failure:
            revalidate()
        }
    }

    /// The Calendar's Upcoming list changed. `isKnown` is false while the
    /// Upcoming has never loaded for this profile, so the widget shows its
    /// placeholder rather than claiming nothing is coming.
    func upcomingDidChange(_ upcoming: [UpcomingEpisode], isKnown: Bool) {
        latestAirings = (session(), upcoming, isKnown)
        switch viewer() {
        case .success(let current):
            airings = (current.widgetOwner, upcoming, isKnown)
            schedulePublish()
        case .failure(.keychainUnavailable):
            return
        case .failure:
            revalidate()
        }
    }

    /// Clears the snapshot at once when the viewer may no longer be shown or
    /// is someone else, and has the widgets look again when anything they
    /// read changed (the time-away lock starts counting when Vivid leaves the
    /// screen). A Keychain that can't answer yet, as before the first unlock,
    /// changes nothing.
    func revalidate() {
        let saved = store.load()
        switch viewer() {
        case .failure(.keychainUnavailable):
            return
        case .failure:
            clear()
        case .success(let current):
            let owner = current.widgetOwner
            if titles?.owner != owner { titles = nil }
            if airings?.owner != owner { airings = nil }
            if let saved, saved.owner != owner {
                clear()
            } else if saved == nil, store.hasSnapshot {
                // A file this build can't read could still be someone else's.
                clear()
            } else if publishTask == nil {
                // Files a clear or save couldn't remove, even before a
                // restart, go now: everything the snapshot doesn't name, or
                // everything without one. Only once the Keychain has answered
                // (before the first unlock the snapshot can't be read), and
                // never while a save is fetching artwork it hasn't named yet.
                store.removeStrayFiles()
            }
            var gained = false
            if titles == nil, let latest = latestTitles, latest.session.matches(owner) {
                titles = (owner, latest.items)
                gained = true
            }
            if airings == nil, let latest = latestAirings, latest.session.matches(owner) {
                airings = (owner, latest.items, latest.isKnown)
                gained = true
            }
            // A save already on its way for this viewer is left to finish.
            if gained || (publishTask == nil && (publishPending || store.load() == nil) && (titles != nil || airings != nil)) {
                schedulePublish()
            }
        }
        reloadIfInputsChanged()
    }

    private func reloadIfInputsChanged() {
        let inputs = ReloadInputs(viewer: viewerInputs(), savedAt: store.load()?.savedAt, generation: generation)
        guard inputs != reloadedInputs else { return }
        reloadedInputs = inputs
        reloadWidgets()
    }

    // MARK: Publishing

    private func clear() {
        generation &+= 1
        publishTask?.cancel()
        publishTask = nil
        titles = nil
        airings = nil
        saveFailures = 0
        publishPending = false
        store.clear()
    }

    private func schedulePublish(after delay: Duration = .milliseconds(400)) {
        publishTask?.cancel()
        let expected = generation
        publishID &+= 1
        let id = publishID
        publishTask = Task { [weak self] in
            // Gathers the bursts of changes a refresh makes into one save.
            try? await Task.sleep(for: delay)
            if !Task.isCancelled { await self?.publish(expected: expected) }
            self?.publishFinished(id)
        }
    }

    private func publishFinished(_ id: Int) {
        if publishID == id { publishTask = nil }
    }

    private func publish(expected: Int) async {
        let current: HomeScreenViewer
        switch viewer() {
        case .success(let allowed):
            current = allowed
            publishPending = false
        case .failure(.keychainUnavailable):
            publishPending = true
            return
        case .failure:
            clear()
            reloadIfInputsChanged()
            return
        }
        let owner = current.widgetOwner
        let previous = store.load().flatMap { $0.owner == owner ? $0 : nil }
        let sourceTitles = titles?.owner == owner ? titles?.items : nil
        let sourceAirings = airings?.owner == owner ? airings : nil
        let now = Date()

        var planned = HomeWidgetSnapshot(
            owner: owner,
            savedAt: now,
            continueWatching: previous?.continueWatching ?? [],
            upcoming: previous?.upcoming ?? [],
            upcomingKnown: previous?.upcomingKnown ?? false
        )
        var artworkLinks: [String: String] = [:]
        if let sourceTitles {
            let built = Self.titles(from: sourceTitles, owner: owner)
            planned.continueWatching = built.map(\.title)
            for item in built { if let link = item.link, let name = item.title.artwork { artworkLinks[name] = link } }
        }
        if let sourceAirings {
            let backdrops = Dictionary(
                (sourceTitles ?? []).compactMap { item -> (String, String)? in
                    guard let series = item.seriesId, let art = HomeSeriesBackdrops.shared.seriesArt(for: item) else { return nil }
                    return (series, art.url)
                },
                uniquingKeysWith: { first, _ in first }
            )
            let built = Self.airings(from: sourceAirings.items, owner: owner, now: now, seriesBackdrops: backdrops)
            planned.upcoming = built.map(\.airing)
            planned.upcomingKnown = sourceAirings.isKnown
            for item in built { if let link = item.link, let name = item.airing.artwork { artworkLinks[name] = link } }
        }
        // Artwork that failed lately goes without, before comparing, so it
        // isn't fetched again on every save.
        let recentlyFailed = Set(failedArtwork.filter { now.timeIntervalSince($0.value) < Self.artworkRetryInterval }.keys)
        failedArtwork = failedArtwork.filter { recentlyFailed.contains($0.key) }
        artworkLinks = artworkLinks.filter { !recentlyFailed.contains($0.key) }
        planned.continueWatching = planned.continueWatching.map { $0.withoutArtwork(in: recentlyFailed) }
        planned.upcoming = planned.upcoming.map { $0.withoutArtwork(in: recentlyFailed) }
        guard planned.continueWatching != previous?.continueWatching
            || planned.upcoming != previous?.upcoming
            || planned.upcomingKnown != previous?.upcomingKnown
            || artworkLinks.keys.contains(where: { !store.hasArtwork(named: $0) })
        else { return }

        var missing = Set<String>()
        for (name, link) in artworkLinks where !store.hasArtwork(named: name) {
            guard !Task.isCancelled, generation == expected else { return }
            if let data = await Self.artworkData(link) {
                guard !Task.isCancelled, generation == expected else { return }
                guard case .success(let still) = viewer(), still.widgetOwner == owner else {
                    revalidate()
                    return
                }
                store.saveArtwork(data, named: name)
            } else {
                missing.insert(name)
                failedArtwork[name] = Date()
            }
        }
        guard !Task.isCancelled, generation == expected else { return }
        guard case .success(let still) = viewer(), still.widgetOwner == owner else {
            // The viewer changed or stopped being allowed while artwork
            // loaded: nothing of theirs may stay.
            revalidate()
            return
        }
        planned.continueWatching = planned.continueWatching.map { $0.withoutArtwork(in: missing) }
        planned.upcoming = planned.upcoming.map { $0.withoutArtwork(in: missing) }
        if store.save(planned) {
            saveFailures = 0
        } else if store.folder != nil, saveFailures < Self.maxSaveRetries {
            // A write that failed is tried again a few times; without an App
            // Group there's nothing to retry.
            saveFailures += 1
            schedulePublish(after: .seconds(30 * saveFailures))
        }
        reloadIfInputsChanged()
    }

    // MARK: Building rows

    /// Continue Watching then Next Up, in the server's order, each title once.
    static func continueWatching(from sections: [ResolvedSection]) -> [SectionItem] {
        let resume: Set<String> = ["continue_watching", "in_progress"]
        let ordered = sections.filter { resume.contains($0.sectionType.lowercased()) }
            + sections.filter { $0.sectionType.lowercased() == "next_up" }
        var seen = Set<String>()
        var items: [SectionItem] = []
        for item in ordered.flatMap(\.items) where seen.insert(item.contentId).inserted {
            guard VividMediaType.isSupportedSectionItem(item.type) else { continue }
            items.append(item)
            if items.count == HomeWidgetTimeline.maxCards { break }
        }
        return items
    }

    static func titles(
        from items: [SectionItem],
        owner: HomeWidgetSnapshot.Owner
    ) -> [(title: HomeWidgetSnapshot.Title, link: String?)] {
        items.prefix(HomeWidgetTimeline.maxCards).map { item in
            let isEpisode = item.type.lowercased() == "episode"
            let art = HomeSeriesBackdrops.shared.art(for: item).url
            let link = art.isEmpty ? nil : art
            let title = HomeWidgetSnapshot.Title(
                contentID: item.contentId,
                name: isEpisode ? (item.seriesTitle.flatMap { $0.isEmpty ? nil : $0 } ?? item.title) : item.title,
                episodeName: isEpisode ? item.title : nil,
                season: isEpisode ? item.seasonNumber : nil,
                episode: isEpisode ? item.episodeNumber : nil,
                year: isEpisode ? nil : item.year,
                progress: HomeFeedMeta.progress(of: item),
                isPlayable: VividMediaType.isDirectlyPlayable(item.type),
                artwork: link.map { artworkName(for: $0, owner: owner) }
            )
            return (title, link)
        }
    }

    static func airings(
        from episodes: [UpcomingEpisode],
        owner: HomeWidgetSnapshot.Owner,
        now: Date,
        seriesBackdrops: [String: String] = [:],
        calendar: Calendar = .current
    ) -> [(airing: HomeWidgetSnapshot.Airing, link: String?)] {
        let today = calendar.startOfDay(for: now)
        return episodes
            .filter { $0.day >= today }
            .sorted { ($0.airsAt ?? $0.day) < ($1.airsAt ?? $1.day) }
            .prefix(HomeWidgetTimeline.maxCards * 2)
            .map { episode in
                let link = seriesBackdrops[episode.seriesContentId] ?? episode.posterUrl.flatMap { $0.isEmpty ? nil : $0 }
                let airing = HomeWidgetSnapshot.Airing(
                    seriesContentID: episode.seriesContentId,
                    seriesName: episode.seriesTitle,
                    episodeName: episode.name,
                    season: episode.season,
                    episode: episode.number,
                    day: episode.day,
                    airsAt: episode.airsAt,
                    artwork: link.map { artworkName(for: $0, owner: owner) }
                )
                return (airing, link)
            }
    }

    /// A file name that says nothing about the link or the viewer: a hash of
    /// both, so a profile never reuses another's file.
    static func artworkName(for link: String, owner: HomeWidgetSnapshot.Owner) -> String {
        let digest = SHA256.hash(data: Data("\(owner.serverKey)|\(owner.savedAccountKey)|\(owner.profileKey)|\(link)".utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined() + ".jpg"
    }

    /// The artwork, downscaled for a widget card.
    private static func artworkData(_ link: String) async -> Data? {
        let base = MediaServerProvider.active == .silo ? URL(string: ServerRegistry.shared.activeServerRoute) : nil
        guard let url = SiloAPICompatibility.artworkURL(link, relativeTo: base) else { return nil }
        var request = VividImageRequest(url: url, priority: .low)
        request.thumbnail = .init(size: CGSize(width: 640, height: 360), unit: .pixels, contentMode: .aspectFill)
        guard let image = try? await VividImagePipeline.shared.image(for: request) else { return nil }
        return image.jpegData(compressionQuality: 0.75)
    }
}

private extension HomeWidgetSnapshot.Title {
    func withoutArtwork(in missing: Set<String>) -> Self {
        guard let artwork, missing.contains(artwork) else { return self }
        return Self(contentID: contentID, name: name, episodeName: episodeName, season: season, episode: episode,
                    year: year, progress: progress, isPlayable: isPlayable, artwork: nil)
    }
}

private extension HomeWidgetSnapshot.Airing {
    func withoutArtwork(in missing: Set<String>) -> Self {
        guard let artwork, missing.contains(artwork) else { return self }
        return Self(seriesContentID: seriesContentID, seriesName: seriesName, episodeName: episodeName,
                    season: season, episode: episode, day: day, airsAt: airsAt, artwork: nil)
    }
}
#endif
