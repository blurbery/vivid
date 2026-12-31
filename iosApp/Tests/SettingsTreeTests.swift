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
    /// Expectations go through the same catalog as the app, so the tests pass
    /// whatever language the test host runs in.
    private func count(_ chosen: Int, of limit: Int) -> String {
        String(localized: "\(chosen) of \(limit)",
               comment: "Settings row value: how many are chosen, of how many can be, such as 2 of 3 or 10 of 12")
    }

    /// Automatic until a choice is saved; a saved choice of no rows hides
    /// the Spotlight, which is Off, never "0 of 3".
    func testSpotlightRowSaysAutomaticOffOrTheCount() {
        XCTAssertEqual(SettingsRowValues.spotlight(selectedRowIDs: nil), String(localized: "Automatic"))
        XCTAssertEqual(SettingsRowValues.spotlight(selectedRowIDs: []), String(localized: "Off"))
        XCTAssertEqual(SettingsRowValues.spotlight(selectedRowIDs: ["a"]), count(1, of: 3))
        XCTAssertEqual(SettingsRowValues.spotlight(selectedRowIDs: ["a", "b", "c"]), count(3, of: 3))
    }

    /// The second number is the fixed limit, whatever the server offers.
    func testHomeSectionsRowCountsAgainstTheTwelveRowLimit() {
        XCTAssertEqual(SettingsRowValues.homeSections(visibleRows: 0), count(0, of: 12))
        XCTAssertEqual(SettingsRowValues.homeSections(visibleRows: 10), count(10, of: 12))
        XCTAssertEqual(SettingsRowValues.homeSections(visibleRows: 12), count(12, of: 12))
    }

    /// The Seerr form stays on every profile. A Silo profile gets one line
    /// when its server takes requests itself, another when it refuses the
    /// profile, and nothing when Seerr is what requests use or would use.
    func testSeerrNoteFollowsTheRequestSource() {
        func note(_ availability: RequestsFeatureStore.Availability, silo: Bool = true) -> String? {
            SettingsRowValues.seerrNote(availability: availability, isSilo: silo, serverName: "Harbour")
        }
        let server = "Harbour"
        XCTAssertEqual(note(.usable), String(localized: "Requests from this profile go to \(server). Seerr is used only when Vivid can’t confirm that \(server) takes requests."))
        XCTAssertEqual(note(.denied), String(localized: "This server doesn’t let this profile make requests."))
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

    /// Green or red only for an answer from Silo. A failed check is not a
    /// "Not configured" answer, and Emby and Jellyfin get no row.
    func testSiloRequestsRowOnlyAnswersWhatSiloSaid() {
        func status(_ availability: RequestsFeatureStore.Availability, silo: Bool = true) -> SettingsRowValues.SiloRequestsStatus? {
            SettingsRowValues.siloRequestsStatus(availability: availability, isSilo: silo)
        }
        XCTAssertEqual(status(.usable), .configured)
        XCTAssertEqual(status(.unavailable), .notConfigured)
        XCTAssertEqual(status(.denied), .notConfigured)
        XCTAssertEqual(status(.unknown), .checking)
        XCTAssertEqual(status(.failed), .unchecked)
        XCTAssertEqual([status(.usable), status(.unavailable), status(.unknown), status(.failed)].map { $0?.showsLight },
                       [true, true, false, false])
        XCTAssertNil(status(.usable, silo: false))
    }

    #if os(tvOS)
    /// General and Home, what plays, where it comes from, then the app.
    /// Home Cache opens from Home, so it isn't on the rail.
    func testAppleTVRailFollowsTheApprovedTree() {
        XCTAssertEqual(TVSettingsCategory.railGroups, [
            [.general, .home, .live],
            [.playback, .subtitles],
            [.server, .seerr, .plugins],
            [.diagnostics, .about],
        ])
        XCTAssertEqual(Set(TVSettingsCategory.railGroups.joined()), Set(TVSettingsCategory.allCases).subtracting([.metadata]))
    }
    #endif
}
