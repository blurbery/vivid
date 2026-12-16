import Foundation
import Observation
import SwiftUI

/// Series backgrounds for episodes on Home's Continue Watching and Next Up
/// cards. Movies keep their own background.
///
/// Emby sends the series background as the episode's backdrop unless the
/// episode has one of its own, and Jellyfin keeps it in `seriesBackdropUrl`.
/// Silo's Home rows carry the episode still instead, so Vivid looks each
/// series up, a few at a time, and keeps the answer on disk for the server
/// and profile until shortly before its signed link expires. While a row is
/// showing, a link is renewed before then.
@Observable @MainActor
final class HomeSeriesBackdrops {
    static let shared = HomeSeriesBackdrops()

    struct Artwork: Codable, Equatable {
        let url: String
        let thumbhash: String?
        let expiresAt: Date
    }

    /// The file format on disk.
    private struct CacheFile: Codable {
        var version = 1
        var entries: [String: Artwork]
    }

    /// The server, profile and provider in use, the series lookup and the
    /// folder the answers are saved under. The app uses `live`; tests supply
    /// their own, so they need no server and never write to the app's caches.
    struct Source: Sendable {
        var scope: @MainActor @Sendable () -> (server: String, profile: String)?
        var provider: @MainActor @Sendable () -> MediaServerProvider
        var seriesDetail: @Sendable (_ seriesID: String) async -> ItemDetail?
        var cachesFolder: @Sendable () -> URL?

        static let live = Source(
            scope: {
                guard let server = ServerRegistry.shared.activeServerId,
                      let profile = AuthService.shared.profileId, !profile.isEmpty else { return nil }
                return (server, profile)
            },
            provider: { MediaServerProvider.active },
            seriesDetail: { try? await VividAPI.shared.itemDetail(contentId: $0) },
            cachesFolder: liveCachesFolder
        )

        static let liveCachesFolder: @Sendable () -> URL? = {
            FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        }
    }

    private struct Scope: Equatable {
        let server: String
        let profile: String

        /// `<caches>/HomeSeriesBackdrops/backdrops-v1-<token>.json`, creating
        /// the folder.
        func cacheURL(in caches: URL?) -> URL? {
            let token = Data("\(server)|\(profile)".utf8).base64EncodedString()
                .filter { $0.isLetter || $0.isNumber }
            guard let caches else { return nil }
            let folder = caches.appendingPathComponent("HomeSeriesBackdrops", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder.appendingPathComponent("backdrops-v1-\(token).json")
        }
    }

    /// Lookups that run at once, so a full row doesn't crowd out Home's own requests.
    private static let lookupBatchSize = 4
    /// How long before a saved link expires it's renewed.
    private static let renewalLead: TimeInterval = 90 * 60
    /// A saved link must stay valid this long to be shown.
    private static let minimumRemainingLife: TimeInterval = 60 * 60
    private static let retryAfterLookup: TimeInterval = 10 * 60
    private static let retryAfterMissingBackdrop: TimeInterval = 60 * 60
    /// A link without an expiry is still renewed weekly.
    private static let lifeWithoutExpiry: TimeInterval = 7 * 86_400

    /// Bumped when a lookup lands, so the cards showing it redraw.
    private(set) var revision = 0
    // Read while cards draw, so loading from disk must not publish a change.
    @ObservationIgnored private var entries: [String: Artwork] = [:]
    @ObservationIgnored private var loadedScope: Scope?
    @ObservationIgnored private var inFlight = Set<String>()
    /// When each series may be asked for again: ten minutes after a lookup,
    /// or an hour after one that found the series has no background.
    @ObservationIgnored private var askAgainAt: [String: Date] = [:]
    @ObservationIgnored private let source: Source

    init(source: Source = .live) {
        self.source = source
    }

    /// Home rows whose episode cards show the series background.
    nonisolated static func applies(toSectionType type: String) -> Bool {
        ["continue_watching", "in_progress", "next_up"].contains(type.lowercased())
    }

    /// The artwork for a Continue Watching or Next Up card on Home: the
    /// series background for an episode once it's known, otherwise the
    /// item's own background or poster, with the thumbhash to match.
    func art(for item: SectionItem) -> (url: String, thumbhash: String?) {
        if item.type.lowercased() == "episode", let series = seriesArt(for: item) { return series }
        _ = revision
        if let backdrop = item.backdropUrl, !backdrop.isEmpty { return (backdrop, item.backdropThumbhash) }
        return (item.posterUrl ?? "", item.posterThumbhash)
    }

    /// The series background an episode's card shows, so a series page can
    /// paint it while it loads: Jellyfin's `seriesBackdropUrl`, Silo's saved
    /// lookup, or Emby's episode backdrop (the series background unless the
    /// episode has its own, which is also what the card shows). Nil when none
    /// has one. Silo's and Jellyfin's episode stills are never used.
    func seriesArt(for item: SectionItem) -> (url: String, thumbhash: String?)? {
        _ = revision
        if let url = item.seriesBackdropUrl, !url.isEmpty { return (url, item.seriesBackdropThumbhash) }
        if let seriesID = item.seriesId, let saved = saved(seriesID) { return (saved.url, saved.thumbhash) }
        if source.provider() == .emby, let backdrop = item.backdropUrl, !backdrop.isEmpty {
            return (backdrop, item.backdropThumbhash)
        }
        return nil
    }

    /// Keeps a row's series backgrounds current while it's showing: looks
    /// them up now, then again as each saved link nears its expiry or a
    /// failed lookup is due another try. Ends when the row's task does.
    func keepPrepared(_ items: [SectionItem]) async {
        while !Task.isCancelled {
            prepare(items)
            guard let next = nextLookup(for: items) else { return }
            try? await Task.sleep(for: .seconds(max(60, next.timeIntervalSinceNow)))
        }
    }

    /// Looks up the series of Silo episodes in these rows that have no
    /// background saved, or one whose link expires within 90 minutes.
    func prepare(_ items: [SectionItem]) {
        guard source.provider() == .silo else { return }
        loadIfNeeded()
        guard let scope = loadedScope else { return }
        let now = Date()
        let wanted = seriesIDs(in: items)
            .filter { !inFlight.contains($0) && lookupDue($0) <= now }
            .sorted()
        guard !wanted.isEmpty else { return }
        inFlight.formUnion(wanted)
        let seriesDetail = source.seriesDetail
        Task { [weak self] in
            var results: [String: ItemDetail?] = [:]
            for start in stride(from: 0, to: wanted.count, by: Self.lookupBatchSize) {
                let batch = wanted[start..<min(start + Self.lookupBatchSize, wanted.count)]
                await withTaskGroup(of: (String, ItemDetail?).self) { group in
                    for id in batch {
                        group.addTask { (id, await seriesDetail(id)) }
                    }
                    for await (id, detail) in group { results[id] = detail }
                }
            }
            self?.store(results, scope: scope)
        }
    }

    /// Removing a saved account removes its saved backgrounds too.
    nonisolated static func removeCache(server: String, profile: String,
                                        cachesFolder: URL? = Source.liveCachesFolder()) {
        if let url = Scope(server: server, profile: profile).cacheURL(in: cachesFolder) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Series of episodes that don't already carry their series background.
    private func seriesIDs(in items: [SectionItem]) -> Set<String> {
        Set(items.compactMap { item -> String? in
            guard item.type.lowercased() == "episode", (item.seriesBackdropUrl ?? "").isEmpty,
                  let seriesID = item.seriesId, !seriesID.isEmpty else { return nil }
            return seriesID
        })
    }

    /// When a series is next worth asking for: shortly before its saved link
    /// expires, so it's renewed while the card still shows it, but not
    /// before `askAgainAt`.
    private func lookupDue(_ seriesID: String) -> Date {
        let renew = entries[seriesID].map { $0.expiresAt.addingTimeInterval(-Self.renewalLead) } ?? .distantPast
        return max(renew, askAgainAt[seriesID] ?? .distantPast)
    }

    /// The soonest lookup these rows need. One still running is checked
    /// again in a minute.
    private func nextLookup(for items: [SectionItem]) -> Date? {
        guard source.provider() == .silo, loadedScope != nil else { return nil }
        return seriesIDs(in: items)
            .map { inFlight.contains($0) ? Date().addingTimeInterval(60) : lookupDue($0) }
            .min()
    }

    private func store(_ results: [String: ItemDetail?], scope: Scope) {
        // A profile switch has already cleared the lookups in flight, and
        // the new profile may be looking up the same series itself.
        guard scope == loadedScope else { return }
        inFlight.subtract(results.keys)
        let now = Date()
        for (id, detail) in results {
            guard let detail else {
                askAgainAt[id] = now.addingTimeInterval(Self.retryAfterLookup)
                continue
            }
            guard let url = detail.backdropUrl, !url.isEmpty else {
                askAgainAt[id] = now.addingTimeInterval(Self.retryAfterMissingBackdrop)
                continue
            }
            askAgainAt[id] = now.addingTimeInterval(Self.retryAfterLookup)
            entries[id] = Artwork(url: url, thumbhash: detail.backdropThumbhash,
                                  expiresAt: SiloAPICompatibility.artworkExpiry(url) ?? now.addingTimeInterval(Self.lifeWithoutExpiry))
        }
        entries = entries.filter { $0.value.expiresAt > now }
        if let fileURL = scope.cacheURL(in: source.cachesFolder()), let data = try? JSONEncoder().encode(CacheFile(entries: entries)) {
            try? data.write(to: fileURL, options: .atomic)
        }
        revision += 1
    }

    /// A saved background that stays valid for at least another hour.
    private func saved(_ seriesID: String) -> Artwork? {
        loadIfNeeded()
        guard let artwork = entries[seriesID],
              artwork.expiresAt > Date().addingTimeInterval(Self.minimumRemainingLife) else { return nil }
        return artwork
    }

    /// Switches to the current server and profile's saved backgrounds.
    private func loadIfNeeded() {
        let scope = source.scope().map { Scope(server: $0.server, profile: $0.profile) }
        guard scope != loadedScope else { return }
        loadedScope = scope
        inFlight = []
        askAgainAt = [:]
        entries = scope?.cacheURL(in: source.cachesFolder())
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode(CacheFile.self, from: $0) }
            .flatMap { $0.version == 1 ? $0.entries : nil } ?? [:]
    }
}

extension EnvironmentValues {
    /// Set by Home's feed, so its Continue Watching and Next Up rows show
    /// series backgrounds while the same rows elsewhere keep episode stills.
    @Entry var showsHomeSeriesBackdrops = false
}
