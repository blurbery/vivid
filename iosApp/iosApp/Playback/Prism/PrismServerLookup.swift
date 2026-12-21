import Foundation

/// Prism's lookups on the active server, through Vivid's catalogue API.
///
/// Silo answers these routes itself; Emby and Jellyfin answer them through
/// their own adapters (`EmbyAdapter`, `JellyfinAdapter`), which translate
/// each request into that server's endpoints with its own authentication.
/// So the three cores keep their request code apart and Prism adds no
/// server-specific requests of its own. Every route used here is one the
/// app already sends: the catalogue search, item details and a season's
/// episodes.
struct PrismServerLookup: PrismLibraryLookup {
    /// How many search results have their details read to compare IDs.
    static let detailLimit = 8
    static let searchLimit = 20

    func titles(kind: PrismCandidate.Kind, providerID: PrismProviderID) async throws -> [PrismCandidate] {
        // The library index Studios & Networks saves holds each movie and
        // series' TMDb ID, so a TMDb match needs no server search at all.
        // It has no IMDb or TVDb IDs; those are matched from the search.
        guard case .tmdb(let value) = providerID, let tmdbId = Int(value), kind != .episode else { return [] }
        let media: StudioLibraryDatabase.Media = kind == .movie ? .movie : .series
        guard let contentId = await StudiosNetworksStore.shared.libraryContentId(tmdbId: tmdbId, media: media) else {
            return []
        }
        // The index is up to a day old: a title removed or re-added since
        // then fails here, and the search below still finds it.
        guard let detail = try? await MetadataRequestPool.shared.itemDetail(contentId: contentId) else { return [] }
        return [Self.candidate(from: detail)].compactMap { $0 }
    }

    func titles(kind: PrismCandidate.Kind, named name: String) async throws -> [PrismCandidate] {
        let type = kind == .movie ? "movie" : "series"
        let response = try await VividAPI.shared.catalog(query: [
            "source": "query", "q": name, "type": type,
            "limit": String(Self.searchLimit), "offset": "0",
        ])
        let target = PrismTitle.normalisedName(name)
        // The details of the likeliest results are read to compare IDs:
        // the same name first, then names holding it, then the rest in the
        // server's order, since a server may have found a title by another
        // name (an original or alternative title).
        let likely = Array(
            response.items
                .filter { $0.type.lowercased() == type }
                .enumerated()
                .sorted { lhs, rhs in
                    let l = Self.nameRank(lhs.element.title, target: target)
                    let r = Self.nameRank(rhs.element.title, target: target)
                    return l == r ? lhs.offset < rhs.offset : l < r
                }
                .map(\.element)
                .prefix(Self.detailLimit)
        )
        guard !likely.isEmpty else { return [] }
        let results = await withTaskGroup(of: (Int, Result<ItemDetail, Error>).self) { group in
            for (index, item) in likely.enumerated() {
                group.addTask {
                    do {
                        return (index, .success(try await MetadataRequestPool.shared.itemDetail(contentId: item.contentId)))
                    } catch {
                        return (index, .failure(error))
                    }
                }
            }
            var collected: [(Int, Result<ItemDetail, Error>)] = []
            for await result in group { collected.append(result) }
            return collected.sorted { $0.0 < $1.0 }.map(\.1)
        }
        // Every detail failing is the server failing, not a missing title.
        if results.allSatisfy({ if case .failure = $0 { true } else { false } }), case .failure(let error) = results.first {
            throw error
        }
        // A result whose details failed stays in, marked, so it can still
        // make a name ambiguous; a matched ID elsewhere is unaffected.
        return zip(likely, results).compactMap { item, result in
            switch result {
            case .success(let detail):
                return Self.candidate(from: detail)
            case .failure:
                var candidate = PrismCandidate(
                    itemID: item.contentId, kind: kind, title: item.title,
                    year: item.year.flatMap { (1800...2300).contains($0) ? $0 : nil }
                )
                candidate.detailsUnavailable = true
                return candidate
            }
        }
    }

    /// 0 for the same name, 1 for a name holding it, 2 otherwise.
    static func nameRank(_ title: String, target: String) -> Int {
        let name = PrismTitle.normalisedName(title)
        guard !target.isEmpty else { return 2 }
        if name == target { return 0 }
        return name.contains(target) ? 1 : 2
    }

    func episode(seriesItemID: String, season: Int, episode: Int) async throws -> PrismCandidate? {
        let response = try await MetadataRequestPool.shared.episodes(seriesId: seriesItemID, seasonNumber: season)
        guard let match = response.episodes.first(where: {
            $0.seasonNumber == season && $0.episodeNumber == episode
        }) else { return nil }
        return PrismCandidate(
            itemID: match.contentId, kind: .episode, title: match.title ?? "",
            tmdbId: match.tmdbId, imdbId: match.imdbId, tvdbId: match.tvdbId,
            seasonNumber: match.seasonNumber, episodeNumber: match.episodeNumber,
            durationSeconds: match.runtime.map { Double($0) * 60 }
        )
    }

    func versions(of item: PrismCandidate) async throws -> [PrismVersion] {
        let detail = try await MetadataRequestPool.shared.itemDetail(contentId: item.itemID)
        return (detail.versions ?? []).map(Self.version(from:))
    }

    // MARK: - Mapping

    static func candidate(from detail: ItemDetail) -> PrismCandidate? {
        let kind: PrismCandidate.Kind
        switch detail.type.lowercased() {
        case "movie": kind = .movie
        case "series": kind = .series
        case "episode": kind = .episode
        default: return nil
        }
        return PrismCandidate(
            itemID: detail.contentId, kind: kind, title: detail.title, seriesTitle: detail.seriesTitle,
            year: detail.year.flatMap { (1800...2300).contains($0) ? $0 : nil }, tmdbId: detail.tmdbId, imdbId: detail.imdbId, tvdbId: detail.tvdbId,
            seasonNumber: detail.seasonNumber, episodeNumber: detail.episodeNumber,
            durationSeconds: detail.runtime.map { Double($0) * 60 }
        )
    }

    static func version(from file: FileVersion) -> PrismVersion {
        // A malformed duration (negative, or longer than a day) counts as none.
        let duration = file.duration.flatMap { $0.isFinite && $0 > 0 && $0 < 86_400 ? $0 : nil }
        return PrismVersion(id: String(file.fileId), name: versionName(file), durationSeconds: duration)
    }

    /// Keep copies of the same edition distinguishable by quality.
    static func versionName(_ file: FileVersion) -> String {
        let quality = DetailPlaybackFormatting.versionShortLabel(file)
        guard let edition = DetailPlaybackFormatting.trimmedText(file.editionRaw)
            ?? DetailPlaybackFormatting.trimmedText(file.edition) else { return quality }
        if quality == String(localized: "Auto") { return edition }
        return DetailPlaybackFormatting.joined([edition, quality])
    }
}
