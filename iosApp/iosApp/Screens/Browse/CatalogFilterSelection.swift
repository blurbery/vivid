import Foundation

/// The ways a catalogue can be narrowed, in the order filter menus list them.
enum CatalogFacet: String, CaseIterable, Hashable {
    case itemType
    case genre
    case decade
    case watchStatus
    case contentRating
    case resolution
    case dynamicRange
    case studio
    case network
    case country
    case audioLanguage
    case subtitleLanguage
    case originalLanguage
    case runtime
    case dateAdded
    case score

    var title: String {
        switch self {
        case .itemType: String(localized: "Type")
        case .genre: String(localized: "Genre")
        case .decade: String(localized: "Decade")
        case .watchStatus: String(localized: "Watch Status")
        case .contentRating: String(localized: "Content Rating")
        case .resolution: String(localized: "Resolution")
        case .dynamicRange: String(localized: "Dynamic Range")
        case .studio: String(localized: "Studio")
        case .network: String(localized: "Network")
        case .country: String(localized: "Country")
        case .audioLanguage: String(localized: "Audio Language")
        case .subtitleLanguage: String(localized: "Subtitle Language")
        case .originalLanguage: String(localized: "Original Language")
        case .runtime: String(localized: "Runtime")
        case .dateAdded: String(localized: "Date Added")
        case .score: String(localized: "TMDb Rating")
        }
    }

    /// The rules only a saved Home row offers. A library page never does: its
    /// remembered filters sync to older versions of Vivid, which would drop
    /// the rule and show too much. See `HomeSectionPreferences.rulesKey(for:)`.
    static let homeRules: [CatalogFacet] = [.runtime, .dateAdded, .score]

    /// Emby and Jellyfin filter on the basics only; Silo also offers the
    /// technical and metadata facets. A mixed library starts with the item type.
    static func available(for mediaType: BrowseMediaType) -> [CatalogFacet] {
        var facets: [CatalogFacet] = [.genre, .decade, .watchStatus, .contentRating]
        if !MediaServerProvider.active.usesNativeUser {
            facets += [
                .resolution, .dynamicRange, .studio, .network, .country,
                .audioLanguage, .subtitleLanguage, .originalLanguage,
            ]
        }
        return mediaType == .mixed ? [.itemType] + facets : facets
    }
}

/// A catalogue's sort, filters and letter jump. Stored as JSON per library
/// and synced through iCloud, so the property names are the stored keys.
struct CatalogFilterState: Equatable, Codable, Hashable {
    enum WatchStatus: String, Codable, CaseIterable, Hashable {
        case unwatched
        case inProgress
        case watched
        case favorited
        case watchlist

        var label: String {
            switch self {
            case .unwatched: String(localized: "Unwatched")
            case .inProgress: String(localized: "In Progress")
            case .watched: String(localized: "Watched")
            case .favorited: String(localized: "Favourited")
            case .watchlist: String(localized: "Watchlist")
            }
        }
    }

    /// One selected filter value, shown as a removable chip.
    struct Chip: Identifiable, Hashable {
        let facet: CatalogFacet
        let value: String
        let label: String

        var id: String { facet.rawValue + "\n" + value }
    }

    var sort: CatalogSortKey = .title
    var order: CatalogSortOrder? = nil
    var matchAll: Bool = true
    var mediaScope: String? = nil
    var genres: Set<String> = []
    var contentRatings: Set<String> = []
    var studios: Set<String> = []
    var networks: Set<String> = []
    var countries: Set<String> = []
    var resolutions: Set<String> = []
    var audioLanguages: Set<String> = []
    var subtitleLanguages: Set<String> = []
    var originalLanguages: Set<String> = []
    var decades: Set<Int> = []
    var hdr: Bool = false
    var dolbyVision: Bool = false
    var watchStatus: WatchStatus? = nil
    var namePrefix: String? = nil
    // The Home row rules. Optional, so a filter without them is stored just
    // as versions of Vivid from before them store it.
    var maxRuntimeMinutes: Int? = nil
    var addedWithinDays: Int? = nil
    var minimumScore: Int? = nil

    init() {}

    static let none = CatalogFilterState()

    /// Whether an older version of Vivid would drop part of this filter.
    var hasHomeRules: Bool {
        maxRuntimeMinutes != nil || addedWithinDays != nil || minimumScore != nil
    }

    var effectiveOrder: CatalogSortOrder {
        order ?? sort.defaultOrder
    }

    var activeFacetCount: Int {
        let valueSets = [
            genres, contentRatings, studios, networks, countries,
            resolutions, audioLanguages, subtitleLanguages, originalLanguages,
        ]
        var count = valueSets.filter { !$0.isEmpty }.count
        if mediaScope != nil { count += 1 }
        if !decades.isEmpty { count += 1 }
        if hdr || dolbyVision { count += 1 }
        if watchStatus != nil { count += 1 }
        count += [maxRuntimeMinutes, addedWithinDays, minimumScore].compactMap { $0 }.count
        return count
    }

    var hasActiveFilters: Bool { activeFacetCount > 0 }

    var canResetFilters: Bool { hasActiveFilters || !matchAll }

    var isDefault: Bool {
        sort == .title && order == nil && matchAll && !hasActiveFilters && namePrefix == nil
    }

    func selectedValues(_ facet: CatalogFacet) -> Set<String> {
        switch facet {
        case .itemType: mediaScope.map { [$0] } ?? []
        case .genre: genres
        case .decade: Set(decades.map(String.init))
        case .watchStatus: watchStatus.map { [$0.rawValue] } ?? []
        case .contentRating: contentRatings
        case .resolution: resolutions
        case .dynamicRange: dynamicRangeValues
        case .studio: studios
        case .network: networks
        case .country: countries
        case .audioLanguage: audioLanguages
        case .subtitleLanguage: subtitleLanguages
        case .originalLanguage: originalLanguages
        case .runtime: maxRuntimeMinutes.map { [String($0)] } ?? []
        case .dateAdded: addedWithinDays.map { [String($0)] } ?? []
        case .score: minimumScore.map { [String($0)] } ?? []
        }
    }

    func isSelected(_ facet: CatalogFacet, value: String) -> Bool {
        selectedValues(facet).contains(value)
    }

    mutating func toggle(_ facet: CatalogFacet, value: String) {
        switch facet {
        case .itemType:
            mediaScope = mediaScope == value ? nil : value
        case .genre:
            // One genre at a time.
            genres = genres == [value] ? [] : [value]
        case .decade:
            guard let decade = Int(value) else { return }
            if decades.remove(decade) == nil { decades.insert(decade) }
        case .watchStatus:
            let status = WatchStatus(rawValue: value)
            watchStatus = watchStatus == status ? nil : status
        case .dynamicRange:
            if value == Self.hdrValue {
                hdr.toggle()
            } else if value == Self.dolbyVisionValue {
                dolbyVision.toggle()
            }
        case .contentRating: Self.flip(value, in: &contentRatings)
        case .resolution: Self.flip(value, in: &resolutions)
        case .studio: Self.flip(value, in: &studios)
        case .network: Self.flip(value, in: &networks)
        case .country: Self.flip(value, in: &countries)
        case .audioLanguage: Self.flip(value, in: &audioLanguages)
        case .subtitleLanguage: Self.flip(value, in: &subtitleLanguages)
        case .originalLanguage: Self.flip(value, in: &originalLanguages)
        // One limit at a time.
        case .runtime: maxRuntimeMinutes = maxRuntimeMinutes == Int(value) ? nil : Int(value)
        case .dateAdded: addedWithinDays = addedWithinDays == Int(value) ? nil : Int(value)
        case .score: minimumScore = minimumScore == Int(value) ? nil : Int(value)
        }
    }

    mutating func clear(_ facet: CatalogFacet) {
        switch facet {
        case .itemType: mediaScope = nil
        case .genre: genres = []
        case .decade: decades = []
        case .watchStatus: watchStatus = nil
        case .contentRating: contentRatings = []
        case .resolution: resolutions = []
        case .dynamicRange:
            hdr = false
            dolbyVision = false
        case .studio: studios = []
        case .network: networks = []
        case .country: countries = []
        case .audioLanguage: audioLanguages = []
        case .subtitleLanguage: subtitleLanguages = []
        case .originalLanguage: originalLanguages = []
        case .runtime: maxRuntimeMinutes = nil
        case .dateAdded: addedWithinDays = nil
        case .score: minimumScore = nil
        }
    }

    /// Clears every filter but keeps the sort and the letter jump.
    mutating func resetFilters() {
        var fresh = CatalogFilterState.none
        fresh.sort = sort
        fresh.order = order
        fresh.namePrefix = namePrefix
        self = fresh
    }

    /// Emby and Jellyfin can't filter on the Silo-only facets, a runtime or a
    /// span of days, or match any filter, so those parts are dropped for them.
    /// A sort the server can't run goes back to the default.
    func normalized(for provider: MediaServerProvider) -> CatalogFilterState {
        var state = self
        if !sort.isSupported(by: provider) {
            state.sort = CatalogFilterState.none.sort
            state.order = nil
        }
        guard provider.usesNativeUser else { return state }
        state.matchAll = true
        state.studios = []
        state.networks = []
        state.countries = []
        state.resolutions = []
        state.audioLanguages = []
        state.subtitleLanguages = []
        state.originalLanguages = []
        state.hdr = false
        state.dolbyVision = false
        state.maxRuntimeMinutes = nil
        state.addedWithinDays = nil
        return state
    }

    /// Every selected value as a chip, facet by facet, values in order.
    var activeChips: [Chip] {
        CatalogFacet.allCases.flatMap { facet in
            selectedValues(facet).sorted().map { value in
                Chip(facet: facet, value: value, label: Self.chipLabel(facet, value: value))
            }
        }
    }

    /// A key that differs whenever the catalogue's results would.
    var cacheKeyFragment: String {
        var parts = [
            "s=\(sort.field)",
            "o=\(effectiveOrder.rawValue)",
            "m=\(matchAll ? "all" : "any")",
        ]
        if let namePrefix { parts.append("p=\(Self.encoded(namePrefix))") }
        if let mediaScope { parts.append("sc=\(Self.encoded(mediaScope))") }
        let valueSets: [(String, Set<String>)] = [
            ("g", genres), ("cr", contentRatings), ("st", studios), ("nw", networks),
            ("co", countries), ("res", resolutions), ("al", audioLanguages),
            ("sl", subtitleLanguages), ("ol", originalLanguages),
        ]
        for (name, values) in valueSets where !values.isEmpty {
            parts.append("\(name)=" + values.sorted().map(Self.encoded).joined(separator: ","))
        }
        if !decades.isEmpty {
            parts.append("dec=" + decades.sorted().map(String.init).joined(separator: ","))
        }
        if hdr { parts.append("hdr") }
        if dolbyVision { parts.append("dv") }
        if let watchStatus { parts.append("ws=\(Self.encoded(watchStatus.rawValue))") }
        if let maxRuntimeMinutes { parts.append("rt=\(maxRuntimeMinutes)") }
        if let addedWithinDays { parts.append("ad=\(addedWithinDays)") }
        if let minimumScore { parts.append("ms=\(minimumScore)") }
        return parts.joined(separator: "|")
    }

    static let hdrValue = "hdr"
    static let dolbyVisionValue = "dolby_vision"

    static func decadeLabel(_ year: String) -> String {
        String(localized: "\(year)s", comment: "Decade filter option, for example 1990s")
    }

    static func runtimeLabel(_ minutes: Int) -> String {
        String(localized: "Up to \(minutes) minutes")
    }

    static func dateAddedLabel(_ days: Int) -> String {
        String(localized: "Last \(days) days",
               comment: "Date Added filter option, for titles added in that time. Also part of a suggested Home row name.")
    }

    static func dynamicRangeLabel(_ value: String) -> String {
        value == dolbyVisionValue ? "Dolby Vision" : "HDR"
    }

    /// An audio, subtitle or original language by the name playback settings give it, or
    /// the value as it is when it has none. Silo matches the exact code, so a
    /// second spelling of a language (`eng` beside `en`) stays a separate
    /// choice and keeps its code after the name.
    static func languageLabel(_ code: String) -> String {
        let name = PlaybackLanguageOption.label(forCode: code)
        guard name != code.uppercased() else { return code }
        let language = String(code.prefix { $0 != "-" && $0 != "_" })
        let usualSpellings = [
            language,
            Locale.LanguageCode(language).identifier(.alpha2) ?? language,
            PlaybackLanguageOption.languageIdentity(code),
        ]
        let usualCode = usualCodes[PlaybackLanguageOption.label(forCode: language)]
        let isSecondSpelling = (usualCode ?? language.lowercased()) != language.lowercased() || usualSpellings.contains {
            $0.lowercased() != code.lowercased() && PlaybackLanguageOption.label(forCode: $0) == name
        }
        return isSecondSpelling ? "\(name) (\(code))" : name
    }

    /// The code each language name shows without its code after it: the
    /// two-letter one where there is one. Foundation has no two-letter form
    /// for some others, such as `tgl` or the old `iw`. It names `tl` but
    /// leaves it off its list.
    private static let usualCodes = Dictionary(
        (Locale.LanguageCode.isoLanguageCodes.map(\.identifier) + ["tl"])
            .sorted { ($0.count, $0) < ($1.count, $1) }
            .map { (PlaybackLanguageOption.label(forCode: $0), $0) },
        uniquingKeysWith: { first, _ in first }
    )

    private var dynamicRangeValues: Set<String> {
        var values: Set<String> = []
        if hdr { values.insert(Self.hdrValue) }
        if dolbyVision { values.insert(Self.dolbyVisionValue) }
        return values
    }

    private static func chipLabel(_ facet: CatalogFacet, value: String) -> String {
        switch facet {
        case .itemType:
            return value == "series" ? String(localized: "Series") : String(localized: "Movies")
        case .decade:
            return Int(value).map { decadeLabel(String($0)) } ?? value
        case .dynamicRange:
            return dynamicRangeLabel(value)
        case .watchStatus:
            return WatchStatus(rawValue: value)?.label ?? value
        case .audioLanguage, .subtitleLanguage, .originalLanguage:
            return languageLabel(value)
        case .runtime:
            return Int(value).map(runtimeLabel) ?? value
        case .dateAdded:
            return Int(value).map(dateAddedLabel) ?? value
        case .score:
            // On its own, 7+ reads as an age rating.
            return "TMDb \(value)+"
        default:
            return value
        }
    }

    private static func flip(_ value: String, in values: inout Set<String>) {
        if values.remove(value) == nil { values.insert(value) }
    }

    private static func encoded(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? value
    }
}
