import XCTest
@testable import Vivid

#if os(iOS)
/// What choosing an edition on the title page tiles does. Extended has files
/// 1 and 4, Theatrical 2 and 3.
private let films = """
    [{"fileId":1,"resolution":"2160p","editionKey":"extended","audioTracks":[{"language":"en"},{"language":"fr"}]},
     {"fileId":4,"resolution":"720p","editionKey":"extended","audioTracks":[{"language":"en"}]},
     {"fileId":2,"resolution":"1080p","editionKey":"theatrical","audioTracks":[{"language":"fr"},{"language":"de"}]},
     {"fileId":3,"resolution":"720p","editionKey":"theatrical","audioTracks":[{"language":"en"}]}]
    """
private let oneCut = #"[{"fileId":1,"resolution":"2160p"},{"fileId":2,"resolution":"1080p"}]"#

@MainActor
final class EditionTileTests: XCTestCase {
    private func store(_ profile: String? = "one") throws -> EditionMemory {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        return EditionMemory(defaults: defaults) { profile }
    }

    private func json(_ id: String, _ type: String, _ versions: String, _ userData: String) -> Data {
        Data(#"{"contentId":"\#(id)","type":"\#(type)","title":"T","seriesId":"show","versions":\#(versions),"userData":\#(userData)}"#.utf8)
    }

    private func film(_ versions: String = films, userData: String = "null") throws -> ItemDetail {
        try JSONDecoder().decode(ItemDetail.self, from: json("film", "movie", versions, userData))
    }

    private func episode(_ id: String, _ versions: String = films) throws -> WatchDetail {
        try JSONDecoder().decode(WatchDetail.self, from: json(id, "episode", versions, "null"))
    }

    private func page(_ memory: EditionMemory, copies: [DownloadRecord]? = nil) -> MobileDetailSession {
        let scope = DownloadScope(serverId: "server", profileId: "profile")
        let page = MobileDetailSession(model: ItemDetailViewModel())
        page.editionMemory = memory
        page.copies = DownloadedCopies(
            isServerReachable: { copies == nil }, isServerStillAway: { copies != nil }, activeScope: { scope },
            loadedScope: { scope }, load: {}, isLocked: { false }, records: { copies ?? [] }, hasFiles: { _ in true },
            savedProgress: { _ in nil }, lastWatchedVersion: { _ in nil }, rememberVersion: { _, _, _ in },
            hasUnsentViewing: { _ in false }, hasUnsentPosition: { _ in false }
        )
        return page
    }

    private func shown(_ page: MobileDetailSession, _ detail: ItemDetail) -> String? {
        PlaybackEditions.editionId(of: page.effectiveMovieVersion(detail), in: detail.versions ?? [])
    }

    func testChoosingAnEditionLeavesTheFileToAutoAndLasts() throws {
        let memory = try store()
        let film = try film()
        let page = page(memory)
        XCTAssertEqual(shown(page, film), "theatrical")
        page.chooseMovieEdition("extended", detail: film)
        XCTAssertEqual(shown(page, film), "extended")
        XCTAssertNil(page.movieVersionId, "Auto stays ticked")
        let router = AppRouter()
        page.playMovie(contentId: "film", detail: film, fromBeginning: false, router: router)
        XCTAssertNil(router.presentedPlayer?.fileId)
        XCTAssertEqual(router.presentedPlayer?.edition, "extended")

        // A refresh in which Silo names the other cut's file, only started.
        XCTAssertEqual(shown(page, try self.film(userData: #"{"positionSeconds":5,"lastFileId":2}"#)), "extended")
        XCTAssertEqual(shown(self.page(memory), film), "extended", "reopened")
    }

    /// A picked file goes, and its audio track follows only to the same one.
    func testAnotherEditionClearsTheVersionPicked() throws {
        let film = try film()
        let page = page(try store())
        page.chooseMovieVersion(1, detail: film)
        page.chooseMovieAudio(1, detail: film)
        page.chooseMovieEdition("theatrical", detail: film)
        XCTAssertNil(page.movieVersionId)
        XCTAssertEqual(shown(page, film), "theatrical")
        let version = try XCTUnwrap(page.effectiveMovieVersion(film))
        let audio = page.movieSelection(film).audio
        XCTAssertEqual(audio, version.audioTracks?.firstIndex { $0.language == "fr" })
        // Theatrical's German isn't in Extended.
        page.chooseMovieVersion(2, detail: film)
        page.chooseMovieAudio(1, detail: film)
        page.chooseMovieEdition("extended", detail: film)
        XCTAssertNil(page.movieAudioIndex)
        XCTAssertNil(page.movieSelection(film).fileID)
    }

    func testAnEditionChosenOnAnEpisodeIsTheSeries() throws {
        let memory = try store()
        let page = page(memory)
        page.nextUpDetail = try episode("e1")
        page.chooseNextUpVersion(3)
        page.chooseNextUpEdition("extended")
        XCTAssertNil(page.nextUpVersionId)
        func shown(_ page: MobileDetailSession) -> String? {
            PlaybackEditions.editionId(of: page.effectiveNextUpVersion, in: page.nextUpDetail?.versions ?? [])
        }
        XCTAssertEqual(shown(page), "extended")
        for next in ["e2", "s2e1"] {
            page.nextUpDetail = try episode(next)
            XCTAssertEqual(shown(page), "extended", next)
        }
        // One that doesn't have it, and back.
        page.nextUpDetail = try episode("e3", #"[{"fileId":7,"editionKey":"theatrical"},{"fileId":8,"editionKey":"final"}]"#)
        XCTAssertEqual(shown(page), "theatrical")
        let reopened = self.page(memory)
        reopened.nextUpDetail = try episode("e4")
        XCTAssertEqual(shown(reopened), "extended")
    }

    /// Only Theatrical is downloaded and the server is away; and a profile
    /// that isn't saved here keeps nothing.
    func testAnEditionChosenHereStaysWhateverElseIsMissing() throws {
        let film = try film()
        var copy = DownloadRecord(
            id: "copy", contentId: "film", episodeId: nil, mediaFileId: 2, format: "original", serverStatus: "ready",
            localStatus: .completed, fileSize: 100, bytesDownloaded: 100, mediaFilename: "media.mp4",
            manifestFilename: "manifest.json", type: "movie", registeredAt: Date(timeIntervalSince1970: 0)
        )
        copy.edition = "theatrical"
        let memory = try store()
        let away = page(memory, copies: [copy])
        away.chooseMovieEdition("extended", detail: film)
        XCTAssertEqual(shown(away, film), "extended")
        XCTAssertEqual(shown(page(memory, copies: [copy]), film), "theatrical", "a new page opens on the copy")

        let unsaved = page(try store(nil))
        unsaved.chooseMovieEdition("extended", detail: film)
        XCTAssertEqual(shown(unsaved, film), "extended")

        // Picked for the film or series elsewhere since: that counts.
        let other = page(memory)
        let first = page(memory)
        first.chooseMovieEdition("extended", detail: film)
        other.chooseMovieEdition("theatrical", detail: film)
        XCTAssertEqual(shown(first, film), "theatrical")
    }

    func testATitleWithOneEditionIsUntouched() throws {
        let memory = try store()
        let film = try film(oneCut)
        let page = page(memory)
        page.chooseMovieVersion(2, detail: film)
        page.chooseMovieEdition("extended", detail: film)
        XCTAssertEqual(page.movieVersionId, 2)
        page.nextUpDetail = try episode("e1", oneCut)
        page.chooseNextUpVersion(2)
        page.chooseNextUpEdition("extended")
        XCTAssertEqual(page.nextUpVersionId, 2)
        XCTAssertEqual(memory.choices(for: "one"), EditionMemory.Choices())
    }
}
#endif
