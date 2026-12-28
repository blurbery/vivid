import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Live's channels merge one by one between devices.
@MainActor
final class LiveChannelsSyncTests: XCTestCase {
    /// What it was made from is in its ID, and the order holds IDs too.
    func testAYearOnARemovedChannelLeavesNothing() {
        var document = LiveChannelsDocument()
        let start = Date(timeIntervalSince1970: 1_798_000_000)
        for id in ["one", "two"] {
            document.set(LiveChannel(source: .series(id: id), sourceName: id, seed: 1, anchor: start), now: start)
        }
        document.remove(LiveSource.series(id: "one").channelID, now: start)
        XCTAssertEqual(document.withoutOldRemovals(now: start.addingTimeInterval(300 * 86_400)).channels.count, 2)
        let later = document.withoutOldRemovals(now: start.addingTimeInterval(366 * 86_400))
        XCTAssertEqual(later.order, [LiveSource.series(id: "two").channelID])
        XCTAssertEqual(later.ordered.map(\.sourceName), ["two"])
    }

    func testDamagedDataIsToldFromAnotherVersions() throws {
        var document = LiveChannelsDocument()
        document.set(LiveChannel(source: .series(id: "one"), sourceName: "One", seed: 1, anchor: .now))
        let data = try XCTUnwrap(document.encoded)
        XCTAssertTrue(LiveChannelsSync.isWhole(data))
        XCTAssertTrue(LiveChannelsSync.isWhole(Data(#"{"format":9}"#.utf8)))
        XCTAssertFalse(LiveChannelsSync.isWhole(data.dropLast(20)))
        XCTAssertFalse(LiveChannelsSync.isWhole(Data()))
    }

    private static let name = "defaults|" + LiveChannelsSync.key(server: "server-a", profile: "profile-a")
    private static let start = Date(timeIntervalSince1970: 1_798_000_000)

    private static func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    private static func channel(_ id: String, name: String? = nil, seed: UInt64 = 1) -> LiveChannel {
        LiveChannel(source: .collection(id: id, kind: .regular, libraryID: 1), sourceName: id, options: LiveOptions(name: name), seed: seed, anchor: start)
    }

    private static func document(_ ids: String...) -> LiveChannelsDocument {
        var document = LiveChannelsDocument()
        for (index, id) in ids.enumerated() { document.set(channel(id), now: at(TimeInterval(index))) }
        return document
    }

    /// Both ways round, twice over, and with a third.
    private func merged(_ lhs: LiveChannelsDocument, _ rhs: LiveChannelsDocument, now: Date = at(1000),
                        file: StaticString = #filePath, line: UInt = #line) -> LiveChannelsDocument {
        let result = LiveChannelsDocument.merged(lhs, rhs, now: now)
        XCTAssertEqual(LiveChannelsDocument.merged(rhs, lhs, now: now), result, "Order matters", file: file, line: line)
        XCTAssertEqual(LiveChannelsDocument.merged(result, rhs, now: now), result, "Merging again changes it", file: file, line: line)
        XCTAssertEqual(LiveChannelsDocument.merged(lhs, result, now: now), result, "Merging again changes it", file: file, line: line)
        return result
    }

    private static func names(_ document: LiveChannelsDocument) -> [String] { document.ordered.map(\.sourceName) }

    func testChannelsAddedOnTwoDevicesBothStay() {
        var here = Self.document("a", "b"), there = here
        here.set(Self.channel("c"), now: Self.at(10))
        there.set(Self.channel("d"), now: Self.at(20))
        XCTAssertEqual(Self.names(merged(here, there)), ["a", "b", "d", "c"])
    }

    func testTheLaterEditWinsAndARemovalWinsATie() {
        var here = Self.document("a"), there = here
        here.set(Self.channel("a", name: "Here"), now: Self.at(10))
        there.set(Self.channel("a", name: "There"), now: Self.at(20))
        XCTAssertEqual(merged(here, there).ordered.map(\.name), ["There"])
        var removed = here
        removed.channels["collection.regular.a"] = .init(channel: nil, editedAt: there.channels["collection.regular.a"]!.editedAt)
        XCTAssertEqual(merged(removed, there).ordered, [])
        there.set(Self.channel("a", name: "Back"), now: Self.at(20))
        XCTAssertEqual(merged(removed, there).ordered.map(\.name), ["Back"], "Added again after it was removed")
    }

    func testReorderingAndRemovingMerge() {
        var here = Self.document("a", "b", "c"), there = here
        here.setOrder(["c", "a", "b"].map { "collection.regular.\($0)" }, now: Self.at(10))
        there.remove("collection.regular.a", now: Self.at(5))
        XCTAssertEqual(Self.names(merged(here, there)), ["c", "b"])
    }

    /// A channel whose titles changed moves by itself. That must not undo a
    /// name given on another device, nor bring back an old shuffle.
    func testAMoveAndAnEditBothSurvive() throws {
        let id = "collection.regular.a"
        var here = Self.document("a"), there = here
        var moved = Self.channel("a")
        moved.positions[0] = LivePosition(time: 1_798_000_500, round: 4, after: 77, skips: ["s1": 2], lineup: 9)
        here.move(moved, now: Self.at(50))
        there.set(Self.channel("a", name: "Mine"), now: Self.at(10))
        let both = try XCTUnwrap(merged(here, there).channels[id]?.channel)
        XCTAssertEqual(both.name, "Mine")
        XCTAssertEqual(both.positions, moved.positions)

        there.set(Self.channel("a", name: "Mine", seed: 2), now: Self.at(20))
        let shuffled = try XCTUnwrap(merged(here, there).channels[id]?.channel)
        XCTAssertEqual(shuffled.seed, 2)
        XCTAssertEqual(shuffled.positions, [:], "A place in the old shuffle means nothing in the new one")
    }

    func testAnEditOnADeviceWithASlowClockStillCounts() {
        var document = Self.document("a")
        document.set(Self.channel("a", name: "Later"), now: Self.at(500))
        document.set(Self.channel("a", name: "Latest"), now: Self.at(-500))
        XCTAssertEqual(document.ordered.map(\.name), ["Latest"])
        XCTAssertEqual(merged(document, Self.document("a")).ordered.map(\.name), ["Latest"])
    }

    func testRemovalsAreForgottenAfterAYear() {
        var document = Self.document("a", "b")
        document.remove("collection.regular.a", now: Self.at(100))
        XCTAssertEqual(document.withoutOldRemovals(now: Self.at(300 * 86_400)).channels.count, 2)
        XCTAssertEqual(document.withoutOldRemovals(now: Self.at(366 * 86_400)).channels.count, 1)
    }

    func testMoreThanTenAreAllKept() {
        var here = LiveChannelsDocument(), there = LiveChannelsDocument()
        for index in 0..<7 {
            here.set(Self.channel("h\(index)"), now: Self.at(TimeInterval(index)))
            there.set(Self.channel("t\(index)"), now: Self.at(TimeInterval(index)))
        }
        XCTAssertEqual(merged(here, there).ordered.count, 14)
    }

    // MARK: In the vault

    private func entry(_ document: LiveChannelsDocument, _ seconds: TimeInterval, writer: String) throws -> VividCloudPreference {
        let value = try PropertyListSerialization.data(fromPropertyList: ["value": try XCTUnwrap(document.encoded)], format: .binary, options: 0)
        return VividCloudPreference(value: value, modifiedAt: Self.at(seconds), writer: writer)
    }

    func testTheVaultMergesChannelsNotWholeLists() throws {
        var here = Self.document("a"), there = here
        here.set(Self.channel("b"), now: Self.at(10))
        there.set(Self.channel("c"), now: Self.at(20))
        let left = try entry(here, 10, writer: "here"), right = try entry(there, 20, writer: "there")
        let result = VividCloudPreferencePolicy.merge([Self.name: left], [Self.name: right], now: Self.at(100))
        let other = VividCloudPreferencePolicy.merge([Self.name: right], [Self.name: left], now: Self.at(100))
        XCTAssertEqual(result, other)
        let document = try XCTUnwrap(LiveChannelsSync.document(in: result[Self.name]?.value))
        XCTAssertEqual(Set(Self.names(document)), ["a", "b", "c"])
        XCTAssertEqual(result[Self.name]?.modifiedAt, Self.at(20))
        // What the next capture on either device would read is the same value.
        XCTAssertEqual(result[Self.name]?.value, try entry(document, 0, writer: "").value)
    }

    func testARemovedProfileTakesItsChannels() throws {
        let old = try entry(Self.document("a"), 10, writer: "here")
        let removal = VividCloudPreference(value: nil, modifiedAt: Self.at(20), writer: "there")
        XCTAssertNil(VividCloudPreferencePolicy.merge([Self.name: old], [Self.name: removal])[Self.name]?.value)
    }

    /// Removed on one device, signed in to again and given another channel,
    /// all while a second device was away with the old list.
    func testWhatWentWithAProfileStaysGone() throws {
        let away = Self.document("x", "z")
        var here = LiveChannelsDocument.cleared(at: Self.at(100))
        XCTAssertEqual(merged(away, here).ordered, [])
        // Its clock is behind, and it still counts.
        here.set(Self.channel("y"), now: Self.at(50))
        XCTAssertEqual(Self.names(merged(away, here)), ["y"])
        // The vault has the away device's list as the later one.
        let result = VividCloudPreferencePolicy.merge([Self.name: try entry(away, 500, writer: "away")],
                                                      [Self.name: try entry(here, 200, writer: "here")], now: Self.at(600))
        let list = try XCTUnwrap(LiveChannelsSync.document(in: result[Self.name]?.value))
        XCTAssertEqual(Self.names(list), ["y"])
        // Added on the other device after the profile went, so it stays.
        var later = away
        later.set(Self.channel("w"), now: Self.at(300))
        XCTAssertEqual(Set(Self.names(merged(later, here))), ["w", "y"])
        // And one it had before can be added again.
        here.set(Self.channel("x"), now: Self.at(700))
        XCTAssertEqual(Self.names(merged(away, here)), ["y", "x"])
    }

    /// Removing a profile leaves a list that says when.
    func testRemovingAProfileClearsItsList() throws {
        let keychain = SharedKeychain(service: "live-channels-\(UUID().uuidString)", accessGroup: nil)
        let server = "server-" + UUID().uuidString, key = LiveChannelsSync.key(server: server, profile: "profile-a")
        defer {
            keychain.delete("vivid.cloud.preferences.ledger.v1")
            SharedDefaults.shared.removeObject(forKey: key)
        }
        let account = TVSavedAccount(id: "a", serverID: server, userID: "a", username: "a",
                                     profile: UserProfile(id: "profile-a", name: "viewer", avatarEmoji: nil, hasPin: false, isChild: false,
                                                          isPrimary: true), requiresLogin: false)
        SharedDefaults.shared.set(try XCTUnwrap(Self.document("x").encoded), forKey: key)
        let preferences = VividCloudPreferences(keychain: keychain)
        _ = try preferences.capture(accounts: [account])
        try preferences.removeAccountPreferences(account, deletedAt: Self.at(100))
        let stored = try XCTUnwrap(SharedDefaults.shared.data(forKey: key).flatMap(LiveChannelsDocument.decoded))
        XCTAssertEqual(stored, .cleared(at: Self.at(100)))
        // A capture finds what the vault was given, and nothing to change.
        let entry = try preferences.capture(accounts: [account]).entries["defaults|" + key]
        XCTAssertEqual(LiveChannelsSync.document(in: entry?.value), stored)
    }

    func testAMissingListIsntReadAsCleared() throws {
        let old = try entry(Self.document("a"), 10, writer: "here"), key = String(Self.name.dropFirst("defaults|".count))
        let captured = VividCloudPreferencePolicy.Capture(entries: [Self.name: old], keys: [key])
        let result = VividCloudPreferencePolicy.refreshingEditedDefaults([Self.name: old], captured: captured, keys: [key], writer: "here") { _ in nil }
        XCTAssertEqual(result[Self.name], old)
    }

    /// Channels saved on this device before its first sync join the ones
    /// already in iCloud, and an unchanged list saves the same bytes.
    func testEncodingIsStable() throws {
        let document = Self.document("b", "a", "c")
        XCTAssertEqual(document.encoded, try XCTUnwrap(LiveChannelsDocument.decoded(XCTUnwrap(document.encoded))).encoded)
        XCTAssertTrue(LiveChannelsSync.matches(Self.name))
        XCTAssertFalse(LiveChannelsSync.matches("defaults|tvos.homeSections.v2.server-a.profile-a"))
    }
}
