import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// The quality choices in a Silo plan, in JSON as Silo's Go code writes it:
/// a zero bitrate is left out, and v2 leaves Original out of the list.
@MainActor
final class SiloQualityChoiceTests: XCTestCase {
    private typealias Quality = ApplePlaybackQuality
    private typealias Bridge = PlaybackSessionBridge

    private let capped = PlaybackFallbackMode.fullHD

    // MARK: - Silo's answers

    /// The menu entry for a lower version Silo has no bitrate for.
    private static let unknownBitrate =
        #"{"label":"1080p","display_name":"1080p","height":1080,"preserves_source":false}"#
    private static let rung =
        #"{"label":"720p-high","display_name":"720p High","height":720,"bitrate_kbps":4000,"preserves_source":false}"#
    private static let original =
        #"{"label":"original","height":2160,"bitrate_kbps":60000,"preserves_source":true}"#

    /// A playable decision for file 2 on a session. v2 writes file ids as
    /// strings and its own media paths.
    private func decision(_ qualities: [String], isV2: Bool = true) -> Data {
        let id = isV2 ? #""2""# : "2"
        return Data(#"""
        {"protocol_version":3,"server_features":["playback_plan_v3","header_authenticated_media_v1"],
         "outcome":"playable","session_id":"session",
         "playback_plan":{
           "protocol_version":3,"plan_id":"plan:next","plan_attempt_key":"v3:next","session_id":"session",
           "expires_at":"2030-01-01T00:00:00Z","delivery":"original_http",
           "stream":{"url":"\#(isV2 ? "/api/v2" : "")/stream/session","protocol":"http_progressive","container":"mkv",
             "mime_type":"video/x-matroska","headers":{},"header_refresh":"none"},
           "timeline":{"source_start_seconds":0,"stream_origin_seconds":0,"player_start_seconds":0,
             "timeline_offset_seconds":0,"can_seek_anywhere":true,"seek_restoration":"player_position"},
           "selected_tracks":{},"effective_recipe":{"video_codec":"hevc","width":3840,"height":2160},
           "claims":{
             "video":{"hdr10":false,"hdr10_plus":false,"hlg":false,"dolby_vision":false},
             "audio":{"passthrough":false,"atmos_preserved":false},
             "subtitles":{"ass_styling_preserved":false,"bitmap_overlay":false,"bitmap_sidecar":false}},
           "subtitle":{"mode":"off","inventory":[]},
           "transformations":[],"applied_quirks":[],"runtime_corrections":[],"degradation_warnings":[],
           "available_qualities":[\#(qualities.joined(separator: ","))],
           "decision_reason":"validated_original_playback",
           "requested_media_file_id":\#(id),"effective_media_file_id":\#(id),
           "source":{"media_file_id":\#(id),"hdr10_plus":false,"dv_enhancement_layer":"none"},
           "subtitle_fidelity_policy":"allow_simplified_rendering"}}
        """#.utf8)
    }

    private func plan(_ qualities: [String]) throws -> PlaybackV3Plan {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let converted = try SiloAPICompatibility.response(decision(qualities), path: "/api/v1/playback/start")
        // Decoded first: XCTUnwrap would record a refusal as a failure.
        let answer = try decoder.decode(PlaybackV3DecisionResponse.self, from: converted)
        return try XCTUnwrap(answer.playbackPlan)
    }

    /// What the player is handed after picking `quality` on a title that
    /// started on the 1080p mode, through Vivid's own client.
    private func pick(_ quality: String?, answer qualities: [String], isV2: Bool = true) async throws -> PreparedPlayback {
        var server = FakeSilo(saved: .init(file: 2, position: 0))
        server.isV2 = isV2
        server.start("session", file: 2, at: 0)
        server.replan = (decision(qualities, isV2: isV2), 2)
        FakeSiloTransport.server = server
        let live = try plan([Self.rung])
        let bridge = Bridge()
        await bridge.playSilo("session", on: try await FakeSiloTransport.api(in: self), attempt: .init(
            playbackAttemptId: "apple:fixture", planAttemptId: "apple-plan:fixture", planAttemptKey: "v3:live",
            triedPlanKeys: ["v3:live"], attemptCount: 1, clientQualityId: capped.rawValue, qualityIsServerOwned: false,
            bandwidthCapKbps: capped.maximumKbps, snapshot: ApplePlaybackV3Capabilities.snapshot(),
            serverFeatures: [PlaybackProtocolV3.planFeature], negotiatedAuthorizedMediaOrigins: false,
            plan: live, requestedFileId: 2))
        let detail = try JSONDecoder().decode(WatchDetail.self, from: Data(
            #"{"contentId":"film","type":"movie","title":"T","versions":[{"fileId":2}]}"#.utf8))
        let prepared = try await bridge.replanProtocolV3(
            watchDetail: detail, position: 60, classification: "quality_changed", message: "",
            operation: PlaybackProtocolV3.ReplanOperation.qualityChange, qualityPreference: quality)
        return try XCTUnwrap(prepared)
    }

    // MARK: - A bitrate Silo doesn't know

    func testAQualityWithoutABitrateKeepsThePlan() async throws {
        let plan = try plan([Self.unknownBitrate, Self.rung])
        XCTAssertEqual(plan.availableQualities.map(\.label), ["1080p", "720p-high"])

        let options = Quality.playbackOptions(serverQualities: plan.availableQualities, fallbackVersion: nil)
        XCTAssertEqual(options.map(\.labelWithBitrate), ["Auto (Recommended)", "1080p", "720p High (4 Mbps)"])
        XCTAssertNil(options[1].subtitle)

        // And in the answer to a change made while playing.
        let prepared = try await pick(Quality.autoId, answer: [Self.unknownBitrate])
        XCTAssertEqual(prepared.protocolV3?.plan.availableQualities.count, 1)
    }

    func testAnUnknownBitrateIsNeverACap() throws {
        let zero = Self.rung.replacingOccurrences(of: "4000", with: "0")
        let null = Self.rung.replacingOccurrences(of: "4000", with: "null")
        for entry in [Self.unknownBitrate, zero, null] {
            let qualities = try plan([entry]).availableQualities
            let label = try XCTUnwrap(qualities.first?.label)
            let sent = Quality.protocolV3Selection(requestedQualityId: label, availableQualities: qualities)
            XCTAssertNil(sent.bandwidthCapKbps, entry)
            XCTAssertEqual(sent.serverPreference, label)
        }
        let known = try plan([Self.rung]).availableQualities
        XCTAssertEqual(
            Quality.protocolV3Selection(requestedQualityId: "720p-high", availableQualities: known).bandwidthCapKbps, 4_000)
    }

    func testABitrateThatIsNotANumberIsStillRefused() {
        let wrong = Self.rung.replacingOccurrences(of: "4000", with: #""fast""#)
        XCTAssertThrowsError(try plan([wrong]))
    }

    // MARK: - Original on v2

    func testOriginalStaysChosenAndCarriesToTheNextEpisode() async throws {
        let prepared = try await pick(Quality.originalId, answer: [Self.rung])
        XCTAssertEqual(prepared.activeQualityId, Quality.originalId)
        XCTAssertEqual(prepared.bandwidthCap, .inEffect(nil), "the 1080p mode's cap is gone")

        let model = try PlayerPolishFixture.make(in: self).model
        model.activeQualityId = prepared.activeQualityId
        model.activeBandwidthCap = prepared.bandwidthCap
        XCTAssertEqual(model.selectedQualityChoiceID, Quality.originalId)
        var next = PlayerViewModel.LoadRequest(
            contentId: PlayerPolishFixture.nextContentId, preferredFileId: nil, preferredAudioTrackIndex: nil,
            preferredSubtitleTrackIndex: nil, preferredSidecarSubtitleTrackId: nil, startFromBeginning: false)
        model.carryQualityToNextItem(&next)
        XCTAssertEqual(next.preferredQualityOverride, Quality.originalId)
        XCTAssertEqual(next.carriedBandwidthCap, .inEffect(nil))
    }

    func testAutoAndCappedModesAreAsBeforeOnV2() async throws {
        let auto = try await pick(Quality.autoId, answer: [Self.rung])
        XCTAssertEqual(auto.activeQualityId, Quality.autoId)
        XCTAssertNil(Quality.nextEpisodeQualityOverride(activeQualityId: auto.activeQualityId))

        let fallback = try await pick(capped.fallbackID, answer: [Self.rung])
        XCTAssertEqual(fallback.activeQualityId, capped.fallbackID)
        XCTAssertEqual(fallback.bandwidthCap, .inEffect(capped.fallbackKbps))

        // Not offered, and not Original: Auto.
        let gone = try await pick("480p", answer: [Self.rung])
        XCTAssertEqual(gone.activeQualityId, Quality.autoId)
    }

    func testV1StillMarksOriginalFromItsList() async throws {
        let listed = try await pick(Quality.originalId, answer: [Self.original, Self.rung], isV2: false)
        XCTAssertEqual(listed.activeQualityId, Quality.originalId)
        let missing = try await pick(Quality.originalId, answer: [Self.rung], isV2: false)
        XCTAssertEqual(missing.activeQualityId, Quality.autoId)
    }

    /// A chosen file of unknown resolution asks for Original on the viewer's
    /// behalf, which mustn't become a choice of theirs.
    func testOriginalSentForAutoIsKeptAsAuto() {
        let kept = { Bridge.startedQualityId(Quality.originalId, standsInForAuto: $0, isSiloV2: $1) }
        XCTAssertEqual(kept(true, true), Quality.autoId)
        XCTAssertEqual(kept(false, true), Quality.originalId)
        XCTAssertEqual(kept(true, false), Quality.originalId, "v1 is as before")
        XCTAssertEqual(Bridge.startedQualityId(nil, standsInForAuto: false, isSiloV2: true), Quality.autoId)
    }
}
