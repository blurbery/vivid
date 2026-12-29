import Foundation

/// The text of a subtitle file: UTF-8, UTF-16 or, for the older files servers
/// pass on as they are, a regional encoding such as GBK, Big5, Shift JIS or
/// Windows-1252. Nothing in such a file names its encoding.
enum VividSubtitleText {
    /// Nil for a file that isn't text, or in an encoding that can't be told.
    static func decode(_ data: Data, language: String? = nil) -> String? {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            return String(data: data, encoding: .utf16)
        }
        // The timing of a SubRip, WebVTT or ASS file is the same bytes in
        // every encoding but UTF-16.
        let hasTiming = markers.contains { data.range(of: Data($0.utf8)) != nil }
        let unicode = String(data: data, encoding: .utf8)
        if hasTiming, let unicode { return unicode }
        if let encoding = unmarkedUTF16(data) { return String(data: data, encoding: encoding) }
        if let unicode { return unicode }

        // Without any timing, this is some other kind of file.
        guard hasTiming, !data.contains(0) else { return nil }
        let regional = regionalEncoding(data, language: language)
        if let text = slightlyDamagedUTF8(data, isEastAsian: regional.map { versions(of: $0) != nil } ?? false) {
            return text
        }
        guard let regional else { return nil }
        for encoding in (versions(of: regional) ?? []) + [regional] {
            // A character the encoding has no place for comes out as one of
            // Unicode's private ones: the fuller version may know it.
            if let text = String(data: data, encoding: encoding),
               !text.unicodeScalars.contains(where: { (0xE000...0xF8FF).contains($0.value) }) { return text }
        }
        // Characters that are damaged are dropped, and the rest is kept.
        return detect(data, [
            .suggestedEncodingsKey: [(versions(of: regional)?.last ?? regional).rawValue],
            .useOnlySuggestedEncodingsKey: true, .allowLossyKey: true,
        ])?.text
    }

    private static let markers = ["-->", "Dialogue:"]

    /// The byte order of UTF-16 without a byte-order mark, told by where its
    /// timing starts: on an even byte, or on an odd one after a zero.
    private static func unmarkedUTF16(_ data: Data) -> String.Encoding? {
        guard data.contains(0) else { return nil }
        for marker in markers {
            guard let bytes = marker.data(using: .utf16LittleEndian), let found = data.range(of: bytes) else { continue }
            return (found.lowerBound - data.startIndex).isMultiple(of: 2) ? .utf16LittleEndian : .utf16BigEndian
        }
        return nil
    }

    /// UTF-8 in which a few characters are damaged, with a mark in their
    /// place. Short Chinese words in GBK can look like it by chance, but only
    /// as two-byte characters, so a few of those don't outweigh an East Asian
    /// reading of the file.
    private static func slightlyDamagedUTF8(_ data: Data, isEastAsian: Bool) -> String? {
        let text = String(decoding: data, as: UTF8.self)
        var damaged = 0, twoByte = 0, longer = 0
        var letters: Set<Unicode.Scalar> = []
        for scalar in text.unicodeScalars where !scalar.isASCII {
            if scalar == "\u{FFFD}" {
                damaged += 1
            } else if scalar.value < 0x800 {
                twoByte += 1
                letters.insert(scalar)
            } else {
                longer += 1
            }
        }
        let intact = twoByte + longer
        // Repeating one such word doesn't make it likelier, so count letters.
        let isAlphabet = damaged * 40 <= intact && letters.count >= 5
        guard damaged * 3 <= intact, longer > twoByte || !isEastAsian || isAlphabet else { return nil }
        return text
    }

    /// As much of a file as is looked at to tell its encoding.
    private static let sampleBytes = 65_536

    /// Set before each line looked at, as in the file it's from: the detector
    /// tells a few words better among plain ASCII.
    private static let timing = Data("\n00:00:01,000 --> 00:00:02,000\n".utf8)

    private static func regionalEncoding(_ data: Data, language: String?) -> String.Encoding? {
        let language = SubtitleDisplayOrder.canonicalLanguageKey(language)
        let lines = regionalLines(data)
        // A few words can be read several ways, and then the track's language
        // helps. With more to go on it isn't needed, and may be wrong. English
        // says nothing: its own files hardly use a character outside ASCII.
        var options: [StringEncodingDetectionOptionsKey: Any] = [:]
        // Counted without ASCII, which is most of a styled ASS line.
        let isShort = lines.reduce(0) { $0 + $1.count { $0 > 0x7F } } < 150
        if isShort, let language, language != "en" { options[.likelyLanguageKey] = language }
        func encoding(of lines: [Data]) -> String.Encoding? {
            guard !lines.isEmpty else { return nil }
            return detect(Data(lines.map { timing + $0 }.joined()), options)?.encoding
        }
        // A short file is told best with its timing and all.
        let whole = data.count <= sampleBytes ? detect(data, options)?.encoding : encoding(of: lines)
        if let whole, versions(of: whole) != nil { return whole }
        // One damaged character rules out every East Asian encoding, and the
        // file then reads as nonsense in one that allows any bytes. GB18030
        // allows what the others do, so see what the lines it can read say.
        // A track labelled as one of those languages needs fewer of them, and
        // its label is worth following here, however long the file is.
        let intact = lines.filter { String(data: $0, encoding: gb18030) != nil }
        var enough = 8
        if let language, ["zh", "ja", "ko"].contains(language) {
            enough = 5
            options[.likelyLanguageKey] = language
        }
        if intact.count < lines.count, intact.count * 10 >= lines.count * enough,
           let encoding = encoding(of: intact), versions(of: encoding) != nil {
            return encoding
        }
        // Nothing fits when a damaged byte has no meaning in the right one, so
        // ask the half of the file without it.
        return whole ?? encoding(of: Array(lines.prefix(lines.count / 2)))
            ?? encoding(of: Array(lines.suffix(lines.count / 2)))
    }

    /// The first lines that aren't plain ASCII, which are the ones that tell
    /// encodings apart. No encoding here has a line break inside a character,
    /// or one of the first punctuation marks, where a line without end is cut.
    private static func regionalLines(_ data: Data) -> [Data] {
        var lines: [Data] = []
        var size = 0
        var start = data.startIndex
        var isRegional = false
        func end(at index: Data.Index) {
            if isRegional {
                lines.append(data[start..<index])
                size += index - start
            }
            isRegional = false
            start = index
        }
        for index in data.indices {
            let byte = data[index]
            if byte > 0x7F {
                isRegional = true
            } else if byte == 0x0A || byte == 0x0D || (byte < 0x30 && index - start > 1024) {
                end(at: index)
                if size > sampleBytes { return lines }
                start = index + 1
            } else if !isRegional, index - start > 1024 {
                start = index
            }
        }
        end(at: data.endIndex)
        return lines
    }

    private static let gb18030 = encoding(.GB_18030_2000)

    /// For an East Asian encoding, the versions of it to read a file in, the
    /// fullest last: a file in GBK or Hong Kong's Big5 is recognised as an
    /// older version, which has no place for some of its characters.
    private static func versions(of found: String.Encoding) -> [String.Encoding]? {
        let families: [(read: [CFStringEncodings], members: [CFStringEncodings])] = [
            ([.GB_18030_2000],
             [.GB_18030_2000, .GBK_95, .GB_2312_80, .EUC_CN, .dosChineseSimplif, .macChineseSimp]),
            ([.dosChineseTrad, .big5_HKSCS_1999], [.big5_HKSCS_1999, .big5, .big5_E, .dosChineseTrad, .macChineseTrad]),
            ([.dosJapanese], [.dosJapanese, .shiftJIS, .shiftJIS_X0213, .macJapanese]),
            ([.EUC_JP], [.EUC_JP]),
            ([.dosKorean], [.dosKorean, .EUC_KR, .macKorean]),
        ]
        return families.first { $0.members.contains { encoding($0) == found } }.map { $0.read.map(encoding) }
    }

    private static func encoding(_ encoding: CFStringEncodings) -> String.Encoding {
        String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(encoding.rawValue)))
    }

    private static func detect(
        _ data: Data, _ options: [StringEncodingDetectionOptionsKey: Any]
    ) -> (text: String, encoding: String.Encoding)? {
        var text: NSString?
        let options = options.merging([.allowLossyKey: false]) { given, _ in given }
        let found = NSString.stringEncoding(for: data, encodingOptions: options, convertedString: &text,
                                            usedLossyConversion: nil)
        let encoding = String.Encoding(rawValue: found)
        // Only asked about bytes that aren't UTF-8 as a whole.
        guard found != 0, encoding != .utf8, let text else { return nil }
        return (text as String, encoding)
    }
}
