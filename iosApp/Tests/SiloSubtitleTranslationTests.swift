import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Translated subtitles from a Silo server: which tracks can be translated,
/// the request and its answers, the realtime events, the state of one
/// translation, and the live track the engine draws its lines from.
@MainActor
final class SiloSubtitleTranslationTests: XCTestCase {
    private typealias Translation = SiloSubtitleTranslation

    private func item(_ index: Int, source: String, codec: String = "srt", language: String? = "ja",
                      label: String? = nil, hearingImpaired: Bool = false) -> PlaybackV3SubtitleInventoryItem {
        PlaybackV3SubtitleInventoryItem(
            trackId: "file:42:subtitle:\(index)", combinedIndex: index, source: source, codec: codec,
            language: language, label: label, forced: false, default: false, hearingImpaired: hearingImpaired,
            delivery: "sidecar", url: "/stream/session-1/subtitles/\(index).vtt?file_id=42", fontBundleUrl: nil)
    }

    private func payload(_ json: String) throws -> PlaybackRealtimePayload {
        try JSONDecoder().decode(PlaybackRealtimePayload.self, from: Data(json.utf8))
    }

    private func job(_ json: String) throws -> Translation.Job {
        try SiloRequestsCoding.decoder.decode(Translation.Job.self, from: Data(json.utf8))
    }

    private func session(job id: String? = "7") throws -> Translation.Session {
        var session = Translation.Session(fileID: 42, targetLanguage: "en", previousSubtitleID: 3)
        if let id { _ = session.begin(try job(#"{"id": "\#(id)", "status": "pending"}"#)) }
        return session
    }

    // MARK: - Sources

    func testOnlyTextTracksSiloCanReadAreOffered() {
        let inventory = [
            item(0, source: "external", codec: "srt"),
            item(1, source: "external", codec: "ass"),
            item(2, source: "embedded", codec: "ass"),
            item(3, source: "embedded", codec: "hdmv_pgs_subtitle"),
            item(4, source: "downloaded", codec: "webvtt", language: "fr", hearingImpaired: true),
            item(5, source: "downloaded", codec: "sub"),
            item(-1, source: "external", codec: "srt"),
        ]
        let sources = Translation.sources(in: inventory)
        XCTAssertEqual(sources.map(\.combinedIndex), [0, 2, 4],
                       "SubRip and WebVTT files and the file's own text streams; no ASS files and no pictures")
        XCTAssertEqual(sources[2].language, "fr")
        XCTAssertTrue(sources[2].row.isHearingImpaired)
        XCTAssertFalse(sources[1].row.isExternal, "an embedded stream reads as the file's own")
    }

    func testTheDefaultLanguageFollowsTheSubtitleSettingThenVividsLanguage() {
        func language(followsSystem: Bool = false, system: [String] = [], preferred: String, app: String = "de") -> String {
            Translation.defaultTargetLanguage(followsSystemCaptions: followsSystem, systemLanguages: system,
                                              preferredSubtitleLanguage: preferred, appLanguage: app)
        }
        XCTAssertEqual(language(preferred: "fr"), "fr")
        XCTAssertEqual(language(preferred: PlaybackPrefSentinel.none), "de", "no subtitle language: Vivid's own")
        XCTAssertEqual(language(preferred: PlaybackPrefSentinel.originalLanguage), "de")
        XCTAssertEqual(language(followsSystem: true, system: ["ja", "en"], preferred: "fr"), "ja",
                       "the device's caption language while Vivid follows the device")
        XCTAssertEqual(language(followsSystem: true, preferred: "fr"), "de")
        XCTAssertEqual(language(preferred: "", app: ""), "en")
    }

    // MARK: - Requests

    func testTheRequestNamesTheTrackByItsPlanIndexAndTheSessionForLiveLines() throws {
        let source = try XCTUnwrap(Translation.sources(in: [item(4, source: "embedded", codec: "subrip")]).first)
        let request = Translation.StartRequest(fileID: 42, source: source, targetLanguage: " en ",
                                               sessionID: "session-1", position: 612.5)
        let body = try JSONSerialization.jsonObject(with: SiloRequestsCoding.encoder.encode(request)) as? [String: Any]
        XCTAssertEqual(body?["media_file_id"] as? String, "42", "Silo's IDs are strings on the wire")
        XCTAssertEqual(body?["kind"] as? String, "translate")
        XCTAssertEqual(body?["source_index"] as? Int, 4)
        XCTAssertEqual(body?["source_language"] as? String, "ja")
        XCTAssertEqual(body?["target_language"] as? String, "en")
        XCTAssertEqual(body?["session_id"] as? String, "session-1")
        XCTAssertEqual(body?["start_position"] as? Double, 612.5)
        XCTAssertEqual(Translation.StartRequest(fileID: 42, source: source, targetLanguage: "en",
                                                sessionID: "s", position: -.infinity).startPosition, 0)
    }

    func testAnswersDecode() throws {
        let decoder = SiloRequestsCoding.decoder
        let start = try decoder.decode(Translation.StartResponse.self, from: Data("""
        {"job": {"id": "7", "media_file_id": "42", "kind": "translate", "source_index": 4, "status": "running",
                 "progress": 0.35, "progress_message": "Translating", "result_subtitle_id": null},
         "live_delivery_attached": true}
        """.utf8))
        XCTAssertEqual(start.job.jobID, 7)
        XCTAssertEqual(start.liveDeliveryAttached, true)
        XCTAssertFalse(start.job.isCompleted)
        let done = try job(#"{"id": "7", "status": "completed", "progress": 1, "result_subtitle_id": "15"}"#)
        XCTAssertTrue(done.isCompleted)
        XCTAssertEqual(done.storedSubtitleID, 15)
        XCTAssertTrue(try job(#"{"id": "7", "status": "cancelled"}"#).isFailed)
        XCTAssertTrue(try decoder.decode(Translation.Status.self,
                                         from: Data(#"{"state": "enabled", "enabled": true, "transcribe_enabled": false}"#.utf8)).enabled)
    }

    func testWhyARequestWasRefused() {
        XCTAssertEqual(Translation.StartFailure(HTTPError.http(statusCode: 429, body: nil)), .limitReached)
        XCTAssertEqual(Translation.StartFailure(HTTPError.http(statusCode: 503, body: nil)), .unavailable)
        XCTAssertEqual(Translation.StartFailure(HTTPError.http(statusCode: 404, body: nil)), .other,
                       "a 404 here is a playback session Silo no longer has")
        XCTAssertEqual(Translation.StartFailure(URLError(.timedOut)), .other)
        // The status check: only a server that has no such route, or refuses
        // this profile, is off. An expired token or a dropped connection may
        // pass, so it stays unknown and is asked again.
        XCTAssertEqual(Translation.enabledAfterStatusFailure(HTTPError.http(statusCode: 404, body: nil)), false)
        XCTAssertEqual(Translation.enabledAfterStatusFailure(HTTPError.http(statusCode: 403, body: nil)), false)
        XCTAssertNil(Translation.enabledAfterStatusFailure(HTTPError.http(statusCode: 401, body: nil)))
        XCTAssertNil(Translation.enabledAfterStatusFailure(URLError(.notConnectedToInternet)))
    }

    // MARK: - Realtime events

    func testEventsAreReadFromTheirPayloads() throws {
        let started = try payload(#"{"session_id": "s", "file_id": 42, "job_id": 7, "track_key": "live:7", "language": "en", "total_cues": 120}"#)
        XCTAssertEqual(Translation.event(.subtitleTranslationStarted, payload: started, fileID: 42),
                       .started(jobID: 7, total: 120, language: "en", label: nil))
        XCTAssertNil(Translation.event(.subtitleTranslationStarted, payload: started, fileID: 9), "another file's job")
        XCTAssertNil(Translation.event(.subtitleReady, payload: started, fileID: 42))

        let cues = try payload("""
        {"file_id": 42, "job_id": 7, "done": 2, "total": 120, "cues": [
          {"start": 10, "end": 12.5, "text": "Hello"},
          {"start": 13, "end": 13, "text": "no time on screen"},
          {"start": "bad", "end": 15, "text": "not a number"},
          {"start": 14, "end": 16, "text": "<i>There</i>"}]}
        """)
        XCTAssertEqual(Translation.event(.subtitleTranslationCues, payload: cues, fileID: 42),
                       .lines(jobID: 7, lines: [.init(start: 10, end: 12.5, text: "Hello"),
                                                .init(start: 14, end: 16, text: "<i>There</i>")], done: 2, total: 120))

        let completed = try payload("""
        {"file_id": 42, "job_id": 7, "subtitle_id": 15, "language": "en",
         "track": {"track_id": "file:42:subtitle:6", "combined_index": 6, "source": "downloaded", "codec": "srt",
                   "language": "en", "label": "AI", "forced": false, "default": false, "hearing_impaired": false,
                   "delivery": "sidecar", "url": "/stream/s/subtitles/6.vtt?file_id=42&downloaded_subtitle_id=15"}}
        """)
        guard case .completed(let jobID, let storedID, let track)? =
            Translation.event(.subtitleTranslationCompleted, payload: completed, fileID: 42) else {
            return XCTFail("the completed event wasn't read")
        }
        XCTAssertEqual(jobID, 7)
        XCTAssertEqual(storedID, 15)
        XCTAssertEqual(track?.combinedIndex, 6)

        let failed = try payload(#"{"file_id": 42, "job_id": 7, "message": "The AI provider refused the request"}"#)
        XCTAssertEqual(Translation.event(.subtitleTranslationFailed, payload: failed, fileID: 42),
                       .failed(jobID: 7, message: "The AI provider refused the request"))
    }

    // MARK: - One translation

    func testExtremeLineCountsStayWithinTheLiveProgressRange() throws {
        var session = try session()
        _ = session.apply(.lines(jobID: 7, lines: [], done: .max, total: 1))
        XCTAssertEqual(session.percent, 99)
        _ = session.apply(.lines(jobID: 7, lines: [], done: .min, total: 1))
        XCTAssertEqual(session.percent, 0)
    }

    func testLinesBecomeCuesAndCountTowardsProgress() throws {
        var session = try session()
        XCTAssertNil(session.percent, "nothing is known until Silo says")
        XCTAssertEqual(Translation.progressLabel(percent: session.percent), "Translating…")
        XCTAssertEqual(session.apply(.started(jobID: 7, total: 4, language: "en", label: nil)), .progress)
        XCTAssertEqual(session.percent, 0)
        let lines = [Translation.Line(start: 10, end: 12, text: "Hello"),
                     Translation.Line(start: 12, end: 14, text: "<i>there</i>")]
        XCTAssertEqual(session.apply(.lines(jobID: 7, lines: lines, done: 2, total: 4)), .lines)
        XCTAssertEqual(session.percent, 50)
        XCTAssertEqual(Translation.progressLabel(percent: session.percent), "Translating… 50%")
        XCTAssertEqual(session.cues.map(\.id), [0, 1])
        XCTAssertEqual(session.cues.map(\.startTime), [10, 12])
        guard case .richText(let runs) = session.cues[1].body else { return XCTFail("styling is read like a file's") }
        XCTAssertEqual(runs.first?.isItalic, true)
        // Lines near the playhead come first, so later ones may be earlier.
        XCTAssertEqual(session.apply(.lines(jobID: 7, lines: [.init(start: 1, end: 2, text: "Before")], done: 4, total: 4)), .lines)
        XCTAssertEqual(session.cues.map(\.startTime), [10, 12, 1], "arrival order, so earlier cues keep their place")
        XCTAssertEqual(session.percent, 99, "short of 100 until the stored subtitle is in")
        XCTAssertEqual(session.apply(.lines(jobID: 8, lines: lines, done: 1, total: 9)), .none, "another job's lines")
        XCTAssertEqual(session.cues.count, 3)
    }

    func testEventsAheadOfTheRequestsAnswerAreKept() throws {
        var session = try session(job: nil)
        XCTAssertEqual(session.apply(.started(jobID: 7, total: 2, language: "en", label: nil)), .none)
        XCTAssertEqual(session.apply(.lines(jobID: 7, lines: [.init(start: 1, end: 2, text: "Early")], done: 1, total: 2)), .none)
        XCTAssertEqual(session.apply(.started(jobID: 3, total: 50, language: "fr", label: nil)), .none)
        XCTAssertTrue(session.cues.isEmpty)
        let changes = session.begin(try job(#"{"id": "7", "status": "running", "progress": 0.05}"#))
        XCTAssertEqual(changes, [.progress, .progress, .lines, .none], "the job, then each held event; job 3's is dropped")
        XCTAssertEqual(session.cues.count, 1)
        XCTAssertEqual(session.percent, 50)
        XCTAssertEqual(session.begin(try job(#"{"id": "9", "status": "running"}"#)), [], "answered once")
    }

    func testTheJobsOwnStateCoversWhatNoEventSaid() throws {
        var session = try session()
        XCTAssertEqual(session.apply(try job(#"{"id": "7", "status": "running", "progress": 0.41}"#)), .progress)
        XCTAssertEqual(session.percent, 41, "another session's job reports its progress only when asked")
        XCTAssertEqual(session.apply(try job(#"{"id": "7", "status": "running", "progress": 0.41}"#)), .none)
        XCTAssertEqual(session.apply(try job(#"{"id": "8", "status": "failed"}"#)), .none)
        XCTAssertEqual(session.apply(try job(#"{"id": "7", "status": "completed", "result_subtitle_id": "15"}"#)),
                       .completed(storedSubtitleID: 15, track: nil))
        XCTAssertTrue(session.isFinishing)
        XCTAssertEqual(session.storedSubtitleID, 15)
        XCTAssertEqual(session.apply(.failed(jobID: 7, message: "late")), .none, "nothing follows the end")
        // The event can arrive after the job said it finished, and only the
        // event names the stored subtitle's row, so it still goes through.
        let stored = item(6, source: "downloaded", language: "en")
        XCTAssertEqual(session.apply(.completed(jobID: 7, storedSubtitleID: 15, track: stored)),
                       .completed(storedSubtitleID: 15, track: stored))
        XCTAssertEqual(session.apply(.completed(jobID: 7, storedSubtitleID: 15, track: nil)), .none)
        XCTAssertEqual(session.apply(.completed(jobID: 8, storedSubtitleID: 99, track: stored)), .none, "another job's")

        // Silo no longer has the job: the row stops counting and nothing
        // more is applied, but the lines it has stay.
        var lost = try self.session()
        _ = lost.apply(.lines(jobID: 7, lines: [.init(start: 1, end: 2, text: "Kept")], done: 1, total: 4))
        lost.jobLost()
        XCTAssertTrue(lost.isFinishing)
        XCTAssertNil(lost.storedSubtitleID)
        XCTAssertEqual(lost.cues.count, 1)

        var failing = try self.session()
        XCTAssertEqual(failing.apply(try job(#"{"id": "7", "status": "failed", "error_message": "Out of credit"}"#)),
                       .failed(message: "Out of credit"))
        var reused = Translation.Session(fileID: 42, targetLanguage: "en", previousSubtitleID: nil)
        XCTAssertEqual(reused.begin(try job(#"{"id": "5", "status": "completed", "result_subtitle_id": "11"}"#)),
                       [.completed(storedSubtitleID: 11, track: nil)], "a translation Silo already made is done at once")
    }

    // MARK: - The live track

    func testTheEngineDrawsALiveTracksLinesAsTheyArrive() throws {
        let controller = try VividPlaybackController()
        let id = Translation.liveTrackID
        controller.addLiveSubtitleTrack(
            ExternalSubtitleTrack(url: URL(string: "vivid-live-translation://42")!, language: "en"), appTrackID: id)
        XCTAssertTrue(controller.containsSubtitle(appTrackID: id))
        let track = try XCTUnwrap(controller.engine.subtitleTracks.first { controller.appSubtitleID(forVividID: $0.id) == id })
        XCTAssertTrue(track.isExternal)
        XCTAssertFalse(track.isNativelyRenderedSubtitle, "the overlay draws it, with the viewer's styling")

        XCTAssertTrue(controller.hasLoadedExternalSubtitle(appTrackID: id), "a live track has nothing to fetch")
        XCTAssertFalse(controller.hasLoadedExternalSubtitle(appTrackID: 12), "a track that was never added")
        controller.selectSubtitleTrack(id: id)
        XCTAssertTrue(controller.engine.subtitleCues.isEmpty)
        var session = try session()
        _ = session.apply(.lines(jobID: 7, lines: [.init(start: 0, end: 5, text: "Now"),
                                                   .init(start: 30, end: 32, text: "Later")], done: 2, total: 9))
        controller.setLiveSubtitleCues(session.cues, appTrackID: id)
        XCTAssertEqual(controller.engine.subtitleCues.map(\.startTime), [0], "the line at the playhead shows at once")

        controller.removeLiveSubtitleTrack(appTrackID: id)
        XCTAssertFalse(controller.containsSubtitle(appTrackID: id))
        XCTAssertNil(controller.engine.activeSubtitleTrackIndex, "it was showing, so subtitles go off with it")
        XCTAssertTrue(controller.engine.subtitleCues.isEmpty)
        controller.setLiveSubtitleCues(session.cues, appTrackID: id)
        XCTAssertTrue(controller.engine.subtitleCues.isEmpty, "lines for a track that's gone are dropped")
    }

    // MARK: - The player

    func testThePlayerOffersNothingWithoutASiloSessionThatTranslates() async throws {
        let model = PlayerViewModel()
        model.siloTranslationEnabled = true
        XCTAssertTrue(model.siloTranslationSources.isEmpty, "no Silo stream is playing")
        XCTAssertNil(model.siloTranslationProgressLabel(for: Translation.liveTrackID))
        model.siloTranslation = try session()
        XCTAssertEqual(model.siloTranslationProgressLabel(for: Translation.liveTrackID), "Translating…")
        XCTAssertNil(model.siloTranslationProgressLabel(for: 3), "only the live track's row says it")
        model.handleSiloTranslationEvent(.subtitleTranslationStarted, payload: try payload(#"{"file_id": 42, "job_id": 7, "total_cues": 10}"#))
        model.handleSiloTranslationEvent(.subtitleTranslationCues, payload: try payload(
            #"{"file_id": 42, "job_id": 7, "done": 3, "total": 10, "cues": [{"start": 1, "end": 2, "text": "Hi"}]}"#))
        XCTAssertEqual(model.siloTranslationProgressLabel(for: Translation.liveTrackID), "Translating… 30%")
        XCTAssertEqual(model.siloTranslation?.cues.count, 1)
        model.siloTranslationLanguageChoice = "fr"
        XCTAssertEqual(model.siloTranslationTargetLanguage, "fr")
        model.endSiloTranslation()
        XCTAssertNil(model.siloTranslation)
        model.cleanup()
        await model.waitForCleanupCompletion()
    }
}
