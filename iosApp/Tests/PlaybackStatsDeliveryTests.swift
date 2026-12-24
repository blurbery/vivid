import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// The Delivery row in the player's Stats, and the route Apple TV's Info tab
/// names beside it, on each server.
@MainActor
final class PlaybackStatsDeliveryTests: XCTestCase {
    private typealias Delivery = PlaybackProtocolV3.PlanDelivery

    /// The row once `model` has opened `spec` for `prepared`.
    private func deliveryRow(in model: PlayerViewModel, spec: VividLoadSpec, prepared: PreparedPlayback?) -> String? {
        let epoch = model.vividPlaybackController.beginLoad(spec, shouldPlayWhenReady: false)
        model.activeVividLoadEpoch = epoch
        model.openedSource = prepared.map {
            .init(epoch: epoch, prepared: $0,
                  streamRequest: StreamRequest(url: spec.sourceURL, headers: [:], serverUrl: "https://media.example.invalid"))
        }
        // Losing the readings refreshes the panel at once.
        model.vividEngine.diagnostics.liveTelemetry = nil
        XCTAssertFalse(model.playbackStats.sourceRows.isEmpty)
        return model.playbackStats.sourceRows.first { $0.0 == "Delivery" }?.1
    }

    /// The Info tab's words for what a Delivery row says.
    private func route(for row: String?) -> String? {
        switch row {
        case "Original HTTP": "Original"
        case let row?: row
        case nil: VividPlaybackEngineIdentity.name
        }
    }

    // MARK: - Silo

    private func siloSpec(_ delivery: String) throws -> VividLoadSpec {
        let base = PlaybackEndFixtures.plan(sessionId: "fixture", durationSeconds: 3_600, delivery: delivery)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(base)) as? [String: Any])
        var stream = try XCTUnwrap(json["stream"] as? [String: Any])
        let isHLS = [Delivery.remuxHLS, Delivery.transcodeHLS].contains(delivery)
        stream["protocol"] = isHLS ? "hls" : "http_progressive"
        stream["container"] = isHLS ? "hls" : "mp4"
        json["stream"] = stream
        let plan = try JSONDecoder().decode(PlaybackV3Plan.self, from: JSONSerialization.data(withJSONObject: json))
        return try VividLoadSpec(validating: plan, sessionID: "fixture", matchContentEnabled: false,
                                 sourceURLOverride: URL(string: "https://media.example.invalid/stream/fixture"),
                                 panelIsInHDRMode: false)
    }

    func testEverySiloDeliveryHasItsOwnWords() throws {
        let words = [Delivery.originalHTTP: "Original HTTP", Delivery.remuxProgressive: "Remux",
                     Delivery.remuxHLS: "Remux HLS", Delivery.transcodeHLS: "Transcode HLS"]
        XCTAssertEqual(Set(words.keys), Delivery.supported)
        let model = try PlayerPolishFixture.make(in: self).model
        for (delivery, expected) in words {
            let spec = try siloSpec(delivery)
            XCTAssertEqual(spec.delivery, delivery)
            XCTAssertEqual(deliveryRow(in: model, spec: spec, prepared: nil), expected, delivery)
            XCTAssertEqual(model.activeRouteDisplayLabel, route(for: expected), delivery)
            XCTAssertEqual(model.activeRouteLabel, delivery == Delivery.originalHTTP ? "Original" : "Server " + expected,
                           "Logs and diagnostics keep their wording")
        }
    }

    func testAnUnknownDeliveryShowsNoServerText() {
        let source = VividPlaybackStatsSourceMetadata(sourceURL: nil, delivery: "a_delivery_from_later", container: nil, playbackRate: 1)
        XCTAssertNil(source.delivery)
    }

    // MARK: - Emby and Jellyfin

    private func mediaServerSpec(hls: Bool) throws -> VividLoadSpec {
        let path = hls ? "videos/1/master.m3u8" : "Videos/1/stream?Static=true"
        return try VividLoadSpec(directURL: XCTUnwrap(URL(string: "https://media.example.invalid/" + path)), headers: [:],
                                 startPosition: 0, audioOnly: false, nativeHLS: hls, panelIsInHDRMode: false)
    }

    private func prepared(hls: Bool, subtitles: ServerTranscodeSubtitles?) throws -> PreparedPlayback {
        PreparedPlayback(
            watchDetail: try PlayerPolishFixture.watchDetail(), selectedVersion: PlayerPolishFixture.version(),
            session: PlaybackSessionResponse(
                sessionId: "fixture-session", userId: nil, profileId: nil, mediaFileId: 42, playMethod: hls ? "Transcode" : "DirectPlay",
                position: 0, isPaused: false, streamUrl: "https://media.example.invalid/stream", audioTrackIndex: nil,
                durationSeconds: 3_600, subtitleUrls: nil, playbackInfo: nil),
            nativeHLS: hls, transcodeSubtitles: subtitles)
    }

    /// Both cores hand the player the same prepared playback, so these rows
    /// are the same on Emby and Jellyfin. What each core puts in it is in
    /// `EmbyAdapterTests` and `JellyfinAdapterTests`.
    func testAMediaServerTranscodeIsNeverCalledTheOriginal() throws {
        let model = try PlayerPolishFixture.make(in: self).model
        func row(hls: Bool, _ subtitles: ServerTranscodeSubtitles?) throws -> String? {
            let spec = try mediaServerSpec(hls: hls)
            XCTAssertEqual(spec.delivery, Delivery.originalHTTP, "Playback decisions still read this")
            let row = deliveryRow(in: model, spec: spec, prepared: try prepared(hls: hls, subtitles: subtitles))
            XCTAssertEqual(model.activeRouteDisplayLabel, route(for: row), "Info and Stats must agree")
            XCTAssertEqual(model.activeRouteLabel, "Original", "Logs and diagnostics keep their wording")
            return row
        }
        XCTAssertEqual(try row(hls: false, nil), "Original HTTP")
        XCTAssertEqual(try row(hls: true, .init(burnedIndex: nil, failedIndex: nil, copiesVideo: false)), "Transcode HLS")
        XCTAssertEqual(try row(hls: true, .init(burnedIndex: nil, failedIndex: nil, copiesVideo: true)), "Remux HLS")
        XCTAssertEqual(try row(hls: true, .init(burnedIndex: 3, failedIndex: nil, copiesVideo: true)), "Transcode HLS",
                       "Drawing a subtitle in encodes the video")
        XCTAssertEqual(try row(hls: true, nil), "Transcode HLS")
    }

    func testATranscodeVividKnowsNothingAboutShowsNoDelivery() throws {
        let model = try PlayerPolishFixture.make(in: self).model
        XCTAssertNil(deliveryRow(in: model, spec: try mediaServerSpec(hls: true), prepared: nil))
        XCTAssertEqual(model.activeRouteDisplayLabel, route(for: nil))
    }
}
