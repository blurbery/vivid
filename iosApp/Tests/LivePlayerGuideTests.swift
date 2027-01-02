#if os(iOS)
import SwiftUI
import XCTest
@testable import Vivid

/// The guide in the live player on iPhone, iPad and iPhone Duo: where the
/// picture stands over the channels at every size, and what it lists.
@MainActor
final class LivePlayerGuideTests: XCTestCase {
    private static func room(_ width: CGFloat, _ height: CGFloat, top: CGFloat = 0, left: CGFloat = 0, bottom: CGFloat = 0, right: CGFloat = 0,
                             crease: CGRect? = nil) -> LiveMultiviewLayout.Room {
        .init(size: CGSize(width: width, height: height), top: top, left: left, bottom: bottom, right: right, crease: crease)
    }

    private let sizes: [(name: String, room: LiveMultiviewLayout.Room, isDuo: Bool, hasList: Bool)] = [
        ("iPhone", room(402, 874, top: 62, bottom: 34), false, true),
        ("small iPhone", room(375, 667, top: 20), false, true),
        ("iPhone on its side", room(874, 402, left: 62, bottom: 21, right: 62), false, false),
        ("small iPhone on its side", room(667, 375), false, false),
        ("Duo closed", room(466, 678, bottom: 20, right: 84), true, true),
        ("Duo open", room(951, 669, bottom: 20, right: 84), true, false),
        ("Duo half folded", room(669, 951, crease: CGRect(x: 0, y: 463, width: 669, height: 24)), true, true),
        ("iPad", room(1376, 1032, bottom: 20), false, false),
        ("iPad upright", room(1032, 1376, top: 24, bottom: 20), false, true),
        ("small iPad upright", room(744, 1133, top: 24, bottom: 20), false, true),
        ("iPad in Split View", room(678, 1032, top: 28, bottom: 20), false, true),
        ("a small window", room(520, 540, top: 28), false, true),
        ("a low window", room(1000, 480), false, false),
    ]

    func testThePictureIsWideOnTheScreenAndClearOfTheChannels() {
        for (name, room, isDuo, hasList) in sizes {
            let layout = LivePlayerGuideLayout(room, isDuo: isDuo), frame = layout.place.frame
            XCTAssertEqual(layout.hasList, hasList, name)
            XCTAssertEqual(frame.width / frame.height, 16 / 9, accuracy: 0.01, name)
            XCTAssertGreaterThanOrEqual(frame.minX, -0.5, name)
            XCTAssertLessThanOrEqual(frame.maxX, room.size.width + 0.5, name)
            XCTAssertGreaterThanOrEqual(frame.minY, room.top - 0.5, name)
            XCTAssertLessThanOrEqual(frame.maxY, hasList ? layout.listTop : layout.tray.top, name)
            XCTAssertGreaterThan(frame.height, 150, name)
        }
    }

    /// A card has a logo and three lines under it, over the Home indicator.
    func testTheCardsHaveRoomForWhatsNext() {
        for (name, room, isDuo, hasList) in sizes where !hasList {
            let tray = LivePlayerGuideLayout(room, isDuo: isDuo).tray
            XCTAssertGreaterThanOrEqual(tray.cards, tray.top + tray.barHeight, name)
            let words = LiveMultiviewTouchRules.Tray.underTile + (tray.nameSize * 2 + tray.titleSize) * 1.2
            XCTAssertLessThanOrEqual(tray.cards + tray.tile.height + words, room.size.height - min(room.bottom, 20), name)
        }
    }

    func testHowFarAndHowLongLeft() {
        let start = Date(timeIntervalSince1970: 1_798_747_200), times = LivePlayerGuideList.Times(start: start, end: start.addingTimeInterval(3_600), next: nil)
        XCTAssertEqual(times.part(at: start.addingTimeInterval(900)), 0.25)
        XCTAssertEqual(times.part(at: start.addingTimeInterval(9_000)), 1)
        XCTAssertEqual(times.part(at: start.addingTimeInterval(-60)), 0)
        XCTAssertEqual(times.left(at: start.addingTimeInterval(900)), LiveGuideText.left(minutes: 45))
        XCTAssertEqual(times.left(at: start.addingTimeInterval(9_000)), LiveGuideText.left(minutes: 0))
    }
}
#endif
