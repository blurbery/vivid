import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// The choices that follow a profile between its devices: what each series
/// is remembered with, and Hide Episode Spoilers.
@MainActor
final class SyncedChoicesTests: XCTestCase {
    private static let start = Date(timeIntervalSince1970: 1_798_000_000)
    private static func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    private func suite() throws -> UserDefaults {
        let name = "vivid-synced-choices-" + UUID().uuidString
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        return try XCTUnwrap(UserDefaults(suiteName: name))
    }

    /// Both ways round, and again and again.
    private func merged(_ lhs: SyncedChoices, _ rhs: SyncedChoices, tie: SyncedChoices.Tie = SyncedChoices.eitherWay,
                        file: StaticString = #filePath, line: UInt = #line) -> SyncedChoices {
        let result = SyncedChoices.merged(lhs, rhs, tie: tie)
        XCTAssertEqual(SyncedChoices.merged(rhs, lhs, tie: tie), result, "Order matters", file: file, line: line)
        XCTAssertEqual(SyncedChoices.merged(result, rhs, tie: tie), result, "Merging again changes it", file: file, line: line)
        XCTAssertEqual(SyncedChoices.merged(lhs, result, tie: tie), result, "Merging again changes it", file: file, line: line)
        return result
    }

    // MARK: Merging

    func testTheLaterChangeToEachChoiceWins() {
        var here = SyncedChoices(), there = SyncedChoices()
        here.set("ja", group: "a", field: "a", now: Self.at(10))
        here.set(1.5, group: "a", field: "p", now: Self.at(30))
        there.set("ko", group: "a", field: "a", now: Self.at(20))
        there.set(2, group: "a", field: "p", now: Self.at(5))
        there.set("fr", group: "b", field: "a", now: Self.at(5))
        let both = merged(here, there)
        XCTAssertEqual(both.groups["a"]?["a"]?.value, "ko")
        XCTAssertEqual(both.groups["a"]?["p"]?.value, 1.5)
        XCTAssertEqual(both.groups["b"]?["a"]?.value, "fr")
    }

    func testARemovalStaysRemovedAndASlowClockStillCounts() {
        var here = SyncedChoices()
        here.set("ja", group: "a", field: "a", now: Self.at(100))
        let away = here
        here.set(nil, group: "a", field: "a", now: Self.at(50))
        XCTAssertNil(merged(here, away).groups["a"]?["a"]?.value)
        XCTAssertNotNil(merged(here, away).groups["a"]?["a"], "Kept, or the other copy would come back")
        here.set("ko", group: "a", field: "a", now: Self.at(20))
        XCTAssertEqual(merged(here, away).groups["a"]?["a"]?.value, "ko")
    }

    func testWhatWentWithAProfileStaysGone() {
        var away = SyncedChoices()
        away.set("ja", group: "a", field: "a", now: Self.at(100))
        var here = SyncedChoices.cleared(at: Self.at(100))
        XCTAssertTrue(merged(here, away).groups.isEmpty)
        // Signed in to again, on a device whose clock is behind.
        here.set("fr", group: "b", field: "a", now: Self.at(60))
        XCTAssertEqual(Set(merged(here, away).groups.keys), ["b"])
    }

    func testEncodingIsStable() throws {
        var choices = SyncedChoices()
        choices.set("ja", group: "tt/1", field: "a", now: Self.at(1))
        choices.set(2, group: "tt/1", field: "p", now: Self.at(1))
        choices.set(1.25, group: "b", field: "p", now: Self.at(1))
        choices.set(nil, group: "b", field: "a", now: Self.at(1))
        let data = try XCTUnwrap(choices.encoded)
        XCTAssertEqual(SyncedChoices.decoded(data), choices)
        XCTAssertEqual(SyncedChoices.decoded(data)?.encoded, data)
    }

    // MARK: Size

    private func library(_ prefix: String, _ count: Int, from start: TimeInterval) -> SyncedChoices {
        var choices = SyncedChoices()
        for index in 0..<count {
            let subtitles = SeriesTrackPreferences.Choice(audio: "ja", subtitles: Self.subtitles("en"), speed: 1.25).synced
            for (field, value) in subtitles { choices.set(value, group: "\(prefix)\(index)", field: field.rawValue, now: Self.at(start + Double(index))) }
        }
        return choices
    }

    private static func subtitles(_ language: String) -> PlayerViewModel.PrefsSnapshot {
        PlayerViewModel.PrefsSnapshot(
            preferredLanguage: language, additionalPreferredLanguages: [], mode: .always, showForced: false, forcedOnly: false,
            preferAccessibilityTracks: true, disableWhenNoLanguageMatch: true,
            trackSignature: SubtitleTrackSignature(source: "embedded", language: language, codec: "subrip", label: "English (SDH)",
                                                   forced: false, hearingImpaired: true, signsOnly: false))
    }

    func testThousandsOfSeriesKeepTheMostRecent() throws {
        let all = library("s", 3000, from: 0)
        let sent = all.transported()
        let size = try XCTUnwrap(sent.encoded?.count)
        XCTAssertLessThanOrEqual(size, SyncedChoices.sizeLimit)
        XCTAssertGreaterThan(size, SyncedChoices.sizeLimit * 8 / 10)
        let kept = sent.groups.keys.compactMap { Int($0.dropFirst()) }.sorted()
        XCTAssertEqual(kept, Array((3000 - kept.count)..<3000))
        XCTAssertGreaterThan(kept.count, 40)
        XCTAssertEqual(sent.transported(), sent)
    }

    /// Two full devices settle on one list instead of putting back what the
    /// other left out, and neither loses what it had.
    func testTwoFullDevicesAgree() throws {
        let here = library("h", 400, from: 0), there = library("t", 400, from: 0.5)
        var record = SyncedChoicesRecord()
        for choices in [here, there, here] { record.merge(choices, into: Self.name) }
        let settled = record
        for choices in [there, here, there, here] {
            record.merge(choices, into: Self.name)
            XCTAssertEqual(record, settled)
        }
        XCTAssertLessThanOrEqual(try XCTUnwrap(record.choices(Self.name)?.encoded).count, SyncedChoices.sizeLimit)
    }

    /// One device has a long choice that doesn't fit, and the other an older
    /// short one that would. Neither may keep undoing the other.
    func testAChoiceThatDoesntFitDoesntStartATugOfWar() throws {
        var rounds = SeededGenerator()
        for _ in 0..<40 {
            var devices = [SyncedChoices(), SyncedChoices(), SyncedChoices()]
            for index in 0..<400 {
                let text = String(repeating: "x", count: Int.random(in: 1...400, using: &rounds))
                let time = Self.at(Double(Int.random(in: 0...200, using: &rounds)))
                devices[index % 3].set(.string(text), group: "s\(Int.random(in: 0...150, using: &rounds))", field: ["a", "p"][index % 2], now: time)
            }
            var record = SyncedChoicesRecord()
            var changes = 0
            for step in 0..<30 {
                let before = record
                devices[step % 3] = record.merge(devices[step % 3], into: Self.name)
                if before != record { changes = step + 1 }
            }
            XCTAssertLessThan(changes, 12, "It has to settle")
            XCTAssertLessThanOrEqual(try XCTUnwrap(record.choices(Self.name)?.encoded).count, SyncedChoices.sizeLimit)
        }
    }

    /// The removal of an old choice is left out for want of room, and the
    /// device that never heard of it changes something else for that series.
    func testARemovalLeftOutIsntUndoneByAnOlderCopy() throws {
        var here = SyncedChoices()
        here.set("ja", group: "a", field: "a", now: Self.at(1))
        var away = here
        here.set(nil, group: "a", field: "a", now: Self.at(2))
        here = SyncedChoices.merged(here, library("s", 400, from: 10))
        var record = SyncedChoicesRecord()
        record.merge(here, into: Self.name)
        XCTAssertNil(record.choices(Self.name)?.groups["a"])
        away.set(1.5, group: "a", field: "p", now: Self.at(5000))
        record.merge(away, into: Self.name)
        let after = try XCTUnwrap(record.choices(Self.name))
        XCTAssertEqual(after.groups["a"]?.keys.sorted(), ["p"])
        // A choice made now still fits, even on a device whose clock is behind.
        away = SyncedChoices.merged(away, after)
        away.set("ko", group: "b", field: "a", now: Self.at(0))
        record.merge(away, into: Self.name)
        XCTAssertEqual(record.choices(Self.name)?.groups["b"]?["a"]?.value, "ko")
    }

    func testAVeryLongChoiceStaysHere() throws {
        let here = SeriesTrackPreferences(defaults: try suite()), there = SeriesTrackPreferences(defaults: try suite())
        here.update(profile: "one", series: "a", now: Self.at(1)) { $0.audio = String(repeating: "x", count: 30_000) }
        here.update(profile: "one", series: "b", now: Self.at(1)) { $0.audio = "ja" }
        there.update(profile: "one", series: "a", now: Self.at(0)) { $0.audio = "fr" }
        let sent = try XCTUnwrap(here.syncedChoices(for: "one")).transported()
        there.merge(sent, profile: "one")
        here.merge(sent, profile: "one")
        XCTAssertEqual(there.choices(for: "one")["b"]?.audio, "ja")
        XCTAssertEqual(there.choices(for: "one")["a"]?.audio, "fr")
        XCTAssertEqual(here.choices(for: "one")["a"]?.audio?.count, 30_000)
    }

    private static let name = SyncedChoicesRecord.seriesName("profile")

    /// The same order of events every run.
    private struct SeededGenerator: RandomNumberGenerator {
        private var state: UInt64 = 20_261_230
        mutating func next() -> UInt64 {
            state &+= 0x9e37_79b9_7f4a_7c15
            var mixed = state
            mixed = (mixed ^ (mixed >> 30)) &* 0xbf58_476d_1ce4_e5b9
            mixed = (mixed ^ (mixed >> 27)) &* 0x94d0_49bb_1331_11eb
            return mixed ^ (mixed >> 31)
        }
    }

    // MARK: Series

    func testSeriesChoicesCarryAndOnlyWhatChangedElsewhereIsTouched() throws {
        let here = SeriesTrackPreferences(defaults: try suite()), there = SeriesTrackPreferences(defaults: try suite())
        here.update(profile: "one", series: "a", now: Self.at(1)) {
            $0.audio = "ja"
            $0.subtitles = Self.subtitles("en")
            $0.speed = 1.25
        }
        there.update(profile: "uno", series: "b", now: Self.at(2)) { $0.speed = 2 }
        there.merge(try XCTUnwrap(here.syncedChoices(for: "one")), profile: "uno")
        let choice = try XCTUnwrap(there.choices(for: "uno")["a"])
        XCTAssertEqual(choice.audio, "ja")
        XCTAssertEqual(choice.speed, 1.25)
        XCTAssertEqual(choice.subtitles?.preferredLanguage, "en")
        XCTAssertEqual(choice.subtitles?.mode, .always)
        XCTAssertEqual(choice.subtitles?.preferAccessibilityTracks, true)
        XCTAssertEqual(choice.subtitles?.trackSignature, Self.subtitles("en").trackSignature)
        XCTAssertEqual(there.choices(for: "uno")["b"]?.speed, 2)

        // Reset to defaults on the second device reaches the first.
        there.update(profile: "uno", series: "a", now: Self.at(4)) { $0.audio = nil; $0.speed = nil }
        here.merge(try XCTUnwrap(there.syncedChoices(for: "uno")), profile: "one")
        XCTAssertNil(here.choices(for: "one")["a"]?.audio)
        XCTAssertNil(here.choices(for: "one")["a"]?.speed)
        XCTAssertEqual(here.choices(for: "one")["a"]?.subtitles?.mode, .always)
        // And Reset Playback Settings takes every speed with it.
        here.clearSpeeds(profile: "one", now: Self.at(6))
        there.merge(try XCTUnwrap(here.syncedChoices(for: "one")), profile: "uno")
        XCTAssertNil(there.choices(for: "uno")["b"])
    }

    /// Far more speeds than fit in iCloud one by one.
    func testResettingEverySpeedReachesEverySeries() throws {
        let here = SeriesTrackPreferences(defaults: try suite()), there = SeriesTrackPreferences(defaults: try suite())
        for index in 0..<1000 {
            for store in [here, there] {
                store.update(profile: "one", series: "s\(index)", now: Self.at(Double(index))) { $0.speed = 1.5; $0.audio = index == 0 ? "ja" : nil }
            }
        }
        here.clearSpeeds(profile: "one", now: Self.at(2000))
        there.merge(try XCTUnwrap(here.syncedChoices(for: "one")).transported(), profile: "one")
        XCTAssertEqual(there.choices(for: "one").count, 1)
        XCTAssertEqual(there.choices(for: "one")["s0"]?.audio, "ja")
        XCTAssertTrue(here.choices(for: "one").allSatisfy { $0.value.speed == nil })
        // One picked afterwards is kept.
        there.update(profile: "one", series: "s1", now: Self.at(1)) { $0.speed = 2 }
        here.merge(try XCTUnwrap(there.syncedChoices(for: "one")), profile: "one")
        XCTAssertEqual(here.choices(for: "one")["s1"]?.speed, 2)
    }

    /// This device's clock is behind, and it only knows that a newer speed
    /// was left out for want of room.
    func testAResetCoversASpeedLeftOutOfICloud() throws {
        let here = SeriesTrackPreferences(defaults: try suite()), there = SeriesTrackPreferences(defaults: try suite())
        there.update(profile: "one", series: "a", now: Self.at(100)) { $0.speed = 2 }
        here.merge(SyncedChoices(cutoff: .init(changedAt: Int64(Self.at(150).timeIntervalSince1970 * 1000), name: "s|a")), profile: "one")
        here.clearSpeeds(profile: "one", now: Self.at(50))
        there.merge(try XCTUnwrap(here.syncedChoices(for: "one")).transported(), profile: "one")
        XCTAssertNil(there.choices(for: "one")["a"])
    }

    /// The other device's change hasn't arrived yet.
    func testRememberingTheSameChoiceAgainCounts() throws {
        let here = SeriesTrackPreferences(defaults: try suite()), there = SeriesTrackPreferences(defaults: try suite())
        here.update(profile: "one", series: "a", now: Self.at(1)) { $0.audio = "ja" }
        there.merge(try XCTUnwrap(here.syncedChoices(for: "one")), profile: "one")
        there.update(profile: "one", series: "a", now: Self.at(2)) { $0.audio = "fr" }
        here.update(profile: "one", series: "a", chosen: [.audio], now: Self.at(3)) { $0.audio = "ja" }
        there.merge(try XCTUnwrap(here.syncedChoices(for: "one")), profile: "one")
        XCTAssertEqual(there.choices(for: "one")["a"]?.audio, "ja")
    }

    /// What was remembered before the update has no date.
    func testAChoiceFromBeforeSyncJoinsInAndLosesToADatedOne() throws {
        let defaults = try suite()
        defaults.set(Data(#"{"one":{"a":{"audio":"ja"},"b":{"audio":"de"}}}"#.utf8), forKey: "vivid.seriesTracks.v1")
        let store = SeriesTrackPreferences(defaults: defaults)
        XCTAssertEqual(store.syncedChoices(for: "one")?.groups["a"]?["a"], .init(value: "ja", changedAt: SyncedChoices.undated))
        var remote = SyncedChoices()
        remote.set("fr", group: "a", field: "a", now: Self.at(1))
        store.merge(remote, profile: "one")
        XCTAssertEqual(store.choices(for: "one")["a"]?.audio, "fr")
        XCTAssertEqual(store.choices(for: "one")["b"]?.audio, "de")
        XCTAssertEqual(SeriesTrackPreferences(defaults: defaults).choices(for: "one")["a"]?.audio, "fr")
    }

    /// A reload of the episode on screen reads the store again.
    func testAnArrivingChoiceWaitsForTheTitleOnScreen() throws {
        let store = SeriesTrackPreferences(defaults: try suite())
        store.update(profile: "one", series: "a", now: Self.at(1)) { $0.audio = "ja"; $0.speed = 1.5 }
        let player = PlayerViewModel()
        // Closing it records what it would have sent.
        player.testRecorder = PlayerTestRecorder()
        player.seriesTracks = store
        player.seriesProfileID = "one"
        let episode = try detail("episode")
        player.takeSeriesSpeed(for: episode)
        XCTAssertEqual(player.seriesSpeed?.rate, 1.5)

        var remote = SyncedChoices()
        remote.set("fr", group: "a", field: "a", now: Self.at(2))
        remote.set(2, group: "a", field: "p", now: Self.at(2))
        remote.set("fr", group: "b", field: "a", now: Self.at(2))
        store.merge(remote, profile: "one")
        XCTAssertEqual(player.savedTracks(for: episode)?.audio, "ja")
        // A download or another page takes the latest, as with this title in
        // the Picture in Picture window.
        XCTAssertEqual(store.choices(for: "one")["a"]?.audio, "fr")
        player.takeSeriesSpeed(for: episode)
        XCTAssertEqual(player.seriesSpeed?.rate, 1.5)
        XCTAssertEqual(store.choices(for: "one")["b"]?.audio, "fr", "Other series don't wait")

        // A choice made here meanwhile counts, now and later.
        store.update(profile: "one", series: "a", now: Self.at(4)) { $0.audio = "de" }
        XCTAssertEqual(player.savedTracks(for: episode)?.audio, "de")

        player.takeSeriesSpeed(for: try detail("next"))
        XCTAssertEqual(player.seriesSpeed?.rate, 2)
        XCTAssertEqual(store.choices(for: "one")["a"]?.speed, 2)
        XCTAssertEqual(store.choices(for: "one")["a"]?.audio, "de")

        remote.set("ko", group: "a", field: "a", now: Self.at(5))
        store.merge(remote, profile: "one")
        XCTAssertEqual(player.savedTracks(for: try detail("next"))?.audio, "de")
        player.cleanup()
        XCTAssertEqual(store.choices(for: "one")["a"]?.audio, "ko")
    }

    private func detail(_ contentId: String) throws -> WatchDetail {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(WatchDetail.self, from: Data(
            #"{"content_id":"\#(contentId)","type":"episode","title":"Title","series_id":"a"}"#.utf8))
    }

    /// The place of the newest choice left out names a series someone watched.
    func testARemovedProfileLeavesNoSeriesBehind() throws {
        var record = SyncedChoicesRecord()
        let watched = library("watched-", 400, from: 0)
        record.merge(watched, into: Self.name)
        XCTAssertNotNil(record.choices(Self.name)?.cutoff)
        record.apply(["profile": Self.at(5000)])
        // Nor does a device that was away bring it back.
        record.merge(watched.transported(), into: Self.name)
        let left = String(decoding: try JSONEncoder().encode(record), as: UTF8.self)
        XCTAssertFalse(left.contains("watched-"), left)
        XCTAssertNotNil(record.choices(Self.name)?.resetAt)
    }

    // MARK: Going back to an earlier version

    private static let choicesKey = "vivid.seriesTracks.v1"

    /// It reads and writes only the choices, and leaves their dates.
    private func earlierVersion(_ json: String, in defaults: UserDefaults) {
        defaults.set(Data(json.utf8), forKey: Self.choicesKey)
    }

    func testAnEarlierVersionStillReadsTheChoices() throws {
        struct EarlierChoice: Decodable { var audio: String?; var speed: Double? }
        let defaults = try suite()
        SeriesTrackPreferences(defaults: defaults).update(profile: "one", series: "a", now: Self.at(1)) { $0.audio = "ja"; $0.speed = 1.5 }
        let data = try XCTUnwrap(defaults.data(forKey: Self.choicesKey))
        let read = try JSONDecoder().decode([String: [String: EarlierChoice]].self, from: data)
        XCTAssertEqual(read["one"]?["a"]?.audio, "ja")
        XCTAssertEqual(read["one"]?["a"]?.speed, 1.5)
    }

    /// Otherwise this device would play one thing and tell the others another.
    func testWhatWasChosenInAnEarlierVersionIsTheLatestChange() throws {
        let defaults = try suite()
        let before = SeriesTrackPreferences(defaults: defaults)
        before.update(profile: "one", series: "a", now: Self.at(1)) { $0.audio = "ja"; $0.speed = 1.5 }
        before.update(profile: "one", series: "b", now: Self.at(1)) { $0.audio = "ko" }
        let elsewhere = try XCTUnwrap(before.syncedChoices(for: "one"))
        // Back there, before speeds were remembered: another language and one
        // added. Saving them dropped the speed, which nobody chose.
        earlierVersion(#"{"one":{"a":{"audio":"fr"},"b":{"audio":"ko"},"c":{"audio":"de"}}}"#, in: defaults)

        let after = SeriesTrackPreferences(defaults: defaults, now: Self.at(100))
        after.merge(elsewhere, profile: "one")
        XCTAssertEqual(after.choices(for: "one").mapValues(\.audio), ["a": "fr", "b": "ko", "c": "de"])
        XCTAssertEqual(after.choices(for: "one")["a"]?.speed, 1.5)
        let other = SeriesTrackPreferences(defaults: try suite())
        other.merge(elsewhere, profile: "one")
        other.merge(try XCTUnwrap(after.syncedChoices(for: "one")), profile: "one")
        XCTAssertEqual(other.choices(for: "one").mapValues(\.audio), ["a": "fr", "b": "ko", "c": "de"])
        XCTAssertEqual(other.choices(for: "one")["a"]?.speed, 1.5, "or every speed would go on every device")
        XCTAssertEqual(SeriesTrackPreferences(defaults: defaults).choices(for: "one")["a"]?.speed, 1.5)
        // Saved, so the next launch doesn't date them again.
        let next = SeriesTrackPreferences(defaults: defaults, now: Self.at(200))
        XCTAssertEqual(next.syncedChoices(for: "one"), after.syncedChoices(for: "one"))
    }

    /// The speed another series still has shows that version knew of speeds.
    func testASpeedForgottenInAVersionThatKeepsThemIsForgotten() throws {
        let defaults = try suite()
        let store = SeriesTrackPreferences(defaults: defaults)
        store.update(profile: "one", series: "a", now: Self.at(1)) { $0.speed = 1.5 }
        store.update(profile: "one", series: "b", now: Self.at(1)) { $0.speed = 2 }
        earlierVersion(#"{"one":{"b":{"speed":2}}}"#, in: defaults)
        let after = SeriesTrackPreferences(defaults: defaults, now: Self.at(100))
        XCTAssertEqual(after.choices(for: "one").mapValues(\.speed), ["b": 2])
        let removed = try XCTUnwrap(after.syncedChoices(for: "one")?.groups["a"]?["p"])
        XCTAssertNil(removed.value)
    }

    /// The profile was removed there, or its settings didn't load. Neither is
    /// a reason to forget every choice on the other devices.
    func testNothingIsForgottenElsewhereWhenEveryChoiceIsGone() throws {
        let defaults = try suite()
        let before = SeriesTrackPreferences(defaults: defaults)
        before.update(profile: "one", series: "a", now: Self.at(1)) { $0.audio = "ja" }
        let elsewhere = try XCTUnwrap(before.syncedChoices(for: "one"))
        earlierVersion("{}", in: defaults)
        let after = SeriesTrackPreferences(defaults: defaults, now: Self.at(100))
        XCTAssertNil(after.syncedChoices(for: "one"))
        after.merge(elsewhere, profile: "one")
        XCTAssertEqual(after.choices(for: "one")["a"]?.audio, "ja")
    }

    /// The last choice forgotten here isn't taken for the case above.
    func testARemovalOutlivesARelaunch() throws {
        let defaults = try suite()
        let store = SeriesTrackPreferences(defaults: defaults)
        store.update(profile: "one", series: "a", now: Self.at(1)) { $0.audio = "ja" }
        let elsewhere = try XCTUnwrap(store.syncedChoices(for: "one"))
        store.update(profile: "one", series: "a", now: Self.at(2)) { $0.audio = nil }
        let next = SeriesTrackPreferences(defaults: defaults, now: Self.at(3))
        next.merge(elsewhere, profile: "one")
        XCTAssertNil(next.choices(for: "one")["a"])
    }

    /// Sent by a later version in a form this one can't read.
    func testAChoiceOnlyALaterVersionReadsIsntTakenForAChange() throws {
        let defaults = try suite()
        let store = SeriesTrackPreferences(defaults: defaults)
        store.update(profile: "one", series: "a", now: Self.at(1)) { $0.audio = "ja" }
        var later = SyncedChoices()
        later.set(.object(["new": .int(1)]), group: "a", field: "a", now: Self.at(2))
        store.merge(later, profile: "one")
        XCTAssertEqual(store.choices(for: "one")["a"]?.audio, "ja")
        let next = SeriesTrackPreferences(defaults: defaults, now: Self.at(3))
        XCTAssertEqual(next.syncedChoices(for: "one")?.groups["a"]?["a"]?.value, .object(["new": .int(1)]))
    }
}
