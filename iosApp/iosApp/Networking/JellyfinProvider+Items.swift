import CryptoKit
import Foundation

/// Turns Jellyfin's API into the Silo-shaped JSON Vivid's models decode. The
/// shared HTTP client hands a Jellyfin account's `/api/v1` requests to
/// `route` (in `JellyfinProvider+Routes.swift`); this file converts items,
/// versions and tracks, reads seasons and episodes, and builds Home.
struct JellyfinAdapter {
    let connection: JellyfinConnection
    let resumeListings: JellyfinResumeListings
    let longLists: LongIDListings

    init(connection: JellyfinConnection) {
        self.connection = connection
        // Only a captured sign-in can share entries across adapter instances.
        resumeListings = connection.identity == nil ? JellyfinResumeListings() : .shared
        longLists = connection.identity == nil ? LongIDListings() : .shared
    }

    var userID: String { connection.userID! }

    static let browseFields = "Overview,Genres,Studios,ProviderIds,DateCreated,SortName"
    /// Home and See All use the same card metadata as the grid.
    static let homeFields = browseFields
    static let fields = "Overview,Genres,Studios,People,ProviderIds,MediaSources,MediaStreams,Chapters,DateCreated,SortName,Taglines,ChildCount,RecursiveItemCount,PrimaryImageAspectRatio"
    /// A season's episode list. Its rows (`EpisodeListItem`) hold no cast,
    /// crew or chapters, so it leaves those out of `fields`.
    static let episodeFields = "Overview,Genres,Studios,ProviderIds,MediaSources,MediaStreams,DateCreated,SortName,Taglines,ChildCount,RecursiveItemCount,PrimaryImageAspectRatio"
    /// A series' season list. Its rows (`Season`) hold no files either.
    static let seasonFields = "Overview,Genres,Studios,ProviderIds,DateCreated,SortName,Taglines,ChildCount,RecursiveItemCount,PrimaryImageAspectRatio"
    /// The item the player opens also asks for its seek-bar preview sheets
    /// (Jellyfin 10.9 and later; older servers ignore the name).
    static let playbackFields = fields + ",Trickplay"

    // MARK: - Values

    /// Jellyfin ticks (100 ns) as seconds; anything missing, negative or not
    /// finite reads as 0.
    static func seconds(_ ticks: Any?) -> Double {
        seconds(ticks: (ticks as? NSNumber)?.doubleValue)
    }

    /// ``seconds(_:)`` for a typed tick count.
    static func seconds(ticks: Double?) -> Double {
        guard let ticks else { return 0 }
        let value = ticks / 10_000_000
        return value.isFinite ? max(0, value) : 0
    }

    /// The whole-number ID Vivid's models need for a Jellyfin ID: the number
    /// itself when it is one, otherwise 56 bits of its SHA-256.
    static func numberID(_ raw: String) -> Int {
        if let numeric = Int(raw), numeric >= 0 { return numeric }
        return SHA256.hash(data: Data(raw.utf8)).prefix(7).reduce(0) { ($0 << 8) | Int($1) }
    }

    /// One item's watch state as a `ProgressPullItem` row. Jellyfin clears
    /// the position when it marks an item played, so played rows report 0.
    static func progress(_ raw: [String: Any]) -> [String: Any]? {
        guard let id = raw["Id"] as? String, (try? JellyfinConnection.id(id)) != nil else { return nil }
        let user = raw["UserData"] as? [String: Any] ?? [:]
        var row: [String: Any] = [
            "mediaItemId": id,
            "positionSeconds": seconds(user["PlaybackPositionTicks"]),
            "durationSeconds": seconds(raw["RunTimeTicks"]),
            "completed": user["Played"] as? Bool ?? false,
        ]
        row["updatedAt"] = MediaServerItem.playedAt(user["LastPlayedDate"])
        return row
    }

    static func decode<T: Decodable>(_ value: Any, as type: T.Type = T.self) throws -> T {
        try JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]))
    }

    // MARK: - Images

    /// An image URL for `kind` (Primary, Backdrop or Logo), falling back to
    /// the parent's or series' image when the item has none of its own.
    func image(_ item: [String: Any], kind: String) -> String? {
        let tags = item["ImageTags"] as? [String: Any] ?? [:]
        var imageID = item["Id"] as? String
        var tag = tags[kind] as? String
        switch kind {
        case "Backdrop":
            tag = (item["BackdropImageTags"] as? [String])?.first
            if tag == nil {
                imageID = item["ParentBackdropItemId"] as? String
                tag = (item["ParentBackdropImageTags"] as? [String])?.first
            }
        case "Primary" where tag == nil:
            imageID = item["SeriesId"] as? String
            tag = item["SeriesPrimaryImageTag"] as? String
        case "Logo" where tag == nil:
            imageID = item["ParentLogoItemId"] as? String
            tag = item["ParentLogoImageTag"] as? String
        default:
            break
        }
        guard let imageID, let tag, (try? JellyfinConnection.id(imageID)) != nil else { return nil }
        let query = ["tag": tag, "maxWidth": kind == "Backdrop" ? "1920" : "780", "quality": "90"]
        return try? JellyfinConnection.url(serverURL: connection.serverURL, path: "/Items/\(imageID)/Images/\(kind)", query: query).absoluteString
    }

    /// The poster: an episode or season shows its series' poster (tagged
    /// when Jellyfin sends the tag), anything else its own.
    func poster(_ raw: [String: Any]) -> String? {
        guard ["Episode", "Season"].contains(raw["Type"] as? String ?? ""),
              let seriesID = raw["SeriesId"] as? String,
              (try? JellyfinConnection.id(seriesID)) != nil
        else { return image(raw, kind: "Primary") }
        var query = ["maxWidth": "780", "quality": "90"]
        if let tag = raw["SeriesPrimaryImageTag"] as? String, !tag.isEmpty { query["tag"] = tag }
        return try? JellyfinConnection.url(serverURL: connection.serverURL, path: "/Items/\(seriesID)/Images/Primary", query: query).absoluteString
    }

    func personPhoto(id: String, tag: String) -> String? {
        try? JellyfinConnection.url(
            serverURL: connection.serverURL,
            path: "/Items/\(JellyfinConnection.id(id))/Images/Primary",
            query: ["tag": tag, "maxWidth": "300"]
        ).absoluteString
    }

    // MARK: - Items

    func item(_ raw: [String: Any]) throws -> [String: Any] {
        try item(raw, watchlist: Set(watchlistIDs))
    }

    /// Converts a page of items, reading the watchlist once rather than per item.
    func convert(_ rows: [[String: Any]]) throws -> [[String: Any]] {
        let watchlist = Set(watchlistIDs)
        return try rows.map { try item($0, watchlist: watchlist, includeEditions: false) }
    }

    /// Fields copied across as they are, Jellyfin name > Vivid name.
    private static let copiedItemFields = [
        "ProductionYear": "year", "Overview": "overview", "OfficialRating": "contentRating",
        "Genres": "genres",
        "PremiereDate": "releaseDate", "DateCreated": "addedAt", "SeriesId": "seriesId",
        "SeriesName": "seriesTitle", "ParentIndexNumber": "seasonNumber", "IndexNumber": "episodeNumber",
        "ChildCount": "episodeCount", "Status": "showStatus", "SortName": "sortTitle", "EndDate": "endDate",
    ]

    func item(_ raw: [String: Any], watchlist: Set<String>, includeEditions: Bool = true) throws -> [String: Any] {
        guard let id = raw["Id"] as? String, let name = raw["Name"] as? String else { throw JellyfinError.invalidResponse }
        _ = try JellyfinConnection.id(id)
        let kind = (raw["Type"] as? String ?? "Movie").lowercased()
        let user = raw["UserData"] as? [String: Any] ?? [:]
        let played = user["Played"] as? Bool ?? false
        let duration = Self.seconds(raw["RunTimeTicks"])
        let position = Self.seconds(user["PlaybackPositionTicks"])
        guard let runtime = Int(exactly: (duration / 60).rounded(.towardZero)) else { throw JellyfinError.invalidResponse }
        let chapters = raw["Chapters"] as? [[String: Any]] ?? []

        var value: [String: Any] = [
            "contentId": id,
            "title": name,
            "type": kind == "boxset" ? "collection" : kind,
            "status": "available",
            "runtime": runtime,
            "durationSeconds": duration,
            "positionSeconds": position,
            "userState": [
                "played": played,
                "isFavorite": user["IsFavorite"] as? Bool ?? false,
                "inWatchlist": watchlist.contains(id),
            ],
            "userData": [
                "played": played,
                "isInProgress": position > 0,
                "positionSeconds": position,
                "durationSeconds": duration,
            ],
            "versions": try (raw["MediaSources"] as? [[String: Any]] ?? []).map {
                try version($0, chapters: chapters, isEpisode: kind == "episode", includeEdition: includeEditions)
            },
        ]
        if let resumed = raw[Self.resumeSourceKey] as? String, var state = value["userData"] as? [String: Any] {
            // The place, and so its length, is another version's.
            state["lastFileId"] = Self.numberID(resumed)
            let source = (raw["MediaSources"] as? [[String: Any]])?.first { $0["Id"] as? String == resumed }
            let length = Self.seconds(source?["RunTimeTicks"])
            if length > 0 { state["durationSeconds"] = length }
            value["userData"] = state
        }
        for (source, target) in Self.copiedItemFields { value[target] = raw[source] }
        value["ratingRtCritic"] = MediaServerItem.number(raw["CriticRating"]) as? Int
        value["ratingTmdb"] = MediaServerItem.number(raw["CommunityRating"])?.doubleValue
        value["originalLanguage"] = raw["OriginalLanguage"] as? String
        let credits = MediaServerItem.credits(raw["People"] as? [[String: Any]] ?? []) { $0["Type"] as? String }
        value["cast"] = cast(credits.cast)
        value["crew"] = crew(credits.crew)
        value["posterUrl"] = poster(raw)
        value["stillUrl"] = image(raw, kind: "Primary")
        value["backdropUrl"] = image(raw, kind: "Backdrop")
        value["logoUrl"] = image(raw, kind: "Logo")
        value["airDate"] = raw["PremiereDate"]
        value["progressUpdatedAt"] = user["LastPlayedDate"]
        value["studios"] = (raw["Studios"] as? [[String: Any]])?.compactMap { $0["Name"] as? String }

        // Per ID, so one null or non-text value (which Jellyfin can send)
        // doesn't drop the IMDb and TMDB IDs the skip lookups need.
        let providers = Dictionary(
            (raw["ProviderIds"] as? [String: Any] ?? [:]).compactMap { key, value in
                (value as? String).map { (key.lowercased(), $0) }
            }
        ) { _, last in last }
        value["imdbId"] = providers["imdb"]
        value["tmdbId"] = providers["tmdb"]
        value["tvdbId"] = providers["tvdb"]

        switch kind {
        case "series":
            value["seasonCount"] = MediaServerItem.jsonCount(raw["ChildCount"])
            value["episodeCount"] = MediaServerItem.jsonCount(raw["RecursiveItemCount"])
        case "season":
            let seasonNumber = raw["IndexNumber"] as? Int
            let count = MediaServerItem.jsonCount(raw["RecursiveItemCount"]) ?? MediaServerItem.jsonCount(raw["ChildCount"])
            value["seasonNumber"] = seasonNumber ?? 0
            value["episodeCount"] = count ?? 0
            var state: [String: Any] = ["played": played]
            let unplayed = MediaServerItem.number(user["UnplayedItemCount"]) as? Int
            let progress = Self.seasonProgress(total: count, unplayed: unplayed)
            state["unplayedCount"] = progress.unplayed
            state["watchedCount"] = progress.watched
            value["userData"] = state
            value["isSpecials"] = seasonNumber == 0
            if let seasonNumber, seasonNumber >= 0 {
                value["title"] = seasonNumber == 0 ? String(localized: "Specials") : String(localized: "Season \(String(seasonNumber))")
            }
        case "episode":
            value["seasonNumber"] = raw["ParentIndexNumber"] as? Int ?? 0
            value["episodeNumber"] = raw["IndexNumber"] as? Int ?? 0
            value["isFavorite"] = user["IsFavorite"] as? Bool
            value["files"] = WatchDetail.hasMediaFile(raw) ? value["versions"] : [[String: Any]]()
        default:
            break
        }
        return value
    }

    /// The actors among an item's people, with route IDs and photos.
    private func cast(_ people: [[String: Any]]) -> [[String: Any]] {
        people.compactMap { person in
            guard let name = person["Name"] as? String else { return nil }
            var member: [String: Any] = ["name": name]
            if let id = person["Id"] as? String { member["personId"] = rememberPerson(id) }
            member["character"] = person["Role"]
            if let id = person["Id"] as? String, let tag = person["PrimaryImageTag"] as? String {
                member["photoUrl"] = personPhoto(id: id, tag: tag)
            }
            return member
        }
    }

    /// Everyone else, with their role (or type) as the job.
    private func crew(_ people: [[String: Any]]) -> [[String: Any]] {
        people.compactMap { person in
            guard let name = person["Name"] as? String else { return nil }
            var member: [String: Any] = ["name": name]
            let role = person["Role"] as? String
            let type = person["Role"] != nil && role == nil ? nil : person["Type"] as? String
            member["job"] = MediaServerItem.crewJob(role: role, type: type)
            if let id = person["Id"] as? String {
                member["personId"] = rememberPerson(id)
                if let tag = person["PrimaryImageTag"] as? String { member["photoUrl"] = personPhoto(id: id, tag: tag) }
            }
            return member
        }
    }

    // MARK: - Versions and tracks

    /// One media source as a file version, with its tracks and the item's
    /// chapters. `isEpisode` reads an episode's edition only from a tag.
    func version(_ raw: [String: Any], chapters: [[String: Any]] = [], isEpisode: Bool = false, includeEdition: Bool = true) throws -> [String: Any] {
        guard let id = raw["Id"] as? String else { throw JellyfinError.invalidResponse }
        let streams = raw["MediaStreams"] as? [[String: Any]] ?? []
        let videos = streams.filter { $0["Type"] as? String == "Video" }
        let audios = streams.filter { $0["Type"] as? String == "Audio" }
        let subtitles = streams.filter { $0["Type"] as? String == "Subtitle" }
        let video = videos.first ?? [:]

        var value: [String: Any] = [
            "fileId": Self.numberID(id),
            "duration": Self.seconds(raw["RunTimeTicks"]),
            // Audio tracks are numbered in order; subtitle and video tracks
            // keep Jellyfin's stream index.
            "audioTracks": audios.enumerated().map { ordinal, stream in
                // No number for a stream the server can't be asked for.
                track(stream, index: stream["Index"] is Int ? ordinal : nil)
            },
            "subtitleTracks": subtitles.map { track($0, index: $0["Index"] as? Int ?? -1) },
            "videoTracks": videos.map { stream in
                track(stream, index: stream["Index"] as? Int ?? 0).merging(Self.dynamicRange(stream)) { current, _ in current }
            },
            "chapters": chapters.enumerated().map { index, chapter in
                [
                    "index": index,
                    "startSeconds": Self.seconds(chapter["StartPositionTicks"]),
                    "title": chapter["Name"] as? String ?? String(localized: "Chapter \(index + 1)"),
                ]
            },
        ]
        value["fileName"] = raw["Name"]
        if includeEdition, let edition = MediaEditionNames.edition(
            sourceName: raw["Name"] as? String, path: raw["Path"] as? String, isEpisode: isEpisode
        ) {
            value["editionRaw"] = edition.label
            value["editionKey"] = edition.key
        }
        value["container"] = raw["Container"]
        value["fileSize"] = raw["Size"]
        value["bitrate"] = raw["Bitrate"]
        value["codecVideo"] = video["Codec"]
        value["codecAudio"] = audios.first?["Codec"]
        if let height = video["Height"] as? Int {
            value["resolution"] = "\(Self.resolutionLabel(width: video["Width"] as? Int ?? 0, height: height))p"
        }
        value["hdr"] = (video["VideoRange"] as? String ?? "SDR") != "SDR"
        if let defaultIndex = raw["DefaultAudioStreamIndex"] as? Int {
            value["effectiveAudioTrackIndex"] = audios.firstIndex { $0["Index"] as? Int == defaultIndex }
        }
        for (key, range) in Self.markers(segments: raw[Self.mediaSegmentsKey]) { value[key] = range }
        return value
    }

    // MARK: - Skip markers

    /// Where playback keeps a media source's segments (see
    /// `addingMediaSegments(to:)`) until the source becomes a file version.
    static let mediaSegmentsKey = "VividMediaSegments"

    /// A media source's intro, credits and recap from Jellyfin's media
    /// segments (10.10 and later), as `{start, end}` ranges in seconds. The
    /// earliest valid segment of each kind wins, as with TheIntroDB.
    static func markers(segments: Any?) -> [String: Any] {
        let items = (segments as? [String: Any])?["Items"] as? [[String: Any]] ?? []
        var value: [String: Any] = [:]
        for (type, key) in [("intro", "intro"), ("outro", "credits"), ("recap", "recap")] {
            let ranges = items.filter { ($0["Type"] as? String)?.lowercased() == type }.compactMap { segment -> (Double, Double)? in
                guard segment["StartTicks"] is NSNumber, segment["EndTicks"] is NSNumber else { return nil }
                let start = seconds(segment["StartTicks"]), end = seconds(segment["EndTicks"])
                return end > start ? (start, end) : nil
            }
            if let first = ranges.min(by: { $0.0 < $1.0 }) {
                value[key] = ["start": first.0, "end": first.1]
            }
        }
        return value
    }

    /// The item with each media source's segments attached, for playback.
    /// Segments are optional: an older server, a failed request or one that
    /// takes longer than two seconds leaves a source without them, so this
    /// never fails or holds up playback for long. A refusal (even a 401)
    /// never signs anyone out.
    func addingMediaSegments(to raw: [String: Any]) async -> [String: Any] {
        guard var sources = raw["MediaSources"] as? [[String: Any]] else { return raw }
        let ids = Set(sources.compactMap { $0["Id"] as? String }.filter { (try? JellyfinConnection.id($0)) != nil })
        guard !ids.isEmpty else { return raw }
        enum Outcome: Sendable { case found(String, Data), missing, deadline }
        let connection = connection
        let found = await withTaskGroup(of: Outcome.self) { group -> [String: Data] in
            for id in ids {
                group.addTask {
                    guard let path = try? "/MediaSegments/\(JellyfinConnection.id(id))",
                          let data = await connection.optionalData(path) else {
                        return .missing
                    }
                    return .found(id, data)
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                return .deadline
            }
            var found: [String: Data] = [:]
            var remaining = ids.count
            for await outcome in group {
                switch outcome {
                case .found(let id, let data): found[id] = data; remaining -= 1
                case .missing: remaining -= 1
                case .deadline: remaining = 0
                }
                if remaining == 0 { break }
            }
            group.cancelAll()
            return found
        }
        guard !found.isEmpty else { return raw }
        for index in sources.indices {
            guard let id = sources[index]["Id"] as? String, let data = found[id],
                  let reply = try? JSONSerialization.jsonObject(with: data) else { continue }
            sources[index][Self.mediaSegmentsKey] = reply
        }
        var result = raw
        result["MediaSources"] = sources
        return result
    }

    /// The usual name for a frame size, allowing for cropped widths and
    /// heights; anything smaller than 720p keeps its own height.
    static func resolutionLabel(width: Int, height: Int) -> Int {
        if width >= 7600 || height >= 4200 { return 4320 }
        if width >= 3800 || height >= 2100 { return 2160 }
        // A 2560-wide frame can be 1080p ultrawide.
        if height >= 1400 { return 1440 }
        if width >= 1900 || height >= 1050 { return 1080 }
        if width >= 1260 || height >= 700 { return 720 }
        return height
    }

    /// Stream fields copied across as they are, Jellyfin name > Vivid name.
    private static let copiedTrackFields = [
        "Codec": "codec", "Language": "language", "DisplayTitle": "title", "Title": "embeddedTitle",
        "IsDefault": "default", "IsForced": "forced", "IsHearingImpaired": "hearingImpaired",
        "IsExternal": "external", "Channels": "channels", "ChannelLayout": "layout",
        "SampleRate": "sampleRate", "BitRate": "bitrate", "Width": "width", "Height": "height",
    ]

    func track(_ raw: [String: Any], index: Int?) -> [String: Any] {
        var value: [String: Any] = [:]
        value["index"] = index
        for (source, target) in Self.copiedTrackFields { value[target] = raw[source] }
        return value
    }

    /// A video stream's dynamic range for the player and detail labels (see
    /// `PlayerStreamBadges`). Jellyfin's `VideoRangeType` is the vocabulary
    /// Silo shares (SDR, HDR10, HDR10Plus, HLG, DOVI, DOVIWithHDR10,
    /// DOVIWithHDR10Plus, DOVIWithSDR, DOVIWithHLG, DOVIWithEL,
    /// DOVIWithELHDR10Plus, DOVIInvalid, Unknown), `DvProfile` is the Dolby
    /// Vision profile and `DvBlSignalCompatibilityId` its base-layer
    /// compatibility ID (1 for HDR10, 2 for SDR, 4 for HLG, 6 for Blu-ray).
    /// Values of the wrong type are skipped so they can't break decoding.
    /// `videoRange` and `dolbyVision` stay empty because the phone's Dolby
    /// Vision fact and the Apple TV Continue Watching overlays
    /// (`TVFocusMarquee`) read them; other cards use `OverlaySummary`.
    static func dynamicRange(_ raw: [String: Any]) -> [String: Any] {
        var value: [String: Any] = [:]
        value["videoRangeType"] = raw["VideoRangeType"] as? String
        value["dvProfile"] = raw["DvProfile"] as? Int
        value["dvBlCompatId"] = raw["DvBlSignalCompatibilityId"] as? Int
        value["hdr10Plus"] = raw["Hdr10PlusPresentFlag"] as? Bool
        return value
    }

    // MARK: - Fetching

    func rawItem(_ id: String, fields: String = JellyfinAdapter.fields) async throws -> [String: Any] {
        try await connection.object("GET", "/Items/\(JellyfinConnection.id(id))", query: ["Fields": fields, "EnableUserData": "true"])
    }

    /// The reply for a page of items. A list of IDs too long for one address,
    /// as a long watchlist's is, is read in batches (``LongIDListRequest``),
    /// and the Watchlist page's own order is made here (``WatchlistOrderRequest``).
    func itemsData(_ path: String?, query: [String: String]) async throws -> Data {
        let itemsPath = "/Items"
        guard path == nil, query["Ids"] != nil else { return try await connection.data("GET", path ?? itemsPath, query: query) }
        let connection = connection
        let listings = longLists
        let read: @Sendable ([String: String]) async throws -> Data = { query in
            try await LongIDListRequest(
                query: query, identity: connection.identity, sortFields: Self.longListSorts,
                unsupportedSort: JellyfinError.unsupportedFeature, invalidResponse: JellyfinError.invalidResponse,
                url: { try JellyfinConnection.url(serverURL: connection.serverURL, path: itemsPath, query: $0) },
                fetch: { try await connection.data("GET", itemsPath, query: $0) }
            ).page(listings: listings)
        }
        let data: Data
        if query["SortBy"] == WatchlistOrder.requestSort {
            let added = ProviderWatchlistStore.addedDates(prefix: storagePrefix)
            var newest = query
            newest["Ids"] = WatchlistOrderRequest.ids(
                (query["Ids"] ?? "").split(separator: ",").map(String.init), added: added
            ).joined(separator: ",")
            data = try await WatchlistOrderRequest(
                query: newest, added: added, identity: connection.identity,
                address: JellyfinConnection.url(serverURL: connection.serverURL, path: itemsPath, query: [:]),
                invalidResponse: JellyfinError.invalidResponse, fetch: read
            ).page(listings: listings)
        } else {
            data = try await read(query)
        }
        try await connection.validate()
        return data
    }

    /// Jellyfin's sorts and the item values they read.
    private static let longListSorts: [String: LongIDListRequest.SortField] = [
        "SortName": .init(property: "SortName", kind: .name, field: "SortName"),
        "ProductionYear": .init(property: "ProductionYear", kind: .number),
        "PremiereDate": .init(property: "PremiereDate", kind: .date),
        "DateCreated": .init(property: "DateCreated", kind: .date, field: "DateCreated"),
        "CommunityRating": .init(property: "CommunityRating", kind: .number),
        "Runtime": .init(property: "RunTimeTicks", kind: .number),
        "DateLastContentAdded": .init(property: "DateLastMediaAdded", kind: .date, field: "DateLastMediaAdded"),
    ]

    /// A page of items as a catalogue response. Without a `path` it searches
    /// the user's whole library.
    func items(_ path: String? = nil, query: [String: String] = [:]) async throws -> [String: Any] {
        var defaults = ["UserId": userID, "Fields": Self.fields, "EnableUserData": "true"]
        if path == nil { defaults["Recursive"] = "true" }
        let merged = defaults.merging(query) { _, new in new }
        let data = try await itemsData(path, query: merged)
        guard let raw = try data.isEmpty ? [:] : JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw JellyfinError.invalidResponse
        }
        let converted = try convert(raw["Items"] as? [[String: Any]] ?? [])
        let total = raw["TotalRecordCount"] as? Int ?? converted.count
        let start = Int(merged["StartIndex"] ?? "0") ?? 0
        return ["items": converted, "total": total, "totalExact": true, "hasMore": start + converted.count < total]
    }

    func libraryViews() async throws -> [String: Any] {
        let result = try await connection.object("GET", "/UserViews")
        let libraries = (result["Items"] as? [[String: Any]] ?? []).compactMap(JellyfinLibraryDirectory.Library.init)
        await JellyfinLibraryDirectory.shared.remember(libraries: libraries, connection: connection)
        try await connection.validate()
        return result
    }

    /// The Jellyfin ID of the library Vivid numbers `number`.
    func libraryID(_ number: String) async throws -> String {
        try await libraryInfo(number).id
    }

    func libraryInfo(_ number: String) async throws -> (id: String, type: String?) {
        try await connection.validate()
        if let cached = await JellyfinLibraryDirectory.shared.library(number, connection: connection) {
            try await connection.validate()
            return (try JellyfinConnection.id(cached.id), cached.type)
        }
        let views = try await libraryViews()
        let libraries = (views["Items"] as? [[String: Any]] ?? []).compactMap(JellyfinLibraryDirectory.Library.init)
        guard let library = libraries.first(where: { String(Self.numberID($0.id)) == number }) else { throw JellyfinError.invalidResponse }
        return (try JellyfinConnection.id(library.id), library.type)
    }

    // MARK: - Seasons and episodes

    /// A season's episodes. With a resume episode (the version the season's
    /// resume point is in), that episode's row takes the place of the one
    /// with its number, so the list resumes the right version.
    func episodes(seriesID: String, seasonNumber: String, resumeEpisodeID: String?) async throws -> [String: Any] {
        async let page = connection.object("GET", "/Shows/\(JellyfinConnection.id(seriesID))/Episodes", query: episodesQuery(season: seasonNumber))
        async let resume = resumeItem(resumeEpisodeID)
        var rows = try await page["Items"] as? [[String: Any]] ?? []
        if let selected = try await resume {
            guard selected["Id"] as? String == resumeEpisodeID,
                  selected["Type"] as? String == "Episode",
                  selected["SeriesId"] as? String == seriesID,
                  selected["ParentIndexNumber"] as? Int == Int(seasonNumber),
                  let episodeNumber = selected["IndexNumber"] as? Int
            else { throw JellyfinError.invalidResponse }
            if let index = rows.firstIndex(where: { $0["Id"] as? String == resumeEpisodeID })
                ?? rows.firstIndex(where: {
                    $0["ParentIndexNumber"] as? Int == Int(seasonNumber) && $0["IndexNumber"] as? Int == episodeNumber
                }) {
                rows[index] = selected
            } else {
                rows.append(selected)
            }
        }
        try await connection.validate()
        return ["episodes": try convert(rows)]
    }

    /// A season's episodes, from `/Shows/{id}/Episodes`.
    func episodesQuery(season: String) -> [String: String] {
        [
            "Season": season, "UserId": userID, "EnableUserData": "true",
            "Fields": Self.episodeFields, "Recursive": "false", "IncludeItemTypes": "Episode",
            "SortBy": "ParentIndexNumber,IndexNumber", "SortOrder": "Ascending",
        ]
    }

    /// Films and episodes the user has watched, the last one first.
    static func historyQuery(limit: String) -> [String: String] {
        [
            "IncludeItemTypes": "Movie,Episode", "Filters": "IsPlayed", "SortBy": "DatePlayed", "SortOrder": "Descending",
            "Limit": limit, "Fields": "Overview,Genres", "EnableTotalRecordCount": "false",
        ]
    }

    /// Every episode of a series that has a file, for Live. The files are
    /// asked for because an episode without any reads as missing.
    var wholeSeriesQuery: [String: String] {
        [
            "UserId": userID, "EnableUserData": "true", "Fields": "Overview,MediaSources", "IsMissing": "false",
            "Recursive": "false", "IncludeItemTypes": "Episode",
            "SortBy": "ParentIndexNumber,IndexNumber", "SortOrder": "Ascending",
        ]
    }

    /// A deleted resume version mustn't hide the rest of the season, so a
    /// 404 reads as none. Sign-in, cancellation and other failures still throw.
    private func resumeItem(_ id: String?) async throws -> [String: Any]? {
        guard let id else { return nil }
        do {
            return try await rawItem(id)
        } catch HTTPError.http(statusCode: 404, body: _) {
            try await connection.validate()
            return nil
        }
    }

    /// A started episode still counts as unplayed. Keep progress unknown for
    /// Trakt until an episode is watched, except for a confirmed empty season
    /// which the spoiler policy skips when it has zero unplayed episodes.
    static func seasonProgress(total: Int?, unplayed: Int?) -> (watched: Int?, unplayed: Int?) {
        let progress = MediaServerItem.seasonProgress(total: total, unplayed: unplayed)
        if (progress.watched ?? 0) > 0 || (total == 0 && unplayed == 0) { return progress }
        return (nil, nil)
    }

    func seasonRows(_ rows: [[String: Any]], episodes: [[String: Any]]? = nil) throws -> [[String: Any]] {
        let seasons = rows.filter { $0["Type"] as? String == "Season" }
        // A season in the season list carries its own poster when it has
        // one, as Emby's does. `convert` gives a season its series' poster,
        // which stays as the fallback.
        let converted = zip(seasons, try convert(seasons)).map { raw, season in
            guard let own = image(raw, kind: "Primary") else { return season }
            var season = season
            season["posterUrl"] = own
            return season
        }
        guard let episodes else { return converted }
        return zip(seasons, converted).map { raw, season in
            Self.countingGroupedVersions(season, seasonNumber: raw["IndexNumber"] as? Int, episodes: episodes)
        }
    }

    /// Jellyfin 12.2 can count every version of an episode in a season's
    /// RecursiveItemCount and UnplayedItemCount, so 8 episodes with two
    /// versions each report 16. The episode list groups versions into one
    /// row, so these rows give matching counts. Nil when the list can't be
    /// read, which leaves the server's counts in place.
    func groupedEpisodeRows(seriesID: String, seasonNumber: Int? = nil) async -> [[String: Any]]? {
        var query = [
            "UserId": userID, "EnableUserData": "true", "EnableImages": "false", "Fields": "MediaSourceCount",
            "Recursive": "false", "IncludeItemTypes": "Episode",
        ]
        if let seasonNumber { query["Season"] = String(seasonNumber) }
        guard let id = try? JellyfinConnection.id(seriesID),
              let page = try? await connection.object("GET", "/Shows/\(id)/Episodes", query: query)
        else { return nil }
        return page["Items"] as? [[String: Any]]
    }

    /// Jellyfin groups versions in a season's ChildCount only when
    /// RecursiveItemCount isn't requested with it, so a lower ChildCount
    /// there means a season is counting versions.
    nonisolated static func countsVersions(_ seasons: [[String: Any]], grouped: [[String: Any]]) -> Bool {
        let childCounts = Dictionary(grouped.compactMap { row in
            (row["Id"] as? String).map { ($0, row["ChildCount"] as? Int) }
        }) { first, _ in first }
        return seasons.contains { season in
            guard let id = season["Id"] as? String,
                  let total = season["RecursiveItemCount"] as? Int,
                  let child = childCounts[id] ?? nil
            else { return false }
            return child < total
        }
    }

    /// Recounts a season from its grouped episode rows when any of them has
    /// more than one version; seasons without versions keep the server's
    /// counts. Rows match by season number, because a season merged across
    /// libraries has a different ID in each.
    nonisolated static func countingGroupedVersions(_ season: [String: Any], seasonNumber: Int?, episodes: [[String: Any]]) -> [String: Any] {
        guard let seasonNumber else { return season }
        let rows = episodes.filter {
            $0["ParentIndexNumber"] as? Int == seasonNumber && $0["LocationType"] as? String != "Virtual"
        }
        guard rows.contains(where: { $0["MediaSourceCount"] as? Int ?? 1 > 1 }) else { return season }
        let watched = rows.filter { ($0["UserData"] as? [String: Any])?["Played"] as? Bool == true }.count
        var value = season
        value["episodeCount"] = rows.count
        var state: [String: Any] = ["played": watched == rows.count]
        if watched > 0 {
            state["watchedCount"] = watched
            state["unplayedCount"] = rows.count - watched
        }
        value["userData"] = state
        return value
    }

    // MARK: - Home

    nonisolated static func excludesHomeRow(id: String, type: String, title: String) -> Bool {
        let excluded: Set<String> = ["featured", "spotlight", "recentlyadded", "recentlyadd"]
        return [id, type, title].contains { excluded.contains($0.lowercased().filter { $0.isLetter || $0.isNumber }) }
    }

    /// Continue Watching, Next Up, then a Latest row for each movie, series
    /// or mixed library the user hasn't excluded (only the given library's,
    /// for a library page). Independent requests run together; Latest rows
    /// load two at a time, in the server's order. A row the server answers
    /// with an error stays empty, unless `HomeRowRecovery` says the failure
    /// fails Home. `shown` is the rows Home has shown before; nil reads them.
    func home(library: String? = nil, shown: HomeRowRecovery.ShownRows? = nil) async throws -> [String: Any] {
        let parent: String?
        if let library { parent = try await libraryID(library) } else { parent = nil }
        async let viewsRequest = libraryViews()
        async let userRequest = connection.object("GET", "/Users/\(userID)")
        async let resumeRequest = homeRow { try await playbackRow(nextUp: false, counted: false, parent: parent) }
        async let nextRequest = homeRow { try await playbackRow(nextUp: true, counted: false, parent: parent) }
        let (views, user) = try await (viewsRequest, userRequest)

        let excluded = Set((user["Configuration"] as? [String: Any])?["LatestItemsExcludes"] as? [String] ?? [])
        let libraries = (views["Items"] as? [[String: Any]] ?? []).compactMap { view -> (id: String, name: String)? in
            guard let id = view["Id"] as? String,
                  let name = view["Name"] as? String,
                  parent == nil || parent == id,
                  !excluded.contains(id),
                  ["movies", "tvshows", "mixed", ""].contains(view["CollectionType"] as? String ?? "")
            else { return nil }
            return (id, name)
        }

        // Read once, when the first row fails.
        var shownRows = shown
        let memoryScope = storagePrefix + "|" + (parent ?? "")

        var latestRows: [HomeRow] = []
        for offset in stride(from: 0, to: libraries.count, by: 2) {
            try Task.checkCancellation()
            let pair = Array(libraries[offset..<min(offset + 2, libraries.count)])
            async let first = homeRow { try await latest(parent: pair[0].id) }
            var loaded: [Result<[String: Any], Error>]
            if pair.count > 1 {
                async let second = homeRow { try await latest(parent: pair[1].id) }
                // A failure that fails Home throws as soon as its row
                // answers, as it always has: that cancels the second request
                // and asks for no more libraries.
                loaded = [await first]
                try await throwIfFailsHome(loaded[0], id: "latestmedia_" + pair[0].id, shown: &shownRows, scope: memoryScope)
                loaded.append(await second)
            } else {
                loaded = [await first]
            }
            for (library, result) in zip(pair, loaded) {
                let id = "latestmedia_" + library.id
                try await throwIfFailsHome(result, id: id, shown: &shownRows, scope: memoryScope)
                let title = String(localized: "Latest \(library.name)", comment: "Home row of a library's newest items; the library name comes from the server")
                latestRows.append(HomeRow(id: id, title: title, result: result))
            }
        }

        let resume = await resumeRequest
        try await throwIfFailsHome(resume, id: "continue_watching", shown: &shownRows, scope: memoryScope)
        let next = await nextRequest
        try await throwIfFailsHome(next, id: "next_up", shown: &shownRows, scope: memoryScope)
        try await connection.validate()
        let rows = [
            HomeRow(id: "continue_watching", title: String(localized: "Continue Watching"), result: resume),
            HomeRow(id: "next_up", title: String(localized: "Next Up"), result: next),
        ] + latestRows
        // What's left failed in rows Home has never shown.
        let failures = rows.compactMap { row -> HomeRowRecovery.Failure? in
            guard case .failure(let error) = row.result else { return nil }
            return HomeRowRecovery.Failure(id: row.id, sectionType: row.id, error: error)
        }
        if !failures.isEmpty {
            if let failure = HomeRowRecovery.homeFailure(in: failures, rowsLoaded: rows.count, shown: shownRows ?? .none) {
                throw failure
            }
            HomeRowRecovery.noteLeftEmpty(failures)
        }

        return ["sections": rows.map { row in
            guard case .success(let catalog) = row.result else {
                // A row that failed has an unknown count, not zero.
                var failed = section(row.id, row.title, [:])
                failed.removeValue(forKey: "totalCount")
                return failed
            }
            let loaded = section(row.id, row.title, catalog)
            if let items = loaded["items"] as? [Any], !items.isEmpty {
                HomeRowMemory.shared.remember(id: row.id, sectionType: row.id, scope: memoryScope)
            }
            return loaded
        }]
    }

    /// A Home row and how its request went.
    private struct HomeRow {
        let id: String
        let title: String
        let result: Result<[String: Any], Error>
    }

    /// Throws a row's failure when it fails Home whatever the other rows do:
    /// one that isn't about the row, or one from a row Home has shown.
    private func throwIfFailsHome(
        _ result: Result<[String: Any], Error>, id: String, shown: inout HomeRowRecovery.ShownRows?, scope: String
    ) async throws {
        guard case .failure(let error) = result else { return }
        if HomeRowRecovery.failsHome(error) { throw error }
        let rows: HomeRowRecovery.ShownRows
        if let shown { rows = shown } else { rows = await HomeRowRecovery.shownRows(scope: scope) }
        shown = rows
        if rows.contains(HomeRowRecovery.Failure(id: id, sectionType: id, error: error)) { throw error }
    }

    /// Runs a row's request, keeping its failure for `home` to weigh.
    private func homeRow(_ load: () async throws -> [String: Any]) async -> Result<[String: Any], Error> {
        do { return .success(try await load()) } catch { return .failure(error) }
    }

    /// `counted` asks for the total too, which Jellyfin 10.11 finds for Next
    /// Up by looking up the next episode of every started series. Home shows
    /// one page and never reads it; See All needs it for `hasMore`, because
    /// an uncounted Next Up reports a total of 0.
    private func playbackRow(
        nextUp: Bool, counted: Bool, parent: String? = nil, offset: String? = nil, limit: String = "20"
    ) async throws -> [String: Any] {
        let load: (String?) async throws -> [String: Any] = { offset in
            var query = ["Limit": limit, "MediaTypes": "Video", "Fields": Self.homeFields]
            query["ParentId"] = parent
            query["StartIndex"] = offset
            if !counted { query["EnableTotalRecordCount"] = "false" }
            if nextUp { query["EnableResumable"] = "false" }
            return try await items(nextUp ? "/Shows/NextUp" : "/UserItems/Resume", query: query)
        }
        // A library's own page keeps the server's order.
        return nextUp && parent == nil ? try await withReturningShows(offset: offset, load) : try await load(offset)
    }

    /// The episodes that start a new season of a show the profile had
    /// finished, found as the Calendar finds them, by when each was added.
    private func returningShows() async throws -> [ReturningShow] {
        let page = try await items("/Shows/NextUp", query: [
            "Limit": "200", "Fields": "DateCreated", "EnableImages": "false", "MediaTypes": "Video",
            "EnableResumable": "false", "EnableTotalRecordCount": "false",
        ])
        let candidates = NextUpReturnPolicy.candidates(
            try Self.decode(page, as: NextUpReturnPolicy.Page.self).items, now: Date()
        )
        var lastWatched: [String: Date] = [:]
        for show in candidates {
            // The show's last played episode, or nothing if it can't be read.
            var query = CalendarStore.nativeHistoryQuery(.jellyfin, page: 0)
            query["ParentId"] = show.seriesId
            query["Limit"] = "1"
            query["UserId"] = userID
            guard let data = await connection.optionalData("/Items", query: query) else { continue }
            lastWatched[show.seriesId] = CalendarStore.nativeRecentWatches(data).first?.watchedAt
        }
        return NextUpReturnPolicy.returned(candidates, lastWatched: lastWatched)
    }

    /// `load`'s page of Next Up with returning shows first. The search for
    /// them follows Home's first page in the background, for the next time.
    private func withReturningShows(
        offset: String?, _ load: (String?) async throws -> [String: Any]
    ) async throws -> [String: Any] {
        guard connection.identity != nil else { return try await load(offset) }
        let scope = storagePrefix
        let page = try await NextUpReturns.shared.page(
            scope: scope, offset: offset.flatMap { Int($0) } ?? 0,
            load: { try await load($0 == 0 ? offset : String($0)) },
            next: { series in
                try await items("/Shows/NextUp", query: [
                    "SeriesId": series, "Limit": "1", "Fields": Self.homeFields, "MediaTypes": "Video",
                    "EnableResumable": "false", "EnableTotalRecordCount": "false",
                ])
            }
        )
        if offset == nil, connection.sessionOverride == nil {
            let adapter = self
            Task(priority: .utility) {
                await NextUpReturns.shared.refreshIfDue(scope) { try await adapter.returningShows() }
            }
        }
        return page
    }

    func homePage(id: String, offset: String, limit: String) async throws -> [String: Any] {
        guard id == "continue_watching" || id == "next_up" else { throw JellyfinError.unsupportedFeature }
        var page = try await playbackRow(nextUp: id == "next_up", counted: true, offset: offset, limit: limit)
        page["items"] = section(id, "", page)["items"]
        return page
    }

    private func latest(parent: String) async throws -> [String: Any] {
        let latest = try await connection.request(
            "GET", "/Items/Latest",
            query: ["ParentId": parent, "Limit": "20", "Fields": Self.homeFields, "EnableUserData": "true"]
        )
        let rows = try convert(latest as? [[String: Any]] ?? [])
        return ["items": rows, "total": rows.count]
    }

    /// A Home row. On Continue Watching and Next Up, an episode card shows
    /// the series background (the episode's own backdrop, if it has one)
    /// with its still kept as `backdropUrl`; other places that use these rows
    /// keep the episode still. Continue Watching removal is Silo only, so
    /// the rows follow the server.
    func section(_ id: String, _ title: String, _ catalog: [String: Any], featured: Bool = false) -> [String: Any] {
        let playbackRow = ["continue_watching", "next_up"].contains(id)
        let rows = (catalog["items"] as? [[String: Any]] ?? []).map { item in
            var card = item
            if playbackRow,
               item["type"] as? String == "episode",
               let still = item["stillUrl"] as? String, !still.isEmpty {
                card["seriesBackdropUrl"] = item["backdropUrl"]
                card["backdropUrl"] = still
            }
            return card
        }
        return ["id": id, "sectionType": id, "title": title, "featured": featured, "items": rows, "totalCount": rows.count]
    }

    // MARK: - Local storage

    /// People, the watchlist and track choices are kept on the device, per
    /// server and user.
    var storagePrefix: String {
        "vivid.jellyfin." + (connection.identity?.account.serverId ?? connection.serverURL) + "." + userID
    }

    /// Vivid's person routes use numeric IDs, so Jellyfin's own ID is kept
    /// for each, letting navigation and filmographies round-trip.
    func rememberPerson(_ nativeID: String) -> String {
        let routeID = String(Self.numberID(nativeID))
        JellyfinPeopleStore.shared.remember(routeID: routeID, nativeID: nativeID, partition: storagePrefix)
        return routeID
    }

    func nativePersonID(_ routeID: String) throws -> String {
        guard let id = JellyfinPeopleStore.shared.nativeID(routeID: routeID, partition: storagePrefix) else {
            throw JellyfinError.invalidResponse
        }
        return try JellyfinConnection.id(id)
    }

    var watchlistIDs: [String] {
        ProviderWatchlistStore.ids(prefix: storagePrefix)
    }

    func trackPreference(_ kind: String, id: String) -> [String: Any] {
        guard let data = UserDefaults.standard.data(forKey: storagePrefix + "." + kind + "." + id) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }
}
