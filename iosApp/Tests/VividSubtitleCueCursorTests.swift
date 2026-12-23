import Combine
import UIKit
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

@MainActor
final class VividSubtitleCueCursorTests: XCTestCase {
    private func cue(_ id: Int, _ start: Double, _ end: Double) -> SubtitleCue {
        SubtitleCue(id: id, startTime: start, endTime: end, body: .text("Cue \(id)"))
    }

    private func assertEquivalent(_ cues: [SubtitleCue], times: [Double],
                                  file: StaticString = #filePath, line: UInt = #line) {
        let cursor = VividSubtitleCueCursor(cues)
        for time in times {
            let expected = cues.indices.filter { cues[$0].startTime <= time && time < cues[$0].endTime }
            let actual = cursor.selection(at: time)
            XCTAssertEqual(actual.offsets, expected, "At \(time)", file: file, line: line)
            XCTAssertEqual(actual.cues.map(\.id), expected.map { cues[$0].id }, file: file, line: line)
        }
    }

    func testUnsortedOverlapsGapsAndExactBoundariesMatchOriginalFilter() {
        let cues = [cue(7, 5, 9), cue(7, 1, 8), cue(2, 1, 3), cue(3, 3, 5),
                    cue(4, 4, 4), cue(5, 12, 14), cue(6, 9, 8)]
        let times = [-1.0, 0, 1, 1, 2.999, 3, 4, 5, 7.999, 8, 9, 10, 12, 14]
        assertEquivalent(cues, times: times + times.reversed())
    }

    func testLongCueSurvivesManyShortOverlappingCuesAndSeeks() {
        let cues = [cue(0, 0, 10_000)] + (1...1_000).map { cue($0, Double($0), Double($0) + 0.5) }
        let times = stride(from: 0.0, through: 1_001, by: 0.5).map { $0 }
        assertEquivalent(cues, times: times + [9_999, 10_000, 500.25, 2.1, 900.5, 0])
    }

    func testDeterministicMixedTimelineMatchesOriginalFilter() {
        var state: UInt64 = 0x5eed
        func next(_ bound: UInt64) -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1
            return Double((state >> 32) % bound) / 10
        }
        let cues = (0..<600).map { index -> SubtitleCue in
            let start = next(6_000)
            return cue(index % 17, start, start + next(400))
        }
        let jumps = (0..<1_000).map { _ in next(6_500) }
        assertEquivalent(cues, times: jumps.sorted() + jumps)
    }

    func testEmptyInvalidAndNonFiniteInputsMatchOriginalFilter() {
        let times: [Double] = [-.infinity, -1, 0, 1, 2, .infinity, .nan, 1, 0]
        assertEquivalent([], times: times)
        assertEquivalent([cue(0, .nan, 4), cue(1, 0, .nan), cue(2, -.infinity, 2),
                          cue(3, 1, .infinity), cue(4, 2, 1), cue(5, 1, 1)], times: times)
    }

    func testCueBodiesAndPlacementArePreserved() throws {
        let image = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        }.cgImage)
        let run = SubtitleTextRun(text: "Styled", color: SubtitleColor(r: 12, g: 34, b: 56), isBold: true)
        let placement = SubtitleTextPlacement(alignment: 8, position: CGPoint(x: 10, y: 20))
        let cues = [SubtitleCue(id: 0, startTime: 0, endTime: 2, body: .richText([run]), placement: placement),
                    SubtitleCue(id: 1, startTime: 0, endTime: 2,
                                body: .image(SubtitleImage(cgImage: image, position: .zero, canvasSize: CGSize(width: 2, height: 2))))]
        let result = VividSubtitleCueCursor(cues).selection(at: 1).cues
        guard case .richText(let runs) = result[0].body, case .image(let bitmap) = result[1].body else {
            return XCTFail("Cue bodies were changed")
        }
        XCTAssertEqual(runs[0].text, run.text)
        XCTAssertEqual(runs[0].color, run.color)
        XCTAssertTrue(runs[0].isBold)
        XCTAssertEqual(result[0].placement?.position, placement.position)
        XCTAssertEqual(result[0].placement?.alignment, placement.alignment)
        XCTAssertTrue(bitmap.cgImage === image)
    }

    func testParsedSRTAndWebVTTMatchOriginalFilter() async throws {
        for (ext, text) in [
            ("srt", "1\r\n00:00:01,000 --> 00:00:03,000\r\n<b>One</b> &amp; two\r\n\r\n2\r\n00:00:02,500 --> 00:00:04,000\r\nOverlap\r\n"),
            ("vtt", "WEBVTT\n\n00:01.000 --> 00:03.000 align:start\nOne &amp; two\n\n00:02.500 --> 00:04.000\nOverlap\n")
        ] {
            let file = try fixture(text, extension: ext)
            defer { try? FileManager.default.removeItem(at: file) }
            let document = try await VividSubtitleLoader.load(ExternalSubtitleTrack(url: file))
            guard case .cues(let cues) = document else { return XCTFail("Expected text cues") }
            XCTAssertEqual(cues.count, 2)
            assertEquivalent(cues, times: [0, 1, 2.5, 3, 4, 2.5, 1, 0])
        }
    }

    func testSubtitlesOffDoNotRepublishEmptySelections() {
        let engine = VividEngine()
        defer { engine.stop() }
        var primaryUpdates = 0
        var secondaryUpdates = 0
        let primary = engine.$subtitleCues.dropFirst().sink { _ in primaryUpdates += 1 }
        let secondary = engine.$secondarySubtitleCues.dropFirst().sink { _ in secondaryUpdates += 1 }
        defer { primary.cancel(); secondary.cancel() }
        for step in 0..<1_000 { engine.debugReceivePlaybackTime(Double(step) / 100) }
        engine.clearSubtitle()
        engine.clearSecondarySubtitle()
        XCTAssertEqual(primaryUpdates, 0)
        XCTAssertEqual(secondaryUpdates, 0)
    }

    func testUnchangedCuePublishesOnceAcrossThousandClockUpdates() async throws {
        let engine = VividEngine()
        defer { engine.stop() }
        let file = try fixture("1\n00:00:00,000 --> 00:00:10,000\nCaption\n")
        defer { try? FileManager.default.removeItem(at: file) }
        let track = engine.addExternalSubtitleTrack(ExternalSubtitleTrack(url: file))
        try await waitForSubtitles(engine)
        var updates: [[String]] = []
        let subscription = engine.$subtitleCues.dropFirst().sink { updates.append(self.texts($0)) }
        defer { subscription.cancel() }
        engine.selectSubtitleTrack(index: track.id)
        for step in 0..<1_000 { engine.debugReceivePlaybackTime(Double(step) / 100) }
        XCTAssertEqual(updates, [["Caption"]])
        engine.debugReceivePlaybackTime(10)
        engine.debugReceivePlaybackTime(11)
        XCTAssertEqual(updates, [["Caption"], []])
    }

    func testTrackSwitchWithSameCueIDsPublishesNewText() async throws {
        let engine = VividEngine()
        defer { engine.stop() }
        let first = try fixture("1\n00:00:00,000 --> 00:00:10,000\nFirst\n")
        let second = try fixture("1\n00:00:00,000 --> 00:00:10,000\nSecond\n")
        defer { try? FileManager.default.removeItem(at: first); try? FileManager.default.removeItem(at: second) }
        let one = engine.addExternalSubtitleTrack(ExternalSubtitleTrack(url: first))
        let two = engine.addExternalSubtitleTrack(ExternalSubtitleTrack(url: second))
        try await waitForSubtitles(engine)
        engine.debugReceivePlaybackTime(1)
        engine.selectSubtitleTrack(index: one.id)
        XCTAssertEqual(texts(engine.subtitleCues), ["First"])
        engine.selectSubtitleTrack(index: two.id)
        XCTAssertEqual(texts(engine.subtitleCues), ["Second"])
        engine.selectSubtitleTrack(index: 42) // Embedded/native tracks have no overlay cues.
        XCTAssertTrue(engine.subtitleCues.isEmpty)
    }

    func testDualSubtitlesDelaysAndBackwardSeeksStayIndependent() async throws {
        let engine = VividEngine()
        defer { engine.stop() }
        let first = try fixture("1\n00:00:01,000 --> 00:00:03,000\nPrimary\n\n2\n00:00:02,000 --> 00:00:04,000\nOverlap\n")
        let second = try fixture("1\n00:00:02,000 --> 00:00:05,000\nSecondary\n")
        defer { try? FileManager.default.removeItem(at: first); try? FileManager.default.removeItem(at: second) }
        let one = engine.addExternalSubtitleTrack(ExternalSubtitleTrack(url: first))
        let two = engine.addExternalSubtitleTrack(ExternalSubtitleTrack(url: second))
        try await waitForSubtitles(engine)
        engine.selectSubtitleTrack(index: one.id)
        engine.selectSecondarySubtitleTrack(index: two.id)
        let primaryCues = VividSubtitleLoader.parse(try String(contentsOf: first, encoding: .utf8))
        let secondaryCues = VividSubtitleLoader.parse(try String(contentsOf: second, encoding: .utf8))
        for delay in [0, 1_000, -1_000, 0] {
            engine.applySubtitleSettings(appearance: .default, delayMilliseconds: delay)
            for time in [0.0, 1, 2, 3, 4, 5, 20, 2.5, 1, 0] {
                engine.debugReceivePlaybackTime(time)
                let clock = time - Double(delay) / 1_000
                XCTAssertEqual(texts(engine.subtitleCues), texts(primaryCues.filter { $0.startTime <= clock && clock < $0.endTime }))
                XCTAssertEqual(texts(engine.secondarySubtitleCues), texts(secondaryCues.filter { $0.startTime <= clock && clock < $0.endTime }))
            }
        }
        engine.debugReceivePlaybackTime(2.5)
        engine.clearSubtitle()
        XCTAssertTrue(engine.subtitleCues.isEmpty)
        XCTAssertEqual(texts(engine.secondarySubtitleCues), ["Secondary"])
        engine.clearSecondarySubtitle()
        XCTAssertTrue(engine.secondarySubtitleCues.isEmpty)
        engine.selectSubtitleTrack(index: one.id)
        XCTAssertEqual(texts(engine.subtitleCues), ["Primary", "Overlap"])
    }

    func testSameTrackInBothPositionsAndStopClearBoth() async throws {
        let engine = VividEngine()
        defer { engine.stop() }
        let file = try fixture("1\n00:00:01,000 --> 00:00:03,000\nCaption\n")
        defer { try? FileManager.default.removeItem(at: file) }
        let track = engine.addExternalSubtitleTrack(ExternalSubtitleTrack(url: file))
        engine.selectSubtitleTrack(index: track.id)
        engine.selectSecondarySubtitleTrack(index: track.id)
        engine.debugReceivePlaybackTime(2)
        try await waitForSubtitles(engine) // Selection made before the document finished loading.
        XCTAssertEqual(texts(engine.subtitleCues), ["Caption"])
        XCTAssertEqual(texts(engine.secondarySubtitleCues), ["Caption"])
        engine.stop()
        XCTAssertTrue(engine.subtitleCues.isEmpty)
        XCTAssertTrue(engine.secondarySubtitleCues.isEmpty)
        engine.debugReceivePlaybackTime(2)
        XCTAssertTrue(engine.subtitleCues.isEmpty)
        let replacement = engine.addExternalSubtitleTrack(ExternalSubtitleTrack(url: file))
        try await waitForSubtitles(engine)
        engine.selectSubtitleTrack(index: replacement.id)
        XCTAssertEqual(texts(engine.subtitleCues), ["Caption"])
        XCTAssertTrue(engine.secondarySubtitleCues.isEmpty)
    }

    func testFailedAndCancelledLoadsDoNotRestoreOldCues() async throws {
        let engine = VividEngine()
        defer { engine.stop() }
        let absent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("srt")
        let track = engine.addExternalSubtitleTrack(ExternalSubtitleTrack(url: absent))
        engine.selectSubtitleTrack(index: track.id)
        try await waitForSubtitles(engine)
        XCTAssertTrue(engine.subtitleCues.isEmpty)
        let file = try fixture("1\n00:00:00,000 --> 00:00:10,000\nCancelled\n")
        defer { try? FileManager.default.removeItem(at: file) }
        let cancelled = engine.addExternalSubtitleTrack(ExternalSubtitleTrack(url: file))
        engine.selectSubtitleTrack(index: cancelled.id)
        engine.stop() // Cancel before the loader's actor task can run.
        await Task.yield()
        engine.debugReceivePlaybackTime(1)
        XCTAssertTrue(engine.subtitleCues.isEmpty)
        XCTAssertTrue(engine.secondarySubtitleCues.isEmpty)
    }

    /// A server stream that starts partway through the film (a resumed or
    /// re-anchored remux) runs its clock from near zero, while a subtitle
    /// file's cues stay on the film's timeline. The file's cues are chosen
    /// on the film's clock: the engine's plus the track's timeline offset.
    func testFileCuesFollowTheMovieClockOnAnOffsetStream() async throws {
        let engine = VividEngine()
        defer { engine.stop() }
        let film = try fixture("1\n00:00:01,000 --> 00:00:03,000\nEarly\n\n2\n00:10:01,000 --> 00:10:03,000\nLate\n")
        let plain = try fixture("1\n00:00:01,000 --> 00:00:03,000\nPlain\n")
        defer { try? FileManager.default.removeItem(at: film); try? FileManager.default.removeItem(at: plain) }
        let offset = engine.addExternalSubtitleTrack(ExternalSubtitleTrack(url: film, nativeTimelineOffsetSeconds: 600))
        let zero = engine.addExternalSubtitleTrack(ExternalSubtitleTrack(url: plain))
        try await waitForSubtitles(engine)
        engine.selectSubtitleTrack(index: offset.id)
        engine.selectSecondarySubtitleTrack(index: zero.id)

        engine.debugReceivePlaybackTime(2)
        XCTAssertEqual(texts(engine.subtitleCues), ["Late"], "ten minutes and two seconds into the film")
        XCTAssertEqual(texts(engine.secondarySubtitleCues), ["Plain"], "a track with no offset is unchanged")
        engine.debugReceivePlaybackTime(3)
        XCTAssertTrue(engine.subtitleCues.isEmpty)
        // A seek back inside the stream.
        engine.debugReceivePlaybackTime(1.5)
        XCTAssertEqual(texts(engine.subtitleCues), ["Late"])
        engine.debugReceivePlaybackTime(0.5)
        XCTAssertTrue(engine.subtitleCues.isEmpty, "before the cue; the film's first cue is ten minutes behind")
        // The subtitle delay moves the same clock.
        engine.applySubtitleSettings(appearance: .default, delayMilliseconds: 1_000)
        engine.debugReceivePlaybackTime(1.5)
        XCTAssertTrue(engine.subtitleCues.isEmpty)
        engine.debugReceivePlaybackTime(2.5)
        XCTAssertEqual(texts(engine.subtitleCues), ["Late"])
        engine.applySubtitleSettings(appearance: .default, delayMilliseconds: 0)

        // As the second subtitle it follows the film's clock too.
        engine.selectSubtitleTrack(index: zero.id)
        engine.selectSecondarySubtitleTrack(index: offset.id)
        engine.debugReceivePlaybackTime(2)
        XCTAssertEqual(texts(engine.subtitleCues), ["Plain"])
        XCTAssertEqual(texts(engine.secondarySubtitleCues), ["Late"])

        // A replan to another offset is a new load with the file added again.
        engine.stop()
        let moved = engine.addExternalSubtitleTrack(ExternalSubtitleTrack(url: film, nativeTimelineOffsetSeconds: 0))
        try await waitForSubtitles(engine)
        engine.selectSubtitleTrack(index: moved.id)
        engine.debugReceivePlaybackTime(2)
        XCTAssertEqual(texts(engine.subtitleCues), ["Early"])
        engine.debugReceivePlaybackTime(602)
        XCTAssertEqual(texts(engine.subtitleCues), ["Late"])
    }

    /// The brightness follows the video that's playing: Lucid is sent
    /// HDR's when it turns out to be HDR, and SDR's again afterwards.
    /// (Dolby Vision needs a running core to be recognised, so
    /// `LucidSubtitleStyleTests` covers its brightness.)
    func testSubtitleBrightnessFollowsTheVideoFormat() {
        let engine = VividEngine()
        defer { engine.stop() }
        var appearance = SubtitleAppearance.default
        appearance.hdrBrightness = 60
        appearance.sdrBrightness = 80
        appearance.dolbyVisionBrightness = 40
        engine.applySubtitleSettings(appearance: appearance, delayMilliseconds: 0)
        XCTAssertEqual(engine.debugSubtitleStyle["avfoundation-sub-brightness"], "80")
        XCTAssertEqual(engine.debugEngineSubtitleBrightness, "80")
        for (gamma, isHDR) in [("pq", true), ("bt.1886", false), ("hlg", true)] {
            engine.debugReceiveProperty("video-out-params", value: ["gamma": gamma])
            XCTAssertEqual(engine.subtitleVideoRange, isHDR ? .hdr : .sdr, gamma)
            XCTAssertEqual(engine.debugSubtitleStyle["avfoundation-sub-brightness"], isHDR ? "60" : "80", gamma)
            XCTAssertEqual(engine.debugSubtitleStyle["sub-color"], "#FFFFFFFF", gamma)
        }
        // Going to the background takes the video output away. The level stays,
        // so the first subtitle on the way back isn't at SDR's.
        engine.debugReceiveProperty("video-out-params", value: nil)
        XCTAssertEqual(engine.subtitleVideoRange, .hdr)
        XCTAssertEqual(engine.debugSubtitleStyle["avfoundation-sub-brightness"], "60")
        XCTAssertEqual(engine.debugEngineSubtitleBrightness, "60")
        // Back to 100 has to be sent, since the core is at 60.
        engine.applySubtitleSettings(appearance: .default, delayMilliseconds: 0)
        XCTAssertEqual(engine.debugEngineSubtitleBrightness, "100")
        XCTAssertEqual(SubtitleVideoRange(.dolbyVision), .dolbyVision)
        engine.stop()
        XCTAssertEqual(engine.subtitleVideoRange, .sdr)
    }

    /// A file that can't be fetched says so and can be forgotten, so adding
    /// it again fetches it again. A file that loaded stays.
    func testFailedFileIsReportedAndCanBeAddedAgain() async throws {
        let engine = VividEngine()
        defer { engine.stop() }
        var failures: [Int] = []
        let subscription = engine.externalSubtitleFailed.sink { failures.append($0) }
        defer { subscription.cancel() }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("srt")
        defer { try? FileManager.default.removeItem(at: file) }
        let missing = engine.addExternalSubtitleTrack(ExternalSubtitleTrack(url: file))
        engine.selectSubtitleTrack(index: missing.id)
        try await waitForSubtitles(engine)
        XCTAssertEqual(failures, [missing.id])
        XCTAssertTrue(engine.subtitleTracks.contains { $0.id == missing.id }, "listed until its owner forgets it")

        XCTAssertTrue(engine.removeExternalSubtitleTrack(id: missing.id))
        XCTAssertFalse(engine.subtitleTracks.contains { $0.id == missing.id })
        XCTAssertNil(engine.activeSubtitleTrackIndex)
        XCTAssertFalse(engine.removeExternalSubtitleTrack(id: missing.id), "already gone")

        try "1\n00:00:00,000 --> 00:00:10,000\nCaption\n".write(to: file, atomically: true, encoding: .utf8)
        let retried = engine.addExternalSubtitleTrack(ExternalSubtitleTrack(url: file))
        XCTAssertNotEqual(retried.id, missing.id)
        try await waitForSubtitles(engine)
        engine.selectSubtitleTrack(index: retried.id)
        engine.debugReceivePlaybackTime(1)
        XCTAssertEqual(texts(engine.subtitleCues), ["Caption"])
        XCTAssertEqual(failures, [missing.id], "a file that loads reports nothing")
        XCTAssertFalse(engine.removeExternalSubtitleTrack(id: retried.id), "a loaded file stays")
        XCTAssertEqual(texts(engine.subtitleCues), ["Caption"])
    }

    /// A busy server (503) is asked once more after its Retry-After, within
    /// bounds; nothing else is retried.
    func testOnlyABusyServerIsAskedAgain() {
        XCTAssertEqual(VividSubtitleLoader.retryDelay(status: 503, retryAfter: "5"), 5)
        XCTAssertEqual(VividSubtitleLoader.retryDelay(status: 503, retryAfter: " 0 "), 0)
        XCTAssertEqual(VividSubtitleLoader.retryDelay(status: 503, retryAfter: "3600"), 10, "never a long wait")
        XCTAssertEqual(VividSubtitleLoader.retryDelay(status: 503, retryAfter: nil), 2)
        XCTAssertEqual(VividSubtitleLoader.retryDelay(status: 503, retryAfter: "Wed, 21 Oct 2026 07:28:00 GMT"), 2)
        XCTAssertEqual(VividSubtitleLoader.retryDelay(status: 503, retryAfter: "-4"), 2)
        for status in [200, 401, 404, 429, 500, 502, 504] {
            XCTAssertNil(VividSubtitleLoader.retryDelay(status: status, retryAfter: "5"), "\(status)")
        }
    }

    private func fixture(_ text: String, extension ext: String = "srt") throws -> URL {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
        try text.write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    private func waitForSubtitles(_ engine: VividEngine) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while engine.isLoadingSubtitles && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertFalse(engine.isLoadingSubtitles, "Subtitle loading did not finish")
    }

    private func texts(_ cues: [SubtitleCue]) -> [String] {
        cues.map { if case .text(let text) = $0.body { return text }; return "Non-text cue" }
    }
}

/// The overlay draws external text files the way libass draws an embedded
/// track: the same tags, overlapping cues stacked, and the same rectangle.
@MainActor
final class VividSubtitleOverlayLayoutTests: XCTestCase {
    private func runs(_ raw: String) -> [SubtitleTextRun] {
        guard case .richText(let runs) = VividSubtitleLoader.textCue(raw).0 else { return [] }
        return runs
    }

    func testSubRipTagsBecomeStyledRuns() {
        let styled = runs("<i>Off screen</i> and <b>loud</b>\n<u>under</u> <s>gone</s>")
        XCTAssertEqual(styled.map(\.text), ["Off screen", " and ", "loud", "\n", "under", " ", "gone"])
        XCTAssertEqual(styled.map(\.isItalic), [true, false, false, false, false, false, false])
        XCTAssertEqual(styled.map(\.isBold), [false, false, true, false, false, false, false])
        XCTAssertTrue(styled[4].isUnderlined)
        XCTAssertTrue(styled[6].isStruckThrough)

        let coloured = runs("<font color=\"#FF8000\">Amber <b>bold</b></font> <font color=red>red</font> <font color='#0f0'>green</font>")
        XCTAssertEqual(coloured.map(\.text), ["Amber ", "bold", " ", "red", " ", "green"])
        XCTAssertEqual(coloured[0].color, SubtitleColor(r: 255, g: 128, b: 0))
        XCTAssertEqual(coloured[1].color, SubtitleColor(r: 255, g: 128, b: 0))
        XCTAssertTrue(coloured[1].isBold)
        XCTAssertNil(coloured[2].color)
        XCTAssertEqual(coloured[3].color, SubtitleColor(r: 255, g: 0, b: 0))
        XCTAssertEqual(coloured[5].color, SubtitleColor(r: 0, g: 255, b: 0))
    }

    /// Unknown tags are dropped, entities decoded once, and an ASS alignment
    /// moves the cue instead of showing as text.
    func testOtherTagsAndAlignment() {
        let (body, placement) = VividSubtitleLoader.textCue("{\\an8}<v Narrator><c.yellow>Up top</c> &amp;lt; &amp; &lt;3")
        guard case .text(let text) = body else { return XCTFail("Unstyled text should stay plain") }
        XCTAssertEqual(text, "Up top &lt; & <3")
        XCTAssertEqual(placement?.alignment, 8)
        XCTAssertNil(placement?.position)
        let (literal, none) = VividSubtitleLoader.textCue("{laughs} 3 < 4")
        guard case .text(let kept) = literal else { return XCTFail("Expected plain text") }
        XCTAssertEqual(kept, "{laughs} 3 < 4")
        XCTAssertNil(none)
    }

    func testParsedFileKeepsStylingAndAlignment() {
        let cues = VividSubtitleLoader.parse("1\n00:00:01,000 --> 00:00:03,000\n{\\an8}<i>Hello</i>\n")
        XCTAssertEqual(cues.count, 1)
        XCTAssertEqual(cues.first?.placement?.alignment, 8)
        guard case .richText(let runs) = cues.first?.body else { return XCTFail("Expected styled runs") }
        XCTAssertEqual(runs.map(\.text), ["Hello"])
        XCTAssertTrue(runs[0].isItalic)
    }

    /// Overlapping cues stack instead of drawing over each other. As in
    /// libass, the first keeps its place at the edge, so at the bottom the
    /// latest is on top and at the top it's underneath.
    func testOverlappingCuesStackLikeLibass() {
        let first = SubtitleCue(id: 0, startTime: 1, endTime: 9, body: .text("First"))
        let later = SubtitleCue(id: 1, startTime: 3, endTime: 9, body: .text("Later"))
        let raised = SubtitleCue(id: 2, startTime: 3, endTime: 9, body: .text("Sign"),
                                 placement: SubtitleTextPlacement(alignment: 8))
        let placed = SubtitleCue(id: 3, startTime: 3, endTime: 9, body: .text("Placed"),
                                 placement: SubtitleTextPlacement(position: CGPoint(x: 0.5, y: 0.5)))
        let bottom = VividSubtitleOverlay.cueStacks([later, first, raised, placed], position: .bottom)
        XCTAssertEqual(bottom.map(\.alignment), [nil, 8])
        XCTAssertEqual(bottom[0].cues.map(\.id), [1, 0])
        XCTAssertEqual(bottom[1].cues.map(\.id), [2])
        let top = VividSubtitleOverlay.cueStacks([later, first], position: .top)
        XCTAssertEqual(top[0].cues.map(\.id), [0, 1])
    }

    /// Text is laid out in the fitted picture at its display shape, so an
    /// anamorphic picture isn't treated as its stored size, and Zoom doesn't
    /// push the text off screen.
    func testSubtitleRectUsesTheDisplayedShape() {
        let engine = VividEngine()
        defer { engine.stop() }
        engine.debugReceiveProperty("video-params", value: [
            "w": Int64(720), "h": Int64(480), "par": 1.185, "dw": Int64(853), "dh": Int64(480)
        ] as [String: Any])
        XCTAssertEqual(engine.softwareDisplaySize, CGSize(width: 853, height: 480))
        engine.videoGravity = .resizeAspectFill
        let rect = VividSubtitleOverlay.subtitleRect(surface: CGSize(width: 874, height: 402),
                                                     picture: engine.softwareDisplaySize)
        XCTAssertEqual(rect.height, 402, accuracy: 0.01)
        XCTAssertEqual(rect.width, 402 * 853 / 480, accuracy: 0.01)
        XCTAssertEqual(rect.midX, 437, accuracy: 0.01)
    }
}
