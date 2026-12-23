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

    /// "No commentary" and "ohne Audiodeskription" name the main soundtrack.
    private static let negations: Set<String> = ["no", "non", "not", "without", "ohne", "sin", "sans"]

    private static func namesDescription(_ title: String) -> Bool {
        let words = Self.words(title)
        let isLabelled = descriptionLabels.contains { label in
            words.indices.contains { words[$0...].starts(with: label) && !isNegated(at: $0, in: words) }
        }
        if isLabelled || namesAbbreviation(title) { return true }
        let folded = Self.folded(title)
        return unspacedDescriptionLabels.contains {
            folded.contains($0) && !folded.contains($0 + "なし") && !folded.contains("无" + $0)
        }
    }

    private static func namesCommentary(_ title: String) -> Bool {
        let words = Self.words(title)
        return words.indices.contains {
            (words[$0].contains("commentary") || words[$0].contains("commentaries")) && !isNegated(at: $0, in: words)
        }
    }

    private static func isNegated(at index: Int, in words: [String]) -> Bool {
        index > words.startIndex && negations.contains(words[index - 1])
    }

    /// "AD" (audio description) and "DVS" (Descriptive Video Service), only
    /// in capitals and standing alone: "English AD", "English (AD)" or
    /// "AD 5.1", but not "AD Vision Dub" or "Pompeii 79 AD".
    private static func namesAbbreviation(_ title: String) -> Bool {
        let separators = CharacterSet(charactersIn: "()[]{}|/,;:·•+_–—")
        return title.replacingOccurrences(of: " - ", with: "|").components(separatedBy: separators).contains { part in
            let words = part.split { $0.isWhitespace || $0 == "-" }
            return words.indices.contains { index in
                guard words[index] == "AD" || words[index] == "DVS" else { return false }
                if index > words.startIndex, isYear(words[index - 1]) { return false }
                guard index + 1 < words.endIndex else { return true }
                let next = words[index + 1]
                return ["stereo", "mono", "surround", "audio", "track", "mix"].contains(next.lowercased())
                    || (next.contains(where: \.isNumber) && !isYear(next))
            }
        }
    }

    private static func isYear(_ word: Substring) -> Bool {
        word.count > 1 && word.allSatisfy(\.isNumber)
    }

    private static func words(_ text: String) -> [String] {
        folded(text).split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    private static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}
