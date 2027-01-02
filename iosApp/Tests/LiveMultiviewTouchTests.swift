#if os(iOS)
import SwiftUI
import XCTest
@testable import Vivid

/// Multiview on iPhone, iPad and iPhone Duo: where the pictures stand at every
/// size in the design, and what a finger, a channel and VoiceOver get.
@MainActor
final class LiveMultiviewTouchTests: XCTestCase {
    private typealias Layout = LiveMultiviewLayout.Touch
    private typealias Rules = LiveMultiviewTouchRules

    /// One screen of the design's table, with what two and four are there:
    /// how wide the large one and a small one are.
    private struct Screen {
        let name: String
        let room: LiveMultiviewLayout.Room
        var isDuo = false
        let two: (large: CGFloat, small: CGFloat)
        let four: (large: CGFloat, small: CGFloat)
    }

    private static func room(_ width: CGFloat, _ height: CGFloat, top: CGFloat = 0, left: CGFloat = 0, bottom: CGFloat = 0, right: CGFloat = 0,
                             crease: CGRect? = nil) -> LiveMultiviewLayout.Room {
        LiveMultiviewLayout.Room(size: CGSize(width: width, height: height), top: top, left: left, bottom: bottom, right: right, crease: crease)
    }

    private static let iPhone = room(402, 874, top: 62, bottom: 34)
    private static let iPhoneSide = room(874, 402, left: 62, bottom: 21, right: 62)
    private static let duoClosed = room(466, 678, bottom: 20, right: 84)
    private static let duoOpen = room(951, 669, bottom: 20, right: 84)
    private static let duoHalf = room(669, 951, crease: CGRect(x: 0, y: 463, width: 669, height: 24))
    private static let iPad = room(1376, 1032, bottom: 20)
    private static let iPadSplit = room(678, 1032, top: 28, bottom: 20)

    private let design: [Screen] = [
        Screen(name: "iPhone", room: iPhone, two: (402, 198), four: (402, 130)),
        Screen(name: "iPhone on its side", room: iPhoneSide, two: (500, 243), four: (564, 179)),
        Screen(name: "Duo closed", room: duoClosed, isDuo: true, two: (466, 230), four: (466, 151)),
        Screen(name: "Duo open", room: duoOpen, isDuo: true, two: (618, 300), four: (697, 221)),
        Screen(name: "Duo half folded", room: duoHalf, isDuo: true, two: (432, 209), four: (488, 153)),
        Screen(name: "iPad", room: iPad, two: (895, 437), four: (1010, 323)),
        Screen(name: "iPad in Split View", room: iPadSplit, two: (678, 222), four: (678, 222)),
    ]

    /// Sizes the design doesn't draw.
    private let others: [(String, LiveMultiviewLayout.Room, Bool)] = [
        ("small iPhone", room(375, 667, top: 20), false),
        ("small iPhone on its side", room(667, 375), false),
        ("large iPhone", room(440, 956, top: 62, bottom: 34), false),
        ("large iPhone on its side", room(956, 440, left: 62, bottom: 21, right: 62), false),
        ("Duo closed on its side", room(678, 466, left: 20), true),
        ("Duo open upright", room(669, 951, top: 60), true),
        ("iPad upright", room(1032, 1376, top: 24, bottom: 20), false),
        ("small iPad", room(1133, 744, top: 24, bottom: 20), false),
        ("small iPad upright", room(744, 1133, top: 24, bottom: 20), false),
        ("a third of an iPad", room(375, 1032, top: 28, bottom: 20), false),
        ("a small window", room(520, 540, top: 28), false),
        ("a low window", room(1000, 480), false),
        ("the strip at the left", room(951, 669, left: 84), true),
    ]

    private func each(_ check: (_ name: String, _ layout: Layout) -> Void) {
        for (name, room, isDuo) in design.map({ ($0.name, $0.room, $0.isDuo) }) + others {
            check(name, Layout(room, isDuo: isDuo))
            var mirrored = room
            mirrored.isRightToLeft = true
            check(name + ", right to left", Layout(mirrored, isDuo: isDuo))
        }
    }

    // MARK: Where the pictures stand

    func testThePicturesAreTheDesignsSizes() {
        for screen in design {
            let layout = Layout(screen.room, isDuo: screen.isDuo)
            for (count, size) in [(2, screen.two), (3, screen.two), (4, screen.four)] {
                let places = layout.places(count, .watching)
                XCTAssertEqual(places.count, count, screen.name)
                XCTAssertEqual(places[0].frame.width, size.large, accuracy: 1, "\(screen.name), \(count)")
                for small in places.dropFirst() { XCTAssertEqual(small.frame.width, size.small, accuracy: 1, "\(screen.name), \(count)") }
            }
        }
    }

    func testEveryPictureIsWholeAndNeverOverAnother() {
        each { name, layout in
            for stage in [LiveMultiview.Stage.choosing, .watching] {
                for count in 1...4 {
                    let places = layout.places(count, stage), what = "\(name), \(count), \(stage)"
                    XCTAssertEqual(places.count, count, what)
                    for (index, place) in places.enumerated() {
                        let frame = place.frame
                        XCTAssertEqual(frame.width / frame.height, 16.0 / 9.0, accuracy: 0.001, what)
                        XCTAssertGreaterThanOrEqual(frame.minX, -0.01, what)
                        XCTAssertGreaterThanOrEqual(frame.minY, layout.room.top - 0.01, what)
                        XCTAssertLessThanOrEqual(frame.maxX, layout.room.size.width + 0.01, what)
                        XCTAssertLessThanOrEqual(frame.maxY, layout.room.size.height + 0.01, what)
                        for other in places.dropFirst(index + 1) {
                            XCTAssertTrue(frame.insetBy(dx: 0.01, dy: 0.01).intersection(other.frame.insetBy(dx: 0.01, dy: 0.01)).isNull, what)
                        }
                        if index > 0 { XCTAssertLessThan(frame.width, places[0].frame.width, what) }
                    }
                }
            }
        }
    }

    func testEvenOnesAreTheSameSizeAndKeepWithinTheOthersRoom() {
        for (name, room, isDuo) in design.map({ ($0.name, $0.room, $0.isDuo) }) + others {
            let even = Layout(room, isDuo: isDuo, style: .even), large = Layout(room, isDuo: isDuo)
            for stage in [LiveMultiview.Stage.choosing, .watching] {
                XCTAssertEqual(even.places(1, stage), large.places(1, stage), name)
                for count in 2...4 {
                    let places = even.places(count, stage), what = "\(name), \(count), \(stage)"
                    XCTAssertEqual(places.count, count, what)
                    for (index, place) in places.enumerated() {
                        XCTAssertEqual(place.frame.width, places[0].frame.width, accuracy: 0.01, what)
                        XCTAssertEqual(place.frame.width / place.frame.height, Layout.ratio, accuracy: 0.01, what)
                        XCTAssertEqual(place.cornerRadius, places[0].cornerRadius, what)
                        XCTAssertTrue(CGRect(origin: .zero, size: room.size).insetBy(dx: -0.01, dy: -0.01).contains(place.frame), what)
                        for other in places.dropFirst(index + 1) { XCTAssertFalse(place.frame.insetBy(dx: 0.01, dy: 0.01).intersects(other.frame), what) }
                        if let crease = room.crease { XCTAssertLessThanOrEqual(place.frame.maxY, crease.minY, what) }
                    }
                }
            }
        }
    }

    /// Off the Duo nothing runs under what the system keeps. On it pictures
    /// run under the strip, as the player's do.
    func testPicturesKeepClearOfTheSystemsEdges() {
        each { name, layout in
            guard !layout.isDuo else { return }
            for count in 1...4 {
                for place in layout.places(count, .watching) {
                    XCTAssertGreaterThanOrEqual(place.frame.minX, layout.room.left - 0.01, name)
                    XCTAssertLessThanOrEqual(place.frame.maxX, layout.room.size.width - layout.room.right + 0.01, name)
                    XCTAssertLessThanOrEqual(place.frame.maxY, layout.room.size.height - layout.room.bottom + 0.01, name)
                }
            }
        }
    }

    /// The open Duo's camera is at the bottom of its right side.
    func testNoPictureIsUnderTheOpenDuosCamera() {
        let camera = CGRect(x: 884, y: 603, width: 37, height: 37)
        for isRightToLeft in [false, true] {
            var room = Self.duoOpen
            room.isRightToLeft = isRightToLeft
            for stage in [LiveMultiview.Stage.choosing, .watching] {
                for count in 1...4 {
                    for place in Layout(room, isDuo: true).places(count, stage) { XCTAssertFalse(place.frame.intersects(camera)) }
                }
            }
        }
    }

    func testRightToLeftIsTheSameMirrored() {
        for screen in design {
            var room = screen.room
            room.isRightToLeft = true
            // What the system keeps is at the other side for the large one.
            (room.left, room.right) = (room.right, room.left)
            for count in 1...4 {
                let plain = Layout(screen.room, isDuo: screen.isDuo).places(count, .choosing)
                let mirrored = Layout(room, isDuo: screen.isDuo).places(count, .choosing)
                for (one, other) in zip(plain, mirrored) {
                    XCTAssertEqual(other.frame.maxX, room.size.width - one.frame.minX, accuracy: 0.01, screen.name)
                    XCTAssertEqual(other.frame.minY, one.frame.minY, accuracy: 0.01, screen.name)
                    XCTAssertEqual(other.frame.size.width, one.frame.size.width, accuracy: 0.01, screen.name)
                }
            }
        }
    }

    func testTheSizeDecidesTheShape() {
        XCTAssertEqual(Layout(Self.room(699, 1032), isDuo: false).shape, .upright)
        XCTAssertEqual(Layout(Self.room(700, 1032), isDuo: false).shape, .side)
        XCTAssertEqual(Layout(Self.iPhone, isDuo: false).shape, .upright)
        XCTAssertEqual(Layout(Self.iPhoneSide, isDuo: false).shape, .side)
        XCTAssertEqual(Layout(Self.duoOpen, isDuo: true).shape, .side)
        XCTAssertEqual(Layout(Self.duoHalf, isDuo: true).shape, .halfFolded)
    }

    /// Adding a third moves nothing that's on but to make room for it.
    func testTwoAndThreeAreTheSameSize() {
        each { name, layout in
            let two = layout.places(2, .watching), three = layout.places(3, .watching)
            XCTAssertEqual(two[0], three[0], name)
            XCTAssertEqual(two[1].frame.width, three[1].frame.width, accuracy: 0.01, name)
        }
    }

    func testTheSmallOnesAreAsTallTogetherAsTheLargeOne() {
        each { name, layout in
            guard layout.shape != .upright else { return }
            for count in 3...4 {
                let places = layout.places(count, .watching)
                XCTAssertEqual(places[1].frame.minY, places[0].frame.minY, accuracy: 0.01, name)
                XCTAssertEqual(places[count - 1].frame.maxY, places[0].frame.maxY, accuracy: 0.01, name)
            }
        }
    }

    func testFullScreenIsTheWholeScreenAndTheOthersKeepTheirPlaces() {
        each { name, layout in
            let whole = layout.places(4, .fullScreen), watching = layout.places(4, .watching)
            XCTAssertEqual(whole[0].frame, CGRect(x: 0, y: 0, width: layout.room.size.width, height: layout.room.crease?.minY ?? layout.room.size.height), name)
            XCTAssertEqual(whole[0].cornerRadius, 0)
            XCTAssertEqual(Array(whole.dropFirst()), Array(watching.dropFirst()), name)
        }
    }

    func testHalfFoldedKeepsPicturesOverTheCreaseAndChannelsUnderIt() {
        let layout = Layout(Self.duoHalf, isDuo: true)
        for count in 1...4 {
            XCTAssertLessThan(layout.lowest(count), 463)
            XCTAssertGreaterThan(layout.listTop(count), 487)
            // Channels can't be put away here, so nothing moves for them.
            XCTAssertEqual(layout.places(count, .choosing), layout.places(count, .watching))
        }
    }

    func testThereIsNothingToLayOutWithNoPicturesOrNoScreen() {
        XCTAssertEqual(Layout(Self.iPhone, isDuo: false).places(0, .watching), [])
        XCTAssertEqual(Layout(Self.room(0, 0), isDuo: false).places(2, .watching), [])
    }

    // MARK: The channels

    func testTheChannelsNeverComeOverThePictures() {
        each { name, layout in
            for count in 1...4 {
                guard !layout.hasList else {
                    XCTAssertGreaterThan(layout.listTop(count), layout.lowest(count), name)
                    XCTAssertLessThan(layout.listTop(count), layout.room.size.height * 0.75, name)
                    continue
                }
                for size in DynamicTypeSize.allCases {
                    let tray = Rules.Tray(layout.tray, typeSize: size, floor: layout.lowest(count))
                    XCTAssertGreaterThanOrEqual(tray.top, layout.lowest(count), "\(name), \(count), \(size)")
                    XCTAssertGreaterThanOrEqual(tray.cards, tray.top + tray.barHeight, "\(name), \(size)")
                    XCTAssertLessThanOrEqual(tray.typeSize, size)
                }
            }
        }
    }

    func testTheRowStandsWhereTheDesignHasItAtTheUsualSize() {
        for (room, isDuo, top, cards) in [(Self.iPhoneSide, false, 232, 278), (Self.duoOpen, true, 460, 514), (Self.iPad, false, 790, 848)]
            as [(LiveMultiviewLayout.Room, Bool, CGFloat, CGFloat)] {
            let layout = Layout(room, isDuo: isDuo), tray = Rules.Tray(layout.tray, typeSize: .large, floor: layout.lowest(4))
            XCTAssertEqual(tray.top, top, accuracy: 0.5)
            XCTAssertEqual(tray.cards, cards, accuracy: 0.5)
            XCTAssertEqual(tray.titleLines, 1)
        }
    }

    /// An iPad has room for larger text. The pictures are the same size.
    func testLargerTextGrowsTheRowUpwards() {
        let layout = Layout(Self.iPad, isDuo: false)
        let usual = Rules.Tray(layout.tray, typeSize: .large, floor: layout.lowest(2))
        let large = Rules.Tray(layout.tray, typeSize: .accessibility1, floor: layout.lowest(2))
        XCTAssertEqual(large.typeSize, .accessibility1)
        XCTAssertLessThan(large.top, usual.top)
        XCTAssertLessThan(large.cards, usual.cards)
        XCTAssertEqual(large.titleLines, 2)
        XCTAssertTrue(large.lineIsUnder)
    }

    // MARK: What a finger does

    func testWhatATapDoes() {
        XCTAssertEqual(Rules.tap(onLarge: false, .playing, isStopped: false), .makeLarge)
        XCTAssertEqual(Rules.tap(onLarge: false, .opening, isStopped: false), .makeLarge)
        XCTAssertEqual(Rules.tap(onLarge: true, .playing, isStopped: false), .showControls)
        XCTAssertEqual(Rules.tap(onLarge: true, .closed(.wontLoad), isStopped: false), .tryAgain)
        XCTAssertEqual(Rules.tap(onLarge: false, .closed(.refused), isStopped: false), .tryAgain)
        // A press on any picture starts them all.
        XCTAssertEqual(Rules.tap(onLarge: false, .playing, isStopped: true), .startAgain)
        XCTAssertEqual(Rules.tap(onLarge: true, .playing, isStopped: true), .startAgain)
    }

    func testWhatAHeldPictureOffers() {
        XCTAssertEqual(Rules.offers(.playing, isHeard: false, count: 3), [.hear, .fullScreen, .remove])
        XCTAssertEqual(Rules.offers(.playing, isHeard: true, count: 3), [.fullScreen, .remove])
        XCTAssertEqual(Rules.offers(.playing, isHeard: true, count: 1), [.fullScreen], "Something is always playing")
        XCTAssertEqual(Rules.offers(.closed(.eased), isHeard: false, count: 3), [.remove])
        XCTAssertEqual(Rules.offers(.closed(.wontLoad), isHeard: true, count: 1), [])
    }

    func testOnlyADragUpTakesACardOutOfItsRow() {
        XCTAssertTrue(LiveMultiviewTouchHand.Surface.leavesRow(CGPoint(x: 4, y: -12)))
        XCTAssertFalse(LiveMultiviewTouchHand.Surface.leavesRow(CGPoint(x: 12, y: -4)), "The row scrolls")
        XCTAssertFalse(LiveMultiviewTouchHand.Surface.leavesRow(CGPoint(x: 0, y: 12)))
    }

    func testWhatAPressOnAChannelDoes() {
        XCTAssertEqual(Rules.press(isOn: false, count: 2, limit: nil), .add)
        XCTAssertEqual(Rules.press(isOn: true, count: 2, limit: nil), .remove)
        XCTAssertEqual(Rules.press(isOn: true, count: 4, limit: .four), .remove, "Taken off at a limit")
        XCTAssertEqual(Rules.press(isOn: true, count: 1, limit: nil), .nothing, "The only one stays")
        XCTAssertEqual(Rules.press(isOn: false, count: 4, limit: .four), .sayWhy(.four))
    }

    func testPlusAndMinus() {
        XCTAssertEqual(LiveMultiviewTouchMark(isOn: false, isOnly: false, limit: nil).symbol, "plus")
        XCTAssertEqual(LiveMultiviewTouchMark(isOn: true, isOnly: false, limit: nil).symbol, "minus")
        XCTAssertNil(LiveMultiviewTouchMark(isOn: true, isOnly: true, limit: nil).symbol)
        let full = LiveMultiviewTouchMark(isOn: false, isOnly: false, limit: .playlist(2))
        XCTAssertNil(full.symbol)
        XCTAssertTrue(full.isOff)
    }

    func testTheSpeakerShowsWhatIsHeard() {
        func shows(isHeard: Bool = true, isLarge: Bool = true, count: Int = 3, isAwake: Bool = false, isChoosing: Bool = false) -> Bool {
            Rules.showsSpeaker(isHeard: isHeard, isLarge: isLarge, count: count, isAwake: isAwake, isChoosing: isChoosing)
        }
        XCTAssertFalse(shows(), "It goes with the controls")
        XCTAssertTrue(shows(isAwake: true))
        XCTAssertTrue(shows(isChoosing: true))
        XCTAssertTrue(shows(isLarge: false), "Nothing else says a small one is heard")
        XCTAssertFalse(shows(count: 1, isAwake: true))
        XCTAssertFalse(shows(isHeard: false, isAwake: true))
    }

    func testTheControlsStayWhileTheyAreTheWayOut() {
        XCTAssertFalse(Rules.controlsStay(.playing, isStopped: false, isAssisted: false))
        XCTAssertTrue(Rules.controlsStay(.closed(.wontLoad), isStopped: false, isAssisted: false))
        XCTAssertTrue(Rules.controlsStay(.playing, isStopped: true, isAssisted: false))
        XCTAssertTrue(Rules.controlsStay(.playing, isStopped: false, isAssisted: true))
    }

    func testAListOfChannelsIsAlwaysUp() {
        func change(_ hasList: Bool, _ stage: LiveMultiview.Stage, count: Int = 2, because: Bool = false) -> Rules.StageChange {
            Rules.stageChange(hasList: hasList, stage: stage, count: count, listIsWhyChoosing: because)
        }
        XCTAssertEqual(change(true, .watching), .show)
        XCTAssertEqual(change(true, .choosing), .nothing)
        XCTAssertEqual(change(true, .fullScreen), .nothing)
        // On its side again, as it was before it was turned.
        XCTAssertEqual(change(false, .choosing, because: true), .putAway)
        XCTAssertEqual(change(false, .choosing), .nothing, "The viewer brought the row")
        XCTAssertEqual(change(false, .choosing, count: 1, because: true), .nothing)
        XCTAssertEqual(change(false, .watching, because: true), .nothing)
    }

    func testTheLineThatSaysWhy() {
        XCTAssertNil(Rules.limit(nil, channel: nil, wasRefused: false))
        XCTAssertEqual(Rules.limit(.four, channel: .playlist(2), wasRefused: false), .four)
        XCTAssertEqual(Rules.limit(nil, channel: .playlist(2), wasRefused: false), .playlist(2))
        XCTAssertEqual(Rules.limit(.four, channel: nil, wasRefused: true), .inUse)
    }

    func testAnEmptyCategorySaysSo() {
        let words = [LiveMultiviewChannels.Category.Kind.liveNow, .section(.favourites), .section(.playlist(id: "p"))].map(Rules.nothing)
        XCTAssertFalse(words.contains(""))
        XCTAssertEqual(Set(words).count, 3)
    }

    func testMobileDataIsSaidOnceBeforeTheSecondChannel() {
        XCTAssertTrue(Rules.saysMobileData(count: 1, isOnMobileData: true, wasSaid: false))
        XCTAssertFalse(Rules.saysMobileData(count: 2, isOnMobileData: true, wasSaid: false))
        XCTAssertFalse(Rules.saysMobileData(count: 1, isOnMobileData: false, wasSaid: false))
        XCTAssertFalse(Rules.saysMobileData(count: 1, isOnMobileData: true, wasSaid: true))
    }

    // MARK: Motion

    /// A picture's layer is drawn where the picture is at every step: half way
    /// through, half way between.
    func testALayerMovesInAStraightLineBetweenItsPlaces() {
        typealias Place = LiveMultiviewTouchPlace<EmptyView>
        func place(_ frame: CGRect, _ radius: CGFloat) -> Place {
            Place(frame: frame, radius: radius) { _, _ in EmptyView() }
        }
        let small = place(CGRect(x: 600, y: 10, width: 160, height: 90), 10)
        let large = place(CGRect(x: 0, y: 0, width: 480, height: 270), 14)
        var step = small.animatableData, rest = large.animatableData
        rest -= step
        rest.scale(by: 0.5)
        step += rest
        var half = small
        half.animatableData = step
        XCTAssertEqual(half.frame, CGRect(x: 300, y: 5, width: 320, height: 180))
        XCTAssertEqual(half.radius, 12)
        half.animatableData = large.animatableData
        XCTAssertEqual(half.frame, large.frame)
    }

    /// What's over a picture is under every picture in front of it.
    func testWhatIsOverAPictureIsNeverOverTheNext() {
        let depths = [LiveMultiviewLayout.depth(2, isCarried: true)] + (0..<4).map { LiveMultiviewLayout.depth($0, isCarried: false) }
        for (front, behind) in zip(depths, depths.dropFirst()) {
            XCTAssertLessThan(behind + LiveMultiviewLayout.overPicture, front)
        }
        // The channels are at -0.5.
        XCTAssertGreaterThan(depths.last ?? -1, -0.5)
    }

    func testReduceMotionMovesNothing() {
        XCTAssertNil(Rules.motion(reduceMotion: true))
        XCTAssertNotNil(Rules.motion(reduceMotion: false))
    }

    // MARK: Full screen

    /// Five round buttons and Back to Live don't fit on an upright iPhone.
    func testBackToLiveIsNeverCutShortByTheMultiviewButton() {
        func needs(_ row: CGFloat, _ buttons: Int) -> Bool { LiveBroadcastTouchControls.backNeedsItsOwnLine(row: row, back: 124, buttons: buttons) }
        XCTAssertTrue(needs(370, 5))
        XCTAssertFalse(needs(370, 4), "As it was before")
        XCTAssertFalse(needs(750, 5))
        XCTAssertFalse(needs(0, 5), "Not measured yet")
    }

    // MARK: The menu in Live

    private func offers(_ kind: LivePlaylistGuideItem.Kind = .broadcast, playing: String? = "a", device: Int? = 4, allowance: Int? = nil,
                        sameAccount: Bool = true) -> Bool {
        LiveTouchChannels.offersMultiview("b", kind: kind, playing: playing, deviceLimit: device, allowance: allowance, isSameAccount: sameAccount)
    }

    func testAddToMultiviewIsOfferedWhileAnotherChannelPlaysAndThereIsRoom() {
        XCTAssertTrue(offers())
        XCTAssertFalse(offers(playing: nil))
        XCTAssertFalse(offers(playing: "b"), "It's the one that's playing")
        XCTAssertFalse(offers(.own), "My Channels have no multiview")
        XCTAssertFalse(offers(.heading))
        XCTAssertFalse(offers(device: nil))
        XCTAssertFalse(offers(allowance: 1))
        XCTAssertTrue(offers(allowance: 1, sameAccount: false), "Another account has its own")
        XCTAssertTrue(offers(allowance: 2))
        XCTAssertTrue(offers(allowance: 0), "None was given")
    }

    // MARK: VoiceOver

    func testVoiceOverSaysWhatChanged() {
        func tile(_ name: String, _ state: LiveMultiviewTile.State = .playing) -> Rules.Heard { .init(id: name, name: name, state: state) }
        func said(_ old: [Rules.Heard], _ new: [Rules.Heard]) -> [String] { Rules.announcements(from: old, to: new, most: 4) }
        let one = tile("Breakwater 03"), two = tile("Hoops 06"), three = tile("Pitwall 01")
        XCTAssertEqual(said([one, two], [two, one]), [LiveMultiviewText.isNowLarge("Hoops 06")])
        XCTAssertEqual(said([one, two], [one, two, three]), [LiveMultiviewText.added("Pitwall 01", 3, of: 4)])
        XCTAssertEqual(said([one, two, three], [one, two]), [LiveMultiviewText.removed("Pitwall 01")])
        XCTAssertEqual(said([one, two], [two]), [LiveMultiviewText.removed("Breakwater 03"), LiveMultiviewText.isNowLarge("Hoops 06")])
        XCTAssertEqual(said([one, two], [one, tile("Hoops 06", .closed(.eased))]), [LiveMultiviewText.closed("Hoops 06", .eased)])
        XCTAssertEqual(said([one, tile("Hoops 06", .opening)], [one, two]), [], "Nothing for one that opens")
        XCTAssertEqual(said([], [one, two]), [], "Nothing as it all opens")

        func even(_ old: [Rules.Heard], _ new: [Rules.Heard]) -> [String] { Rules.announcements(from: old, to: new, most: 4, isEven: true) }
        var heardOne = one, heardTwo = two
        heardOne.isHeard = true
        heardTwo.isHeard = true
        XCTAssertEqual(even([heardOne, two], [heardTwo, one]), [LiveMultiviewText.isNowHeard("Hoops 06")])
        XCTAssertEqual(even([one, heardTwo], [heardTwo, one]), [], "The layout changed, and the sound didn't")
        XCTAssertEqual(Rules.announcements(from: [heardOne, two], to: [heardTwo], most: 4, isEven: true, isStopped: true),
                       [LiveMultiviewText.removed("Breakwater 03")], "Nothing is heard until they start again")
    }

    func testWhatACardSays() {
        let channel = LiveBroadcast(playlistID: "p", streamID: 1, name: "Pitwall 01: The Headland 200")
        var card = LiveMultiviewChannels.Card(channel: channel, name: "Pitwall 01", title: "The Headland 200", isLive: true, note: nil, isDim: false)
        XCTAssertEqual(LiveMultiviewTouchVoice.label(card), "Pitwall 01, The Headland 200, \(LiveMultiviewText.live)")
        card.isLive = false
        card.note = "8:30 pm"
        XCTAssertEqual(LiveMultiviewTouchVoice.label(card), "Pitwall 01, The Headland 200, 8:30 pm")
        XCTAssertEqual(LiveMultiviewTouchVoice.value(.init(isOn: true, isOnly: false, limit: nil)), LiveMultiviewText.onScreen)
        XCTAssertEqual(LiveMultiviewTouchVoice.value(.init(isOn: false, isOnly: false, limit: .four)), LiveMultiviewText.line(.four))
    }

    /// The large one has Full Screen in the corner under its minus. Even ones
    /// on a small iPhone on its side are hardly taller than the two.
    func testAMinusIsNeverOverFullScreen() {
        for (height, width) in [(89.5, 159.0), (110, 196), (146, 260), (281, 500), (702, 1_248)] {
            let size = CGSize(width: width, height: height), inset: CGFloat = width < 260 ? 6 : 12
            let reach = LiveMultiviewTouchPicture.removeReach(in: size, isLarge: true)
            XCTAssertLessThanOrEqual(inset + reach, size.height - inset - 44, "\(width)")
            XCTAssertGreaterThanOrEqual(reach, 33, "\(width)")
            XCTAssertEqual(LiveMultiviewTouchPicture.removeReach(in: size, isLarge: false), 44)
        }
    }
}
#endif
