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
    private var airings: (owner: HomeWidgetSnapshot.Owner, items: [UpcomingEpisode])?
    /// The latest rows whoever was signed in had, kept in memory even while
    /// the rules refuse them, so a viewer who becomes allowed (a Silo profile
    /// list arriving, a PIN removed) gets them at once. Only used when the
    /// allowed viewer is the session they were read under.
    private var latestTitles: (session: Session, items: [SectionItem])?
    private var latestAirings: (session: Session, items: [UpcomingEpisode])?
    private var publishTask: Task<Void, Never>?
    private var publishID = 0
    /// Moves on whenever the snapshot is cleared, so a save already on its
    /// way can't bring the old rows back.
    private var generation = 0

    /// The server, saved profile and profile a session's rows belong to.
    struct Session: Equatable {
        let serverID: String?
        let savedAccountID: String?
        let profileID: String?

        func matches(_ owner: HomeWidgetSnapshot.Owner) -> Bool {
            serverID == owner.serverID && savedAccountID == owner.savedAccountID && profileID == owner.profileID
        }
    }

    private let session: () -> Session

    init(
        store: HomeWidgetStore = .shared,
        reloadWidgets: @escaping () -> Void = { WidgetCenter.shared.reloadAllTimelines() },
        viewer: @escaping () -> Result<HomeScreenViewer, TopShelfAccess.Refusal> = { HomeScreenViewer.current() },
        session: @escaping () -> Session = { HomeWidgetPublisher.currentSession() }
    ) {
        self.store = store
        self.reloadWidgets = reloadWidgets
        self.viewer = viewer
        self.session = session
    }

    /// The live session, as the App Group defaults name it.
    static func currentSession(defaults: SharedDefaults = .shared) -> Session {
        Session(serverID: defaults.string(forKey: SharedStorage.activeServerIdKey),
                savedAccountID: defaults.string(forKey: SharedStorage.activeSavedAccountKey),
                profileID: defaults.string(forKey: SharedStorage.profileIdKey))
    }

    // MARK: Inputs

    /// Home loaded or changed its rows for the current viewer.
    func homeSectionsDidChange(_ sections: [ResolvedSection]) {
        let items = Self.continueWatching(from: sections)
        latestTitles = (session(), items)
        guard case .success(let current) = viewer() else {
            revalidate()
            return
        }
        titles = (current.widgetOwner, items)
        schedulePublish()
    }

    /// The Calendar's Upcoming list changed for the current viewer.
    func upcomingDidChange(_ upcoming: [UpcomingEpisode]) {
        latestAirings = (session(), upcoming)
        guard case .success(let current) = viewer() else {
            revalidate()
            return
        }
        airings = (current.widgetOwner, upcoming)
        schedulePublish()
    }

    /// Clears the snapshot at once when the viewer may no longer be shown or
    /// is someone else, and has the widgets look again either way (the
    /// time-away lock starts counting when Vivid leaves the screen).
    func revalidate() {
        let saved = store.load()
        switch viewer() {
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
            }
            var gained = false
            if titles == nil, let latest = latestTitles, latest.session.matches(owner) {
                titles = (owner, latest.items)
                gained = true
            }
            if airings == nil, let latest = latestAirings, latest.session.matches(owner) {
                airings = (owner, latest.items)
                gained = true
            }
            // A save already on its way for this viewer is left to finish.
            if gained || (publishTask == nil && store.load() == nil && (titles != nil || airings != nil)) {
                schedulePublish()
            }
        }
        reloadWidgets()
    }

    // MARK: Publishing

    private func clear() {
        generation &+= 1
        publishTask?.cancel()
        publishTask = nil
        titles = nil
        airings = nil
        store.clear()
    }

    private func schedulePublish() {
        publishTask?.cancel()
        let expected = generation
        publishID &+= 1
        let id = publishID
        publishTask = Task { [weak self] in
            // Gathers the bursts of changes a refresh makes into one save.
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { await self?.publish(expected: expected) }
            self?.publishFinished(id)
        }
    }

    private func publishFinished(_ id: Int) {
        if publishID == id { publishTask = nil }
    }

    private func publish(expected: Int) async {
        guard case .success(let current) = viewer() else {
            clear()
            reloadWidgets()
            return
        }
        let owner = current.widgetOwner
        let previous = store.load().flatMap { $0.owner == owner ? $0 : nil }
        let sourceTitles = titles?.owner == owner ? titles?.items : nil
        let sourceAirings = airings?.owner == owner ? airings?.items : nil
        let now = Date()

        var planned = HomeWidgetSnapshot(
            owner: owner,
            savedAt: now,
            continueWatching: previous?.continueWatching ?? [],
            upcoming: previous?.upcoming ?? []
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
            let built = Self.airings(from: sourceAirings, owner: owner, now: now, seriesBackdrops: backdrops)
            planned.upcoming = built.map(\.airing)
            for item in built { if let link = item.link, let name = item.airing.artwork { artworkLinks[name] = link } }
        }
        guard planned.continueWatching != previous?.continueWatching
            || planned.upcoming != previous?.upcoming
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
        store.save(planned)
        reloadWidgets()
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
        let digest = SHA256.hash(data: Data("\(owner.serverID)|\(owner.savedAccountID)|\(owner.profileID)|\(link)".utf8))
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
