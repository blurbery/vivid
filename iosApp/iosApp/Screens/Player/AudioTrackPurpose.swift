import Foundation

/// What an audio track is for, read from its titles. No server Vivid
/// supports flags audio descriptions or commentaries, so a clear label is the
/// only sign. An unlabelled track counts as the main soundtrack, whatever its
/// channel count.
enum AudioTrackPurpose: Equatable {
    case main
    case description
    case commentary

    init(titles: [String?]) {
        let titles = titles.compactMap { $0 }
        if titles.contains(where: Self.namesDescription) {
            self = .description
        } else if titles.contains(where: Self.namesCommentary) {
            self = .commentary
        } else {
            self = .main
        }
    }

    init(_ track: AudioTrack) {
        self.init(titles: [track.title, track.embeddedTitle])
    }

    // MARK: - Labels

    /// Audio description in the languages Vivid is translated into, matched
    /// as whole words.
    private static let descriptionLabels = [
        "audio description", "audio descriptions", "audio described", "described audio", "described video",
        "descriptive", "visually impaired", "vision impaired",
        "audiodeskription", "Hörfilm", "Hörfilmfassung",
        "audiodescripción", "audio descripción",
        "audiodescription", "audiovision", "malvoyants",
    ].map(words)

    /// The same in languages written without spaces, matched anywhere.
    private static let unspacedDescriptionLabels = [
        "音声ガイド", "音声解説", "解説放送", "解説音声", "口述影像", "音频描述",
    ].map(folded)

    /// Commentary in the same languages, besides English's "commentary".
    private static let commentaryLabels = [
        "Audiokommentar", "Audiokommentare", "Regiekommentar", "Kommentarspur",
        "commentaire audio", "commentaires audio", "commentaire du réalisateur", "commentaires du réalisateur",
        "piste de commentaires",
        "audiocomentario", "audiocomentarios", "comentario de audio", "comentarios de audio",
        "comentario del director", "comentarios del director", "pista de comentarios",
    ].map(words)

    private static let unspacedCommentaryLabels = ["コメンタリー", "评论音轨", "音频评论", "评论音频", "导演评论"].map(folded)

    /// Words too common to trust inside a longer title.
    private static let standaloneCommentaryLabels: Set<String> = [
        "kommentar", "kommentare", "commentaire", "commentaires", "comentario", "comentarios",
    ]

    /// "No commentary" and "ohne Audiodeskription" name the main soundtrack.
    private static let negations: Set<String> = ["no", "non", "not", "without", "ohne", "sin", "sans"]

    private static func namesDescription(_ title: String) -> Bool {
        contains(descriptionLabels, in: words(title)) || containsUnspaced(unspacedDescriptionLabels, in: title)
            // "AD" (audio description) and "DVS" (Descriptive Video Service).
            || standsAlone(in: title) { $0 == "AD" || $0 == "DVS" }
    }

    private static func namesCommentary(_ title: String) -> Bool {
        let words = Self.words(title)
        let inEnglish = words.indices.contains {
            (words[$0].contains("commentary") || words[$0].contains("commentaries")) && !isNegated(at: $0, in: words)
        }
        return inEnglish || contains(commentaryLabels, in: words) || containsUnspaced(unspacedCommentaryLabels, in: title)
            || standsAlone(in: title) { standaloneCommentaryLabels.contains(folded($0)) }
    }

    private static func contains(_ labels: [[String]], in words: [String]) -> Bool {
        labels.contains { label in
            words.indices.contains { words[$0...].starts(with: label) && !isNegated(at: $0, in: words) }
        }
    }

    private static func containsUnspaced(_ labels: [String], in title: String) -> Bool {
        let folded = Self.folded(title)
        return labels.contains {
            folded.contains($0) && !folded.contains($0 + "なし") && !folded.contains("无" + $0)
        }
    }

    private static func isNegated(at index: Int, in words: [String]) -> Bool {
        index > words.startIndex && negations.contains(words[index - 1])
    }

    // MARK: - Labels that must stand alone

    /// A label that is all its part of the title says, apart from a language
    /// or the track's format: "AD", "English (AD)" or "AD 5.1", but not
    /// "Babylon AD", "AD Vision Dub" or "No AD".
    private static func standsAlone(in title: String, _ isLabel: (String) -> Bool) -> Bool {
        let separators = CharacterSet(charactersIn: "()[]{}|/,;:·•+–—")
        return title.replacingOccurrences(of: " - ", with: "|").components(separatedBy: separators).contains { part in
            let words = part.split { $0.isWhitespace || $0 == "-" || $0 == "_" }.map(String.init)
            guard let index = words.firstIndex(where: isLabel), !isNegated(at: index, in: words.map(folded)) else { return false }
            return words.indices.allSatisfy { $0 == index || isLanguageOrFormat(folded(words[$0])) }
        }
    }

    private static func isLanguageOrFormat(_ word: String) -> Bool {
        // "5.1", "2ch" and "192kbps", but not a year.
        if word.contains(where: \.isNumber) { return word.count == 1 || !word.allSatisfy(\.isNumber) }
        return formatWords.contains(word) || languageWords.contains(word)
    }

    private static let formatWords: Set<String> = [
        "audio", "track", "mix", "stereo", "mono", "surround", "dolby", "digital", "plus", "atmos", "truehd",
        "aac", "lc", "ac", "e", "dts", "hd", "ma", "dd", "ddp", "flac", "opus", "pcm", "vf", "vff", "vfq", "vo",
        "us", "uk", "british", "american", "latin", "brazilian", "canadian", "castilian", "european",
    ]

    /// Common languages by code and by name, in themselves and in each of
    /// Vivid's languages.
    private static let languageWords: Set<String> = {
        let codes = ["en", "de", "es", "fr", "ja", "zh", "it", "pt", "nl", "sv", "nb", "no", "da", "fi", "is", "pl", "cs",
                     "sk", "hu", "ro", "bg", "hr", "sr", "sl", "el", "ru", "uk", "tr", "ar", "he", "fa", "hi", "ta", "te",
                     "ko", "th", "vi", "id", "ms", "ca"]
        // The older three-letter codes many files use.
        var result: Set<String> = ["ger", "fre", "chi", "dut", "cze", "slo", "gre", "rum", "ice", "per", "may"]
        for code in codes {
            result.formUnion([code, Locale.LanguageCode(code).identifier(.alpha3)].compactMap { $0 })
            for locale in [code, "en", "de", "es", "fr", "ja", "zh-Hans"] {
                result.formUnion(words(Locale(identifier: locale).localizedString(forLanguageCode: code) ?? ""))
            }
        }
        return result
    }()

    private static func words(_ text: String) -> [String] {
        folded(text).split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    private static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}
