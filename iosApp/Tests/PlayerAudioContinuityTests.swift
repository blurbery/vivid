import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// The audio that plays stays the audio the viewer has: through reloads of
/// the same title, into next episodes of the same viewing, and in what Emby
/// and Jellyfin are told is playing. iOS and Apple TV.
@MainActor
final class PlayerAudioContinuityTests: XCTestCase {
    private func catalogueAudio(_ language: String?, codec: String = "eac3") -> AudioTrack {
        AudioTrack(index: nil, codec: codec, channels: 6, channelLayout: "5.1", bitrate: 640_000,
                   sampleRate: 48_000, language: language, title: nil, embeddedTitle: nil, isDefault: nil)
    }

    private func version(audio languages: [String?]) -> FileVersion {
        FileVersion(fileId: 42, fileName: "fixture.mkv", resolution: "3840x2160", codecVideo: "hevc",
                    codecAudio: "eac3", hdr: false, container: "mkv", fileSize: 1_000,
                    duration: 7_200, bitrate: 20_000_000, videoTracks: nil,
                    audioTracks: languages.map { catalogueAudio($0) }, subtitleTracks: nil, chapters: nil)
    }

    private func audio(_ id: Int64, lang: String?, ordinal: Int) -> PlayerTrack {
        PlayerTrack(trackId: id, kind: .audio, title: nil, lang: lang, codec: "eac3",
                    audioChannelCount: 6, bitrate: nil, isDefault: ordinal == 0, isForced: false,
                    isHearingImpaired: false, isExternal: false, isSelected: false,
                    ffIndex: Int(id), srcId: ordinal)
    }

    private func subtitle(_ id: Int64, external: Bool = false, ffIndex: Int? = nil) -> PlayerTrack {
        PlayerTrack(trackId: id, kind: .sub, title: nil, lang: "eng", codec: "subrip",
                    audioChannelCount: nil, bitrate: nil, isDefault: false, isForced: false,
                    isHearingImpaired: false, isExternal: external, isSelected: false,
                    ffIndex: ffIndex, srcId: nil)
    }

    private func finish(_ model: PlayerViewModel) async {
        model.cleanup()
        await model.waitForCleanupCompletion()
    }

    // MARK: - Reloads

    /// A transcode carries one audio track, so the engine calls it ordinal 0.
    /// A quality change or session renewal must ask for the file's Japanese
    /// track again, not the file's first (English) one.
    func testReloadKeepsTheTranscodesAudioWhenItsListDoesNotLineUp() async {
        let model = PlayerViewModel()
        model.currentSelectedVersion = version(audio: ["eng", "jpn"])
        model.audioTracks = [audio(1, lang: "jpn", ordinal: 0)]
        model.selectedAudioId = 1
        model.loadAudioOrdinal = 1
        XCTAssertNil(model.engineCatalogAudioOrdinal)
        XCTAssertEqual(model.resolvedAudioTrackIndexForResume(), 1)
        await finish(model)
    }

    /// When every track of the file is playable, a switch made in the player
    /// is what a reload asks for.
    func testReloadUsesASwitchMadeInThePlayer() async {
        let model = PlayerViewModel()
        model.currentSelectedVersion = version(audio: ["eng", "jpn"])
        model.audioTracks = [audio(1, lang: "eng", ordinal: 0), audio(2, lang: "jpn", ordinal: 1)]
        model.selectedAudioId = 2
        model.loadAudioOrdinal = 0
        XCTAssertEqual(model.resolvedAudioTrackIndexForResume(), 1)
        await finish(model)
    }

    // MARK: - Silo packaged plans

    /// The picker rows a Silo transcode publishes: the file's catalogue
    /// tracks, with the plan's ordinal ticked.
    private func catalogueRows(_ languages: [String?], playing ordinal: Int) -> [PlayerTrack] {
        languages.enumerated().map { position, language in
            PlayerTrack(trackId: Int64(position) + 1, kind: .audio, title: nil, lang: language, codec: "eac3",
                        audioChannelCount: 6, bitrate: nil, isDefault: position == 0, isForced: false,
                        isHearingImpaired: false, isExternal: false, isSelected: position == ordinal,
                        ffIndex: position + 1, srcId: position)
        }
    }

    /// With the catalogue listed, the ticked row is the plan's track and a
    /// reload asks for it by its catalogue ordinal.
    func testCatalogueRowsResolveToTheirCatalogueOrdinal() async {
        let model = PlayerViewModel()
        model.currentSelectedVersion = version(audio: ["eng", "jpn", "fra"])
        model.audioTracks = catalogueRows(["eng", "jpn", "fra"], playing: 1)
        model.audioTracksAreCatalogueRows = true
        model.selectedAudioId = model.playingAudioRowID
        model.loadAudioOrdinal = 1

        // Row 2 is the plan's track (ordinal 1); the engine's own track id
        // plays no part.
        XCTAssertEqual(model.selectedAudioId, 2)
        XCTAssertEqual(model.engineCatalogAudioOrdinal, 1)
        XCTAssertEqual(model.resolvedAudioTrackIndexForResume(), 1)
        await finish(model)
    }

    /// A pick from the catalogue rows is sent to the server by ordinal, and
    /// carries its language to next episodes.
    func testCatalogueRowPickTargetsItsOrdinal() async {
        let model = PlayerViewModel()
        model.currentSelectedVersion = version(audio: ["eng", "jpn", "fra"])
        let rows = catalogueRows(["eng", "jpn", "fra"], playing: 0)
        model.audioTracks = rows
        model.audioTracksAreCatalogueRows = true
        model.selectedAudioId = model.playingAudioRowID

        let target = model.queuedTrackTarget(forAudio: rows[2])
        XCTAssertEqual(target.selectionIndex, 2)
        XCTAssertEqual(target.audioTrackId, rows[2].trackId)
        XCTAssertEqual(model.viewingAudioLanguage(for: rows[2]), "fra")

        // The pick is published while the replan is asked for, and that is
        // what a reload reads back.
        model.selectedAudioId = rows[2].trackId
        XCTAssertEqual(model.resolvedAudioTrackIndexForResume(), 2)
        await finish(model)
    }

    /// A plan that ticks no row (its ordinal isn't in the file) leaves the
    /// selection empty, and the reload falls back to what the load asked for.
    func testCatalogueRowsWithNothingTickedSelectNothing() async {
        let model = PlayerViewModel()
        model.currentSelectedVersion = version(audio: ["eng", "jpn"])
        model.audioTracks = catalogueRows(["eng", "jpn"], playing: 9)
        model.audioTracksAreCatalogueRows = true
        model.selectedAudioId = model.playingAudioRowID
        model.loadAudioOrdinal = 1

        XCTAssertNil(model.selectedAudioId)
        XCTAssertNil(model.engineCatalogAudioOrdinal)
        XCTAssertEqual(model.resolvedAudioTrackIndexForResume(), 1)
        await finish(model)
    }

    // MARK: - Silo packaged plans, through the player

    private let transcode = PlaybackProtocolV3.PlanDelivery.transcodeHLS

    /// A player on a Silo plan for file 42, with a recorder for the replans
    /// it sends. The session bridge holds no server session, so a replan is
    /// recorded and then refused without reaching the network.
    private func siloModel(delivery: String, playing ordinal: Int,
                           catalogue: [String?] = ["eng", "jpn", "fra"]) throws -> (PlayerViewModel, PlayerTestRecorder) {
        let model = PlayerViewModel()
        let recorder = PlayerTestRecorder()
        model.testRecorder = recorder
        let plan = PlaybackEndFixtures.plan(sessionId: "fixture-session", durationSeconds: 7_200,
                                            delivery: delivery, selectedAudioIndex: ordinal)
        model.activePreparedProtocolV3 = PreparedPlaybackV3(
            playbackAttemptId: "apple:fixture-attempt",
            planAttemptId: "apple-plan:fixture-attempt",
            planAttemptKey: plan.planAttemptKey,
            outputContextId: ApplePlaybackV3Capabilities.snapshot().outputContextId,
            serverFeatures: [PlaybackProtocolV3.planFeature],
            plan: plan
        )
        model.currentSelectedVersion = version(audio: catalogue)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        model.currentWatchDetail = try decoder.decode(WatchDetail.self, from: Data(
            #"{"content_id":"fixture-movie","type":"movie","title":"Fixture"}"#.utf8
        ))
        let epoch = VividPlaybackController.LoadEpoch(rawValue: 1)
        model.activeVividLoadEpoch = epoch
        model.establishedVividLoadEpoch = epoch
        return (model, recorder)
    }

    /// Hands the engine a track list as its media core would, without
    /// opening a source. Ids are stream indexes, so video is 0 and the first
    /// audio stream is 1.
    private func publishEngineAudio(_ model: PlayerViewModel, streamIndexes: [Int64], selected: Int64) {
        model.vividEngine.debugReceiveProperty("track-list", value: streamIndexes.enumerated().map { position, index in
            ["type": "audio", "id": Int64(position + 1), "ff-index": index, "selected": index == selected,
             "codec": "aac"] as [String: Any]
        })
    }

    private func settleReplan(_ model: PlayerViewModel) async {
        for _ in 0..<8 {
            guard let task = model.protocolV3ReplanTask else { return }
            await task.value
            await Task.yield()
        }
    }

    private func audioReplans(_ recorder: PlayerTestRecorder) -> [Int?] {
        recorder.entries.compactMap { entry -> Int?? in
            guard case .serverReplan("audio_track_changed", let index) = entry else { return nil }
            return .some(index)
        }
    }

    /// A transcode's stream holds one unnamed audio track whose id is 1. The
    /// player publishes the file's three tracks and ticks the plan's, never
    /// the catalogue row that shares the engine track's id.
    func testAdoptingATranscodesInventoryListsTheCatalogueAndTicksThePlansTrack() async throws {
        let (model, _) = try siloModel(delivery: transcode, playing: 2)
        publishEngineAudio(model, streamIndexes: [1], selected: 1)
        XCTAssertEqual(model.vividEngine.audioTracks.map(\.id), [1])
        XCTAssertEqual(model.vividEngine.activeAudioTrackIndex, 1)

        model.adoptVividInventory()

        XCTAssertTrue(model.audioTracksAreCatalogueRows)
        XCTAssertEqual(model.audioTracks.map(\.lang), ["eng", "jpn", "fra"])
        XCTAssertEqual(model.audioTracks.map(\.srcId), [0, 1, 2])
        XCTAssertEqual(model.audioTracks.map(\.trackId), [1, 2, 3])
        // Row 3 is the plan's ordinal 2. Row 1 has the engine track's id.
        XCTAssertEqual(model.selectedAudioId, 3)
        XCTAssertEqual(model.resolvedAudioTrackIndexForResume(), 2)
        await finish(model)
    }

    /// The same load on the original file keeps the engine's own list and
    /// selection, as do downloads and Emby and Jellyfin direct plays.
    func testAdoptingADirectPlayInventoryKeepsTheEnginesTracks() async throws {
        let (model, _) = try siloModel(delivery: PlaybackProtocolV3.PlanDelivery.originalHTTP, playing: 1)
        publishEngineAudio(model, streamIndexes: [1, 2, 3], selected: 2)

        model.adoptVividInventory()

        XCTAssertFalse(model.audioTracksAreCatalogueRows)
        XCTAssertEqual(model.audioTracks.map(\.trackId), [1, 2, 3])
        XCTAssertEqual(model.selectedAudioId, 2)
        XCTAssertEqual(model.resolvedAudioTrackIndexForResume(), 1)

        // No plan and no transcode: a single track is listed as it is.
        model.activePreparedProtocolV3 = nil
        publishEngineAudio(model, streamIndexes: [1], selected: 1)
        model.adoptVividInventory()
        XCTAssertFalse(model.audioTracksAreCatalogueRows)
        XCTAssertEqual(model.audioTracks.map(\.trackId), [1])
        XCTAssertEqual(model.selectedAudioId, 1)
        await finish(model)
    }

    /// An Emby or Jellyfin transcode carries one audio track too, so its
    /// menu lists the file's, and a pick asks the server for a stream with
    /// that track at the same place.
    func testPickingAudioOnAnEmbyOrJellyfinTranscodeReloadsWithIt() async throws {
        let (model, recorder) = try siloModel(delivery: transcode, playing: 0)
        model.activePreparedProtocolV3 = nil
        model.serverTranscodeSubtitles = ServerTranscodeSubtitles(burnedIndex: nil, failedIndex: nil, copiesVideo: false)
        model.loadAudioOrdinal = 1
        model.currentTime = 600
        model.lastLoadRequest = PlayerViewModel.LoadRequest(
            contentId: "fixture-movie", preferredFileId: 42, preferredAudioTrackIndex: 1,
            preferredSubtitleTrackIndex: nil, preferredSidecarSubtitleTrackId: nil, startFromBeginning: false)
        var reloads: [PlayerViewModel.LoadRequest] = []
        model.debugFreshLoadInterceptor = { request, _ in
            reloads.append(request)
            return true
        }
        publishEngineAudio(model, streamIndexes: [1], selected: 1)
        model.adoptVividInventory()

        XCTAssertTrue(model.audioTracksAreCatalogueRows)
        XCTAssertEqual(model.audioTracks.map(\.lang), ["eng", "jpn", "fra"])
        XCTAssertEqual(model.selectedAudioId, 2, "the track the load asked for")
        XCTAssertEqual(model.resolvedAudioTrackIndexForResume(), 1)

        model.selectAudio(try XCTUnwrap(model.audioTracks.first { $0.srcId == 1 }))
        XCTAssertTrue(reloads.isEmpty, "it's already playing")

        model.selectAudio(try XCTUnwrap(model.audioTracks.last))
        XCTAssertEqual(reloads.map(\.preferredAudioTrackIndex), [2])
        XCTAssertEqual(reloads.first?.preferredFileId, 42)
        XCTAssertEqual(recorder.freshResumePosition, 600)
        XCTAssertEqual(audioReplans(recorder), [])
        XCTAssertEqual(model.viewingAudioLanguage, "fra", "next episodes follow the pick")
        await finish(model)
    }

    /// The engine's list stands when the stream carries more than one track,
    /// or the file has only one to offer.
    func testATranscodeKeepsTheEnginesTracksWhenThereIsNothingElseToList() async throws {
        for (streams, catalogue) in [([1, 2, 3], ["eng", "jpn", "fra"]), ([1], ["eng"])] as [([Int64], [String?])] {
            let (model, _) = try siloModel(delivery: transcode, playing: 0, catalogue: catalogue)
            model.activePreparedProtocolV3 = nil
            model.serverTranscodeSubtitles = ServerTranscodeSubtitles(burnedIndex: nil, failedIndex: nil, copiesVideo: false)
            model.loadAudioOrdinal = 0
            publishEngineAudio(model, streamIndexes: streams, selected: 1)
            model.adoptVividInventory()
            XCTAssertFalse(model.audioTracksAreCatalogueRows)
            XCTAssertEqual(model.audioTracks.map(\.trackId), streams)
            await finish(model)
        }
    }

    /// A held audio pick is for the engine's own tracks. On a transcode its
    /// ordinal 0 matches the stream's only track, which the engine already
    /// plays, so applying it would publish the engine's id (1) as the
    /// selection and tick the file's first track.
    func testAHeldAudioPickIsNotAppliedToCatalogueRows() async throws {
        let (model, _) = try siloModel(delivery: transcode, playing: 2)
        publishEngineAudio(model, streamIndexes: [1], selected: 1)
        model.pendingAudioFfIndex = 0
        XCTAssertTrue(model.isVividLoadEstablished)

        model.adoptVividInventory()

        XCTAssertEqual(model.selectedAudioId, 3)
        XCTAssertEqual(model.pendingAudioFfIndex, 0)
        await finish(model)
    }

    /// On the original file the held pick still drives the engine's tracks.
    func testAHeldAudioPickStillAppliesOnDirectPlay() async throws {
        let (model, _) = try siloModel(delivery: PlaybackProtocolV3.PlanDelivery.originalHTTP, playing: 2)
        publishEngineAudio(model, streamIndexes: [1, 2, 3], selected: 1)
        model.pendingAudioFfIndex = 2

        model.adoptVividInventory()

        XCTAssertNil(model.pendingAudioFfIndex)
        XCTAssertEqual(model.selectedAudioId, 3)
        await finish(model)
    }

    /// The engine reports a failed audio switch by putting its own track id
    /// back. Against catalogue rows that id is another track, so the plan's
    /// row is published instead.
    func testAFailedEngineAudioSwitchKeepsThePlansCatalogueRow() async throws {
        let (model, _) = try siloModel(delivery: transcode, playing: 2)
        publishEngineAudio(model, streamIndexes: [1], selected: 1)
        model.adoptVividInventory()
        // A pick that hasn't landed.
        model.selectedAudioId = 2
        // The failure belongs to a load that is still starting, so no
        // recovery follows and only the selection is put back.
        model.establishedVividLoadEpoch = nil

        model.handleVividFailure(PlaybackErrorInfo(
            kind: .audioTrackSwitchFailed,
            message: "Playback could not be set up with the selected audio track."
        ))

        XCTAssertEqual(model.selectedAudioId, 3)
        XCTAssertEqual(model.resolvedAudioTrackIndexForResume(), 2)
        await finish(model)
    }

    /// Picking a catalogue row asks the server for that track by its
    /// catalogue ordinal, and never switches the engine.
    func testPickingACatalogueRowSendsItsOrdinalToTheServer() async throws {
        let (model, recorder) = try siloModel(delivery: transcode, playing: 0)
        publishEngineAudio(model, streamIndexes: [1], selected: 1)
        model.adoptVividInventory()
        XCTAssertEqual(model.selectedAudioId, 1)
        let french = try XCTUnwrap(model.audioTracks.last)

        model.selectAudio(french)

        XCTAssertEqual(model.selectedAudioId, french.trackId)
        XCTAssertTrue(model.audioPickedForCurrentItem)
        XCTAssertEqual(model.viewingAudioLanguage, "fra")
        // The engine still plays the stream's only track.
        XCTAssertEqual(model.vividEngine.activeAudioTrackIndex, 1)
        await settleReplan(model)
        XCTAssertEqual(audioReplans(recorder), [2])
        await finish(model)
    }

    /// The restore a deferred pick goes through matches by server ordinal.
    /// The interim plan can swap engine rows for catalogue rows or back, and
    /// the same `trackId` then names another track.
    func testRestoringAPickMatchesByOrdinalAcrossRowKinds() async throws {
        // Picked from the engine's rows on direct play: stream 3, ordinal 1
        // (the file's audio streams are 2, 3 and 4).
        let (model, recorder) = try siloModel(delivery: transcode, playing: 0)
        publishEngineAudio(model, streamIndexes: [1], selected: 1)
        model.adoptVividInventory()
        XCTAssertEqual(model.selectedAudioId, 1)

        XCTAssertTrue(model.attemptProtocolV3Replan(
            position: 0,
            classification: "audio_track_changed",
            message: "Queued audio pick.",
            trackTarget: .init(audioTrackId: 3, selectionIndex: 1)
        ))

        // Catalogue row 2 is ordinal 1. Row 3 only shares the id.
        XCTAssertEqual(model.selectedAudioId, 2)
        await settleReplan(model)
        XCTAssertEqual(audioReplans(recorder), [1])
        await finish(model)

        // Picked from catalogue rows (row 2, ordinal 1), restored against the
        // engine's rows, where id 2 is the file's first audio stream.
        let (direct, directRecorder) = try siloModel(
            delivery: PlaybackProtocolV3.PlanDelivery.originalHTTP, playing: 0
        )
        publishEngineAudio(direct, streamIndexes: [2, 3, 4], selected: 2)
        direct.adoptVividInventory()
        XCTAssertEqual(direct.selectedAudioId, 2)

        XCTAssertTrue(direct.attemptProtocolV3Replan(
            position: 0,
            classification: "audio_track_changed",
            message: "Queued audio pick.",
            trackTarget: .init(audioTrackId: 2, selectionIndex: 1)
        ))

        XCTAssertEqual(direct.selectedAudioId, 3)
        await settleReplan(direct)
        XCTAssertEqual(audioReplans(directRecorder), [1])
        await finish(direct)
    }

    /// A pick made while another replan is in flight is queued with its
    /// server ordinal, survives an interim plan that swaps the row kind, and
    /// is what the drained replan asks Silo for. A stand-in task holds the
    /// queue, since finishing a real replan takes a live session.
    func testAPickQueuedBehindAReplanSurvivesAnInterimPlanOfTheOtherRowKind() async throws {
        // Catalogue rows on a transcode, swapped for engine rows by the
        // interim plan.
        let (model, recorder) = try siloModel(delivery: transcode, playing: 0)
        publishEngineAudio(model, streamIndexes: [1], selected: 1)
        model.adoptVividInventory()
        model.protocolV3ReplanTask = Task {}
        let french = try XCTUnwrap(model.audioTracks.last)
        model.selectAudio(french)
        XCTAssertEqual(audioReplans(recorder), [], "the pick waits for the replan in flight")
        XCTAssertEqual(model.pendingProtocolV3TrackChange?.target?.selectionIndex, 2)

        replacePlan(model, delivery: PlaybackProtocolV3.PlanDelivery.originalHTTP, playing: 0)
        publishEngineAudio(model, streamIndexes: [2, 3, 4], selected: 2)
        model.adoptVividInventory()
        XCTAssertFalse(model.audioTracksAreCatalogueRows)
        XCTAssertEqual(model.selectedAudioId, 2, "the interim plan republished its own track")

        model.protocolV3ReplanTask = nil
        XCTAssertTrue(model.drainQueuedProtocolV3TrackChange(canIssue: true))
        // Engine row 4 is ordinal 2; row 3 shares the catalogue row's id.
        XCTAssertEqual(model.selectedAudioId, 4)
        XCTAssertNil(model.pendingProtocolV3TrackChange)
        await settleReplan(model)
        XCTAssertEqual(audioReplans(recorder), [2])
        await finish(model)

        // Engine rows on direct play, swapped for catalogue rows.
        let (direct, directRecorder) = try siloModel(
            delivery: PlaybackProtocolV3.PlanDelivery.originalHTTP, playing: 0
        )
        publishEngineAudio(direct, streamIndexes: [2, 3, 4], selected: 2)
        direct.adoptVividInventory()
        direct.protocolV3ReplanTask = Task {}
        let japanese = try XCTUnwrap(direct.audioTracks.first { $0.srcId == 1 })
        direct.selectAudio(japanese)
        XCTAssertEqual(audioReplans(directRecorder), [])
        XCTAssertEqual(direct.pendingProtocolV3TrackChange?.target?.selectionIndex, 1)

        replacePlan(direct, delivery: transcode, playing: 0)
        publishEngineAudio(direct, streamIndexes: [1], selected: 1)
        direct.adoptVividInventory()
        XCTAssertTrue(direct.audioTracksAreCatalogueRows)
        XCTAssertEqual(direct.selectedAudioId, 1, "the interim plan republished its own track")

        direct.protocolV3ReplanTask = nil
        XCTAssertTrue(direct.drainQueuedProtocolV3TrackChange(canIssue: true))
        // Catalogue row 2 is ordinal 1; engine row 3 had that ordinal.
        XCTAssertEqual(direct.selectedAudioId, 2)
        await settleReplan(direct)
        XCTAssertEqual(audioReplans(directRecorder), [1])
        await finish(direct)
    }

    private func replacePlan(_ model: PlayerViewModel, delivery: String, playing ordinal: Int) {
        let plan = PlaybackEndFixtures.plan(sessionId: "fixture-session", durationSeconds: 7_200,
                                            delivery: delivery, selectedAudioIndex: ordinal)
        model.activePreparedProtocolV3 = PreparedPlaybackV3(
            playbackAttemptId: "apple:fixture-attempt",
            planAttemptId: "apple-plan:fixture-attempt",
            planAttemptKey: plan.planAttemptKey,
            outputContextId: ApplePlaybackV3Capabilities.snapshot().outputContextId,
            serverFeatures: [PlaybackProtocolV3.planFeature],
            plan: plan
        )
    }

    // MARK: - AirPlay

    /// During a hand-off the receiver plays the viewer's pick, so an
    /// inventory change keeps it; otherwise the playing row is published.
    func testAnInventoryChangeKeepsTheAirPlayPick() {
        let rows = [audio(1, lang: "eng", ordinal: 0), audio(2, lang: "jpn", ordinal: 1)]
        XCTAssertEqual(PlayerViewModel.publishedAudioRowID(playing: 1, current: 2, rows: rows, handOffEngaged: true), 2)
        XCTAssertEqual(PlayerViewModel.publishedAudioRowID(playing: 1, current: 2, rows: rows, handOffEngaged: false), 1)
        // A pick that names no row any more gives way to the playing row.
        XCTAssertEqual(PlayerViewModel.publishedAudioRowID(playing: 1, current: 9, rows: rows, handOffEngaged: true), 1)
        XCTAssertEqual(PlayerViewModel.publishedAudioRowID(playing: 1, current: nil, rows: rows, handOffEngaged: true), 1)
    }

    // MARK: - Next episodes

    func testNextEpisodePrefersTheLanguagePickedInThisViewing() {
        let both = [catalogueAudio("eng"), catalogueAudio("jpn")]
        XCTAssertEqual(
            VividInitialAudioPreference.preferredLanguage(viewing: "jpn", settings: "en", tracks: both),
            "jpn"
        )
        XCTAssertEqual(
            VividInitialAudioPreference.selectedOrdinal(
                manual: nil, tracks: both,
                preferredLanguage: VividInitialAudioPreference.preferredLanguage(
                    viewing: "jpn", settings: "en", tracks: both
                )
            ),
            1
        )
        // Nothing picked: Settings.
        XCTAssertEqual(
            VividInitialAudioPreference.preferredLanguage(viewing: nil, settings: "en", tracks: both),
            "en"
        )
        // An episode without the picked language follows Settings, not
        // straight to English.
        let frenchAndEnglish = [catalogueAudio("eng"), catalogueAudio("fra")]
        XCTAssertEqual(
            VividInitialAudioPreference.preferredLanguage(viewing: "jpn", settings: "fr", tracks: frenchAndEnglish),
            "fr"
        )
    }

    /// A switch in the player carries its language to the next episodes.
    func testAudioPickInThePlayerCarriesItsLanguage() async {
        let model = PlayerViewModel()
        model.currentSelectedVersion = version(audio: ["eng", "jpn"])
        let english = audio(1, lang: "eng", ordinal: 0)
        let japanese = audio(2, lang: "jpn", ordinal: 1)
        model.audioTracks = [english, japanese]
        model.selectedAudioId = 1
        model.selectAudio(japanese)
        XCTAssertEqual(model.viewingAudioLanguage, "jpn")
        await finish(model)
    }

    /// An untagged stream takes the catalogue's language for that track; a
    /// track with no language at all carries nothing, so Settings applies.
    func testViewingLanguageFallsBackToTheCatalogue() {
        let catalog = [catalogueAudio("eng"), catalogueAudio("jpn"), catalogueAudio("und")]
        XCTAssertEqual(PlayerViewModel.viewingAudioLanguage(stream: nil, catalog: catalog, ordinal: 1), "jpn")
        XCTAssertEqual(PlayerViewModel.viewingAudioLanguage(stream: "ger", catalog: catalog, ordinal: 1), "ger")
        XCTAssertNil(PlayerViewModel.viewingAudioLanguage(stream: nil, catalog: catalog, ordinal: 2))
        XCTAssertNil(PlayerViewModel.viewingAudioLanguage(stream: nil, catalog: catalog, ordinal: 7))
        XCTAssertNil(PlayerViewModel.viewingAudioLanguage(stream: nil, catalog: [], ordinal: nil))
    }

    // MARK: - Emby and Jellyfin reports

    func testReportedTracksNameWhatIsPlaying() async {
        let model = PlayerViewModel()
        model.currentSelectedVersion = version(audio: ["eng", "jpn"])
        model.audioTracks = [audio(1, lang: "eng", ordinal: 0), audio(2, lang: "jpn", ordinal: 1)]
        model.selectedAudioId = 2
        let sidecarID = SubtitleTrackIdSpace.makeSidecarTrackId(urlIndex: 7)
        let openSubtitlesID: Int64 = 9_000_000_001
        model.subtitleTracks = [subtitle(3, ffIndex: 3), subtitle(sidecarID, external: true),
                                subtitle(openSubtitlesID, external: true)]

        model.selectedSubtitleId = nil
        XCTAssertEqual(model.playingTracksForServer, .init(audioOrdinal: 1, subtitle: .off))
        model.selectedSubtitleId = 3
        XCTAssertEqual(model.playingTracksForServer.subtitle, .embedded(3))
        model.selectedSubtitleId = sidecarID
        XCTAssertEqual(model.playingTracksForServer.subtitle, .serverStream(7))
        model.selectedSubtitleId = openSubtitlesID
        XCTAssertEqual(model.playingTracksForServer.subtitle, .off)

        // A transcode's single track can't be named by the file's ordinal.
        model.audioTracks = [audio(1, lang: "jpn", ordinal: 0)]
        model.selectedAudioId = 1
        XCTAssertNil(model.playingTracksForServer.audioOrdinal)
        await finish(model)
    }

    func testReportedStreamIndexesMapToTheServersStreams() {
        let audioStreams: [Int?] = [1, 2]
        let japanese = MediaServerPlayingTracks(audioOrdinal: 1, subtitle: .embedded(5))
        XCTAssertTrue(japanese.streamIndexes(
            audioStreamIndexes: audioStreams, directPlay: true, initialAudio: 1, initialSubtitle: nil
        ) == (2, 5))
        // A transcode keeps what the session asked for: its own audio, and no
        // embedded stream index that names a container it isn't sending.
        XCTAssertTrue(MediaServerPlayingTracks(audioOrdinal: nil, subtitle: .embedded(5)).streamIndexes(
            audioStreamIndexes: audioStreams, directPlay: false, initialAudio: 2, initialSubtitle: nil
        ) == (2, -1))
        XCTAssertTrue(MediaServerPlayingTracks(audioOrdinal: 0, subtitle: .serverStream(9)).streamIndexes(
            audioStreamIndexes: audioStreams, directPlay: false, initialAudio: 2, initialSubtitle: nil
        ) == (1, 9))
        // Before the player has said anything, the session's own tracks.
        XCTAssertTrue(MediaServerPlayingTracks().streamIndexes(
            audioStreamIndexes: audioStreams, directPlay: true, initialAudio: 1, initialSubtitle: nil
        ) == (1, -1))
    }
}
