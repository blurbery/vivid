import Foundation

/// The edition (Director's Cut, Extended, Theatrical and so on) of an Emby
/// or Jellyfin media source. Silo sends its own `edition_raw` and
/// `edition_key`; Emby and Jellyfin send only the source's name and path, so
/// Vivid reads the edition from those, the way the servers name versions:
///
/// - a Plex-style tag in the file name, `Movie (2001) {edition-Extended}.mkv`;
/// - the version suffix Emby and Jellyfin use to group files,
///   `Movie (2001) - Director's Cut.mkv`, which is also the source's name;
/// - the words after the year, `Movie (2001) Extended Cut [Remux-1080p].mkv`;
/// - a bracketed tag, `Movie (2001) [Theatrical].mkv`.
///
/// Only those parts are read, never the title before the year, so a film
/// called "The Final Cut" or "Extended Family" isn't taken for an edition.
enum MediaEditionNames {
    struct Edition: Equatable {
        /// What the Edition selector shows.
        let label: String
        /// Groups files of the same cut: `directors_cut`, `extended` and so on.
        let key: String
    }

    /// The edition of a media source, from its file path and its name.
    static func edition(sourceName: String?, path: String?) -> Edition? {
        let pathStem = fileStem(path)
        let stem = pathStem ?? trimmed(sourceName)
        // Without a path the name is all there is; Emby and Jellyfin name an
        // alternate version by its suffix alone, such as "Extended".
        let readsWholeName = pathStem == nil
        if let stem, let tagged = plexEditionTag(in: stem) {
            // A known edition reads the same on every server: "Directors Cut"
            // shows as "Director's Cut".
            return knownEdition(in: tagged) ?? Edition(label: tagged, key: key(for: tagged))
        }
        // An episode's suffix is its title ("S01E05 - The Final Cut"), so
        // only a tag names an episode's edition.
        if let stem, stem.range(of: #"\bS\d{1,4}E\d{1,4}\b"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return nil
        }
        for candidate in candidates(stem: stem, sourceName: sourceName, readsWholeName: readsWholeName) {
            if let known = knownEdition(in: candidate) { return known }
        }
        for candidate in suffixCandidates(stem: stem, sourceName: sourceName, readsWholeName: readsWholeName) {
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

    /// `{edition-Extended}`, as Plex, Silo and Radarr name editions.
    private static func plexEditionTag(in stem: String) -> String? {
        guard let match = stem.range(of: #"\{edition-([^}]+)\}"#, options: [.regularExpression, .caseInsensitive]) else {
            return nil
        }
        let inner = stem[match].dropFirst("{edition-".count).dropLast()
        return trimmed(String(inner))
    }

    /// The parts of a name that can hold only an edition or quality words,
    /// each searched for a known edition.
    private static func candidates(stem: String?, sourceName: String?, readsWholeName: Bool) -> [String] {
        var parts = suffixCandidates(stem: stem, sourceName: sourceName, readsWholeName: readsWholeName)
        if let stem {
            // [Theatrical], (Director's Cut): bracketed tags anywhere after
            // the title.
            let tail = afterYear(stem) ?? stem
            parts += bracketed(in: tail)
        }
        return parts
    }

    /// The version suffix after " - ", the words after the year, and the
    /// source's own name when it differs from the file name (Emby and
    /// Jellyfin name an alternate version by its suffix alone).
    private static func suffixCandidates(stem: String?, sourceName: String?, readsWholeName: Bool) -> [String] {
        var parts: [String] = []
        if let stem {
            if let range = stem.range(of: " - ", options: .backwards) {
                let suffix = String(stem[range.upperBound...])
                // "Movie - Part 2 (2001)" has its year after the dash, so the
                // dash is part of the title.
                if !containsYear(suffix) { parts.append(withoutTags(suffix)) }
            }
            if let tail = afterYear(stem) { parts.append(withoutTags(tail)) }
        }
        if let name = trimmed(sourceName), name != stem || readsWholeName, !containsYear(name) {
            parts.append(withoutTags(name))
        }
        return parts.compactMap(trimmed)
    }

    /// The text after the last `(1999)`-style year.
    private static func afterYear(_ stem: String) -> String? {
        guard let range = stem.range(of: #"[\(\[]\s*(19|20)\d{2}\s*[\)\]]"#, options: [.regularExpression, .backwards]) else {
            return nil
        }
        return String(stem[range.upperBound...])
    }

    private static func containsYear(_ text: String) -> Bool {
        text.range(of: #"[\(\[]\s*(19|20)\d{2}\s*[\)\]]"#, options: .regularExpression) != nil
    }

    private static func bracketed(in text: String) -> [String] {
        let pattern = #"[\[\(]([^\]\)]+)[\]\)]"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            Range(match.range(at: 1), in: text).map { String(text[$0]) }
        }
    }

    /// The text with bracketed and braced tags removed, so
    /// "Extended Cut [Remux-1080p]" reads as "Extended Cut".
    private static func withoutTags(_ text: String) -> String {
        text.replacingOccurrences(of: #"[\[\{\(][^\]\}\)]*[\]\}\)]"#, with: " ", options: .regularExpression)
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
        let normalized = normalize(text)
        guard !normalized.isEmpty else { return nil }
        for entry in known where normalized.range(of: #"\b"# + entry.pattern + #"\b"#, options: .regularExpression) != nil {
            return Edition(label: entry.label, key: entry.key)
        }
        return nil
    }

    /// Any other "… Cut" or "… Edition" that a version suffix holds on its
    /// own, such as "Snyder Cut" or "Rogue Cut", in the server's words.
    private static func namedCut(_ text: String) -> Edition? {
        let words = text.split(whereSeparator: { $0 == " " || $0 == "." || $0 == "_" }).map(String.init)
        guard (2...4).contains(words.count), let last = words.last?.lowercased(),
              ["cut", "edition", "version"].contains(last),
              !words.contains(where: { $0.contains(where: \.isNumber) && $0.lowercased().hasSuffix("p") })
        else { return nil }
        let label = words.joined(separator: " ")
        return Edition(label: label, key: key(for: label))
    }

    private static func normalize(_ text: String) -> String {
        text.lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "")
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: #"[^a-z0-9]+"#, with: " ", options: .regularExpression)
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
