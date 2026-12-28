import Foundation

/// What the picker opens on: this viewer's own titles, then well-known ones.
///
/// What they're watching comes from Home's rows and what's well known from
/// Home's studio index, both already on the device. What they've watched and
/// their two lists take one small request each.
struct LiveTaste: Sendable {
    /// The viewer's own titles from the strongest sign of liking something to
    /// the weakest.
    struct Own: Sendable {
        var watching: [LiveTitle] = []
        /// The last watched first.
        var watched: [LiveTitle] = []
        var favourites: [LiveTitle] = []
        var watchlist: [LiveTitle] = []

        var all: [[LiveTitle]] { [watching, watched, favourites, watchlist] }
    }

    private(set) var own: Own
    /// The best known first.
    private(set) var known: [LiveTitle]

    /// Series put ahead of the A to Z list, of each sort.
    static let ownSeries = 60
    static let knownSeries = 40
    /// Titles whose casts are read for the first people offered, and how many
    /// of those are kept for well-known ones.
    static let castTitles = 24
    static let knownCastTitles = 6
    static let people = 40

    init(own: Own, known: [LiveTitle]) {
        self.own = own
        self.known = known.filter { !Self.isUnscripted($0) }
    }

    var isEmpty: Bool { known.isEmpty && own.all.allSatisfy(\.isEmpty) }
    var titles: [LiveTitle] { own.all.flatMap { $0 } + known }

    /// Adds what the library on the device knows about each title: a watched
    /// episode names its series, but not what it's about.
    mutating func fill(from library: [String: LiveTitle]) {
        func filled(_ list: [LiveTitle]) -> [LiveTitle] {
            list.map { title in library[title.id].map { title.filled(from: $0) } ?? title }
        }
        own = Own(watching: filled(own.watching), watched: filled(own.watched),
                  favourites: filled(own.favourites), watchlist: filled(own.watchlist))
        known = filled(known)
    }

    /// The series to put first: watching, watched, favourites and watchlist
    /// in turn, then the well-known ones, each once. One without a poster
    /// waits for its place in the A to Z list.
    var series: [LiveTitle] {
        var seen = Set<String>()
        func fresh(_ list: [LiveTitle], _ limit: Int) -> [LiveTitle] {
            // Not lazily: that would ask twice whether each was new.
            Array(list.filter { $0.kind == .series && !$0.title.isEmpty && $0.posterURL?.isEmpty == false }
                .filter { seen.insert($0.id).inserted }.prefix(limit))
        }
        return fresh(own.all.flatMap { $0 }, Self.ownSeries) + fresh(known, Self.knownSeries)
    }

    /// A title whose cast is worth reading.
    struct Pick: Sendable {
        let title: LiveTitle
        let isOwn: Bool
    }

    /// The titles whose leads are offered: one from each of the viewer's
    /// lists in turn, so a long history doesn't crowd out their favourites,
    /// then well-known ones.
    func picks(limit: Int = castTitles, known kept: Int = knownCastTitles) -> [Pick] {
        var seen = Set<String>()
        let mine = Self.inTurn(own.all).filter { seen.insert($0.id).inserted }
        let others = known.filter { seen.insert($0.id).inserted }
        let first = mine.prefix(limit - min(kept, others.count))
        return first.map { Pick(title: $0, isOwn: true) } + others.prefix(limit - first.count).map { Pick(title: $0, isOwn: false) }
    }

    /// The first of each list, then the second of each.
    static func inTurn(_ lists: [[LiveTitle]]) -> [LiveTitle] {
        (0..<(lists.map(\.count).max() ?? 0)).flatMap { index in lists.compactMap { $0.indices.contains(index) ? $0[index] : nil } }
    }

    /// Well-known titles from the studio index, whose lists are in TMDb's
    /// trending and popularity order. The brands take turns, or the first one
    /// would fill the list.
    static func wellKnown(_ brands: [StudioNetworkResult], perList: Int = 12) -> [LiveTitle] {
        func turns(_ lists: KeyPath<StudioNetworkResult, [BrowseItem]?>...) -> [LiveTitle] {
            inTurn(brands.flatMap { brand in
                lists.map { list in
                    (brand[keyPath: list] ?? []).lazy.filter { brand.leftOutOfRows?.contains($0.contentId) != true }
                        .prefix(perList).compactMap(LiveTitle.init)
                }
            })
        }
        return turns(\.trendingSeries, \.trendingMovies) + turns(\.popularSeries, \.popularMovies)
    }

    /// Unscripted television is popular too, but nobody picks its hosts and
    /// contestants for a channel. The viewer's own is never left out.
    private static func isUnscripted(_ title: LiveTitle) -> Bool {
        title.genres.contains { unscripted.contains($0.lowercased()) }
    }

    private static let unscripted: Set<String> = [
        "reality", "reality-tv", "reality tv", "talk", "talk show", "talk-show", "news", "game show", "game-show",
        "documentary", "sport", "sports", "wrestling", "award show", "awards show",
    ]

    // MARK: People

    /// Who's in these titles, the viewer's own first: those in more than one,
    /// then by billing, so each title's lead comes before anyone's second.
    /// People without a photo are left out. No server says with a cast how
    /// many of the library's titles each person is in.
    static func leads(of casts: [(pick: Pick, cast: [CastMember])], limit: Int = people) -> [(member: CastMember, id: Int, titles: [LiveTitle])] {
        struct Lead {
            var member: CastMember
            var isOwn: Bool
            var billing: Int
            var picks: [Int]
        }
        var leads: [Int: Lead] = [:]
        for (index, entry) in casts.enumerated() {
            var inTitle = Set<Int>()
            for (billing, member) in entry.cast.prefix(6).enumerated() {
                guard let id = member.personId.flatMap({ Int($0) }), inTitle.insert(id).inserted else { continue }
                var lead = leads[id] ?? Lead(member: member, isOwn: false, billing: billing, picks: [])
                if lead.member.photoUrl?.isEmpty != false { lead.member = member }
                lead.isOwn = lead.isOwn || entry.pick.isOwn
                lead.billing = min(lead.billing, billing)
                lead.picks.append(index)
                leads[id] = lead
            }
        }
        let ranked = leads.filter { $0.value.member.photoUrl?.isEmpty == false }.sorted { lhs, rhs in
            let left = lhs.value, right = rhs.value
            if left.isOwn != right.isOwn { return left.isOwn }
            if left.picks.count != right.picks.count { return left.picks.count > right.picks.count }
            if left.billing != right.billing { return left.billing < right.billing }
            return left.picks[0] != right.picks[0] ? left.picks[0] < right.picks[0] : lhs.key < rhs.key
        }
        return ranked.prefix(limit).map { id, lead in (lead.member, id, lead.picks.map { casts[$0].pick.title }) }
    }
}

private extension StudioNetworkResult {
    var popularSeries: [BrowseItem]? { series }
    var popularMovies: [BrowseItem]? { movies }
}

extension LiveTitle {
    /// This title with what it lacks from another copy of it. The library's
    /// artwork is asked for at the size this device shows, so it goes first
    /// unless its link has run out.
    func filled(from library: LiveTitle) -> LiveTitle {
        func artwork(_ own: String?, _ theirs: String?) -> String? {
            guard let theirs, !theirs.isEmpty, (SiloAPICompatibility.artworkExpiry(theirs) ?? .distantFuture) > .now else { return own }
            return theirs
        }
        var title = library
        title.posterURL = artwork(posterURL, library.posterURL)
        title.backdropURL = artwork(backdropURL, library.backdropURL)
        title.posterThumbhash = library.posterThumbhash ?? posterThumbhash
        title.backdropThumbhash = library.backdropThumbhash ?? backdropThumbhash
        title.logoURL = logoURL ?? library.logoURL
        title.overview = library.overview ?? overview
        if title.genres.isEmpty { title.genres = genres }
        title.isWatched = isWatched
        return title
    }

    /// The film or series behind something on Home. An episode's own picture
    /// isn't its series' poster, so it's only taken when the server says so.
    init?(watching item: SectionItem) {
        if VividMediaType.isSeries(item.type) || item.type.lowercased() == "movie" {
            self.init(
                id: item.contentId, kind: VividMediaType.isSeries(item.type) ? .series : .movie, title: item.title, year: item.year,
                overview: item.overview, genres: item.genres ?? [], posterURL: item.posterUrl, posterThumbhash: item.posterThumbhash,
                backdropURL: item.backdropUrl, backdropThumbhash: item.backdropThumbhash, logoURL: item.logoUrl
            )
        } else {
            guard let series = item.seriesId, !series.isEmpty else { return nil }
            let hasPoster = item.posterIsEpisodeStill == false
            self.init(
                id: series, kind: .series, title: item.seriesTitle ?? "", posterURL: hasPoster ? item.posterUrl : nil,
                posterThumbhash: hasPoster ? item.posterThumbhash : nil, backdropURL: item.seriesBackdropUrl,
                backdropThumbhash: item.seriesBackdropThumbhash, logoURL: item.logoUrl
            )
        }
    }
}

extension LiveTitlePage.Row {
    /// The film or series behind a row of the viewer's history or lists. Nil
    /// for one whose watches have all been taken back: Silo keeps the play.
    func ownTitle(isNative: Bool) -> LiveTitle? {
        if userState?.played == false, userState?.watchedCount == 0 { return nil }
        if let title = liveTitle(isNative: isNative) { return title }
        if let series = liveEpisode(isNative: isNative)?.series { return series }
        guard type.lowercased() == "season", let seriesId, !seriesId.isEmpty else { return nil }
        return LiveTitle(id: seriesId, kind: .series, title: seriesTitle ?? "", backdropURL: backdropUrl, logoURL: logoUrl)
    }
}
