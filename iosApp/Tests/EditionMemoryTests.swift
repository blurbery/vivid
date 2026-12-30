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

/// The cut a profile picked: how it's kept, and what pages, starts, the
/// queue and Next Up do with it. Every test has its own store.
@MainActor
final class EditionMemoryTests: XCTestCase {
    private typealias Bridge = PlaybackSessionBridge

    private func store(_ profile: String? = "one") throws -> (EditionMemory, UserDefaults) {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        return (EditionMemory(defaults: defaults) { profile }, defaults)
    }

    private func watch(_ id: String, type: String = "movie", versions: String = films,
                       userData: String = "null") throws -> WatchDetail {
        try JSONDecoder().decode(WatchDetail.self, from: Data(
            #"{"contentId":"\#(id)","type":"\#(type)","title":"T","seriesId":"show","versions":\#(versions),"userData":\#(userData)}"#.utf8
        ))
    }

    private func item(_ id: String, type: String = "movie", versions: String = films,
                      userData: String = "null") throws -> ItemDetail {
        try JSONDecoder().decode(ItemDetail.self, from: Data(
            #"{"contentId":"\#(id)","type":"\#(type)","title":"T","seriesId":"show","versions":\#(versions),"userData":\#(userData)}"#.utf8
        ))
    }

    // MARK: Keeping it

    func testPicksArePerProfileAndLastUntilItIsDeleted() throws {
        let (memory, defaults) = try store()
        let film = try watch("film")
        memory.pick(1, contentId: "film", seriesId: nil, in: memory.state(of: film))

        let restored = EditionMemory(defaults: defaults) { "one" }
        XCTAssertEqual(restored.state(of: film).opening, "extended")
        XCTAssertEqual(EditionMemory(defaults: defaults) { "two" }.state(of: film).opening, "theatrical")
        XCTAssertEqual(EditionMemory(defaults: defaults) { nil }.state(of: film).opening, "theatrical")

        restored.clear(profile: "two")
        XCTAssertEqual(restored.state(of: film).opening, "extended")
        restored.clear(profile: "one")
        XCTAssertEqual(restored.state(of: film).opening, "theatrical")
        XCTAssertEqual(EditionMemory(defaults: defaults) { "one" }.choices(for: "one"), EditionMemory.Choices())
    }

    /// Cuts were kept in the standard store before they had one of their own.
    func testCutsFromAnEarlierVersionMoveAcrossAndStaySaved() throws {
        let (old, earlier) = try store()
        let film = try watch("film")
        old.pick(1, contentId: "film", seriesId: nil, in: old.state(of: film))
        let key = "vivid.editions.v1"
        let (_, defaults) = try store()

        let first = EditionMemory(defaults: defaults, earlier: earlier) { "one" }
        XCTAssertEqual(first.state(of: film).opening, "extended")
        XCTAssertNotNil(earlier.data(forKey: key), "kept until a launch finds the copy saved")
        first.pick(2, contentId: "film", seriesId: nil, in: first.state(of: film))

        let second = EditionMemory(defaults: defaults, earlier: earlier) { "one" }
        XCTAssertEqual(second.state(of: film).opening, "theatrical", "the old copy doesn't come back")
        XCTAssertNil(earlier.data(forKey: key))

        // One store for both, as when the system refuses the new one.
        let same = EditionMemory(defaults: defaults, earlier: defaults) { "one" }
        XCTAssertEqual(same.state(of: film).opening, "theatrical")
        XCTAssertNotNil(defaults.data(forKey: key))
    }

    /// The older copy stays for one launch, but not for a deleted profile.
    func testDeletingAProfileAlsoRemovesTheOlderCopy() throws {
        let (old, earlier) = try store()
        let film = try watch("film")
        old.pick(1, contentId: "film", seriesId: nil, in: old.state(of: film))
        let (_, defaults) = try store()
        let memory = EditionMemory(defaults: defaults, earlier: earlier) { "one" }
        memory.clear(profile: "one")
        XCTAssertNil(earlier.data(forKey: "vivid.editions.v1"))
        XCTAssertEqual(EditionMemory(defaults: defaults, earlier: earlier) { "one" }.activeChoices, .init())
    }

    func testAutoOneCutAndNoProfileKeepNothing() throws {
        let (memory, defaults) = try store()
        let film = try watch("film")
        memory.pick(1, contentId: "film", seriesId: nil, in: memory.state(of: film))
        memory.pick(nil, contentId: "film", seriesId: nil, in: memory.state(of: film))
        XCTAssertEqual(memory.state(of: film).opening, "extended", "Auto is the quality inside the cut")

        let plain = try watch("plain", versions: oneCut)
        memory.pick(2, contentId: "plain", seriesId: nil, in: memory.state(of: plain))
        XCTAssertEqual(memory.choices(for: "one").titles.keys.sorted(), ["film"])

        let nobody = EditionMemory(defaults: defaults) { nil }
        nobody.pick(2, contentId: "film", seriesId: nil, in: nobody.state(of: film))
        XCTAssertEqual(memory.choices(for: "one"), EditionMemory(defaults: defaults) { nil }.choices(for: "one"))
    }

    func testACutPickedOnAnEpisodeIsTheSeries() throws {
        let (memory, _) = try store()
        let first = try item("e1", type: "episode")
        memory.pick(1, contentId: "e1", seriesId: "show", in: memory.state(of: first))
        XCTAssertEqual(memory.state(of: try item("e2", type: "episode")).opening, "extended")
        XCTAssertEqual(memory.state(of: try item("film")).opening, "theatrical", "a film isn't in the series")
        XCTAssertTrue(memory.choices(for: "one").titles.isEmpty)
    }

    // MARK: Silo's own record

    func testSilosEditionKeyCountsWhenTheFileHasGone() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        func opening(_ versions: String, _ progress: String) throws -> String? {
            let userData = try decoder.decode(LeafItemUserData.self, from: Data(progress.utf8))
            return EditionState(versions: try watch("film", versions: versions).versions, userData: userData).opening
        }
        XCTAssertEqual(try opening(films, #"{"played":true,"last_file_id":9,"last_edition_key":"Extended"}"#), "extended")
        XCTAssertEqual(try opening(films, #"{"played":true,"last_file_id":9,"last_edition_key":"gone"}"#), "theatrical")
        let mixed = #"[{"fileId":1,"editionKey":"extended"},{"fileId":2,"editionKey":"theatrical"},{"fileId":3}]"#
        XCTAssertEqual(
            try opening(mixed, #"{"played":false,"position_seconds":600,"last_file_id":9,"last_edition_key":""}"#), "standard")
        XCTAssertEqual(try opening(mixed, #"{"played":true,"last_file_id":1,"last_edition_key":"theatrical"}"#), "extended",
                       "the file itself comes first")
    }

    // MARK: Starting

    private func offered(_ detail: WatchDetail, _ change: (inout Bridge.StartRequest) -> Void = { _ in }) -> [Int] {
        var request = Bridge.StartRequest(contentId: detail.contentId, startFromBeginning: false)
        change(&request)
        return Bridge.offeredVersions(for: request, in: Bridge.editions(of: detail, for: request)).map(\.fileId)
    }

    func testAStartChoosesItsFileInsideOneCut() throws {
        let film = try watch("film")
        XCTAssertEqual(offered(film), [2, 3])
        XCTAssertEqual(offered(film) { $0.edition = "extended" }, [1], "the cut the page showed")
        XCTAssertEqual(offered(film) { $0.edition = "gone" }, [2, 3])
        XCTAssertEqual(offered(film) { $0.rememberedEdition = .init(chosen: "extended") }, [1])
        XCTAssertEqual(offered(film) { $0.preferredFileId = 1; $0.edition = "theatrical" }, [1, 2, 3], "found in any cut")
        XCTAssertEqual(offered(film) { $0.preferredFileId = 9; $0.edition = "extended" }, [1], "the file has gone")
        XCTAssertEqual(offered(film) { $0.movieLimit = .init(contentId: "film", fileId: 1, minutes: 90) }, [1, 2, 3])
    }

    /// Home, Siri and links name neither a file nor a cut.
    func testAStartFromHomePlaysTheCutInProgress() throws {
        let film = try watch("film", userData: #"{"positionSeconds":600,"lastFileId":2}"#)
        XCTAssertEqual(offered(film) { $0.rememberedEdition = .init(chosen: "extended", playedWhenChosen: "theatrical") }, [2, 3])
        // Emby and Jellyfin, with nothing known: the file it always chose.
        XCTAssertEqual(offered(try watch("film", userData: #"{"positionSeconds":600}"#)), [1, 2, 3])
    }

    func testAnEpisodeStartsOnTheSeriesCut() throws {
        let episode = try watch("e2", type: "episode")
        XCTAssertEqual(offered(episode) { $0.seriesEditions = ["show": "extended"] }, [1])
        XCTAssertEqual(offered(episode) { $0.seriesEditions = ["other": "extended"] }, [2, 3])
        XCTAssertEqual(offered(episode) { $0.seriesEditions = ["show": "final_cut"] }, [2, 3])
    }

    func testAStartOfATitleWithOneCutIsOfferedEveryFile() throws {
        for userData in ["null", #"{"positionSeconds":600}"#, #"{"positionSeconds":600,"lastFileId":2}"#] {
            for type in ["movie", "episode"] {
                let title = try watch("t", type: type, versions: oneCut, userData: userData)
                XCTAssertEqual(offered(title), [1, 2])
                XCTAssertEqual(offered(title) {
                    $0.edition = "extended"
                    $0.rememberedEdition = .init(chosen: "extended", place: .init(edition: "extended", position: 600))
                    $0.seriesEditions = ["show": "extended"]
                }, [1, 2])
            }
        }
    }

    // MARK: Silo's answer

    func testOnlyAnotherListedCutLeavesTheEdition() throws {
        let files = try watch("film").versions
        XCTAssertTrue(Bridge.leavesEdition(of: 1, for: 2, in: files))
        XCTAssertFalse(Bridge.leavesEdition(of: 2, for: 3, in: files), "another version of the cut")
        XCTAssertFalse(Bridge.leavesEdition(of: 1, for: 9, in: files))
        XCTAssertFalse(Bridge.leavesEdition(of: 1, for: 2, in: try watch("plain", versions: oneCut).versions))
    }

    func testAnotherCutsStartKeepsItsOwnPlace() throws {
        func differs(_ detail: WatchDetail, _ asked: Int, _ opened: Int) throws -> Bool {
            let file = { (id: Int) in try XCTUnwrap(detail.versions.first { $0.fileId == id }) }
            let plan = Bridge.SiloStartPlan(
                detail: detail, version: try file(asked), profileId: "p", quality: "original", bitrateKbps: nil,
                startPosition: 893, audioOrdinal: nil, subtitleIndex: nil, subtitleCombinedIndex: nil)
            return Bridge.startsAtAnotherPlace(than: plan, on: try file(opened),
                                               for: .init(contentId: detail.contentId, startFromBeginning: false))
        }
        let film = try watch("film", userData: #"{"positionSeconds":895,"lastFileId":2}"#)
        XCTAssertTrue(try differs(film, 1, 2))
        XCTAssertFalse(try differs(film, 2, 3), "another version of the cut")
        XCTAssertFalse(try differs(try watch("film", userData: #"{"positionSeconds":895}"#), 1, 2), "one place for all")
    }

    private actor Starts {
        private(set) var asked: [String] = []
        func note(_ file: Int, _ position: Double?) { asked.append("\(file)@\(position.map { String(Int($0)) } ?? "-")") }
    }

    /// Starts `file` on a server that answers with `answers[file]`, or turns
    /// it down when there's none. Gives each start asked for, and the file
    /// that played.
    private func start(_ file: Int, of detail: WatchDetail, at position: Double?, answers: [Int: Int],
                       _ change: (inout Bridge.StartRequest) -> Void = { _ in }) async throws -> (asked: [String], played: Int?) {
        var request = Bridge.StartRequest(contentId: detail.contentId, startFromBeginning: false)
        change(&request)
        let plan = Bridge.SiloStartPlan(
            detail: detail, version: try XCTUnwrap(detail.versions.first { $0.fileId == file }), profileId: "p",
            quality: "original", bitrateKbps: nil, startPosition: position, audioOrdinal: nil, subtitleIndex: nil,
            subtitleCombinedIndex: nil
        )
        let starts = Starts()
        let played = try? await Bridge.startKeepingEdition(plan, for: request) { next in
            await starts.note(next.version.fileId, next.startPosition)
            guard let answer = answers[next.version.fileId],
                  let version = next.detail.versions.first(where: { $0.fileId == answer }) else {
                throw Bridge.unrecoverable("file_missing", "Gone")
            }
            guard !Bridge.leavesEdition(of: next.version.fileId, for: answer, in: next.detail.versions) else {
                throw Bridge.OtherEditionSelected(version: version)
            }
            return PreparedPlayback(
                watchDetail: next.detail, selectedVersion: version,
                session: PlaybackSessionResponse(
                    sessionId: "session", userId: nil, profileId: nil, mediaFileId: answer, playMethod: "DirectPlay",
                    position: next.startPosition ?? 0, isPaused: false, streamUrl: "", audioTrackIndex: nil,
                    durationSeconds: nil, subtitleUrls: nil, playbackInfo: nil)
            )
        }
        return (await starts.asked, played?.selectedVersion.fileId)
    }

    func testAnotherCutNeverOpensAtThisCutsPosition() async throws {
        let film = try watch("film", userData: #"{"positionSeconds":600,"lastFileId":2}"#)
        // The cut's other file is tried first, from the same place.
        let sibling = try await start(2, of: film, at: 600, answers: [2: 1, 3: 3])
        XCTAssertEqual(sibling.asked, ["2@600", "3@600"])
        XCTAssertEqual(sibling.played, 3)
        // Only the other cut is left, and the place isn't its own.
        let other = try await start(2, of: film, at: 600, answers: [2: 1, 1: 1])
        XCTAssertEqual(other.asked, ["2@600", "3@600", "1@0"])
        XCTAssertEqual(other.played, 1)
        // It is its own when Extended was asked for from the beginning.
        let back = try await start(1, of: film, at: 0, answers: [1: 2, 2: 2])
        XCTAssertEqual(back.asked, ["1@0", "2@600"])
        // As a title page asks for the cut without the saved place.
        let page = try await start(1, of: film, at: 0, answers: [1: 2, 2: 2]) { $0.startFromBeginning = true }
        XCTAssertEqual(page.asked, ["1@0", "2@600"])
        // Start Over on the cut that has it says nothing about the other.
        let over = try await start(2, of: film, at: 0, answers: [2: 1, 1: 1]) { $0.startFromBeginning = true }
        XCTAssertEqual(over.asked, ["2@0", "3@0", "1@0"])
        // A reload of a cut that has moved on says nothing about another's.
        let emby = try watch("film", userData: #"{"positionSeconds":600}"#)
        let reload = try await start(1, of: emby, at: 900, answers: [1: 2, 2: 2]) { $0.allowNearEndResume = true }
        XCTAssertEqual(reload.asked, ["1@900", "2@0"])
    }

    /// Shuffle asks for the beginning as the page above does, but means it
    /// for whichever cut Silo can play.
    func testAShuffledEpisodeNeverOpensAtTheSavedPlace() async throws {
        let film = try watch("film", userData: #"{"positionSeconds":600,"lastFileId":2}"#)
        let shuffled = try await start(1, of: film, at: 0, answers: [1: 2, 2: 2]) {
            $0.startFromBeginning = true
            $0.isShuffled = true
        }
        XCTAssertEqual(shuffled.asked, ["1@0", "2@0"])
        XCTAssertEqual(shuffled.played, 2)
        // Reloaded further in, the cut's own files still carry on from there.
        let reload = try await start(2, of: film, at: 900, answers: [2: 1, 3: 3]) {
            $0.allowNearEndResume = true
            $0.isShuffled = true
        }
        XCTAssertEqual(reload.asked, ["2@900", "3@900"])
    }

    func testAStartThatNeedsItsExactFileTriesNoOther() async throws {
        let limited = try await start(1, of: try watch("film"), at: nil, answers: [1: 2, 2: 2]) {
            $0.movieLimit = .init(contentId: "film", fileId: 1, minutes: 90)
        }
        XCTAssertEqual(limited.asked, ["1@-"])
        XCTAssertNil(limited.played)
        // One cut: whatever version the server picks is taken, as ever.
        let plain = try await start(1, of: try watch("plain", versions: oneCut), at: 600, answers: [1: 2])
        XCTAssertEqual(plain.asked, ["1@600"])
        XCTAssertEqual(plain.played, 2)
    }

    // MARK: In the player

    /// Shuffle's first episode starts from its beginning, on the series' cut,
    /// though it was left part-way through another.
    func testTheFirstShuffledEpisodePlaysTheSeriesCut() throws {
        let (memory, _) = try store()
        let episode = try watch("e1", type: "episode", userData: #"{"positionSeconds":600,"lastFileId":2}"#)
        memory.pick(1, contentId: "e1", seriesId: "show", in: memory.state(of: episode))
        let model = PlayerViewModel()
        defer { model.cleanup() }
        model.editionMemory = memory
        model.viewingProfile = { "one" }
        var asked: PlayerViewModel.LoadRequest?
        model.debugFreshLoadInterceptor = { request, _ in
            asked = request
            return true
        }
        let first = try JSONDecoder().decode(EpisodeListItem.self, from: Data(
            #"{"contentId":"e1","seasonNumber":1,"episodeNumber":1}"#.utf8))
        EpisodeShuffleHandoff.shared.stage(EpisodeShuffleQueue(seriesId: "show", seriesTitle: nil, episodes: [first]))
        model.loadAndPlay(contentId: "e1", startFromBeginning: true)
        let request = try XCTUnwrap(asked)
        XCTAssertEqual(request.edition, "extended")
        let sent = model.sessionStartRequest(for: request, resumePosition: nil, allowNearEndResume: false)
        XCTAssertEqual(Bridge.offeredVersions(for: sent, in: Bridge.editions(of: episode, for: sent)).map(\.fileId), [1])
        XCTAssertTrue(sent.isShuffled)

        // So do the ones after it, prepared ahead or not. Next Up doesn't.
        func next() -> Bridge.StartRequest {
            model.sessionStartRequest(for: model.nextEpisodeLoadRequest(contentId: "e2", offlineDownloadId: nil),
                                      resumePosition: nil, allowNearEndResume: false)
        }
        XCTAssertTrue(next().isShuffled)
        XCTAssertTrue(next().startFromBeginning)
        model.shuffleQueue = nil
        XCTAssertFalse(next().isShuffled)
    }

    /// The next episode, and a reload of the one playing.
    func testThePlayerCarriesTheCut() throws {
        let (memory, _) = try store()
        let model = try PlayerPolishFixture.make(in: self).model
        model.editionMemory = memory
        model.seriesProfileID = "one"
        XCTAssertNil(model.nextEpisodeLoadRequest(contentId: "e2", offlineDownloadId: nil).edition)

        let episode = try watch("e1", type: "episode")
        memory.pick(1, contentId: "e1", seriesId: "fixture-series", in: memory.state(of: episode))
        XCTAssertEqual(model.nextEpisodeLoadRequest(contentId: "e2", offlineDownloadId: nil).edition, "extended")
        XCTAssertNil(model.nextEpisodeLoadRequest(contentId: "e2", offlineDownloadId: "copy").edition)

        var request = try XCTUnwrap(model.lastLoadRequest)
        request.edition = "theatrical"
        let reload = request.copyForRecovery(preferredFileId: nil, preferredAudioTrackIndex: nil,
                                             preferredSubtitleTrackIndex: nil, preferredSidecarSubtitleTrackId: nil,
                                             offlineDownloadId: nil)
        let sent = model.sessionStartRequest(for: reload, resumePosition: 600, allowNearEndResume: true)
        XCTAssertEqual(sent.edition, "theatrical", "a quality change picks its file inside the cut")
        XCTAssertEqual(sent.seriesEditions, ["fixture-series": "extended"])
    }

    // MARK: Pages

    #if os(tvOS)
    func testThePageOpensOnThePickedCut() throws {
        let (memory, _) = try store()
        let film = try item("film")
        func shown(_ pick: Int? = nil) -> String? {
            memory.state(of: film).edition(of: TVDetailPlaybackRules.effectiveVersion(of: film, filePick: pick, memory: memory)?.fileId)
        }
        XCTAssertEqual(shown(), "theatrical")
        TVDetailPlaybackRules.rememberEdition(of: 1, on: film, memory: memory)
        XCTAssertEqual(shown(1), "extended")
        XCTAssertEqual(shown(), "extended", "after a relaunch")
    }

    func testTheEditionButtonKeepsTheCutAndLeavesTheFileToAuto() throws {
        let (memory, _) = try store()
        let film = try item("film")
        var picks: [Int?] = []
        TVDetailPlaybackRules.chooseEdition("extended", on: film, memory: memory) { picks.append($0) }
        XCTAssertEqual(picks, [nil])
        XCTAssertEqual(memory.state(of: film).opening, "extended")
        XCTAssertEqual(TVDetailPlaybackRules.effectiveVersion(of: film, filePick: nil, memory: memory)?.fileId, 1)

        TVDetailPlaybackRules.chooseEdition("theatrical", on: film, memory: memory) { picks.append($0) }
        XCTAssertEqual(picks, [nil, nil])
        XCTAssertEqual(TVDetailPlaybackRules.effectiveVersion(of: film, filePick: nil, memory: memory)?.fileId, 2,
                       "the best file inside the cut")

        TVDetailPlaybackRules.chooseEdition("imax", on: film, memory: memory) { picks.append($0) }
        XCTAssertEqual(picks, [nil, nil], "a cut the title doesn't have picks nothing")
        XCTAssertEqual(memory.state(of: film).opening, "theatrical")
    }

    func testTheEditionButtonPicksAFileWhenNoProfileKeepsTheCut() throws {
        let (memory, _) = try store(nil)
        let film = try item("film")
        var picks: [Int?] = []
        TVDetailPlaybackRules.chooseEdition("extended", on: film, memory: memory) { picks.append($0) }
        XCTAssertEqual(picks, [1])
        TVDetailPlaybackRules.chooseEdition("theatrical", on: film, memory: memory) { picks.append($0) }
        XCTAssertEqual(picks, [1, 2])
        XCTAssertEqual(memory.state(of: film).opening, "theatrical", "nothing is kept")
    }

    func testTheEditionButtonOnAnEpisodeKeepsTheCutForItsSeries() throws {
        let (memory, _) = try store()
        let episode = try item("e1", type: "episode")
        TVDetailPlaybackRules.chooseEdition("extended", on: episode, memory: memory) { _ in }
        XCTAssertEqual(memory.state(of: try item("e2", type: "episode")).opening, "extended")
        XCTAssertEqual(memory.state(of: try item("film")).opening, "theatrical")
    }
    #else
    private func session(_ memory: EditionMemory) -> MobileDetailSession {
        let session = MobileDetailSession(model: ItemDetailViewModel())
        session.editionMemory = memory
        session.copies.isServerReachable = { true }
        session.copies.records = { [] }
        return session
    }

    func testThePageOpensOnThePickedCutAndPlaysIt() throws {
        let (memory, _) = try store()
        let film = try item("film")
        let page = session(memory)
        XCTAssertEqual(page.downloadVersionId(film), page.effectiveMovieVersion(film)?.fileId)
        page.chooseMovieVersion(1, detail: film)
        page.chooseMovieVersion(nil, detail: film)
        XCTAssertEqual(page.effectiveMovieVersion(film)?.fileId, 1)

        let reopened = session(memory)
        XCTAssertEqual(reopened.effectiveMovieVersion(film)?.fileId, 1)
        let router = AppRouter()
        reopened.playMovie(contentId: "film", detail: film, fromBeginning: false, router: router)
        XCTAssertNil(router.presentedPlayer?.fileId, "Auto still names no file")
        XCTAssertEqual(router.presentedPlayer?.edition, "extended")
    }

    func testANextUpPickIsTheSeries() throws {
        let (memory, _) = try store()
        let page = session(memory)
        page.nextUpDetail = try watch("e1", type: "episode")
        page.chooseNextUpVersion(1)
        page.nextUpVersionId = nil
        page.nextUpDetail = try watch("e2", type: "episode")
        XCTAssertEqual(page.effectiveNextUpVersion?.fileId, 1)
    }

    func testAPageWithOneCutPlaysAsBefore() throws {
        let (memory, _) = try store()
        let page = session(memory)
        let film = try item("plain", versions: oneCut, userData: #"{"positionSeconds":600}"#)
        XCTAssertNil(page.downloadVersionId(film), "Download Options stays on Auto")
        let router = AppRouter()
        page.playMovie(contentId: "plain", detail: film, fromBeginning: false, router: router)
        XCTAssertNil(router.presentedPlayer?.fileId)
        XCTAssertNil(router.presentedPlayer?.edition)
        XCTAssertEqual(router.presentedPlayer?.resumePosition, 600)
        page.chooseMovieVersion(2, detail: film)
        XCTAssertTrue(memory.choices(for: "one") == EditionMemory.Choices())
    }
    #endif
}
