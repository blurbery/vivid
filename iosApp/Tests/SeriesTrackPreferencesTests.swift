import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

@MainActor
final class SeriesTrackPreferencesTests: XCTestCase {
    func testProfileAndSeriesIsolationAcrossRestartsAndIndependentResets() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SeriesTrackPreferences(defaults: defaults)
        store.update(profile: "one", series: "a") { $0.audio = "ja" }
        store.update(profile: "one", series: "a") { $0.subtitles = PlayerViewModel.viewingSubtitlePrefs(for: nil) }
        store.update(profile: "two", series: "a") { $0.audio = "fr" }

        let restored = SeriesTrackPreferences(defaults: defaults)
        XCTAssertTrue(restored.choices(for: nil).isEmpty)
        XCTAssertNil(restored.choices(for: "one")["b"])
        XCTAssertEqual(restored.choices(for: "one")["a"]?.audio, "ja")
        XCTAssertEqual(restored.choices(for: "one")["a"]?.subtitles?.mode, .off)
        restored.update(profile: "one", series: "a") { $0.audio = nil }
        XCTAssertEqual(restored.choices(for: "one")["a"]?.subtitles?.mode, .off)
        restored.update(profile: "one", series: "a") { $0.subtitles = nil }
        XCTAssertTrue(restored.choices(for: "one").isEmpty)
        XCTAssertEqual(restored.choices(for: "two")["a"]?.audio, "fr")
        restored.clear(profile: "two")
        XCTAssertTrue(SeriesTrackPreferences(defaults: defaults).choices(for: "two").isEmpty)
    }
}
