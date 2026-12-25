import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// The quality choices in a Silo plan, in JSON as Silo's Go code writes it:
/// a zero bitrate is left out, and v2 leaves Original out of the list. And
/// the quality each server is asked for when a file is named.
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

    // MARK: - A file asked for by name

    /// Auto and Original as Settings saves them, and as a start asks for them.
    private let ownQualities: [(saved: String, asked: String?)] = [
        (ApplePlaybackQuality.autoId, nil), (ApplePlaybackQuality.originalId, ApplePlaybackQuality.originalId),
    ]

    /// File 1 is 2560x1440, which Silo labels 1080p, and was last played.
    /// File 2 is 4K, and file 3's resolution isn't known.
    private func film() throws -> WatchDetail {
        let versions = [(1, #""1080p""#, 12_000), (2, #""2160p""#, 60_000), (3, "null", 1_000)].map {
            #"{"fileId":\#($0),"resolution":\#($1),"codecVideo":"hevc","codecAudio":"aac","hdr":false,"#
                + #""container":"mkv","fileSize":9,"duration":3600,"bitrate":\#($2)}"#
        }.joined(separator: ",")
        return try JSONDecoder().decode(WatchDetail.self, from: Data(#"""
        {"contentId":"film","type":"movie","title":"Film","versions":[\#(versions)],
         "userData":{"played":false,"positionSeconds":900,"lastFileId":1,"lastResolution":"1080p"}}
        """#.utf8))
    }

    private func start(file: Int?, resuming: Bool = false, saved: String, pick: String? = nil) -> Bridge.StartRequest {
        var request = Bridge.StartRequest(contentId: "film", startFromBeginning: true)
        request.preferredFileId = file
        request.prefersLastUsedVersion = resuming
        request.preferredQualityOverride = pick
        // Stands in for the saved quality, whatever this device has.
        request.mobileDataQuality = SavedQuality(id: saved, fallbackMode: nil, bitrateKbps: nil)
        return request
    }

    private func resolve(
        _ request: Bridge.StartRequest, _ metadata: Bridge.StartMetadata, provider: MediaServerProvider,
        negotiated: Bridge.NegotiatedStart? = nil
    ) async throws -> Bridge.ResolvedStart {
        let bridge = Bridge()
        await bridge.startAs(profile: "test-profile")
        return try await bridge.resolveStart(request, prepared: Bridge.PreparedStart(
            request: request,
            stamp: .init(contentId: "film", provider: provider, profileId: nil, serverAddress: nil, networkGeneration: 0),
            preparedAt: 0, metadata: metadata, negotiated: negotiated), attempt: UUID())
    }

    private func siloPlan(_ request: Bridge.StartRequest) async throws -> Bridge.SiloStartPlan {
        let resolved = try await resolve(request, .silo(try film()), provider: .silo)
        guard case .silo(let plan) = resolved.route else { throw CancellationError() }
        return plan
    }

    /// Named, or resumed from Continue Watching, the file goes as it is on
    /// Auto and Original. Asked for by its 1080p label, Silo would encode the
    /// 1440p one down.
    func testAFileAskedForByNameKeepsAutoAndOriginal() async throws {
        let offered = try plan([Self.unknownBitrate, Self.rung]).availableQualities
        for (saved, quality) in ownQualities {
            for (request, file) in [
                (start(file: 1, saved: saved), 1), (start(file: 2, saved: saved), 2), (start(file: 3, saved: saved), 3),
                (start(file: nil, resuming: true, saved: saved), 1),
            ] {
                let plan = try await siloPlan(request)
                XCTAssertEqual(plan.version.fileId, file)
                XCTAssertEqual(plan.quality, quality, "file \(file) on \(saved)")
                XCTAssertNil(plan.bitrateKbps)
                XCTAssertEqual(
                    Quality.activeProtocolV3QualityId(
                        requestedQualityId: plan.quality, availableQualities: offered, isSiloV2: true),
                    saved, "the menu marks the viewer's own quality")
            }
        }
    }

    /// A 4K file picked by hand still beats an old lower setting, and a
    /// quality picked in the player is sent as it is.
    func testALowerSavedQualityAndAPickAreAsBefore() async throws {
        let picked = try await siloPlan(start(file: 2, saved: "720p"))
        XCTAssertEqual(picked.quality, "2160p")
        let automatic = try await siloPlan(start(file: nil, saved: "1080p"))
        XCTAssertEqual(automatic.version.fileId, 1)
        XCTAssertEqual(automatic.quality, "1080p")
        let mode = try await siloPlan(start(file: 2, saved: Quality.autoId, pick: capped.rawValue))
        XCTAssertEqual(mode.quality, capped.rawValue)
        XCTAssertEqual(mode.bitrateKbps, capped.maximumKbps)
    }

    /// Emby and Jellyfin show the quality their PlaybackInfo was asked for.
    /// An answer prepared for the viewer's own quality is only used when the
    /// start asks for that too.
    func testEmbyAndJellyfinNegotiateForTheViewersOwnQuality() async throws {
        let detail = try film()
        let url = try XCTUnwrap(URL(string: "https://media.example.test"))
        let stream = StreamRequest(url: url, headers: [:], serverUrl: url.absoluteString)
        let user = "11111111111111111111111111111111"
        let emby = EmbyConnection(serverURL: url.absoluteString, token: "test-token", userID: user, identity: nil)
        let jellyfin = JellyfinConnection(serverURL: url.absoluteString, token: "test-token", userID: user, identity: nil)
        for (saved, quality) in ownQualities {
            let answer = PreparedPlayback(
                watchDetail: detail, selectedVersion: detail.versions[0],
                session: PlaybackSessionResponse(
                    sessionId: "one", userId: nil, profileId: nil, mediaFileId: 1, playMethod: "DirectPlay", position: 0,
                    isPaused: false, streamUrl: "", audioTrackIndex: nil, durationSeconds: 3_600, subtitleUrls: nil,
                    playbackInfo: nil),
                activeQualityId: quality ?? Quality.autoId)
            let key = PlaybackStartPreparation.DecisionKey(
                fileId: 1, startPosition: 0, audioOrdinal: nil, subtitleIndex: nil, burnInSubtitleIndex: nil,
                quality: quality, bitrateKbps: nil)
            let request = start(file: 1, saved: saved)

            let onEmby = try await resolve(
                request, .emby(.init(connection: emby, raw: [:], detail: detail)), provider: .emby,
                negotiated: Bridge.NegotiatedStart(key: key, prepared: answer, playback: .emby(EmbyPlayback(
                    connection: emby, itemID: "film", sourceID: "file", playSessionID: "one", stream: stream,
                    method: "DirectPlay", audioIndex: nil, subtitleIndex: nil, position: 0))))
            XCTAssertEqual(onEmby.preparedUse, .decision, saved)

            let onJellyfin = try await resolve(
                request, .jellyfin(.init(connection: jellyfin, raw: [:], detail: detail)), provider: .jellyfin,
                negotiated: Bridge.NegotiatedStart(key: key, prepared: answer, playback: .jellyfin(JellyfinPlayback(
                    connection: jellyfin, itemID: "film", sourceID: "file", playSessionID: "one", stream: stream,
                    method: "DirectPlay", audioIndex: nil, subtitleIndex: nil, position: 0))))
            XCTAssertEqual(onJellyfin.preparedUse, .decision, saved)
        }
    }
}

private extension PlaybackSessionBridge {
    func startAs(profile: String) { debugStartProfileId = profile }
}
