import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Reading an XMLTV guide, and what a playlist does with one.
@MainActor
final class LiveExternalGuideTests: XCTestCase {
    private var folder: URL!
    /// 15 January 2027, 08:00 GMT.
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var now = LiveExternalGuideTests.now
    private var service: StandInXtream!
    private var guides: StandInGuides!
    private var saved: [LiveScope: Data] = [:]
    private var passwords: [String: String] = [:]
    private var isOn = true
    private let scope = LiveScope(server: "server-a", profile: "one")

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("LiveExternalGuideTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        service = StandInXtream()
        guides = StandInGuides(folder)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    // MARK: Times and text

    func testTimes() {
        func time(_ text: String) -> Int? { Array(text.utf8).withUnsafeBytes { XMLTVText.time($0) } }
        let expected = [
            "20270115080000 +0000": 1_800_000_000, "20270115190000 +1100": 1_800_000_000, "20270115043000 -0330": 1_800_000_000,
            "20270115080000": 1_800_000_000, "202701150800": 1_800_000_000, " 20270115090000 +01:00 ": 1_800_000_000, "20270115090000+0100": 1_800_000_000,
            "20270115080000 Z": 1_800_000_000, "20270115090000 CET": 1_800_000_000, "20270115090000 BST": 1_800_000_000, "19700101000000": 0,
            "20280229120000 +0000": 1_835_438_400, "20280301000000 +0000": 1_835_481_600,
        ]
        for (text, seconds) in expected { XCTAssertEqual(time(text), seconds, text) }
        for text in ["", "today", "2027011508", "20271315080000", "20270115250000", "20270115080000 XYZ", "20270115080000 +1", "1800000000"] {
            XCTAssertNil(time(text), text)
        }
    }

    private struct Found: Equatable {
        var channels: [String] = []
        var programmes: [String] = []
        var isGuide = false
        var isOpen = false
    }

    /// Reads `data` in pieces of `size`.
    private func scan(_ data: Data, pieces size: Int = .max, languages: [String] = ["en-AU"]) throws -> Found {
        var found = Found()
        var scanner = XMLTVScanner(languages: languages, channel: { found.channels.append(([$0] + $1).joined(separator: "|")) },
                                   wants: { id, _, _ in id != "unwanted" }, programme: { id, programme in
            let end = programme.end.map { String(($0 - 1_800_000_000) / 60) } ?? "?"
            found.programmes.append("\(id) \((programme.start - 1_800_000_000) / 60)-\(end) \(programme.title)|\(programme.overview ?? "")")
        })
        var rest = data[...]
        while !rest.isEmpty {
            try Data(rest.prefix(size)).withUnsafeBytes { try scanner.take($0) }
            rest = rest.dropFirst(size)
        }
        try scanner.finish()
        found.isGuide = scanner.isGuide
        found.isOpen = scanner.isOpen
        return found
    }

    /// Everything a real guide has in it, the same however it's cut up on the
    /// way in.
    func testAGuideReadInAnyPieces() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?><!DOCTYPE tv SYSTEM "xmltv.dtd">
        <!-- <channel id="hidden"><display-name>No</display-name></channel> -->
        <tv generator-info-name="a > b">
        <channel id="one.uk"><display-name lang="en">BBC &amp; One</display-name><display-name>1</display-name><icon src="x"/></channel>
        <channel id='two'>
          <display-name><![CDATA[Two & <Half>]]></display-name></channel>
        <channel id="empty"/>
        <programme start="20270115080000 +0000" stop="20270115090000 +0000" channel="one.uk">
          <title lang="de">Die Nachrichten</title><title lang="en">The  News &#8211; at &quot;Eight&quot;</title>
          <desc lang="en">Tom &amp;amp; Jerry &unknown; R&B &#x1F600;</desc><category>News</category></programme>
        <programme channel='two' stop='20270115200000 +1100' start='20270115190000 +1100'><title>港の朝</title><desc></desc></programme>
        <programme start="20270115090000 +0000" channel="one.uk"><title><![CDATA[A <b> & ]]>C</title></programme>
        <programme start="20270115090000 +0000" stop="20270115100000 +0000" channel="unwanted"><title>No</title></programme>
        <programme start="20270115100000 +0000" stop="20270115090000 +0000" channel="one.uk"><title>Backwards</title></programme>
        <programme start="soon" channel="one.uk"><title>No time</title></programme>
        <programme start="20270115100000 +0000" stop="20270115110000 +0000" channel="one.uk"><title/></programme>
        <programme start="20270115100000 +0000" stop="20270115110000 +0000" channel="one.uk"/>
        </tv>
        """
        let whole = try scan(Data(xml.utf8))
        XCTAssertEqual(whole.channels, ["one.uk|BBC & One|1", "two|Two & <Half>", "empty"])
        XCTAssertEqual(whole.programmes, ["one.uk 0-60 The News – at \"Eight\"|Tom &amp; Jerry &unknown; R&B 😀", "two 0-60 港の朝|", "one.uk 60-? A <b> & C|"])
        XCTAssertTrue(whole.isGuide && !whole.isOpen)
        for size in [1, 2, 3, 7, 16, 61, 200, 997] { XCTAssertEqual(try scan(Data(xml.utf8), pieces: size), whole, "\(size)") }
        // In German, then in a language it doesn't have, where the first is
        // the channel's own.
        for languages in [["de"], ["ja", "nl"]] {
            XCTAssertTrue(try scan(Data(xml.utf8), languages: languages).programmes[0].hasPrefix("one.uk 0-60 Die Nachrichten|Tom"))
        }
    }

    func testDamageCostsOneProgramme() throws {
        func programme(_ hour: Int, _ inside: String, close: String = "</programme>") -> String {
            "<programme start=\"202701151\(hour)0000 +0000\" stop=\"202701151\(hour)3000 +0000\" channel=\"a\">\(inside)\(close)\n"
        }
        var data = Data("<tv>".utf8)
        data.append(Data(programme(0, "<title>Fish & Chips < Dinner</title>").utf8))
        data.append(Data(programme(1, "<title>No end</title><desc>Lost", close: "").utf8))
        data.append(Data([0, 0xFF, 0xFE, 0x3C, 0x3C, 0x26]))
        data.append(Data(" \" ' <title <programme start=\"2027".utf8))
        data.append(Data(programme(2, "<title>After the rubbish</title>").utf8))
        data.append(Data(programme(3, "<title>Whole</title>").utf8))
        data.append(Data("<programme start=\"20270115140000 +0000\" stop=\"20270115143000 +0000\" channel=\"a\"><title>Cut sho".utf8))
        let found = try scan(data)
        XCTAssertEqual(found.programmes.map { $0.split(separator: " ", maxSplits: 2)[2].split(separator: "|")[0] }.last, "Whole")
        XCTAssertTrue(found.programmes[0].contains("Fish & Chips"))
        XCTAssertTrue(found.programmes[1].contains("No end"))
        XCTAssertTrue(found.isOpen, "It says it was cut short")
        for size in [1, 5, 64] { XCTAssertEqual(try scan(data, pieces: size), found) }

        // An old encoding, and one that isn't text at all.
        var latin = Data("<?xml version=\"1.0\" encoding=\"ISO-8859-1\"?><tv><channel id=\"a\"><display-name>Caf".utf8)
        latin.append(0xE9)
        latin.append(Data("</display-name></channel></tv>".utf8))
        XCTAssertEqual(try scan(latin).channels, ["a|Café"])
        // Its declaration can come a few bytes at a time, cut anywhere.
        for size in [1, 7, 30, 41] { XCTAssertEqual(try scan(latin, pieces: size).channels, ["a|Café"], "\(size)") }
        XCTAssertFalse(try scan(Data((0..<5000).map { UInt8(truncatingIfNeeded: $0 &* 31) })).isGuide)
    }

    // MARK: Packing

    private func gzip(_ data: Data, name: Bool = false) throws -> Data {
        var packed = Data([0x1F, 0x8B, 8, name ? 8 : 0, 0, 0, 0, 0, 0, 3])
        if name { packed.append(Data("guide.xml\0".utf8)) }
        packed.append(try (data as NSData).compressed(using: .zlib) as Data)
        var check: UInt32 = ~0
        for byte in data {
            check ^= UInt32(byte)
            for _ in 0..<8 { check = check >> 1 ^ (check & 1 == 1 ? 0xEDB8_8320 : 0) }
        }
        return packed + [~check, UInt32(data.count)].map { withUnsafeBytes(of: $0.littleEndian) { Data($0) } }.joined()
    }

    private func unpacked(_ data: Data, limit: Int = .max) throws -> (Data, Bool) {
        var out = Data(), rest = data[...]
        let isWhole = try XMLTVFile.read(limit: limit, piece: {
            defer { rest = rest.dropFirst(50_000) }
            return Data(rest.prefix(50_000))
        }, { out.append(contentsOf: $0) })
        return (out, isWhole)
    }

    func testEveryPacking() throws {
        var random = SystemRandomNumberGenerator()
        let data = Data((0..<400_000).map { $0 % 3 == 0 ? UInt8.random(in: 0...255, using: &random) : UInt8($0 % 90) })
        let xz = try (data as NSData).compressed(using: .lzma) as Data
        for packed in [data, try gzip(data), try gzip(data, name: true), xz] {
            let (out, isWhole) = try unpacked(packed)
            XCTAssertTrue(out == data && isWhole)
        }
        // Parts one after another, as split guides are joined.
        for packed in [try gzip(data) + gzip(data, name: true), xz + xz, try gzip(data) + gzip(data) + Data(count: 700)] {
            let (out, isWhole) = try unpacked(packed)
            XCTAssertTrue(out == data + data && isWhole)
        }
        // Cut short, it gives what it can and says so.
        for packed in [try gzip(data), xz] {
            let (out, isWhole) = try unpacked(packed.prefix(packed.count / 2))
            XCTAssertFalse(isWhole)
            XCTAssertTrue(!out.isEmpty && data.starts(with: out))
        }
        // One byte wrong is noticed.
        var wrong = try gzip(data)
        wrong[wrong.count / 2] ^= 0x10
        XCTAssertFalse(try unpacked(wrong).1)
        XCTAssertThrowsError(try unpacked(Data([0x50, 0x4B, 3, 4]) + data)) { XCTAssertEqual($0 as? XMLTVFile.Failure, .unsupported) }
        XCTAssertThrowsError(try unpacked(try gzip(Data(count: 2_000_000)), limit: 1_000_000)) { XCTAssertEqual($0 as? XMLTVFile.Failure, .tooLarge) }
    }

    // MARK: Matching and keeping

    private func contents(_ channels: [(Int, String, String?)]) -> LivePlaylistContents {
        LivePlaylistContents(groups: [], channels: channels.map { XtreamChannel(id: $0.0, name: $0.1, groupID: nil, logoURL: nil, hasGuide: $0.2 != nil, guideID: $0.2) },
                             playlistID: "p", login: .init(server: URL(string: "http://tv.example")!, username: "a", password: "b"), readAt: now)
    }

    private struct Entry {
        var channel: String
        /// Minutes from now.
        var start: Int
        var end: Int?
        var title: String
    }

    private static func guide(_ channels: [(String, [String])], _ entries: [Entry], close: String = "</tv>", late: Bool = false) -> Data {
        func stamp(_ minutes: Int) -> String {
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.timeZone = TimeZone(secondsFromGMT: 3600)
            format.dateFormat = "yyyyMMddHHmmss Z"
            return format.string(from: now.addingTimeInterval(Double(minutes) * 60))
        }
        let names = channels.map { "<channel id=\"\($0.0)\">" + $0.1.map { "<display-name>\($0)</display-name>" }.joined() + "</channel>" }.joined()
        let programmes = entries.map { entry in
            "<programme start=\"\(stamp(entry.start))\"" + (entry.end.map { " stop=\"\(stamp($0))\"" } ?? "") + " channel=\"\(entry.channel)\"><title>\(entry.title)</title></programme>"
        }.joined()
        return Data(("<tv>" + (late ? programmes + names : names + programmes) + close).utf8)
    }

    /// A guide on the disk, and which of its channels each of a list's is.
    private struct Kept {
        let file: LiveGuideFile
        let map: LiveGuideMap

        func listings(_ stream: Int) -> [XtreamListing] { map.slots[stream].map(file.listings) ?? [] }
    }

    private func read(_ data: Data, _ contents: LivePlaylistContents, old: LiveGuideFile? = nil) throws -> (LiveExternalGuideSummary, Kept) {
        let file = folder.appendingPathComponent(UUID().uuidString), result = folder.appendingPathComponent(UUID().uuidString)
        try data.write(to: file)
        let matcher = LiveGuideMatcher(contents)
        let guide = try LiveGuideReader.read(XMLTVIncoming(file), into: result, matcher: matcher, old: old, now: now, languages: ["en"])
        let map = guide.map(matcher)
        do {
            return (try LiveGuideReader.summary(of: guide, map, channelCount: matcher.channelCount, now: now), Kept(file: guide, map: map))
        } catch {
            // As the library does with one that's read and then no use.
            try? FileManager.default.removeItem(at: result)
            throw error
        }
    }

    /// The same whether it's unpacked or read where it lies.
    private func words(_ kept: Kept, _ stream: Int) -> [String] {
        func words(_ listings: [XtreamListing]) -> [String] {
            listings.map { "\(($0.start - 1_800_000_000) / 60)-\(($0.end - 1_800_000_000) / 60) \($0.title)" }
        }
        let all = words(kept.listings(stream))
        XCTAssertEqual(kept.map.slots[stream].map { words(kept.file.brief($0, from: 0)) } ?? [], all)
        return all
    }

    func testMatchingNeverGuesses() throws {
        let list = contents([
            (1, "HV| Sport One HD", "Sport.One"), (2, "Café Ciné", nil), (3, "Nova", nil), (4, "12", nil), (5, "News", "gone.id"),
            (6, "##### News #####", nil), (7, "CAFE  CINE", nil), (8, "Sport", nil), (9, "Tied", nil),
        ])
        let guides = [("sport.one ", ["Something else"]), ("cafe", ["cafecine"]), ("nova.cz", ["Nova"]), ("nova.gr", ["NOVA"]), ("x", ["12", "Ex"]),
                      ("news.uk", ["news"]), ("sport.uk", ["Sport HD"]), ("tied.old", ["Tied"]), ("tied.new", ["Tied"])]
        let entries = guides.filter { $0.0 != "tied.old" }.map { Entry(channel: $0.0, start: 0, end: 60, title: "On \($0.0)") }
        for late in [false, true] {
            let (summary, file) = try read(Self.guide(guides, entries, late: late), list)
            XCTAssertEqual(words(file, 1), ["0-60 On sport.one"], "By ID, whatever it's called")
            XCTAssertEqual(words(file, 2), ["0-60 On cafe"])
            XCTAssertEqual(words(file, 7), ["0-60 On cafe"])
            XCTAssertEqual(words(file, 3), [], "Two countries have one")
            XCTAssertEqual(words(file, 4), [], "A number says nothing")
            XCTAssertEqual(words(file, 5), ["0-60 On news.uk"], "Its own ID isn't in this guide, but its name is")
            XCTAssertEqual(words(file, 6), [])
            XCTAssertEqual(words(file, 8), [], "Close isn't enough")
            XCTAssertEqual(words(file, 9), ["0-60 On tied.new"], "Only one of the two has anything on")
            XCTAssertEqual(summary, LiveExternalGuideSummary(matched: 5, channelCount: 8, until: now.addingTimeInterval(3600)))
        }
    }

    func testWhatIsKept() throws {
        let list = contents([(1, "One", "one"), (2, "Two", "two")])
        let day = 24 * 60
        let entries = [
            Entry(channel: "one", start: -13 * 60, end: -12 * 60, title: "Long gone"), Entry(channel: "one", start: -90, end: -30, title: "Earlier"),
            Entry(channel: "one", start: 5 * day, end: 5 * day + 60, title: "Next week"), Entry(channel: "one", start: 0, end: 20 * day, title: "For ever"),
            // Out of order and with no ends.
            Entry(channel: "two", start: 60, title: "B"), Entry(channel: "two", start: 0, title: "A"), Entry(channel: "two", start: 90, title: "C"),
            Entry(channel: "two", start: 90 + 7 * 60, title: "After hours of nothing"),
        ]
        // Without ends, up to where what's kept stops: the next one's start
        // ends the last.
        let hourly = (70..<75).map { Entry(channel: "two", start: $0 * 60, title: "Hour \($0)") }
        XCTAssertEqual(try read(Self.guide([], hourly), list).1.listings(2).map(\.title), ["Hour 70", "Hour 71"])
        let (summary, file) = try read(Self.guide([], entries), list)
        XCTAssertEqual(words(file, 1), ["-90--30 Earlier"])
        XCTAssertEqual(words(file, 2), ["0-60 A", "60-90 B"])
        XCTAssertEqual(summary.matched, 1, "The first has nothing from now on")

        func files() -> Set<String> { Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []) }
        func problem(_ data: Data, line: UInt = #line) -> LiveExternalGuideProblem? {
            let before = files()
            // One that's no use leaves nothing behind: neither what was made
            // of it nor the guide itself.
            defer { XCTAssertEqual(files(), before, line: line) }
            do { _ = try read(data, list) } catch { return error as? LiveExternalGuideProblem }
            return nil
        }
        XCTAssertEqual(problem(Self.guide([("z", ["Zed"])], [Entry(channel: "z", start: 0, end: 60, title: "Z")])), .noMatches)
        XCTAssertEqual(problem(Self.guide([], [Entry(channel: "one", start: -9 * day, end: -9 * day + 60, title: "Old")])), .outOfDate)
        XCTAssertEqual(problem(Self.guide([], [Entry(channel: "one", start: -90, end: -30, title: "Earlier")])), .outOfDate)
        XCTAssertEqual(problem(Data("<html><title>Sign in</title></html>".utf8)), .notAGuide)
        XCTAssertEqual(problem(Data()), .notAGuide)
        XCTAssertEqual(problem(Data([0x50, 0x4B, 3, 4, 0, 0])), .unsupported)

        // One programme with no end and nothing after it is never shown, so a
        // channel with only that has nothing on.
        let alone = Entry(channel: "one", start: 60, title: "Alone")
        XCTAssertEqual(problem(Self.guide([], [alone])), .outOfDate)
        let (other, both) = try read(Self.guide([], [alone, Entry(channel: "two", start: 0, end: 60, title: "On")]), list)
        XCTAssertEqual(words(both, 1), [])
        XCTAssertEqual(other, LiveExternalGuideSummary(matched: 1, channelCount: 2, until: now.addingTimeInterval(3600)))
    }

    /// What's kept on disk can be damaged, and its last words can then say
    /// anything. That's no guide, and finding out mustn't crash.
    func testADamagedFileIsNoGuide() throws {
        let url = folder.appendingPathComponent("damaged")
        // The mark of a guide's file, after places and counts no file holds.
        let sets: [[UInt64]] = [
            [0, 0, UInt64(Int.max / 2), 0, UInt64(Int.max), 0, 1 << 62, 0, UInt64(Int.max / 8), 0, 1 << 40, 0, 0],
            [0, 0, UInt64.max, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0], [UInt64(Int.max), UInt64(Int.max), 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0, 0, 0, 64, 6, 0, 0, 0, 0],
        ]
        for words in sets {
            var data = Data(count: 64)
            for word in words + [0x3276_7464_6976_6976] { withUnsafeBytes(of: word.littleEndian) { data.append(contentsOf: $0) } }
            try data.write(to: url)
            XCTAssertNil(LiveGuideFile(url), "\(words)")
        }
        // One whose last words are sound, with a channel whose piece is said
        // to be somewhere no file reaches: the channel has nothing on.
        var odd = Data()
        for word in [UInt64(Int.max), UInt64(Int.max), 7, 1 << 32, 0, 0] { withUnsafeBytes(of: word.littleEndian) { odd.append(contentsOf: $0) } }
        for word in [0, 16, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x3276_7464_6976_6976] as [UInt64] { withUnsafeBytes(of: word.littleEndian) { odd.append(contentsOf: $0) } }
        try odd.write(to: url)
        let file = try XCTUnwrap(LiveGuideFile(url))
        XCTAssertEqual(file.channelCount, 1)
        XCTAssertEqual(file.listings(0), [])
        XCTAssertEqual(file.brief(0, from: 0), [])

        // The same with nothing in it is one, so it's the counts that were refused.
        var empty = Data(count: 64)
        for word in [UInt64](repeating: 0, count: 13) + [0x3276_7464_6976_6976] { withUnsafeBytes(of: word.littleEndian) { empty.append(contentsOf: $0) } }
        try empty.write(to: url)
        XCTAssertNotNil(LiveGuideFile(url))
    }

    /// A guide that stops part-way is used for what it has, with the last
    /// one's for the rest.
    func testACutGuideKeepsWhatWasKnown() throws {
        let list = contents([(1, "One", "one"), (2, "Two", "two")])
        let (_, kept) = try read(Self.guide([], [Entry(channel: "one", start: 0, end: 60, title: "Old 1"), Entry(channel: "two", start: 0, end: 60, title: "Old 2")]), list)
        let old = kept.file
        let cut = Self.guide([], [Entry(channel: "one", start: 0, end: 60, title: "New 1")], close: "<programme start=\"2027")
        let (summary, file) = try read(cut, list, old: old)
        XCTAssertTrue(summary.isPartial)
        XCTAssertEqual(summary.matched, 2)
        XCTAssertEqual(words(file, 1), ["0-60 New 1"])
        XCTAssertEqual(words(file, 2), ["0-60 Old 2"])
        // A whole one that leaves a channel out means it.
        let whole = Self.guide([], [Entry(channel: "one", start: 0, end: 60, title: "New 1")])
        XCTAssertEqual(words(try read(whole, list, old: old).1, 2), [])
    }

    /// Enough that it's written out in several goes, in time order so every
    /// channel is spread over all of them.
    func testAChannelInManyPieces() throws {
        let list = contents((1...300).map { ($0, "C\($0)", "c\($0)") })
        let long = String(repeating: "word ", count: 60)
        var data = Data("<tv>".utf8)
        for slot in 0..<96 {
            let start = XMLTVStamp.text(1_800_000_000 + slot * 1800), end = XMLTVStamp.text(1_800_000_000 + slot * 1800 + 1800)
            data.append(Data((1...300).map { "<programme start=\"\(start)\" stop=\"\(end)\" channel=\"c\($0)\"><title>\($0) at \(slot)</title><desc>\(long)</desc></programme>" }.joined().utf8))
        }
        let (summary, file) = try read(data + Data("</tv>".utf8), list)
        XCTAssertEqual(summary.matched, 300)
        XCTAssertEqual(file.file.programmeCount, 300 * 96)
        XCTAssertEqual(file.listings(7).map(\.title), (0..<96).map { "7 at \($0)" })
        XCTAssertEqual(file.listings(7).first?.overview, long.trimmingCharacters(in: .whitespaces))
        let slot = try XCTUnwrap(file.map.slots[7])
        XCTAssertEqual(file.file.brief(slot, from: 1_800_000_000 + 10 * 3600).first?.title, "7 at 20", "Only from the moment asked for")
        // One that's cut short on the disk isn't opened.
        let copy = folder.appendingPathComponent("copy")
        let whole = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).compactMap { url in
            LiveGuideFile(url).map { _ in url }
        }.first)
        try Data(contentsOf: whole).dropLast(40).write(to: copy)
        XCTAssertNil(LiveGuideFile(copy))
    }

    /// Another list gets the guide that's here at once, and says when only the
    /// whole guide could have more for it.
    func testANewListGetsTheGuideThatIsHere() throws {
        let guide = Self.guide([("one", ["One"]), ("two", ["Two"]), ("three", ["Three"]), ("quiet", ["Quiet"])],
                               ["one", "two", "three"].map { Entry(channel: $0, start: 0, end: 60, title: "On \($0)") })
        let (_, kept) = try read(guide, contents([(1, "One", "one"), (2, "Two", nil), (3, "Quiet", nil)]))
        // Renamed, moved to another ID, and joined by another of the first.
        var map = kept.file.map(LiveGuideMatcher(contents([(9, "EVENT 20:00", "one"), (8, "One HD", "ONE"), (7, "two", nil), (3, "Quiet", nil)])))
        XCTAssertFalse(map.needsReading)
        XCTAssertEqual(Set(map.slots.keys), [9, 8, 7])
        // "Three" was in the guide, but nobody had it.
        for channel in [(4, "Third", "three"), (4, "Three", nil)] as [(Int, String, String?)] {
            map = kept.file.map(LiveGuideMatcher(contents([channel])))
            XCTAssertTrue(map.needsReading)
        }
        XCTAssertFalse(kept.file.map(LiveGuideMatcher(contents([(5, "Nowhere", "none")]))).needsReading)
    }

    // MARK: Filling the gaps

    func testThePlaylistsOwnGuideComesFirst() {
        func listing(_ start: Int, _ end: Int, _ title: String) -> XtreamListing {
            XtreamListing(start: start * 60, end: end * 60, title: title, overview: nil)
        }
        func filled(_ own: [XtreamListing], _ external: [XtreamListing]) -> [String] {
            LivePlaylistTimeline.filled(own, with: external).map { "\($0.start / 60)-\($0.end / 60) \($0.title)" }
        }
        let own = [listing(60, 120, "A"), listing(180, 240, "B")]
        XCTAssertEqual(filled(own, []), ["60-120 A", "180-240 B"])
        XCTAssertEqual(filled([], [listing(0, 30, "x"), listing(30, 60, "y")]), ["0-30 x", "30-60 y"])
        XCTAssertEqual(filled(own, [listing(0, 60, "x"), listing(60, 120, "no"), listing(120, 180, "y"), listing(200, 260, "no"), listing(260, 300, "z")]),
                       ["0-60 x", "60-120 A", "120-180 y", "180-240 B", "260-300 z"])
        // Cut to what's free, unless that's less than half of it.
        XCTAssertEqual(filled(own, [listing(30, 80, "x"), listing(110, 170, "y"), listing(230, 300, "z")]),
                       ["30-60 x", "60-120 A", "120-170 y", "180-240 B", "240-300 z"])
        XCTAssertEqual(filled([listing(60, 120, "A"), listing(135, 240, "B")], [listing(30, 230, "Film")]), ["60-120 A", "135-240 B"])
        // Longer than a gap on both sides of one of the playlist's.
        XCTAssertEqual(filled([listing(100, 110, "A")], [listing(0, 150, "x")]), ["0-100 x", "100-110 A"])
    }

    // MARK: Lists

    /// Lists and favourites saved before guide IDs and catch-up were kept.
    func testListsFromBeforeStillOpen() throws {
        let before = #"{"readAt":0,"groupIDs":["1"],"groupNames":["G"],"ids":[7,8],"names":["Seven","Eight"],"groups":[0,-1],"logos":["",""],"guideless":[8]}"#
        let saved = try JSONDecoder().decode(LivePlaylistContents.Saved.self, from: Data(before.utf8))
        let list = try XCTUnwrap(LivePlaylistContents(saved, playlistID: "p"))
        XCTAssertEqual(list.channels.map(\.name), ["Seven", "Eight"])
        XCTAssertNil(list.guideIDs)
        XCTAssertNil(list.channels[0].catchUpDays)
        XCTAssertNoThrow(try JSONDecoder().decode(LiveBroadcast.self, from: Data(#"{"playlistID":"p","streamID":7,"name":"Seven"}"#.utf8)))

        let json = #"[{"stream_id":1,"name":"A","epg_channel_id":"a.uk","tv_archive":1,"tv_archive_duration":"7"},{"stream_id":2,"name":"B","tv_archive":"1"},{"stream_id":3,"name":"C","epg_channel_id":" ","tv_archive":0,"tv_archive_duration":3}]"#
        let channels = try XtreamReply.list(XtreamChannel.self, Data(json.utf8))
        XCTAssertEqual(channels.map(\.catchUpDays), [7, 0, nil])
        XCTAssertEqual(channels.map(\.guideID), ["a.uk", nil, nil])
        XCTAssertEqual(channels.map(\.hasGuide), [true, true, false])
        let now = LivePlaylistContents(groups: [], channels: channels, playlistID: "p", login: .init(server: URL(string: "http://a")!, username: "a", password: "b"), readAt: now)
        let back = try XCTUnwrap(LivePlaylistContents(LiveDiskCache.unpack(LivePlaylistContents.Saved.self, LiveDiskCache.pack(now.saved)), playlistID: "p"))
        XCTAssertEqual(back.channels, now.channels)
        XCTAssertEqual(back.channels.map(\.catchUpDays), [7, 0, nil])
        XCTAssertEqual(back.guideIDs, [1: "a.uk"])
    }

    func testAddressesForAGuide() {
        for address in ["https://epg.example/guide.xml.gz", "epg.example/a", " http://epg.example/xmltv.php?username=a&password=b ", "http://a:b@epg.example/x"] {
            XCTAssertNotNil(XMLTVAddress.url(address), address)
        }
        XCTAssertEqual(XMLTVAddress.url("epg.example/a")?.scheme, "https")
        for address in ["", "ftp://epg.example/a", "file:///etc/hosts", "http://tv.example/get.php?username=a&password=b", "http://tv.example/player_api.php?action=get_vod_streams",
                        "http://tv.example/movie/a/b/1.mp4", "http://tv.example/series/a/b/1.mp4", "https://tv.example/lists/uk.m3u", "tv.example/list.M3U8?token=a"] {
            XCTAssertNil(XMLTVAddress.url(address), address)
        }
    }

    // MARK: In the store

    private static let address = "http://epg.example/guide.xml?key=tide-guide-4417"

    private var environment: LivePlaylistEnvironment {
        LivePlaylistEnvironment(
            scope: { [scope] in scope }, isOn: { [weak self] in self?.isOn ?? false }, now: { [weak self] in self?.now ?? Date() },
            client: service.client, disk: LivePlaylistDiskCache(folder: folder.appendingPathComponent("lists")),
            load: { [weak self] in self?.saved[$0] }, save: { [weak self] in self?.saved[$1] = $0 }, password: { [weak self] in self?.passwords[$0] },
            savePassword: { [weak self] password, id in
                self?.passwords[id] = password
                return self != nil
            },
            removePassword: { [weak self] in self?.passwords[$0] = nil }, guides: guides.downloader, guidePatience: .milliseconds(50)
        )
    }

    private func wait(_ what: String, for condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Still waiting for \(what)", file: file, line: line)
    }

    /// "Harbour One" by its ID and "Lantern" by its name.
    private static func usual(_ word: String = "Paper Moon") -> Data {
        guide([("one", ["Another name"]), ("l.uk", ["LANTERN"])], ["one", "l.uk"].flatMap { id in
            (-2..<20).map { Entry(channel: id, start: $0 * 60, end: $0 * 60 + 60, title: "\(word) \($0)") }
        })
    }

    private func added() async throws -> (LivePlaylistStore, String) {
        let store = LivePlaylistStore(environment: environment)
        let id = try await store.add(.init(address: "http://tv.example", username: "harbour", password: "tide-4417")).id
        try await wait("its own guide") { store.refreshState(of: id)?.running == nil }
        guides.answer = Self.usual()
        try await store.addExternalGuide(Self.address, to: id)
        return (store, id)
    }

    private func titles(_ store: LivePlaylistStore, _ playlistID: String, _ stream: Int, hours: Double = 5) -> [String] {
        let list = store.guide.programmes("broadcast.\(playlistID).\(stream)", from: now, to: now.addingTimeInterval(hours * 3600))
        for (one, next) in zip(list, list.dropFirst()) { XCTAssertEqual(one.end, next.start) }
        return list.map { $0.isFiller ? "·" : $0.title.title }
    }

    func testAnAddressWithoutASchemeIsTriedAsBoth() async throws {
        let store = LivePlaylistStore(environment: environment)
        let id = try await store.add(.init(address: "http://tv.example", username: "harbour", password: "tide-4417")).id
        guides.answer = Self.usual()
        guides.next = .problem(.unreachable)
        _ = try await store.checkExternalGuide(" epg.example/guide.xml ", for: id)
        XCTAssertEqual(guides.asked.map(\.absoluteString), ["https://epg.example/guide.xml", "http://epg.example/guide.xml"])
        try await store.addExternalGuide(" epg.example/guide.xml ", to: id)
        XCTAssertEqual(guides.asked.count, 2, "What the check read is used")
        XCTAssertEqual(passwords[id + ".guide"], "http://epg.example/guide.xml", "The one that answered is kept")

        guides.next = .problem(.refused)
        do {
            _ = try await store.checkExternalGuide("other.example/guide.xml", for: id)
            XCTFail("It was refused")
        } catch {
            XCTAssertEqual(error as? LiveExternalGuideProblem, .refused)
        }
        XCTAssertEqual(guides.asked.last?.absoluteString, "https://other.example/guide.xml", "A login that's refused isn't sent again in the clear")

        guides.next = .problem(.untrusted)
        do {
            _ = try await store.checkExternalGuide("third.example/guide.xml", for: id)
            XCTFail("Its certificate isn't trusted")
        } catch {
            XCTAssertEqual(error as? LiveExternalGuideProblem, .untrusted)
        }
        XCTAssertEqual(guides.asked.last?.absoluteString, "https://third.example/guide.xml", "Nor is one after a certificate that isn't trusted")
    }

    func testAddingOneFillsTheGuide() async throws {
        let store = LivePlaylistStore(environment: environment)
        let id = try await store.add(.init(address: "http://tv.example", username: "harbour", password: "tide-4417")).id
        XCTAssertNil(store.externalGuide(of: id))
        store.guide.show([1, 4, 5].map { "broadcast.\(id).\($0)" })
        try await wait("the playlist's own guide") { self.titles(store, id, 1).first == "Tides Tonight" }
        XCTAssertEqual(titles(store, id, 1), ["Tides Tonight", "·", "·", "·"])
        XCTAssertTrue(guides.asked.isEmpty, "It's never read unless it's added")

        guides.answer = Self.usual()
        let summary = try await store.checkExternalGuide(Self.address, for: id)
        XCTAssertEqual(summary, LiveExternalGuideSummary(matched: 2, channelCount: 6, until: now.addingTimeInterval(20 * 3600)))
        XCTAssertNil(store.externalGuide(of: id))
        XCTAssertNil(passwords[id + ".guide"])
        let kept = try await store.addExternalGuide(Self.address, to: id)
        XCTAssertEqual(kept, summary)
        XCTAssertEqual(guides.asked.map(\.absoluteString), [Self.address], "What the check read is used")
        XCTAssertEqual(store.externalGuide(of: id), LiveExternalGuide(summary: summary, readAt: now, isRefreshing: false, problem: nil))

        try await wait("the external guide") { self.titles(store, id, 4).first == "Paper Moon 0" }
        // Its own programme runs until 10:30, and half of the next hour's is
        // free after that.
        XCTAssertEqual(titles(store, id, 1), ["Tides Tonight", "Paper Moon 2", "Paper Moon 3", "Paper Moon 4"])
        // Opened again from what was kept.
        let again = LivePlaylistStore(environment: environment)
        again.choose(.playlist(id: id))
        again.guide.show(["broadcast.\(id).4"])
        try await wait("the kept guide") { self.titles(again, id, 4).first == "Paper Moon 0" }
        XCTAssertEqual(guides.asked.count, 1)

        XCTAssertTrue(FileManager.default.fileExists(atPath: guideFile(id).path), "What's about to go is there")
        store.removeExternalGuide(from: id)
        try await wait("it to go") { self.titles(store, id, 4).first == "·" }
        XCTAssertNil(store.externalGuide(of: id))
        XCTAssertNil(passwords[id + ".guide"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: guideFile(id).path))
        store.guide.stop()
        again.guide.stop()
    }

    /// Where the playlist's external guide is kept, as the store has it.
    private func guideFile(_ id: String) -> URL { environment.disk.guideFile(id, scope, .external) }

    /// Every file kept for the playlists, whatever it's called.
    private func keptFiles() -> [URL] {
        let lists = folder.appendingPathComponent("lists")
        return ((try? FileManager.default.subpathsOfDirectory(atPath: lists.path)) ?? []).map { lists.appendingPathComponent($0) }.filter {
            (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
    }

    func testRefreshing() async throws {
        let (store, id) = try await added()
        // A day on, it's read with the list, after the page has settled.
        now += 25 * 3600
        guides.answer = Self.usual("Umbrella")
        store.open(id)
        XCTAssertNotNil(store.refreshState(of: id)?.running)
        XCTAssertEqual(guides.asked.count, 1)
        try await wait("the next reading") { self.guides.asked.count == 2 && store.externalGuide(of: id)?.isRefreshing == false }
        XCTAssertEqual(guides.automatic, [false, true])
        // All of it was over by then, which leaves what there was.
        XCTAssertEqual(store.externalGuide(of: id)?.problem, .outOfDate)
        XCTAssertEqual(store.externalGuide(of: id)?.readAt, Self.now)
        store.open(id)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(guides.asked.count, 2, "It isn't asked for at every look")

        now = Self.now + 3600
        await store.refreshGuide(id)
        try await wait("the one asked for") { self.guides.asked.count == 3 && store.externalGuide(of: id)?.isRefreshing == false }
        XCTAssertNil(store.externalGuide(of: id)?.problem)
        XCTAssertEqual(store.externalGuide(of: id)?.readAt, now)
        XCTAssertEqual(guides.automatic.last, false)
        // Another address that's cut short is judged by itself, without what
        // the first one had.
        guides.next = .data(Self.guide([], [Entry(channel: "one", start: 60, end: 120, title: "Other")], close: "<programme"))
        let other = try await store.checkExternalGuide("http://other.example/guide", for: id)
        XCTAssertTrue(other.isPartial)
        XCTAssertEqual(other.matched, 1)
        store.forgetExternalGuideCheck()

        store.guide.show(["broadcast.\(id).4"])
        try await wait("the new guide") { self.titles(store, id, 4).first == "Umbrella 1" }

        // Every way it can fail keeps it.
        for (answer, problem) in [(StandInGuides.Answer.problem(.unreachable), LiveExternalGuideProblem.unreachable), (.problem(.refused), .refused),
                                  (.data(Data("<html>".utf8)), .notAGuide)] {
            guides.next = answer
            let before = guides.asked.count
            await store.refreshGuide(id)
            try await wait("a failure") { self.guides.asked.count > before && store.externalGuide(of: id)?.isRefreshing == false }
            XCTAssertEqual(store.externalGuide(of: id)?.problem, problem)
            XCTAssertEqual(titles(store, id, 4).first, "Umbrella 1")
        }
        // Low Data Mode isn't a problem to show.
        guides.next = nil
        guides.answer = Self.usual("Umbrella")
        await store.refreshGuide(id)
        try await wait("a good one") { store.externalGuide(of: id)?.isRefreshing == false && store.externalGuide(of: id)?.problem == nil }
        guides.next = .later
        now += 25 * 3600
        store.open(id)
        try await wait("the metered one") { self.guides.next == nil && store.externalGuide(of: id)?.isRefreshing == false }
        XCTAssertNil(store.externalGuide(of: id)?.problem)

        // One that hasn't changed isn't sent again.
        now = Self.now + 3600
        guides.answer = Self.usual("Umbrella")
        guides.etag = "a"
        await refreshed(store, id)
        let sent = guides.sent
        now += 60
        await refreshed(store, id)
        XCTAssertEqual(guides.sent, sent)
        XCTAssertEqual(store.externalGuide(of: id)?.readAt, now)
        XCTAssertEqual(titles(store, id, 4).first, "Umbrella 1")
        guides.etag = "b"
        await refreshed(store, id)
        XCTAssertEqual(guides.sent, sent + 1)
        store.guide.stop()
    }

    private func refreshed(_ store: LivePlaylistStore, _ id: String) async { await store.refreshGuide(id) }

    /// The channels change and the guide doesn't: what it has for them is
    /// counted again, and it's as old as it was.
    func testAnotherListIsCountedAgain() async throws {
        let (store, id) = try await added()
        let before = try XCTUnwrap(store.externalGuide(of: id))
        XCTAssertGreaterThan(before.summary.matched, 0)
        service.channels = [["stream_id": 90, "name": "Nobody Knows It", "category_id": "2"], ["stream_id": 91, "name": "Nor This", "category_id": "2"]]
        now += 60
        await store.refresh(id)
        try await wait("the count") { store.externalGuide(of: id)?.summary.channelCount == 2 }
        let after = try XCTUnwrap(store.externalGuide(of: id))
        XCTAssertEqual(after.summary.matched, 0)
        XCTAssertNil(after.summary.until)
        XCTAssertEqual(after.readAt, before.readAt)
    }

    /// The service says its guide is the same one, and all of that is over:
    /// it's no more of a refresh than reading it again would have been.
    func testAnUnchangedGuideThatIsOverIsNotARefresh() async throws {
        let (store, id) = try await added()
        guides.etag = "a"
        now = Self.now + 3600
        await refreshed(store, id)
        XCTAssertNil(store.externalGuide(of: id)?.problem)
        XCTAssertEqual(store.externalGuide(of: id)?.readAt, now)
        let read = now, sent = guides.sent
        // It ran to 20 hours on.
        now = Self.now + 30 * 3600
        await refreshed(store, id)
        XCTAssertEqual(guides.sent, sent, "The service's word was taken, so it wasn't sent again")
        XCTAssertEqual(store.externalGuide(of: id)?.problem, .outOfDate)
        XCTAssertEqual(store.externalGuide(of: id)?.readAt, read)
        store.guide.stop()
    }

    /// The same when the channels were read again in between, which counts
    /// what the guide has for them.
    func testAnOverGuideCountedAgainIsStillNotARefresh() async throws {
        let (store, id) = try await added()
        guides.etag = "a"
        now = Self.now + 3600
        await refreshed(store, id)
        let read = now, until = try XCTUnwrap(store.externalGuide(of: id)?.summary.until)
        now = Self.now + 30 * 3600
        service.channels.reverse()
        await store.refresh(id)
        try await Task.sleep(for: .milliseconds(150))
        await refreshed(store, id)
        XCTAssertEqual(store.externalGuide(of: id)?.summary.until, until)
        XCTAssertEqual(store.externalGuide(of: id)?.problem, .outOfDate)
        XCTAssertEqual(store.externalGuide(of: id)?.readAt, read)
        // Nor when it has none of the channels there are now.
        now = Self.now + 2 * 3600
        service.channels = [["stream_id": 90, "name": "Nobody Knows It", "category_id": "2"]]
        await store.refresh(id)
        try await wait("the count") { store.externalGuide(of: id)?.summary.channelCount == 1 }
        await refreshed(store, id)
        XCTAssertEqual(store.externalGuide(of: id)?.problem, .noMatches)
        XCTAssertEqual(store.externalGuide(of: id)?.readAt, read)
        store.guide.stop()
    }

    /// What's kept ends three days on. The first programme after that ends
    /// the last one with no end of its own, however the guide arrives, and
    /// one that's days later isn't let in for it.
    func testOnlyAProgrammeThatFollowsEndsTheLastOne() throws {
        let near = Entry(channel: "one", start: 71 * 60, title: "Last"), next = Entry(channel: "one", start: 73 * 60, end: 74 * 60, title: "Next")
        let far = Entry(channel: "one", start: 7 * 24 * 60, end: 7 * 24 * 60 + 60, title: "Next Week")
        let on = Entry(channel: "two", start: 0, end: 60, title: "On")
        let list = contents([(1, "One", "one"), (2, "Two", "two")])
        // The one that ends it isn't kept, nor the day the guide lasts until.
        let last = [XtreamListing(start: Int(now.timeIntervalSince1970) + 71 * 3600, end: Int(now.timeIntervalSince1970) + 73 * 3600, title: "Last", overview: nil)]
        let (whole, file) = try read(Self.guide([], [near, next, on]), list)
        XCTAssertEqual(file.listings(1), last)
        XCTAssertEqual(whole.until, now.addingTimeInterval(73 * 3600))
        // Nor does it matter which of two is listed first.
        let later = Entry(channel: "one", start: 75 * 60, end: 76 * 60, title: "Later")
        for order in [[near, later, next, on], [near, next, later, on]] { XCTAssertEqual(try read(Self.guide([], order), list).1.listings(1), last) }
        let (summary, kept) = try read(Self.guide([], [Entry(channel: "one", start: 60, title: "Alone"), far, on]), list)
        XCTAssertEqual(kept.listings(1).map(\.title), [])
        XCTAssertEqual(summary.until, now.addingTimeInterval(3600))
        // Read 128 KB at a time, the cut falls in the middle of the one that
        // ends it.
        var data = Self.guide([], [near, next, on])
        let mark = try XCTUnwrap(data.range(of: Data("Next</title>".utf8))).lowerBound, tv = Data("<tv>".utf8).count
        data.insert(contentsOf: Data(("<!--" + String(repeating: "x", count: 128 * 1024 - mark - 7) + "-->").utf8), at: tv)
        XCTAssertEqual(data.range(of: Data("Next</title>".utf8))?.lowerBound, 128 * 1024)
        XCTAssertEqual(try read(data, list).1.listings(1), last)
    }

    /// Matching a guide to a list takes a moment, and the playlist can have
    /// another list by then, with other channels under the same numbers. What
    /// was matched to the older one is never shown in the newer one's place.
    func testAnOlderListNeverTakesANewerOnesGuide() async throws {
        let older = contents([(1, "One", "one"), (2, "Two", "two")]), newer = contents([(1, "Elsewhere", nil), (2, "One", "one")])
        let entries = [Entry(channel: "one", start: 0, end: 60, title: "On One"), Entry(channel: "two", start: 0, end: 60, title: "On Two")]
        // The guide as it's kept, with both channels' programmes in it.
        let kept = folder.appendingPathComponent("kept"), sent = folder.appendingPathComponent("sent"), matcher = LiveGuideMatcher(older)
        try Self.guide([], entries).write(to: sent)
        let file = try LiveGuideReader.read(XMLTVIncoming(sent), into: kept, matcher: matcher, now: now, languages: ["en"])
        let summary = try LiveGuideReader.summary(of: file, file.map(matcher), channelCount: matcher.channelCount, now: now)
        let record = LiveExternalGuideRecord(summary: summary, readAt: now)
        func library(opening guide: (@MainActor @Sendable () async -> XMLTVDelivery)? = nil,
                     showing list: @escaping @MainActor () -> LivePlaylistContents) -> LiveGuideLibrary {
            LiveGuideLibrary(source: .init(
                contents: { _ in list() }, list: { _ in list().id }, record: { _, kind in kind == .external ? record : nil }, setRecord: { _, _, _ in },
                open: { _, _ in guide.map { guide in { _, _ in await guide() } } }, openAddress: { _ in { .later } }, saveAddress: { _, _ in true },
                removeAddress: { _ in }, file: { _, _ in kept }, changed: {}, isOn: { true }, now: { [now] in now }))
        }
        func titles(_ library: LiveGuideLibrary, _ list: LivePlaylistContents) -> [String] {
            list.channels.map { library.brief($0, .external, from: now).first?.title ?? "·" }
        }

        // Matched to the list in use, then to the next one.
        var shown = older
        let first = library { shown }
        await first.open("p", older)
        XCTAssertEqual(titles(first, older), ["On One", "On Two"])
        shown = newer
        await first.listChanged("p", newer)
        XCTAssertEqual(titles(first, newer), ["·", "On One"])
        // The older list's matching ends last. It's too late to be used.
        await first.listChanged("p", older)
        XCTAssertEqual(titles(first, newer), ["·", "On One"])

        // Opened for a list that was replaced while it was being opened, it
        // comes up matched to the one there is now.
        let second = library { newer }
        await second.open("p", older)
        XCTAssertEqual(titles(second, newer), ["·", "On One"])

        // Read for a list that was replaced before the guide had arrived.
        shown = older
        try Self.guide([], entries).write(to: sent)
        let third = library(opening: {
            shown = newer
            return .guide(XMLTVIncoming(sent))
        }) { shown }
        let outcome = await third.refresh("p", .external, byHand: true)
        XCTAssertEqual(outcome, .done)
        XCTAssertEqual(titles(third, newer), ["·", "On One"])
    }

    /// What's kept of a guide stops three days after it was read. One that
    /// went on past that is read whole again before then, though the service
    /// only ever says it hasn't changed.
    func testAnUnchangedGuideDoesNotRunOut() async throws {
        let (store, id) = try await added()
        guides.answer = Self.guide([("one", []), ("l.uk", ["LANTERN"])], ["one", "l.uk"].flatMap { id in
            (-2..<168).map { Entry(channel: id, start: $0 * 60, end: $0 * 60 + 60, title: "Week \($0)") }
        })
        guides.etag = "week"
        await refreshed(store, id)
        XCTAssertEqual(store.externalGuide(of: id)?.summary.until, Self.now.addingTimeInterval(72 * 3600))
        let sent = guides.sent
        // With days of it in hand, the service's word is taken.
        now = Self.now + 10 * 3600
        await refreshed(store, id)
        XCTAssertEqual(guides.sent, sent)
        XCTAssertEqual(store.externalGuide(of: id)?.readAt, now)
        // Less than a day of it left, and the rest of the week still to read.
        now = Self.now + 50 * 3600
        await refreshed(store, id)
        XCTAssertEqual(guides.sent, sent + 1)
        XCTAssertNil(store.externalGuide(of: id)?.problem)
        XCTAssertEqual(store.externalGuide(of: id)?.summary.until, Self.now.addingTimeInterval(122 * 3600))
        store.guide.stop()
    }

    func testNothingIsReadWhileTheTabIsOff() async throws {
        let (store, id) = try await added()
        isOn = false
        now += 48 * 3600
        store.open(id)
        await store.refreshGuide(id)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(guides.asked.count, 1)

        // Turned off half-way through, a reading stops there.
        isOn = true
        guides.isHeld = true
        let refresh = Task { await store.refreshGuide(id) }
        try await wait("the refresh") { self.guides.running == 1 }
        isOn = false
        store.rest()
        try await wait("it to stop") { self.guides.running == 0 && store.externalGuide(of: id)?.isRefreshing == false }
        XCTAssertNil(store.externalGuide(of: id)?.problem)
        XCTAssertEqual(store.externalGuide(of: id)?.readAt, Self.now)
        await refresh.value
    }

    /// One at a time, and what the viewer is waiting for goes first.
    func testACheckGoesAheadOfARefresh() async throws {
        let (store, id) = try await added()
        guides.isHeld = true
        var refresh = Task { await store.refreshGuide(id) }
        try await wait("the refresh") { self.guides.running == 1 }
        let check = Task { try await store.checkExternalGuide("http://other.example/guide", for: id) }
        try await wait("the check") { self.guides.asked.count == 3 && self.guides.running == 1 }
        guides.isHeld = false
        let summary = try await check.value
        XCTAssertEqual(summary.matched, 2)
        try await wait("the refresh to have its turn") { self.guides.asked.count == 4 && store.externalGuide(of: id)?.isRefreshing == false }
        XCTAssertEqual(guides.asked.map { $0.host() ?? "" }, ["epg.example", "epg.example", "other.example", "epg.example"])
        XCTAssertEqual(guides.most, 1)
        XCTAssertEqual(passwords[id + ".guide"], Self.address)

        guides.isHeld = true
        // Given up on, it leaves nothing behind and changes nothing.
        let task = Task { try await store.checkExternalGuide("http://third.example/guide", for: id) }
        try await wait("the check") { self.guides.running == 1 }
        task.cancel()
        let result = await task.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(guides.leftover, [])
        XCTAssertNil(store.externalGuide(of: id)?.problem)

        // Taken away while it's being read, it doesn't come back.
        refresh = Task { await store.refreshGuide(id) }
        try await wait("the refresh") { self.guides.running == 1 }
        XCTAssertTrue(FileManager.default.fileExists(atPath: guideFile(id).path), "What's about to go is there")
        store.removeExternalGuide(from: id)
        try await wait("it to stop") { self.guides.running == 0 }
        await refresh.value
        XCTAssertNil(store.externalGuide(of: id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: guideFile(id).path))
    }

    /// The address is kept as a password is: in the Keychain and nowhere else.
    func testTheAddressIsKeptNowhereElse() async throws {
        let (store, id) = try await added()
        guides.next = .problem(.refused)
        await store.refreshGuide(id)
        try await wait("the refusal") { store.externalGuide(of: id)?.problem == .refused }
        XCTAssertEqual(passwords, [id: "tide-4417", id + ".guide": Self.address])
        var texts = [String(decoding: try XCTUnwrap(saved[scope]), as: UTF8.self), "\(UserDefaults.standard.dictionaryRepresentation())",
                     "\(String(describing: store.externalGuide(of: id)))"]
        let files = keptFiles()
        XCTAssertTrue(files.contains { $0.lastPathComponent == guideFile(id).lastPathComponent }, "The external guide's own file is among them")
        var lists = 0
        for file in files {
            let data = try Data(contentsOf: file)
            texts.append(String(decoding: data, as: UTF8.self))
            // The lists are kept packed, so nothing would be found in them.
            if let list = try? LiveDiskCache.unpack(LivePlaylistContents.Saved.self, data) {
                lists += 1
                texts.append(String(decoding: try JSONEncoder().encode(list), as: UTF8.self))
            }
        }
        XCTAssertGreaterThan(lists, 0)
        XCTAssertGreaterThan(texts.count, 3)
        for text in texts { XCTAssertFalse(text.contains("tide-") || text.contains("epg.example"), String(text.prefix(200))) }

        LivePlaylistStore.removeAll(server: scope.server, profile: scope.profile, environment: environment)
        XCTAssertEqual(passwords, [:])
        try await wait("the files to go") { self.keptFiles().isEmpty }
    }
}

private enum XMLTVStamp {
    static func text(_ seconds: Int) -> String {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withYear, .withMonth, .withDay, .withTime]
        return format.string(from: Date(timeIntervalSince1970: TimeInterval(seconds))).filter(\.isNumber) + " +0000"
    }
}

/// Hands over guides without a network, and keeps count.
final class StandInGuides: @unchecked Sendable {
    enum Answer { case data(Data), problem(LiveExternalGuideProblem), later }

    private let lock = NSLock()
    private let folder: URL
    private var addresses: [URL] = []
    private var kinds: [Bool] = []
    private var now = 0, highest = 0, handed = 0
    private var usual = Data(), tag: String?, pending: Answer?
    // Each is set by a test while whoever asked is looking at it from
    // somewhere else, so all of them are read and written under the lock.
    var answer: Data {
        get { lock.withLock { usual } }
        set { lock.withLock { usual = newValue } }
    }
    var etag: String? {
        get { lock.withLock { tag } }
        set { lock.withLock { tag = newValue } }
    }
    /// The next answer, when it isn't the usual one.
    var next: Answer? {
        get { lock.withLock { pending } }
        set { lock.withLock { pending = newValue } }
    }
    private var held = false
    /// Keeps whoever asks waiting until it's let go, or they give up. Set by
    /// a test while whoever asked is looking at it from somewhere else.
    var isHeld: Bool {
        get { lock.withLock { held } }
        set { lock.withLock { held = newValue } }
    }

    init(_ folder: URL) { self.folder = folder }

    var asked: [URL] { lock.withLock { addresses } }
    var automatic: [Bool] { lock.withLock { kinds } }
    var running: Int { lock.withLock { now } }
    var most: Int { lock.withLock { highest } }
    /// Guides that were sent, not counting the ones that hadn't changed.
    var sent: Int { lock.withLock { handed } }
    var leftover: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix("download-") } }

    var downloader: XMLTVDownloader {
        XMLTVDownloader(open: { [weak self] request in
            guard let self else { return .later }
            begin(request.url, request.isAutomatic)
            defer { lock.withLock { self.now -= 1 } }
            while isHeld { try await Task.sleep(for: .milliseconds(5)) }
            if let etag, request.validators?.etag == etag { return .unchanged }
            return try hand()
        })
    }

    private func begin(_ address: URL, _ isAutomatic: Bool) {
        lock.withLock {
            addresses.append(address)
            kinds.append(isAutomatic)
            now += 1
            highest = max(highest, now)
        }
    }

    private func hand() throws -> XMLTVDelivery {
        // Not through the properties, which would wait for this very lock.
        let (answer, etag) = lock.withLock { () -> (Answer, String?) in
            defer { pending = nil }
            return (pending ?? .data(usual), tag)
        }
        switch answer {
        case .later: return .later
        case .problem(let problem): throw problem
        case .data(let data):
            let url = folder.appendingPathComponent("download-" + UUID().uuidString)
            try data.write(to: url)
            lock.withLock { handed += 1 }
            return .guide(XMLTVIncoming(url, validators: .init(etag: etag)))
        }
    }
}
