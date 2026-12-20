import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// The Settings tree's row values and the Requests page's note for a Silo
/// profile. Both are worked out from saved values and store nothing.
@MainActor
final class SettingsTreeTests: XCTestCase {
    /// Automatic until a choice is saved; a saved choice of no rows hides
    /// the Spotlight, which is Off, never "0 of 3".
    func testSpotlightRowSaysAutomaticOffOrTheCount() {
        XCTAssertEqual(SettingsRowValues.spotlight(selectedRowIDs: nil), "Automatic")
        XCTAssertEqual(SettingsRowValues.spotlight(selectedRowIDs: []), "Off")
        XCTAssertEqual(SettingsRowValues.spotlight(selectedRowIDs: ["a"]), "1 of 3")
        XCTAssertEqual(SettingsRowValues.spotlight(selectedRowIDs: ["a", "b", "c"]), "3 of 3")
    }

    /// The second number is the fixed limit, whatever the server offers.
    func testHomeSectionsRowCountsAgainstTheTwelveRowLimit() {
        XCTAssertEqual(SettingsRowValues.homeSections(visibleRows: 0), "0 of 12")
        XCTAssertEqual(SettingsRowValues.homeSections(visibleRows: 10), "10 of 12")
        XCTAssertEqual(SettingsRowValues.homeSections(visibleRows: 12), "12 of 12")
    }

    /// The Seerr form stays on every profile. A Silo profile gets one line
    /// when its server takes requests itself, another when it refuses the
    /// profile, and nothing when Seerr is what requests use or would use.
    func testSeerrNoteFollowsTheRequestSource() {
        func note(_ availability: RequestsFeatureStore.Availability, silo: Bool = true) -> String? {
            SettingsRowValues.seerrNote(availability: availability, isSilo: silo, serverName: "Harbour")
        }
        XCTAssertEqual(note(.usable), "Requests from this profile go to Harbour. Seerr is used only when Vivid can’t confirm that Harbour takes requests.")
        XCTAssertEqual(note(.denied), "This server doesn’t let this profile make requests.")
        for availability in [RequestsFeatureStore.Availability.unknown, .failed, .unavailable] {
            XCTAssertNil(note(availability), "\(availability)")
        }
        // Emby and Jellyfin never ask Silo, whatever a stale answer says.
        for availability in [RequestsFeatureStore.Availability.unknown, .failed, .unavailable, .usable, .denied] {
            XCTAssertNil(note(availability, silo: false), "\(availability)")
        }
        // The note agrees with where requests really go.
        XCTAssertEqual(MediaRequestsSource.backend(for: .usable, isSilo: true, hasSeerr: true), .silo)
        XCTAssertNil(MediaRequestsSource.backend(for: .denied, isSilo: true, hasSeerr: true))
        XCTAssertEqual(MediaRequestsSource.backend(for: .unavailable, isSilo: true, hasSeerr: true), .seerr)
    }

    #if os(tvOS)
    /// General and Home, what plays, where it comes from, then the app.
    /// Home Cache opens from Home, so it isn't on the rail.
    func testAppleTVRailFollowsTheApprovedTree() {
        XCTAssertEqual(TVSettingsCategory.railGroups, [
            [.general, .home],
            [.playback, .subtitles],
            [.server, .seerr, .plugins],
            [.diagnostics, .about],
        ])
        XCTAssertEqual(Set(TVSettingsCategory.railGroups.joined()), Set(TVSettingsCategory.allCases).subtracting([.metadata]))
    }
    #endif
}
