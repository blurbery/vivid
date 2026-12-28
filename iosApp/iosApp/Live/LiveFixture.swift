#if DEBUG
import Foundation

/// Stands in for the server while Live's screens are built, with the
/// mock-up's own library. Launch with `VIVID_LIVE_FIXTURE` set to the path of
/// a fixture file. Never in a release build.
@MainActor
final class LiveFixture {
    static let shared: LiveFixture? = {
        guard let path = LiveFixturePlayer.setting("VIVID_LIVE_FIXTURE"),
              let data = FileManager.default.contents(atPath: path),
              let library = try? JSONDecoder().decode(Library.self, from: data) else { return nil }
        return LiveFixture(library)
    }()

    struct Library: Decodable {
        struct Source: Decodable {
            let kind: LiveSource.Kind
            let id: String
            let name: String
            let titles: [String]
        }
        let titles: [LiveTitle]
        let episodes: [LiveEpisode]
        let sources: [Source]
        let channels: [String]
    }

    private let titles: [String: LiveTitle]
    private let episodes: [String: [LiveEpisode]]
    let candidates: [LiveCandidate]
    private let titleIDs: [String: [String]]
    private(set) var startingChannels: [LiveChannel] = []

    private init(_ library: Library) {
        let titles = Dictionary(uniqueKeysWithValues: library.titles.map { ($0.id, $0) })
        self.titles = titles
        episodes = Dictionary(grouping: library.episodes, by: \.seriesID)
        var candidates: [LiveCandidate] = []
        var titleIDs: [String: [String]] = [:]
        for entry in library.sources {
            let source: LiveSource = switch entry.kind {
            case .collection: .collection(id: entry.id, kind: .regular, libraryID: 1)
            case .series: .series(id: entry.id)
            case .studio: .studio(brandID: entry.id)
            case .person: .person(id: Int(entry.id) ?? 0, nativeID: nil)
            }
            let posters = entry.titles.prefix(3).compactMap { titles[$0]?.posterURL }.map { LiveCandidate.Artwork(url: $0) }
            let count = entry.kind == .series ? episodes[entry.id]?.count : entry.titles.count
            // Series and people come with what's in them, as they do from a
            // server. Collections and studios are looked at as they appear.
            let own = entry.titles.compactMap { titles[$0] }
            let contents: LiveCandidate.Contents? = switch entry.kind {
            case .series: own.first.map(LiveCandidate.Contents.init(series:))
            case .person: .init(own, count: nil, isWhole: true)
            case .collection, .studio: nil
            }
            candidates.append(LiveCandidate(source: source, name: entry.name, posters: posters, count: count, contents: contents))
            titleIDs[source.channelID] = entry.titles
        }
        self.candidates = candidates
        self.titleIDs = titleIDs
        let wanted = LiveFixturePlayer.setting("VIVID_LIVE_FIXTURE_CHANNELS").flatMap(Int.init) ?? library.channels.count
        let order = library.channels + library.sources.map(\.id).filter { !library.channels.contains($0) }
        let anchor = Calendar.current.startOfDay(for: .now)
        startingChannels = order.prefix(wanted).enumerated().compactMap { index, id in
            guard let candidate = candidates.first(where: { $0.source.channelID.hasSuffix(".\(id)") }) else { return nil }
            return LiveChannel(source: candidate.source, sourceName: candidate.name, seed: UInt64(index + 7), anchor: anchor)
        }
    }

    /// The first few titles, as a server's page of six would give them.
    func look(at source: LiveSource) -> LiveCandidate.Look {
        let ids = titleIDs[source.channelID] ?? []
        let first = ids.prefix(6).compactMap { titles[$0] }
        let posters = first.compactMap(\.posterURL).prefix(3).map { LiveCandidate.Artwork(url: $0) }
        return .init(posters: posters, contents: .init(first, count: ids.count, isWhole: ids.count <= 6))
    }

    /// Runs the real store on this library. Nothing is read from or saved to
    /// the device or iCloud.
    var environment: LiveEnvironment {
        let titles = titles, episodes = episodes, titleIDs = titleIDs, candidates = candidates
        let saved = Saved(startingChannels)
        let server = LiveServer(
            signIn: { nil },
            listing: { source, _ in .init(titles: (titleIDs[source.channelID] ?? []).compactMap { titles[$0] }) },
            episodes: { series, _, _ in .init(episodes: episodes[series] ?? []) },
            title: { id, _ in
                guard let title = titles[id] else { throw HTTPError.http(statusCode: 404, body: nil) }
                return title
            },
            season: { _, _ in nil },
            look: { source, _ in await self.look(at: source) },
            series: { query, _, _, _ in
                .init(candidates: candidates.filter { $0.source.kind == .series && Self.matches($0, query) }, nextOffset: 0, hasMore: false)
            },
            people: { query, _ in candidates.filter { $0.source.kind == .person && Self.matches($0, query) } },
            own: { _ in .init(watched: titles.values.filter(\.isWatched).sorted { $0.id < $1.id }) },
            bestRated: { _ in [] },
            leads: { _, _, _ in candidates.filter { $0.source.kind == .person } },
            playlists: { _ in [] }
        )
        return LiveEnvironment(
            scope: { LiveScope(server: "fixture", profile: "fixture") }, server: server, disk: LiveDiskCache(folder: nil),
            load: { _ in saved.data }, save: { data, _ in saved.data = data }
        )
    }

    private nonisolated static func matches(_ candidate: LiveCandidate, _ query: String) -> Bool {
        query.isEmpty || candidate.name.localizedStandardContains(query)
    }

    /// The channel list, for as long as the app runs.
    @MainActor
    private final class Saved {
        var data: Data?

        init(_ channels: [LiveChannel]) {
            var document = LiveChannelsDocument()
            for channel in channels { document.set(channel) }
            data = document.encoded
        }
    }
}
#endif
