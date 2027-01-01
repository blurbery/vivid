#if os(iOS)
import XCTest
@testable import Vivid

/// The extra words Settings search matches beside each row's own name.
@MainActor
final class SettingsSearchTermsTests: XCTestCase {
    /// Only rows every server and device shows.
    func testObviousWordsFindTheirSettings() {
        let expected: [(query: String, page: SettingsDestination, title: String)] = [
            ("shelves", .general, String(localized: "Episodes & Extras")),
            ("customize tabs", .general, String(localized: "Customise Tab Bar")),
            ("notifications", .general, String(localized: "New Episode Alerts")),
            ("notifications", .general, String(localized: "Request Alerts")),
            ("4k", .playback, String(localized: "Quality")),
            ("pip", .playback, String(localized: "Background Playback")),
            ("dubbed", .playback, String(localized: "Audio Language")),
            ("restore defaults", .playback, String(localized: "Reset Playback Settings")),
            ("subtitle language", .subtitles, String(localized: "Backup Language")),
            ("turn off subtitles", .subtitles, String(localized: "Show Subtitles")),
            ("transparency", .subtitleAppearance, String(localized: "Opacity")),
            ("wifi", .downloads, String(localized: "Download over Wi-Fi Only")),
            ("mobile data", .downloads, String(localized: "Download over Wi-Fi Only")),
            ("auto delete", .downloads, String(localized: "Delete Watched Episodes")),
            ("add server", .servers, String(localized: "Manage Servers")),
            ("watchlist", .plugins, "MDBList"),
            ("license", .about, String(localized: "Open Source Licences")),
            ("help", .about, String(localized: "Contact"))
        ]
        for (query, page, title) in expected {
            XCTAssertTrue(SettingsSearchIndex.matches(query).contains { $0.page == page && $0.title == title },
                          "\(query) doesn't find \(title)")
        }
    }

    /// With Live off its page has only the switch, so that's what the words
    /// for a playlist lead to.
    func testPlaylistsAreOnlyFoundWhereThereIsSomethingToAdd() {
        let key = MobileProfilePreferenceKeys.key("vivid.mobile.showLiveTab")
        let before = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(before, forKey: key) }
        for isOn in [true, false] {
            UserDefaults.standard.set(isOn, forKey: key)
            let hits = SettingsSearchIndex.matches("iptv").filter { $0.page == .live }
            XCTAssertEqual(hits.map(\.title), [isOn ? String(localized: "Add Playlist") : LiveSettingsCopy.title])
            // Each hit is one row of a list, so none is there twice.
            let named = SettingsSearchIndex.matches(LiveSettingsCopy.title).map(\.id)
            XCTAssertEqual(Set(named).count, named.count)
        }
    }

    /// "titles" is an extra word for more rows than the list holds, and part
    /// of OpenSubtitles' own name near the end of it.
    func testExtraWordsNeverPushOutASettingFoundByName() {
        XCTAssertTrue(SettingsSearchIndex.matches("titles").contains { $0.title == "OpenSubtitles" })
    }

    /// People search in English whatever language Vivid is in, so a new
    /// translation adds words to the English ones and never replaces them.
    func testEveryTranslationKeepsTheEnglishWords() throws {
        let catalog = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Resources/Localizable.xcstrings")
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: catalog)) as? [String: Any])
        let strings = try XCTUnwrap(root["strings"] as? [String: [String: Any]])
        let terms = strings.filter { ($0.value["comment"] as? String)?.hasPrefix("Settings search terms") == true }
        XCTAssertGreaterThan(terms.count, 40)
        for (key, entry) in terms {
            let localizations = try XCTUnwrap(entry["localizations"] as? [String: [String: Any]], key)
            for (language, localization) in localizations {
                let value = try XCTUnwrap((localization["stringUnit"] as? [String: Any])?["value"] as? String, key)
                let words = Set(value.split(separator: " "))
                for word in key.split(separator: " ") {
                    XCTAssertTrue(words.contains(word), "\(language) lost \"\(word)\" from \"\(key)\"")
                }
            }
        }
    }
}
#endif
