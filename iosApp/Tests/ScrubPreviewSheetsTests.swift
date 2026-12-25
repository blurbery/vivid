import Synchronization
import UIKit
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

@MainActor
final class ScrubPreviewSheetsTests: XCTestCase {
    // MARK: - Tile maths

    func testATimeMapsToItsSheetAndCell() throws {
        let sheets = try XCTUnwrap(Self.sheets(count: 205, columns: 10, rows: 8))
        XCTAssertEqual(sheets.sheetURLs.count, 3)
        XCTAssertEqual(sheets.tile(atSourceTime: 0), .init(index: 0, sheet: 0, column: 0, row: 0))
        XCTAssertEqual(sheets.tile(atSourceTime: 9.999), .init(index: 0, sheet: 0, column: 0, row: 0))
        XCTAssertEqual(sheets.tile(atSourceTime: 10), .init(index: 1, sheet: 0, column: 1, row: 0))
        XCTAssertEqual(sheets.tile(atSourceTime: 125), .init(index: 12, sheet: 0, column: 2, row: 1))
        XCTAssertEqual(sheets.tile(atSourceTime: 799.9), .init(index: 79, sheet: 0, column: 9, row: 7))
        XCTAssertEqual(sheets.tile(atSourceTime: 800), .init(index: 80, sheet: 1, column: 0, row: 0))
        XCTAssertEqual(sheets.tile(atSourceTime: 2049), .init(index: 204, sheet: 2, column: 4, row: 4))
    }

    func testTheLastStillCoversTheTailButNotALongerFile() throws {
        let sheets = try XCTUnwrap(Self.sheets(count: 205, columns: 10, rows: 8))
        XCTAssertEqual(sheets.tile(atSourceTime: 2055)?.index, 204)
        XCTAssertNil(sheets.tile(atSourceTime: 2060))
        XCTAssertNil(sheets.tile(atSourceTime: -1))
        XCTAssertNil(sheets.tile(atSourceTime: .nan))
        XCTAssertNil(sheets.tile(atSourceTime: .infinity))
    }

    func testADescriptionThatCannotAddressItsStillsIsRefused() {
        XCTAssertNil(Self.sheets(count: 205, columns: 10, rows: 8, sheetCount: 2), "too few sheets")
        XCTAssertNil(Self.sheets(count: 0, columns: 10, rows: 8))
        XCTAssertNil(Self.sheets(count: 10, columns: 0, rows: 8))
        XCTAssertNil(Self.sheets(count: 10, columns: 10, rows: 400))
        XCTAssertNil(Self.sheets(count: 10, columns: 10, rows: 8, interval: 0))
        XCTAssertEqual(Self.sheets(count: 10, columns: 10, rows: 8, sheetCount: 4)?.sheetURLs.count, 1, "spare sheets are dropped")
    }

    func testExpiryLeavesAMinuteInHand() throws {
        let now = Date(timeIntervalSince1970: 1_000_000)
        func sheets(expiring seconds: TimeInterval?) -> ScrubPreviewSheets? {
            ScrubPreviewSheets(key: "k", intervalMilliseconds: 10_000, columns: 2, rows: 2, thumbnailCount: 4,
                               sheetURLs: [URL(string: "https://media.example.invalid/0.jpg")!], headers: [:],
                               expiresAt: seconds.map { now.addingTimeInterval($0) })
        }
        XCTAssertFalse(try XCTUnwrap(sheets(expiring: nil)).isExpiring(at: now))
        XCTAssertFalse(try XCTUnwrap(sheets(expiring: 3600)).isExpiring(at: now))
        XCTAssertTrue(try XCTUnwrap(sheets(expiring: 30)).isExpiring(at: now))
        XCTAssertTrue(try XCTUnwrap(sheets(expiring: -5)).isExpiring(at: now))
    }

    func testCroppingUsesTheImagesOwnGrid() throws {
        let sheets = try XCTUnwrap(Self.sheets(count: 8, columns: 4, rows: 2))
        let image = try XCTUnwrap(Self.sheetImage(columns: 4, rows: 2, cell: 20))
        let tile = try XCTUnwrap(sheets.tile(atSourceTime: 65))
        XCTAssertEqual(tile, .init(index: 6, sheet: 0, column: 2, row: 1))
        let still = try XCTUnwrap(sheets.crop(tile, from: image))
        XCTAssertEqual(still.width, 20)
        XCTAssertEqual(still.height, 20)
        XCTAssertEqual(Self.level(of: still), Self.level(forCell: 6), accuracy: 12)
        let tiny = try XCTUnwrap(Self.sheetImage(columns: 4, rows: 2, cell: 4))
        XCTAssertNil(sheets.crop(tile, from: tiny))
    }

    // MARK: - Silo

    func testSiloManifestResolvesRelativeAndAbsoluteSheets() throws {
        let body = #"{"file_id":"42","interval_ms":10000,"thumbnail_width":300,"thumbnail_height":126,"tile_columns":10,"tile_rows":8,"thumbnail_count":90,"sheets":[{"index":1,"url":"https://cdn.example.com/trickplay/42/r/1.jpg?X-Amz-Signature=abc"},{"index":0,"url":"/api/v2/artwork/trickplay/42/r/0.r.jpg?exp=1&sig=a%2Fb"}],"expires_at":"2026-01-02T03:04:05.000Z"}"#
        let sheets = try XCTUnwrap(SiloScrubPreviews.decode(Data(body.utf8), serverURL: "https://silo.example.com:8443", key: "silo|movie:1|42"))
        XCTAssertEqual(sheets.sheetURLs.map(\.absoluteString), [
            "https://silo.example.com:8443/api/v2/artwork/trickplay/42/r/0.r.jpg?exp=1&sig=a%2Fb",
            "https://cdn.example.com/trickplay/42/r/1.jpg?X-Amz-Signature=abc",
        ])
        XCTAssertEqual(sheets.headers, [:], "signed URLs take no account header")
        XCTAssertEqual(sheets.columns, 10)
        XCTAssertEqual(sheets.rows, 8)
        XCTAssertEqual(sheets.intervalMilliseconds, 10_000)
        XCTAssertEqual(sheets.expiresAt, ISO8601DateFormatter().date(from: "2026-01-02T03:04:05Z"))
        XCTAssertEqual(sheets.key, "silo|movie:1|42")
    }

    func testSiloManifestWithAnUnusableSheetIsDropped() {
        let server = "https://silo.example.com"
        for body in [
            #"{"interval_ms":10000,"tile_columns":10,"tile_rows":8,"thumbnail_count":9,"sheets":[{"index":0,"url":"ftp://x.example.com/0.jpg"}]}"#,
            #"{"interval_ms":10000,"tile_columns":10,"tile_rows":8,"thumbnail_count":9,"sheets":[{"index":0,"url":"//x.example.com/0.jpg"}]}"#,
            #"{"interval_ms":10000,"tile_columns":10,"tile_rows":8,"thumbnail_count":90,"sheets":[{"index":0,"url":"/a.jpg"},{"index":2,"url":"/c.jpg"}]}"#,
            #"{"interval_ms":10000,"tile_columns":10,"tile_rows":8,"thumbnail_count":90,"sheets":[{"index":0,"url":"/a.jpg"}]}"#,
            #"{"interval_ms":0,"tile_columns":10,"tile_rows":8,"thumbnail_count":9,"sheets":[{"index":0,"url":"/a.jpg"}]}"#,
            "not json",
        ] {
            XCTAssertNil(SiloScrubPreviews.decode(Data(body.utf8), serverURL: server, key: "k"), body)
        }
    }

    func testFileVersionReadsWhetherSiloHasPreviews() throws {
        let decoder = HTTPClient.makeJSONDecoder()
        func version(_ extra: String) throws -> FileVersion {
            try decoder.decode(FileVersion.self, from: Data(#"{"file_id":42\#(extra)}"#.utf8))
        }
        XCTAssertEqual(try version(#","trickplay_available":true"#).trickplayAvailable, true)
        XCTAssertEqual(try version(#","trickplay_available":false"#).trickplayAvailable, false)
        XCTAssertNil(try version("").trickplayAvailable)
        XCTAssertNil(try version(#","trickplay_available":"yes""#).trickplayAvailable, "an odd value doesn't fail the item")
    }

    // MARK: - Jellyfin

    func testJellyfinSheetsComeFromThePlayingSource() throws {
        let item: [String: Any] = ["Trickplay": [
            "0f8fad5b-d9cb-469f-a165-70867728950e": [
                "320": ["Width": 320, "Height": 180, "TileWidth": 10, "TileHeight": 10, "ThumbnailCount": 250, "Interval": 10_000, "Bandwidth": 1],
                "640": ["Width": 640, "Height": 360, "TileWidth": 5, "TileHeight": 5, "ThumbnailCount": 250, "Interval": 10_000, "Bandwidth": 1],
            ],
            "other": ["320": ["TileWidth": 10, "TileHeight": 10, "ThumbnailCount": 5, "Interval": 10_000]],
        ]]
        let sheets = try XCTUnwrap(JellyfinScrubPreviews.sheets(
            item: item, itemID: "abc123", sourceID: "0F8FAD5BD9CB469FA16570867728950E",
            serverURL: "https://jelly.example.com/base", headers: ["Authorization": "MediaBrowser Token=\"t\""]))
        XCTAssertEqual(sheets.columns, 5, "the narrowest set that's wide enough")
        XCTAssertEqual(sheets.rows, 5)
        XCTAssertEqual(sheets.sheetURLs.count, 10)
        XCTAssertEqual(sheets.sheetURLs[3].absoluteString,
                       "https://jelly.example.com/base/Videos/0F8FAD5BD9CB469FA16570867728950E/Trickplay/640/3.jpg?mediaSourceId=0F8FAD5BD9CB469FA16570867728950E",
                       "the sheets belong to the playing version's own item")
        XCTAssertEqual(sheets.headers["Authorization"], "MediaBrowser Token=\"t\"")
        XCTAssertNil(sheets.expiresAt)
    }

    func testJellyfinFallsBackToTheWidestSetAndRefusesBadOnes() throws {
        let only320: [String: Any] = ["Trickplay": ["src": ["320": ["TileWidth": 10, "TileHeight": 10, "ThumbnailCount": 101, "Interval": 10_000]]]]
        let sheets = try XCTUnwrap(JellyfinScrubPreviews.sheets(
            item: only320, itemID: "abc", sourceID: "src", serverURL: "https://jelly.example.com", headers: [:]))
        XCTAssertEqual(sheets.sheetURLs.count, 2)
        XCTAssertTrue(sheets.sheetURLs[0].absoluteString.contains("/Trickplay/320/0.jpg"))

        func none(_ item: [String: Any], itemID: String = "abc", sourceID: String = "src") {
            XCTAssertNil(JellyfinScrubPreviews.sheets(item: item, itemID: itemID, sourceID: sourceID,
                                                      serverURL: "https://jelly.example.com", headers: [:]))
        }
        none([:])
        none(only320, sourceID: "another")
        // Neither the source's ID nor the item's can go in a path.
        none(["Trickplay": ["s/c": ["320": ["TileWidth": 10, "TileHeight": 10, "ThumbnailCount": 101, "Interval": 10_000]]]],
             itemID: "a/b", sourceID: "s/c")
        none(["Trickplay": ["src": ["320": ["TileWidth": 0, "TileHeight": 10, "ThumbnailCount": 5, "Interval": 10_000]]]])
        none(["Trickplay": ["src": ["wide": ["TileWidth": 10, "TileHeight": 10, "ThumbnailCount": 5, "Interval": 10_000]]]])
        none(["Trickplay": ["src": [:] as [String: Any]]])
        // Huge counts are refused before they're multiplied.
        none(["Trickplay": ["src": ["320": ["TileWidth": Int.max, "TileHeight": Int.max, "ThumbnailCount": 5, "Interval": 10_000]]]])
        none(["Trickplay": ["src": ["320": ["TileWidth": 10, "TileHeight": 10, "ThumbnailCount": Int.max, "Interval": 10_000]]]])
    }

    // MARK: - Store

    func testTheStoreSharesOneDownloadAndSendsTheSheetsHeaders() async throws {
        let jpeg = try XCTUnwrap(Self.sheetJPEG(columns: 4, rows: 2, cell: 20))
        SheetStub.configure { _ in (200, jpeg) }
        let sheets = try XCTUnwrap(Self.sheets(count: 8, columns: 4, rows: 2, headers: ["Authorization": "MediaBrowser Token=\"t\""]))
        let store = ScrubPreviewSheetStore(sheets: sheets, session: Self.stubSession())
        XCTAssertNil(store.cached(0))
        async let first = store.image(0)
        async let second = store.image(0)
        let images = await [first, second]
        XCTAssertEqual(images.compactMap { $0 }.count, 2)
        XCTAssertNotNil(store.cached(0))
        let requests = SheetStub.requests()
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.value(forHTTPHeaderField: "Authorization"), "MediaBrowser Token=\"t\"")
        XCTAssertEqual(requests.first?.url?.absoluteString, "https://media.example.invalid/sheets/0.jpg")
        _ = await store.image(0)
        XCTAssertEqual(SheetStub.requests().count, 1, "a decoded sheet needs no request")
    }

    func testAFailedSheetWaitsBeforeItsRetriedAndOnlyTwoStayDecoded() async throws {
        let jpeg = try XCTUnwrap(Self.sheetJPEG(columns: 4, rows: 2, cell: 20))
        var clock = Date(timeIntervalSince1970: 1_000_000)
        SheetStub.configure { request in
            request.url?.lastPathComponent == "1.jpg" ? (404, Data()) : (200, jpeg)
        }
        let sheets = try XCTUnwrap(Self.sheets(count: 32, columns: 4, rows: 2))
        let store = ScrubPreviewSheetStore(sheets: sheets, session: Self.stubSession(), now: { clock })
        let missing = await store.image(1)
        XCTAssertNil(missing)
        XCTAssertTrue(store.hasFailed(1))
        _ = await store.image(1)
        XCTAssertEqual(SheetStub.requests().count, 1, "no second request inside the retry delay")
        clock = clock.addingTimeInterval(31)
        XCTAssertFalse(store.hasFailed(1))

        for sheet in [0, 2, 3] {
            let image = await store.image(sheet)
            XCTAssertNotNil(image)
        }
        store.setScrubbing(true)
        XCTAssertNil(store.cached(0), "the oldest decoded sheet is dropped")
        XCTAssertNotNil(store.cached(2))
        XCTAssertNotNil(store.cached(3))
        let before = SheetStub.requests().count
        let again = await store.image(0)
        XCTAssertNotNil(again)
        XCTAssertEqual(SheetStub.requests().count, before, "its JPEG was kept, so it only decodes again")

        let outOfRange = await store.image(9)
        XCTAssertNil(outOfRange)
        store.shutdown()
        let afterShutdown = await store.image(2)
        XCTAssertNil(afterShutdown)
    }

    func testSomethingThatIsNotAnImageFailsTheSheet() async throws {
        SheetStub.configure { _ in (200, Data("<html>sign in</html>".utf8)) }
        let sheets = try XCTUnwrap(Self.sheets(count: 8, columns: 4, rows: 2))
        let store = ScrubPreviewSheetStore(sheets: sheets, session: Self.stubSession())
        let image = await store.image(0)
        XCTAssertNil(image)
        XCTAssertTrue(store.hasFailed(0))
    }

    func testBetweenScrubsOneSheetStaysDecodedEvenIfAnotherLandsLate() async throws {
        let jpeg = try XCTUnwrap(Self.sheetJPEG(columns: 4, rows: 2, cell: 20))
        SheetStub.configure { _ in (200, jpeg) }
        let sheets = try XCTUnwrap(Self.sheets(count: 32, columns: 4, rows: 2))
        let store = ScrubPreviewSheetStore(sheets: sheets, session: Self.stubSession())
        store.setScrubbing(true)
        _ = await store.image(0)
        async let late = store.image(1)
        store.setScrubbing(false)
        _ = await late
        XCTAssertNil(store.cached(0))
        XCTAssertNotNil(store.cached(1))
    }

    func testMemoryGivenBackStaysGivenBackWhenWorkLandsLate() async throws {
        let jpeg = try XCTUnwrap(Self.sheetJPEG(columns: 4, rows: 2, cell: 20))
        let gate = DispatchSemaphore(value: 0)
        SheetStub.configure { _ in
            Self.hold(gate)
            return (200, jpeg)
        }
        let sheets = try XCTUnwrap(Self.sheets(count: 32, columns: 4, rows: 2))
        let store = ScrubPreviewSheetStore(sheets: sheets, session: Self.stubSession())
        async let running = store.image(0)
        // The download is under way, and held, when the memory goes.
        try await waitUntil { SheetStub.requests().count == 1 }
        store.releaseMemory()
        gate.signal()
        let image = await running
        gate.signal()
        XCTAssertNotNil(image, "the caller still gets its sheet")
        XCTAssertNil(store.cached(0))
        _ = await store.image(0)
        XCTAssertEqual(SheetStub.requests().count, 2, "and its JPEG wasn't kept either")
    }

    func testADownloadWithNoLengthStopsOnceItPassesTheLimit() async throws {
        // 40 MB in 4 MB chunks with no Content-Length: the request has to be
        // cancelled part-way, not rejected after the whole body arrived.
        SheetStub.configure(chunks: 10, chunkSize: 4 * 1024 * 1024) { _ in (200, Data()) }
        let sheets = try XCTUnwrap(Self.sheets(count: 8, columns: 4, rows: 2))
        let store = ScrubPreviewSheetStore(sheets: sheets, session: Self.stubSession())
        let image = await store.image(0)
        XCTAssertNil(image)
        XCTAssertTrue(store.hasFailed(0))
        try await waitUntil { SheetStub.wasStopped() }
        XCTAssertLessThan(SheetStub.chunksSent(), 10)
    }

    func testADeclaredLengthOverTheLimitIsRefusedBeforeAnyBody() async throws {
        SheetStub.configure(chunks: 4, chunkSize: 1024, declaredLength: 20 * 1024 * 1024) { _ in (200, Data()) }
        let sheets = try XCTUnwrap(Self.sheets(count: 8, columns: 4, rows: 2))
        let store = ScrubPreviewSheetStore(sheets: sheets, session: Self.stubSession())
        let image = await store.image(0)
        XCTAssertNil(image)
        XCTAssertTrue(store.hasFailed(0))
        // The session tells the stub to stop a moment after the refusal.
        try await waitUntil { SheetStub.wasStopped() }
        XCTAssertLessThan(SheetStub.chunksSent(), 4)
    }

    func testAFailedSheetDoesNotLetTheNextDecodeOvertakeARunningOne() async throws {
        let jpeg = try XCTUnwrap(Self.sheetJPEG(columns: 4, rows: 2, cell: 20))
        SheetStub.configure { request in
            request.url?.lastPathComponent == "1.jpg" ? (500, Data()) : (200, jpeg)
        }
        let sheets = try XCTUnwrap(Self.sheets(count: 32, columns: 4, rows: 2))
        let store = ScrubPreviewSheetStore(sheets: sheets, session: Self.stubSession())
        store.setScrubbing(true)
        // The test holds sheet 0's decode open, then waits until sheet 2 is
        // parked in the decode line behind it. That can only be seen if the
        // store really made sheet 2 wait, so nothing here depends on timing.
        var started: [Int] = []
        var releaseSheetZero: CheckedContinuation<Void, Never>?
        store.willDecode = { sheet in
            started.append(sheet)
            if sheet == 0 {
                await withCheckedContinuation { releaseSheetZero = $0 }
            }
        }
        async let slow = store.image(0)
        try await waitUntil { releaseSheetZero != nil }
        let failed = await store.image(1)
        XCTAssertNil(failed)
        async let next = store.image(2)
        try await waitUntil { store.decodeWaiterCount == 1 }
        XCTAssertEqual(started, [0], "sheet 2 is waiting its turn, not decoding")
        releaseSheetZero?.resume()
        let results = await [slow, next]
        XCTAssertNotNil(results[0])
        XCTAssertNotNil(results[1])
        XCTAssertEqual(started, [0, 2])
        XCTAssertEqual(store.decodeWaiterCount, 0)
    }

    func testShuttingDownLetsWaitingDecodesGo() async throws {
        let jpeg = try XCTUnwrap(Self.sheetJPEG(columns: 4, rows: 2, cell: 20))
        SheetStub.configure { _ in (200, jpeg) }
        let sheets = try XCTUnwrap(Self.sheets(count: 32, columns: 4, rows: 2))
        let store = ScrubPreviewSheetStore(sheets: sheets, session: Self.stubSession())
        var releaseSheetZero: CheckedContinuation<Void, Never>?
        store.willDecode = { sheet in
            if sheet == 0 { await withCheckedContinuation { releaseSheetZero = $0 } }
        }
        // Sheet 0 is let go however the test ends, so nothing is left
        // waiting on it.
        defer {
            releaseSheetZero?.resume()
            releaseSheetZero = nil
        }
        // Unstructured, so a failure here never waits on either of them.
        let slow = Task { await store.image(0) }
        try await waitUntil { releaseSheetZero != nil }
        let parkedDone = expectation(description: "sheet 1 finished while sheet 0 is still held")
        var afterShutdown: CGImage?
        let parked = Task {
            afterShutdown = await store.image(1)
            parkedDone.fulfill()
        }
        try await waitUntil { store.decodeWaiterCount == 1 }
        store.shutdown()
        await fulfillment(of: [parkedDone], timeout: 5)
        XCTAssertNil(afterShutdown)
        XCTAssertNotNil(releaseSheetZero, "sheet 0 was still held throughout")
        releaseSheetZero?.resume()
        releaseSheetZero = nil
        _ = await slow.value
        _ = await parked.value
    }

    /// Asking a session for a task once it has been invalidated ends the app,
    /// so this crashes rather than fails when a download gets that far.
    func testShuttingDownAsADownloadStartsAsksForNothing() async throws {
        let jpeg = try XCTUnwrap(Self.sheetJPEG(columns: 4, rows: 2, cell: 20))
        SheetStub.configure { _ in (200, jpeg) }
        let sheets = try XCTUnwrap(Self.sheets(count: 8, columns: 4, rows: 2))

        // Before the download has run at all.
        let store = ScrubPreviewSheetStore(sheets: sheets, session: Self.stubSession())
        store.prefetch(0)
        store.shutdown()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(SheetStub.requests().count, 0)

        // As the very next thing the main actor does after it.
        for _ in 0..<200 {
            let store = ScrubPreviewSheetStore(sheets: sheets, session: Self.stubSession())
            store.prefetch(0)
            await Task { @MainActor in store.shutdown() }.value
        }
        try await Task.sleep(for: .milliseconds(50))
    }

    func testAnOversizedSheetIsRefused() async throws {
        SheetStub.configure { _ in (200, Data(count: 17 * 1024 * 1024)) }
        let sheets = try XCTUnwrap(Self.sheets(count: 8, columns: 4, rows: 2))
        let store = ScrubPreviewSheetStore(sheets: sheets, session: Self.stubSession())
        let image = await store.image(0)
        XCTAssertNil(image)
        XCTAssertTrue(store.hasFailed(0))
    }

    // MARK: - Provider

    func testAScrubGetsItsStillFromTheSheetAndFollowsTheTarget() async throws {
        let jpeg = try XCTUnwrap(Self.sheetJPEG(columns: 4, rows: 2, cell: 20))
        SheetStub.configure { _ in (200, jpeg) }
        let sheets = try XCTUnwrap(Self.sheets(count: 8, columns: 4, rows: 2))
        let (provider, _) = try makeProvider()
        var previews: [VividScrubPreviewProvider.Preview?] = []
        provider.onPreview = { previews.append($0) }

        provider.activate(try Self.spec(), sheets: .init(key: sheets.key) { sheets }, startSourceTime: 0)
        provider.playbackStarted()
        provider.begin(atSourceTime: 15)
        try await waitUntil { previews.contains { $0 != nil } }
        let first = try XCTUnwrap(previews.last ?? nil)
        XCTAssertEqual(first.sourceTime, 15)
        XCTAssertEqual(Self.level(of: first.image), Self.level(forCell: 1), accuracy: 12)

        // The sheet is decoded now, so the next target answers before
        // `request` returns.
        provider.request(atSourceTime: 72)
        let second = try XCTUnwrap(previews.last ?? nil)
        XCTAssertEqual(second.sourceTime, 72)
        XCTAssertEqual(Self.level(of: second.image), Self.level(forCell: 7), accuracy: 12)
        XCTAssertEqual(SheetStub.requests().count, 1)

        // Moving inside the same still publishes nothing new.
        let published = previews.count
        provider.request(atSourceTime: 74)
        provider.request(atSourceTime: 79.5)
        XCTAssertEqual(previews.count, published)

        provider.endInteraction()
        XCTAssertNil(try XCTUnwrap(previews.last), "ending the scrub clears the still")

        // The next scrub shows the same still again from the decoded sheet.
        provider.begin(atSourceTime: 74)
        XCTAssertEqual((previews.last ?? nil)?.sourceTime, 74)
        XCTAssertEqual(SheetStub.requests().count, 1)
        await provider.endSession()?.value
    }

    func testAStillForAnEndedLoadNeverLands() async throws {
        let jpeg = try XCTUnwrap(Self.sheetJPEG(columns: 4, rows: 2, cell: 20))
        let gate = DispatchSemaphore(value: 0)
        SheetStub.configure { _ in
            Self.hold(gate)
            return (200, jpeg)
        }
        let sheets = try XCTUnwrap(Self.sheets(count: 8, columns: 4, rows: 2))
        let (provider, _) = try makeProvider()
        var stills = 0
        provider.onPreview = { if $0 != nil { stills += 1 } }
        var finished: [Int] = []
        provider.didFinishSheetFetch = { finished.append($0) }
        provider.activate(try Self.spec(), sheets: .init(key: sheets.key) { sheets })
        provider.playbackStarted()
        provider.begin(atSourceTime: 15)
        // The sheet's request is out, and its reply held, when the load ends.
        try await waitUntil { SheetStub.requests().count == 1 }
        await provider.endSession()?.value
        gate.signal()
        // The provider has handled whatever the fetch came back with.
        try await waitUntil { finished == [0] }
        XCTAssertEqual(stills, 0)
        try await waitUntil { SheetStub.answered() == 1 }
        provider.request(atSourceTime: 20)
        XCTAssertEqual(stills, 0, "nothing is asked for without a load")
        XCTAssertEqual(SheetStub.requests().count, 1)
    }

    func testAnInvalidTargetIsNotAnsweredLaterInPlaceOfTheOneItReplaced() async throws {
        let jpeg = try XCTUnwrap(Self.sheetJPEG(columns: 4, rows: 2, cell: 20))
        SheetStub.configure { _ in (200, jpeg) }
        let sheets = try XCTUnwrap(Self.sheets(count: 8, columns: 4, rows: 2))
        let (provider, _) = try makeProvider()
        var latest: VividScrubPreviewProvider.Preview?
        provider.onPreview = { latest = $0 }
        let source = VividScrubPreviewProvider.SheetSource(key: sheets.key) { sheets }
        provider.activate(try Self.spec(), sheets: source)
        provider.playbackStarted()
        provider.begin(atSourceTime: 15)
        try await waitUntil { latest != nil }
        provider.endInteraction()

        // A reload of the same file keeps the decoded sheet. A scrub before
        // its first frame is replaced by a target that can't be shown.
        provider.endSession(keepingSheets: true)
        provider.activate(try Self.spec(), sheets: source)
        provider.begin(atSourceTime: 25)
        provider.request(atSourceTime: .nan)
        provider.playbackStarted()
        XCTAssertNil(latest, "the replaced target isn't answered when the first frame is up")

        // A real target after it is answered from the kept sheet at once.
        provider.request(atSourceTime: 35)
        XCTAssertEqual(latest?.sourceTime, 35)
        await provider.endSession()?.value
    }

    func testSheetsThatArriveMidScrubAnswerTheCurrentTarget() async throws {
        let jpeg = try XCTUnwrap(Self.sheetJPEG(columns: 4, rows: 2, cell: 20))
        SheetStub.configure { _ in (200, jpeg) }
        let sheets = try XCTUnwrap(Self.sheets(count: 8, columns: 4, rows: 2))
        let (provider, _) = try makeProvider()
        var latest: VividScrubPreviewProvider.Preview?
        provider.onPreview = { latest = $0 }
        var release: CheckedContinuation<Void, Never>?
        provider.activate(try Self.spec(), sheets: .init(key: sheets.key) {
            await withCheckedContinuation { release = $0 }
            return sheets
        })
        provider.playbackStarted()
        try await waitUntil { release != nil }
        provider.begin(atSourceTime: 5)
        provider.request(atSourceTime: 45)
        release?.resume()
        try await waitUntil { latest?.sourceTime == 45 }
        XCTAssertEqual(Self.level(of: try XCTUnwrap(latest).image), Self.level(forCell: 4), accuracy: 12)
        await provider.endSession()?.value
    }

    func testAReloadOfTheSameFileKeepsItsSheets() async throws {
        let jpeg = try XCTUnwrap(Self.sheetJPEG(columns: 4, rows: 2, cell: 20))
        SheetStub.configure { _ in (200, jpeg) }
        let sheets = try XCTUnwrap(Self.sheets(count: 8, columns: 4, rows: 2))
        let (provider, _) = try makeProvider()
        var latest: VividScrubPreviewProvider.Preview?
        provider.onPreview = { latest = $0 }
        var loads = 0
        let source = VividScrubPreviewProvider.SheetSource(key: sheets.key) {
            loads += 1
            return sheets
        }
        provider.activate(try Self.spec(), sheets: source)
        provider.playbackStarted()
        provider.begin(atSourceTime: 15)
        try await waitUntil { latest != nil }

        provider.endSession(keepingSheets: true)
        provider.activate(try Self.spec(), sheets: source)
        provider.playbackStarted()
        provider.begin(atSourceTime: 25)
        XCTAssertEqual(latest?.sourceTime, 25, "the kept sheet answers at once")
        XCTAssertEqual(loads, 1)
        XCTAssertEqual(SheetStub.requests().count, 1)

        // A different file starts again.
        let other = try XCTUnwrap(Self.sheets(count: 8, columns: 4, rows: 2, key: "other"))
        provider.activate(try Self.spec(), sheets: .init(key: other.key) { other })
        provider.playbackStarted()
        provider.begin(atSourceTime: 25)
        try await waitUntil { latest?.sourceTime == 25 && SheetStub.requests().count == 2 }
        await provider.endSession()?.value
    }

    func testNothingIsAskedForUntilPlaybackHasStarted() async throws {
        let jpeg = try XCTUnwrap(Self.sheetJPEG(columns: 4, rows: 2, cell: 20))
        SheetStub.configure { _ in (200, jpeg) }
        let sheets = try XCTUnwrap(Self.sheets(count: 8, columns: 4, rows: 2))
        var readersMade = 0
        let controller = try VividPlaybackController()
        let provider = VividScrubPreviewProvider(
            engine: controller.engine,
            makeStore: { ScrubPreviewSheetStore(sheets: $0, session: Self.stubSession()) },
            makeReader: { _ in
                readersMade += 1
                return nil
            }
        )
        var loads = 0
        let source = VividScrubPreviewProvider.SheetSource(key: sheets.key) {
            loads += 1
            return sheets
        }
        var latest: VividScrubPreviewProvider.Preview?
        provider.onPreview = { latest = $0 }
        provider.activate(try Self.spec(), sheets: source, startSourceTime: 15)
        // Even a scrub that starts before the first frame asks for nothing.
        provider.begin(atSourceTime: 15)
        provider.request(atSourceTime: 25)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(loads, 0, "the sheet list waits for the first frame")
        XCTAssertEqual(SheetStub.requests().count, 0)
        XCTAssertNil(latest)
        XCTAssertEqual(readersMade, 0, "and the frame reader isn't opened either")

        // Once it's up, the scrub still in progress gets its still.
        provider.playbackStarted()
        try await waitUntil { latest?.sourceTime == 25 }
        XCTAssertEqual(loads, 1)
        XCTAssertEqual(SheetStub.requests().count, 1)
        provider.endInteraction()

        // A reload of the same file keeps its sheets but still waits for
        // its own first frame before touching the network again.
        provider.endSession(keepingSheets: true)
        SheetStub.configure { _ in (200, jpeg) }
        provider.activate(try Self.spec(), sheets: source, startSourceTime: 75)
        provider.begin(atSourceTime: 25)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(loads, 1)
        XCTAssertEqual(SheetStub.requests().count, 0)
        XCTAssertNil(latest, "the kept sheet isn't used before the first frame either")
        provider.playbackStarted()
        XCTAssertEqual(latest?.sourceTime, 25, "and answers the waiting scrub at once after it")
        await provider.endSession()?.value
    }

    func testWithoutSheetsTheFrameReaderAlsoWaitsForTheFirstFrame() async throws {
        var readersMade = 0
        let controller = try VividPlaybackController()
        let provider = VividScrubPreviewProvider(engine: controller.engine, makeReader: { _ in
            readersMade += 1
            return nil
        })
        provider.activate(try Self.spec())
        provider.begin(atSourceTime: 15)
        provider.request(atSourceTime: 25)
        XCTAssertEqual(readersMade, 0)
        provider.playbackStarted()
        XCTAssertEqual(readersMade, 1, "the scrub in progress is picked up once the first frame is up")
        await provider.endSession()?.value
    }

    func testAScrubWaitingOnASheetListThatNeverComesGoesToTheFrameReader() async throws {
        var readersMade = 0
        let controller = try VividPlaybackController()
        let provider = VividScrubPreviewProvider(engine: controller.engine, makeReader: { _ in
            readersMade += 1
            return nil
        })
        provider.activate(try Self.spec(), sheets: .init(key: "none") { nil })
        provider.begin(atSourceTime: 15)
        provider.playbackStarted()
        XCTAssertEqual(readersMade, 0, "the list is asked first")
        try await waitUntil { readersMade == 1 }
        await provider.endSession()?.value
    }

    func testAFastDragFetchesOneSheetAtATimeAndEndsOnTheNewestTarget() async throws {
        let jpeg = try XCTUnwrap(Self.sheetJPEG(columns: 4, rows: 2, cell: 20))
        SheetStub.configure { _ in (200, jpeg) }
        let sheets = try XCTUnwrap(Self.sheets(count: 64, columns: 4, rows: 2))
        let controller = try VividPlaybackController()
        // Only a target's own fetch decodes a sheet; the neighbours either
        // side are only downloaded. So the decodes are the target fetches.
        var decoded: [Int] = []
        var releaseFirst: CheckedContinuation<Void, Never>?
        defer {
            releaseFirst?.resume()
            releaseFirst = nil
        }
        let provider = VividScrubPreviewProvider(
            engine: controller.engine,
            makeStore: { sheets in
                let store = ScrubPreviewSheetStore(sheets: sheets, session: Self.stubSession())
                store.willDecode = { sheet in
                    decoded.append(sheet)
                    if decoded.count == 1 { await withCheckedContinuation { releaseFirst = $0 } }
                }
                return store
            },
            makeReader: { _ in nil }
        )
        var latest: VividScrubPreviewProvider.Preview?
        provider.onPreview = { latest = $0 }
        // Target fetches as the provider starts them, before the store
        // sees them; neighbour prefetches go straight to the store.
        var fetches: [Int] = []
        var finishedFetches = 0
        provider.willFetchSheet = { fetches.append($0) }
        provider.didFinishSheetFetch = { _ in finishedFetches += 1 }
        provider.activate(try Self.spec(), sheets: .init(key: sheets.key) { sheets })
        provider.playbackStarted()
        provider.begin(atSourceTime: 5)
        // The first target's sheet is held mid-decode while the drag runs on.
        try await waitUntil { releaseFirst != nil }
        for target in stride(from: 85.0, through: 565, by: 80) {
            provider.request(atSourceTime: target)
        }
        XCTAssertEqual(fetches, [0], "no target fetch starts while one is running")
        XCTAssertEqual(decoded, [0])
        releaseFirst?.resume()
        releaseFirst = nil
        try await waitUntil { latest?.sourceTime == 565 }
        // Every fetch started has been handled, so none is still on its way.
        try await waitUntil { finishedFetches == fetches.count }
        XCTAssertEqual(Self.level(of: try XCTUnwrap(latest).image), Self.level(forCell: 0), accuracy: 12)
        XCTAssertEqual(fetches, [0, 7], "no sheet the drag only passed through was fetched for it")
        XCTAssertEqual(decoded, [0, 7])
        await provider.endSession()?.value
    }

    func testAFailedSheetGivesNoStillAndDoesNotStopTheNextOne() async throws {
        let jpeg = try XCTUnwrap(Self.sheetJPEG(columns: 4, rows: 2, cell: 20))
        SheetStub.configure { request in
            request.url?.lastPathComponent == "0.jpg" ? (500, Data()) : (200, jpeg)
        }
        let sheets = try XCTUnwrap(Self.sheets(count: 16, columns: 4, rows: 2))
        let (provider, _) = try makeProvider()
        var latest: VividScrubPreviewProvider.Preview?
        provider.onPreview = { latest = $0 }
        provider.activate(try Self.spec(), sheets: .init(key: sheets.key) { sheets })
        provider.playbackStarted()
        provider.begin(atSourceTime: 5)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(latest?.sourceTime == 5 ? latest : nil, "no sheet still for the failed sheet")
        provider.request(atSourceTime: 95)
        try await waitUntil { latest?.sourceTime == 95 }
        await provider.endSession()?.value
    }

    func testAScrubRightAfterAReloadIsAnsweredWhileTheOldFetchIsStillRunning() async throws {
        let jpeg = try XCTUnwrap(Self.sheetJPEG(columns: 4, rows: 2, cell: 20))
        let gate = DispatchSemaphore(value: 0)
        SheetStub.configure { _ in
            Self.hold(gate)
            return (200, jpeg)
        }
        let sheets = try XCTUnwrap(Self.sheets(count: 8, columns: 4, rows: 2))
        let (provider, _) = try makeProvider()
        var latest: VividScrubPreviewProvider.Preview?
        provider.onPreview = { latest = $0 }
        let source = VividScrubPreviewProvider.SheetSource(key: sheets.key) { sheets }
        provider.activate(try Self.spec(), sheets: source)
        provider.playbackStarted()
        provider.begin(atSourceTime: 15)
        try await waitUntil { SheetStub.requests().count == 1 }

        // The same file loads again with the sheet still downloading, and
        // a scrub starts and holds on one target.
        provider.endSession(keepingSheets: true)
        provider.activate(try Self.spec(), sheets: source)
        provider.playbackStarted()
        provider.begin(atSourceTime: 35)
        XCTAssertNil(latest, "the download is still held")
        gate.signal()
        try await waitUntil { latest?.sourceTime == 35 }
        XCTAssertEqual(SheetStub.requests().count, 1, "the running download is shared")
        await provider.endSession()?.value
    }

    // MARK: - Helpers

    private func makeProvider() throws -> (VividScrubPreviewProvider, VividPlaybackController) {
        let controller = try VividPlaybackController()
        // No frame reader, so nothing here opens the stream.
        let provider = VividScrubPreviewProvider(
            engine: controller.engine,
            makeStore: { ScrubPreviewSheetStore(sheets: $0, session: Self.stubSession()) },
            makeReader: { _ in nil }
        )
        return (provider, controller)
    }

    /// Throws once the wait runs out, so nothing after it runs on a state
    /// that never came.
    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("timed out", file: file, line: line)
        throw TimedOut()
    }

    private struct TimedOut: Error {}

    /// Holds a stub reply until the test lets it go, or for ten seconds at
    /// most, so a test that stops early never leaves a reply blocked.
    nonisolated private static func hold(_ gate: DispatchSemaphore) {
        _ = gate.wait(timeout: .now() + 10)
    }

    private static func spec() throws -> VividLoadSpec {
        try VividLoadSpec(directURL: URL(string: "https://media.example.invalid/video.mkv")!, headers: [:],
                          startPosition: 0, audioOnly: false)
    }

    private static func sheets(
        count: Int, columns: Int, rows: Int, sheetCount: Int? = nil, interval: Int = 10_000,
        headers: [String: String] = [:], key: String = "test"
    ) -> ScrubPreviewSheets? {
        let needed = columns > 0 && rows > 0 ? (max(count, 1) + columns * rows - 1) / (columns * rows) : 1
        let urls = (0..<(sheetCount ?? needed)).map { URL(string: "https://media.example.invalid/sheets/\($0).jpg")! }
        return ScrubPreviewSheets(key: key, intervalMilliseconds: interval, columns: columns, rows: rows,
                                  thumbnailCount: count, sheetURLs: urls, headers: headers, expiresAt: nil)
    }

    private static func stubSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SheetStub.self]
        return URLSession(configuration: configuration)
    }

    /// Each cell is a flat grey of its own, so a crop can be told apart.
    private static func level(forCell cell: Int) -> Double {
        Double(20 + cell * 28)
    }

    private static func sheetImage(columns: Int, rows: Int, cell: Int) -> CGImage? {
        sheetJPEG(columns: columns, rows: rows, cell: cell).flatMap { UIImage(data: $0)?.cgImage }
    }

    private static func sheetJPEG(columns: Int, rows: Int, cell: Int) -> Data? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: columns * cell, height: rows * cell)
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.95) { context in
            for index in 0..<(columns * rows) {
                UIColor(white: level(forCell: index) / 255, alpha: 1).setFill()
                context.fill(CGRect(x: (index % columns) * cell, y: (index / columns) * cell, width: cell, height: cell))
            }
        }
    }

    /// The grey level at the middle of an image, 0 to 255.
    private static func level(of image: CGImage) -> Double {
        var pixel = [UInt8](repeating: 0, count: 4)
        // The context draws into the buffer, so it's made, drawn into and
        // read inside the one scope where the buffer's address holds.
        return pixel.withUnsafeMutableBytes { buffer -> Double in
            guard let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                          bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return -1 }
            context.interpolationQuality = .none
            let width = CGFloat(image.width), height = CGFloat(image.height)
            context.draw(image, in: CGRect(x: -width / 2, y: -height / 2, width: width, height: height))
            return Double(buffer[0])
        }
    }
}

private final class SheetStub: URLProtocol {
    typealias Reply = (Int, Data)

    private struct State {
        var handler: (@Sendable (URLRequest) -> Reply)?
        var recorded: [URLRequest] = []
        /// When set, the body is this many chunks of zeros, a few milliseconds
        /// apart, instead of the handler's data.
        var chunkPlan: (count: Int, size: Int)?
        var declaredLength: Int?
        var sent = 0
        var stopped = false
        var finished = 0
        /// Moves on with every `configure`, so a reply held over from an
        /// earlier test never counts towards the next one.
        var generation = 0
    }

    private static let state = Mutex(State())
    private let isStopped = Mutex(false)

    static func configure(chunks: Int? = nil, chunkSize: Int = 0, declaredLength: Int? = nil,
                          _ body: @escaping @Sendable (URLRequest) -> Reply) {
        state.withLock {
            $0.handler = body
            $0.recorded = []
            $0.chunkPlan = chunks.map { ($0, chunkSize) }
            $0.declaredLength = declaredLength
            $0.sent = 0
            $0.stopped = false
            $0.finished = 0
            $0.generation += 1
        }
    }

    static func chunksSent() -> Int {
        state.withLock { $0.sent }
    }

    /// How many replies have been handed over in full.
    static func answered() -> Int {
        state.withLock { $0.finished }
    }

    static func wasStopped() -> Bool {
        state.withLock { $0.stopped }
    }

    static func requests() -> [URLRequest] {
        state.withLock { $0.recorded }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let request = request
        let (body, plan, declared, generation) = Self.state.withLock { state in
            state.recorded.append(request)
            return (state.handler, state.chunkPlan, state.declaredLength, state.generation)
        }
        guard let body, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        // Each request is answered on its own thread, so a reply a test
        // holds back can't hold up the others. URLProtocol isn't Sendable,
        // but this stub answers from other threads on purpose.
        nonisolated(unsafe) let stub = self
        Thread.detachNewThread {
            stub.respond(body(request), url: url, plan: plan, declared: declared, generation: generation)
        }
    }

    private func respond(_ reply: Reply, url: URL, plan: (count: Int, size: Int)?, declared: Int?, generation: Int) {
        let (status, data) = reply
        var headers = ["Content-Type": "image/jpeg"]
        if let declared { headers["Content-Length"] = String(declared) }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        guard let plan else {
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
            Self.state.withLock {
                if generation == $0.generation { $0.finished += 1 }
            }
            return
        }
        // As in `startLoading`, the chunks go out from another thread on purpose.
        nonisolated(unsafe) let stub = self
        DispatchQueue.global().async {
            for _ in 0..<plan.count {
                Thread.sleep(forTimeInterval: 0.02)
                let halted = stub.isStopped.withLock { $0 }
                if halted { return }
                stub.client?.urlProtocol(stub, didLoad: Data(count: plan.size))
                Self.state.withLock { $0.sent += 1 }
            }
            stub.client?.urlProtocolDidFinishLoading(stub)
        }
    }

    override func stopLoading() {
        isStopped.withLock { $0 = true }
        Self.state.withLock { $0.stopped = true }
    }
}
