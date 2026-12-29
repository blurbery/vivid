import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Subtitle files beside the media can be in the encoding of the region they
/// come from, which nothing in the file names. Reading one wrongly shows
/// other characters, or no subtitles at all.
final class SubtitleFileEncodingTests: XCTestCase {
    private static let simplified = ["你好,世界。", "我们走吧!", "别担心,一切都会好的。"]
    private static let traditional = ["你好,世界。", "我們走吧!", "別擔心,一切都會好的。"]

    func testRegionalFilesAreReadInTheirOwnEncoding() async throws {
        let files: [(name: String, encoding: String.Encoding, language: String?, lines: [String])] = [
            ("GBK", Self.regional(.GB_18030_2000), nil, Self.simplified),
            ("GBK, labelled English", Self.regional(.GB_18030_2000), "eng", Self.simplified),
            ("GBK, Traditional", Self.regional(.GB_18030_2000), "chi", Self.traditional),
            ("Big5", Self.regional(.big5), "zh-TW", Self.traditional),
            ("Shift JIS", .shiftJIS, "jpn", ["こんにちは、世界。", "行きましょう!", "ありがとう"]),
            ("EUC-JP", .japaneseEUC, nil, ["こんにちは、世界。", "行きましょう!", "ありがとう"]),
            ("EUC-KR", Self.regional(.EUC_KR), "kor", ["안녕하세요, 세계.", "가자!", "고마워요"]),
            ("Windows-1251", .windowsCP1251, "rus", ["Привет, мир.", "Пойдём!", "Спасибо"]),
            ("Windows-1255", Self.regional(.windowsHebrew), "heb", ["שלום עולם.", "בוא נלך!", "תודה"]),
            ("Windows-1252", .windowsCP1252, "fre", ["Où étais-tu ?", "Ça va !", "C’est déjà fini…"]),
        ]
        for file in files {
            let data = try XCTUnwrap(Self.subRip(file.lines).data(using: file.encoding), file.name)
            XCTAssertNil(String(data: data, encoding: .utf8), "\(file.name) isn't UTF-8 by chance")
            let read = try await cues(data, language: file.language)
            XCTAssertEqual(read, file.lines, file.name)
        }
    }

    func testBilingualAndMostlyEnglishFiles() async throws {
        let english = ["Hello there.", "We need to go now.", "Where is she?"]
        let bilingual = zip(Self.simplified, english).map { "\($0)\n\($1)" }
        let mostlyEnglish = Array(repeating: english, count: 30).flatMap { $0 } + [Self.simplified[0]]
        for lines in [bilingual, mostlyEnglish] {
            let data = try XCTUnwrap(Self.subRip(lines).data(using: Self.regional(.GB_18030_2000)))
            let read = try await cues(data)
            XCTAssertEqual(read, lines)
        }
    }

    func testUnicodeFilesWithAndWithoutAMark() async throws {
        let text = Self.subRip(Self.simplified)
        let unmarked: [String.Encoding] = [.utf8, .utf16LittleEndian, .utf16BigEndian]
        for encoding in unmarked {
            let read = try await cues(try XCTUnwrap(text.data(using: encoding)))
            XCTAssertEqual(read, Self.simplified, "\(encoding)")
        }
        let marks: [([UInt8], String.Encoding)] = [([0xEF, 0xBB, 0xBF], .utf8), ([0xFF, 0xFE], .utf16LittleEndian),
                                                   ([0xFE, 0xFF], .utf16BigEndian)]
        for (mark, encoding) in marks {
            let read = try await cues(Data(mark) + XCTUnwrap(text.data(using: encoding)))
            XCTAssertEqual(read, Self.simplified, "\(encoding) with a mark")
        }
    }

    /// One bad byte loses its own character, not the whole file.
    func testADamagedCharacterDoesNotSpoilTheFile() async throws {
        let lines = Array(repeating: Self.simplified, count: 10).flatMap { $0 }
        for encoding in [String.Encoding.utf8, Self.regional(.GB_18030_2000)] {
            // Read without its last character's last byte, as if cut short there.
            var data = try XCTUnwrap(Self.subRip(lines).data(using: encoding))
            data.remove(at: try XCTUnwrap(data.lastIndex { $0 > 127 }))
            let read = try await cues(data)
            XCTAssertEqual(read.count, lines.count, "\(encoding)")
            XCTAssertEqual(read.dropLast(), lines.dropLast(), "\(encoding)")
        }
    }

    /// A forced track can be a few words, and then its language decides.
    func testAFewWordsAreReadWithTheTracksLanguage() async throws {
        let files: [(line: String, encoding: String.Encoding, language: String)] = [
            ("走吧", Self.regional(.GB_18030_2000), "chi"), ("好", Self.regional(.GB_18030_2000), "zh-CN"),
            ("小心", Self.regional(.GB_18030_2000), "zh-CN"), ("危险", Self.regional(.GB_18030_2000), "zh-CN"),
            ("台北", Self.regional(.GB_18030_2000), "zh"), ("アドベンチャー", .shiftJIS, "ja"),
            ("謝謝", Self.regional(.big5), "zho"), ("안녕하세요", Self.regional(.EUC_KR), "ko"),
        ]
        for file in files {
            let read = try await cues(try XCTUnwrap(Self.subRip([file.line]).data(using: file.encoding)), language: file.language)
            XCTAssertEqual(read, [file.line])
        }
    }

    /// Characters only the fuller versions of GBK and Big5 have.
    func testCharactersOutsideTheOldestEncodings() async throws {
        let files: [(line: String, encoding: String.Encoding)] = [
            ("哈利·波特和镕基㐂", Self.regional(.GB_18030_2000)), ("哈利·波特", Self.regional(.big5)),
            ("香港嘅朋友,你哋好嗎?", Self.regional(.big5_HKSCS_1999)),
        ]
        for file in files {
            let lines = Array(repeating: file.line, count: 5)
            let read = try await cues(try XCTUnwrap(Self.subRip(lines).data(using: file.encoding), file.line))
            XCTAssertEqual(read, lines)
        }
    }

    /// "什么" in GBK is also valid UTF-8 ("ʲô").
    func testGBKThatLooksLikeDamagedUTF8() async throws {
        for count in [10, 40, 200] {
            let lines = Array(repeating: "什么?", count: count) + ["好"]
            let read = try await cues(try XCTUnwrap(Self.subRip(lines).data(using: Self.regional(.GB_18030_2000))))
            XCTAssertEqual(read, lines, "\(count) times")
        }
    }

    /// The other way round: Turkish has few letters outside ASCII, and pairs of
    /// their bytes are Chinese characters in GBK.
    func testDamagedUTF8ThatLooksLikeGBK() async throws {
        let lines = Array(repeating: ["Çok üzgünüm", "Teşekkür ederim", "Ne yapıyorsun?", "Dün gece ayrıldı"], count: 15).flatMap { $0 }
        var data = Data(Self.subRip(lines).utf8)
        data.remove(at: try XCTUnwrap(data.lastIndex { $0 > 127 }))
        let read = try await cues(data, language: "tur")
        XCTAssertEqual(read.dropLast(), lines.dropLast())
    }

    /// Files that were read before regional encodings were.
    func testUnusualUnicodeFilesAreStillRead() async throws {
        // 一 is U+4E00, so its zero is on the side of the character's.
        let ones = ["一天一夜,一点一滴。"]
        for encoding in [String.Encoding.utf16BigEndian, .utf16LittleEndian] {
            let read = try await cues(try XCTUnwrap(Self.subRip(ones).data(using: encoding)))
            XCTAssertEqual(read, ones)
        }
        let zeros = ["H\0e\0l\0l\0o\0", "\0-\0-\0>\0"]
        let read = try await cues(Data(Self.subRip(zeros).utf8))
        XCTAssertEqual(read, zeros)
    }

    /// Reported as a failed file, not listed as one without subtitles.
    func testAFileThatIsNotASubtitleFails() async throws {
        var packet = Data([0x00, 0x00, 0x01, 0xBA, 0x44, 0x02, 0xC4, 0x80])
        packet.append(Data(repeating: 0xF8, count: 2040))
        let page = try XCTUnwrap("<html>Café</html>".data(using: .windowsCP1252))
        for data in [packet, page] {
            do {
                _ = try await load(data, language: nil, fileExtension: "srt")
                XCTFail("\(data.count) bytes were read")
            } catch {}
        }
    }

    func testOpenSubtitlesTakesRegionalFiles() throws {
        for encoding in [Self.regional(.GB_18030_2000), .utf8] {
            let data = try XCTUnwrap(Self.subRip(Self.simplified).data(using: encoding))
            XCTAssertTrue(OpenSubtitlesClient.isSubtitle(data))
            XCTAssertTrue(OpenSubtitlesClient.isReadable(data))
        }
        let page = try XCTUnwrap("<html>Café --></html>".data(using: .windowsCP1252))
        XCTAssertFalse(OpenSubtitlesClient.isSubtitle(page))
    }

    /// Old Mac files end their lines with a carriage return alone.
    func testAFileWithOnlyCarriageReturns() async throws {
        let lines = Array(repeating: Self.simplified, count: 10).flatMap { $0 }
        let text = Self.subRip(lines).replacingOccurrences(of: "\n", with: "\r")
        let read = try await cues(try XCTUnwrap(text.data(using: Self.regional(.GB_18030_2000))))
        XCTAssertEqual(read, lines)
    }

    func testDamagedFilesInOtherEncodings() async throws {
        let files: [(lines: [String], encoding: String.Encoding, language: String)] = [
            (Self.traditional, Self.regional(.big5), "zh"),
            (["こんにちは、世界。", "行きましょう!", "ありがとう"], .shiftJIS, "ja"),
            (["안녕하세요, 세계.", "가자!", "고마워요"], Self.regional(.EUC_KR), "ko"),
        ]
        for file in files {
            let lines = Array(repeating: file.lines, count: 10).flatMap { $0 }
            var data = try XCTUnwrap(Self.subRip(lines).data(using: file.encoding))
            data.remove(at: try XCTUnwrap(data.lastIndex { $0 > 127 }))
            let read = try await cues(data, language: file.language)
            XCTAssertEqual(read.dropLast(), lines.dropLast(), file.language)
        }
    }

    /// A film's worth of lines, more than is looked at to tell the encoding,
    /// after credits in plain ASCII.
    func testLongFiles() async throws {
        let files: [(lines: [String], encoding: String.Encoding)] = [
            (Self.simplified, Self.regional(.GB_18030_2000)), (Self.traditional, Self.regional(.big5)),
            (["Où étais-tu ?", "Ça va !", "C’est déjà fini…"], .windowsCP1252),
        ]
        for file in files {
            let lines = Array(repeating: "Subtitles by Someone", count: 20)
                + Array(repeating: file.lines, count: 900).flatMap { $0 }
            let data = try XCTUnwrap(Self.subRip(lines).data(using: file.encoding))
            XCTAssertGreaterThan(data.count, 100_000)
            let read = try await cues(data)
            XCTAssertEqual(read.count, lines.count)
            XCTAssertEqual(read, lines)
        }
    }

    /// The ASCII of a styled line doesn't make a few words any clearer.
    func testAShortStyledScriptIsReadWithTheTracksLanguage() async throws {
        let files: [(lines: [String], encoding: String.Encoding, language: String)] = [
            (["안녕하세요", "가자!", "고마워요"], Self.regional(.EUC_KR), "kor"),
            (["שלום עולם.", "בוא נלך!", "תודה"], Self.regional(.windowsHebrew), "heb"),
            (["谢谢", "小心"], Self.regional(.GB_18030_2000), "chi"), (["謝謝", "小心"], Self.regional(.big5), "chi"),
        ]
        for file in files {
            let script = "[Script Info]\nScriptType: v4.00+\n[V4+ Styles]\nStyle: Default,Arial,20\n[Events]\n"
                + file.lines.map { "Dialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,{\\an2\\pos(960,980)}\($0)" }
                    .joined(separator: "\n")
            let data = try XCTUnwrap(script.data(using: file.encoding))
            guard case .ass(let text) = try await load(data, language: file.language, fileExtension: "ass") else {
                return XCTFail("not read as ASS")
            }
            XCTAssertEqual(text, script)
        }
    }

    func testARegionalASSScriptIsHandedOnAsText() async throws {
        let script = "[Script Info]\nScriptType: v4.00+\n[V4+ Styles]\nStyle: D,微软雅黑,20\n[Events]\n"
            + Self.simplified.map { "Dialogue: 0,0:00:01.00,0:00:02.00,D,,0,0,0,,\($0)" }.joined(separator: "\n")
        let data = try XCTUnwrap(script.data(using: Self.regional(.GB_18030_2000)))
        guard case .ass(let text) = try await load(data, language: nil, fileExtension: "ass") else {
            return XCTFail("not read as ASS")
        }
        XCTAssertEqual(text, script)
    }

    private static func regional(_ encoding: CFStringEncodings) -> String.Encoding {
        String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(encoding.rawValue)))
    }

    private static func subRip(_ lines: [String]) -> String {
        lines.enumerated().map { "\($0 + 1)\n00:\($0 / 60 + 10):\($0 % 60 + 10),000 --> 00:59:59,000\n\($1)\n" }
            .joined(separator: "\n")
    }

    private func cues(_ data: Data, language: String? = nil) async throws -> [String] {
        guard case .cues(let cues) = try await load(data, language: language, fileExtension: "srt") else { return [] }
        return cues.map { if case .text(let text) = $0.body { return text }; return "Non-text cue" }
    }

    private func load(_ data: Data, language: String?, fileExtension: String) async throws -> VividSubtitleLoader.Document {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("vivid-encoding-test-" + UUID().uuidString).appendingPathExtension(fileExtension)
        try data.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        return try await VividSubtitleLoader.load(ExternalSubtitleTrack(url: file, language: language))
    }
}
