import Foundation

/// Typed answers for an Emby account's busiest routes: Emby's reply decodes
/// into `EmbyDTO.swift`'s types and maps straight to the model the screen
/// asked for, without the Silo-shaped JSON object and its second decode.
/// Each mapping matches the dictionary route in `EmbyProvider+Items.swift`
/// and `EmbyProvider+Routes.swift` field for field, sharing its query
/// building and its marker, range and runtime rules; `EmbyTypedAdapterTests`
/// checks the two give the same models. Anything else answers through
/// ``route(method:path:query:body:)``.
extension EmbyAdapter: MediaServerClient {
    func typedAnswer(method: String, path: String, query: [String: String], expecting: Any.Type) async throws -> MediaServerAnswer? {
        try await typedValue(method: method, path: path, query: query, expecting: expecting).map(MediaServerAnswer.typed)
    }

    private func typedValue(method: String, path: String, query: [String: String], expecting: Any.Type) async throws -> (any Sendable)? {
        guard method == "GET" else { return nil }
        let route = EmbyRoute(path)
        if expecting == ItemDetail.self {
            // With `extras=1` the detail also carries trailers and extras,
            // and with `page_details=1` what its page shows besides it,
            // which only the JSON route adds.
            guard let id = route.capture("catalog/items/*"), query["extras"] != "1", query["page_details"] != "1" else { return nil }
            return try mapped(await typedItem(id), watchlist: Set(watchlistIDs)).itemDetail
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
            switch try await catalogPlan(input) {
            case .collection:
                // A collection's items come from the JSON route's own query.
                return nil
            case .emptyWatchlist:
                return CatalogResponse(total: 0, totalExact: nil, hasMore: false, items: [], source: nil, title: nil, snapshot: nil)
            case .items(let itemQuery):
                let page = try await typedItems(query: itemQuery)
                return MediaServerItem.catalogPage(items: page.items.map(\.browseItem), total: page.total, startIndex: page.startIndex)
            }
        }
        if expecting == SeasonsResponse.self, let series = route.capture("catalog/series/*/seasons") {
            let data = try await connection.data("GET", "/Shows/\(EmbyConnection.id(series))/Seasons", query: seasonsQuery)
            let rows = try Self.decodeDTO(data, as: EmbyItemsPageDTO.self).items.filter { $0.type == "Season" }
            let watchlist = Set(watchlistIDs)
            return SeasonsResponse(seasons: try rows.map { row in
                guard let season = try mapped(row, watchlist: watchlist, includeEditions: false).season else {
                    throw MediaServerItem.missingField("seasonNumber", in: String(describing: SeasonsResponse.self))
                }
                return season
            })
        }
        if expecting == EpisodesResponse.self,
           route.parts.count == 8, route.parts[2] == "catalog", route.parts[3] == "series", route.parts[7] == "episodes" {
            return try await typedEpisodes(seriesID: route.parts[4], query: Self.episodesQuery(season: route.parts[6]))
        }
        if expecting == EpisodesResponse.self, let series = route.capture("catalog/series/*/episodes") {
            return try await typedEpisodes(seriesID: series, query: Self.wholeSeriesQuery)
        }
        if expecting == EpisodeFilesResponse.self, let id = route.capture("catalog/items/*/files") {
            let raw = try await typedItem(id, fields: Self.fileFields)
            return EpisodeFilesResponse(files: try raw.mediaSources.map {
                try typedVersion($0, isEpisode: raw.type?.lowercased() == "episode").episodeFile
            })
        }
        return nil
    }

    // MARK: - Fetching

    /// A season's episodes, or a whole series' without a season in `query`.
    private func typedEpisodes(seriesID: String, query: [String: String]) async throws -> EpisodesResponse {
        let page = try await typedItems("/Shows/\(EmbyConnection.id(seriesID))/Episodes", query: query)
        return EpisodesResponse(episodes: try page.items.map { item in
            guard let episode = item.episodeListItem else {
                throw MediaServerItem.missingField(
                    item.seasonNumber == nil ? "seasonNumber" : "episodeNumber",
                    in: String(describing: EpisodesResponse.self)
                )
            }
            return episode
        })
    }

    /// ``rawItem(_:fields:)`` as a DTO.
    func typedItem(_ id: String, fields: String = EmbyAdapter.fields) async throws -> EmbyItemDTO {
        try Self.decodeDTO(await connection.data("GET", "/Users/\(userID)/Items/\(EmbyConnection.id(id))", query: ["Fields": fields]))
    }

    /// ``items(_:query:)`` as mapped items, with the page's total and start.
    func typedItems(_ path: String? = nil, query: [String: String] = [:]) async throws -> (items: [MediaServerItem], total: Int?, startIndex: Int) {
        var defaults = ["UserId": userID, "Fields": Self.fields, "EnableUserData": "true"]
        if path == nil { defaults["Recursive"] = "true" }
        let merged = defaults.merging(query) { _, new in new }
        let page = try Self.decodeDTO(await itemsData(path, query: merged), as: EmbyItemsPageDTO.self)
        let watchlist = Set(watchlistIDs)
        let items = try page.items.map { try mapped($0, watchlist: watchlist, includeEditions: false) }
        return (items, page.totalRecordCount, Int(merged["StartIndex"] ?? "0") ?? 0)
    }

    // MARK: - Items

    /// ``item(_:watchlist:includeEditions:)`` for a DTO.
    func mapped(_ raw: EmbyItemDTO, watchlist: Set<String>, includeEditions: Bool = true) throws -> MediaServerItem {
        guard let id = raw.id, let name = raw.name else { throw EmbyError.invalidResponse }
        _ = try EmbyConnection.id(id)
        let kind = (raw.type ?? "Movie").lowercased()
        let played = raw.userData?.played ?? false
        let duration = Self.seconds(ticks: raw.runTimeTicks)
        let position = Self.seconds(ticks: raw.userData?.playbackPositionTicks)
        guard let runtime = Int(exactly: (duration / 60).rounded(.towardZero)) else { throw EmbyError.invalidResponse }
        let chaptersFor = Self.usesItemChapters(runtimes: raw.mediaSources.map { Self.seconds(ticks: $0.runTimeTicks) }, duration: duration)
        let versions = try zip(raw.mediaSources, chaptersFor).map { source, usesChapters in
            try typedVersion(source, chapters: usesChapters ? raw.chapters : [], isEpisode: kind == "episode", includeEdition: includeEditions)
        }
        let poster = image(raw, kind: "Primary")
        // Per ID, so one null or non-text value (which Emby can send)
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
            showStatus: raw.status, sortTitle: raw.sortName, endDate: raw.endDate, cast: cast(credits.cast), crew: crew(credits.crew),
            posterUrl: poster, stillUrl: poster, backdropUrl: image(raw, kind: "Backdrop"), logoUrl: image(raw, kind: "Logo"),
            airDate: raw.premiereDate, studios: raw.studios?.compactMap(\.name),
            imdbId: providers["imdb"], tmdbId: providers["tmdb"], tvdbId: providers["tvdb"]
        )
        switch kind {
        case "series":
            item.seasonCount = MediaServerItem.count(raw.seasonCount) ?? MediaServerItem.count(raw.childCount)
            item.episodeCount = MediaServerItem.count(raw.recursiveItemCount)
        case "season":
            let count = MediaServerItem.count(raw.recursiveItemCount) ?? MediaServerItem.count(raw.childCount)
            item.seasonNumber = raw.indexNumber ?? 0
            item.episodeCount = count ?? 0
            let progress = MediaServerItem.seasonProgress(total: count, unplayed: raw.userData?.unplayedItemCount)
            // Emby counts a started episode as unplayed and gives no
            // in-progress count, so a season with nothing watched keeps its
            // counts unknown: a started series then stays on the watchlist.
            if (progress.watched ?? 0) > 0 {
                item.userData.unplayedCount = progress.unplayed
                item.userData.watchedCount = progress.watched
            }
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
    func image(_ item: EmbyItemDTO, kind: String) -> String? {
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
        guard let imageID, let tag, (try? EmbyConnection.id(imageID)) != nil else { return nil }
        let query = ["tag": tag, "maxWidth": kind == "Backdrop" ? "1920" : "780", "quality": "90"]
        return try? EmbyConnection.url(serverURL: connection.serverURL, path: "/Items/\(imageID)/Images/\(kind)", query: query).absoluteString
    }

    /// The actors among an item's people, with their photos.
    private func cast(_ people: [EmbyPersonDTO]) -> [CastMember] {
        people.compactMap { person in
            guard let name = person.name else { return nil }
            return CastMember(
                name: name, character: person.role, order: nil, personId: person.id, tmdbId: nil, tvdbId: nil,
                imdbId: nil, photoUrl: personPhoto(id: person.id, tag: person.primaryImageTag), photoThumbhash: nil
            )
        }
    }

    private func crew(_ people: [EmbyPersonDTO]) -> [CrewMember] {
        people.compactMap { person in
            guard let name = person.name else { return nil }
            return CrewMember(
                name: name, job: MediaServerItem.crewJob(role: person.role, type: person.type),
                personId: person.id, tmdbId: nil, tvdbId: nil,
                imdbId: nil, photoUrl: personPhoto(id: person.id, tag: person.primaryImageTag), photoThumbhash: nil
            )
        }
    }

    // MARK: - Versions and tracks

    /// ``version(_:chapters:isEpisode:includeEdition:)`` for a DTO.
    func typedVersion(_ raw: EmbyMediaSourceDTO, chapters: [EmbyChapterDTO] = [], isEpisode: Bool = false, includeEdition: Bool = true) throws -> FileVersion {
        guard let id = raw.id else { throw EmbyError.invalidResponse }
        let videos = raw.mediaStreams.filter { $0.type == "Video" }
        let audios = raw.mediaStreams.filter { $0.type == "Audio" }
        let subtitles = raw.mediaStreams.filter { $0.type == "Subtitle" }
        let video = videos.first
        let edition = includeEdition
            ? MediaEditionNames.edition(sourceName: raw.name, path: raw.path, isEpisode: isEpisode)
            : nil
        let duration = Self.seconds(ticks: raw.runTimeTicks)
        let markers = Self.markerRanges(chapters: chapters.map { ($0.markerType, $0.startPositionTicks) }, duration: duration)

        return FileVersion(
            fileId: Self.numberID(id),
            fileName: raw.name,
            resolution: video?.height.map { "\(Self.resolutionLabel(width: video?.width ?? 0, height: $0))p" },
            codecVideo: video?.codec,
            codecAudio: audios.first?.codec,
            hdr: (video?.videoRange ?? "SDR") != "SDR",
            container: raw.container,
            fileSize: raw.size,
            duration: duration,
            bitrate: raw.bitrate,
            // Audio tracks are numbered in order; subtitle and video tracks
            // keep Emby's stream index.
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
            intro: markers.intro,
            credits: markers.credits,
            editionRaw: edition?.label,
            editionKey: edition?.key,
            effectiveAudioTrackIndex: raw.defaultAudioStreamIndex.flatMap { defaultIndex in
                audios.firstIndex { $0.index == defaultIndex }
            }
        )
    }

    private func videoTrack(_ stream: EmbyMediaStreamDTO) -> VideoTrack {
        let range = Self.dynamicRange(extended: stream.extendedVideoType, display: stream.videoRange, subtype: stream.extendedVideoSubtype)
        return VideoTrack(
            index: stream.index ?? 0, codec: stream.codec, width: stream.width, height: stream.height, frameRate: nil,
            bitrate: stream.bitRate, profile: nil, level: nil, bitDepth: nil, colorRange: nil, colorSpace: nil,
            colorPrimaries: nil, colorTransfer: nil, videoRange: nil, dolbyVision: nil,
            videoRangeType: range.rangeType, dvProfile: range.dvProfile, dvBlCompatId: range.dvBlCompatId,
            hdr10Plus: nil, title: stream.displayTitle, language: stream.language
        )
    }

    private func audioTrack(_ stream: EmbyMediaStreamDTO, index: Int?) -> AudioTrack {
        AudioTrack(
            index: index, codec: stream.codec, channels: stream.channels, channelLayout: stream.channelLayout,
            bitrate: stream.bitRate, sampleRate: stream.sampleRate, language: stream.language,
            title: stream.displayTitle, embeddedTitle: stream.title, isDefault: stream.isDefault
        )
    }

    private func subtitleTrack(_ stream: EmbyMediaStreamDTO) -> SubtitleTrack {
        SubtitleTrack(
            index: stream.index ?? -1, codec: stream.codec, language: stream.language, title: stream.displayTitle,
            embeddedTitle: stream.title, forced: stream.isForced, hearingImpaired: stream.isHearingImpaired,
            isDefault: stream.isDefault, external: stream.isExternal, externalPath: nil
        )
    }
}
