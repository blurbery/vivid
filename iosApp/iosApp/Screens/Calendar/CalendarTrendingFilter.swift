import Foundation
import Observation
import os
import SwiftUI

/// What the Calendar's Trending page leaves out or keeps: countries of
/// origin, genres and anime. Each group either hides the ticked choices or
/// shows only them, and the groups combine, so "hide Japan and India" and
/// "only the US, only Comedy" both work. Nothing ticked is no filter.
///
/// "Only show" choices go to TMDb, so the rails fill with matching titles.
/// "Hide" choices are matched on the device, and Trending reads more pages
/// to keep the rails full. TMDb's movie lists don't say where a film is
/// from, so the store tags each movie with the hidden countries it found it
/// in, and a language only one of those countries uses stands in too.
struct CalendarTrendingFilter: Codable, Hashable, Sendable {
    enum Mode: String, Codable, CaseIterable, Sendable {
        case hide, only

        var title: String {
            switch self {
            case .hide: String(localized: "Hide")
            case .only: String(localized: "Only show")
            }
        }
    }

    var countryMode: Mode = .hide
    /// ISO 3166-1 codes, such as `JP`.
    var countries: Set<String> = []
    var genreMode: Mode = .hide
    var genres: Set<Genre> = []
    var hidesAnime = false

    var isActive: Bool { !countries.isEmpty || !genres.isEmpty || hidesAnime }

    /// The groups that are on, not the ticks, so hiding ten countries and
    /// two genres counts as two.
    var activeCount: Int {
        (countries.isEmpty ? 0 : 1) + (genres.isEmpty ? 0 : 1) + (hidesAnime ? 1 : 0)
    }

    /// A Trending list read with this filter can be shown for another
    /// filter's choices only once it's read again. The same choices always
    /// give the same key, whatever order they were ticked in.
    var key: String {
        guard isActive else { return "" }
        let countryPart = countries.isEmpty ? "" : countryMode.rawValue + ":" + countries.sorted().joined(separator: ",")
        let genrePart = genres.isEmpty ? "" : genreMode.rawValue + ":" + genres.map(\.rawValue).sorted().joined(separator: ",")
        return "c=\(countryPart);g=\(genrePart);a=\(hidesAnime ? 1 : 0)"
    }

    // MARK: Matching

    /// Whether a title stays on Trending.
    func matches(_ title: TrendingTitle) -> Bool {
        if !countries.isEmpty {
            let isFrom = Self.isFrom(title, anyOf: countries)
            if isFrom == (countryMode == .hide) { return false }
        }
        if !genres.isEmpty {
            let ids = Set(genres.flatMap { $0.tmdbIds(for: title.kind) })
            let hasGenre = !ids.isDisjoint(with: title.genreIds ?? [])
            if hasGenre == (genreMode == .hide) { return false }
        }
        if hidesAnime, Self.isAnime(title) { return false }
        return true
    }

    /// From one of the countries by TMDb's countries of origin, which the
    /// store adds to movies. With no country known, a language only one of
    /// them uses stands in, so a known country always wins: an American
    /// series in Japanese isn't from Japan.
    static func isFrom(_ title: TrendingTitle, anyOf countries: Set<String>) -> Bool {
        let known = title.countries ?? []
        guard known.isEmpty else { return !countries.isDisjoint(with: known) }
        guard let language = title.originalLanguage else { return false }
        return countries.contains { soleLanguages[$0]?.contains(language) == true }
    }

    /// Japanese animation, by original language or country of origin, as
    /// Studios & Networks counts it.
    static func isAnime(_ title: TrendingTitle) -> Bool {
        guard (title.genreIds ?? []).contains(Genre.animationId) else { return false }
        return title.originalLanguage == "ja" || (title.countries ?? []).contains("JP")
    }

    /// Languages that, as a film's original language, all but always mean
    /// that country. Spanish, French, Chinese, Bengali, Punjabi and others
    /// are left out because several countries share them.
    static let soleLanguages: [String: Set<String>] = [
        "JP": ["ja"],
        "KR": ["ko"],
        "IN": ["hi", "ta", "te", "ml", "kn", "mr", "gu"],
        "TH": ["th"],
        "TR": ["tr"],
        "PH": ["tl"],
        "ID": ["id"],
        "PL": ["pl"],
        "IT": ["it"],
        "SE": ["sv"],
        "DK": ["da"],
        "NO": ["no", "nb"],
    ]

    // MARK: Reading TMDb

    /// What one Trending list asks TMDb for.
    struct Request: Equatable, Sendable {
        /// `with_genres`: any of these, or nil for every genre.
        var genres: String?
        /// One read for each, merged by popularity, or empty for every
        /// country.
        var onlyCountries: [String]
        /// Movies found in these countries' lists are tagged with them.
        var tagCountries: [String]
        /// Nothing can match: "only" genres that TMDb's list for this kind
        /// doesn't have, such as Horror for series.
        var isEmpty: Bool
    }

    func request(for kind: TrendingTitle.Kind) -> Request {
        var request = Request(genres: nil, onlyCountries: [], tagCountries: [], isEmpty: false)
        if !genres.isEmpty, genreMode == .only {
            let ids = Set(genres.flatMap { $0.tmdbIds(for: kind) }).sorted()
            if ids.isEmpty {
                request.isEmpty = true
            } else {
                request.genres = ids.map(String.init).joined(separator: "|")
            }
        }
        if !countries.isEmpty {
            switch countryMode {
            case .only: request.onlyCountries = countries.sorted()
            case .hide:
                // Series carry their countries; movies need a lookup.
                if kind == .movie { request.tagCountries = countries.sorted() }
            }
        }
        // TMDb's movie lists don't say a film is from Japan, so Hide anime
        // looks Japan's list up too, for animated films not in Japanese,
        // including co-productions read for another "Only show" country.
        // With Japan among the "Only show" countries its own read is that
        // lookup: the store reads it as far down as the titles it shows.
        if hidesAnime, kind == .movie, !request.onlyCountries.contains("JP"), !request.tagCountries.contains("JP") {
            request.tagCountries.append("JP")
        }
        return request
    }

    // MARK: Choices

    /// Countries with a busy film and TV industry, the ones people ask to
    /// hide or keep.
    static let countryCodes = [
        "AR", "AU", "BR", "CA", "CN", "DE", "DK", "ES", "FR", "GB", "HK", "ID", "IE", "IN", "IT",
        "JP", "KR", "MX", "NG", "NO", "NZ", "PH", "PL", "SE", "TH", "TR", "TW", "US", "ZA",
    ]

    /// The country's name in the app's language. China is named plainly,
    /// where the system says "China mainland".
    static func countryName(_ code: String) -> String {
        if code == "CN" { return String(localized: "China") }
        return Locale.current.localizedString(forRegionCode: code) ?? code
    }

    /// The menu's countries, the ticked ones first, each part named and
    /// sorted in the app's language.
    static func countriesByName(ticked: Set<String> = []) -> [(code: String, name: String)] {
        countryCodes
            .map { (code: $0, name: countryName($0)) }
            .sorted { lhs, rhs in
                let left = ticked.contains(lhs.code), right = ticked.contains(rhs.code)
                if left != right { return left }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
    }

    /// TMDb's genres, as one list for movies and series. TMDb numbers them
    /// separately for each and has some for only one, so each maps to the
    /// genres it covers in both.
    enum Genre: String, Codable, CaseIterable, Identifiable, Sendable {
        case action, adventure, animation, comedy, crime, documentary, drama, family, fantasy
        case history, horror, music, mystery, reality, romance, scienceFiction, thriller, war, western

        var id: Self { self }

        static let animationId = 16

        var title: String {
            switch self {
            case .action: String(localized: "Action")
            case .adventure: String(localized: "Adventure")
            case .animation: String(localized: "Animation")
            case .comedy: String(localized: "Comedy")
            case .crime: String(localized: "Crime")
            case .documentary: String(localized: "Documentary")
            case .drama: String(localized: "Drama")
            case .family: String(localized: "Family")
            case .fantasy: String(localized: "Fantasy")
            case .history: String(localized: "History")
            case .horror: String(localized: "Horror")
            case .music: String(localized: "Music")
            case .mystery: String(localized: "Mystery")
            case .reality: String(localized: "Reality")
            case .romance: String(localized: "Romance")
            case .scienceFiction: String(localized: "Science Fiction")
            case .thriller: String(localized: "Thriller")
            case .war: String(localized: "War")
            case .western: String(localized: "Western")
            }
        }

        /// TMDb's genre IDs for this genre. Series have "Action &
        /// Adventure", "Sci-Fi & Fantasy" and "War & Politics" where movies
        /// have each half, and no Horror, Romance, Thriller, History or
        /// Music; movies have no Reality.
        func tmdbIds(for kind: TrendingTitle.Kind) -> [Int] {
            switch (self, kind) {
            case (.action, .movie): [28]
            case (.adventure, .movie): [12]
            case (.action, .series), (.adventure, .series): [10759]
            case (.animation, _): [Self.animationId]
            case (.comedy, _): [35]
            case (.crime, _): [80]
            case (.documentary, _): [99]
            case (.drama, _): [18]
            case (.family, _): [10751]
            case (.fantasy, .movie): [14]
            case (.scienceFiction, .movie): [878]
            case (.fantasy, .series), (.scienceFiction, .series): [10765]
            case (.history, .movie): [36]
            case (.horror, .movie): [27]
            case (.music, .movie): [10402]
            case (.mystery, _): [9648]
            case (.reality, .series): [10764]
            case (.romance, .movie): [10749]
            case (.thriller, .movie): [53]
            case (.war, .movie): [10752]
            case (.war, .series): [10768]
            case (.western, _): [37]
            case (.history, .series), (.horror, .series), (.music, .series), (.romance, .series),
                 (.thriller, .series), (.reality, .movie): []
            }
        }
    }

    /// The menu's genres, the ticked ones first, as for countries.
    static func genresByName(ticked: Set<Genre> = []) -> [Genre] {
        Genre.allCases.sorted { lhs, rhs in
            let left = ticked.contains(lhs), right = ticked.contains(rhs)
            if left != right { return left }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
    }

    // MARK: Words

    /// "Hiding India and Japan · Only Comedy · Hiding anime", under the
    /// Movies and Series choices while a filter is on.
    var summary: String {
        var parts: [String] = []
        if !countries.isEmpty {
            let names = countries.map(Self.countryName).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            parts.append(Self.phrase(mode: countryMode, names: names, count: countries.count, countries: true))
        }
        if !genres.isEmpty {
            let names = genres.map(\.title).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            parts.append(Self.phrase(mode: genreMode, names: names, count: genres.count, countries: false))
        }
        if hidesAnime { parts.append(String(localized: "Hiding anime")) }
        return parts.joined(separator: " · ")
    }

    private static func phrase(mode: Mode, names: [String], count: Int, countries: Bool) -> String {
        if names.count <= 3 {
            let list = names.formatted(.list(type: .and))
            return mode == .hide ? String(localized: "Hiding \(list)") : String(localized: "Only \(list)")
        }
        switch (mode, countries) {
        case (.hide, true): return String(localized: "Hiding \(count) countries")
        case (.only, true): return String(localized: "Only \(count) countries")
        case (.hide, false): return String(localized: "Hiding \(count) genres")
        case (.only, false): return String(localized: "Only \(count) genres")
        }
    }

    /// A group's state beside its name in the menu: "Hiding 2" or "Only 3".
    static func menuDetail(mode: Mode, count: Int) -> String? {
        guard count > 0 else { return nil }
        return mode == .hide ? String(localized: "Hiding \(count)") : String(localized: "Only \(count)")
    }
}

/// The Trending filter each profile chose. It's saved per server and
/// profile and travels with the profile's other preferences through iCloud,
/// so a filter set on the iPhone applies on the Apple TV too.
@Observable @MainActor
final class CalendarTrendingFilterStore {
    static let shared = CalendarTrendingFilterStore()

    /// Bumped by every change, here or from iCloud, so views read again.
    private var revision = 0

    private init() {}

    /// Where a filter is kept. `VividCloudPreferences` syncs keys of this
    /// shape for every saved account.
    nonisolated static func defaultsKey(serverId: String, profileId: String) -> String {
        defaultsKeyPrefix + "\(serverId).\(profileId)"
    }

    private nonisolated static let defaultsKeyPrefix = "vivid.calendarTrendingFilter.v1."

    /// How many times the viewer has changed each key's filter. An iCloud
    /// sync compares it with its capture, so an edit counts even when it
    /// ends on the value the sync captured.
    nonisolated static func editCount(forKey key: String) -> Int {
        edits.withLock { $0[key] ?? 0 }
    }

    private nonisolated static let edits = OSAllocatedUnfairLock(initialState: [String: Int]())

    /// Whether a defaults key holds some profile's filter.
    nonisolated static func isDefaultsKey(_ key: String) -> Bool {
        key.hasPrefix(defaultsKeyPrefix)
    }

    private var activeKey: String? {
        guard let profile = AuthService.shared.profileId, !profile.isEmpty else { return nil }
        return Self.defaultsKey(serverId: ServerRegistry.shared.activeServerId ?? "default", profileId: profile)
    }

    /// The last filter read, so the Trending lists, which ask on every
    /// draw, don't decode it each time.
    @ObservationIgnored private var cached: (key: String, revision: Int, filter: CalendarTrendingFilter)?

    /// The active profile's filter. With no profile there's none.
    var filter: CalendarTrendingFilter {
        get {
            let revision = revision
            guard let activeKey else { return CalendarTrendingFilter() }
            if let cached, cached.key == activeKey, cached.revision == revision { return cached.filter }
            let filter = SharedDefaults.shared.string(forKey: activeKey).flatMap(Self.decode) ?? CalendarTrendingFilter()
            cached = (activeKey, revision, filter)
            return filter
        }
        set {
            // Setting the same filter again writes nothing, so iCloud has
            // nothing to send.
            guard let activeKey, newValue != filter else { return }
            // A mode chosen before anything is ticked is kept too, so the
            // first tick after choosing Only show shows only it.
            if newValue != CalendarTrendingFilter(), let raw = Self.encode(newValue) {
                SharedDefaults.shared.set(raw, forKey: activeKey)
            } else {
                SharedDefaults.shared.removeObject(forKey: activeKey)
            }
            Self.edits.withLock { $0[activeKey, default: 0] += 1 }
            revision += 1
        }
    }

    /// Whether there's a profile to save a filter for.
    var canFilter: Bool { activeKey != nil }

    /// The saved form: sorted lists and keys, so the same filter always
    /// saves as the same text and iCloud never sees a change that isn't one.
    private struct Saved: Codable {
        var countryMode: String?
        var countries: [String]?
        var genreMode: String?
        var genres: [String]?
        var hidesAnime: Bool?
    }

    nonisolated static func encode(_ filter: CalendarTrendingFilter) -> String? {
        let saved = Saved(
            countryMode: filter.countryMode.rawValue, countries: filter.countries.sorted(),
            genreMode: filter.genreMode.rawValue, genres: filter.genres.map(\.rawValue).sorted(),
            hidesAnime: filter.hidesAnime
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(saved) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// A filter saved by a later version still reads: a genre or mode this
    /// version doesn't know is left out, and anything that isn't a
    /// two-letter country code is dropped.
    nonisolated static func decode(_ raw: String) -> CalendarTrendingFilter? {
        guard let data = raw.data(using: .utf8),
              let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return nil }
        let letters = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        var filter = CalendarTrendingFilter()
        filter.countryMode = saved.countryMode.flatMap(CalendarTrendingFilter.Mode.init(rawValue:)) ?? .hide
        filter.countries = Set((saved.countries ?? []).filter { $0.count == 2 && $0.allSatisfy(letters.contains) })
        filter.genreMode = saved.genreMode.flatMap(CalendarTrendingFilter.Mode.init(rawValue:)) ?? .hide
        filter.genres = Set((saved.genres ?? []).compactMap(CalendarTrendingFilter.Genre.init(rawValue:)))
        filter.hidesAnime = saved.hidesAnime ?? false
        return filter
    }

    /// Another device's filter arrived through iCloud.
    func cloudPreferencesChanged() {
        revision += 1
    }
}

/// Menu items shared by the Apple TV and iPhone and iPad Filter buttons.
/// Ticks keep the menu open, so several can be chosen in one go.
struct CalendarTrendingFilterMenuContent: View {
    @Binding var filter: CalendarTrendingFilter

    var body: some View {
        Section {
            countriesMenu
            genresMenu
            Toggle("Hide anime", isOn: $filter.hidesAnime)
                .menuActionDismissBehavior(.disabled)
        }
        Section {
            Button("Clear filters") { filter = CalendarTrendingFilter() }
                .disabled(!filter.isActive)
        }
    }

    private var countriesMenu: some View {
        Menu {
            modeSection($filter.countryMode)
            Section {
                ForEach(CalendarTrendingFilter.countriesByName(ticked: filter.countries), id: \.code) { country in
                    Toggle(isOn: Binding(
                        get: { filter.countries.contains(country.code) },
                        set: { isOn in
                            if isOn { filter.countries.insert(country.code) } else { filter.countries.remove(country.code) }
                        }
                    )) {
                        Text(verbatim: country.name)
                    }
                    .menuActionDismissBehavior(.disabled)
                }
            }
            Button("Clear countries") { filter.countries = [] }
                .disabled(filter.countries.isEmpty)
        } label: {
            Text("Country")
            if let detail = CalendarTrendingFilter.menuDetail(mode: filter.countryMode, count: filter.countries.count) {
                Text(verbatim: detail)
            }
        }
    }

    private var genresMenu: some View {
        Menu {
            modeSection($filter.genreMode)
            Section {
                ForEach(CalendarTrendingFilter.genresByName(ticked: filter.genres)) { genre in
                    Toggle(isOn: Binding(
                        get: { filter.genres.contains(genre) },
                        set: { isOn in
                            if isOn { filter.genres.insert(genre) } else { filter.genres.remove(genre) }
                        }
                    )) {
                        Text(verbatim: genre.title)
                    }
                    .menuActionDismissBehavior(.disabled)
                }
            }
            Button("Clear genres") { filter.genres = [] }
                .disabled(filter.genres.isEmpty)
        } label: {
            Text("Genre")
            if let detail = CalendarTrendingFilter.menuDetail(mode: filter.genreMode, count: filter.genres.count) {
                Text(verbatim: detail)
            }
        }
    }

    private func modeSection(_ mode: Binding<CalendarTrendingFilter.Mode>) -> some View {
        Section {
            ForEach(CalendarTrendingFilter.Mode.allCases, id: \.self) { option in
                Button { mode.wrappedValue = option } label: {
                    if mode.wrappedValue == option {
                        Label(option.title, systemImage: "checkmark")
                    } else {
                        Text(verbatim: option.title)
                    }
                }
                .menuActionDismissBehavior(.disabled)
            }
        }
    }
}
