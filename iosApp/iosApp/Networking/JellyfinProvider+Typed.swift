import Foundation

/// Typed answers for a Jellyfin account's busiest routes: Jellyfin's reply
/// decodes into `JellyfinDTO.swift`'s types and maps straight to the model
/// the screen asked for, without the Silo-shaped JSON object and its second
/// decode. Each mapping matches the dictionary route in
/// `JellyfinProvider+Items.swift` and `JellyfinProvider+Routes.swift` field
/// for field, sharing its query building; `JellyfinTypedAdapterTests` checks
/// the two give the same models. Seasons, and a season's detail when it
/// counts every version, stay with the JSON route, which recounts them from
/// the grouped episode rows, and so does a title that may be part-watched in
/// another version (`JellyfinProvider+Versions.swift`). Anything else answers through
/// ``route(method:path:query:body:)``.
extension JellyfinAdapter: MediaServerClient {
    func typedAnswer(method: String, path: String, query: [String: String], expecting: Any.Type) async throws -> MediaServerAnswer? {
        guard method == "GET" else { return nil }
        let route = JellyfinRoute(path)
        if expecting == ItemDetail.self {
            // With `extras=1` the detail also carries trailers and extras,
            // and with `page_details=1` what its page shows besides it,
            // which only the JSON route adds.
            guard let id = route.capture("catalog/items/*"), query["extras"] != "1", query["page_details"] != "1" else { return nil }
            let data = try await connection.data("GET", "/Items/\(JellyfinConnection.id(id))", query: ["Fields": Self.fields, "EnableUserData": "true"])
            let raw = try Self.decodeDTO(data, as: JellyfinItemDTO.self)
            // A season that may count every version is recounted by the
            // JSON route, from the reply already read. So is a title that
            // may be part-watched in another version.
            var needsJSON = raw.type == "Season" && raw.recursiveItemCount != nil && raw.seriesId != nil && raw.indexNumber != nil
            if Self.mayResumeAnotherVersion(type: raw.type, sources: raw.mediaSources.count,
                                            positionTicks: raw.userData?.playbackPositionTicks) {
                needsJSON = await Self.keepsVersionsApart(connection)
            }
            if needsJSON {
                guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw JellyfinError.invalidResponse
                }
                return .json(try await catalogItem(id, extras: false, preloaded: object))
            }
            return .typed(try mapped(raw, watchlist: Set(watchlistIDs)).itemDetail)
        }
        if expecting == CatalogResponse.self, query["source"] != "section" {
            let input: [String: String]
            switch path {
            case "/api/v1/catalog": input = query
            case "/api/v1/favorites", "/api/v1/watchlist":
                input = query.merging(["source": route.parts[2]]) { _, new in new }
            default: return nil
            }
            // Its episodes' series lines come from the JSON route.
            guard input["source"] != "favorites" else { return nil }
            guard let itemQuery = try await catalogQuery(input) else {
                return .typed(CatalogResponse(total: 0, totalExact: nil, hasMore: false, items: [], source: nil, title: nil, snapshot: nil))
            }
            let page = try await typedItems(query: itemQuery)
            return .typed(MediaServerItem.catalogPage(items: page.items.map(\.browseItem), total: page.total, startIndex: page.startIndex))
        }
        if expecting == EpisodesResponse.self,
           route.parts.count == 8, route.parts[2] == "catalog", route.parts[3] == "series", route.parts[7] == "episodes" {
            return .typed(try await typedEpisodes(seriesID: route.parts[4], seasonNumber: route.parts[6], resumeEpisodeID: query["resume_episode_id"]))
        }
        if expecting == EpisodesResponse.self, let series = route.capture("catalog/series/*/episodes") {
            let data = try await connection.data("GET", "/Shows/\(JellyfinConnection.id(series))/Episodes", query: wholeSeriesQuery)
            let rows = try Self.decodeDTO(data, as: JellyfinItemsPageDTO.self).items
            try await connection.validate()
            return .typed(try episodeRows(rows))
        }
        return nil
    }

    // MARK: - Fetching

    /// ``rawItem(_:fields:)`` as a DTO.
    func typedItem(_ id: String, fields: String = JellyfinAdapter.fields) async throws -> JellyfinItemDTO {
        try Self.decodeDTO(await connection.data("GET", "/Items/\(JellyfinConnection.id(id))", query: ["Fields": fields, "EnableUserData": "true"]))
    }

    /// ``items(_:query:)`` as mapped items, with the page's total and start.
    func typedItems(_ path: String? = nil, query: [String: String] = [:]) async throws -> (items: [MediaServerItem], total: Int?, startIndex: Int) {
        var defaults = ["UserId": userID, "Fields": Self.fields, "EnableUserData": "true"]
        if path == nil { defaults["Recursive"] = "true" }
        let merged = defaults.merging(query) { _, new in new }
        let page = try Self.decodeDTO(await itemsData(path, query: merged), as: JellyfinItemsPageDTO.self)
        let watchlist = Set(watchlistIDs)
        let items = try page.items.map { try mapped($0, watchlist: watchlist, includeEditions: false) }
        return (items, page.totalRecordCount, Int(merged["StartIndex"] ?? "0") ?? 0)
    }

    /// ``episodes(seriesID:seasonNumber:resumeEpisodeID:)`` as episode rows.
    func typedEpisodes(seriesID: String, seasonNumber: String, resumeEpisodeID: String?) async throws -> EpisodesResponse {
        async let pageData = connection.data("GET", "/Shows/\(JellyfinConnection.id(seriesID))/Episodes", query: episodesQuery(season: seasonNumber))
        async let resume = typedResumeItem(resumeEpisodeID)
        var rows = try Self.decodeDTO(await pageData, as: JellyfinItemsPageDTO.self).items
        if let selected = try await resume {
            guard selected.id == resumeEpisodeID,
                  selected.type == "Episode",
                  selected.seriesId == seriesID,
                  selected.parentIndexNumber == Int(seasonNumber),
                  let episodeNumber = selected.indexNumber
            else { throw JellyfinError.invalidResponse }
            if let index = rows.firstIndex(where: { $0.id == resumeEpisodeID })
                ?? rows.firstIndex(where: { $0.parentIndexNumber == selected.parentIndexNumber && $0.indexNumber == episodeNumber }) {
                rows[index] = selected
            } else {
                rows.append(selected)
            }
        }
        try await connection.validate()
        return try episodeRows(rows)
    }

    private func episodeRows(_ rows: [JellyfinItemDTO]) throws -> EpisodesResponse {
        let watchlist = Set(watchlistIDs)
        return EpisodesResponse(episodes: try rows.map { row in
            let item = try mapped(row, watchlist: watchlist, includeEditions: false)
            guard let episode = item.episodeListItem else {
                throw MediaServerItem.missingField(
                    item.seasonNumber == nil ? "seasonNumber" : "episodeNumber", in: String(describing: EpisodesResponse.self)
                )
            }
            return episode
        })
    }

    /// A deleted resume version mustn't hide the rest of the season, so a
    /// 404 reads as none. Sign-in, cancellation and other failures still throw.
    private func typedResumeItem(_ id: String?) async throws -> JellyfinItemDTO? {
        guard let id else { return nil }
        do {
            return try await typedItem(id)
        } catch HTTPError.http(statusCode: 404, body: _) {
            try await connection.validate()
            return nil
        }
    }

    // MARK: - Items

    /// ``item(_:watchlist:includeEditions:)`` for a DTO.
    func mapped(_ raw: JellyfinItemDTO, watchlist: Set<String>, includeEditions: Bool = true) throws -> MediaServerItem {
        guard let id = raw.id, let name = raw.name else { throw JellyfinError.invalidResponse }
        _ = try JellyfinConnection.id(id)
        let kind = (raw.type ?? "Movie").lowercased()
        let played = raw.userData?.played ?? false
        let duration = Self.seconds(ticks: raw.runTimeTicks)
        let position = Self.seconds(ticks: raw.userData?.playbackPositionTicks)
        guard let runtime = Int(exactly: (duration / 60).rounded(.towardZero)) else { throw JellyfinError.invalidResponse }
        let versions = try raw.mediaSources.map {
            try typedVersion($0, chapters: raw.chapters, isEpisode: kind == "episode", includeEdition: includeEditions)
        }
        // Per ID, so one null or non-text value (which Jellyfin can send)
        // doesn't drop the IMDb and TMDB IDs the skip lookups need.
        let providers = Dictionary((raw.providerIds ?? [:]).map { ($0.key.lowercased(), $0.value) }) { _, last in last }

        let credits = MediaServerItem.credits(raw.people, type: \.type)
        var item = MediaServerItem(
            contentId: id, title: name, type: kind == "boxset" ? "collection" : kind, runtime: runtime,
            userState: MediaItemUserState(played: played, isFavorite: raw.userData?.isFavorite ?? false, inWatchlist: watchlist.contains(id)),
            userData: .init(played: played, isFavorite: raw.userData?.isFavorite, isInProgress: position > 0,
                            positionSeconds: position, durationSeconds: duration),
            versions: versions, year: raw.productionYear, overview: raw.overview, contentRating: raw.officialRating,
            genres: raw.genres, originalLanguage: raw.originalLanguage,
            ratingTmdb: raw.communityRating, ratingRtCritic: raw.criticRating,
            releaseDate: raw.premiereDate, addedAt: raw.dateCreated, seriesId: raw.seriesId, seriesTitle: raw.seriesName,
            seasonNumber: raw.parentIndexNumber, episodeNumber: raw.indexNumber, episodeCount: raw.childCount,
            showStatus: raw.status, sortTitle: raw.sortName, endDate: raw.endDate, cast: cast(credits.cast),
            crew: crew(credits.crew), posterUrl: poster(raw), stillUrl: image(raw, kind: "Primary"),
            backdropUrl: image(raw, kind: "Backdrop"), logoUrl: image(raw, kind: "Logo"), airDate: raw.premiereDate,
            studios: raw.studios?.compactMap(\.name), imdbId: providers["imdb"], tmdbId: providers["tmdb"],
            tvdbId: providers["tvdb"]
        )
        switch kind {
        case "series":
            item.seasonCount = MediaServerItem.count(raw.childCount)
            item.episodeCount = MediaServerItem.count(raw.recursiveItemCount)
        case "season":
            let count = MediaServerItem.count(raw.recursiveItemCount) ?? MediaServerItem.count(raw.childCount)
            item.seasonNumber = raw.indexNumber ?? 0
            item.episodeCount = count ?? 0
            item.userData = .init(played: played)
            let progress = Self.seasonProgress(total: count, unplayed: raw.userData?.unplayedItemCount)
            item.userData.unplayedCount = progress.unplayed
            item.userData.watchedCount = progress.watched
            item.isSpecials = raw.indexNumber == 0
            if let seasonNumber = raw.indexNumber, seasonNumber >= 0 {
                item.title = seasonNumber == 0 ? String(localized: "Specials") : String(localized: "Season \(String(seasonNumber))")
            }
        case "episode":
            item.seasonNumber = raw.parentIndexNumber ?? 0
            item.episodeNumber = raw.indexNumber ?? 0
            item.files = raw.hasMediaFile ? versions : []
        default:
            break
        }
        return item
    }

    /// ``image(_:kind:)`` for a DTO.
    func image(_ item: JellyfinItemDTO, kind: String) -> String? {
        var imageID = item.id
        var tag = item.imageTags?[kind]
        switch kind {
        case "Backdrop":
            tag = item.backdropImageTags?.first
            if tag == nil {
                imageID = item.parentBackdropItemId
                tag = item.parentBackdropImageTags?.first
            }
        case "Primary" where tag == nil:
            imageID = item.seriesId
            tag = item.seriesPrimaryImageTag
        case "Logo" where tag == nil:
            imageID = item.parentLogoItemId
            tag = item.parentLogoImageTag
        default:
            break
        }
        guard let imageID, let tag, (try? JellyfinConnection.id(imageID)) != nil else { return nil }
        let query = ["tag": tag, "maxWidth": kind == "Backdrop" ? "1920" : "780", "quality": "90"]
        return try? JellyfinConnection.url(serverURL: connection.serverURL, path: "/Items/\(imageID)/Images/\(kind)", query: query).absoluteString
    }

    /// ``poster(_:)`` for a DTO.
    func poster(_ raw: JellyfinItemDTO) -> String? {
        guard ["Episode", "Season"].contains(raw.type ?? ""),
              let seriesID = raw.seriesId,
              (try? JellyfinConnection.id(seriesID)) != nil
        else { return image(raw, kind: "Primary") }
        var query = ["maxWidth": "780", "quality": "90"]
        if let tag = raw.seriesPrimaryImageTag, !tag.isEmpty { query["tag"] = tag }
        return try? JellyfinConnection.url(serverURL: connection.serverURL, path: "/Items/\(seriesID)/Images/Primary", query: query).absoluteString
    }

    /// The actors among an item's people, with route IDs and photos.
    private func cast(_ people: [JellyfinPersonDTO]) -> [CastMember] {
        people.compactMap { person in
            guard let name = person.name else { return nil }
            var photo: String?
            if let id = person.id, let tag = person.primaryImageTag { photo = personPhoto(id: id, tag: tag) }
            return CastMember(
                name: name, character: person.role, order: nil, personId: person.id.map(rememberPerson), tmdbId: nil,
                tvdbId: nil, imdbId: nil, photoUrl: photo, photoThumbhash: nil
            )
        }
    }

    /// Everyone else, with their role (or type) as the job.
    private func crew(_ people: [JellyfinPersonDTO]) -> [CrewMember] {
        people.compactMap { person in
            guard let name = person.name else { return nil }
            var routeID: String?
            var photo: String?
            if let id = person.id {
                routeID = rememberPerson(id)
                if let tag = person.primaryImageTag { photo = personPhoto(id: id, tag: tag) }
            }
            let type = person.hasRole && person.role == nil ? nil : person.type
            return CrewMember(
                name: name, job: MediaServerItem.crewJob(role: person.role, type: type), personId: routeID, tmdbId: nil,
                tvdbId: nil, imdbId: nil, photoUrl: photo, photoThumbhash: nil
            )
        }
    }

    // MARK: - Versions and tracks

    /// ``version(_:chapters:isEpisode:includeEdition:)`` for a DTO. Media segments only come with the
    /// item playback opens, which the JSON route answers, so these versions
    /// carry no skip markers, as the JSON route's don't here.
    func typedVersion(_ raw: JellyfinMediaSourceDTO, chapters: [JellyfinChapterDTO] = [], isEpisode: Bool = false, includeEdition: Bool = true) throws -> FileVersion {
        guard let id = raw.id else { throw JellyfinError.invalidResponse }
        let videos = raw.mediaStreams.filter { $0.type == "Video" }
        let audios = raw.mediaStreams.filter { $0.type == "Audio" }
        let subtitles = raw.mediaStreams.filter { $0.type == "Subtitle" }
        let video = videos.first
        let edition = includeEdition
            ? MediaEditionNames.edition(sourceName: raw.name, path: raw.path, isEpisode: isEpisode)
            : nil

        return FileVersion(
            fileId: Self.numberID(id),
            fileName: raw.name,
            resolution: video?.height.map { "\(Self.resolutionLabel(width: video?.width ?? 0, height: $0))p" },
            codecVideo: video?.codec,
            codecAudio: audios.first?.codec,
            hdr: (video?.videoRange ?? "SDR") != "SDR",
            container: raw.container,
            fileSize: raw.size,
            duration: Self.seconds(ticks: raw.runTimeTicks),
            bitrate: raw.bitrate,
            // Audio tracks are numbered in order; subtitle and video tracks
            // keep Jellyfin's stream index.
            videoTracks: videos.map(videoTrack),
            audioTracks: audios.enumerated().map { ordinal, stream in
                // No number for a stream the server can't be asked for.
                audioTrack(stream, index: stream.index == nil ? nil : ordinal)
            },
            subtitleTracks: subtitles.map(subtitleTrack),
            chapters: chapters.enumerated().map { index, chapter in
                VersionChapter(
                    index: index, title: chapter.name ?? String(localized: "Chapter \(index + 1)"),
                    startSeconds: Self.seconds(ticks: chapter.startPositionTicks), endSeconds: nil, source: nil,
                    thumbnailUrl: nil, thumbnailThumbhash: nil
                )
            },
            editionRaw: edition?.label,
            editionKey: edition?.key,
            effectiveAudioTrackIndex: raw.defaultAudioStreamIndex.flatMap { defaultIndex in
                audios.firstIndex { $0.index == defaultIndex }
            }
        )
    }

    private func videoTrack(_ stream: JellyfinMediaStreamDTO) -> VideoTrack {
        VideoTrack(
            index: stream.index ?? 0, codec: stream.codec, width: stream.width, height: stream.height, frameRate: nil,
            bitrate: stream.bitRate, profile: nil, level: nil, bitDepth: nil, colorRange: nil, colorSpace: nil,
            colorPrimaries: nil, colorTransfer: nil, videoRange: nil, dolbyVision: nil,
            videoRangeType: stream.videoRangeType, dvProfile: stream.dvProfile,
            dvBlCompatId: stream.dvBlSignalCompatibilityId, hdr10Plus: stream.hdr10PlusPresentFlag,
            title: stream.displayTitle, language: stream.language
        )
    }

    private func audioTrack(_ stream: JellyfinMediaStreamDTO, index: Int?) -> AudioTrack {
        AudioTrack(
            index: index, codec: stream.codec, channels: stream.channels, channelLayout: stream.channelLayout,
            bitrate: stream.bitRate, sampleRate: stream.sampleRate, language: stream.language,
            title: stream.displayTitle, embeddedTitle: stream.title, isDefault: stream.isDefault
        )
    }

    private func subtitleTrack(_ stream: JellyfinMediaStreamDTO) -> SubtitleTrack {
        SubtitleTrack(
            index: stream.index ?? -1, codec: stream.codec, language: stream.language, title: stream.displayTitle,
            embeddedTitle: stream.title, forced: stream.isForced, hearingImpaired: stream.isHearingImpaired,
            isDefault: stream.isDefault, external: stream.isExternal, externalPath: nil
        )
    }
}
