import MediaPlayer
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Subtitles in the Apple TV Remote on iPhone: the tracks it's offered, and
/// what its choices do in the player.
///
/// The tests that use the player add tracks that nothing is fetched for, and
/// never wait, so each sees exactly what it asked for.
@MainActor
final class RemoteSubtitlesTests: XCTestCase {
    private func track(
        id: Int64, lang: String?, title: String? = nil, forced: Bool = false, hearingImpaired: Bool = false
    ) -> PlayerTrack {
        PlayerTrack(
            trackId: id, kind: .sub, title: title, lang: lang, codec: "subrip", audioChannelCount: nil,
            bitrate: nil, isDefault: false, isForced: forced, isHearingImpaired: hearingImpaired,
            isExternal: false, isSelected: false, ffIndex: Int(id), srcId: nil
        )
    }

    // MARK: - Tracks to options and back

    func testTracksBecomeOptionsAndComeBack() throws {
        let tracks = [
            track(id: 2, lang: "eng", title: "English"),
            track(id: 3, lang: "eng", title: "English", hearingImpaired: true),
            track(id: 4, lang: "pt_BR", title: "Brasil"),
            track(id: 5, lang: "ger", title: "Deutsch", forced: true),
            track(id: 6, lang: nil, title: "Commentary"),
        ]
        var catalogue = RemoteSubtitleCatalogue()
        let list = try XCTUnwrap(catalogue.list(tracks, contentID: "one", selectedID: 4, turnOnID: 4))

        XCTAssertEqual(list.rows.map(\.trackID), [2, 3, 4, 5, 6])
        XCTAssertEqual(Set(list.rows.map(\.identifier)).count, 5)
        XCTAssertEqual(list.rows.map(\.languageTag), ["en", "en", "pt-BR", "de", "und"])
        XCTAssertEqual(list.rows[2].name, "Brasil")
        XCTAssertNotEqual(list.rows[0].name, list.rows[1].name, "a shared name says how the tracks differ")
        XCTAssertNotEqual(list.rows[3].name, "Deutsch", "a forced track says so")
        for (row, track) in zip(list.rows, tracks) {
            XCTAssertEqual(catalogue.track(for: row.identifier, in: tracks, contentID: "one"), track)
        }
        XCTAssertNil(catalogue.track(for: "unknown", in: tracks, contentID: "one"))

        let options = RemoteSubtitleOptions(list)
        XCTAssertEqual(options.group.languageOptions.map(\.identifier), list.rows.map(\.identifier))
        XCTAssertEqual(options.group.languageOptions.map(\.displayName), list.rows.map(\.name))
        XCTAssertTrue(options.group.languageOptions.allSatisfy { $0.languageOptionType == .legible })
        XCTAssertTrue(options.group.allowEmptySelection)
        XCTAssertEqual(options.current?.identifier, list.rows[2].identifier)
        XCTAssertEqual(options.group.defaultLanguageOption?.identifier, list.rows[2].identifier)
    }

    func testOffHasNoCurrentOptionButKeepsOneToTurnOn() throws {
        var catalogue = RemoteSubtitleCatalogue()
        let list = try XCTUnwrap(catalogue.list([track(id: 2, lang: "eng"), track(id: 3, lang: "fre")],
                                                contentID: "one", selectedID: nil, turnOnID: 3))
        let options = RemoteSubtitleOptions(list)
        XCTAssertNil(options.current)
        XCTAssertEqual(options.group.defaultLanguageOption?.identifier, list.rows[1].identifier)
        XCTAssertNil(catalogue.list([], contentID: "one", selectedID: nil, turnOnID: nil))
    }

    /// A subtitle file added while the remote's list is open leaves the
    /// other rows good. The next episode's never answer to the last one's.
    func testARowKeepsItsIdentifierOnlyWithinItsTitle() throws {
        let english = track(id: 2, lang: "eng")
        var catalogue = RemoteSubtitleCatalogue()
        let first = try XCTUnwrap(catalogue.list([english], contentID: "one", selectedID: nil, turnOnID: nil)).rows[0]
        let added = [english, track(id: 9, lang: "fre")]
        XCTAssertEqual(try XCTUnwrap(catalogue.list(added, contentID: "one", selectedID: 2, turnOnID: 2)).rows[0], first)

        // The same id for another track is another row.
        let reused = [track(id: 2, lang: "spa")]
        XCTAssertNil(catalogue.track(for: first.identifier, in: reused, contentID: "one"))

        // The next episode has the same track under the same id.
        XCTAssertNil(catalogue.track(for: first.identifier, in: [english], contentID: "two"))
        let next = try XCTUnwrap(catalogue.list([english], contentID: "two", selectedID: nil, turnOnID: nil)).rows[0]
        XCTAssertNotEqual(next.identifier, first.identifier)
        XCTAssertNil(catalogue.track(for: first.identifier, in: [english], contentID: "two"))
    }

    // MARK: - Now Playing

    private var enableCommand: MPRemoteCommand { MPRemoteCommandCenter.shared().enableLanguageOptionCommand }
    private var disableCommand: MPRemoteCommand { MPRemoteCommandCenter.shared().disableLanguageOptionCommand }
    private var publishedGroups: [MPNowPlayingInfoLanguageOptionGroup]? {
        MPNowPlayingInfoCenter.default()
            .nowPlayingInfo?[MPNowPlayingInfoPropertyAvailableLanguageOptions] as? [MPNowPlayingInfoLanguageOptionGroup]
    }
    private var publishedCurrent: [MPNowPlayingInfoLanguageOption]? {
        MPNowPlayingInfoCenter.default()
            .nowPlayingInfo?[MPNowPlayingInfoPropertyCurrentLanguageOptions] as? [MPNowPlayingInfoLanguageOption]
    }

    private func handlers(
        _ subtitles: VividVideoNowPlayingCoordinator.Subtitles?, hasActiveLoad: Bool = true
    ) -> VividVideoNowPlayingCoordinator.Handlers {
        .init(play: {}, pause: {}, toggle: {}, currentTime: { 0 }, seek: { _ in },
              hasActiveLoad: { hasActiveLoad }, subtitles: subtitles)
    }

    private func options(selected: Int64?) throws -> RemoteSubtitleOptions {
        var catalogue = RemoteSubtitleCatalogue()
        return RemoteSubtitleOptions(try XCTUnwrap(catalogue.list(
            [track(id: 2, lang: "eng"), track(id: 3, lang: "fre")], contentID: "one",
            selectedID: selected, turnOnID: 2)))
    }

    func testTheCommandsAndListFollowTheSubtitlesAndEndWithTheBinding() throws {
        let coordinator = VividVideoNowPlayingCoordinator()
        defer { coordinator.detach() }
        coordinator.attach(session: nil, useSharedFallback: true,
                           handlers: handlers(.init(turnOn: { _ in .success }, turnOff: { .success })))
        coordinator.update(title: "Title", duration: 100, position: 1, isPlaying: true)
        XCTAssertFalse(enableCommand.isEnabled, "a title with no subtitles")
        XCTAssertFalse(disableCommand.isEnabled)
        XCTAssertNil(publishedGroups)

        coordinator.setSubtitleOptions(try options(selected: 3))
        coordinator.update(title: "Title", duration: 100, position: 2, isPlaying: true)
        XCTAssertTrue(enableCommand.isEnabled)
        XCTAssertTrue(disableCommand.isEnabled)
        XCTAssertEqual(publishedGroups?.count, 1)
        XCTAssertEqual(publishedGroups?.first?.languageOptions.count, 2)
        XCTAssertEqual(publishedCurrent?.map(\.languageTag), ["fr"])

        coordinator.setSubtitleOptions(try options(selected: nil))
        coordinator.update(title: "Title", duration: 100, position: 3, isPlaying: true)
        XCTAssertTrue(enableCommand.isEnabled)
        XCTAssertEqual(publishedCurrent?.count, 0, "Off")

        coordinator.setSubtitleOptions(nil)
        coordinator.republish()
        XCTAssertFalse(enableCommand.isEnabled)
        XCTAssertNil(publishedGroups)

        coordinator.setSubtitleOptions(try options(selected: 3))
        coordinator.detach()
        XCTAssertFalse(enableCommand.isEnabled)
        XCTAssertFalse(disableCommand.isEnabled)
        XCTAssertNil(MPNowPlayingInfoCenter.default().nowPlayingInfo)

        // The next binding starts with none of the last one's subtitles.
        coordinator.attach(session: nil, useSharedFallback: true,
                           handlers: handlers(.init(turnOn: { _ in .success }, turnOff: { .success })))
        XCTAssertFalse(enableCommand.isEnabled)
    }

    /// iPhone and iPad give no subtitle handlers.
    func testNothingIsSwitchedOnWithoutSubtitleHandlers() throws {
        let coordinator = VividVideoNowPlayingCoordinator()
        defer { coordinator.detach() }
        coordinator.attach(session: nil, useSharedFallback: true, handlers: handlers(nil))
        coordinator.setSubtitleOptions(try options(selected: 3))
        XCTAssertFalse(enableCommand.isEnabled)
        XCTAssertFalse(disableCommand.isEnabled)
    }

    func testCommandsReachTheHandlers() throws {
        var turnedOn: [String?] = []
        var offs = 0
        let subtitles = VividVideoNowPlayingCoordinator.Subtitles(
            turnOn: { turnedOn.append($0); return .success }, turnOff: { offs += 1; return .success })
        let options = try self.options(selected: nil)
        let chosen = options.group.languageOptions[1]
        let coordinator = VividVideoNowPlayingCoordinator()
        defer { coordinator.detach() }
        XCTAssertEqual(coordinator.turnOnLanguageOption(chosen), .commandFailed, "nothing is bound")

        coordinator.attach(session: nil, useSharedFallback: true, handlers: handlers(subtitles))
        XCTAssertEqual(coordinator.turnOnLanguageOption(chosen), .noSuchContent, "no subtitles are offered")
        coordinator.setSubtitleOptions(options)
        XCTAssertEqual(coordinator.turnOnLanguageOption(chosen), .success)
        let unnamed = MPNowPlayingInfoLanguageOption(
            type: .legible, languageTag: "en", characteristics: nil, displayName: "", identifier: "")
        XCTAssertEqual(coordinator.turnOnLanguageOption(unnamed), .success)
        XCTAssertEqual(turnedOn, [chosen.identifier, nil], "an option that names nothing is plain On")
        XCTAssertEqual(coordinator.turnOffLanguageOption(chosen), .success)
        XCTAssertEqual(offs, 1)

        let audio = MPNowPlayingInfoLanguageOption(
            type: .audible, languageTag: "en", characteristics: nil, displayName: "English", identifier: "a")
        XCTAssertEqual(coordinator.turnOnLanguageOption(audio), .noSuchContent)
        XCTAssertEqual(coordinator.turnOffLanguageOption(audio), .noSuchContent)

        coordinator.attach(session: nil, useSharedFallback: true, handlers: handlers(subtitles, hasActiveLoad: false))
        XCTAssertEqual(coordinator.turnOnLanguageOption(chosen), .noActionableNowPlayingItem)
        XCTAssertEqual(turnedOn.count, 2)
        XCTAssertEqual(offs, 1)
    }

    // MARK: - In the player

    private let english = SubtitleTrackIdSpace.makeSidecarTrackId(urlIndex: 1)
    private let french = SubtitleTrackIdSpace.makeSidecarTrackId(urlIndex: 2)

    /// An episode playing with these subtitles listed and none showing.
    private func player(_ languages: [(id: Int64, language: String)]) throws -> PlayerViewModel {
        let model = try PlayerPolishFixture.make(in: self).model
        model.activePlaybackSessionId = nil
        for (id, language) in languages {
            model.vividPlaybackController.addLiveSubtitleTrack(
                ExternalSubtitleTrack(url: try XCTUnwrap(URL(string: "vivid-test://\(id)")),
                                      name: language, language: language),
                appTrackID: id)
        }
        model.adoptVividInventory()
        return model
    }

    private func identifier(of trackID: Int64, in model: PlayerViewModel) throws -> String {
        try XCTUnwrap(model.remoteSubtitleList?.rows.first { $0.trackID == trackID }?.identifier)
    }

    private func detail(_ contentID: String) throws -> WatchDetail {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(WatchDetail.self, from: Data("""
            {"content_id":"\(contentID)","type":"episode","title":"Next","series_id":"fixture-series",
             "series_title":"Fixture series","season_number":1,"episode_number":2}
            """.utf8))
    }

    func testChoosingFromTheRemoteIsAPickInThePlayersMenu() throws {
        let model = try player([(english, "eng"), (french, "fre")])
        XCTAssertTrue(model.syncRemoteSubtitles())
        XCTAssertEqual(model.remoteSubtitleList?.rows.map(\.trackID), model.orderedSubtitleTracks.map(\.trackId))
        XCTAssertNil(model.remoteSubtitleList?.currentIdentifier)

        XCTAssertEqual(model.turnOnSubtitlesFromRemote(try identifier(of: french, in: model)), .success)
        XCTAssertEqual(model.selectedSubtitleId, french)
        XCTAssertNotNil(model.vividPlaybackController.engine.activeSubtitleTrackIndex)
        XCTAssertTrue(model.hasExplicitSubtitleChoice)
        XCTAssertEqual(model.viewingSubtitlePrefs?.preferredLanguage, "fre", "carried to the next episode")

        XCTAssertTrue(model.syncRemoteSubtitles())
        XCTAssertEqual(model.remoteSubtitleList?.currentIdentifier, try identifier(of: french, in: model))
        XCTAssertFalse(model.syncRemoteSubtitles(), "nothing changed, so nothing is built")
    }

    func testOnAfterOffBringsBackTheSubtitleThatWasShowing() throws {
        let model = try player([(english, "eng"), (french, "fre")])
        // Chosen on screen, with no update to the remote before Off.
        model.selectSubtitle(try XCTUnwrap(model.subtitleTracks.first { $0.trackId == french }))

        XCTAssertEqual(model.turnOffSubtitlesFromRemote(), .success)
        XCTAssertNil(model.selectedSubtitleId)
        XCTAssertNil(model.vividPlaybackController.engine.activeSubtitleTrackIndex)
        XCTAssertEqual(model.viewingSubtitlePrefs?.mode, .off, "Off as the menu's Off is")

        model.syncRemoteSubtitles()
        XCTAssertNil(model.remoteSubtitleList?.currentIdentifier)
        XCTAssertEqual(model.remoteSubtitleList?.turnOnIdentifier, try identifier(of: french, in: model))
        XCTAssertEqual(model.turnOnSubtitlesFromRemote(nil), .success)
        XCTAssertEqual(model.selectedSubtitleId, french)
    }

    /// A skip-back replay borrows a track; it isn't the viewer's.
    func testAReplaysTrackIsNotWhatOnBringsBack() throws {
        let model = try player([(english, "eng"), (french, "fre")])
        model.selectSubtitle(try XCTUnwrap(model.subtitleTracks.first { $0.trackId == french }))
        model.syncRemoteSubtitles()
        model.disableSubtitles()
        model.selectedSubtitleId = english
        model.replaySubtitleSession = ReplaySubtitles.Session(trackID: english, restoreTrackID: nil, endTime: 2_000)
        model.syncRemoteSubtitles()
        XCTAssertEqual(model.remoteSubtitleList?.currentIdentifier, try identifier(of: english, in: model),
                       "ticked as in the menu")
        XCTAssertEqual(model.subtitleToTurnOn()?.trackId, french)
    }

    func testOnWithNothingShownYetFollowsTheAutomaticChoice() throws {
        let model = try player([(english, "eng"), (french, "fre")])
        // The saved series choice, which comes before Settings.
        model.seriesSubtitlePrefsForCurrentItem = .init(
            preferredLanguage: "fre", additionalPreferredLanguages: [], mode: .always, showForced: false,
            forcedOnly: false, preferAccessibilityTracks: false, disableWhenNoLanguageMatch: true,
            trackSignature: nil)
        XCTAssertEqual(model.turnOnSubtitlesFromRemote(nil), .success)
        XCTAssertEqual(model.selectedSubtitleId, french)
    }

    /// On always shows something when there's something to show, even when
    /// the automatic choice is no subtitles.
    func testOnShowsTheOnlyTrackWhateverTheSettings() throws {
        let model = try player([(french, "fre")])
        model.disableSubtitles()
        XCTAssertEqual(model.turnOnSubtitlesFromRemote(nil), .success)
        XCTAssertEqual(model.selectedSubtitleId, french)
    }

    /// The last subtitle's language carries through a series, and stops at
    /// another title.
    func testOnGoesNoFurtherThanTheSeries() throws {
        let model = try player([(english, "eng"), (french, "fre")])
        model.subtitleDelaySource = "fixture-series"
        model.selectSubtitle(try XCTUnwrap(model.subtitleTracks.first { $0.trackId == french }))
        XCTAssertEqual(model.turnOffSubtitlesFromRemote(), .success)
        model.currentWatchDetail = try detail("fixture-episode-2")
        XCTAssertEqual(model.subtitleToTurnOn()?.trackId, french)

        model.subtitleDelaySource = "another-film"
        model.seriesSubtitlePrefsForCurrentItem = .init(
            preferredLanguage: "eng", additionalPreferredLanguages: [], mode: .always, showForced: false,
            forcedOnly: false, preferAccessibilityTracks: false, disableWhenNoLanguageMatch: true,
            trackSignature: nil)
        XCTAssertEqual(model.subtitleToTurnOn()?.trackId, english)
    }

    func testAnOptionFromThePreviousEpisodeChoosesNothing() throws {
        let model = try player([(english, "eng"), (french, "fre")])
        model.syncRemoteSubtitles()
        let stale = try identifier(of: french, in: model)

        // The next episode has the same tracks under the same ids.
        model.currentWatchDetail = try detail("fixture-episode-2")
        XCTAssertEqual(model.turnOnSubtitlesFromRemote(stale), .noSuchContent, "before the new list is out")
        XCTAssertTrue(model.syncRemoteSubtitles())
        XCTAssertEqual(model.turnOnSubtitlesFromRemote(stale), .noSuchContent, "and after")
        XCTAssertNil(model.selectedSubtitleId)
        XCTAssertFalse(model.hasExplicitSubtitleChoice)
    }

    func testALoadStillOpeningKeepsTheListAndRefusesChoices() throws {
        let model = try player([(english, "eng"), (french, "fre")])
        model.syncRemoteSubtitles()
        let list = model.remoteSubtitleList
        model.establishedVividLoadEpoch = nil
        model.selectedSubtitleId = english
        XCTAssertFalse(model.syncRemoteSubtitles())
        XCTAssertEqual(model.remoteSubtitleList, list, "picks are still settling")
        XCTAssertEqual(model.turnOnSubtitlesFromRemote(nil), .noActionableNowPlayingItem)
        XCTAssertEqual(model.turnOffSubtitlesFromRemote(), .noActionableNowPlayingItem)

        // A new title's load empties the tracks.
        model.subtitleTracks = []
        model.syncRemoteSubtitles()
        XCTAssertNil(model.remoteSubtitleList)
    }

    func testATitleWithNoSubtitlesOffersNone() throws {
        let model = try player([])
        XCTAssertFalse(model.syncRemoteSubtitles())
        XCTAssertNil(model.remoteSubtitleList)
        XCTAssertEqual(model.turnOnSubtitlesFromRemote(nil), .noSuchContent)
        XCTAssertEqual(model.turnOffSubtitlesFromRemote(), .noSuchContent)
        XCTAssertFalse(model.hasExplicitSubtitleChoice)
    }

    #if os(tvOS)
    func testAVideoWithdrawnAtItsEndOffersThemAgainWhenItsBack() throws {
        let model = try player([(english, "eng"), (french, "fre")])
        XCTAssertTrue(model.syncRemoteSubtitles())
        model.withdrawNowPlayingAtEnd()
        XCTAssertFalse(model.syncRemoteSubtitles())
        XCTAssertNil(model.remoteSubtitleList)

        model.nowPlayingWithdrawnAtEnd = false
        XCTAssertTrue(model.syncRemoteSubtitles())
        XCTAssertEqual(model.remoteSubtitleList?.rows.count, 2)
    }

    /// Several changes in one go publish once, where they settle.
    func testChangesTogetherPublishOnce() async throws {
        let model = try player([(english, "eng"), (french, "fre")])
        // The fixture opens no media, so nothing has bound Now Playing yet.
        model.title = "Pilot"
        model.nowPlaying.attach(session: nil, useSharedFallback: true, handlers: handlers(model.remoteSubtitleHandlers))
        var publishes = 0
        model.nowPlaying.nativeMetadataHandler = { _, _ in publishes += 1 }
        let pending = try XCTUnwrap(model.remoteSubtitleSync)
        model.selectSubtitle(try XCTUnwrap(model.subtitleTracks.first { $0.trackId == french }))
        model.disableSubtitles()
        model.selectSubtitle(try XCTUnwrap(model.subtitleTracks.first { $0.trackId == english }))
        XCTAssertEqual(model.remoteSubtitleSync, pending)
        XCTAssertEqual(publishes, 0)
        await pending.value
        XCTAssertEqual(publishes, 1)
        let chosen = try identifier(of: english, in: model)
        XCTAssertEqual(model.remoteSubtitleList?.currentIdentifier, chosen)
        XCTAssertEqual(publishedCurrent?.map(\.identifier), [chosen])
        XCTAssertEqual(publishedGroups?.first?.languageOptions.count, 2)
        XCTAssertTrue(enableCommand.isEnabled)
        XCTAssertFalse(model.syncRemoteSubtitles())
    }

    /// Picking the track a replay is showing leaves the selection as it was,
    /// but it's the viewer's from then on, so On brings it back after Off.
    func testPickingAReplaysTrackMakesItTheOneOnBringsBack() async throws {
        let model = try player([(english, "eng"), (french, "fre")])
        let shown = try XCTUnwrap(model.subtitleTracks.first { $0.trackId == english })
        model.selectSubtitle(try XCTUnwrap(model.subtitleTracks.first { $0.trackId == french }))
        model.syncRemoteSubtitles()
        model.disableSubtitles()
        model.selectedSubtitleId = english
        model.applySubtitleTrackSelection(english, reason: "replay_subtitles")
        model.replaySubtitleSession = ReplaySubtitles.Session(trackID: english, restoreTrackID: nil, endTime: 2_000)
        while let pending = model.remoteSubtitleSync { await pending.value }
        XCTAssertEqual(model.subtitleToTurnOn()?.trackId, french)

        model.selectSubtitle(shown)
        let pending = try XCTUnwrap(model.remoteSubtitleSync, "the pick is an update of its own")
        await pending.value
        // Off in the player's own menu.
        model.disableSubtitles()
        XCTAssertEqual(model.turnOnSubtitlesFromRemote(nil), .success)
        XCTAssertEqual(model.selectedSubtitleId, english)
    }
    #endif
}
