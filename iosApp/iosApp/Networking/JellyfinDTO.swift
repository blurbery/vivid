import Foundation

// Jellyfin's item JSON as typed values, for the typed answers in
// `JellyfinProvider+Typed.swift`. Every field decodes leniently: a missing,
// null or wrongly typed value reads as nil, as the `as?` casts on the parsed
// dictionaries do, so one odd field never fails a reply. Only what Vivid
// reads is declared. Emby has its own copies in `EmbyDTO.swift`; the two
// servers' fields are kept apart even where they match today.

/// A page of items (`/Items`, `/Shows/{id}/Episodes`, ...).
struct JellyfinItemsPageDTO: Decodable {
    let items: [JellyfinItemDTO]
    let totalRecordCount: Int?

    private enum CodingKeys: String, CodingKey {
        case items = "Items", totalRecordCount = "TotalRecordCount"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = c.lenient([JellyfinItemDTO].self, .items) ?? []
        totalRecordCount = c.lenient(Int.self, .totalRecordCount)
    }
}

struct JellyfinItemDTO: Decodable {
    let id: String?
    let name: String?
    let type: String?
    let userData: JellyfinUserDataDTO?
    let runTimeTicks: Double?
    let chapters: [JellyfinChapterDTO]
    let mediaSources: [JellyfinMediaSourceDTO]
    let productionYear: Int?
    let originalLanguage: String?
    let overview: String?
    let officialRating: String?
    let genres: [String]?
    let communityRating: Double?
    let criticRating: Int?
    let premiereDate: String?
    let dateCreated: String?
    let seriesId: String?
    let seriesName: String?
    let parentIndexNumber: Int?
    let indexNumber: Int?
    let childCount: Int?
    let recursiveItemCount: Int?
    let status: String?
    let sortName: String?
    let endDate: String?
    let people: [JellyfinPersonDTO]
    let studios: [JellyfinNamedDTO]?
    let providerIds: [String: String]?
    let imageTags: [String: String]?
    let backdropImageTags: [String]?
    let parentBackdropItemId: String?
    let parentBackdropImageTags: [String]?
    let seriesPrimaryImageTag: String?
    let parentLogoItemId: String?
    let parentLogoImageTag: String?
    /// False for a missing episode, which has no file to play.
    let hasMediaFile: Bool

    private enum CodingKeys: String, CodingKey {
        case id = "Id", name = "Name", type = "Type", userData = "UserData", runTimeTicks = "RunTimeTicks"
        case chapters = "Chapters", mediaSources = "MediaSources", productionYear = "ProductionYear"
        case originalLanguage = "OriginalLanguage"
        case overview = "Overview", officialRating = "OfficialRating", genres = "Genres"
        case communityRating = "CommunityRating", criticRating = "CriticRating", premiereDate = "PremiereDate"
        case dateCreated = "DateCreated", seriesId = "SeriesId", seriesName = "SeriesName"
        case parentIndexNumber = "ParentIndexNumber", indexNumber = "IndexNumber", childCount = "ChildCount"
        case recursiveItemCount = "RecursiveItemCount", status = "Status", sortName = "SortName"
        case endDate = "EndDate", people = "People", studios = "Studios", providerIds = "ProviderIds"
        case imageTags = "ImageTags", backdropImageTags = "BackdropImageTags"
        case parentBackdropItemId = "ParentBackdropItemId", parentBackdropImageTags = "ParentBackdropImageTags"
        case seriesPrimaryImageTag = "SeriesPrimaryImageTag", parentLogoItemId = "ParentLogoItemId"
        case parentLogoImageTag = "ParentLogoImageTag"
        case locationType = "LocationType", isMissing = "IsMissing"
        case isPlaceHolder = "IsPlaceHolder", isVirtualItem = "IsVirtualItem"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenient(String.self, .id)
        name = c.lenient(String.self, .name)
        type = c.lenient(String.self, .type)
        userData = c.lenient(JellyfinUserDataDTO.self, .userData)
        runTimeTicks = c.lenient(Double.self, .runTimeTicks)
        chapters = c.lenient([JellyfinChapterDTO].self, .chapters) ?? []
        mediaSources = c.lenient([JellyfinMediaSourceDTO].self, .mediaSources) ?? []
        productionYear = c.lenient(Int.self, .productionYear)
        originalLanguage = c.lenient(String.self, .originalLanguage)
        overview = c.lenient(String.self, .overview)
        officialRating = c.lenient(String.self, .officialRating)
        genres = c.lenient([String].self, .genres)
        communityRating = c.lenient(Double.self, .communityRating)
        criticRating = c.lenient(Int.self, .criticRating)
        premiereDate = c.lenient(String.self, .premiereDate)
        dateCreated = c.lenient(String.self, .dateCreated)
        seriesId = c.lenient(String.self, .seriesId)
        seriesName = c.lenient(String.self, .seriesName)
        parentIndexNumber = c.lenient(Int.self, .parentIndexNumber)
        indexNumber = c.lenient(Int.self, .indexNumber)
        childCount = c.lenient(Int.self, .childCount)
        recursiveItemCount = c.lenient(Int.self, .recursiveItemCount)
        status = c.lenient(String.self, .status)
        sortName = c.lenient(String.self, .sortName)
        endDate = c.lenient(String.self, .endDate)
        people = c.lenient([JellyfinPersonDTO].self, .people) ?? []
        studios = c.lenient([JellyfinNamedDTO].self, .studios)
        providerIds = c.lenientStrings(.providerIds)
        imageTags = c.lenientStrings(.imageTags)
        backdropImageTags = c.lenient([String].self, .backdropImageTags)
        parentBackdropItemId = c.lenient(String.self, .parentBackdropItemId)
        parentBackdropImageTags = c.lenient([String].self, .parentBackdropImageTags)
        seriesPrimaryImageTag = c.lenient(String.self, .seriesPrimaryImageTag)
        parentLogoItemId = c.lenient(String.self, .parentLogoItemId)
        parentLogoImageTag = c.lenient(String.self, .parentLogoImageTag)
        hasMediaFile = WatchDetail.hasMediaFile(
            locationType: c.lenient(String.self, .locationType), isMissing: c.lenientBool(.isMissing),
            isPlaceHolder: c.lenientBool(.isPlaceHolder), isVirtualItem: c.lenientBool(.isVirtualItem)
        )
    }
}

struct JellyfinUserDataDTO: Decodable {
    let played: Bool?
    let isFavorite: Bool?
    let playbackPositionTicks: Double?
    let unplayedItemCount: Int?

    private enum CodingKeys: String, CodingKey {
        case played = "Played", isFavorite = "IsFavorite", playbackPositionTicks = "PlaybackPositionTicks"
        case unplayedItemCount = "UnplayedItemCount"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Read as the JSON route's `as? Bool` did, which also took 1 and 0.
        played = c.lenientBool(.played)
        isFavorite = c.lenientBool(.isFavorite)
        playbackPositionTicks = c.lenient(Double.self, .playbackPositionTicks)
        unplayedItemCount = c.lenient(Int.self, .unplayedItemCount)
    }
}

struct JellyfinChapterDTO: Decodable {
    let name: String?
    let startPositionTicks: Double?

    private enum CodingKeys: String, CodingKey {
        case name = "Name", startPositionTicks = "StartPositionTicks"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = c.lenient(String.self, .name)
        startPositionTicks = c.lenient(Double.self, .startPositionTicks)
    }
}

struct JellyfinPersonDTO: Decodable {
    let id: String?
    let name: String?
    let role: String?
    /// A missing or blank role falls back to the type. An explicit null
    /// keeps the job unset.
    let hasRole: Bool
    let type: String?
    let primaryImageTag: String?

    private enum CodingKeys: String, CodingKey {
        case id = "Id", name = "Name", role = "Role", type = "Type", primaryImageTag = "PrimaryImageTag"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenient(String.self, .id)
        name = c.lenient(String.self, .name)
        role = c.lenient(String.self, .role)
        hasRole = c.contains(.role)
        type = c.lenient(String.self, .type)
        primaryImageTag = c.lenient(String.self, .primaryImageTag)
    }
}

/// A studio or other `{Name}` object.
struct JellyfinNamedDTO: Decodable {
    let name: String?

    private enum CodingKeys: String, CodingKey { case name = "Name" }

    init(from decoder: Decoder) throws {
        name = try decoder.container(keyedBy: CodingKeys.self).lenient(String.self, .name)
    }
}

struct JellyfinMediaSourceDTO: Decodable {
    let id: String?
    let name: String?
    let path: String?
    let container: String?
    let size: Int64?
    let bitrate: Int?
    let runTimeTicks: Double?
    let defaultAudioStreamIndex: Int?
    let mediaStreams: [JellyfinMediaStreamDTO]

    private enum CodingKeys: String, CodingKey {
        case id = "Id", name = "Name", path = "Path", container = "Container", size = "Size", bitrate = "Bitrate"
        case runTimeTicks = "RunTimeTicks", defaultAudioStreamIndex = "DefaultAudioStreamIndex"
        case mediaStreams = "MediaStreams"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenient(String.self, .id)
        name = c.lenient(String.self, .name)
        path = c.lenient(String.self, .path)
        container = c.lenient(String.self, .container)
        size = c.lenient(Int64.self, .size)
        bitrate = c.lenient(Int.self, .bitrate)
        runTimeTicks = c.lenient(Double.self, .runTimeTicks)
        defaultAudioStreamIndex = c.lenient(Int.self, .defaultAudioStreamIndex)
        mediaStreams = c.lenient([JellyfinMediaStreamDTO].self, .mediaStreams) ?? []
    }
}

struct JellyfinMediaStreamDTO: Decodable {
    let type: String?
    let index: Int?
    let codec: String?
    let language: String?
    let displayTitle: String?
    let title: String?
    let isDefault: Bool?
    let isForced: Bool?
    let isHearingImpaired: Bool?
    let isExternal: Bool?
    let channels: Int?
    let channelLayout: String?
    let sampleRate: Int?
    let bitRate: Int?
    let width: Int?
    let height: Int?
    let videoRange: String?
    let videoRangeType: String?
    let dvProfile: Int?
    let dvBlSignalCompatibilityId: Int?
    let hdr10PlusPresentFlag: Bool?

    private enum CodingKeys: String, CodingKey {
        case type = "Type", index = "Index", codec = "Codec", language = "Language", displayTitle = "DisplayTitle"
        case title = "Title", isDefault = "IsDefault", isForced = "IsForced", isHearingImpaired = "IsHearingImpaired"
        case isExternal = "IsExternal", channels = "Channels", channelLayout = "ChannelLayout"
        case sampleRate = "SampleRate", bitRate = "BitRate", width = "Width", height = "Height"
        case videoRange = "VideoRange", videoRangeType = "VideoRangeType", dvProfile = "DvProfile"
        case dvBlSignalCompatibilityId = "DvBlSignalCompatibilityId", hdr10PlusPresentFlag = "Hdr10PlusPresentFlag"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = c.lenient(String.self, .type)
        index = c.lenient(Int.self, .index)
        codec = c.lenient(String.self, .codec)
        language = c.lenient(String.self, .language)
        displayTitle = c.lenient(String.self, .displayTitle)
        title = c.lenient(String.self, .title)
        isDefault = c.lenient(Bool.self, .isDefault)
        isForced = c.lenient(Bool.self, .isForced)
        isHearingImpaired = c.lenient(Bool.self, .isHearingImpaired)
        isExternal = c.lenient(Bool.self, .isExternal)
        channels = c.lenient(Int.self, .channels)
        channelLayout = c.lenient(String.self, .channelLayout)
        sampleRate = c.lenient(Int.self, .sampleRate)
        bitRate = c.lenient(Int.self, .bitRate)
        width = c.lenient(Int.self, .width)
        height = c.lenient(Int.self, .height)
        videoRange = c.lenient(String.self, .videoRange)
        videoRangeType = c.lenient(String.self, .videoRangeType)
        dvProfile = c.lenient(Int.self, .dvProfile)
        dvBlSignalCompatibilityId = c.lenient(Int.self, .dvBlSignalCompatibilityId)
        hdr10PlusPresentFlag = c.lenientBool(.hdr10PlusPresentFlag)
    }
}

extension JellyfinAdapter {
    /// A reply decoded into `T`, failing as the dictionary path does: a
    /// body that isn't JSON throws `JSONSerialization`'s error, and one that
    /// isn't an object throws `invalidResponse`. An empty body reads as an
    /// empty object.
    static func decodeDTO<T: Decodable>(_ data: Data, as type: T.Type = T.self) throws -> T {
        let body = data.isEmpty ? Data("{}".utf8) : data
        do {
            return try JSONDecoder().decode(type, from: body)
        } catch {
            _ = try JSONSerialization.jsonObject(with: body)
            throw JellyfinError.invalidResponse
        }
    }
}
