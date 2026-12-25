// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import XCTest
@testable import Vivid

/// Settings > Playback > Mobile Data on iPhone and iPad: which starts it
/// decides, what they ask the server for, and that a title keeps the quality
/// it started with whatever the network does afterwards.
@MainActor
final class MobileDataQualityTests: XCTestCase {
    private typealias Bridge = PlaybackSessionBridge
    private typealias LoadRequest = PlayerViewModel.LoadRequest

    private let hd = PlaybackFallbackMode.hd
    private let original = ApplePlaybackQuality.originalId
    private let film = "mobile-data-film"

    private func savedQuality(_ mode: PlaybackFallbackMode) -> SavedQuality { SavedQuality(mode.preset) }

    /// A playing episode, with `choice` saved for Mobile Data. No load it
    /// makes reaches a server.
    private func player(choice: String?, onMobileData: Bool) throws -> PlayerViewModel {
        let model = try PlayerPolishFixture.make(in: self).model
        let settings = model.settings
        let saved = settings.mobileDataQualityID
        addTeardownBlock { @MainActor in settings.mobileDataQualityID = saved }
        settings.mobileDataQualityID = choice
        model.isOnMobileData = { onMobileData }
        model.testRecorder?.prepareFreshPlayback = { _ in throw CancellationError() }
        return model
    }

    private func request(for contentId: String) -> LoadRequest {
        LoadRequest(contentId: contentId, preferredFileId: nil, preferredAudioTrackIndex: nil,
                    preferredSubtitleTrackIndex: nil, preferredSidecarSubtitleTrackId: nil, startFromBeginning: false)
    }

    /// What the bridge is asked for when the player's last load runs.
    private func asked(of model: PlayerViewModel) throws -> Bridge.StartRequest {
        model.sessionStartRequest(for: try XCTUnwrap(model.lastLoadRequest), resumePosition: nil, allowNearEndResume: false)
    }

    // MARK: - The setting

    func testTheChoiceStartsAsSameAsWiFiAndIsKeptAndReset() async throws {
        let name = "mobile-data-quality-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        let settings = PlayerSettings(defaults: defaults, activeScope: { "one" })
        XCTAssertNil(settings.mobileDataPreset)

        settings.mobileDataQualityID = hd.rawValue
        XCTAssertEqual(defaults.string(forKey: "player.serverDeviceSettings.one.player.mobileDataQuality"), hd.rawValue)
        XCTAssertEqual(PlayerSettings(defaults: defaults, activeScope: { "one" }).mobileDataPreset?.id, hd.rawValue)
        XCTAssertNil(PlayerSettings(defaults: defaults, activeScope: { "two" }).mobileDataPreset, "another profile's own")

        // Reset also puts Direct Connections back on, for the whole device.
        let live = SiloDirectFeature.defaults
        SiloDirectFeature.defaults = defaults
        defer { SiloDirectFeature.defaults = live }
        await settings.resetAllDeviceSettings()
        XCTAssertNil(settings.mobileDataPreset)
        XCTAssertNil(PlayerSettings(defaults: defaults, activeScope: { "one" }).mobileDataPreset)
    }

    func testAChoiceThisVersionDoesNotOfferCountsAsSameAsWiFiAndStaysSaved() throws {
        let name = "mobile-data-quality-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        let key = "player.serverDeviceSettings.one.player.mobileDataQuality"
        defaults.set("vivid-576p", forKey: key)
        XCTAssertNil(PlayerSettings(defaults: defaults, activeScope: { "one" }).mobileDataPreset)
        XCTAssertEqual(defaults.string(forKey: key), "vivid-576p")
    }

    // MARK: - Which starts it decides

    func testItOnlyDecidesOrdinaryStreamsOnMobileData() {
        func decided(mobile: Bool = true, prism: Bool = false, download: Bool = false,
                     choice: VividQualityPreset? = PlaybackFallbackMode.hd.preset) -> SavedQuality? {
            PlayerViewModel.mobileDataQuality(
                choice, isOnMobileData: mobile, isInPrismSession: prism, isDownload: download)
        }
        XCTAssertEqual(decided(), savedQuality(.hd))
        XCTAssertNil(decided(mobile: false), "Wi-Fi")
        XCTAssertNil(decided(prism: true), "Watch with Prism")
        XCTAssertNil(decided(download: true), "a downloaded copy")
        XCTAssertNil(decided(choice: nil), "Same as Wi-Fi")
    }

    func testAStartOnMobileDataAsksForTheMobileChoice() throws {
        let model = try player(choice: hd.rawValue, onMobileData: true)
        model.beginFreshLoad(request: request(for: film), progressPosition: nil)
        XCTAssertEqual(try asked(of: model).mobileDataQuality, savedQuality(.hd))
        XCTAssertEqual(model.playbackFallbackMode, .hd, "its one step down while buffering is the mobile mode's")
    }

    func testAStartOnWiFiOrWithSameAsWiFiAsksAsBefore() throws {
        for (choice, onMobileData) in [(hd.rawValue as String?, false), (nil, true)] {
            let model = try player(choice: choice, onMobileData: onMobileData)
            model.beginFreshLoad(request: request(for: film), progressPosition: nil)
            XCTAssertNil(try asked(of: model).mobileDataQuality)
            XCTAssertEqual(model.playbackFallbackMode, model.settings.fallbackMode)
        }
    }

    // MARK: - Once per title

    func testATitleKeepsItsQualityWhenTheNetworkChanges() throws {
        for startsOnMobileData in [true, false] {
            let model = try player(choice: hd.rawValue, onMobileData: startsOnMobileData)
            model.beginFreshLoad(request: request(for: film), progressPosition: nil)
            let started = try asked(of: model).mobileDataQuality
            XCTAssertEqual(started != nil, startsOnMobileData)

            model.isOnMobileData = { !startsOnMobileData }
            // A renewal or a quality fallback copies the request. Prism's
            // version change builds a new one for the same title.
            let recovery = try XCTUnwrap(model.lastLoadRequest).copyForRecovery(
                preferredFileId: nil, preferredAudioTrackIndex: nil, preferredSubtitleTrackIndex: nil,
                preferredSidecarSubtitleTrackId: nil, offlineDownloadId: nil)
            for reload in [recovery, request(for: film)] {
                model.beginFreshLoad(request: reload, progressPosition: nil, origin: .recovery)
                XCTAssertEqual(try asked(of: model).mobileDataQuality, started)
            }
            model.retry()
            XCTAssertEqual(try asked(of: model).mobileDataQuality, started, "Retry")

            model.beginFreshLoad(request: request(for: "another-film"), progressPosition: nil)
            XCTAssertEqual(try asked(of: model).mobileDataQuality != nil, !startsOnMobileData, "a new start")
        }
    }

    /// A queued copy of the title that's playing is a new start, but trying it
    /// again after it failed isn't another one.
    func testARetriedRepeatInTheQueueKeepsItsQuality() throws {
        for startsOnMobileData in [true, false] {
            let model = try player(choice: hd.rawValue, onMobileData: startsOnMobileData)
            let entry = PlaybackQueueEntry(contentId: film, title: "Film")
            model.beginFreshLoad(request: request(for: film), progressPosition: nil)
            var again = request(for: film)
            again.startFromBeginning = true
            model.pendingQueueEntry = entry
            model.beginFreshLoad(request: again, progressPosition: nil)
            XCTAssertEqual(try asked(of: model).mobileDataQuality != nil, startsOnMobileData)

            model.isOnMobileData = { !startsOnMobileData }
            model.pendingQueueEntry = entry
            model.beginFreshLoad(request: try XCTUnwrap(model.lastLoadRequest), progressPosition: nil)
            XCTAssertEqual(try asked(of: model).mobileDataQuality != nil, startsOnMobileData, "Retry")

            model.pendingQueueEntry = entry
            model.beginFreshLoad(request: again, progressPosition: nil)
            XCTAssertEqual(try asked(of: model).mobileDataQuality != nil, !startsOnMobileData, "another repeat")
        }
    }

    // MARK: - The viewer's pick, and the next episode

    func testAPickInThePlayerWinsForTheTitle() throws {
        let model = try player(choice: hd.rawValue, onMobileData: true)
        model.lastLoadRequest?.startQuality.mobileData = savedQuality(.hd)
        model.activeQualityId = hd.rawValue
        var picked: LoadRequest?
        model.debugFreshLoadInterceptor = { request, _ in
            picked = request
            return true
        }
        model.switchQuality(original)
        model.debugFreshLoadInterceptor = nil
        XCTAssertEqual(model.lastLoadRequest?.startQuality.isViewersPick, true)
        model.beginFreshLoad(request: try XCTUnwrap(picked), progressPosition: nil)
        let sent = try asked(of: model)
        XCTAssertEqual(sent.preferredQualityOverride, original)
        XCTAssertNil(AppleQualityAxes.resolvedBitrateCap(
            qualityOverride: sent.preferredQualityOverride, carriedCap: sent.carriedBandwidthCap,
            fallbackBitrateKbps: sent.mobileDataQuality?.bitrateKbps
        ), "the mobile cap doesn't hold back the pick")
    }

    /// A player started at the Mobile Data choice, with that choice playing.
    private func playerOnTheMobileChoice(onMobileData: Bool = true) throws -> PlayerViewModel {
        let model = try player(choice: hd.rawValue, onMobileData: onMobileData)
        model.lastLoadRequest?.startQuality.mobileData = savedQuality(.hd)
        model.playbackFallbackMode = .hd
        model.activeQualityId = hd.rawValue
        model.activeBandwidthCap = .inEffect(hd.maximumKbps)
        return model
    }

    func testTappingTheQualityAlreadyPlayingIsNotAPick() throws {
        let model = try playerOnTheMobileChoice(onMobileData: false)
        let loads = model.freshLoadGeneration
        model.switchQuality(hd.rawValue)
        XCTAssertEqual(model.freshLoadGeneration, loads, "nothing reloads")
        XCTAssertEqual(model.lastLoadRequest?.startQuality.isViewersPick, false)
        let next = model.nextEpisodeLoadRequest(contentId: PlayerPolishFixture.nextContentId, offlineDownloadId: nil)
        XCTAssertNil(next.preferredQualityOverride, "Wi-Fi doesn't inherit the mobile choice")
    }

    /// Silo's plan for the title, so a quality change goes out as a replan.
    private func adoptSiloPlan(in model: PlayerViewModel) throws {
        let session = try XCTUnwrap(model.activePlaybackSessionId)
        let plan = PlaybackEndFixtures.plan(sessionId: session, durationSeconds: PlayerPolishFixture.duration)
        model.activePreparedProtocolV3 = PreparedPlaybackV3(
            playbackAttemptId: "play", planAttemptId: "plan", planAttemptKey: plan.planAttemptKey,
            outputContextId: nil, serverFeatures: [], plan: plan
        )
    }

    func testAChangeThatIsRefusedIsNotAPick() async throws {
        // Refused on the spot: another replan is out.
        let busy = try playerOnTheMobileChoice()
        try adoptSiloPlan(in: busy)
        busy.protocolV3ReplanTask = Task {}
        busy.switchQuality(original)
        XCTAssertNotNil(busy.qualitySwitchError)
        XCTAssertEqual(busy.lastLoadRequest?.startQuality, StartQuality(mobileData: savedQuality(.hd)))
        busy.protocolV3ReplanTask = nil

        // Asked for, and no plan came back: the bridge has no session, so
        // nothing is sent either.
        let refused = try playerOnTheMobileChoice()
        try adoptSiloPlan(in: refused)
        refused.switchQuality(original)
        let replan = try XCTUnwrap(refused.protocolV3ReplanTask)
        await replan.value
        XCTAssertNotNil(refused.error)
        XCTAssertEqual(refused.lastLoadRequest?.startQuality, StartQuality(mobileData: savedQuality(.hd)))
    }

    func testTheNextEpisodeOnMobileDataTakesTheMobileChoice() throws {
        for isViewersPick in [false, true] {
            let model = try player(choice: hd.rawValue, onMobileData: true)
            model.activeQualityId = original
            model.activeBandwidthCap = .inEffect(nil)
            model.lastLoadRequest?.startQuality.isViewersPick = isViewersPick
            let next = model.nextEpisodeLoadRequest(contentId: PlayerPolishFixture.nextContentId, offlineDownloadId: nil)
            XCTAssertNil(next.preferredQualityOverride)
            XCTAssertEqual(next.startQuality, StartQuality(mobileData: savedQuality(.hd)))
        }
    }

    func testTheNextEpisodeOnWiFiLeavesTheMobileChoiceBehindButKeepsAPick() throws {
        let model = try player(choice: hd.rawValue, onMobileData: false)
        model.activeQualityId = hd.rawValue
        model.activeBandwidthCap = .inEffect(hd.maximumKbps)
        model.lastLoadRequest?.startQuality.mobileData = savedQuality(.hd)
        func next() -> LoadRequest {
            model.nextEpisodeLoadRequest(contentId: PlayerPolishFixture.nextContentId, offlineDownloadId: nil)
        }
        XCTAssertNil(next().preferredQualityOverride)
        XCTAssertNil(next().startQuality.mobileData)

        model.lastLoadRequest?.startQuality.isViewersPick = true
        XCTAssertEqual(next().preferredQualityOverride, hd.rawValue)
        XCTAssertTrue(next().startQuality.isViewersPick)
    }

    func testWithSameAsWiFiTheNextEpisodeInheritsAsBefore() throws {
        let model = try player(choice: nil, onMobileData: true)
        model.activeQualityId = original
        model.activeBandwidthCap = .inEffect(nil)
        let next = model.nextEpisodeLoadRequest(contentId: PlayerPolishFixture.nextContentId, offlineDownloadId: nil)
        XCTAssertEqual(next.preferredQualityOverride, original)
        XCTAssertEqual(next.carriedBandwidthCap, .inEffect(nil))
    }

    // MARK: - What the server is asked for

    /// The file, quality and cap a start settles on, whether or not the
    /// device running the test has a profile.
    func testTheStartPlansWithTheMobileChoice() async throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let detail = try decoder.decode(WatchDetail.self, from: Data("""
            {"content_id":"\(film)","type":"movie","title":"Film","versions":[
              {"file_id":1,"resolution":"2160p","codec_video":"hevc","codec_audio":"aac","hdr":false,
               "container":"mkv","file_size":9,"duration":3600,"bitrate":60000},
              {"file_id":2,"resolution":"720p","codec_video":"h264","codec_audio":"aac","hdr":false,
               "container":"mkv","file_size":1,"duration":3600,"bitrate":3000}]}
            """.utf8))
        let bridge = Bridge()
        await bridge.startAs(profile: "test-profile")
        for (choice, file, quality, cap) in [
            (savedQuality(.hd), 2, "vivid-720p", 4_000 as Int?), (savedQuality(.ultraHD), 1, "vivid-2160p", 80_000),
        ] {
            var request = Bridge.StartRequest(contentId: film, startFromBeginning: true)
            request.mobileDataQuality = choice
            let metadata = Bridge.PreparedStart(
                request: request,
                stamp: .init(contentId: film, provider: .silo, profileId: nil, serverAddress: nil, networkGeneration: 0),
                preparedAt: 0, metadata: .silo(detail), negotiated: nil
            )
            let resolved = try await bridge.resolveStart(request, prepared: metadata, attempt: UUID())
            guard case .silo(let plan) = resolved.route else { return XCTFail("not a Silo start") }
            XCTAssertEqual(plan.version.fileId, file, quality)
            XCTAssertEqual(plan.quality, quality)
            XCTAssertEqual(plan.bitrateKbps, cap)
        }
    }

    // MARK: - AirPlay

    /// The menu ticks what the receiver plays. Tapping that keeps the
    /// receiver on Quality, and Lucid on the mobile choice for later.
    func testTappingTheReceiversOwnQualityChangesNothing() throws {
        let model = try playerOnTheMobileChoice()
        let playing = ApplePlaybackQuality.normalizeStoredId(model.settings.savedQuality.id)
        model.vividPlaybackController.debugCommitAirPlayReceiver(at: 12)
        XCTAssertTrue(model.vividPlaybackController.isAirPlayHandOffEngaged)
        model.lastLoadRequest?.preferredQualityOverride = hd.rawValue
        model.lastLoadRequest?.carriedBandwidthCap = .inEffect(hd.maximumKbps)
        model.activeQualityId = playing

        model.switchQuality(playing)

        XCTAssertNotNil(model.airPlayReceiverSavedQuality, "an audio change still asks for Quality")
        XCTAssertEqual(model.lastLoadRequest?.preferredQualityOverride, hd.rawValue)
        XCTAssertEqual(model.lastLoadRequest?.carriedBandwidthCap, .inEffect(hd.maximumKbps))
    }

    func testAnAirPlayReceiverFollowsQualityNotMobileData() throws {
        let model = try player(choice: hd.rawValue, onMobileData: true)
        let saved = model.settings.savedQuality
        // Whatever Quality is on this device, the title plays at another.
        let mobile = savedQuality(saved.id == hd.rawValue ? .fullHD : .hd)
        model.activeQualityId = mobile.id
        XCTAssertNil(model.airPlayReceiverSavedQuality, "a start Mobile Data didn't decide is handed over as it plays")
        XCTAssertEqual(AirPlayReceiverSelection(of: model).activeQualityId, mobile.id)

        model.lastLoadRequest?.startQuality.mobileData = mobile
        XCTAssertEqual(model.airPlayReceiverSavedQuality, saved)
        XCTAssertEqual(AirPlayReceiverSelection(of: model).activeQualityId, ApplePlaybackQuality.protocolV3QualityId(saved.id))

        model.lastLoadRequest?.startQuality.isViewersPick = true
        XCTAssertNil(model.airPlayReceiverSavedQuality, "the viewer's pick goes to the receiver")
    }
}

private extension PlaybackSessionBridge {
    func startAs(profile: String) { debugStartProfileId = profile }
}
