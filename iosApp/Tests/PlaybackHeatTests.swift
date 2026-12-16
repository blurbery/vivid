// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// What playback does about a hot device and Low Power Mode.
@MainActor
final class PlaybackHeatTests: XCTestCase {
    private func reading(_ state: ProcessInfo.ThermalState, lowPower: Bool = false) -> PlaybackHeatReading {
        PlaybackHeatReading(thermalState: state, isLowPowerModeEnabled: lowPower)
    }

    /// A 4K picture decoded on the processor, mid-item, free to change quality.
    private func playback(
        decoder: String? = "Lucid (no)", width: Int = 3_840, height: Int = 2_160,
        canChangeQuality: Bool = true, remaining: Double? = 1_800, alreadyAsked: Bool = false
    ) -> PlaybackHeatPolicy.Playback {
        PlaybackHeatPolicy.Playback(videoDecoder: decoder, videoWidth: width, videoHeight: height,
                                    canChangeQuality: canChangeQuality, remainingSeconds: remaining,
                                    alreadyAsked: alreadyAsked)
    }

    // MARK: - The reading

    func testOnlySeriousAndCriticalCountAsHot() {
        XCTAssertFalse(reading(.nominal).isHot)
        XCTAssertFalse(reading(.fair).isHot)
        XCTAssertTrue(reading(.serious).isHot)
        XCTAssertTrue(reading(.critical).isHot)
        XCTAssertEqual(reading(.serious).thermalToken, "serious")
    }

    func testHeatAndLowPowerModeHoldBackgroundWork() {
        XCTAssertNil(reading(.nominal).backgroundWorkHold)
        XCTAssertNil(reading(.fair).backgroundWorkHold)
        XCTAssertEqual(reading(.fair, lowPower: true).backgroundWorkHold, "lowPower")
        XCTAssertEqual(reading(.serious).backgroundWorkHold, "thermal")
        XCTAssertEqual(reading(.critical, lowPower: true).backgroundWorkHold, "thermal")
    }

    // MARK: - The transcode

    func testAHotDeviceAsksForATranscodeOfASoftwareDecodedLargePicture() {
        XCTAssertEqual(PlaybackHeatPolicy.action(reading: reading(.serious), playback: playback()), .requestTranscode)
        XCTAssertEqual(PlaybackHeatPolicy.action(reading: reading(.critical), playback: playback()), .requestTranscode)
        // Wider than 1080p counts even when it's no taller (a 2.39:1 4K film).
        XCTAssertEqual(
            PlaybackHeatPolicy.action(reading: reading(.serious), playback: playback(width: 3_840, height: 1_080)),
            .requestTranscode)
        XCTAssertEqual(PlaybackHeatPolicy.transcodeQualityId, "vivid-1080p")
    }

    func testACoolDeviceAndLowPowerModeLeaveThePictureAlone() {
        XCTAssertEqual(PlaybackHeatPolicy.action(reading: reading(.nominal), playback: playback()), .none)
        XCTAssertEqual(PlaybackHeatPolicy.action(reading: reading(.fair), playback: playback()), .none)
        XCTAssertEqual(PlaybackHeatPolicy.action(reading: reading(.fair, lowPower: true), playback: playback()), .none)
    }

    func testAHotDeviceLeavesEverythingElseAlone() {
        let hot = reading(.critical)
        let untouched: [(String, PlaybackHeatPolicy.Playback)] = [
            ("hardware decoding", playback(decoder: "Lucid (videotoolbox)")),
            ("hardware decoding, copied back", playback(decoder: "hevc (videotoolbox-copy)")),
            ("decoder not known yet", playback(decoder: nil)),
            ("1080p in software", playback(width: 1_920, height: 1_080)),
            ("720p in software", playback(width: 1_280, height: 720)),
            ("no picture size yet", playback(width: 0, height: 0)),
            ("no quality to change to", playback(canChangeQuality: false)),
            ("nearly over", playback(remaining: PlaybackHeatPolicy.minimumRemainingSeconds - 1)),
            ("already asked for this item", playback(alreadyAsked: true)),
        ]
        for (label, playback) in untouched {
            XCTAssertEqual(PlaybackHeatPolicy.action(reading: hot, playback: playback), .none, label)
        }
        // An item whose length isn't known isn't taken to be nearly over.
        XCTAssertEqual(PlaybackHeatPolicy.action(reading: hot, playback: playback(remaining: nil)), .requestTranscode)
    }

    func testSoftwareDecodingIsReadFromTheEnginesDecoderName() {
        XCTAssertNil(PlaybackHeatPolicy.decodesInSoftware(videoDecoder: nil))
        XCTAssertEqual(PlaybackHeatPolicy.decodesInSoftware(videoDecoder: "Lucid (no)"), true)
        XCTAssertEqual(PlaybackHeatPolicy.decodesInSoftware(videoDecoder: "Lucid (VideoToolbox)"), false)
    }

    // MARK: - The next episode

    private func asked(contentId: String = PlayerPolishFixture.contentId) -> PlaybackHeatPolicy.Asked {
        PlaybackHeatPolicy.Asked(contentId: contentId, priorQualityId: ApplePlaybackQuality.autoId,
                                 priorBandwidthCap: .inEffect(nil))
    }

    func testHeatsTranscodeIsNotCarriedToTheNextEpisode() throws {
        let model = try PlayerPolishFixture.make(in: self, position: 3_400).model
        model.heatTranscode = asked()
        model.activeQualityId = PlaybackHeatPolicy.transcodeQualityId
        model.activeBandwidthCap = .inEffect(10_000)

        let request = model.nextEpisodeLoadRequest(contentId: PlayerPolishFixture.nextContentId, offlineDownloadId: nil)

        // Auto played before the device got hot, and Auto carries nothing:
        // the next episode isn't pinned to 1080p or enrolled in its fallback.
        XCTAssertNil(request.preferredQualityOverride)
        XCTAssertEqual(request.carriedBandwidthCap, .inEffect(nil))
    }

    func testAQualityTheViewerPicksAfterwardsCarriesAsUsual() throws {
        let model = try PlayerPolishFixture.make(in: self, position: 3_400).model
        model.heatTranscode = asked()
        model.activeQualityId = PlaybackHeatPolicy.transcodeQualityId
        model.activeBandwidthCap = .inEffect(10_000)

        // Picking the quality that's playing reloads nothing: it becomes the
        // viewer's, with the buffering fallback the 1080p mode comes with.
        XCTAssertNil(model.playbackFallbackMode)
        let loads = model.freshLoadGeneration
        model.switchQuality(PlaybackHeatPolicy.transcodeQualityId)
        XCTAssertEqual(model.playbackFallbackMode, .fullHD)
        XCTAssertEqual(model.freshLoadGeneration, loads)
        XCTAssertFalse(model.isQualitySwitching)

        let request = model.nextEpisodeLoadRequest(contentId: PlayerPolishFixture.nextContentId, offlineDownloadId: nil)
        XCTAssertEqual(request.preferredQualityOverride, PlaybackHeatPolicy.transcodeQualityId)
        XCTAssertEqual(request.carriedBandwidthCap, .inEffect(10_000))
    }

    func testPicking1080pOverHeatsTranscodeReplacesAnEarlierModeWithoutReloading() throws {
        // The viewing was on the 4K mode when heat stepped it down.
        let model = try PlayerPolishFixture.make(in: self, position: 3_400).model
        model.playbackFallbackMode = .ultraHD
        model.heatTranscode = PlaybackHeatPolicy.Asked(
            contentId: PlayerPolishFixture.contentId, priorQualityId: PlaybackFallbackMode.ultraHD.rawValue,
            priorBandwidthCap: .inEffect(80_000))
        model.activeQualityId = PlaybackHeatPolicy.transcodeQualityId
        let loads = model.freshLoadGeneration

        model.switchQuality(PlaybackHeatPolicy.transcodeQualityId)

        XCTAssertEqual(model.playbackFallbackMode, .fullHD)
        XCTAssertEqual(model.freshLoadGeneration, loads, "the stream playing is the one picked")
        XCTAssertFalse(model.isQualitySwitching)
    }

    func testOnlyHeatsOwnTranscodeOfThisItemIsSetAside() {
        let cap = CarriedBandwidthCap.inEffect(10_000)
        func carried(_ asked: PlaybackHeatPolicy.Asked?, contentId: String? = PlayerPolishFixture.contentId,
                     active: String = PlaybackHeatPolicy.transcodeQualityId) -> String {
            PlaybackHeatPolicy.qualityCarriedToNextItem(
                asked: asked, contentId: contentId, activeQualityId: active, activeBandwidthCap: cap).qualityId
        }
        XCTAssertEqual(carried(asked()), ApplePlaybackQuality.autoId)
        XCTAssertEqual(carried(nil), PlaybackHeatPolicy.transcodeQualityId, "heat asked for nothing")
        XCTAssertEqual(carried(asked(contentId: "another-item")), PlaybackHeatPolicy.transcodeQualityId,
                       "asked for an earlier item")
        XCTAssertEqual(carried(asked(), active: ApplePlaybackQuality.originalId), ApplePlaybackQuality.originalId,
                       "the viewer went back to Original")
    }

    // MARK: - The scrub stills

    func testTheStillServiceIsToldWhyHeatHoldsIt() {
        var snapshot = KeyframeStillService.PlayerSnapshot()
        XCTAssertNil(KeyframeStillService.playerState(from: snapshot).heatHold)
        snapshot.heat = reading(.serious)
        XCTAssertEqual(KeyframeStillService.playerState(from: snapshot).heatHold, "thermal")
        snapshot.heat = reading(.nominal, lowPower: true)
        XCTAssertEqual(KeyframeStillService.playerState(from: snapshot).heatHold, "lowPower")
    }

    // MARK: - The player

    func testACoolPlayerAsksForNothing() throws {
        let model = try PlayerPolishFixture.make(in: self).model
        model.heatReading = { PlaybackHeatReading(thermalState: .fair, isLowPowerModeEnabled: true) }

        model.respondToDeviceHeat()

        XCTAssertNil(model.heatTranscode)
        XCTAssertFalse(model.isQualitySwitching)
    }

    func testAHotPlayerLeavesAPictureTheEngineHasNotDescribed() throws {
        // The fixture has opened no media, so the engine names no decoder
        // and no picture size. Everything else would let heat ask.
        let model = try PlayerPolishFixture.make(in: self).model
        model.qualityOptions = ApplePlaybackQuality.settingsOptions
        XCTAssertTrue(model.canChangeQualityForHeat, "only the engine's answer is missing")
        model.heatReading = { PlaybackHeatReading(thermalState: .critical) }
        let loads = model.freshLoadGeneration

        model.respondToDeviceHeat()

        XCTAssertNil(model.heatTranscode)
        XCTAssertFalse(model.isQualitySwitching)
        XCTAssertEqual(model.freshLoadGeneration, loads)
    }

    func testHeatAsksOnlyOfAStreamThatCanChangeQuality() throws {
        let model = try PlayerPolishFixture.make(in: self).model
        XCTAssertFalse(model.canChangeQualityForHeat, "no lower quality to go to")
        model.qualityOptions = ApplePlaybackQuality.settingsOptions
        XCTAssertTrue(model.canChangeQualityForHeat)

        // Already on the 1080p or 720p mode (or its buffering fallback), the
        // server has been asked for that size: asking again changes nothing.
        for capped in [PlaybackFallbackMode.fullHD.rawValue, PlaybackFallbackMode.fullHD.fallbackID,
                       PlaybackFallbackMode.hd.rawValue] {
            model.activeQualityId = capped
            XCTAssertFalse(model.canChangeQualityForHeat, capped)
        }
        model.activeQualityId = PlaybackFallbackMode.ultraHD.rawValue
        XCTAssertTrue(model.canChangeQualityForHeat, "the 4K mode still has 1080p to go to")
        model.activeQualityId = ApplePlaybackQuality.originalId
        XCTAssertTrue(model.canChangeQualityForHeat)

        model.isBuffering = true
        XCTAssertFalse(model.canChangeQualityForHeat, "buffering")
        model.isBuffering = false
        model.showNextUpScreen = true
        XCTAssertFalse(model.canChangeQualityForHeat, "Next Up is showing")
    }
}
