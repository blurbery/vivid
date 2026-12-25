import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Extended comes first and has the best file; Theatrical has two.
private let films = """
    [{"fileId":1,"resolution":"2160p","editionRaw":"Extended","editionKey":"extended"},
     {"fileId":2,"resolution":"1080p","editionRaw":"Theatrical","editionKey":"theatrical"},
     {"fileId":3,"resolution":"720p","editionRaw":"Theatrical","editionKey":"theatrical"}]
    """
private let oneCut = #"[{"fileId":1,"resolution":"2160p"},{"fileId":2,"resolution":"1080p"}]"#

/// A saved position belongs to the cut it was made on. Every test has its own
/// store and its own copies; nothing reads the signed-in profile's.
@MainActor
final class EditionResumeTests: XCTestCase {
    private typealias Bridge = PlaybackSessionBridge
    private typealias Place = EditionState.Place

    private func store() throws -> EditionMemory {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        return EditionMemory(defaults: defaults) { "one" }
    }

    /// Progress as Silo sends it, or without a file as Emby and Jellyfin do.
    private func json(_ id: String, type: String, versions: String, position: Double?, lastFile: Int?) -> Data {
        var progress = #"{"durationSeconds":7200"#
        if let position { progress += #","positionSeconds":\#(position),"isInProgress":true"# }
        if let lastFile { progress += #","lastFileId":\#(lastFile)"# }
        return Data(
            #"{"contentId":"\#(id)","type":"\#(type)","title":"T","seriesId":"show","versions":\#(versions),"userData":\#(progress)}}"#.utf8
        )
    }

    private func watch(_ id: String, type: String = "movie", versions: String = films, position: Double? = 3_600,
                       lastFile: Int? = nil) throws -> WatchDetail {
        try JSONDecoder().decode(WatchDetail.self, from: json(id, type: type, versions: versions, position: position,
                                                              lastFile: lastFile))
    }

    private func item(_ id: String, type: String = "movie", versions: String = films, position: Double? = 3_600,
                      lastFile: Int? = nil) throws -> ItemDetail {
        try JSONDecoder().decode(ItemDetail.self, from: json(id, type: type, versions: versions, position: position,
                                                             lastFile: lastFile))
    }

    /// The files a player noted as streamed, for a later start from Home.
    private var streamed: [Int] = []

    private func play(_ edition: String, _ id: String = "film", isEpisode: Bool = false, isWatched: Bool = true,
                      in memory: EditionMemory) throws -> EditionMemory.Play {
        .init(owner: try XCTUnwrap(memory.owner("one")), contentId: id, edition: edition, isEpisode: isEpisode,
              isWatched: isWatched)
    }

    // MARK: Whose place it is

    func testTheCutLastWatchedHoldsThePlace() throws {
        let memory = try store()
        memory.notePlace(3_590, for: try play("theatrical", in: memory))
        XCTAssertEqual(memory.state(of: try watch("film")).positionEdition, "theatrical", "Emby and Jellyfin name no cut")
        XCTAssertEqual(memory.state(of: try watch("film", position: 3_590, lastFile: 1)).positionEdition, "theatrical",
                       "Silo's last file can be one closed straight away")
        XCTAssertNil(memory.state(of: try watch("film", position: 5_000)).positionEdition, "watched on elsewhere")
        XCTAssertNil(memory.choices(for: "one").titles["film"]?.chosen, "watching isn't picking")
    }

    /// Silo names Extended, on another device say. Only the very position
    /// Theatrical was left at is still Theatrical's; one close to it was
    /// reached by Extended.
    func testAPositionOnlyCloseToAnOldPlaceIsTheNamedCuts() throws {
        let memory = try store()
        memory.notePlace(3_580, for: try play("theatrical", in: memory))
        memory.notePlace(3_590, for: try play("theatrical", in: memory))
        memory.pick(2, contentId: "film", seriesId: nil, in: memory.state(of: try watch("film", position: 3_590, lastFile: 2)))
        for (position, holder) in [(3_590.0, "theatrical"), (3_590.4, "theatrical"), (3_600, "extended"), (3_570, "extended")] {
            let state = memory.state(of: try watch("film", position: position, lastFile: 1))
            XCTAssertEqual(state.positionEdition, holder, "\(position)")
            XCTAssertEqual(state.opening, holder, "\(position)")
        }
        // Its own cut named, or none, needs no more than a close one.
        XCTAssertEqual(memory.state(of: try watch("film", lastFile: 2)).positionEdition, "theatrical")
        XCTAssertEqual(memory.state(of: try watch("film")).positionEdition, "theatrical")
    }

    /// Silo answers a report near the start and leaves the position alone.
    /// Whose it is changes only once a reading shows it replaced.
    func testAReportTheServerPassedOverLeavesThePlaceWhereItWas() throws {
        let memory = try store()
        memory.notePlace(3_600, for: try play("theatrical", in: memory))
        memory.pick(2, contentId: "film", seriesId: nil, in: memory.state(of: try watch("film", lastFile: 2)))
        memory.notePlace(40, for: try play("extended", in: memory))
        memory.notePlace(420, for: try play("extended", in: memory))
        let unmoved = memory.state(of: try watch("film", lastFile: 1))
        XCTAssertEqual(unmoved.positionEdition, "theatrical")
        XCTAssertEqual(unmoved.opening, "theatrical")
        let replaced = memory.state(of: try watch("film", position: 420, lastFile: 1))
        XCTAssertEqual(replaced.positionEdition, "extended")
        XCTAssertEqual(replaced.opening, "extended")
    }

    /// Two cuts near the same position: the nearer place, then the later.
    func testTheNearestPlaceTellsWhoseAPositionIs() throws {
        let memory = try store()
        memory.notePlace(3_600, for: try play("theatrical", in: memory))
        memory.notePlace(3_580, for: try play("extended", in: memory))
        XCTAssertEqual(memory.edition(at: 3_600, contentId: "film"), "theatrical")
        XCTAssertEqual(memory.edition(at: 3_580, contentId: "film"), "extended")
        memory.notePlace(3_600, for: try play("extended", in: memory))
        XCTAssertEqual(memory.edition(at: 3_600, contentId: "film"), "extended")
    }

    func testWatchingAnotherCutMovesAFilmsPickButNotASeries() throws {
        let memory = try store()
        let film = try watch("film", position: nil)
        memory.pick(1, contentId: "film", seriesId: nil, in: memory.state(of: film))
        memory.notePlace(3_600, for: try play("theatrical", in: memory))
        XCTAssertEqual(memory.state(of: try watch("film")).opening, "theatrical")
        // Watched on another device since.
        XCTAssertEqual(memory.state(of: try watch("film", position: 900, lastFile: 1)).opening, "extended")

        let episode = try watch("e1", type: "episode", position: nil)
        memory.pick(1, contentId: "e1", seriesId: "show", in: memory.state(of: episode))
        memory.notePlace(600, for: try play("theatrical", "e1", isEpisode: true, in: memory))
        XCTAssertEqual(memory.state(of: try watch("e2", type: "episode", position: nil)).opening, "extended")
    }

    /// Extended was picked, then Theatrical resumed from Home and closed.
    func testAPickMovesOnlyOnceAnotherCutHasReallyBeenWatched() throws {
        let memory = try store()
        memory.notePlace(3_600, for: try play("theatrical", in: memory))
        memory.pick(1, contentId: "film", seriesId: nil, in: memory.state(of: try watch("film", lastFile: 2)))
        let model = try player(memory)
        try start(2, of: try watch("film", lastFile: 2), in: model)
        watch(5, in: model)
        memory.notePlace(3_605, for: try XCTUnwrap(model.editionPlay))
        XCTAssertEqual(memory.state(of: try watch("film", position: 3_605, lastFile: 2)).opening, "extended")

        watch(25, in: model)
        memory.notePlace(3_630, for: try XCTUnwrap(model.editionPlay))
        XCTAssertEqual(memory.state(of: try watch("film", position: 3_630, lastFile: 2)).opening, "theatrical")
    }

    /// The player closes on Extended and Theatrical is picked before the
    /// server answers. The answer is older news than the pick.
    func testAReportSentBeforeAPickLeavesThePick() throws {
        for isFinished in [false, true] {
            let memory = try store()
            let extended = try play("extended", in: memory)
            memory.notePlace(3_590, for: extended)
            let sentAt = ContinuousClock.now
            memory.pick(2, contentId: "film", seriesId: nil, in: memory.state(of: try watch("film", position: nil)))
            memory.notePlace(3_600, for: extended, isFinished: isFinished, sentAt: sentAt)
            XCTAssertEqual(memory.place(contentId: "film"), Place(edition: "extended", position: 3_600))
            for lastFile in [1, nil] {
                let state = memory.state(of: try watch("film", lastFile: lastFile))
                XCTAssertEqual(state.opening, "theatrical")
                XCTAssertEqual(state.positionEdition, "extended", "its place is still its own")
            }
            // Finished, and Silo says so.
            let done = try JSONDecoder().decode(LeafItemUserData.self, from: Data(#"{"played":true,"lastFileId":1}"#.utf8))
            XCTAssertEqual(memory.state(contentId: "film", seriesId: nil, versions: try watch("film").versions,
                                        userData: done).opening, "theatrical")
            // Watched again since the pick, Extended counts as ever.
            memory.notePlace(3_640, for: extended)
            XCTAssertEqual(memory.state(of: try watch("film", position: 3_640, lastFile: 1)).opening, "extended")
        }
    }

    /// The page still has details from before Extended was watched, naming a
    /// third cut as finished, until fresh ones name Extended. Neither is newer
    /// than the pick.
    func testAPickOutlastsThePagesOldDetailsToo() throws {
        let cuts = #"[{"fileId":1,"editionKey":"extended"},{"fileId":2,"editionKey":"theatrical"},{"fileId":3,"editionKey":"imax"}]"#
        let versions = try watch("film", versions: cuts).versions
        let memory = try store()
        func state(_ lastFile: Int) throws -> EditionState {
            let finished = try JSONDecoder().decode(LeafItemUserData.self, from: Data(
                #"{"played":true,"lastFileId":\#(lastFile)}"#.utf8))
            return memory.state(contentId: "film", seriesId: nil, versions: versions, userData: finished)
        }
        let extended = try play("extended", in: memory)
        let sentAt = ContinuousClock.now
        memory.pick(2, contentId: "film", seriesId: nil, in: try state(3))
        // The last timed report, then the closing one.
        memory.notePlace(3_590, for: extended, sentAt: sentAt)
        memory.notePlace(3_600, for: extended, isFinished: true, sentAt: sentAt)
        XCTAssertEqual(try state(3).opening, "theatrical", "the page's old details")
        XCTAssertEqual(try state(1).opening, "theatrical", "the fresh ones")
        // Finished again after the pick, it moves.
        memory.notePlace(7_190, for: extended, isFinished: true)
        XCTAssertEqual(try state(1).opening, "extended")
    }

    /// Silo names a file as soon as it starts, watched or not.
    func testAFileOnlyStartedDoesNotReplaceThePick() throws {
        let memory = try store()
        memory.pick(1, contentId: "film", seriesId: nil, in: memory.state(of: try watch("film", position: nil)))
        XCTAssertEqual(memory.state(of: try watch("film", position: 5, lastFile: 2)).opening, "extended")
        memory.notePlace(3_600, for: try play("extended", in: memory))
        XCTAssertEqual(memory.state(of: try watch("film", lastFile: 2)).opening, "extended")
        XCTAssertEqual(memory.state(of: try watch("film", position: 5_000, lastFile: 2)).opening, "theatrical",
                       "watched further elsewhere")
    }

    /// A progress reply can arrive after its profile was deleted.
    func testALateReplyNeverBringsBackADeletedProfile() throws {
        let memory = try store()
        let late = try play("extended", in: memory)
        let owner = memory.owner("one")
        memory.notePlace(600, for: late)
        memory.clear(profile: "one")
        memory.notePlace(620, for: late)
        memory.keep(Place(edition: "extended", position: 620), contentId: "film", owner: owner)
        XCTAssertEqual(memory.choices(for: "one"), EditionMemory.Choices())
        // The same profile saved again is a new one.
        memory.notePlace(640, for: try play("extended", in: memory))
        XCTAssertEqual(memory.place(contentId: "film")?.position, 640)
    }

    func testAPlayerOpenBeforeTheDeletionWritesNothingAfterIt() throws {
        let memory = try store()
        let model = try player(memory)
        memory.clear(profile: "one")
        try start(1, of: try watch("film", lastFile: 2), in: model)
        memory.notePlace(600, for: try XCTUnwrap(model.editionPlay))
        XCTAssertEqual(memory.choices(for: "one"), EditionMemory.Choices())
    }

    // MARK: Where a start begins

    private func startsOver(_ file: Int, _ detail: WatchDetail, _ change: (inout Bridge.StartRequest) -> Void = { _ in }) throws -> Bool {
        var request = Bridge.StartRequest(contentId: detail.contentId, startFromBeginning: false)
        change(&request)
        return Bridge.startsOver(try XCTUnwrap(detail.versions.first { $0.fileId == file }), for: request,
                                 in: Bridge.editions(of: detail, for: request))
    }

    /// The queue, Next Up and links name no position, and so does a page.
    func testAnotherCutStartsAtItsBeginning() throws {
        let silo = try watch("film", lastFile: 2)
        XCTAssertTrue(try startsOver(1, silo))
        XCTAssertFalse(try startsOver(2, silo))
        XCTAssertFalse(try startsOver(3, silo), "another version of the same cut")
        XCTAssertFalse(try startsOver(1, silo) { $0.resumePosition = 1_200 }, "a reload keeps its own place")

        let emby = try watch("film")
        XCTAssertFalse(try startsOver(1, emby), "not known, so it resumes as it did")
        XCTAssertTrue(try startsOver(1, emby) { $0.rememberedEdition = .init(place: Place(edition: "theatrical", position: 3_600)) })
        let plain = try watch("plain", versions: oneCut, lastFile: 1)
        XCTAssertFalse(try startsOver(2, plain) { $0.rememberedEdition = .init(place: Place(edition: "theatrical", position: 3_600)) })
    }

    // MARK: Progress

    private func prepared(_ detail: WatchDetail, file: Int) throws -> PreparedPlayback {
        PreparedPlayback(
            watchDetail: detail, selectedVersion: try XCTUnwrap(detail.versions.first { $0.fileId == file }),
            session: PlaybackSessionResponse(
                sessionId: "session", userId: nil, profileId: nil, mediaFileId: file, playMethod: "DirectPlay",
                position: 0, isPaused: false, streamUrl: "", audioTrackIndex: nil, durationSeconds: 7_200,
                subtitleUrls: nil, playbackInfo: nil)
        )
    }

    private func player(_ memory: EditionMemory) throws -> PlayerViewModel {
        let model = try PlayerPolishFixture.make(in: self).model
        model.editionMemory = memory
        model.seriesProfileID = "one"
        model.downloadedCopies.rememberVersion = { _, version, _ in self.streamed.append(version.fileId) }
        return model
    }

    private func start(_ file: Int, of detail: WatchDetail, in model: PlayerViewModel) throws {
        model.hasStartedPlayback = false
        model.currentWatchDetail = detail
        let start = try prepared(detail, file: file)
        model.currentSelectedVersion = start.selectedVersion
        model.followEdition(of: start, request: try XCTUnwrap(model.lastLoadRequest))
        model.hasStartedPlayback = true
        model.currentTime = 0
    }

    private func watch(_ seconds: Double, in model: PlayerViewModel) {
        for _ in 0..<Int(seconds) {
            model.countCutPlay(until: model.currentTime + 1)
            model.currentTime += 1
        }
    }

    func testAnotherCutReportsNothingUntilItHasReallyPlayed() throws {
        let memory = try store()
        let model = try player(memory)
        let film = try watch("film", lastFile: 2)
        try start(1, of: film, in: model)
        model.rememberStreamedVersion(try prepared(film, file: 1))
        XCTAssertFalse(model.progressIsEligible)
        XCTAssertTrue(streamed.isEmpty)
        // Silo now names the extended file, but the place is still the
        // theatrical cut's.
        XCTAssertEqual(memory.state(of: try watch("film", lastFile: 1)).positionEdition, "theatrical")

        watch(20, in: model)
        model.countCutPlay(until: 3_000)
        model.currentTime = 3_000
        XCTAssertFalse(model.progressIsEligible, "a jump along the timeline isn't watching")
        // A reload of what's playing doesn't start the count again.
        model.followEdition(of: try prepared(try watch("film", lastFile: 1), file: 1), request: try XCTUnwrap(model.lastLoadRequest))
        watch(10, in: model)
        XCTAssertTrue(model.progressIsEligible)
        XCTAssertEqual(streamed, [1])
        XCTAssertEqual(model.editionPlay, try play("extended", in: memory))
    }

    /// The server could only carry on with another cut: a new viewing of it,
    /// whose position waits, not the old one's.
    func testAReloadThatOpensAnotherCutStartsItsOwnViewing() throws {
        let memory = try store()
        let model = try player(memory)
        let film = try watch("film", lastFile: 2)
        try start(2, of: film, in: model)
        watch(40, in: model)
        XCTAssertTrue(model.progressIsEligible)
        var reload = try XCTUnwrap(model.lastLoadRequest)
        reload.edition = "theatrical"
        model.followEdition(of: try prepared(film, file: 1), request: reload)
        XCTAssertFalse(model.hasStartedPlayback)
        model.hasStartedPlayback = true
        XCTAssertFalse(model.progressIsEligible)
        XCTAssertEqual(model.editionPlay?.isWatched, false)
    }

    /// Extended was watched offline, and the server still has Theatrical's
    /// place. Streaming Extended carries on from its own.
    func testACutWithAnUnsentPlaceIsNotHeldBack() throws {
        let memory = try store()
        memory.notePlace(600, for: try play("extended", in: memory))
        let model = try player(memory)
        model.downloadedCopies.hasUnsentPosition = { _ in true }
        model.downloadedCopies.savedProgress = { _ in
            SavedProgress(position: 600, duration: 7_200, completed: false, updatedAt: Date(timeIntervalSince1970: 0))
        }
        try start(1, of: try watch("film", lastFile: 2), in: model)
        XCTAssertTrue(model.progressIsEligible)
        XCTAssertEqual(memory.place(contentId: "film")?.edition, "extended")
    }

    /// Emby and Jellyfin clear the position when told of one this early.
    func testAnotherCutWaitsUntilItsPositionWouldBeSaved() throws {
        let model = try player(try store())
        try start(1, of: try watch("film", lastFile: 2), in: model)
        model.duration = 7_200
        watch(359, in: model)
        XCTAssertFalse(model.progressIsEligible)
        watch(1, in: model)
        XCTAssertTrue(model.progressIsEligible)
    }

    /// Watched for long enough, sought past the start and back again: each
    /// position is judged as it's sent.
    func testAPositionNearTheStartIsNeverReportedOverAnotherCuts() throws {
        let model = try player(try store())
        try start(1, of: try watch("film", lastFile: 2), in: model)
        model.duration = 7_200
        watch(40, in: model)
        model.currentTime = 1_200
        XCTAssertTrue(model.progressIsEligible)
        watch(1, in: model)
        XCTAssertEqual(streamed, [1])
        model.currentTime = 100
        XCTAssertFalse(model.progressIsEligible)
        XCTAssertEqual(model.recoveryReportPosition(100), 0)
        XCTAssertFalse(model.mayReplaceSavedPlace(at: 100), "what a receiver is handed")
        XCTAssertTrue(model.progressIsEligible(at: 1_200))
        model.completedPlaybackContentId = "film"
        XCTAssertTrue(model.progressIsEligible)
    }

    func testFinishingACutCountsHoweverShort() throws {
        let model = try player(try store())
        try start(1, of: try watch("film", lastFile: 2), in: model)
        model.completedPlaybackContentId = "film"
        XCTAssertTrue(model.progressIsEligible)
    }

    func testNothingIsHeldBackWithoutAnotherCutsPlace() throws {
        let model = try player(try store())
        for (file, detail) in [
            (2, try watch("film", lastFile: 2)), (3, try watch("film", lastFile: 2)), (1, try watch("film")),
            (1, try watch("film", position: nil, lastFile: 2)), (1, try watch("film", position: 20, lastFile: 2)),
            (2, try watch("plain", versions: oneCut, lastFile: 1)),
            (2, try watch("e1", type: "episode", versions: oneCut, lastFile: 1)),
        ] {
            try start(file, of: detail, in: model)
            XCTAssertTrue(model.progressIsEligible)
        }
        XCTAssertNil(model.editionPlay, "a title with one cut keeps nothing")
    }

    /// The next title's own state replaces the last one's.
    func testAHeldBackCutDoesNotHoldBackTheNextTitle() throws {
        let model = try player(try store())
        try start(1, of: try watch("film", lastFile: 2), in: model)
        XCTAssertFalse(model.progressIsEligible)
        try start(2, of: try watch("plain", versions: oneCut), in: model)
        XCTAssertTrue(model.progressIsEligible)
    }

    func testADownloadsProgressWaitsToo() throws {
        let memory = try store()
        let model = try player(memory)
        let context = PlayerViewModel.OfflinePlaybackContext(downloadId: "copy", mediaItemId: "film")
        func saved() -> Int {
            (model.testRecorder?.entries ?? []).filter {
                if case .offlineProgress = $0 { true } else { false }
            }.count
        }
        model.editionPlay = try play("extended", isWatched: false, in: memory)
        model.hasStartedPlayback = true
        model.holdsOtherCutPlace = true
        model.recordOfflineProgress(context: context, position: 12)
        XCTAssertEqual(saved(), 0)
        XCTAssertNil(memory.place(contentId: "film"))
        model.holdsOtherCutPlace = false
        model.recordOfflineProgress(context: context, position: 40)
        XCTAssertEqual(saved(), 1)
        XCTAssertEqual(memory.place(contentId: "film"), Place(edition: "extended", position: 40))
    }

    // MARK: Downloaded copies

    private func copy(_ id: String = "copy", file: Int, edition: String?, of film: String = "film") -> DownloadRecord {
        var record = DownloadRecord(
            id: id, contentId: film, episodeId: nil, mediaFileId: file, format: "original", serverStatus: "ready",
            localStatus: .completed, fileSize: 100, bytesDownloaded: 100, mediaFilename: "media.mp4",
            manifestFilename: "manifest.json", type: "movie", registeredAt: Date(timeIntervalSince1970: 0)
        )
        record.edition = edition
        return record
    }

    func testACopyOfAnotherCutStartsAtItsBeginning() throws {
        let memory = try store()
        let model = try player(memory)
        let id = UUID().uuidString
        memory.keep(Place(edition: "theatrical", position: 3_600), contentId: id)
        XCTAssertTrue(model.copyStartsOver(copy(file: 1, edition: "extended", of: id), from: 3_600))
        XCTAssertFalse(model.copyStartsOver(copy(file: 2, edition: "theatrical", of: id), from: 3_600))
        XCTAssertFalse(model.copyStartsOver(copy(file: 1, edition: "extended", of: id), from: 900), "its own place")
        XCTAssertFalse(model.copyStartsOver(copy(file: 1, edition: nil, of: id), from: 3_600), "a cut that can't be told")
        XCTAssertFalse(model.copyStartsOver(copy(file: 1, edition: "extended", of: id), from: nil))
        // Its page in Downloads offers Resume only where the player resumes.
        let saved = SavedProgress(position: 3_600, duration: 9_000, completed: false, updatedAt: Date())
        XCTAssertNil(copy(file: 1, edition: "extended", of: id).ownProgress(saved, memory: memory))
        XCTAssertEqual(copy(file: 2, edition: "theatrical", of: id).ownProgress(saved, memory: memory)?.position, 3_600)
        XCTAssertEqual(copy(file: 1, edition: nil, of: id).ownProgress(saved, memory: memory)?.position, 3_600)
    }

    /// Extended was left at 600 s here, and Silo has Theatrical at 615, from
    /// another device. The page knows whose 615 is; the number alone doesn't
    /// say. The same number with nobody to vouch for it is still checked.
    func testACopyResumesAtAPlaceItsPageKnowsIsItsOwn() throws {
        let memory = try store()
        let id = UUID().uuidString
        memory.keep(Place(edition: "extended", position: 600), contentId: id)
        let theatrical = copy(file: 2, edition: "theatrical", of: id)

        func startsOver(_ edition: String?, of copy: DownloadRecord) throws -> Bool {
            let model = try player(memory)
            model.viewingProfile = { "one" }
            var asked: PlayerViewModel.LoadRequest?
            model.debugFreshLoadInterceptor = { request, _ in
                asked = request
                return true
            }
            model.loadAndPlay(contentId: id, startFromBeginning: false, resumePositionOverride: 615, edition: edition,
                              offlineDownloadId: "copy")
            let request = try XCTUnwrap(asked)
            XCTAssertNil(request.edition, "a download chooses no file by its cut")
            // A Retry before the first picture still knows.
            let retry = request.copyForRecovery(preferredFileId: nil, preferredAudioTrackIndex: nil,
                                                preferredSubtitleTrackIndex: nil, preferredSidecarSubtitleTrackId: nil,
                                                offlineDownloadId: "copy")
            XCTAssertEqual(retry.resumeEdition, request.resumeEdition)
            return model.copyStartsOver(copy, from: 615, madeOn: request.resumeEdition)
        }
        XCTAssertFalse(try startsOver("theatrical", of: theatrical))
        XCTAssertTrue(try startsOver(nil, of: theatrical))
        // Resumed there, it reports from the first second: the position it
        // replaces is its own. Otherwise Extended's place is left alone.
        let model = try player(memory)
        func held(_ holder: String?) -> Place? {
            model.placeOfAnotherCut(than: "theatrical", contentId: id, saved: nil, holder: holder)
        }
        XCTAssertNil(held("theatrical"))
        XCTAssertEqual(held(nil)?.edition, "extended")
        XCTAssertEqual(held("extended")?.edition, "extended")
        // The download is of another cut by the time it opens.
        memory.keep(Place(edition: "theatrical", position: 615), contentId: id)
        XCTAssertTrue(try startsOver("theatrical", of: copy(file: 1, edition: "extended", of: id)))
    }

    func testAPageUsesACopyOnlyOfThePickedCut() throws {
        let versions = try watch("film").versions
        let extended = WantedVersion(fileId: 1, versions: versions)
        for isReachable in [true, false] {
            XCTAssertTrue(extended.permitsOnPage(copy(file: 1, edition: nil), isServerReachable: isReachable))
            XCTAssertFalse(extended.permitsOnPage(copy(file: 2, edition: nil), isServerReachable: isReachable))
            XCTAssertTrue(extended.permitsOnPage(copy(file: 9, edition: "extended"), isServerReachable: isReachable),
                          "its file was replaced on the server")
            XCTAssertFalse(extended.permitsOnPage(copy(file: 9, edition: "theatrical"), isServerReachable: isReachable))
        }
        XCTAssertFalse(extended.permitsOnPage(copy(file: 9, edition: nil), isServerReachable: true))
        XCTAssertTrue(extended.permitsOnPage(copy(file: 9, edition: nil), isServerReachable: false), "all there is")
        let plain = WantedVersion(fileId: 1, versions: try watch("plain", versions: oneCut).versions)
        for record in [copy(file: 2, edition: nil), copy(file: 9, edition: "renamed"), copy(file: 9, edition: nil)] {
            XCTAssertTrue(plain.permitsOnPage(record, isServerReachable: true))
        }
    }

    func testHomeAsksForACopyOfTheCutHoldingThePlace() throws {
        let memory = try store()
        XCTAssertNil(memory.state(of: try watch("film")).resumeVersion)
        XCTAssertEqual(memory.state(of: try watch("film", lastFile: 3)).resumeVersion?.fileId, 3)
        memory.keep(Place(edition: "theatrical", position: 3_600), contentId: "film")
        XCTAssertEqual(memory.state(of: try watch("film")).resumeVersion?.fileId, 2)
        XCTAssertEqual(memory.state(of: try watch("film", lastFile: 1)).resumeVersion?.fileId, 2)
        XCTAssertEqual(memory.state(of: try watch("plain", versions: oneCut, lastFile: 2)).resumeVersion?.fileId, 2)
    }

    // MARK: Pages

    #if os(tvOS)
    /// A Theatrical file was picked, and a library update removed it while the
    /// page was open. Extended has the saved place. Theatrical's other file
    /// plays.
    func testAPickedFileThatHasGoneKeepsItsCut() throws {
        func offered(_ versions: String) throws -> [Int] {
            let route = TVDetailPlaybackRules.playerRoute(contentId: "film", fileId: 2, audio: 1, subtitle: nil,
                                                          fromBeginning: true, resume: nil, edition: "theatrical")
            guard case .playerWithFile(_, let file, let audio, _, let fromBeginning, _, let edition) = route else {
                XCTFail("a picked file is named")
                return []
            }
            XCTAssertEqual(audio, 1)
            XCTAssertTrue(fromBeginning)
            var request = Bridge.StartRequest(contentId: "film", preferredFileId: file, startFromBeginning: fromBeginning)
            request.edition = edition
            let fresh = try watch("film", versions: versions, lastFile: 1)
            return Bridge.offeredVersions(for: request, in: Bridge.editions(of: fresh, for: request)).map(\.fileId)
        }
        XCTAssertEqual(try offered(films.replacingOccurrences(of: #""fileId":2"#, with: #""fileId":9"#)), [9, 3])
        XCTAssertEqual(try offered(films), [1, 2, 3], "still there, so it's found by name")
        XCTAssertEqual(
            TVDetailPlaybackRules.playerRoute(contentId: "e1", fileId: nil, audio: nil, subtitle: nil,
                                              fromBeginning: false, resume: 60, edition: "extended"),
            .player(contentId: "e1", startFromBeginning: false, resumePosition: 60, edition: "extended"))
    }

    func testPlayStartsAnotherCutAtItsBeginning() throws {
        let memory = try store()
        func startsOver(_ detail: ItemDetail, pick: Int?) -> Bool {
            TVDetailPlaybackRules.startsOver(
                TVDetailPlaybackRules.effectiveVersion(of: detail, filePick: pick, memory: memory),
                contentId: detail.contentId, seriesId: nil, versions: detail.versions, userData: detail.userData,
                memory: memory
            )
        }
        let film = try item("film", lastFile: 2)
        XCTAssertFalse(startsOver(film, pick: nil))
        XCTAssertTrue(startsOver(film, pick: 1))
        XCTAssertFalse(startsOver(film, pick: 3))
        XCTAssertFalse(startsOver(try item("plain", versions: oneCut, lastFile: 1), pick: 2))
    }
    #else
    private func session(_ memory: EditionMemory, isReachable: Bool = true, unsent: Double? = nil,
                         records: [DownloadRecord] = []) -> MobileDetailSession {
        let scope = DownloadScope(serverId: "server", profileId: "profile")
        let session = MobileDetailSession(model: ItemDetailViewModel())
        let saved = unsent.map {
            SavedProgress(position: $0, duration: 7_200, completed: false, updatedAt: Date(timeIntervalSince1970: 1_000))
        }
        session.editionMemory = memory
        session.copies = DownloadedCopies(
            isServerReachable: { isReachable }, isServerStillAway: { !isReachable }, activeScope: { scope },
            loadedScope: { scope }, load: {}, isLocked: { false }, records: { records }, hasFiles: { _ in true },
            savedProgress: { _ in saved }, lastWatchedVersion: { _ in nil }, rememberVersion: { _, _, _ in },
            hasUnsentViewing: { _ in saved != nil }, hasUnsentPosition: { _ in saved != nil }
        )
        return session
    }

    private func started(_ film: ItemDetail, on page: MobileDetailSession) -> AppRouter.PlayerPresentation? {
        let router = AppRouter()
        page.playMovie(contentId: film.contentId, detail: film, fromBeginning: false, router: router)
        return router.presentedPlayer
    }

    /// Resume goes when another cut is picked, and comes back with its own.
    func testResumeFollowsThePickedCut() throws {
        let memory = try store()
        let film = try item("film", lastFile: 2)
        let page = session(memory)
        XCTAssertEqual(page.resumePosition(film), 3_600)
        XCTAssertEqual(started(film, on: page)?.resumePosition, 3_600)

        page.chooseMovieVersion(1, detail: film)
        XCTAssertNil(page.resumePosition(film))
        let extended = try XCTUnwrap(started(film, on: page))
        XCTAssertTrue(extended.startFromBeginning)
        XCTAssertNil(extended.resumePosition)
        XCTAssertEqual(memory.place(contentId: "film"), Place(edition: "theatrical", position: 3_600))

        for file in [3, 2] {
            page.chooseMovieVersion(file, detail: film)
            XCTAssertEqual(page.resumePosition(film), 3_600)
            XCTAssertEqual(started(film, on: page)?.startFromBeginning, false)
        }
        // Emby and Jellyfin, a relaunch later, from what was kept.
        let emby = try item("film")
        let reopened = session(memory)
        reopened.chooseMovieVersion(1, detail: emby)
        XCTAssertNil(reopened.resumePosition(emby))
    }

    func testTheNextEpisodesResumeFollowsItsCut() throws {
        let memory = try store()
        let page = session(memory)
        page.nextUpDetail = try watch("e1", type: "episode", lastFile: 2)
        let episode = try JSONDecoder().decode(EpisodeListItem.self, from: Data(
            #"{"contentId":"e1","seasonNumber":1,"episodeNumber":1,"userData":{"positionSeconds":3600,"durationSeconds":7200,"lastFileId":2}}"#.utf8))
        page.model.episodes = [episode]
        XCTAssertEqual(page.resumePosition(episode), 3_600)
        page.chooseNextUpVersion(1)
        XCTAssertNil(page.resumePosition(episode))
        let router = AppRouter()
        page.playEpisode("e1", fromBeginning: false, isSeries: false, router: router)
        XCTAssertEqual(router.presentedPlayer?.startFromBeginning, true)
        XCTAssertEqual(router.presentedPlayer?.edition, "extended")
        page.chooseNextUpVersion(3)
        XCTAssertEqual(page.resumePosition(episode), 3_600)
    }

    /// Theatrical was watched on another device. The episode list says so,
    /// while the episode's own details are still the ones from before, on
    /// their way or after a failed read.
    func testTheListsNewerProgressChoosesTheNextEpisodesCut() throws {
        func listed(_ lastFile: String) throws -> [EpisodeListItem] {
            [try JSONDecoder().decode(EpisodeListItem.self, from: Data(
                #"{"contentId":"e1","seasonNumber":1,"episodeNumber":1,"userData":{"positionSeconds":3600,"durationSeconds":7200\#(lastFile)}}"#.utf8))]
        }
        func played(_ page: MobileDetailSession) -> AppRouter.PlayerPresentation? {
            let router = AppRouter()
            page.playEpisode("e1", fromBeginning: false, isSeries: false, router: router)
            return router.presentedPlayer
        }
        let memory = try store()
        let page = session(memory)
        page.model.episodes = try listed(#","lastFileId":2"#)
        let old = try watch("e1", type: "episode", position: 600, lastFile: 1)
        let new = try watch("e1", type: "episode", lastFile: 2)
        for (detail, isLoading) in [(old, true), (old, false), (new, false)] {
            page.nextUpDetail = detail
            page.isLoadingNextUp = isLoading
            XCTAssertEqual(page.effectiveNextUpVersion?.fileId, 2)
            XCTAssertEqual(page.resumePosition(page.model.episodes.first), 3_600)
            let start = try XCTUnwrap(played(page))
            XCTAssertEqual(start.edition, "theatrical")
            XCTAssertEqual(start.resumePosition, 3_600)
            XCTAssertFalse(start.startFromBeginning)
        }

        // With the server away, the cut that has a copy.
        let away = session(memory, isReachable: false, records: [copy(file: 1, edition: "extended", of: "e1")])
        away.model.episodes = page.model.episodes
        away.nextUpDetail = old
        XCTAssertEqual(away.effectiveNextUpVersion?.fileId, 1)

        // A pick is still a pick, here and as the series' cut on a new page.
        page.nextUpDetail = old
        page.chooseNextUpVersion(1)
        let reopened = session(memory)
        reopened.model.episodes = page.model.episodes
        reopened.nextUpDetail = old
        for page in [page, reopened] {
            XCTAssertEqual(page.effectiveNextUpVersion?.fileId, 1)
            XCTAssertEqual(played(page)?.startFromBeginning, true)
            XCTAssertNil(played(page)?.resumePosition)
        }

        // Emby's and Jellyfin's lists name no file, so the details choose.
        let kept = try store()
        kept.keep(Place(edition: "extended", position: 3_600), contentId: "e1")
        let emby = session(kept)
        emby.model.episodes = try listed("")
        emby.nextUpDetail = try watch("e1", type: "episode", position: nil)
        XCTAssertEqual(emby.effectiveNextUpVersion?.fileId, 2)
    }

    /// With the server away the page opens on the cut that's on the device.
    func testAwayFromTheServerThePageOpensOnTheDownloadedCut() throws {
        let film = try item("film", lastFile: 2)
        let extended = copy(file: 1, edition: "extended")
        let away = session(try store(), isReachable: false, records: [extended])
        XCTAssertEqual(away.effectiveMovieVersion(film)?.fileId, 1)
        XCTAssertNil(away.resumePosition(film))
        let start = try XCTUnwrap(started(film, on: away))
        XCTAssertEqual(start.offlineDownloadId, "copy")
        XCTAssertTrue(start.startFromBeginning)

        let both = session(try store(), isReachable: false, records: [extended, copy("other", file: 2, edition: "theatrical")])
        XCTAssertEqual(both.effectiveMovieVersion(film)?.fileId, 2, "the usual cut, when it's there too")
        XCTAssertEqual(started(film, on: both)?.offlineDownloadId, "other")
        XCTAssertEqual(session(try store(), records: [extended]).effectiveMovieVersion(film)?.fileId, 2)
    }

    /// Extended was watched offline to 600 s, and the server still has
    /// Theatrical at 3,600.
    func testAnUnsentViewingResumesItsOwnCutAtItsOwnPlace() throws {
        let copies = [copy(file: 1, edition: "extended"), copy("other", file: 2, edition: "theatrical")]
        // Emby and Jellyfin name no file.
        for lastFile in [2, nil] as [Int?] {
            for isReachable in [true, false] {
                let memory = try store()
                memory.notePlace(600, for: try play("extended", in: memory))
                let film = try item("film", lastFile: lastFile)
                let page = session(memory, isReachable: isReachable, unsent: 600)
                page.chooseMovieVersion(1, detail: film)
                XCTAssertEqual(page.resumePosition(film), 600)
                guard isReachable else { continue }
                XCTAssertEqual(started(film, on: page)?.resumePosition, 600)
                XCTAssertEqual(started(film, on: page)?.startFromBeginning, false)
            }
        }
        // The copy too, and Theatrical's copy keeps the server's place even
        // where the unsent one is further.
        let memory = try store()
        memory.notePlace(4_800, for: try play("extended", in: memory))
        let film = try item("film", lastFile: 2)
        let away = session(memory, isReachable: false, unsent: 4_800, records: copies)
        away.chooseMovieVersion(2, detail: film)
        XCTAssertEqual(away.resumePosition(film), 3_600)
        XCTAssertEqual(started(film, on: away)?.offlineDownloadId, "other")
        XCTAssertEqual(started(film, on: away)?.resumePosition, 3_600)
    }

    /// Silo's 615 s is Theatrical's, though Extended was left close by.
    func testThePageTellsTheCopyWhoseThePositionIs() throws {
        for isReachable in [true, false] {
            func start(_ lastFile: Int?, unsent: Double? = nil, fromBeginning: Bool = false) throws -> AppRouter.PlayerPresentation {
                let memory = try store()
                memory.keep(Place(edition: "extended", position: 600), contentId: "film")
                let film = try item("film", position: 615, lastFile: lastFile)
                let page = session(memory, isReachable: isReachable, unsent: unsent,
                                   records: [copy(file: 2, edition: "theatrical")])
                page.chooseMovieVersion(2, detail: film)
                let router = AppRouter()
                page.playMovie(contentId: "film", detail: film, fromBeginning: fromBeginning, router: router)
                if isReachable { page.playOffline(try XCTUnwrap(page.pendingOffline), router: router) }
                let player = try XCTUnwrap(router.presentedPlayer)
                XCTAssertEqual(player.offlineDownloadId, "copy")
                return player
            }
            let resumed = try start(2)
            XCTAssertEqual(resumed.resumePosition, 615)
            XCTAssertEqual(resumed.edition, "theatrical")
            XCTAssertFalse(resumed.startFromBeginning)
            // Nobody knows these: Start Over, an unsent viewing, and a server
            // that names no file.
            let over = try start(2, fromBeginning: true)
            XCTAssertTrue(over.startFromBeginning)
            XCTAssertNil(over.edition)
            XCTAssertNil(try start(2, unsent: 640).edition)
            XCTAssertNil(try start(nil).edition)
        }
    }

    /// The server's place is this cut's as well: the further of the two.
    func testTheFurtherPlaceOfTheSameCutCounts() throws {
        for (unsent, resumed) in [(600.0, 3_600.0), (4_800, 4_800)] {
            let memory = try store()
            memory.notePlace(unsent, for: try play("theatrical", in: memory))
            let film = try item("film", lastFile: 2)
            let page = session(memory, unsent: unsent)
            XCTAssertEqual(page.resumePosition(film), resumed)
            XCTAssertEqual(started(film, on: page)?.resumePosition, resumed)
        }
    }

    func testATitleWithOneCutResumesWhateverIsPicked() throws {
        let memory = try store()
        memory.keep(Place(edition: "theatrical", position: 3_600), contentId: "plain")
        let record = copy(file: 9, edition: "renamed", of: "plain")
        for lastFile in [nil, 1, 9] as [Int?] {
            let film = try item("plain", versions: oneCut, lastFile: lastFile)
            for pick in [nil, 1, 2] as [Int?] {
                let page = session(memory)
                page.chooseMovieVersion(pick, detail: film)
                XCTAssertEqual(page.resumePosition(film), 3_600)
                let start = try XCTUnwrap(started(film, on: page))
                XCTAssertEqual(start.resumePosition, 3_600)
                XCTAssertFalse(start.startFromBeginning)
                XCTAssertEqual(start.fileId, pick)
                XCTAssertNil(start.edition)
                let away = session(memory, isReachable: false, records: [record])
                away.chooseMovieVersion(pick, detail: film)
                XCTAssertEqual(started(film, on: away)?.offlineDownloadId, "copy")
            }
        }
    }
    #endif
}
