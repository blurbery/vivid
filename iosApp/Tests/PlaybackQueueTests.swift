import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

final class PlaybackQueueTests: XCTestCase {
    func testQueuePinsDisplayedReplacementWithoutReusingOldIndexes() {
        let replacement = QueueEditionSelection(selected: 10, displayed: 20, audio: 1, subtitle: 3)
        XCTAssertEqual(replacement.fileID, 20)
        XCTAssertNil(replacement.audio)
        XCTAssertNil(replacement.subtitle)
        let unchanged = QueueEditionSelection(selected: 10, displayed: 10, audio: 1, subtitle: 3)
        XCTAssertEqual(unchanged.fileID, 10)
        XCTAssertEqual(unchanged.audio, 1)
        XCTAssertEqual(unchanged.subtitle, 3)
        XCTAssertNil(QueueEditionSelection(selected: nil, displayed: 20, audio: nil).fileID)
        XCTAssertNil(QueueEditionSelection(selected: 10, displayed: nil, audio: 1).fileID)
    }

    @MainActor
    func testRepeatsKeepIdentityAcrossMovesAndFailedStarts() {
        let queue = PlaybackQueue { .init(server: "s", profile: "p", account: nil) }
        let film = PlaybackQueueEntry(contentId: "film", title: "Film", preferredFileId: 2, audioTrackIndex: 3)
        let episode = PlaybackQueueEntry(contentId: "ep", title: "Episode", seriesId: "show",
                                         seasonNumber: 1, episodeNumber: 4)
        queue.add(film, next: false)
        queue.add(film, next: false)
        queue.add(episode, next: true)
        XCTAssertEqual(queue.entries.map(\.contentId), ["ep", "film", "film"])
        let repeatID = queue.entries[2].id
        XCTAssertNotEqual(repeatID, film.id)
        XCTAssertEqual(queue.entries.last?.preferredFileId, 2)
        XCTAssertEqual(queue.entries.last?.audioTrackIndex, 3)
        XCTAssertTrue(queue.reserve(repeatID))
        XCTAssertFalse(queue.reserve(episode.id))
        queue.move(fromOffsets: [2], toOffset: 0)
        queue.remove(repeatID)
        queue.finish(repeatID, started: false)
        XCTAssertEqual(queue.entries.map(\.id), [repeatID, episode.id, film.id])
        XCTAssertTrue(queue.reserve(episode.id))
        queue.finish(repeatID, started: true)
        XCTAssertEqual(queue.reservedID, episode.id)
        queue.finish(episode.id, started: true)
        queue.finish(episode.id, started: true)
        queue.remove(film.id)
        XCTAssertEqual(queue.entries.map(\.id), [repeatID])
    }

    @MainActor
    func testScopeChangesHideEntriesBeforeResetAndInvalidatePendingStarts() {
        var scope = PlaybackQueue.Scope(server: "a", profile: "p", account: "one")
        let queue = PlaybackQueue { scope }
        for newScope in [
            PlaybackQueue.Scope(server: "b", profile: "p", account: "one"),
            .init(server: "b", profile: "q", account: "one"),
            .init(server: "b", profile: "q", account: "two")
        ] {
            let item = PlaybackQueueEntry(contentId: "1", title: "Film")
            queue.add(item, next: false)
            let generation = queue.scopeID
            XCTAssertTrue(queue.reserve(item.id))
            scope = newScope
            XCTAssertTrue(queue.entries.isEmpty)
            queue.sessionChanged()
            XCTAssertNil(queue.reservedID)
            XCTAssertNotEqual(queue.scopeID, generation)
            queue.finish(item.id, started: true)
            XCTAssertTrue(queue.entries.isEmpty)
        }
        queue.add(.init(contentId: "1", title: "Film"), next: false)
        queue.sessionChanged(locked: true)
        queue.sessionChanged()
        XCTAssertTrue(queue.entries.isEmpty)
    }

    @MainActor
    func testPresentationCancelledBeforeLoadDoesNotConsumeOrBlock() {
        let queue = PlaybackQueue { .init(server: "s", profile: "p", account: nil) }
        let item = PlaybackQueueEntry(contentId: "1", title: "Film", preferredFileId: 7)
        let router = AppRouter()
        queue.add(item, next: false)
        queue.present(item, router: router)
        XCTAssertNil(router.presentedPlayer)
        router.authState = .authenticated
        queue.present(item, router: router)
        XCTAssertEqual(router.presentedPlayer?.fileId, 7)
        router.presentedPlayer = nil
        queue.presentationChanged()
        XCTAssertNil(queue.reservedID)
        XCTAssertEqual(queue.entries, [item])
        queue.present(item, router: router)
        XCTAssertNil(queue.takePresented(for: "1", presentationID: nil))
        XCTAssertNil(queue.takePresented(for: "1", presentationID: UUID()))
        XCTAssertEqual(queue.reservedID, item.id)
        XCTAssertEqual(queue.takePresented(for: "1", presentationID: router.presentedPlayer?.id), item.id)
        XCTAssertNil(queue.takePresented(for: "1", presentationID: router.presentedPlayer?.id))
    }

    @MainActor
    func testSearchUsesRootAuthenticationAndLocalPresentation() {
        let root = AppRouter()
        let search = AppRouter()
        search.appRouter = root
        let queue = PlaybackQueue { .init(server: "s", profile: "p", account: "a") }
        let item = PlaybackQueueEntry(contentId: "1", title: "Film")
        queue.add(item, next: false)
        queue.present(item, router: search)
        XCTAssertNil(search.presentedPlayer)
        root.authState = .authenticated
        queue.present(item, router: search)
        XCTAssertEqual(search.presentedPlayer?.contentId, item.contentId)
        XCTAssertNil(root.presentedPlayer)
        search.presentedPlayer = nil
        queue.presentationChanged()
        XCTAssertNil(queue.reservedID)
        XCTAssertEqual(queue.entries, [item])
    }

    @MainActor
    func testGroupJoiningBlocksNewAndPendingPresentations() {
        let router = AppRouter()
        router.authState = .authenticated
        var available = false
        let queue = PlaybackQueue(canStart: { available }) {
            .init(server: "s", profile: "p", account: "a")
        }
        let item = PlaybackQueueEntry(contentId: "1", title: "Film")
        queue.add(item, next: false)
        queue.present(item, router: router)
        XCTAssertNil(router.presentedPlayer)
        available = true
        queue.present(item, router: router)
        XCTAssertEqual(queue.reservedID, item.id)
        available = false
        XCTAssertNil(queue.takePresented(for: item.contentId, presentationID: router.presentedPlayer?.id))
        XCTAssertNil(queue.reservedID)
        XCTAssertEqual(queue.entries, [item])
    }

    @MainActor
    func testSameViewerRefreshKeepsReservationAndLockDropsIt() {
        let queue = PlaybackQueue { .init(server: "s", profile: "p", account: "a") }
        let item = PlaybackQueueEntry(contentId: "1", title: "Film")
        queue.add(item, next: false)
        XCTAssertTrue(queue.reserve(item.id))
        let scope = queue.scopeID
        queue.sessionChanged()
        XCTAssertEqual(queue.scopeID, scope)
        XCTAssertEqual(queue.reservedID, item.id)
        queue.sessionChanged(locked: true)
        XCTAssertNil(queue.reservedID)
        XCTAssertTrue(queue.entries.isEmpty)
    }

    @MainActor
    func testNextUpUsesTheQueuedTitleAndReturnsToCurrentMovieWhenCleared() throws {
        let model = try PlayerPolishFixture.make(in: self).model
        defer { model.cleanup() }
        model.currentWatchDetail = try PlayerPolishFixture.watchDetail(type: "movie")
        let screen = PlayerNextUpScreen(viewModel: model, onClose: {})
        model.queuedNextUpEntry = .init(contentId: "1", title: "Film")
        XCTAssertTrue(screen.isMovie)
        XCTAssertEqual(screen.titleName, "Film")
        model.queuedNextUpEntry = .init(contentId: "2", title: "Pilot", seriesTitle: "Show",
                                        seasonNumber: 1, episodeNumber: 1)
        XCTAssertFalse(screen.isMovie)
        XCTAssertEqual(screen.titleName, "Show")
        model.queuedNextUpEntry = nil
        XCTAssertTrue(screen.isMovie)
    }

    func testDirectEpisodeDetailRejectsOnlyKnownUnavailableEpisodes() {
        XCTAssertTrue(EpisodeShuffleQueue.canQueueDetail(type: "episode", airDate: nil, hasFiles: nil))
        XCTAssertFalse(EpisodeShuffleQueue.canQueueDetail(type: "episode", airDate: nil, hasFiles: false))
        XCTAssertFalse(EpisodeShuffleQueue.canQueueDetail(type: "episode", airDate: "2099-01-01", hasFiles: true))
        XCTAssertTrue(EpisodeShuffleQueue.canQueueDetail(type: "movie", airDate: nil, hasFiles: false))
    }

    func testEpisodeQueueAllowsUnknownAvailabilityButRejectsMissingOrFuture() {
        func episode(_ date: String?, files: [EpisodeFile]?) -> EpisodeListItem {
            EpisodeListItem(contentId: "ep", seasonNumber: 1, episodeNumber: 2, title: nil,
                            overview: nil, airDate: date, runtime: nil, imdbId: nil, tmdbId: nil,
                            tvdbId: nil, stillUrl: nil, stillThumbhash: nil, userData: nil, files: files)
        }
        XCTAssertTrue(EpisodeShuffleQueue.canQueue(episode(nil, files: nil)))
        XCTAssertFalse(EpisodeShuffleQueue.canQueue(episode(nil, files: [])))
        XCTAssertFalse(EpisodeShuffleQueue.canQueue(episode("2099-01-01", files: nil)))
    }

    @MainActor
    func testRepeatedTitlesShowPositionAndEdition() {
        let queue = PlaybackQueue { .init(server: "s", profile: "p", account: "a") }
        let film = PlaybackQueueEntry(contentId: "film", title: "Film", editionName: "Extended")
        queue.add(film, next: false)
        queue.add(film, next: false)
        let titles = queue.entries.map { queue.displayTitle(for: $0) }
        XCTAssertNotEqual(titles.first, titles.last)
        XCTAssertTrue(titles.allSatisfy { $0.contains("Extended") })
    }

    #if os(iOS)
    /// With Version on Auto no file is pinned, and the cut is still the
    /// page's.
    @MainActor
    func testATitleQueuedOnAutoNamesItsCutOnlyWhenItHasSeveral() throws {
        func title(_ versions: String) throws -> String {
            let id = "queue-cut-\(UUID().uuidString)"
            let detail = try JSONDecoder().decode(ItemDetail.self, from: Data(
                #"{"contentId":"\#(id)","type":"episode","title":"Pilot","versions":\#(versions)}"#.utf8))
            let episode = try JSONDecoder().decode(EpisodeListItem.self, from: Data(
                #"{"contentId":"\#(id)","seasonNumber":1,"episodeNumber":1,"title":"Pilot"}"#.utf8))
            let entry = MobileDetailSession().queueEntry(for: episode, in: detail)
            XCTAssertNil(entry.preferredFileId)
            return PlaybackQueue { .init(server: "s", profile: "p", account: "a") }.displayTitle(for: entry)
        }
        let extended = #"{"fileId":2,"editionRaw":"Extended","editionKey":"extended"}"#
        let theatrical = #"{"fileId":1,"editionRaw":"Theatrical","editionKey":"theatrical"}"#
        XCTAssertTrue(try title("[\(theatrical),\(extended)]").hasSuffix("Pilot · Theatrical"))
        XCTAssertTrue(try title("[\(extended)]").hasSuffix("Pilot"))
    }
    #endif

    @MainActor
    func testMovieSleepChoiceRequiresQueuedSuccessorAndStopsAutoplay() throws {
        let model = try PlayerPolishFixture.make(in: self).model
        defer { model.cleanup() }
        model.currentWatchDetail = try PlayerPolishFixture.watchDetail(type: "movie")
        model.playbackQueue = PlaybackQueue { .init(server: "s", profile: "p", account: "a") }
        model.attachPlaybackQueue(to: PlayerPolishFixture.contentId, offline: false)
        XCTAssertFalse(model.sleepTimerChoices.contains(.endOfEpisode))
        model.playbackQueue.add(.init(contentId: "second", title: "Film"), next: false)
        XCTAssertTrue(model.sleepTimerChoices.contains(.endOfEpisode))
        XCTAssertEqual(model.sleepTimerLabel(.endOfEpisode), String(localized: "End of Movie"))
        model.setSleepTimer(.endOfEpisode)
        model.beginNextUpPostroll(videoEnded: true)
        XCTAssertNil(model.nextUpCountdownTask)
        XCTAssertNil(model.playbackQueue.reservedID)
    }
}
