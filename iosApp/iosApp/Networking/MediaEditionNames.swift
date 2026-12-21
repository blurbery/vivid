import Foundation

/// The edition (Director's Cut, Extended, Theatrical and so on) of an Emby
/// or Jellyfin media source. Silo sends its own `edition_raw` and
/// `edition_key`; Emby and Jellyfin send only the source's name and path, so
/// Vivid reads the edition from those, the way the servers name versions:
///
/// - a Plex-style tag in the file name, `Movie (2001) {edition-Extended}.mkv`;
/// - the version suffix Emby and Jellyfin use to group files,
///   `Movie (2001) - Director's Cut.mkv`;
/// - the words after the year, `Movie (2001) Extended Cut [Remux-1080p].mkv`;
/// - a bracketed tag, `Movie (2001) [Theatrical].mkv`.
///
/// Only those parts are read, never the title before the year, so a film
/// called "The Final Cut" or "Extended Family" isn't taken for an edition.
/// The source's name is read only when there's no path, and then only when
/// it's an edition's name and nothing else, such as "Extended".
enum MediaEditionNames {
    struct Edition: Equatable {
        /// What the Version menu and the hero show.
        let label: String
        /// Groups files of the same cut: `directors_cut`, `extended` and so on.
        let key: String
    }

    /// The edition of a media source, from its file path and its name. An
    /// episode's edition comes only from a tag, as its suffix is its title
    /// ("S01E05 - The Final Cut").
    static func edition(sourceName: String?, path: String?, isEpisode: Bool = false) -> Edition? {
        guard let stem = fileStem(path) else {
            // Without a path, Emby and Jellyfin name an alternate version by
            // its suffix alone, such as "Extended".
            guard !isEpisode, let name = trimmed(sourceName) else { return nil }
            return plexEditionTag(in: name).map(taggedEdition) ?? exactKnownEdition(name)
        }
        if let tagged = plexEditionTag(in: stem) { return taggedEdition(tagged) }
        if isEpisode || looksLikeEpisode(stem: stem, path: path) { return nil }
        for candidate in suffixCandidates(stem) + bracketed(in: afterYear(stem) ?? stem) {
            if let known = knownEdition(in: candidate) { return known }
        }
        for candidate in suffixCandidates(stem) {
            if let named = namedCut(candidate) { return named }
        }
        return nil
    }

    // MARK: - Where an edition can be named

    /// The file name without its folders and extension.
    private static func fileStem(_ path: String?) -> String? {
        guard let path = trimmed(path) else { return nil }
        let name = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? path
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return trimmed(name) }
        let ext = name[name.index(after: dot)...]
        // Only a short extension counts, so "Vol. 2" keeps its text.
        guard (2...5).contains(ext.count), ext.allSatisfy({ $0.isLetter || $0.isNumber }) else { return trimmed(name) }
        return trimmed(String(name[..<dot]))
    }

    /// `S01E05`, `S01E05E06`, `1x05`, or a file in a `Season 1` folder.
    private static func looksLikeEpisode(stem: String, path: String?) -> Bool {
        let episode = #"(^|[^a-z0-9])(s\d{1,4}(e\d{1,4})+|\d{1,2}x\d{2,3})($|[^a-z0-9])"#
        if stem.range(of: episode, options: [.regularExpression, .caseInsensitive]) != nil { return true }
        return (path ?? "").range(of: #"[/\\](season|series) ?\d{1,4}[/\\]"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// `{edition-Extended}`, as Plex, Silo and Radarr name editions.
    private static func plexEditionTag(in stem: String) -> String? {
        guard let match = stem.range(of: #"\{edition-([^}]+)\}"#, options: [.regularExpression, .caseInsensitive]) else {
            return nil
        }
        let inner = stem[match].dropFirst("{edition-".count).dropLast()
        return trimmed(String(inner))
    }

    /// A tag keeps its own words unless it's exactly a known edition, so
    /// "Directors Cut" shows as "Director's Cut" while "Theatrical
    /// Remastered" stays apart from "Theatrical".
    private static func taggedEdition(_ tag: String) -> Edition {
        exactKnownEdition(tag) ?? Edition(label: tag, key: key(for: tag))
    }

    /// The version suffix after " - " and the words after the year, each
    /// without bracketed tags or a trailing release group.
    private static func suffixCandidates(_ stem: String) -> [String] {
        var parts: [String] = []
        if let range = stem.range(of: " - ", options: .backwards) {
            let suffix = String(stem[range.upperBound...])
            // "Mission Impossible - Fallout (2018)" has its year after the
            // dash, so the dash is part of the title. A cut's own year after
            // the film's ("(1982) - Final Cut (2007)") doesn't count.
            if containsYear(String(stem[..<range.lowerBound])) || !containsYear(suffix) {
                parts.append(cleaned(suffix))
            }
        }
        if let tail = afterYear(stem) { parts.append(cleaned(tail)) }
        return parts.compactMap(trimmed)
    }

    private static let yearPattern = #"[\(\[]\s*(19|20)\d{2}\s*[\)\]]"#

    /// The text after the first `(1999)`-style year: the film's, not a
    /// later cut's.
    private static func afterYear(_ stem: String) -> String? {
        stem.range(of: yearPattern, options: .regularExpression).map { String(stem[$0.upperBound...]) }
    }

    private static func containsYear(_ text: String) -> Bool {
        text.range(of: yearPattern, options: .regularExpression) != nil
    }

    private static let bracketRegex = try? NSRegularExpression(pattern: #"[\[\(]([^\]\)]+)[\]\)]"#)

    private static func bracketed(in text: String) -> [String] {
        guard let regex = bracketRegex else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            Range(match.range(at: 1), in: text).map { String(text[$0]) }
        }
    }

    /// The text without bracketed and braced tags or a trailing release
    /// group, so "Rogue Cut [Remux-2160p]-FraMeSToR" and "Rogue Cut-FraMeSToR"
    /// read as "Rogue Cut".
    private static func cleaned(_ text: String) -> String {
        text.replacingOccurrences(of: #"[\[\{\(][^\]\}\)]*[\]\}\)]"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s-[^\s-]+\s*$"#, with: "", options: .regularExpression)
            .replacingOccurrences(
                of: #"(?i)\b(cut|edition|version)-[^\s-]+\s*$"#, with: "$1", options: .regularExpression
            )
    }

    // MARK: - Recognising an edition

    /// Known editions, the first match winning. Each pattern is matched
    /// as whole words in a lowercased, apostrophe-free text. Labels stay in
    /// English, like the edition names Silo sends: they're release names.
    private static let known: [(pattern: String, label: String, key: String)] = [
        (#"directors? cut"#, "Director's Cut", "directors_cut"),
        (#"directors? edition"#, "Director's Cut", "directors_cut"),
        (#"final cut"#, "Final Cut", "final_cut"),
        (#"ultimate (cut|edition)"#, "Ultimate Edition", "ultimate"),
        (#"extended( (cut|edition|version))?"#, "Extended", "extended"),
        (#"theatrical( (cut|edition|version|release))?"#, "Theatrical", "theatrical"),
        (#"unrated( (cut|edition|version))?"#, "Unrated", "unrated"),
        (#"uncut"#, "Uncut", "uncut"),
        (#"special edition"#, "Special Edition", "special_edition"),
        (#"collectors edition"#, "Collector's Edition", "collectors_edition"),
        (#"(\d+(st|nd|rd|th) )?anniversary edition"#, "Anniversary Edition", "anniversary_edition"),
        (#"criterion( (collection|edition))?"#, "Criterion", "criterion"),
        (#"imax( enhanced)?"#, "IMAX", "imax"),
        (#"open matte"#, "Open Matte", "open_matte"),
        (#"remastered"#, "Remastered", "remastered"),
        (#"redux"#, "Redux", "redux"),
    ]

    private static func knownEdition(in text: String) -> Edition? {
        knownEdition(normalized: normalize(text), anchored: false)
    }

    /// A known edition only when the text is that edition and nothing else.
    private static func exactKnownEdition(_ text: String) -> Edition? {
        knownEdition(normalized: normalize(text), anchored: true)
    }

    private static func knownEdition(normalized: String, anchored: Bool) -> Edition? {
        guard !normalized.isEmpty else { return nil }
        let (open, close) = anchored ? ("^", "$") : (#"\b"#, #"\b"#)
        for entry in known where normalized.range(of: open + entry.pattern + close, options: .regularExpression) != nil {
            return Edition(label: entry.label, key: entry.key)
        }
        return nil
    }

    /// Picture and file words that name a copy, not a cut.
    private static let qualityWords: Set<String> = [
        "4k", "8k", "uhd", "fhd", "hd", "sd", "hdr", "hdr10", "sdr", "dv", "dovi", "3d", "remux",
        "bluray", "web", "webdl", "webrip", "hevc", "avc", "h264", "h265", "x264", "x265",
    ]

    /// Any other "… Cut" or "… Edition" that a version suffix holds on its
    /// own, such as "Snyder Cut" or "Rogue Cut", in the server's words.
    /// Quality words around it don't count, so "4K Rogue Cut" is "Rogue Cut"
    /// and "4K Version" isn't an edition.
    private static func namedCut(_ text: String) -> Edition? {
        let words = text.split(whereSeparator: { $0 == " " || $0 == "." || $0 == "_" })
            .map(String.init)
            .filter { word in
                let lower = word.lowercased()
                let isResolution = lower.range(of: #"^\d{3,4}[pi]$"#, options: .regularExpression) != nil
                return word != "-" && !isResolution && !qualityWords.contains(lower)
            }
        guard (2...4).contains(words.count), let last = words.last?.lowercased(),
              ["cut", "edition", "version"].contains(last)
        else { return nil }
        let label = words.joined(separator: " ")
        return Edition(label: label, key: key(for: label))
    }

    /// Lowercased words without apostrophes. Letters and digits in any
    /// script stay, so "白黒 Cut" and "カラー Cut" keep different keys.
    private static func normalize(_ text: String) -> String {
        text.lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "")
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: #"[^\p{L}\p{N}]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    private static func key(for label: String) -> String {
        normalize(label).replacingOccurrences(of: " ", with: "_")
    }

    private static func trimmed(_ text: String?) -> String? {
        let value = text?.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-._"))) ?? ""
        return value.isEmpty ? nil : value
    }
}
