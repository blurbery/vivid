import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// The Reason row in the player's Stats: why the server converts a stream.
@MainActor
final class PlaybackConversionReasonTests: XCTestCase {
    private typealias Delivery = PlaybackProtocolV3.PlanDelivery

    // MARK: - Silo

    /// A plan for a 4K, 60 Mbps source, sent at `height` lines.
    private func plan(_ decision: String, delivery: String = Delivery.transcodeHLS, height: Int = 2_160,
                      bitrate: Int? = 60_000) throws -> PlaybackV3Plan {
        let base = PlaybackEndFixtures.plan(sessionId: "fixture", durationSeconds: 3_600, delivery: delivery)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(base)) as? [String: Any])
        json["decisionReason"] = decision
        var source = try XCTUnwrap(json["source"] as? [String: Any])
        source["height"] = 2_160
        source["bitrateKbps"] = bitrate
        json["source"] = source
        var recipe = try XCTUnwrap(json["effectiveRecipe"] as? [String: Any])
        recipe["height"] = height
        json["effectiveRecipe"] = recipe
        return try JSONDecoder().decode(PlaybackV3Plan.self, from: JSONSerialization.data(withJSONObject: json))
    }

    private func silo(_ decision: String, delivery: String = Delivery.transcodeHLS, height: Int = 2_160,
                      quality: String = "auto", cap: CarriedBandwidthCap = .inEffect(nil)) throws -> PlaybackConversionReason? {
        PlaybackConversionReason.silo(plan: try plan(decision, delivery: delivery, height: height),
                                      qualityID: quality, bandwidthCap: cap)
    }

    func testSiloCodesVividKnows() throws {
        XCTAssertEqual(try silo("quality_auto_source"), .videoFormat)
        XCTAssertEqual(try silo("audio_adaptation", delivery: Delivery.remuxProgressive), .audioFormat)
        XCTAssertEqual(try silo("hls_audio_adaptation", delivery: Delivery.remuxHLS), .audioFormat)
        XCTAssertEqual(try silo("subtitle_burn_in_required"), .subtitles)
        XCTAssertEqual(try silo("quality_device_limit", height: 1_080), .resolution)
    }

    func testOtherSiloCodesAndDirectPlayShowNothing() throws {
        for code in ["container_normalization", "hls_packaging_required", "copy_routes_exhausted", "a_code_from_later", ""] {
            XCTAssertNil(try silo(code), code)
        }
        XCTAssertNil(try silo("validated_original_playback", delivery: Delivery.originalHTTP))
        XCTAssertNil(try silo("quality_fixed_rung", delivery: Delivery.originalHTTP, quality: "2160p"))
    }

    /// Silo sends the same code when the file already fits the chosen
    /// quality and only its format needs converting.
    func testAChosenSiloQualityIsNamedOnlyWhenItLowersTheFile() throws {
        XCTAssertEqual(try silo("quality_fixed_rung", height: 1_080, quality: "1080p", cap: .inEffect(10_000)), .selectedQuality)
        XCTAssertEqual(try silo("quality_fixed_rung", quality: "2160p", cap: .inEffect(20_000)), .selectedQuality)
        XCTAssertEqual(try silo("quality_fixed_rung", quality: "2160p", cap: .inEffect(nil)), .videoFormat)
        XCTAssertEqual(try silo("quality_fixed_rung", height: 2_159, quality: "2160p", cap: .inEffect(80_000)), .videoFormat)
        XCTAssertNil(try silo("quality_fixed_rung", quality: "2160p", cap: .savedSetting))
    }

    func testSiloFiguresThatSayNothingGiveNoReason() throws {
        XCTAssertNil(try silo("quality_fixed_rung", height: 0, quality: "2160p"))
        XCTAssertEqual(try silo("quality_fixed_rung", height: .max, quality: "2160p"), .videoFormat)
        for bitrate in [nil, 0] as [Int?] {
            let plan = try plan("quality_fixed_rung", bitrate: bitrate)
            XCTAssertNil(PlaybackConversionReason.silo(plan: plan, qualityID: "2160p", bandwidthCap: .inEffect(20_000)))
        }
    }

    func testASiloBitrateLimitNamesItsOwnerOnlyWhenKnown() throws {
        XCTAssertEqual(try silo("quality_bandwidth_cap", cap: .inEffect(nil)), .serverLimit, "Vivid asked for no cap")
        XCTAssertEqual(try silo("quality_bandwidth_cap", quality: "1080p", cap: .inEffect(10_000)), .selectedQuality)
        XCTAssertEqual(try silo("quality_bandwidth_cap", cap: .inEffect(10_000)), .bitrateLimit, "Auto names no quality")
        XCTAssertEqual(try silo("quality_bandwidth_cap", quality: "2160p", cap: .inEffect(80_000)), .bitrateLimit)
        XCTAssertEqual(try silo("quality_bandwidth_cap", cap: .savedSetting), .bitrateLimit)
    }

    // MARK: - Emby and Jellyfin

    /// A 4K source, through the request each core really sends.
    private func mediaServer(_ codes: String?, bitrate: Int? = 60_000_000, bitrateKbps: Int? = nil, quality: String? = nil,
                             drawsSubtitle: Bool = false) -> [PlaybackConversionReason?] {
        var source: [String: Any] = ["Id": "source-1", "MediaStreams": [
            ["Type": "Video", "Index": 0, "Codec": "hevc", "Width": 3_840, "Height": 2_160] as [String: Any],
        ]]
        source["Bitrate"] = bitrate
        let transcode = ServerHLSTranscode(hevc: true, hdrDisplay: true, audioChannels: 6)
        let bodies = [
            EmbyPlayback.playbackInfoBody(userID: "user", sourceID: "source-1", start: 0, audioIndex: nil, subtitleIndex: nil,
                                          bitrateKbps: bitrateKbps, source: source, quality: quality, device: .declared,
                                          transcode: transcode, serverVersion: "4.9.0.0"),
            JellyfinPlayback.playbackInfoBody(userID: "user", sourceID: "source-1", start: 0, audioIndex: nil, subtitleIndex: nil,
                                              bitrateKbps: bitrateKbps, source: source, quality: quality, device: .declared,
                                              transcode: transcode, serverVersion: "10.11.0"),
        ]
        let url = "/videos/1/master.m3u8?MediaSourceId=source-1" + (codes.map { "&TranscodeReasons=" + $0 } ?? "")
        return bodies.map {
            PlaybackConversionReason.mediaServer(transcodingURL: url, body: $0, source: source, qualityID: quality,
                                                 drawsSubtitle: drawsSubtitle)
        }
    }

    func testMediaServerCodesVividKnows() {
        XCTAssertEqual(mediaServer("VideoCodecNotSupported"), [.videoFormat, .videoFormat])
        XCTAssertEqual(mediaServer("VideoRangeTypeNotSupported"), [.videoFormat, .videoFormat])
        XCTAssertEqual(mediaServer("AudioCodecNotSupported"), [.audioFormat, .audioFormat])
        XCTAssertEqual(mediaServer("ContainerNotSupported"), [.fileFormat, .fileFormat])
        XCTAssertEqual(mediaServer("VideoResolutionNotSupported"), [.resolution, .resolution])
    }

    func testOtherMediaServerCodesShowNothing() {
        for code in ["DirectPlayError", "SubtitleCodecNotSupported", "UnknownVideoStreamInfo", "ACodeFromLater", ""] {
            XCTAssertEqual(mediaServer(code), [nil, nil], code)
        }
        XCTAssertEqual(mediaServer(nil), [nil, nil])
    }

    func testTheMostUsefulOfSeveralReasonsIsShown() {
        XCTAssertEqual(mediaServer("ContainerNotSupported,AudioCodecNotSupported"), [.audioFormat, .audioFormat])
        XCTAssertEqual(mediaServer("ContainerNotSupported, AudioCodecNotSupported,VideoCodecNotSupported"), [.videoFormat, .videoFormat])
        XCTAssertEqual(mediaServer("AudioCodecNotSupported", drawsSubtitle: true), [.subtitles, .subtitles],
                       "The subtitle is what makes the server encode the picture")
        XCTAssertEqual(mediaServer("VideoCodecNotSupported", drawsSubtitle: true), [.videoFormat, .videoFormat],
                       "Turning the subtitle off wouldn't stop the conversion")
    }

    func testAQualityBelowTheFileIsNamedWhateverTheServerCallsIt() {
        for codes in ["ContainerBitrateExceedsLimit", "DirectPlayError", nil] {
            XCTAssertEqual(mediaServer(codes, bitrateKbps: 10_000, quality: "1080p"), [.selectedQuality, .selectedQuality])
        }
    }

    func testABitrateLimitNamesItsOwnerOnlyWhenKnown() {
        let code = "ContainerBitrateExceedsLimit"
        XCTAssertEqual(mediaServer(code), [.serverLimit, .serverLimit], "The file is within what Vivid asked for")
        XCTAssertEqual(mediaServer(code, bitrateKbps: 10_000), [.bitrateLimit, .bitrateLimit], "Auto names no quality")
        XCTAssertEqual(mediaServer(code, bitrate: nil), [.bitrateLimit, .bitrateLimit])
    }

    // MARK: - The Stats row

    private func prepared(_ reason: PlaybackConversionReason?) throws -> PreparedPlayback {
        PreparedPlayback(
            watchDetail: try PlayerPolishFixture.watchDetail(), selectedVersion: PlayerPolishFixture.version(),
            session: PlaybackSessionResponse(
                sessionId: "fixture-session", userId: nil, profileId: nil, mediaFileId: 42, playMethod: "Transcode",
                position: 0, isPaused: false, streamUrl: "https://media.example.invalid/master.m3u8", audioTrackIndex: nil,
                durationSeconds: 3_600, subtitleUrls: nil, playbackInfo: nil),
            nativeHLS: true, serverConversionReason: reason)
    }

    private func open(_ reason: PlaybackConversionReason?, in model: PlayerViewModel,
                      epoch: VividPlaybackController.LoadEpoch) throws {
        let url = try XCTUnwrap(URL(string: "https://media.example.invalid/master.m3u8"))
        model.openedSource = .init(epoch: epoch, prepared: try prepared(reason),
                                   streamRequest: StreamRequest(url: url, headers: [:], serverUrl: "https://media.example.invalid"))
    }

    private func nextSpec() throws -> VividLoadSpec {
        try VividLoadSpec(directURL: XCTUnwrap(URL(string: "https://media.example.invalid/next.mp4")),
                          headers: [:], startPosition: 0, audioOnly: false, panelIsInHDRMode: false)
    }

    private func reasonRow(of model: PlayerViewModel) -> String? {
        model.playbackStats.sourceRows.first { $0.0 == "Reason" }?.1
    }

    func testTheRowFollowsEachLoadAndNeverDescribesThePreviousTitle() throws {
        let fixture = try PlayerPolishFixture.make(in: self)
        let model = fixture.model
        try open(.audioFormat, in: model, epoch: fixture.epoch)
        // Losing the readings refreshes the panel at once.
        model.vividEngine.diagnostics.liveTelemetry = nil
        XCTAssertEqual(reasonRow(of: model), "Audio format")
        XCTAssertEqual(model.playbackStats.sourceRows.map(\.0).prefix(while: { $0 != "Container" }).last, "Reason")

        // The controller has the next load before the player has its epoch.
        let next = model.vividPlaybackController.beginLoad(try nextSpec(), shouldPlayWhenReady: false)
        XCTAssertNotNil(model.openedSource)
        XCTAssertNil(model.conversionReason)

        model.activeVividLoadEpoch = next
        try open(.selectedQuality, in: model, epoch: next)
        model.vividEngine.diagnostics.liveTelemetry = nil
        XCTAssertEqual(reasonRow(of: model), "Selected quality")

        model.debugPreparePlaybackStatsLoad(try nextSpec())
        model.vividEngine.diagnostics.liveTelemetry = nil
        XCTAssertNil(reasonRow(of: model), "Direct play has no reason")
        XCTAssertFalse(model.playbackStats.sourceRows.isEmpty)
    }

    func testTheRowIsLeftOutWithoutAReason() {
        var stats = PlaybackStats(delivery: "Original HTTP", container: "MKV")
        XCTAssertEqual(stats.sourceRows.map(\.0), ["Delivery", "Container"])
        stats.reason = PlaybackConversionReason.serverLimit.displayText
        XCTAssertEqual(stats.sourceRows.map(\.0), ["Delivery", "Reason", "Container"])
    }
}
