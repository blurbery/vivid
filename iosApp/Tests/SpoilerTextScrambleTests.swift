import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// `SpoilerText.scramble` has to keep giving the letters it always has, byte
/// for byte. A covered synopsis is scrambled again each time its page is
/// drawn, so any change would show as a card swapping its letters.
final class SpoilerTextScrambleTests: XCTestCase {
    /// Text, seed and the result from the scramble as first shipped.
    private static let pinned: [(name: String, text: String, seed: String, scrambled: String)] = [
        ("plain text", "The One Where It Ends, 2024!", "s1e1",
         "Rtz Hww Teqcp Hg Rdzl, 9499!"),
        ("a synopsis",
         "The crew follows a lost signal to a quiet harbour, where an old friend has a warning about the storm.",
         "tvdb-series-0081797-S1E3",
         "Zfq hlwi borapxj e wgyc gabvoo zq e dxlik lqsazeo, rugib xe tzx rrsnip dxi f edgqogf osgdy zeu txdsa."),
        ("another seed",
         "The crew follows a lost signal to a quiet harbour, where an old friend has a warning about the storm.",
         "tvdb-series-0081797-S1E4",
         "Dig xwct ppxexzm l cyma bhmvtn to s heqxx rxnuucb, zduue vy ndi ulcobo bjd w okphpqz crzah yhp ahehf."),
        ("no seed", "Episode 12: The Return", "",
         "Jypsfou 31: Ulf Zlvamd"),
        ("curly quotes, dash, ellipsis",
         "The crew\u{2019}s \u{201C}caf\u{E9}\u{201D} \u{2014} part 2\u{2026} na\u{EF}ve \u{C9}lan", "s2e5",
         "Uug mjnn\u{2019}v \u{201C}gmze\u{201D} \u{2014} zhwa 4\u{2026} lontq Vyni"),
        ("combining marks", "Cafe\u{301} nai\u{308}ve, re\u{301}sume\u{301} 3\u{303}x A\u{30A}", "s1e2",
         "Yqid hipeu, lmkemx 6y R"),
        ("emoji and joined emoji",
         "Hi \u{1F44B}\u{1F3FD} family \u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466} flag \u{1F1E6}\u{1F1FA} key 1\u{FE0F}\u{20E3} ok",
         "s3e1",
         "Ra \u{1F44B}\u{1F3FD} pzpwge \u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466} nngd \u{1F1E6}\u{1F1FA} anb 6 qy"),
        ("CR, LF and CRLF", "Line one\r\nLine 2\rthree\nfour\r\n", "s1e3",
         "Jlei hzt\r\nWlgj 4\rdbqog\nyxci\r\n"),
        ("Arabic with its digits",
         "\u{627}\u{644}\u{62D}\u{644}\u{642}\u{629} \u{661}\u{662} \u{645}\u{646} \u{627}\u{644}\u{645}\u{648}\u{633}\u{645} 3", "s1e12",
         "unrjmk 35 ce joiusu 0"),
        ("Hebrew", "\u{5E4}\u{5E8}\u{5E7} 7: \u{5D4}\u{5E1}\u{5D5}\u{5E3}", "s1e7",
         "fla 2: pdqs"),
        ("Japanese", "\u{7B2C}3\u{8A71} \u{4E57}\u{7D44}\u{54E1}\u{306F}\u{6E2F}\u{3078}\u{5411}\u{304B}\u{3046}\u{3002}", "s1e3",
         "u9o ayamrcnba\u{3002}"),
        ("Korean", "\u{C81C}2\u{D654} \u{C120}\u{C6D0}\u{B4E4}", "s1e2",
         "t8r kkp"),
        ("Chinese with its numerals", "\u{7B2C}\u{5341}\u{4E8C}\u{96C6}:\u{98CE}\u{66B4}", "s1e12",
         "j06o:tc"),
        ("fractions, superscripts, full-width, Roman",
         "\u{BD} cup, x\u{B2} + \u{FF13} = \u{2463}, \u{2167} \u{FF21}\u{FF42}", "s4e4",
         "3 hrh, j1 + 7 = 7, 4 Hk"),
        ("titlecase and other cased letters",
         "\u{1C5}ungla \u{1C8} \u{1CB} \u{DF} \u{17F} \u{149} \u{3A9} \u{3C9} \u{42F} \u{44F}", "s5e5",
         "qfeblk f i o x j W i O g"),
        ("replacement and non-characters", "bad \u{FFFD} bytes \u{FFFF} end\u{0}", "s6e6",
         "lsb \u{FFFD} rfshc \u{FFFF} rcp\u{0}"),
        ("empty", "", "s1e1",
         ""),
    ]

    func testScrambleGivesTheSameLettersAsBefore() {
        for row in Self.pinned {
            // Compared as bytes: `==` on strings calls "é" and "e" plus an
            // accent equal.
            XCTAssertEqual(
                Array(SpoilerText.scramble(row.text, seed: row.seed).utf8), Array(row.scrambled.utf8), row.name
            )
        }
    }

    func testLongSynopsisAndCoveredEpisodeAreUnchanged() throws {
        let sentence = "The crew follows a lost signal to a quiet harbour, where an old friend has a warning about the storm."
        let long = String(repeating: sentence + " \u{2019}\u{E9}\r\n", count: 2000)
        let scrambled = SpoilerText.scramble(long, seed: "s9e9")
        XCTAssertEqual(long.utf8.count, 218_000)
        XCTAssertEqual(scrambled.utf8.count, 216_000, "each é becomes one plain letter")
        XCTAssertEqual(Self.fnv1a(scrambled.utf8), 0x15bc_3a84_e37c_c635)

        // The seed is the episode's content ID.
        let json = #"{"contentId":"s1e2","seasonNumber":1,"episodeNumber":2,"overview":"Something happens in episode 2, then more."}"#
        let episode = try JSONDecoder().decode(EpisodeListItem.self, from: Data(json.utf8))
        XCTAssertEqual(episode.coveringSpoilers().overview, "Krezdthlb wzyadia ot nufywmg 2, ekmr whby.")
    }

    /// Against the rule as first written, one `Character` at a time, kept
    /// below. The pinned rows can't cover every way characters join, and how
    /// they join comes from the system the test runs on.
    func testScrambleMatchesTheCharacterByCharacterRule() {
        var checked = 0
        var differing: [String] = []
        func check(_ text: String, seed: String) {
            checked += 1
            let expected = Array(CharacterByCharacterScramble.scramble(text, seed: seed).utf8)
            if Array(SpoilerText.scramble(text, seed: seed).utf8) != expected, differing.count < 5 {
                differing.append("\(text.unicodeScalars.map { String($0.value, radix: 16) }) with seed \(seed.debugDescription)")
            }
        }

        // Every ASCII character alone and beside every other, CR LF included.
        let ascii = (0..<128).map { Character(Unicode.Scalar(UInt8($0))) }
        for first in ascii {
            check(String(first), seed: "s1e1")
            for second in ascii { check(String([first, second]), seed: "s1e1") }
        }

        // Letters, digits and marks that join or stand apart, each between
        // plain letters and at either end.
        let ranges: [ClosedRange<UInt32>] = [
            0x80...0x24F, 0x2B0...0x36F, 0x370...0x3FF, 0x400...0x45F, 0x5B0...0x5EA, 0x600...0x6FF, 0x900...0x97F,
            0xE00...0xE5B, 0x1100...0x11FF, 0x1F88...0x1FAF, 0x2000...0x206F, 0x2070...0x209C, 0x20D0...0x20F0,
            0x2150...0x218B, 0x2460...0x24FF, 0x3000...0x30FF, 0x4E00...0x4E2F, 0xAC00...0xAC2F, 0xFE00...0xFE0F,
            0xFF10...0xFF5A, 0xFFF0...0xFFFF, 0x1F1E6...0x1F1FF, 0x1F3FB...0x1F3FF, 0x1F466...0x1F469, 0x1F600...0x1F64F,
            0x1D7CE...0x1D7FF, 0xE0020...0xE007F,
        ]
        let scalars = ranges.flatMap { $0.compactMap(Unicode.Scalar.init) }
        for scalar in scalars {
            check(Self.string(["a", scalar, "1"]), seed: "s1e1")
            check(Self.string([scalar, "B", scalar, "2", "\r", scalar, "\n"]), seed: "")
        }

        // The same scalar joined to a mark and on its own. An uppercase
        // letter with a mark that changes when uppercased counts as
        // lowercase, so the first scalar alone doesn't decide.
        for scalar in scalars {
            check(Self.string([scalar, "\u{345}", " ", scalar, " ", scalar, "\u{301}"]), seed: "s1e1")
            check(Self.string([scalar, " ", scalar, "\u{345}"]), seed: "s1e1")
        }

        // Mixed text of every kind above, in a fixed order.
        var random = SplitMix64(state: 0x5EED)
        let plain = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789    .,!?'-\r\n\t".unicodeScalars)
        let joiners: [Unicode.Scalar] = ["\u{200D}", "\u{FE0F}", "\u{20E3}", "\u{301}", "\u{308}", "\r", "\n", "\u{2019}", "\u{600}"]
        for round in 0..<4000 {
            let length = Int(random.next() % 60)
            let text = Self.string((0..<length).map { _ in
                switch random.next() % 8 {
                case 0: scalars[Int(random.next() % UInt64(scalars.count))]
                case 1: joiners[Int(random.next() % UInt64(joiners.count))]
                default: plain[Int(random.next() % UInt64(plain.count))]
                }
            })
            check(text, seed: round % 3 == 0 ? "" : "tvdb-\(round)-S\(round % 9)E\(round % 31)")
        }

        // Text held as UTF-16 by Foundation, with halves of a pair on their
        // own, as an invalid sequence from a server would arrive.
        for round in 0..<500 {
            var units: [UInt16] = Array("Episode \(round): ".utf16)
            for _ in 0..<(16 + Int(random.next() % 40)) {
                switch random.next() % 6 {
                case 0: units.append(UInt16(0xD800 + random.next() % 0x800))
                case 1: units.append(UInt16(random.next() % 0xD800))
                default: units.append(UInt16(plain[Int(random.next() % UInt64(plain.count))].value))
                }
            }
            check(NSString(characters: units, length: units.count) as String, seed: "s\(round)")
        }

        XCTAssertGreaterThan(checked, 30_000)
        XCTAssertEqual(differing, [], "the scramble no longer matches the character by character rule")
    }

    private static func string(_ scalars: [Unicode.Scalar]) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        return String(view)
    }

    private static func fnv1a(_ bytes: String.UTF8View) -> UInt64 {
        bytes.reduce(0xcbf2_9ce4_8422_2325) { ($0 ^ UInt64($1)) &* 0x0000_0100_0000_01b3 }
    }

    private struct SplitMix64: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9e37_79b9_7f4a_7c15
            var mixed = state
            mixed = (mixed ^ (mixed >> 30)) &* 0xbf58_476d_1ce4_e5b9
            mixed = (mixed ^ (mixed >> 27)) &* 0x94d0_49bb_1331_11eb
            return mixed ^ (mixed >> 31)
        }
    }

    /// The scramble as first written: one `Character` at a time, with the
    /// same seed text, generator and draws.
    private enum CharacterByCharacterScramble {
        private static let lowercase = Array("abcdefghijklmnopqrstuvwxyz")
        private static let uppercase = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        private static let digits = Array("0123456789")

        static func scramble(_ text: String, seed: String) -> String {
            let seedText = seed + "\u{1F}" + text
            var generator = SplitMix64(state: seedText.utf8.reduce(0xcbf2_9ce4_8422_2325) { hash, byte in
                (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
            })
            let characters = text.map { character -> Character in
                let pool: [Character]
                if character.isNumber {
                    pool = digits
                } else if character.isLetter {
                    pool = character.isUppercase ? uppercase : lowercase
                } else {
                    return character
                }
                return pool.randomElement(using: &generator)!
            }
            return String(characters)
        }
    }
}
