import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Edge cases of reading the servers' own scrub previews: Jellyfin's
/// `Trickplay` member and Emby's BIF file. The usual cases, the requests and
/// the scrub provider are in `ScrubPreviewSheetsTests` and
/// `EmbyScrubPreviewsTests`. Neither layout has been checked against a live
/// server; every reply and file here is made in the test.
final class ServerScrubPreviewEdgeCaseTests: XCTestCase {
    private let server = "https://jelly.example.com"

    // MARK: - Jellyfin trickplay

    /// The item as Jellyfin sends it, decoded from JSON rather than written
    /// as Swift values, with the source ID in the dashed spelling.
    func testATrickplayReplyDecodedFromJSONGivesSheetsAndTiles() throws {
        let json = #"""
        {"Id":"0f8fad5bd9cb469fa16570867728950e","Trickplay":{"0f8fad5b-d9cb-469f-a165-70867728950e":{
          "320":{"Width":320,"Height":180,"TileWidth":10,"TileHeight":10,"ThumbnailCount":271,"Interval":10000,"Bandwidth":20480}
        }}}
        """#
        let item = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let id = "0f8fad5bd9cb469fa16570867728950e"
        let sheets = try XCTUnwrap(JellyfinScrubPreviews.sheets(
            item: item, itemID: id, sourceID: id, serverURL: server, headers: ["Authorization": "MediaBrowser Token=\"t\""]))
        XCTAssertEqual(sheets.key, "jellyfin|\(server)|\(id)|\(id)|320")
        XCTAssertEqual(sheets.intervalMilliseconds, 10_000)
        XCTAssertEqual(sheets.columns, 10)
        XCTAssertEqual(sheets.rows, 10)
        XCTAssertEqual(sheets.thumbnailCount, 271)
        XCTAssertEqual(sheets.sheetURLs.map(\.absoluteString), (0..<3).map {
            "\(server)/Videos/\(id)/Trickplay/320/\($0).jpg?mediaSourceId=\(id)"
        })
        XCTAssertNil(sheets.container)
        XCTAssertEqual(sheets.sheetCount, 3)
        XCTAssertEqual(sheets.tile(atSourceTime: 1_234.5), .init(index: 123, sheet: 1, column: 3, row: 2))
        XCTAssertEqual(sheets.tile(atSourceTime: 2_705), .init(index: 270, sheet: 2, column: 0, row: 7), "The last still")
        XCTAssertNil(sheets.tile(atSourceTime: 2_720), "More than one interval past the last still")
    }

    func testTheNarrowestSetAtLeast480WideIsUsedElseTheWidest() throws {
        func width(of widths: [String]) -> String? {
            let info: [String: Any] = ["TileWidth": 10, "TileHeight": 10, "ThumbnailCount": 5, "Interval": 10_000]
            let item: [String: Any] = ["Trickplay": ["src": Dictionary(uniqueKeysWithValues: widths.map { ($0, info) })]]
            let sheets = JellyfinScrubPreviews.sheets(item: item, itemID: "abc", sourceID: "src", serverURL: server, headers: [:])
            return sheets?.sheetURLs.first?.pathComponents.dropLast().last
        }
        XCTAssertEqual(width(of: ["320", "480", "640"]), "480", "Exactly 480 is wide enough")
        XCTAssertEqual(width(of: ["640", "1280", "320"]), "640")
        XCTAssertEqual(width(of: ["479", "481"]), "481")
        XCTAssertEqual(width(of: ["160", "320"]), "320", "None wide enough: the widest")
        XCTAssertEqual(width(of: ["0", "-320", "wide", "240"]), "240", "A width that isn't a positive number is no set")
        XCTAssertNil(width(of: ["0", "wide"]))
    }

    func testTheCallersSpellingOfTheSourceIDGoesInTheAddress() throws {
        let info: [String: Any] = ["TileWidth": 10, "TileHeight": 10, "ThumbnailCount": 100, "Interval": 10_000]
        let item: [String: Any] = ["Trickplay": ["0F8FAD5BD9CB469FA16570867728950E": ["320": info]]]
        let dashed = "0f8fad5b-d9cb-469f-a165-70867728950e"
        let sheets = try XCTUnwrap(JellyfinScrubPreviews.sheets(
            item: item, itemID: "abc", sourceID: dashed, serverURL: "\(server)/base/", headers: [:]))
        XCTAssertEqual(sheets.sheetURLs.map(\.absoluteString),
                       ["\(server)/base/Videos/\(dashed)/Trickplay/320/0.jpg?mediaSourceId=\(dashed)"],
                       "A hundred stills fill one ten by ten sheet exactly")
        XCTAssertEqual(sheets.key, "jellyfin|\(server)/base/|abc|\(dashed)|320")
    }

    /// A source ID that can't go in a path leaves the item's own ID there,
    /// and still names the source in the query.
    func testTheItemIDStandsInWhenTheSourceIDCannotGoInAPath() throws {
        let info: [String: Any] = ["TileWidth": 2, "TileHeight": 2, "ThumbnailCount": 1, "Interval": 5_000]
        let item: [String: Any] = ["Trickplay": ["s c": ["320": info]]]
        let sheets = try XCTUnwrap(JellyfinScrubPreviews.sheets(
            item: item, itemID: "abc", sourceID: "s c", serverURL: server, headers: [:]))
        XCTAssertEqual(sheets.sheetURLs.count, 1)
        let url = try XCTUnwrap(sheets.sheetURLs.first)
        XCTAssertEqual(url.path, "/Videos/abc/Trickplay/320/0.jpg")
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                       [URLQueryItem(name: "mediaSourceId", value: "s c")])
    }

    func testATrickplaySetWithoutAUsableIntervalOrGridIsRefused() {
        func sheets(_ info: [String: Any]) -> ScrubPreviewSheets? {
            JellyfinScrubPreviews.sheets(item: ["Trickplay": ["src": ["320": info]]], itemID: "abc", sourceID: "src",
                                         serverURL: server, headers: [:])
        }
        XCTAssertNotNil(sheets(["TileWidth": 10, "TileHeight": 10, "ThumbnailCount": 5, "Interval": 10_000]))
        XCTAssertNil(sheets(["TileWidth": 10, "TileHeight": 10, "ThumbnailCount": 5, "Interval": 0]))
        XCTAssertNil(sheets(["TileWidth": 10, "TileHeight": 10, "ThumbnailCount": 5, "Interval": -10_000]))
        XCTAssertNil(sheets(["TileWidth": 10, "TileHeight": 10, "ThumbnailCount": 5]))
        XCTAssertNil(sheets(["TileWidth": 10, "TileHeight": 10, "ThumbnailCount": 5, "Interval": "10000"]))
        XCTAssertNil(sheets(["TileWidth": 10, "TileHeight": 10, "ThumbnailCount": 0, "Interval": 10_000]))
        XCTAssertNil(sheets(["TileWidth": 10, "TileHeight": 33, "ThumbnailCount": 5, "Interval": 10_000]))
        XCTAssertNil(sheets(["TileWidth": 10, "ThumbnailCount": 5, "Interval": 10_000]))
        XCTAssertNil(sheets(["Width": 320, "Height": 180]))
    }

    // MARK: - Emby BIF

    /// A file in the shape Emby writes by default, one still every ten
    /// seconds with a ten-second timestamp unit: a scrub time maps to a
    /// still, and the still to the bytes to ask for.
    func testATenSecondBIFMapsAScrubTimeToItsStillsBytes() throws {
        let stills = [Data([1, 1, 1]), Data([2, 2]), Data([3, 3, 3, 3]), Data([4])]
        let file = Self.bif(stills: stills, timestamps: [0, 1, 2, 3], unit: 10_000)
        guard case let .index(index) = BIFIndex.parse(file, totalLength: nil, isWholeFile: true) else {
            return XCTFail("A sound file has an index")
        }
        XCTAssertEqual(index.startsMilliseconds, [0, 10_000, 20_000, 30_000])
        XCTAssertEqual(index.offsets, [104, 107, 109, 113, 114])
        XCTAssertEqual(file.count, 114)

        let url = try XCTUnwrap(URL(string: "https://media.example.invalid/emby/Videos/1/index.bif?Width=320"))
        let sheets = try XCTUnwrap(ScrubPreviewSheets(
            key: "k",
            container: .init(url: url, startsMilliseconds: index.startsMilliseconds, offsets: index.offsets, whole: nil),
            headers: [:]))
        XCTAssertEqual(sheets.sheetCount, 4)
        XCTAssertEqual(sheets.thumbnailCount, 4)
        XCTAssertEqual(sheets.intervalMilliseconds, 10_000)
        XCTAssertTrue(sheets.sheetURLs.isEmpty, "A container's stills come by byte range, not from sheets")
        for (time, still) in [(0.0, 0), (9.9, 0), (10.0, 1), (25.0, 2), (30.0, 3), (49.9, 3)] {
            let tile = try XCTUnwrap(sheets.tile(atSourceTime: time), "\(time)")
            XCTAssertEqual(tile, .init(index: still, sheet: still, column: 0, row: 0), "\(time)")
            let range = try XCTUnwrap(sheets.container).range(ofStill: tile.sheet)
            XCTAssertEqual(file.subdata(in: range), stills[still], "\(time)")
        }
        XCTAssertNil(sheets.tile(atSourceTime: 50), "Two typical gaps past the last still is a longer file")
    }

    func testATimestampUnitOfUpToAMinuteIsAccepted() {
        let stills = [Data([1]), Data([2])]
        guard case let .index(minute) = BIFIndex.parse(
            Self.bif(stills: stills, timestamps: [0, 1], unit: 60_000), totalLength: nil, isWholeFile: true)
        else { return XCTFail("A one-minute unit is the limit, not past it") }
        XCTAssertEqual(minute.startsMilliseconds, [0, 60_000])
        XCTAssertEqual(
            BIFIndex.parse(Self.bif(stills: stills, timestamps: [0, 1], unit: 60_001), totalLength: nil, isWholeFile: true),
            .invalid)
        guard case let .index(millisecond) = BIFIndex.parse(
            Self.bif(stills: stills, timestamps: [1_500, 4_250], unit: 1), totalLength: nil, isWholeFile: true)
        else { return XCTFail("A one-millisecond unit is allowed") }
        XCTAssertEqual(millisecond.startsMilliseconds, [1_500, 4_250], "The first still needn't start at zero")
    }

    /// Only the closing entry's offset is read, as the end of the last
    /// still; its timestamp isn't checked.
    func testTheClosingEntrysTimestampIsNotRead() {
        let stills = [Data([1, 1]), Data([2, 2])]
        let usual = BIFIndex.parse(Self.bif(stills: stills, timestamps: [0, 1], unit: 0), totalLength: nil, isWholeFile: true)
        let other = BIFIndex.parse(
            Self.bif(stills: stills, timestamps: [0, 1], unit: 0, closingTimestamp: 2), totalLength: nil, isWholeFile: true)
        XCTAssertEqual(usual, .index(BIFIndex(startsMilliseconds: [0, 1_000], offsets: [88, 90, 92])))
        XCTAssertEqual(other, usual)
    }

    /// The file's length, when the server gives it, bounds the index: the
    /// last still may end exactly at the end of the file and no later, and a
    /// file that ends with its index holds no stills.
    func testAKnownLengthBoundsTheIndex() {
        let file = Self.bif(stills: [Data([1, 1]), Data([2, 2])], timestamps: [0, 1], unit: 0)
        let start = file.prefix(88)
        guard case .index = BIFIndex.parse(start, totalLength: 92, isWholeFile: false) else {
            return XCTFail("The last still ends exactly at the end of the file")
        }
        XCTAssertEqual(BIFIndex.parse(start, totalLength: 91, isWholeFile: false), .invalid)
        XCTAssertEqual(BIFIndex.parse(start, totalLength: 88, isWholeFile: false), .invalid)
        guard case .index = BIFIndex.parse(start, totalLength: nil, isWholeFile: false) else {
            return XCTFail("Without a length the index is taken as it reads")
        }
    }

    // MARK: - Emby's preview address

    func testTheBIFAddressKeepsTheServersPathAndCarriesNoCredential() throws {
        let item: [String: Any] = ["Id": "123", "MediaSources": [["Id": "mediasource_123"]]]
        let headers = ["X-Emby-Token": "token"]
        let cases = [
            ("https://media.example.invalid", "https://media.example.invalid/emby/Videos/123/index.bif?Width=320"),
            ("https://media.example.invalid/", "https://media.example.invalid/emby/Videos/123/index.bif?Width=320"),
            ("https://media.example.invalid/emby", "https://media.example.invalid/emby/Videos/123/index.bif?Width=320"),
            ("https://media.example.invalid/proxy", "https://media.example.invalid/proxy/emby/Videos/123/index.bif?Width=320"),
        ]
        for (serverURL, address) in cases {
            let source = try XCTUnwrap(EmbyScrubPreviews.source(
                item: item, itemID: "123", sourceID: "mediasource_123", serverURL: serverURL, headers: headers), serverURL)
            XCTAssertEqual(source.url.absoluteString, address, serverURL)
            XCTAssertEqual(source.key, "emby|\(serverURL)|123|mediasource_123|320", serverURL)
            XCTAssertEqual(source.headers, headers, "The token travels in a header, \(serverURL)")
            XCTAssertFalse(source.url.absoluteString.contains("token"), serverURL)
        }
        XCTAssertEqual(EmbyScrubPreviews.width, 320)
    }

    /// With one file, or none listed, the item's route can only mean that
    /// file, whatever its source ID. With several, only the item's own.
    func testAnItemsOnlyFileGetsItsStillsWhateverItsSourceID() {
        func source(_ sources: [[String: Any]]?, sourceID: String) -> ScrubPreviewContainerSource? {
            var item: [String: Any] = ["Id": "123"]
            item["MediaSources"] = sources
            return EmbyScrubPreviews.source(item: item, itemID: "123", sourceID: sourceID,
                                            serverURL: "https://media.example.invalid", headers: [:])
        }
        XCTAssertNotNil(source(nil, sourceID: "anything"))
        XCTAssertNotNil(source([], sourceID: "anything"))
        XCTAssertNotNil(source([["Id": "abcdef"]], sourceID: "abcdef"))
        XCTAssertNotNil(source([["Id": "mediasource_123"], ["Id": "mediasource_456"]], sourceID: "mediasource_123"))
        XCTAssertNil(source([["Id": "mediasource_123"], ["Id": "mediasource_456"]], sourceID: "mediasource_456"))
        XCTAssertNil(source([["Id": "mediasource_123"], ["Id": "mediasource_456"]], sourceID: "123"))
    }

    // MARK: - Helpers

    /// A BIF file: the eight identifying bytes, a version, the still count
    /// and the timestamp unit in a 64-byte header, one index entry per still
    /// plus the closing one, then the stills.
    private static func bif(stills: [Data], timestamps: [UInt32], unit: UInt32,
                            closingTimestamp: UInt32 = 0xFFFF_FFFF) -> Data {
        var words: [UInt32] = [0, UInt32(stills.count), unit]
        var header = Data([0x89, 0x42, 0x49, 0x46, 0x0D, 0x0A, 0x1A, 0x0A])
        for word in words { header.append(contentsOf: Self.bytes(word)) }
        header.append(Data(count: 64 - header.count))

        words = []
        var offset = UInt32(64 + 8 * (stills.count + 1))
        for (still, timestamp) in zip(stills, timestamps) {
            words += [timestamp, offset]
            offset += UInt32(still.count)
        }
        words += [closingTimestamp, offset]
        var file = header
        for word in words { file.append(contentsOf: Self.bytes(word)) }
        for still in stills { file.append(still) }
        return file
    }

    private static func bytes(_ word: UInt32) -> [UInt8] {
        [UInt8(word & 0xFF), UInt8((word >> 8) & 0xFF), UInt8((word >> 16) & 0xFF), UInt8((word >> 24) & 0xFF)]
    }
}
