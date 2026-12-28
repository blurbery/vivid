#if DEBUG
import Foundation

/// Stands in for the server while Live's screens are built, with the
/// mock-up's own library. Launch with `VIVID_LIVE_FIXTURE` set to the path of
/// a fixture file. Never in a release build.
@MainActor
final class LiveFixture {
    static let shared: LiveFixture? = {
        guard let path = ProcessInfo.processInfo.environment["VIVID_LIVE_FIXTURE"],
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
    private var plans: [String: [LiveProgramme]] = [:]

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
            candidates.append(LiveCandidate(source: source, name: entry.name, posters: posters, count: count))
            titleIDs[source.channelID] = entry.titles
        }
        self.candidates = candidates
        self.titleIDs = titleIDs
        let environment = ProcessInfo.processInfo.environment
        let wanted = environment["VIVID_LIVE_FIXTURE_CHANNELS"].flatMap(Int.init) ?? library.channels.count
        let order = library.channels + library.sources.map(\.id).filter { !library.channels.contains($0) }
        let anchor = Calendar.current.startOfDay(for: .now)
        startingChannels = order.prefix(wanted).enumerated().compactMap { index, id in
            guard let candidate = candidates.first(where: { $0.source.channelID.hasSuffix(".\(id)") }) else { return nil }
            return LiveChannel(source: candidate.source, sourceName: candidate.name, seed: UInt64(index + 7), anchor: anchor)
        }
    }

    func draft(_ candidate: LiveCandidate, editing: LiveChannel?) -> LiveDraft {
        let own = (titleIDs[candidate.id] ?? []).compactMap { titles[$0] }
        let isSeries = candidate.source.kind == .series
        let list = isSeries ? own.first.flatMap { episodes[$0.id] } ?? [] : []
        let seconds = own.reduce(0) { sum, title in
            sum + (title.seconds ?? (episodes[title.id] ?? []).reduce(0) { $0 + ($1.seconds ?? 0) })
        }
        return LiveDraft(candidate: candidate, titles: own, episodes: list, count: isSeries ? list.count : own.count,
                         totalSeconds: seconds, seed: editing?.seed ?? 11,
                         anchor: editing?.anchor ?? Calendar.current.startOfDay(for: .now), editing: editing)
    }

    func plan(_ channel: LiveChannel) -> [LiveProgramme] {
        let key = "\(channel.id)|\(channel.seed)|\(channel.anchor)|\(channel.options.hashValue)"
        if let plan = plans[key] { return plan }
        var pool = (titleIDs[channel.id] ?? []).compactMap { titles[$0] }
        if channel.options.unwatchedOnly {
            let fresh = pool.filter { !$0.isWatched }
            if !fresh.isEmpty { pool = fresh }
        }
        var state = channel.seed &+ 0x9E37_79B9
        func roll(_ limit: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(limit))
        }
        var plan: [LiveProgramme] = []
        var time = channel.anchor
        var next: [String: Int] = [:]
        let end = Date.now.addingTimeInterval(48 * 3600)
        while time < end, !pool.isEmpty {
            var round: [(LiveTitle, LiveEpisode?)] = []
            if channel.source.kind == .series, let series = pool.first {
                round = (episodes[series.id] ?? []).map { (series, $0) }
            } else {
                round = pool.map { title in
                    guard let list = episodes[title.id], !list.isEmpty else { return (title, nil) }
                    let index = next[title.id, default: roll(list.count)]
                    next[title.id] = index + 1
                    return (title, list[index % list.count])
                }
            }
            if !channel.options.playsInOrder {
                for index in stride(from: round.count - 1, to: 0, by: -1) { round.swapAt(index, roll(index + 1)) }
            }
            for (title, episode) in round {
                let seconds = episode?.seconds ?? title.seconds ?? 3600
                let finish = time.addingTimeInterval(seconds)
                plan.append(LiveProgramme(channelID: channel.id, start: time, end: finish, title: title, episode: episode))
                time = finish
            }
        }
        if channel.options.tonightsFilm, let evening = Calendar.current.date(bySettingHour: 20, minute: 30, second: 0, of: .now),
           let index = plan.firstIndex(where: { $0.episode == nil && $0.start >= evening }) {
            plan[index].isTonightsFilm = true
        }
        plans[key] = plan
        return plan
    }
}
#endif
