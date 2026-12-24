import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// A chosen OpenSubtitles file is checked off the main thread, and one that
/// arrives after the viewer has moved on is dropped.
@MainActor
final class OpenSubtitlesPickTests: XCTestCase {
    /// Whether each parse ran on the main thread, in order.
    private final class ParseLog: @unchecked Sendable {
        private let lock = NSLock()
        private var onMainThread: [Bool] = []
        var parses: [Bool] { lock.withLock { onMainThread } }
        func parsingStarted() {
            let main = Thread.isMainThread
            lock.withLock { onMainThread.append(main) }
        }
    }

    private let data = Data("1\n00:00:01,000 --> 00:00:05,000\nHello\n".utf8)
    private let result = OpenSubtitleResult(id: 37, name: "Film", language: "en", hearingImpaired: false)
    private let sidecarID = SubtitleTrackIdSpace.makeSidecarTrackId(urlIndex: 3)

    func testAChosenFileIsCheckedOffTheMainThread() async {
        let log = ParseLog()
        let data = data
        let isReadable = await VividSubtitleLoader.$debugParsingStarted.withValue({ log.parsingStarted() }) {
            await OpenSubtitlesClient.checkReadable(data)
        }
        XCTAssertTrue(isReadable)
        XCTAssertEqual(log.parses, [false])
        let noCues = await OpenSubtitlesClient.checkReadable(Data("an arrow --> and no times\n".utf8))
        XCTAssertFalse(noCues, "it looks like a subtitle file but has none in it")
    }

    func testOffPickedSinceStandsAndTheFileIsNotParsedOnArrival() throws {
        let model = try PlayerPolishFixture.make(in: self).model
        let context = try XCTUnwrap(model.openSubtitleContext)
        let picks = model.subtitlePickCount
        model.disableSubtitles()
        let log = ParseLog()
        try VividSubtitleLoader.$debugParsingStarted.withValue({ log.parsingStarted() }) {
            XCTAssertThrowsError(try model.useOpenSubtitle(result, data: data, expected: context, pickCount: picks)) {
                XCTAssertTrue($0 is CancellationError, "dropped quietly")
            }
        }
        XCTAssertEqual(log.parses, [])
        XCTAssertTrue(model.openSubtitleFiles.entries.isEmpty)
        XCTAssertNil(model.selectedSubtitleId)
    }

    func testAnotherTrackPickedSinceStands() throws {
        let model = try PlayerPolishFixture.make(in: self).model
        let context = try XCTUnwrap(model.openSubtitleContext)
        let sidecar = try mountSidecar(in: model)
        let picks = model.subtitlePickCount
        model.selectSubtitle(sidecar)
        XCTAssertThrowsError(try model.useOpenSubtitle(result, data: data, expected: context, pickCount: picks)) {
            XCTAssertTrue($0 is CancellationError)
        }
        XCTAssertEqual(model.selectedSubtitleId, sidecarID)
        XCTAssertTrue(model.openSubtitleFiles.entries.isEmpty)
    }

    func testAFileForAnEarlierLoadOrAClosedPlayerIsDropped() throws {
        let model = try PlayerPolishFixture.make(in: self).model
        let context = try XCTUnwrap(model.openSubtitleContext)
        let picks = model.subtitlePickCount
        func assertDropped(_ why: String) {
            XCTAssertThrowsError(try model.useOpenSubtitle(result, data: data, expected: context, pickCount: picks), why) {
                guard case OpenSubtitlesError.context = $0 else { return XCTFail("\(why): \($0)") }
            }
            XCTAssertTrue(model.openSubtitleFiles.entries.isEmpty, why)
        }
        model.streamLoadGeneration &+= 1
        assertDropped("the next episode loaded")
        model.cleanup()
        assertDropped("the player closed")
    }

    /// Vivid putting a subtitle back when a translation ends isn't the viewer
    /// picking one, so a file they chose meanwhile still arrives.
    func testASubtitlePutBackAfterATranslationIsNotAPick() async throws {
        let model = try PlayerPolishFixture.make(in: self).model
        _ = try mountSidecar(in: model)
        var session = SiloSubtitleTranslation.Session(fileID: 42, targetLanguage: "en", previousSubtitleID: sidecarID)
        session.jobLost()
        model.siloTranslation = session
        model.selectedSubtitleId = SiloSubtitleTranslation.liveTrackID
        let picks = model.subtitlePickCount
        await model.siloTranslationResultTimedOut(generation: model.siloTranslationGeneration)
        XCTAssertEqual(model.selectedSubtitleId, sidecarID, "the earlier subtitle is back")
        XCTAssertEqual(model.subtitlePickCount, picks)
    }

    // MARK: Helpers

    private func mountSidecar(in model: PlayerViewModel) throws -> PlayerTrack {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("vivid-opensubtitles-pick-test-\(UUID().uuidString).srt")
        try data.write(to: file)
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        model.vividPlaybackController.addExternalSubtitleTrack(
            ExternalSubtitleTrack(url: file, name: "English", language: "en", formatHint: "srt"), appTrackID: sidecarID)
        model.adoptVividInventory()
        return try XCTUnwrap(model.subtitleTracks.first { $0.trackId == sidecarID })
    }
}
