import Foundation

/// Everything a channel can play, as last read from the server.
struct LiveLineup: Codable, Equatable, Sendable {
    /// Films and series as they sit in the source. A series channel has one.
    var titles: [LiveTitle] = []
    /// Each series' playable episodes in order. A channel with a great many
    /// series holds them for the ones whose turn it is (`LiveRotation`).
    var episodes: [String: [LiveEpisode]] = [:]
    /// Series whose episodes the source itself listed, such as a playlist of
    /// single episodes. Theirs are never read from the server.
    var listedSeries: Set<String> = []
    /// Silo only: each season as it was when its episodes were read, so one
    /// that hasn't changed isn't read again.
    var seasons: [String: [LiveSeasonMark]] = [:]
    /// Films whose length and titles whose logo came from their own read,
    /// because the list left them out. Kept through a refresh.
    var details: [String: LiveTitleDetail] = [:]
    var titlesReadAt: Date
    /// What was on when it left the source, as long as it's still playing
    /// out: a restart, or the viewer's other devices, still find it.
    var leaving: [Leaving] = []
    /// When each series' episodes were read, as series that take turns are
    /// read when theirs comes.
    var episodesReadAt: [String: Date] = [:]

    /// Whether anything here could play if nothing were left out.
    var isPlayable: Bool {
        titles.contains { $0.kind == .movie ? $0.seconds != nil : episodes[$0.id]?.isEmpty == false }
    }

    struct Leaving: Codable, Equatable, Sendable {
        var title: LiveTitle
        var episode: LiveEpisode?

        var contentID: String { episode?.id ?? title.id }
    }

    /// Marks a film, an episode or a whole series watched or unwatched.
    /// False when the ID isn't here or nothing changed.
    mutating func setWatched(_ contentID: String, _ watched: Bool) -> Bool {
        var changed = false
        for index in titles.indices where titles[index].id == contentID && titles[index].isWatched != watched {
            titles[index].isWatched = watched
            changed = true
        }
        defer { if changed { followEpisodes() } }
        for (series, list) in episodes {
            guard series == contentID || list.contains(where: { $0.id == contentID }) else { continue }
            for index in list.indices where series == contentID || list[index].id == contentID {
                guard episodes[series]?[index].isWatched != watched else { continue }
                episodes[series]?[index].isWatched = watched
                // Its counts no longer say which episodes these are.
                seasons[series] = nil
                changed = true
            }
        }
        return changed
    }

    /// A series is watched when all of its episodes are, whatever its own
    /// mark says, so what's counted is what plays.
    mutating func followEpisodes() {
        for index in titles.indices where titles[index].kind == .series {
            guard let list = episodes[titles[index].id], !list.isEmpty else { continue }
            titles[index].isWatched = list.allSatisfy(\.isWatched)
        }
    }

    /// Marks one season. False when nothing changed.
    mutating func setWatched(series: String, season: Int, _ watched: Bool) -> Bool {
        guard let list = episodes[series] else { return false }
        var changed = false
        for index in list.indices where list[index].season == season && list[index].isWatched != watched {
            episodes[series]?[index].isWatched = watched
            changed = true
        }
        if changed {
            seasons[series] = nil
            followEpisodes()
        }
        return changed
    }

    /// Whether anything is marked differently here.
    func hasOtherMarks(than other: LiveLineup) -> Bool {
        titles.map(\.isWatched) != other.titles.map(\.isWatched)
            || episodes.contains { series, list in list.map(\.isWatched) != other.episodes[series]?.map(\.isWatched) }
    }

    /// What a handover names, from everything last read, whether or not it
    /// still plays.
    func programmes(in handover: LiveHandover?, channelID: String) -> [LiveProgramme] {
        (handover?.slots ?? []).compactMap { slot in
            let episode = episodes.values.lazy.compactMap { $0.first { $0.id == slot.contentID } }.first
            let id = episode?.seriesID ?? slot.contentID
            if let title = titles.first(where: { $0.id == id }), episode != nil || title.kind == .movie {
                return LiveProgramme(channelID: channelID, slot, title: title, episode: episode)
            }
            return leaving.first { $0.contentID == slot.contentID }.map {
                LiveProgramme(channelID: channelID, slot, title: $0.title, episode: $0.episode)
            }
        }
    }

    /// Keeps what a handover names once it's no longer listed here.
    mutating func keepLeaving(_ programmes: [LiveProgramme], in handover: LiveHandover?) {
        let named = Set((handover?.slots ?? []).map(\.contentID))
        leaving = named.sorted().compactMap { id in
            guard !contains(id) else { return nil }
            return programmes.first { $0.contentID == id }.map { Leaving(title: $0.title, episode: $0.episode) }
                ?? leaving.first { $0.contentID == id }
        }
    }

    func contains(_ contentID: String) -> Bool {
        titles.contains { $0.id == contentID } || episodes.values.contains { $0.contains { $0.id == contentID } }
    }

    /// The titles with what their own reads added.
    mutating func applyDetails() {
        guard !details.isEmpty else { return }
        for index in titles.indices {
            if let detail = details[titles[index].id] { detail.fill(&titles[index]) }
        }
    }
}

/// One Silo season as it was when its episodes were read.
struct LiveSeasonMark: Codable, Equatable, Sendable {
    let number: Int
    let episodeCount: Int
    let played: Bool
    let watchedCount: Int?
    var readAt: Date

    /// Its names, lengths and pictures can change without its counts.
    static let lifetime: TimeInterval = 7 * 24 * 3600

    /// Whether these counts say everything about which episodes have been
    /// watched. Part-way through a season they don't: one marked unwatched
    /// and another watched add up to the same.
    func stillDescribes(_ season: LiveSeasonMark) -> Bool {
        number == season.number && episodeCount == season.episodeCount && played == season.played
            && watchedCount == season.watchedCount && (played || watchedCount == 0)
            && season.readAt.timeIntervalSince(readAt) < Self.lifetime
    }
}

/// What a title's own page has that its list left out.
struct LiveTitleDetail: Codable, Equatable, Sendable {
    var seconds: Double?
    var logoURL: String?
    var readAt: Date

    func fill(_ title: inout LiveTitle) {
        if title.kind == .movie, title.seconds == nil { title.seconds = seconds }
        if title.logoURL == nil { title.logoURL = logoURL }
    }
}

extension LiveTitle {
    /// A film's length worth scheduling. A length under a minute is a wrong
    /// tag or a placeholder file, and one over a day a mistake.
    static func usableSeconds(_ seconds: Double?) -> Double? {
        guard let seconds, seconds.isFinite, seconds >= 60, seconds <= 24 * 3600 else { return nil }
        return seconds
    }
}

/// Numbers that come out the same on every device and in every version.
/// Swift's own hashing and shuffling change with each launch.
enum LiveHash {
    /// FNV-1a over the text's UTF-8.
    static func of(_ text: String) -> UInt64 {
        text.utf8.reduce(0xCBF2_9CE4_8422_2325) { ($0 ^ UInt64($1)) &* 0x100_0000_01B3 }
    }

    /// SplitMix64's finaliser.
    static func mix(_ value: UInt64) -> UInt64 {
        var z = value &+ 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Which of a channel's options change what it plays and in what shape.
struct LiveVariant: Hashable, Sendable {
    enum Mode: Hashable, Sendable {
        /// Films and series together.
        case mixed
        /// One series, its episodes shuffled.
        case shuffled
        /// One series, its episodes in order.
        case inOrder
    }

    let mode: Mode
    let unwatchedOnly: Bool

    init(isSeries: Bool, options: LiveOptions) {
        mode = !isSeries ? .mixed : options.playsInOrder ? .inOrder : .shuffled
        unwatchedOnly = options.unwatchedOnly
    }

    init(_ channel: LiveChannel) { self.init(isSeries: channel.source.kind == .series, options: channel.options) }
}

/// Where an episode sits in its series.
struct LivePlace: Comparable, Sendable {
    let season: Int
    let number: Int
    let id: String

    init(_ episode: LiveEpisode) {
        season = episode.season
        number = episode.number
        id = episode.id
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.season != rhs.season { return lhs.season < rhs.season }
        if lhs.number != rhs.number { return lhs.number < rhs.number }
        return lhs.id < rhs.id
    }
}

/// A line-up boiled down to numbers the clock can be asked about. Built away
/// from the main actor, as it grows with the library.
///
/// It plays in rounds. A single, which is a film or an episode of a shuffled
/// series, plays once a round. A strand is a series in a mixed channel, or
/// the one series of a channel in order, and gives its next episode each
/// round, so it goes through every season before it begins again.
struct LivePool: Sendable {
    /// For an episode in a series where no length is known at all.
    static let fallbackEpisodeSeconds = 1800

    struct Item: Sendable {
        let contentID: String
        let seconds: Int
        let title: Int
        let episode: Int?
    }

    struct Single: Sendable {
        let id: String
        let key: UInt64
        let item: Item
        /// Which rounds it plays in, when films come round less often than
        /// series do.
        var turn = 0
    }

    struct Strand: Sendable {
        let id: String
        let key: UInt64
        let items: [Item]
        let places: [LivePlace]
        /// The length of everything before each episode, then of them all.
        let sums: [Int]
        /// The episode it joins with in round 0.
        var first = 0

        var total: Int { sums[items.count] }
    }

    let variant: LiveVariant
    let titles: [LiveTitle]
    let episodes: [LiveEpisode]
    private(set) var seed: UInt64
    private(set) var singles: [Single]
    private(set) var strands: [Strand]
    /// Each single plays in one round out of this many.
    let singlesEvery: Int
    /// The length of the singles in the rounds before each turn.
    private(set) var singleSums: [Int]
    /// The same for the same titles and lengths, whatever order they came in.
    let fingerprint: UInt64
    let contentIDs: Set<String>

    func plays(_ contentID: String) -> Bool { contentIDs.contains(contentID) }

    var isEmpty: Bool { singles.isEmpty && strands.isEmpty }

    /// `set` is the part of the source this pool plays, for a channel whose
    /// series take turns.
    init(_ lineup: LiveLineup, variant: LiveVariant, seed: UInt64, rotation: LiveRotation? = nil, set: Int = 0) {
        var singles: [Single] = []
        var strands: [Strand] = []
        var episodes: [LiveEpisode] = []
        let sets = rotation?.sets(for: lineup.titles, seed: seed)
        for (index, title) in lineup.titles.enumerated() {
            if let sets, sets[title.id] != set { continue }
            switch title.kind {
            case .movie:
                guard variant.mode == .mixed, let seconds = title.seconds, !(variant.unwatchedOnly && title.isWatched) else { continue }
                let item = Item(contentID: title.id, seconds: Int(seconds.rounded()), title: index, episode: nil)
                singles.append(Single(id: title.id, key: LiveHash.of(title.id), item: item))
            case .series:
                // Its episodes needn't have been read to know this.
                if variant.unwatchedOnly, title.isWatched { continue }
                let all = (lineup.episodes[title.id] ?? []).sorted { LivePlace($0) < LivePlace($1) }
                let lengths = EpisodeLengths(all)
                let playing = all.enumerated().filter { !(variant.unwatchedOnly && $0.element.isWatched) }
                guard !playing.isEmpty else { continue }
                let items = playing.map { offset, episode in
                    Item(contentID: episode.id, seconds: lengths.seconds(episode), title: index, episode: episodes.count + offset)
                }
                // All of them, as one that has just been watched may still be
                // on (`LiveHandover`).
                episodes += all
                if variant.mode == .shuffled {
                    singles += items.map { Single(id: $0.contentID, key: LiveHash.of($0.contentID), item: $0) }
                } else {
                    let sums = items.reduce(into: [0]) { $0.append($0[$0.count - 1] + $1.seconds) }
                    strands.append(Strand(id: title.id, key: LiveHash.of(title.id), items: items, places: playing.map { LivePlace($0.element) }, sums: sums))
                }
            }
        }
        self.variant = variant
        self.seed = seed
        self.singles = singles
        self.strands = strands
        self.episodes = episodes
        titles = lineup.titles
        singlesEvery = strands.isEmpty ? 1 : rotation?.filmsEvery ?? 1
        singleSums = []
        let items = singles.map(\.item) + strands.flatMap(\.items)
        contentIDs = Set(items.map(\.contentID))
        // Unwatched Only starts each series elsewhere, so it isn't the same
        // even while nothing has been watched.
        fingerprint = items.reduce(variant.unwatchedOnly ? 1 : 0) {
            $0 &+ LiveHash.mix(LiveHash.of($1.contentID) ^ UInt64($1.seconds))
        }
        deal()
    }

    /// The same titles under another seed.
    func shuffled(_ seed: UInt64) -> LivePool {
        guard seed != self.seed else { return self }
        var pool = self
        pool.seed = seed
        pool.deal()
        return pool
    }

    /// What the seed decides once, ahead of any round.
    private mutating func deal() {
        // Each series joins a mixed channel somewhere of its own rather than
        // always at its first episode. One in order, or down to what hasn't
        // been watched, begins at the beginning.
        let joinsAnywhere = variant.mode == .mixed && !variant.unwatchedOnly
        for index in strands.indices {
            let roll = LiveHash.mix(strands[index].key ^ LiveHash.mix(seed ^ 0x5EED))
            strands[index].first = joinsAnywhere ? Int(roll % UInt64(strands[index].items.count)) : 0
        }
        var byTurn = [Int](repeating: 0, count: singlesEvery)
        for index in singles.indices {
            let turn = singlesEvery == 1 ? 0 : Int(LiveHash.mix(singles[index].key ^ LiveHash.mix(seed ^ 0xF11F)) % UInt64(singlesEvery))
            singles[index].turn = turn
            byTurn[turn] += singles[index].item.seconds
        }
        singleSums = byTurn.reduce(into: [0]) { $0.append($0[$0.count - 1] + $1) }
    }
}

/// How a channel with a great many series gets through them all without
/// reading them all: its titles are split into sets, and the sets take turns
/// of a fixed length. Each set keeps its own time and picks up where its last
/// turn ended, so only the sets on now and next are ever needed.
///
/// It's kept with the channel rather than worked out from the library each
/// time, because a turn that changed length would move everything.
struct LiveRotation: Codable, Hashable, Sendable {
    /// The most series a channel plays without taking turns.
    static let seriesLimit = 24
    /// So the set on now and the next are never more than that together.
    static let seriesPerSet = 12
    /// How many a set is meant to have. The room left over lets a series
    /// join or leave without the others changing sets.
    private static let usualPerSet = 10
    /// A turn is long enough that the guide never reaches past the next one.
    static let shortestTurn = 48 * 3600
    let sets: Int
    /// The length of a turn, in seconds.
    let turn: Int
    /// Films play in one round out of this many, so a set with few of them
    /// doesn't repeat one within its turn.
    let filmsEvery: Int

    /// One set hands over to the next somewhere in the first eighth of its
    /// turn, where the end of a title and the start of another come closest.
    var handover: Int { turn / 8 }

    /// Nil when everything fits in one set.
    init?(_ titles: [LiveTitle]) {
        let series = titles.lazy.filter { $0.kind == .series }.count
        guard series > Self.seriesLimit else { return nil }
        sets = (series + Self.usualPerSet - 1) / Self.usualPerSet
        let films = Int(titles.reduce(0) { $0 + ($1.seconds ?? 0) }) / sets
        // About one round: every film in the set and half an hour a series.
        turn = max(Self.shortestTurn, films + series / sets * 1800)
        let round = max(1, series / sets) * 1200
        filmsEvery = films == 0 ? 1 : max(1, (turn - films + round - 1) / round)
    }

    /// Whether it still suits the library. It isn't replaced for every
    /// series that comes or goes, as that starts the turns again.
    func suits(_ titles: [LiveTitle]) -> Bool {
        let series = titles.lazy.filter { $0.kind == .series }.count
        return series >= sets * Self.usualPerSet / 2 && series <= sets * Self.seriesPerSet
    }

    /// Which set each title is in. Each has one of its own by its ID and the
    /// seed. A series whose set is full takes the next with room, so no set
    /// ever holds more than `seriesPerSet`, and one that comes or goes moves
    /// few others. Films cost no reads, so theirs aren't counted.
    func sets(for titles: [LiveTitle], seed: UInt64) -> [String: Int] {
        let salt = LiveHash.mix(seed ^ 0x5E75)
        let ranked = titles.map { (title: $0, rank: LiveHash.mix(LiveHash.of($0.id) ^ salt)) }
            .sorted { $0.rank != $1.rank ? $0.rank < $1.rank : $0.title.id < $1.title.id }
        var held = [Int](repeating: 0, count: sets)
        var result: [String: Int] = [:]
        for (title, rank) in ranked where result[title.id] == nil {
            var set = Int(rank % UInt64(sets))
            if title.kind == .series {
                set = (0..<sets).lazy.map { (set + $0) % sets }.first { held[$0] < Self.seriesPerSet } ?? set
                held[set] += 1
            }
            result[title.id] = set
        }
        return result
    }
}

/// An episode's length, or its season's middle one when the server doesn't
/// know it, or the series'.
private struct EpisodeLengths {
    private let seasons: [Int: Double]
    private let series: Double?

    init(_ episodes: [LiveEpisode]) {
        guard episodes.contains(where: { $0.seconds == nil }) else {
            seasons = [:]
            series = nil
            return
        }
        func middle(_ values: [Double]) -> Double? {
            values.isEmpty ? nil : values.sorted()[values.count / 2]
        }
        seasons = Dictionary(grouping: episodes, by: \.season).compactMapValues { middle($0.compactMap(\.seconds)) }
        series = middle(episodes.compactMap(\.seconds))
    }

    func seconds(_ episode: LiveEpisode) -> Int {
        let known = episode.seconds ?? seasons[episode.season] ?? series
        return known.map { Int($0.rounded()) } ?? LivePool.fallbackEpisodeSeconds
    }
}
