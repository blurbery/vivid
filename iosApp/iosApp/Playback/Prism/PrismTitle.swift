import Foundation

/// The canonical description of a title that Prism shares over SharePlay.
///
/// This is the only description of what's playing that ever leaves the
/// device. It names the title the way the wider world does (TMDb, IMDb and
/// TVDb IDs, the title, the year, the season and episode and the running
/// time) so that every participant can find the same title on their own
/// Silo, Emby or Jellyfin server. It never carries a server address, a
/// login, a token, a user or profile ID, a server's own item or file ID, a
/// file path or anything else about a library.
///
/// For an episode the provider IDs identify its series, which is how every
/// server matches it most reliably: episode-level IDs are often missing,
/// while a series' TMDb, IMDb or TVDb ID almost never is. The season and
/// episode numbers then pick the episode.
///
/// Every value goes through `sanitised()` before it is shared or after it
/// is received, so a malformed or hostile value can't reach a server query.
struct PrismTitle: Codable, Hashable, Sendable {
    enum MediaType: String, Codable, Sendable {
        case movie
        case episode
    }

    var mediaType: MediaType
    /// The movie's TMDb ID, or for an episode its series' TMDb ID. Digits only.
    var tmdbId: String?
    /// The movie's IMDb ID, or for an episode its series' IMDb ID (`tt` and digits).
    var imdbId: String?
    /// The movie's TVDb ID, or for an episode its series' TVDb ID. Digits only.
    var tvdbId: String?
    var seasonNumber: Int?
    var episodeNumber: Int?
    /// The movie's title, or the episode's own title.
    var title: String
    /// The series' title, for an episode.
    var seriesTitle: String?
    /// The movie's release year, or for an episode its series' first year.
    var year: Int?
    /// The running time of the sharer's copy, in seconds, when known.
    var durationSeconds: Double?

    init(
        mediaType: MediaType,
        tmdbId: String? = nil,
        imdbId: String? = nil,
        tvdbId: String? = nil,
        seasonNumber: Int? = nil,
        episodeNumber: Int? = nil,
        title: String,
        seriesTitle: String? = nil,
        year: Int? = nil,
        durationSeconds: Double? = nil
    ) {
        self.mediaType = mediaType
        self.tmdbId = tmdbId
        self.imdbId = imdbId
        self.tvdbId = tvdbId
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
        self.title = title
        self.seriesTitle = seriesTitle
        self.year = year
        self.durationSeconds = durationSeconds
    }

    // MARK: - Sanitising

    /// The longest title or series title Prism shares, in characters.
    static let maximumTitleLength = 200

    /// A copy holding only well-formed values: provider IDs in their
    /// standard shapes, plausible numbers and titles without control
    /// characters or anything that looks like a link. Invalid IDs and
    /// numbers become nil rather than failing the whole title.
    func sanitised() -> PrismTitle {
        var copy = self
        copy.tmdbId = Self.numericID(tmdbId)
        copy.tvdbId = Self.numericID(tvdbId)
        copy.imdbId = Self.imdbID(imdbId)
        copy.title = Self.cleanText(title) ?? ""
        copy.seriesTitle = Self.cleanText(seriesTitle)
        copy.year = year.flatMap { (1870...2200).contains($0) ? $0 : nil }
        // Whole seconds: enough to tell cuts apart, without a fraction that
        // could single out the exact file.
        copy.durationSeconds = durationSeconds.flatMap { $0.isFinite && $0 > 0 && $0 < 86_400 ? $0.rounded() : nil }
        switch mediaType {
        case .movie:
            copy.seasonNumber = nil
            copy.episodeNumber = nil
            copy.seriesTitle = nil
        case .episode:
            copy.seasonNumber = seasonNumber.flatMap { (0...10_000).contains($0) ? $0 : nil }
            copy.episodeNumber = episodeNumber.flatMap { (0...100_000).contains($0) ? $0 : nil }
        }
        return copy
    }

    /// True when the title holds enough to look it up: a provider ID or a
    /// title, and for an episode its season and episode numbers.
    var isResolvable: Bool {
        let hasIdentity = tmdbId != nil || imdbId != nil || tvdbId != nil
            || !(mediaType == .episode ? (seriesTitle ?? "") : title).isEmpty
        guard hasIdentity else { return false }
        if mediaType == .episode {
            return seasonNumber != nil && episodeNumber != nil
        }
        return true
    }

    /// What people see for this title in Prism's messages: the movie's
    /// title, or the series and episode.
    var displayName: String {
        guard mediaType == .episode, let series = seriesTitle, !series.isEmpty else { return title }
        guard let season = seasonNumber, let episode = episodeNumber else { return series }
        return String(
            localized: "\(series) S\(String(season)), E\(String(episode))",
            comment: "Prism: a series name with its season and episode numbers"
        )
    }

    private static func numericID(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              (1...12).contains(trimmed.count),
              trimmed.allSatisfy({ $0.isASCII && $0.isNumber }),
              trimmed.contains(where: { $0 != "0" }) else { return nil }
        // Leading zeros dropped, so "00949" and "949" are the same ID.
        return String(trimmed.drop { $0 == "0" })
    }

    /// A TMDb or TVDb ID in the form `sanitised()` gives, for comparing IDs
    /// that came from a server with the shared ones.
    static func canonicalNumericID(_ value: String?) -> String? {
        numericID(value)
    }

    private static func imdbID(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              trimmed.hasPrefix("tt") else { return nil }
        let digits = trimmed.dropFirst(2)
        guard (5...10).contains(digits.count), digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return trimmed
    }

    /// A title or series name as `sanitised()` leaves it, or nil when
    /// nothing usable is left.
    static func cleanedText(_ value: String?) -> String? {
        cleanText(value)
    }

    /// Server addresses that can appear in a title without a scheme: an IP
    /// address (with or without a port), a host name with a port, or a
    /// dotted host followed by a path. Titles such as Face/Off, Mr. Robot or
    /// 3:10 to Yuma don't match: a port needs a host that starts with a
    /// letter, and a path needs a dotted host before it.
    private static let addressPatterns: [NSRegularExpression] = [
        #"\b(?:\d{1,3}\.){3}\d{1,3}(?::\d{1,5})?"#,
        #"\b[A-Za-z][A-Za-z0-9-]*(?:\.[A-Za-z0-9-]+)*:\d{2,5}\b"#,
        #"\b[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+/\S*"#,
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    private static func cleanText(_ value: String?) -> String? {
        guard let value else { return nil }
        var text = String(value.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
        // A title never needs a link; dropping anything that looks like one,
        // its scheme included, keeps addresses out of the shared metadata
        // whatever a server holds.
        if let schemeRange = text.range(of: "://") {
            var head = text[..<schemeRange.lowerBound]
            while let last = head.last, last.isASCII, last.isLetter || last.isNumber || "+.-".contains(last) {
                head.removeLast()
            }
            text = String(head)
        }
        // An address without a scheme ("//media.local:8096/…") goes the same
        // way; a title like Face/Off has a single slash and is kept.
        if let slashes = text.range(of: "//") {
            text = String(text[..<slashes.lowerBound])
        }
        // A bare address ("media.local:8096/library", "192.168.1.5") goes
        // too, with everything after it.
        let whole = NSRange(text.startIndex..., in: text)
        if let first = addressPatterns.compactMap({ $0.firstMatch(in: text, range: whole)?.range })
            .min(by: { $0.location < $1.location }),
           let range = Range(first, in: text) {
            text = String(text[..<range.lowerBound])
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count > maximumTitleLength {
            // Trimmed again, so a cut that lands after a space stays tidy
            // and sanitising twice changes nothing.
            text = String(text.prefix(maximumTitleLength)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text.isEmpty ? nil : text
    }

    // MARK: - Comparing

    /// True when both describe the same title, whichever server each came
    /// from. Two servers can know a title by different sets of IDs, so a
    /// shared ID decides when there is one, and the normalised title and
    /// year decide otherwise. Episodes also need the same season and episode.
    func isSameContent(as other: PrismTitle) -> Bool {
        guard mediaType == other.mediaType else { return false }
        if mediaType == .episode {
            guard seasonNumber == other.seasonNumber, episodeNumber == other.episodeNumber else { return false }
        }
        let pairs: [(String?, String?)] = [(tmdbId, other.tmdbId), (imdbId, other.imdbId), (tvdbId, other.tvdbId)]
        var sharedIDs = 0
        for (lhs, rhs) in pairs {
            guard let lhs = Self.idKey(lhs), let rhs = Self.idKey(rhs) else { continue }
            if lhs != rhs { return false }
            sharedIDs += 1
        }
        if sharedIDs > 0 { return true }
        let lhsName = mediaType == .episode ? (seriesTitle ?? "") : title
        let rhsName = other.mediaType == .episode ? (other.seriesTitle ?? "") : other.title
        // Names that fold to nothing ("?!" and "...") say nothing about the
        // title, so they never match.
        let lhsKey = Self.normalisedName(lhsName)
        guard !lhsKey.isEmpty, lhsKey == Self.normalisedName(rhsName) else { return false }
        if let distance = PrismContentResolver.yearDistance(year, other.year), distance > 1 { return false }
        return true
    }

    /// An ID folded for comparison: numeric IDs without leading zeros, IMDb
    /// IDs in lower case.
    static func idKey(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        if trimmed.lowercased().hasPrefix("tt") { return trimmed.lowercased() }
        return canonicalNumericID(trimmed) ?? trimmed
    }

    /// The title folded for comparison: case, accents, punctuation and
    /// spacing are ignored, and "&" reads as "and".
    static func normalisedName(_ name: String) -> String {
        let folded = name
            .replacingOccurrences(of: "&", with: " and ")
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        return String(folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }
}
