import CryptoKit
import Foundation

/// One run through the current profile's filtered catalogue. Discard this
/// value when the profile, source or filters change.
struct MovieChoice {
    let maxMinutes: Int?
    let genre: String?
    let unwatched: Bool
    let language: Language?
    let mediaType: BrowseMediaType
    let studio: String?
    let network: String?

    enum Language: Equatable {
        case original(String)
        case audio(String)

        // ISO 639-1, 639-2 and regional tags can describe the same language.
        static func base(_ code: String?) -> String? {
            guard let code else { return nil }
            let value = PlaybackLanguageOption.languageIdentity(code.trimmingCharacters(in: .whitespacesAndNewlines))
            guard let base = value.split(separator: "-").first, base != "und", base != "mul", base != "zxx" else { return nil }
            return String(base)
        }
    }

    struct Interests {
        enum Evidence: Equatable {
            case watchlist, favourite, savedGenre(String), watchedGenre(String)
            case studio(String), network(String), highlyRated
        }

        let savedIDs: Set<String>
        let favouriteIDs: Set<String>
        let watchedIDs: Set<String>
        let genres: [String: Int]
        private let combinations: [Set<String>]
        private let watchedGenres: [String: Int]
        private let savedBrands: Set<String>
        private let watchedBrands: Set<String>

        init(saved: [BrowseItem] = [], favourites: [BrowseItem] = [], watched: [BrowseItem] = []) {
            savedIDs = Set(saved.map(\.contentId))
            favouriteIDs = Set(favourites.map(\.contentId))
            watchedIDs = Set(watched.map(\.contentId))
            // Count each franchise once. A genre combination needs to have
            // appeared on a single title the viewer actually chose.
            let selected = saved + favourites
            var families = [String: Set<String>]()
            var pairs = Set<Set<String>>()
            for item in selected {
                let keys = Self.genreKeys(item)
                let family = MovieChoice.family(item)
                for genre in keys { families[genre, default: []].insert(family) }
                if keys.count > 1 { pairs.insert(keys) }
            }
            genres = families.mapValues { $0.count }
            combinations = Array(pairs)
            var viewed = [String: Set<String>]()
            for item in watched {
                for genre in Self.genreKeys(item) {
                    viewed[genre, default: []].insert(MovieChoice.family(item))
                }
            }
            watchedGenres = viewed.mapValues { $0.count }
            let matcher = StudiosNetworksStore.tagMatcher
            savedBrands = Set(selected.flatMap { matcher.brandIDs(for: $0) })
            watchedBrands = Set(watched.flatMap { matcher.brandIDs(for: $0) })
        }

        private static func key(_ value: String) -> String {
            value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }

        private static func genreKeys(_ item: BrowseItem) -> Set<String> {
            Set((item.genres ?? []).map(key)).subtracting([""])
        }

        func evidence(for item: BrowseItem) -> Evidence? { evaluate(item).evidence }

        func score(_ item: BrowseItem) -> Int { evaluate(item).score }

        private func evaluate(_ item: BrowseItem) -> (score: Int, evidence: Evidence?) {
            var reason: Evidence?
            var points = 0
            let names = (item.genres ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            let keys = Self.genreKeys(item)
            if let genre = names.max(by: { genres[Self.key($0), default: 0] < genres[Self.key($1), default: 0] }),
               let count = genres[Self.key(genre)] {
                points += 2 + min(count, 3)
                if keys.count > 1, combinations.contains(where: { $0.intersection(keys).count >= 2 }) {
                    points += 2
                }
                reason = .savedGenre(genre)
            } else if let genre = names.max(by: {
                watchedGenres[Self.key($0), default: 0] < watchedGenres[Self.key($1), default: 0]
            }), let views = watchedGenres[Self.key(genre)] {
                points += min(views, 3)
                reason = .watchedGenre(genre)
            }

            let brands = StudiosNetworksStore.tagMatcher.brandIDs(for: item)
            if let id = brands.first(where: savedBrands.contains) ?? brands.first(where: watchedBrands.contains),
               let brand = StudiosNetworksStore.catalogue.first(where: { $0.id == id }) {
                points += savedBrands.contains(id) ? 2 : 1
                if reason == nil { reason = brand.kind == .studio ? .studio(brand.name) : .network(brand.name) }
            }
            // List membership is evidence about other titles. Never reward
            // a title for matching its own genres or production company.
            if savedIDs.contains(item.contentId) || item.userState?.inWatchlist == true {
                points = 0
                reason = .watchlist
            } else if favouriteIDs.contains(item.contentId) || item.userState?.isFavorite == true {
                points = 0
                reason = .favourite
            }
            if let rating = item.ratingTmdb, (7...10).contains(rating) {
                points += rating >= 8 ? 2 : 1
                reason = reason ?? .highlyRated
            }
            if watchedIDs.contains(item.contentId) || item.userState?.played == true { points -= 14 }
            return (points, reason)
        }
    }

    /// Device-local feedback. Scope the hashes as well as the defaults key
    /// so the same title has different identifiers for different viewers.
    struct Feedback {
        private let defaults: UserDefaults
        private let key: String
        private var hidden: [String: String]
        private var families: Set<String>

        init(serverID: String, profileID: String, defaults: UserDefaults = .standard) {
            self.defaults = defaults
            let scope = Self.digest("\(serverID.utf8.count):\(serverID)\(profileID)")
            let key = "vivid.movieChoice.feedback.v1." + scope
            self.key = key
            let entries = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
            hidden = entries
            families = Set(entries.values)
        }

        private static func digest(_ value: String) -> String {
            Data(SHA256.hash(data: Data(value.utf8))).base64EncodedString()
        }

        var isEmpty: Bool { hidden.isEmpty }

        func contains(_ movie: BrowseItem) -> Bool {
            !isEmpty && hidden[Self.digest(key + ".id." + movie.contentId)] != nil
        }

        func isRelated(_ movie: BrowseItem) -> Bool {
            !isEmpty && families.contains(Self.digest(key + ".family." + MovieChoice.family(movie)))
        }

        mutating func hide(_ movie: BrowseItem) {
            guard !movie.contentId.isEmpty else { return }
            // Another window may have hidden a movie or reset this profile.
            hidden = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
            hidden[Self.digest(key + ".id." + movie.contentId)] = Self.digest(key + ".family." + MovieChoice.family(movie))
            families = Set(hidden.values)
            defaults.set(hidden, forKey: key)
        }

        mutating func reset() {
            hidden.removeAll()
            families.removeAll()
            defaults.removeObject(forKey: key)
        }
    }

    var feedback: Feedback?
    // Use the same aliases, company prefixes and network tags as the
    // Studios & Networks grid. Only the selected brands need ID sets.
    struct Brands {
        private var ids = Set<String>()
        private(set) var studioTags = [String: Set<String>]()
        private(set) var networkTags = [String: Set<String>]()

        mutating func include(studios: [String], networks: [String], cached: [String: [String]] = [:]) {
            for (id, matches) in cached where !matches.isEmpty { ids.insert(id) }
            for tag in Set(studios) {
                for id in StudiosNetworksStore.tagMatcher.brandIDs(studios: [tag], networks: []) {
                    ids.insert(id)
                    studioTags[id, default: []].insert(tag)
                }
            }
            for tag in Set(networks) {
                for id in StudiosNetworksStore.tagMatcher.brandIDs(studios: [], networks: [tag]) {
                    ids.insert(id)
                    networkTags[id, default: []].insert(tag)
                }
            }
        }

        func labels(_ kind: StudioNetworkBrand.Kind) -> [String] {
            StudiosNetworksStore.catalogue.filter { $0.kind == kind && ids.contains($0.id) }.map(\.name)
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        }

        static func id(_ name: String?) -> String? {
            guard let name else { return nil }
            return StudiosNetworksStore.catalogue.first { $0.name == name }?.id
        }
    }

    var studioMatches = Set<String>()
    var networkMatches = Set<String>()

    private func matchesBrands(id: String, studios: [String], networks: [String], allowMissing: Bool) -> Bool {
        guard studio != nil || network != nil else { return true }
        let tags = StudiosNetworksStore.tagMatcher.brandIDs(studios: studios, networks: networks)
        if let studio, !studioMatches.contains(id), !(allowMissing && studios.isEmpty),
           !tags.contains(Brands.id(studio) ?? "") { return false }
        if let network, !networkMatches.contains(id), !(allowMissing && networks.isEmpty),
           !tags.contains(Brands.id(network) ?? "") { return false }
        return true
    }

    var interests = Interests()
    var prefersDiscovery = true
    // Keep recent identifiers, grouping keys and the next mixed pick in memory.
    // The model shares this value across pushes for the same signed-in viewer.
    struct History {
        fileprivate var ids: [String] = []
        fileprivate var families: [String] = []
        fileprivate var nextMixedType: BrowseMediaType?
    }
    var history = History()
    private var tried = Set<String>()

    init(maxMinutes: Int? = nil, genre: String? = nil, unwatched: Bool = false, language: Language? = nil,
         mediaType: BrowseMediaType = .mixed, studio: String? = nil, network: String? = nil) {
        self.maxMinutes = maxMinutes
        self.genre = genre
        self.unwatched = unwatched
        self.language = language
        self.mediaType = mediaType
        self.studio = studio
        self.network = network
    }

    private func acceptsType(_ type: String) -> Bool {
        if type == "movie" { return mediaType != .series }
        return mediaType != .movie && VividMediaType.isSeries(type)
    }

    // Silo can report a metadata match on the row and an empty status
    // on detail. The selected file below establishes playback eligibility.
    private static func acceptsStatus(_ status: String?) -> Bool {
        switch status?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case nil, "", "matched", "available": true
        default: false
        }
    }

    /// The catalogue query filters by watched status. Some responses omit
    /// user state, but a known played title must never slip through.
    func matches(_ item: BrowseItem) -> Bool {
        guard acceptsType(item.type), !item.contentId.isEmpty,
              Self.acceptsStatus(item.status), feedback?.contains(item) != true,
              !unwatched || (item.userState?.played != true && !interests.watchedIDs.contains(item.contentId)) else { return false }
        if case .original(let wanted) = language, let actual = Language.base(item.originalLanguage),
           actual != Language.base(wanted) { return false }
        if let genre, item.genres?.contains(genre) != true { return false }
        guard matchesBrands(id: item.contentId, studios: item.studios ?? [], networks: item.networks ?? [],
                            allowMissing: true) else { return false }
        if item.type == "movie", let maxMinutes {
            guard let minutes = item.runtime, minutes > 0, minutes <= maxMinutes else { return false }
        }
        return true
    }

    // Group numbered sequels, subtitles and event series. A short
    // organisation name can precede either a number or a named event
    // (for example, UFC 300 and UFC Fight Night).
    static func family(_ movie: BrowseItem) -> String {
        let title = movie.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = title.prefix { $0.isLetter }
        if (3...4).contains(prefix.count), prefix.allSatisfy({ $0.isUppercase }),
           !["THE", "AND", "THIS", "THAT"].contains(String(prefix)) {
            return prefix.lowercased()
        }
        let stem = title.lowercased().prefix { !$0.isNumber && $0 != ":" }
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        return stem.count >= 3 && stem != "the" ? stem : title.lowercased()
    }

    func hasFreshFamily(in items: [BrowseItem]) -> Bool {
        items.contains { eligible($0) && !history.families.contains(Self.family($0)) && feedback?.isRelated($0) != true }
    }

    func needsOtherType(in items: [BrowseItem]) -> Bool {
        guard mediaType == .mixed, let wanted = history.nextMixedType else { return false }
        return !items.contains { eligible($0) && ($0.type == "movie") == (wanted == .movie) }
    }

    // Look beyond a page dominated by one series while there is still
    // room in the bounded pool. Stop as soon as two fresh groups exist.
    func hasVariety(in items: [BrowseItem]) -> Bool {
        var first: String?
        for item in items where feedback?.isRelated(item) != true {
            let family = Self.family(item)
            guard !history.families.contains(family) else { continue }
            if let first, first != family { return true }
            first = family
        }
        return false
    }

    mutating func didShow(_ movie: BrowseItem) {
        history.ids = Array((history.ids + [movie.contentId]).suffix(12))
        history.families = Array((history.families + [Self.family(movie)]).suffix(5))
        guard mediaType == .mixed else { return }
        // Randomise the first pick of each pair. Only a displayed suggestion
        // counts, and a run of one type never builds up a backlog.
        let shown: BrowseMediaType = movie.type == "movie" ? .movie : .series
        history.nextMixedType = history.nextMixedType == shown ? nil : (shown == .movie ? .series : .movie)
    }

    func eligible(_ movie: BrowseItem) -> Bool {
        !tried.contains(movie.contentId) && matches(movie)
    }

    mutating func take(from items: [BrowseItem]) -> BrowseItem? {
        var valid = items.filter(eligible)
        // Honour the outstanding half before ranking. A failed detail check
        // only removes that title, so another of the same type can still win.
        if mediaType == .mixed {
            let wanted = history.nextMixedType ?? (Bool.random() ? .movie : .series)
            let matches = valid.filter { ($0.type == "movie") == (wanted == .movie) }
            if !matches.isEmpty { valid = matches }
        }
        // Prefer rediscovering an unwatched option after a few different
        // picks over forcing a rewatch solely to fill a twelve-title gap.
        let fresh = valid.filter {
            !history.ids.suffix(3).contains($0.contentId) && $0.userState?.played != true &&
                !interests.watchedIDs.contains($0.contentId)
        }
        let poolOfTitles = fresh.isEmpty ? valid : fresh
        let discoveries = poolOfTitles.filter {
            !interests.savedIDs.contains($0.contentId) && !interests.favouriteIDs.contains($0.contentId)
                && $0.userState?.inWatchlist != true && $0.userState?.isFavorite != true
        }
        let eligibleItems = prefersDiscovery && !discoveries.isEmpty ? discoveries : poolOfTitles
        let oldestID = eligibleItems.map { history.ids.lastIndex(of: $0.contentId) ?? -1 }.min()
        let candidates = eligibleItems.filter { (history.ids.lastIndex(of: $0.contentId) ?? -1) == oldestID }
        // Only an exact dismissal excludes a movie. Related titles remain
        // available when the current filters leave no other choices.
        let preferred = candidates.filter { feedback?.isRelated($0) != true }
        let titles = preferred.isEmpty ? candidates : preferred
        let groups = Dictionary(grouping: titles, by: Self.family)
        // When every family has already appeared, revisit the least recent
        // one first. A pool with only two series can still alternate.
        let oldest = groups.keys.map { history.families.lastIndex(of: $0) ?? -1 }.min()
        let pool = groups.filter { (history.families.lastIndex(of: $0.key) ?? -1) == oldest }

        // Choose within each family before comparing families so a long
        // series gets only one chance and its watched entries don't hide
        // better matches. Ratings can tip a draw but never decide it alone.
        let ranked = pool.values.compactMap { movies in
            Self.draw(movies.map { ($0, interests.score($0)) })
        }
        guard let candidate = Self.draw(ranked)?.0 else { return nil }
        tried.insert(candidate.contentId)
        return candidate
    }

    private static func draw(_ ranked: [(BrowseItem, Int)]) -> (BrowseItem, Int)? {
        guard let best = ranked.map({ $0.1 }).max() else { return nil }
        // Draw a score first so many near matches can't drown out a single
        // strong one. Within two points the relative weights are 4, 2, 1.
        var weights = [best, best, best, best]
        if ranked.contains(where: { $0.1 == best - 1 }) { weights += [best - 1, best - 1] }
        if ranked.contains(where: { $0.1 == best - 2 }) { weights.append(best - 2) }
        let score = weights.randomElement() ?? best
        return ranked.filter { $0.1 == score }.randomElement()
    }

    /// Check the actual cut that Play will start. Catalogue minutes can
    /// round down and a different edition may run longer.
    func version(in detail: ItemDetail, catalogueLanguage: String? = nil,
                 episode: ItemDetail? = nil, catalogueItem: BrowseItem? = nil) -> FileVersion? {
        guard acceptsType(detail.type), !detail.contentId.isEmpty,
              Self.acceptsStatus(detail.status),
              !unwatched || detail.userData?.played != true else { return nil }
        if let genre, detail.genres?.contains(genre) != true { return nil }
        if let catalogueItem {
            guard catalogueItem.contentId == detail.contentId,
                  (catalogueItem.type == "movie") == (detail.type == "movie"),
                  matches(catalogueItem) else { return nil }
        }
        // A compact row or detail may omit studio and network names. A
        // populated detail takes precedence over older catalogue metadata.
        let studios = detail.studios?.isEmpty == false ? detail.studios : catalogueItem?.studios
        let networks = detail.networks?.isEmpty == false ? detail.networks : catalogueItem?.networks
        guard matchesBrands(id: detail.contentId, studios: studios ?? [], networks: networks ?? [],
                            allowMissing: false) else { return nil }

        // Series metadata describes the show. Only the episode file can
        // establish the duration and audio tracks available for playback.
        let playable: ItemDetail
        if detail.type == "movie" {
            guard episode == nil else { return nil }
            playable = detail
        } else {
            guard let episode, episode.type == "episode", !episode.contentId.isEmpty,
                  episode.contentId != detail.contentId, episode.seriesId == detail.contentId,
                  Self.acceptsStatus(episode.status),
                  !unwatched || episode.userData?.played != true else { return nil }
            playable = episode
        }
        guard let version = DetailVersionSelection.displayVersion(
            versions: playable.versions ?? [],
            selectedFileId: nil,
            lastFileId: playable.userData?.resumeFileId,
            preferredQualityId: PlayerSettings.shared.preferredQuality
        ) else { return nil }
        if let maxMinutes {
            guard let seconds = version.duration, seconds > 0, seconds <= Double(maxMinutes) * 60 else { return nil }
        }
        switch language {
        case .original(let wanted):
            guard let code = Language.base(wanted),
                  (Language.base(detail.originalLanguage) ?? Language.base(catalogueLanguage ?? catalogueItem?.originalLanguage)) == code else { return nil }
        case .audio(let wanted):
            guard let code = Language.base(wanted),
                  version.audioTracks?.contains(where: { Language.base($0.language) == code }) == true else { return nil }
        case nil: break
        }
        return version
    }
}

/// Recheck the chosen file when the player has fresh watch metadata.
struct MoviePlaybackLimit: Equatable, Sendable {
    let contentId: String
    let fileId: Int
    let minutes: Int

    func allows(contentId: String, version: FileVersion) -> Bool {
        guard self.contentId == contentId, fileId == version.fileId,
              let seconds = version.duration else { return false }
        return seconds > 0 && seconds <= Double(minutes) * 60
    }
}
