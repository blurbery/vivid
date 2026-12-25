import Foundation

/// Finds titles by the first letters of their words, so `lotr` and `tlotr`
/// find The Lord of the Rings.
///
/// The query has to spell the initials of a whole title, or of a part of one
/// set off by punctuation, as `rotk` for The Lord of the Rings: The Return of
/// the King. Four letters or more can also stop partway, as `gotg` for
/// Guardians of the Galaxy Vol. 2. Small words in the title may be left
/// out of the query or kept in it. Its numbers are always left out, as `hsm`
/// for High School Musical 2.
struct SearchInitials {
    /// What matching initials needs to know about a word of a title.
    struct Word: OptionSet, Sendable {
        let rawValue: UInt8

        /// The query can do without it: a small word, or a number.
        static let optional = Word(rawValue: 1)
        /// It has no initial: the end of a word like It's.
        static let ignored = Word(rawValue: 2)
        /// The title, or a part of it set off by punctuation, ends here.
        static let endsPart = Word(rawValue: 4)
    }

    /// What stands between two words of a title.
    struct Gap {
        private(set) var isPart = false
        private var apostrophes = 0
        private var others = 0
        private var hasSpace = false
        private var hasHyphen = false

        /// The next word carries on this one, as the s of It's.
        var isApostrophe: Bool { apostrophes == 1 && others == 0 }

        mutating func add(_ scalar: Unicode.Scalar, isSpace: Bool) {
            switch scalar {
            case "'", "\u{2019}", "\u{2018}", "\u{02BC}": apostrophes += 1
            default: others += 1
            }
            switch scalar {
            case ":", "\u{FF1A}", ";", "!", "?", "(", ")", "[", "]", "/", "|", "~", "\u{2013}", "\u{2014}": isPart = true
            case "-": hasHyphen = true
            default: if isSpace { hasSpace = true }
            }
            // A hyphen on its own joins two words, as in Spider-Man.
            if hasHyphen, hasSpace { isPart = true }
        }
    }

    /// The letter counts that read as initials. Shorter ones match too much.
    private static let lengths = 3...8
    /// The fewest letters that can stop partway through a title.
    private static let partialLength = 4

    private let letters: [UInt32]

    /// nil unless the query could be initials: one word of three to eight
    /// letters.
    init?(word letters: [UInt32]) {
        guard Self.lengths.contains(letters.count), letters.allSatisfy({
            Unicode.Scalar($0).map(CharacterSet.letters.contains) ?? false
        }) else { return nil }
        self.letters = letters
    }

    /// How closely the query spells a title's initials: 0 for the whole
    /// title, 1 for a part of it, 2 for only the start, and nil for neither.
    ///
    /// `text` holds the title's letters, `starts` where each of its words
    /// starts and `words` what's known of each. Bit n of the two sets below
    /// is on while the first n letters are matched, so one pass over the
    /// title's words covers every way of keeping or leaving its small words.
    func rank(
        in text: UnsafeBufferPointer<UInt32>, starts: UnsafeBufferPointer<Int>, words: UnsafeBufferPointer<Word>
    ) -> Int? {
        let all: UInt16 = 1 << UInt16(letters.count)
        var fromTitle: UInt16 = 1
        var fromPart: UInt16 = 0
        var best: Int?
        for index in 0..<starts.count {
            let word = words[index]
            if !word.contains(.ignored), fromTitle | fromPart != 0 {
                var initial: UInt16 = 0
                for (place, letter) in letters.enumerated() where letter == text[starts[index]] {
                    initial |= 1 << UInt16(place)
                }
                let kept = (title: (fromTitle & initial) << 1, part: (fromPart & initial) << 1)
                let isOptional = word.contains(.optional)
                if !isOptional, letters.count >= Self.partialLength, kept.title & all != 0 { best = min(best ?? 2, 2) }
                fromTitle = kept.title | (isOptional ? fromTitle : 0)
                fromPart = kept.part | (isOptional ? fromPart : 0)
            }
            if word.contains(.endsPart) {
                if index == starts.count - 1, fromTitle & all != 0 { return 0 }
                if (fromTitle | fromPart) & all != 0 { best = 1 }
                // The next part can start the initials too.
                fromPart |= 1
            }
        }
        return best
    }

    // MARK: - Titles

    /// What's known of a title word, from its letters and the gap before it.
    static func word(_ scalars: ArraySlice<UInt32>, after gap: Gap) -> Word {
        guard let key = key(scalars) else { return isNumber(scalars) ? .optional : [] }
        if gap.isApostrophe, contractions.contains(key) { return .ignored }
        return smallWords.contains(key) || isNumber(scalars) ? .optional : []
    }

    /// Whether a word is all digits, in any script.
    private static func isNumber(_ scalars: ArraySlice<UInt32>) -> Bool {
        scalars.allSatisfy {
            $0 < 0x80 ? (0x30...0x39).contains($0)
                : Unicode.Scalar($0).map(CharacterSet.decimalDigits.contains) ?? false
        }
    }

    /// A short ASCII word as one number, so looking it up allocates nothing.
    private static func key(_ scalars: some Collection<UInt32>) -> UInt64? {
        guard scalars.count <= 5 else { return nil }
        var key: UInt64 = 0
        for scalar in scalars {
            guard scalar < 0x80 else { return nil }
            key = key << 8 | UInt64(scalar)
        }
        return key
    }

    private static func keys(_ words: String) -> Set<UInt64> {
        Set(words.split(separator: " ").compactMap { key($0.unicodeScalars.map(\.value)) })
    }

    private static let contractions = keys("s t d m re ll ve")

    /// Articles, joining words and short prepositions, without accents, in
    /// English and the languages titles in Vivid's libraries most often use.
    private static let smallWords = keys("""
        a an and at by for from in of on or the to vs with \
        au aux d de des du en et l la le les ou un une \
        das dem den der die ein eine im um und von zu zum zur \
        con del e el las los por una y \
        da dei della di gli il lo o os uno \
        een het met op van
        """)
}
