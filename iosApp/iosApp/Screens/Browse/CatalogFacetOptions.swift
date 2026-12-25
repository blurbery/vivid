import Foundation

/// The values a library offers for each filter facet.
struct CatalogFacets {
    private let genres: [String]
    private let studios: [String]
    private let networks: [String]
    private let countries: [String]
    private let contentRatings: [String]
    private let resolutions: [String]
    private let audioLanguages: [String]
    private let subtitleLanguages: [String]
    private let originalLanguages: [String]

    init() {
        genres = []
        studios = []
        networks = []
        countries = []
        contentRatings = []
        resolutions = []
        audioLanguages = []
        subtitleLanguages = []
        originalLanguages = []
    }

    init(filters: CatalogFilters) {
        genres = filters.genres
        studios = filters.studios
        networks = filters.networks
        countries = filters.countries
        contentRatings = filters.contentRatings
        resolutions = filters.resolutions ?? []
        audioLanguages = filters.audioLanguages ?? []
        subtitleLanguages = filters.subtitleLanguages ?? []
        originalLanguages = filters.originalLanguages ?? []
    }

    private static let decadeStarts = [2020, 2010, 2000, 1990, 1980, 1970, 1960]

    /// The choices a filter menu shows for `facet`. Watch status needs a
    /// profile to mean anything, so it offers nothing without one.
    func optionPairs(for facet: CatalogFacet, hasProfile: Bool) -> [(value: String, label: String)] {
        switch facet {
        case .itemType:
            return [("movie", String(localized: "Movies")), ("series", String(localized: "Series"))]
        case .decade:
            return Self.decadeStarts.map { start in
                let year = String(start)
                return (year, CatalogFilterState.decadeLabel(year))
            }
        case .dynamicRange:
            return [CatalogFilterState.hdrValue, CatalogFilterState.dolbyVisionValue].map {
                ($0, CatalogFilterState.dynamicRangeLabel($0))
            }
        case .watchStatus:
            guard hasProfile else { return [] }
            return CatalogFilterState.WatchStatus.allCases.map { ($0.rawValue, $0.label) }
        case .genre: return Self.pairs(genres)
        case .contentRating: return Self.pairs(contentRatings)
        case .studio: return Self.pairs(studios)
        case .network: return Self.pairs(networks)
        case .country: return Self.pairs(countries)
        case .resolution: return Self.pairs(resolutions)
        case .audioLanguage: return Self.languagePairs(audioLanguages)
        case .subtitleLanguage: return Self.languagePairs(subtitleLanguages)
        case .originalLanguage: return Self.languagePairs(originalLanguages)
        // The same lengths as Choose for Me.
        case .runtime: return [30, 60, 90, 120].map { (String($0), CatalogFilterState.runtimeLabel($0)) }
        case .dateAdded: return [7, 14, 30, 90].map { (String($0), CatalogFilterState.dateAddedLabel($0)) }
        case .score: return [8, 7, 6, 5].map { (String($0), "\($0)+") }
        }
    }

    /// The choices for a saved Home row. A rule this server doesn't run isn't
    /// offered, but one already chosen stays listed so it can be cleared.
    func homeRowPairs(
        for facet: CatalogFacet, offered: Set<CatalogFacet>, chosen: CatalogFilterState, hasProfile: Bool
    ) -> [(value: String, label: String)] {
        let pairs = optionPairs(for: facet, hasProfile: hasProfile)
        guard CatalogFacet.homeRules.contains(facet), !offered.contains(facet) else { return pairs }
        return pairs.filter { chosen.isSelected(facet, value: $0.value) }
    }

    private static func pairs(_ values: [String]) -> [(value: String, label: String)] {
        values.map { ($0, $0) }
    }

    /// Languages by name, sorted by it. The value stays the server's
    /// own code. Chosen filters and saved Home rows use the same label.
    private static func languagePairs(_ codes: [String]) -> [(value: String, label: String)] {
        codes.map { (value: $0, label: CatalogFilterState.languageLabel($0)) }
            .sorted { first, second in
                let order = first.label.localizedStandardCompare(second.label)
                return order == .orderedSame ? first.value < second.value : order == .orderedAscending
            }
    }
}

/// Loads each library's filter values once and shares requests already
/// on their way.
@MainActor
final class FacetLoader {
    static let shared = FacetLoader()

    private var inFlight: [String: Task<CatalogFilters, Error>] = [:]

    func cachedFacets(libraryId: Int?, includeTechnical: Bool = true) -> CatalogFacets? {
        let key = CacheKey.catalogFilters(libraryId: libraryId, includeTechnical: includeTechnical)
        return ResponseCache.shared.get(key, as: CatalogFilters.self).map(CatalogFacets.init(filters:))
    }

    func facets(libraryId: Int?, includeTechnical: Bool = true) async throws -> CatalogFacets {
        if let cached = cachedFacets(libraryId: libraryId, includeTechnical: includeTechnical) {
            return cached
        }
        let key = CacheKey.catalogFilters(libraryId: libraryId, includeTechnical: includeTechnical)
        let request = inFlight[key] ?? Task {
            try await VividAPI.shared.catalogFilters(libraryId: libraryId, includeTechnical: includeTechnical)
        }
        inFlight[key] = request
        defer { if inFlight[key] == request { inFlight[key] = nil } }
        let filters = try await request.value
        ResponseCache.shared.set(filters, for: key)
        return CatalogFacets(filters: filters)
    }
}
