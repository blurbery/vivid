#if os(tvOS)
import XCTest
@testable import VividTV

/// Where multiview's pictures go on Apple TV, and how the remote moves through
/// them, the channels and the hold menu.
@MainActor
final class TVLiveMultiviewTests: XCTestCase {
    private typealias Navigation = TVLiveMultiviewNavigation
    private typealias Stop = TVLiveMultiviewNavigation.Stop

    private static let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    private static let sport = Navigation.Kind.section(.group(playlistID: "p", groupID: "1"))

    private func places(_ count: Int, _ stage: LiveMultiview.Stage, isRightToLeft: Bool = false) -> [LiveMultiviewLayout.Place] {
        LiveMultiviewLayout.places(count, stage, in: .init(size: Self.screen.size, isRightToLeft: isRightToLeft))
    }

    // MARK: Places

    func testEveryPictureIsWideOnTheScreenAndOverNoOther() {
        for stage in [LiveMultiview.Stage.choosing, .watching] {
            for count in 1...LiveMultiview.most {
                for mirrored in [false, true] {
                    let places = places(count, stage, isRightToLeft: mirrored), what = "\(count) \(stage) \(mirrored)"
                    XCTAssertEqual(places.count, count, what)
                    for (index, place) in places.enumerated() {
                        XCTAssertEqual(place.frame.width * 9, place.frame.height * 16, what)
                        XCTAssertTrue(Self.screen.contains(place.frame), what)
                        for other in places.dropFirst(index + 1) { XCTAssertFalse(place.frame.insetBy(dx: -8.9, dy: -8.9).intersects(other.frame.insetBy(dx: -8.9, dy: -8.9)), what) }
                    }
                }
            }
        }
    }

    func testTheSmallOnesAreAsTallAsTheLargeOneTogether() throws {
        for stage in [LiveMultiview.Stage.choosing, .watching] {
            for count in 3...4 {
                let frames = places(count, stage).map(\.frame)
                XCTAssertEqual(frames[1].minY, frames[0].minY)
                XCTAssertEqual(try XCTUnwrap(frames.last).maxY, frames[0].maxY)
            }
            let two = places(2, stage).map(\.frame)
            XCTAssertEqual(two[0].midY, two[1].midY)
        }
    }

    func testTheChannelsHaveTheirRoom() {
        for count in 1...4 { XCTAssertTrue(places(count, .choosing).allSatisfy { $0.frame.maxY <= 700 - 9 }) }
        for count in 2...4 { XCTAssertTrue(places(count, .watching).allSatisfy { $0.frame.maxY <= 961 - 9 }, "And the name under the pictures") }
    }

    func testRightToLeftIsTheMirror() {
        for count in 1...4 {
            for (place, mirrored) in zip(places(count, .watching), places(count, .watching, isRightToLeft: true)) {
                XCTAssertEqual(mirrored.frame.minX, 1920 - place.frame.maxX)
                XCTAssertEqual(mirrored.frame.minY, place.frame.minY)
                XCTAssertEqual(mirrored.cornerRadius, place.cornerRadius)
            }
        }
    }

    func testFullScreenKeepsTheOthersPlaces() {
        let full = places(4, .fullScreen), watching = places(4, .watching)
        XCTAssertEqual(full[0], .init(frame: Self.screen, cornerRadius: 0))
        XCTAssertEqual(Array(full.dropFirst()), Array(watching.dropFirst()))
        XCTAssertEqual(places(1, .watching), [.init(frame: Self.screen, cornerRadius: 0)], "One by itself is full screen")
        XCTAssertEqual(watching.map(\.cornerRadius), [20, 14, 14, 14])
    }

    // MARK: Moving

    private func navigation(_ stage: LiveMultiview.Stage, _ count: Int = 4, at stop: Stop = .place(0)) -> Navigation {
        var navigation = Navigation(stage: stage, count: count, chosen: Self.sport)
        navigation.moved(to: stop)
        return navigation
    }

    /// Every stop there is, and which of them can take focus.
    private func open(_ navigation: Navigation) -> Set<Stop> {
        let stops: [Stop] = (0..<navigation.count).map(Stop.place) + [.channels, .category(.liveNow), .category(Self.sport), .card("a"), .card("b"), .menu(.hear), .menu(.remove)]
        return Set(stops.filter { navigation.canTake($0, firstCard: "a") })
    }

    func testRightFromTheLargeOneFindsTheSmallOneUsedLast() {
        var navigation = navigation(.watching)
        XCTAssertEqual(open(navigation), [.place(0), .place(1), .channels])
        navigation.moved(to: .place(3))
        XCTAssertEqual(open(navigation), [.place(0), .place(1), .place(2), .place(3), .channels])
        navigation.moved(to: .place(0))
        XCTAssertEqual(open(navigation), [.place(0), .place(3), .channels])
    }

    func testTheButtonGoesBackToThePictureItWasReachedFrom() {
        var navigation = navigation(.watching, at: .place(0))
        navigation.moved(to: .channels)
        XCTAssertEqual(open(navigation), [.channels, .place(0)])
        navigation.moved(to: .place(0))
        navigation.moved(to: .place(2))
        navigation.moved(to: .channels)
        XCTAssertEqual(open(navigation), [.channels, .place(2)])
    }

    func testTheCategoriesAreBetweenTheLargePictureAndTheCardThatWasLeft() {
        var navigation = navigation(.choosing, at: .card("b"))
        XCTAssertEqual(open(navigation), [.card("a"), .card("b"), .category(Self.sport)], "Up finds the one that's shown")
        navigation.moved(to: .category(Self.sport))
        XCTAssertEqual(open(navigation), [.category(.liveNow), .category(Self.sport), .place(0), .card("b")])
        navigation.choose(.liveNow)
        navigation.moved(to: .category(.liveNow))
        XCTAssertTrue(navigation.canTake(.card("a"), firstCard: "a"), "Another category starts from its first")
        XCTAssertFalse(navigation.canTake(.card("b"), firstCard: "a"))
    }

    func testUpFromTheCategoriesPutsTheChannelsAway() {
        let choosing = navigation(.choosing, at: .category(Self.sport))
        XCTAssertTrue(choosing.putsChannelsAway(from: .category(Self.sport), to: .place(0), voiceOver: false))
        XCTAssertFalse(choosing.putsChannelsAway(from: .category(Self.sport), to: .place(0), voiceOver: true), "VoiceOver only goes past them")
        XCTAssertFalse(choosing.putsChannelsAway(from: .category(Self.sport), to: .card("a"), voiceOver: false))
        XCTAssertFalse(choosing.putsChannelsAway(from: .card("a"), to: .category(Self.sport), voiceOver: false))
        XCTAssertFalse(navigation(.watching).putsChannelsAway(from: .channels, to: .place(0), voiceOver: false))
    }

    func testAMenuHasTheRemoteToItself() {
        var navigation = navigation(.watching, at: .place(2))
        navigation.openMenu(on: 2)
        navigation.moved(to: .menu(.hear))
        XCTAssertEqual(open(navigation), [.menu(.hear), .menu(.remove)])
        XCTAssertEqual(navigation.back(isAwake: true), .closeMenu)
        XCTAssertEqual(navigation.closeMenu(), .place(2), "And the ring is where it was")
    }

    func testNothingTakesTheRemoteFromFullScreen() {
        XCTAssertEqual(open(navigation(.fullScreen)), [])
    }

    // MARK: Landing

    func testTheChannelsOpenOnTheFirstThatCanBeAdded() {
        XCTAssertEqual(Navigation.landing(in: ["a", "b", "c"], chosen: Self.sport, canAdd: { $0 != "a" }, canRemove: { $0 == "a" }), .card("b"))
        XCTAssertEqual(Navigation.landing(in: ["a", "b", "c"], chosen: Self.sport, canAdd: { _ in false }, canRemove: { $0 == "c" }), .card("c"), "At a limit, the first to remove")
        XCTAssertEqual(Navigation.landing(in: ["a", "b"], chosen: Self.sport, canAdd: { _ in false }, canRemove: { _ in false }), .card("a"))
        XCTAssertEqual(Navigation.landing(in: [], chosen: Self.sport, canAdd: { _ in true }, canRemove: { _ in true }), .category(Self.sport))
    }

    func testAfterRemoveTheRemoteIsOnTheOneThatTookItsPlaceOrTheOneAbove() {
        var middle = navigation(.watching, at: .place(2))
        middle.count = 3
        XCTAssertNil(middle.settle(cards: []), "The third is in its place now")
        var last = navigation(.watching, at: .place(3))
        last.count = 3
        XCTAssertEqual(last.settle(cards: []), .place(2))
        var large = navigation(.watching, at: .place(0))
        large.count = 3
        XCTAssertNil(large.settle(cards: []))
    }

    func testASwapLeavesTheRemoteAtThePlacePressed() {
        var navigation = navigation(.watching, at: .place(2))
        XCTAssertEqual(navigation.press(2, isAwake: true, isStopped: false, isClosed: false), .makeLarge)
        XCTAssertNil(navigation.settle(cards: []))
        XCTAssertEqual(navigation.press(2, isAwake: true, isStopped: false, isClosed: false), .makeLarge, "The next press swaps back")
    }

    func testWhatGoesGivesTheRemoteToWhatIsLeft() {
        var card = navigation(.choosing, at: .card("b"))
        XCTAssertNil(card.settle(cards: ["a", "b"]))
        XCTAssertEqual(card.settle(cards: ["a"]), .card("a"))
        XCTAssertEqual(card.settle(cards: []), .category(Self.sport))
        card.stage = .watching
        XCTAssertEqual(card.settle(cards: ["a", "b"]), .place(0), "The channels went")
        var browsing = navigation(.choosing, at: .category(.liveNow))
        XCTAssertNil(browsing.settle(cards: ["a"], categories: [.liveNow, Self.sport]), "The cards are still another category's")
        XCTAssertEqual(browsing.settle(cards: ["a"], categories: [Self.sport]), .category(Self.sport), "Its category went")
        var button = navigation(.watching, at: .channels)
        button.stage = .choosing
        XCTAssertEqual(button.settle(cards: []), .place(0))
    }

    // MARK: Pressing

    func testSelectOnAPicture() {
        let watching = navigation(.watching), choosing = navigation(.choosing)
        XCTAssertEqual(watching.press(0, isAwake: false, isStopped: false, isClosed: false), .wake, "Resting, a press only shows the ring")
        XCTAssertEqual(watching.press(0, isAwake: true, isStopped: false, isClosed: false), .fullScreen)
        XCTAssertEqual(choosing.press(0, isAwake: true, isStopped: false, isClosed: false), .putChannelsAway)
        XCTAssertEqual(choosing.press(1, isAwake: true, isStopped: false, isClosed: false), .makeLarge)
        XCTAssertEqual(watching.press(1, isAwake: true, isStopped: false, isClosed: true), .tryAgain)
        XCTAssertEqual(watching.press(0, isAwake: true, isStopped: false, isClosed: true), .tryAgain)
        for place in 0..<4 { XCTAssertEqual(watching.press(place, isAwake: false, isStopped: true, isClosed: false), .startAgain) }
    }

    func testBackGoesOneStepAtATime() {
        XCTAssertEqual(navigation(.choosing).back(isAwake: true), .putChannelsAway)
        XCTAssertEqual(navigation(.choosing, at: .card("a")).back(isAwake: true), .putChannelsAway)
        XCTAssertEqual(navigation(.watching).back(isAwake: true), .rest)
        XCTAssertEqual(navigation(.watching, at: .channels).back(isAwake: true), .rest)
        XCTAssertEqual(navigation(.watching).back(isAwake: false), .leave)
    }

    func testTheHoldMenu() {
        XCTAssertEqual(Navigation.actions(isHeard: false, isClosed: false, count: 4), [.hear, .fullScreen, .remove])
        XCTAssertEqual(Navigation.actions(isHeard: true, isClosed: false, count: 4), [.fullScreen, .remove])
        XCTAssertEqual(Navigation.actions(isHeard: false, isClosed: true, count: 4), [.remove])
        XCTAssertEqual(Navigation.actions(isHeard: true, isClosed: false, count: 1), [.fullScreen], "Something is always playing")
    }

    func testWhatGoesByItself() {
        XCTAssertEqual(navigation(.watching).patience(voiceOver: false), .seconds(5))
        XCTAssertEqual(navigation(.choosing).patience(voiceOver: false), .seconds(15))
        XCTAssertNil(navigation(.choosing).patience(voiceOver: true))
        var menu = navigation(.watching)
        menu.openMenu(on: 0)
        XCTAssertNil(menu.patience(voiceOver: false))
    }

    // MARK: The way in from a channel's menu

    private final class Saved {
        var data: Data?
        var passwords: [String: String] = [:]
    }

    /// Add to Multiview comes first, and only when a press on it would do
    /// something: another channel is on, and the account has room for two.
    func testTheChannelMenuOffersMultiviewOnlyWithRoom() async throws {
        try XCTSkipIf(LiveMultiview.deviceLimit == nil, "This Apple TV has no multiview")
        for (most, isOffered) in [("1", false), ("2", true), ("0", true)] {
            let service = StandInXtream(), saved = Saved()
            service.account = #"{"user_info":{"auth":1,"status":"Active","exp_date":"1900000000","max_connections":"\#(most)","allowed_output_formats":["ts"]}}"#
            let store = LivePlaylistStore(environment: LivePlaylistEnvironment(
                scope: { LiveScope(server: "server", profile: "one") }, client: service.client, disk: LivePlaylistDiskCache(folder: nil),
                load: { _ in saved.data }, save: { data, _ in saved.data = data }, password: { saved.passwords[$0] },
                savePassword: { password, id in
                    saved.passwords[id] = password
                    return true
                },
                removePassword: { saved.passwords[$0] = nil }))
            let playlist = try await store.add(LivePlaylistForm(address: "http://tv.example:8080", username: "harbour", password: "tide-4417"))
            let channels = store.broadcasts(in: .playlist(id: playlist.id)).filter { !$0.isHeading }
            let own = LivePlayback(timetable: .init(channels: { [] }, on: { _, _ in nil }, after: { _ in nil }, couldNotPlay: { _ in })) { PlayerViewModel() }
            let playback = LiveBroadcastPlayback(feed: .init(
                streams: { _ in
                    try? await Task.sleep(for: .seconds(60))
                    return []
                },
                programme: { _, _ in nil }
            ), own: { own }) { $0.controller.setMuted(true) }
            defer { playback.stop() }
            let list = LivePlaylistGuideList(.playlist(id: playlist.id), in: store)
            func actions(_ channel: LiveBroadcast) throws -> [[TVLivePlaylistMenu.Action]] {
                let row = try XCTUnwrap(list.index(of: channel.id)), item = try XCTUnwrap(list.item(at: row))
                return TVLivePlaylistMenu.actions(for: item, in: .playlist(id: playlist.id), store: store, playback: playback)
            }
            XCTAssertFalse(try actions(channels[1]).contains([.addToMultiview]), "Nothing is on for it to go beside")
            playback.press(channels[0])
            XCTAssertEqual(try actions(channels[1]).first == [.addToMultiview], isOffered, "An account that allows \(most)")
            XCTAssertFalse(try actions(channels[0]).contains([.addToMultiview]), "It's the one that's on")
        }
    }

    // MARK: The layers

    func testTheHoldMenuStandsClearOfWhatItsAbout() {
        let height = TVLiveChannelMenu.height(rows: 3, groups: 1)
        for mirrored in [false, true] {
            let room = LiveMultiviewLayout.Room(size: Self.screen.size, isRightToLeft: mirrored)
            for stage in [LiveMultiview.Stage.choosing, .watching] {
                for (place, frame) in places(4, stage, isRightToLeft: mirrored).map(\.frame).enumerated() {
                    let corner = LiveMultiviewTVScreen.menuCorner(beside: frame, height: height, in: room)
                    let menu = CGRect(x: mirrored ? 1920 - corner.x - TVLivePlaylistMenu.width : corner.x, y: corner.y, width: TVLivePlaylistMenu.width, height: height)
                    XCTAssertTrue(Self.screen.insetBy(dx: 40, dy: 40).contains(menu), "\(stage) \(place)")
                    XCTAssertEqual(menu.intersects(frame), place == 0, "\(stage) \(place)")
                }
            }
        }
    }

    /// What's drawn on a picture is never over the one that's in front of it.
    func testALookIsCutWhereAnotherPictureIs() {
        let own = CGRect(x: 0, y: 0, width: 448, height: 252)
        var others = TVLiveMultiviewCut.Rects.away
        XCTAssertTrue(TVLiveMultiviewCut(isInFront: false, others: others).path(in: own).contains(CGPoint(x: -6, y: 100)), "Its ring is outside the picture")
        others.set(1, to: CGRect(x: -200, y: -50, width: 300, height: 400))
        let cut = TVLiveMultiviewCut(isInFront: false, others: others)
        XCTAssertFalse(cut.path(in: own).contains(CGPoint(x: 50, y: 100)))
        XCTAssertTrue(cut.path(in: own).contains(CGPoint(x: 300, y: 100)))
        XCTAssertTrue(TVLiveMultiviewCut(isInFront: true, others: others).path(in: own).contains(CGPoint(x: 50, y: 100)))

        // Part of the way between two places is part of the way for them all.
        var halfway = others - .away
        halfway.scale(by: 0.5)
        halfway += .away
        XCTAssertEqual(halfway.all[1], CGRect(x: 2900, y: 2975, width: 150, height: 200))
        XCTAssertEqual(halfway.all[0], TVLiveMultiviewCut.Rects.away.all[0])
    }
}
#endif
