#if os(iOS)
import SwiftUI
import XCTest
@testable import Vivid

/// Search in a library page's controls, and Back from a Who's watching page
/// opened from the avatar.
@MainActor
final class ComfortTabsTests: XCTestCase {
    // MARK: Search in a library

    /// The menus' places are the ones the row had before Search joined it,
    /// at every width, and Search shows only where it fits whole.
    func testSearchNeverMovesTheLibraryMenus() {
        let labels = [("Sort", "Newest"), ("Sortieren", "Niedrigste"), ("Ordenar", "Más recientes")]
        for (sort, detail) in labels {
            for size in [DynamicTypeSize.large, .xxxLarge, .accessibility5] {
                var shown = 0
                for width in stride(from: CGFloat(288), through: 700, by: 7) {
                    let before = frames(width: width, size: size, sort: sort, detail: detail, withSearch: false)
                    let after = frames(width: width, size: size, sort: sort, detail: detail, withSearch: true)
                    let place = "\(sort) \(detail) \(size) at \(width)"
                    for item in ["sort", "filter", "letters"] {
                        XCTAssertEqual(after[item]?.minX ?? -1, before[item]?.minX ?? -2, accuracy: 0.5, "\(item) \(place)")
                        XCTAssertEqual(after[item]?.width ?? -1, before[item]?.width ?? -2, accuracy: 0.5, "\(item) \(place)")
                    }
                    guard let search = after["search"], let filter = after["filter"], let letters = after["letters"] else { continue }
                    shown += 1
                    XCTAssertEqual(search.width, 32, accuracy: 0.5, place)
                    XCTAssertGreaterThanOrEqual(search.minX, filter.maxX + 8.5, place)
                    XCTAssertEqual(search.maxX, letters.minX - 9, accuracy: 0.5, place)
                }
                XCTAssertGreaterThan(shown, 0, "Search never fitted: \(sort) \(size)")
            }
        }
    }

    private func frames(width: CGFloat, size: DynamicTypeSize, sort: String, detail: String,
                        withSearch: Bool) -> [String: CGRect] {
        let found = Found()
        let sortPill = HStack(spacing: 6) {
            Text(verbatim: sort).vividFont(.body)
            Text(verbatim: detail).vividFont(.caption)
        }
        let row = Group {
            if withSearch {
                LibraryControlsRow {
                    sortPill.padding(.horizontal, 13).modifier(Measured("sort", found))
                    Text(verbatim: "Filter").vividFont(.body).padding(.horizontal, 13).modifier(Measured("filter", found))
                } search: {
                    Color.white.frame(width: 32, height: 32).modifier(Measured("search", found))
                } letters: {
                    Text(verbatim: "A–Z").vividFont(.body).padding(.horizontal, 13).modifier(Measured("letters", found))
                }
            } else {
                HStack(spacing: 9) {
                    sortPill.padding(.horizontal, 13).modifier(Measured("sort", found))
                    Text(verbatim: "Filter").vividFont(.body).padding(.horizontal, 13).modifier(Measured("filter", found))
                    Spacer(minLength: 0)
                    Text(verbatim: "A–Z").vividFont(.body).padding(.horizontal, 13).modifier(Measured("letters", found))
                }
            }
        }
        let host = UIHostingController(rootView: row
            .frame(width: width, alignment: .leading)
            .coordinateSpace(.named("row"))
            .environment(\.dynamicTypeSize, size))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: 200))
        window.rootViewController = host
        window.isHidden = false
        host.view.layoutIfNeeded()
        window.isHidden = true
        return found.frames
    }

    @MainActor
    private final class Found { var frames: [String: CGRect] = [:] }

    private struct Measured: ViewModifier {
        let name: String
        let found: Found

        init(_ name: String, _ found: Found) {
            self.name = name
            self.found = found
        }

        func body(content: Content) -> some View {
            content.onGeometryChange(for: CGRect.self) { $0.frame(in: .named("row")) } action: { found.frames[name] = $0 }
        }
    }

    // MARK: Back from Who's watching on Apple TV

    func testBackReturnsOnlyToTheSameUnlockedProfile() {
        let home = MainTabLibraryAuthority(serverId: "server", profileId: "one")
        let mine = TVProfileInUse(accountID: "one", authority: home)
        func returns(_ openedOver: TVProfileInUse?, _ current: TVProfileInUse,
                     isLocked: Bool? = false, sessionIsLive: Bool = true) -> Bool {
            tvWhosWatchingBackReturns(openedOver: openedOver, current: current, isLocked: isLocked,
                                      sessionIsLive: sessionIsLive)
        }
        XCTAssertTrue(returns(mine, mine))
        // Not opened from the avatar, as at launch or after time away.
        XCTAssertFalse(returns(nil, mine))
        // A PIN, or no way to tell.
        XCTAssertFalse(returns(mine, mine, isLocked: true))
        XCTAssertFalse(returns(mine, mine, isLocked: nil))
        // Signed out, or half way through a switch that failed.
        XCTAssertFalse(returns(mine, mine, sessionIsLive: false))
        XCTAssertFalse(returns(mine, TVProfileInUse(accountID: "two", authority: home)))
        XCTAssertFalse(returns(mine, TVProfileInUse(
            accountID: "one", authority: MainTabLibraryAuthority(serverId: "server", profileId: "two")
        )))
        let nobody = TVProfileInUse(accountID: nil, authority: nil)
        XCTAssertFalse(returns(nobody, nobody))
    }

    /// A PIN set on another device reaches Silo first, so Back goes by a
    /// fresh answer and treats none as locked.
    func testSiloMustSayTheProfileHasNoPIN() {
        func profile(_ id: String, hasPin: Bool) -> UserProfile {
            UserProfile(id: id, name: id, avatarEmoji: nil, hasPin: hasPin, isChild: false)
        }
        let household = [profile("open", hasPin: false), profile("locked", hasPin: true)]
        XCTAssertTrue(tvSiloProfileIsUnlocked("open", in: household))
        XCTAssertFalse(tvSiloProfileIsUnlocked("locked", in: household))
        XCTAssertFalse(tvSiloProfileIsUnlocked("removed", in: household))
        XCTAssertFalse(tvSiloProfileIsUnlocked(nil, in: household))
        XCTAssertFalse(tvSiloProfileIsUnlocked("open", in: nil), "Silo couldn't be asked")
    }
}
#endif
