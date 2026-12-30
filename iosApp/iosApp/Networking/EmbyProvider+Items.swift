import CryptoKit
import Foundation

/// Turns Emby's API into the Silo-shaped JSON Vivid's models decode. The
/// shared HTTP client hands an Emby account's `/api/v1` requests to `route`
/// (in `EmbyProvider+Routes.swift`); this file converts items, versions and
/// tracks, and `EmbyProvider+Home.swift` builds Home.
struct EmbyAdapter {
    let connection: EmbyConnection
    let longLists: LongIDListings

    init(connection: EmbyConnection) {
        self.connection = connection
        // Only a captured sign-in can share entries across adapter instances.
        longLists = connection.identity == nil ? LongIDListings() : .shared
    }

    var userID: String { connection.userID! }

    /// Emby's lists leave out a date, rating or last played date that isn't
    /// named here, as they do the year. A single item sends them all.
    static let fields = "ProductionYear,PremiereDate,Overview,Genres,Studios,People,ProviderIds,MediaSources,MediaStreams,Chapters,DateCreated,UserData,SortName,Taglines,ChildCount,RecursiveItemCount,PrimaryImageAspectRatio"
    /// A season's episode list. Its rows (`EpisodeListItem`) hold no cast,
    /// crew or chapters, so it leaves those out of `fields`.
    static let episodeFields = "ProductionYear,PremiereDate,Overview,Genres,Studios,ProviderIds,MediaSources,MediaStreams,DateCreated,UserData,SortName,Taglines,ChildCount,RecursiveItemCount,PrimaryImageAspectRatio"
    /// A series' season list. Its rows (`Season`) hold no files either.
    static let seasonFields = "ProductionYear,PremiereDate,Overview,Genres,Studios,ProviderIds,DateCreated,UserData,SortName,Taglines,ChildCount,RecursiveItemCount,PrimaryImageAspectRatio"
    /// Grid and search pages never show cast, chapters or file details, so
    /// they skip the heaviest fields, matching Jellyfin's browse requests.
    static let browseFields = "ProductionYear,PremiereDate,OfficialRating,CommunityRating,CriticRating,Overview,Genres,Studios,ProviderIds,DateCreated,UserData,SortName,Status,EndDate"
    /// What a list needs to send `UserData.LastPlayedDate`, from Emby 4.8.1.
    /// Older servers ignore the name.
    static let lastPlayedField = "UserDataLastPlayedDate"
    /// Home and See All use the same card metadata as the grid, and when each
    /// card was last played.
    static let homeFields = browseFields + "," + lastPlayedField

    // MARK: - Values

    /// Emby ticks (100 ns) as seconds; anything missing, negative or not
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

    /// The whole-number ID Vivid's models need for an Emby ID: the number
    /// itself when it is one, otherwise 56 bits of its SHA-256.
    static func numberID(_ raw: String) -> Int {
        if let numeric = Int(raw), numeric >= 0 { return numeric }
        return SHA256.hash(data: Data(raw.utf8)).prefix(7).reduce(0) { ($0 << 8) | Int($1) }
    }

    /// One item's watch state as a `ProgressPullItem` row. Emby clears the
    /// position when it marks an item played, so played rows report 0.
    static func progress(_ raw: [String: Any]) -> [String: Any]? {
        guard let id = raw["Id"] as? String, (try? EmbyConnection.id(id)) != nil else { return nil }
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
        guard let imageID, let tag, (try? EmbyConnection.id(imageID)) != nil else { return nil }
        let query = ["tag": tag, "maxWidth": kind == "Backdrop" ? "1920" : "780", "quality": "90"]
        return try? EmbyConnection.url(serverURL: connection.serverURL, path: "/Items/\(imageID)/Images/\(kind)", query: query).absoluteString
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

    /// Fields copied across as they are, Emby name > Vivid name.
    private static let copiedItemFields = [
        "ProductionYear": "year", "Overview": "overview", "OfficialRating": "contentRating",
        "Genres": "genres",
        "PremiereDate": "releaseDate", "DateCreated": "addedAt", "SeriesId": "seriesId",
        "SeriesName": "seriesTitle", "ParentIndexNumber": "seasonNumber", "IndexNumber": "episodeNumber",
        "ChildCount": "episodeCount", "Status": "showStatus", "SortName": "sortTitle", "EndDate": "endDate",
    ]

    func item(_ raw: [String: Any], watchlist: Set<String>, includeEditions: Bool = true) throws -> [String: Any] {
        guard let id = raw["Id"] as? String, let name = raw["Name"] as? String else { throw EmbyError.invalidResponse }
        _ = try EmbyConnection.id(id)
        let kind = (raw["Type"] as? String ?? "Movie").lowercased()
        let user = raw["UserData"] as? [String: Any] ?? [:]
        let played = user["Played"] as? Bool ?? false
        let duration = Self.seconds(raw["RunTimeTicks"])
        let position = Self.seconds(user["PlaybackPositionTicks"])
        guard let runtime = Int(exactly: (duration / 60).rounded(.towardZero)) else { throw EmbyError.invalidResponse }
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
            "versions": try Self.versionSources(raw, duration: duration).map {
                try version($0.source, chapters: $0.usesItemChapters ? chapters : [], isEpisode: kind == "episode", includeEdition: includeEditions)
            },
        ]
        for (source, target) in Self.copiedItemFields { value[target] = raw[source] }
        value["ratingRtCritic"] = MediaServerItem.number(raw["CriticRating"]) as? Int
        value["ratingTmdb"] = MediaServerItem.number(raw["CommunityRating"])?.doubleValue
        value["originalLanguage"] = raw["OriginalLanguage"] as? String
        let credits = MediaServerItem.credits(raw["People"] as? [[String: Any]] ?? []) { $0["Type"] as? String }
        value["cast"] = members(credits.cast, cast: true)
        value["crew"] = members(credits.crew, cast: false)
        let poster = image(raw, kind: "Primary")
        value["posterUrl"] = poster
        value["stillUrl"] = poster
        value["backdropUrl"] = image(raw, kind: "Backdrop")
        value["logoUrl"] = image(raw, kind: "Logo")
        value["airDate"] = raw["PremiereDate"]
        value["progressUpdatedAt"] = user["LastPlayedDate"]
        value["studios"] = (raw["Studios"] as? [[String: Any]])?.compactMap { $0["Name"] as? String }

        // Per ID, so one null or non-text value (which Emby can send)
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
            let children = MediaServerItem.jsonCount(raw["ChildCount"])
            value["seasonCount"] = MediaServerItem.jsonCount(raw["SeasonCount"]) ?? children
            value["episodeCount"] = MediaServerItem.jsonCount(raw["RecursiveItemCount"])
        case "season":
            let seasonNumber = raw["IndexNumber"] as? Int
            let count = MediaServerItem.jsonCount(raw["RecursiveItemCount"]) ?? MediaServerItem.jsonCount(raw["ChildCount"])
            value["seasonNumber"] = seasonNumber ?? 0
            value["episodeCount"] = count ?? 0
            var state = value["userData"] as? [String: Any] ?? [:]
            let unplayed = MediaServerItem.number(user["UnplayedItemCount"]) as? Int
            let progress = MediaServerItem.seasonProgress(total: count, unplayed: unplayed)
            // As the typed route: nothing watched keeps the counts unknown.
            if (progress.watched ?? 0) > 0 {
                state["unplayedCount"] = progress.unplayed
                state["watchedCount"] = progress.watched
            }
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

    func personPhoto(id: String?, tag: String?) -> String? {
        guard let id, let tag else { return nil }
        return try? EmbyConnection.url(
            serverURL: connection.serverURL,
            path: "/Items/\(EmbyConnection.id(id))/Images/Primary",
            query: ["tag": tag, "maxWidth": "300"]
        ).absoluteString
    }

    private func members(_ people: [[String: Any]], cast: Bool) -> [[String: Any]] {
        people.compactMap { person in
            guard let name = person["Name"] as? String else { return nil }
            var member: [String: Any] = ["name": name]
            let id = person["Id"] as? String
            member["personId"] = id
            member["photoUrl"] = personPhoto(id: id, tag: person["PrimaryImageTag"] as? String)
            if cast {
                member["character"] = person["Role"] as? String
            } else {
                member["job"] = MediaServerItem.crewJob(role: person["Role"] as? String, type: person["Type"] as? String)
            }
            return member
        }
    }

    // MARK: - Versions and tracks

    /// One media source as a file version, with its tracks and the item's
    /// chapters. `isEpisode` reads an episode's edition only from a tag.
    func version(_ raw: [String: Any], chapters: [[String: Any]] = [], isEpisode: Bool = false, includeEdition: Bool = true) throws -> [String: Any] {
        guard let id = raw["Id"] as? String else { throw EmbyError.invalidResponse }
        let streams = raw["MediaStreams"] as? [[String: Any]] ?? []
        let videos = streams.filter { $0["Type"] as? String == "Video" }
        let audios = streams.filter { $0["Type"] as? String == "Audio" }
        let subtitles = streams.filter { $0["Type"] as? String == "Subtitle" }
        let video = videos.first ?? [:]

        var value: [String: Any] = [
            "fileId": Self.numberID(id),
            "duration": Self.seconds(raw["RunTimeTicks"]),
            // Audio tracks are numbered in order; subtitle and video tracks
            // keep Emby's stream index.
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
        for (key, range) in Self.markers(chapters: chapters, duration: Self.seconds(raw["RunTimeTicks"])) {
            value[key] = range
        }
        return value
    }

    // MARK: - Skip markers

    /// Seconds a version's runtime may differ from the item's and still be
    /// the same cut.
    static let sameCutToleranceSeconds: Double = 2

    /// The item's media sources, each marked with whether the item's chapter
    /// markers belong to it. Emby keeps chapters on the item, from its main
    /// file, so another version gets them only when it's the same cut (the
    /// same runtime, such as a 4K and a 1080p copy); a longer or shorter cut
    /// gets no markers rather than the main file's.
    static func versionSources(_ raw: [String: Any], duration: Double) -> [(source: [String: Any], usesItemChapters: Bool)] {
        let sources = raw["MediaSources"] as? [[String: Any]] ?? []
        return zip(sources, usesItemChapters(runtimes: sources.map { seconds($0["RunTimeTicks"]) }, duration: duration))
            .map { ($0, $1) }
    }

    /// For each media source's runtime in seconds, whether the item's
    /// chapters belong to it (see ``versionSources(_:duration:)``).
    static func usesItemChapters(runtimes: [Double], duration: Double) -> [Bool] {
        guard runtimes.count > 1 else { return runtimes.map { _ in true } }
        return runtimes.map { runtime in
            duration > 0 && runtime > 0 && abs(runtime - duration) <= sameCutToleranceSeconds
        }
    }

    /// Whether the item's chapter markers belong to `source`, by the same
    /// rule as ``versionSources(_:duration:)``, for a source that may not be
    /// one of the item's own, such as a file Emby converted for a download.
    static func usesItemMarkers(_ raw: [String: Any], for source: [String: Any]) -> Bool {
        guard let sources = raw["MediaSources"] as? [[String: Any]], sources.count > 1 else { return true }
        let duration = seconds(raw["RunTimeTicks"]), runtime = seconds(source["RunTimeTicks"])
        return duration > 0 && runtime > 0 && abs(runtime - duration) <= sameCutToleranceSeconds
    }

    /// The longest intro taken from an `IntroStart` with no `IntroEnd`.
    static let maximumUnendedIntroSeconds: Double = 180

    /// The intro and credits from Emby's chapter markers, as `{start, end}`
    /// ranges in seconds: `IntroStart` to the next `IntroEnd`, and
    /// `CreditsStart` to the end of the file. Without a later `IntroEnd`, the
    /// intro ends at the next chapter, but only when that's within
    /// ``maximumUnendedIntroSeconds``, so a skip never jumps over real
    /// content. Emby has no recap marker.
    static func markers(chapters: [[String: Any]], duration: Double) -> [String: Any] {
        let found = markerRanges(
            chapters: chapters.map { (markerType: $0["MarkerType"] as? String, startTicks: ($0["StartPositionTicks"] as? NSNumber)?.doubleValue) },
            duration: duration
        )
        var value: [String: Any] = [:]
        if let intro = found.intro { value["intro"] = ["start": intro.start, "end": intro.end] }
        if let credits = found.credits { value["credits"] = ["start": credits.start, "end": credits.end] }
        return value
    }

    /// ``markers(chapters:duration:)`` for each chapter's marker type and
    /// start in ticks, shared by the typed answers.
    static func markerRanges(
        chapters: [(markerType: String?, startTicks: Double?)], duration: Double
    ) -> (intro: TimeRange?, credits: TimeRange?) {
        func starts(_ type: String?) -> [Double] {
            chapters.filter { chapter in
                guard let type else { return true }
                return chapter.markerType?.lowercased() == type.lowercased()
            }
            .compactMap { $0.startTicks.map { seconds(ticks: $0) } }
            .sorted()
        }
        let nextChapter = { (start: Double) in
            starts(nil).first { $0 > start }.flatMap { $0 - start <= maximumUnendedIntroSeconds ? $0 : nil }
        }
        var intro: TimeRange?
        var credits: TimeRange?
        if let start = starts("IntroStart").first,
           let end = starts("IntroEnd").first(where: { $0 > start }) ?? nextChapter(start) {
            intro = TimeRange(start: start, end: end)
        }
        if let start = starts("CreditsStart").first, duration > start {
            credits = TimeRange(start: start, end: duration)
        }
        return (intro, credits)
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

    /// Stream fields copied across as they are, Emby name > Vivid name.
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

    /// A video stream's dynamic range for the player and detail labels, in the
    /// words Silo and Jellyfin use (see `PlayerStreamBadges`).
    ///
    /// `ExtendedVideoType` is DolbyVision, Hdr10, Hdr10Plus, HyperLogGamma or
    /// None; servers that don't send it only have the display text in
    /// `VideoRange` ("Dolby Vision", "HDR 10", "SDR"). `ExtendedVideoSubtype`
    /// (spelt `ExtendedVideoSubType` in Emby's API reference) names Dolby
    /// Vision as `DoviProfile` plus the profile and the base-layer
    /// compatibility ID, always two digits ("DoviProfile02" to
    /// "DoviProfile92"), so "DoviProfile81" is profile 8 with ID 1. `videoRange`
    /// and `dolbyVision` stay empty because the phone's Dolby Vision fact and
    /// the Apple TV Continue Watching overlays (`TVFocusMarquee`) read them;
    /// other cards use `OverlaySummary`.
    static func dynamicRange(_ raw: [String: Any]) -> [String: Any] {
        let range = dynamicRange(
            extended: raw["ExtendedVideoType"] as? String,
            display: raw["VideoRange"] as? String,
            subtype: raw["ExtendedVideoSubtype"] as? String ?? raw["ExtendedVideoSubType"] as? String
        )
        var value: [String: Any] = [:]
        value["videoRangeType"] = range.rangeType
        value["dvProfile"] = range.dvProfile
        value["dvBlCompatId"] = range.dvBlCompatId
        return value
    }

    /// ``dynamicRange(_:)`` for typed stream fields.
    static func dynamicRange(
        extended: String?, display: String?, subtype: String?
    ) -> (rangeType: String?, dvProfile: Int?, dvBlCompatId: Int?) {
        let type = rangeType(extended: extended ?? "", display: display ?? "")
        let subtype = subtype ?? ""
        let digits = subtype.hasPrefix("DoviProfile") ? subtype.dropFirst("DoviProfile".count) : ""
        guard digits.count == 2,
              let profile = digits.first?.wholeNumberValue,
              let compatibility = digits.last?.wholeNumberValue
        else { return (type, nil, nil) }
        return (type, profile, compatibility)
    }

    private static func rangeType(extended: String, display: String) -> String? {
        switch extended.lowercased() {
        case "dolbyvision": return "DOVI"
        case "hdr10plus": return "HDR10Plus"
        case "hdr10": return "HDR10"
        case "hyperloggamma": return "HLG"
        default: break
        }
        let range = display.lowercased().filter { !$0.isWhitespace }
        if range.contains("dolbyvision") || range.contains("dovi") { return "DOVI" }
        if range.contains("hdr10+") || range.contains("hdr10plus") { return "HDR10Plus" }
        if range == "hdr10" { return "HDR10" }
        if range == "hlg" { return "HLG" }
        return nil
    }

    // MARK: - Fetching

    func rawItem(_ id: String, fields: String = EmbyAdapter.fields) async throws -> [String: Any] {
        try await connection.object("GET", "/Users/\(userID)/Items/\(EmbyConnection.id(id))", query: ["Fields": fields])
    }

    /// The reply for a page of items. A list of IDs too long for one address,
    /// as a long watchlist's is, is read in batches (``LongIDListRequest``),
    /// and the Watchlist page's own order is made here (``WatchlistOrderRequest``).
    func itemsData(_ path: String?, query: [String: String]) async throws -> Data {
        let itemsPath = "/Users/\(userID)/Items"
        guard path == nil, query["Ids"] != nil else { return try await connection.data("GET", path ?? itemsPath, query: query) }
        let connection = connection
        let listings = longLists
        let read: @Sendable ([String: String]) async throws -> Data = { query in
            try await LongIDListRequest(
                query: query, identity: connection.identity, sortFields: Self.longListSorts,
                unsupportedSort: EmbyError.unsupportedFeature, invalidResponse: EmbyError.invalidResponse,
                url: { try EmbyConnection.url(serverURL: connection.serverURL, path: itemsPath, query: $0) },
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
                address: EmbyConnection.url(serverURL: connection.serverURL, path: itemsPath, query: [:]),
                invalidResponse: EmbyError.invalidResponse, fetch: read
            ).page(listings: listings)
        } else {
            data = try await read(query)
        }
        try await connection.validate()
        return data
    }

    /// Emby's sorts and the item values they read. Its items don't report the
    /// dates of a series' newest episode, so those two sorts aren't here.
    private static let longListSorts: [String: LongIDListRequest.SortField] = [
        "SortName": .init(property: "SortName", kind: .name, field: "SortName"),
        "ProductionYear": .init(property: "ProductionYear", kind: .number, field: "ProductionYear"),
        "PremiereDate": .init(property: "PremiereDate", kind: .date, field: "PremiereDate"),
        "DateCreated": .init(property: "DateCreated", kind: .date, field: "DateCreated"),
        "CommunityRating": .init(property: "CommunityRating", kind: .number, field: "CommunityRating"),
        "Runtime": .init(property: "RunTimeTicks", kind: .number),
    ]

    /// A page of items as a catalogue response. Without a `path` it searches
    /// the user's whole library.
    /// `showsSeriesPosters` gives an episode its series' poster in place of
    /// its own still, for a poster grid.
    func items(_ path: String? = nil, query: [String: String] = [:],
               showsSeriesPosters: Bool = false) async throws -> [String: Any] {
        var defaults = ["UserId": userID, "Fields": Self.fields, "EnableUserData": "true"]
        if path == nil { defaults["Recursive"] = "true" }
        let merged = defaults.merging(query) { _, new in new }
        let data = try await itemsData(path, query: merged)
        guard let raw = try data.isEmpty ? [:] : JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw EmbyError.invalidResponse
        }
        let rows = raw["Items"] as? [[String: Any]] ?? []
        var converted = try convert(rows)
        if showsSeriesPosters {
            for (index, row) in rows.enumerated() {
                if let poster = seriesPoster(row) { converted[index]["posterUrl"] = poster }
            }
        }
        let total = raw["TotalRecordCount"] as? Int ?? converted.count
        let start = Int(merged["StartIndex"] ?? "0") ?? 0
        return ["items": converted, "total": total, "totalExact": true, "hasMore": start + converted.count < total]
    }

    func libraryViews() async throws -> [String: Any] {
        let result = try await connection.object("GET", "/Users/\(userID)/Views")
        let libraryIDs = (result["Items"] as? [[String: Any]] ?? []).compactMap { $0["Id"] as? String }
        await EmbyServerDirectory.shared.rememberLibraries(ids: libraryIDs, connection: connection)
        try await connection.validate()
        return result
    }

    /// The Emby ID of the library Vivid numbers `number`.
    func libraryID(_ number: String) async throws -> String {
        if let cached = await EmbyServerDirectory.shared.libraryID(number, connection: connection) {
            try await connection.validate()
            return try EmbyConnection.id(cached)
        }
        let views = try await libraryViews()
        let ids = (views["Items"] as? [[String: Any]] ?? []).compactMap { $0["Id"] as? String }
        guard let id = ids.first(where: { String(Self.numberID($0)) == number }) else { throw EmbyError.invalidResponse }
        return try EmbyConnection.id(id)
    }

    func seasonRows(_ rows: [[String: Any]]) throws -> [[String: Any]] {
        try convert(rows.filter { $0["Type"] as? String == "Season" })
    }

    nonisolated static func isVersion(_ version: String, atLeast minimum: [Int]) -> Bool {
        let actual = version.split(separator: ".").map { Int($0) ?? 0 }
        for index in minimum.indices {
            let value = actual.indices.contains(index) ? actual[index] : 0
            if value != minimum[index] { return value > minimum[index] }
        }
        return true
    }

    /// The server's version, cached per account and user for ten minutes.
    func serverVersion() async throws -> String {
        if let cached = await EmbyServerDirectory.shared.version(connection: connection) { return cached }
        let system = try await connection.object("GET", "/System/Info/Public")
        let version = system["Version"] as? String ?? ""
        await EmbyServerDirectory.shared.rememberVersion(version, connection: connection)
        return version
    }

    // MARK: - Local storage

    /// Watchlist and track choices are kept on the device, per server and user.
    var storagePrefix: String {
        "vivid.emby." + (connection.identity?.account.serverId ?? connection.serverURL) + "." + userID
    }

    var watchlistIDs: [String] {
        ProviderWatchlistStore.ids(prefix: storagePrefix)
    }

    func trackPreference(_ kind: String, id: String) -> [String: Any] {
        guard let data = UserDefaults.standard.data(forKey: storagePrefix + "." + kind + "." + id) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }
}
