import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// The Emby and Jellyfin watchlist Vivid keeps itself, and its sync through
/// the iCloud vault.
final class ProviderWatchlistSyncTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite = ""
    private let prefix = "vivid.emby.emby:server.user"
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() {
        suite = "watchlist-tests-" + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    private func ms(_ offset: TimeInterval) -> Int64 {
        ProviderWatchlistPolicy.milliseconds(now.addingTimeInterval(offset))
    }

    // MARK: Merge

    func testChangesToDifferentItemsOnTwoDevicesAllSurvive() {
        let phone: ProviderWatchlistDocument = ["a": ms(0), "b": ms(10)]
        let tv: ProviderWatchlistDocument = ["a": -ms(20), "c": ms(5)]
        let merged = ProviderWatchlistPolicy.merge(phone, tv)
        XCTAssertEqual(merged, ["a": -ms(20), "b": ms(10), "c": ms(5)])
        XCTAssertEqual(ProviderWatchlistPolicy.merge(tv, phone), merged)
    }

    func testTheLaterChangeToOneItemWinsAndARemovalWinsATie() {
        XCTAssertEqual(ProviderWatchlistPolicy.merge(["a": -ms(5)], ["a": ms(9)]), ["a": ms(9)])
        XCTAssertEqual(ProviderWatchlistPolicy.merge(["a": ms(5)], ["a": -ms(9)]), ["a": -ms(9)])
        XCTAssertEqual(ProviderWatchlistPolicy.merge(["a": ms(5)], ["a": -ms(5)]), ["a": -ms(5)])
        XCTAssertEqual(ProviderWatchlistPolicy.merge(["a": -ms(5)], ["a": ms(5)]), ["a": -ms(5)])
    }

    func testAnOlderCopyOfTheListCannotBringBackARemovedItem() {
        // A device updating from a version without dated changes.
        defaults.set(["a", "b"], forKey: ProviderWatchlistStore.listKey(prefix))
        let applied = ProviderWatchlistStore.apply(["a": -ms(-3600)], prefix: prefix, now: now, defaults: defaults)
        XCTAssertTrue(applied.listChanged)
        XCTAssertEqual(ProviderWatchlistStore.ids(prefix: prefix, defaults: defaults), ["b"])
        XCTAssertEqual(applied.document["b"], ProviderWatchlistPolicy.undated)
        XCTAssertEqual(applied.document["a"], -ms(-3600))
    }

    func testAMissingItemIsNeverReadAsARemoval() {
        defaults.set(["a", "b"], forKey: ProviderWatchlistStore.listKey(prefix))
        let applied = ProviderWatchlistStore.apply(["c": ms(0)], prefix: prefix, now: now, defaults: defaults)
        XCTAssertEqual(ProviderWatchlistStore.ids(prefix: prefix, defaults: defaults), ["a", "b", "c"])
        XCTAssertTrue(applied.listChanged)
        let again = ProviderWatchlistStore.apply(applied.document, prefix: prefix, now: now, defaults: defaults)
        XCTAssertFalse(again.listChanged)
        XCTAssertEqual(again.document, applied.document)
    }

    // MARK: Local changes

    func testEveryAddAndRemovalIsDatedAndRepeatsChangeNothing() {
        ProviderWatchlistStore.set("a", present: true, prefix: prefix, now: now, defaults: defaults)
        let first = ProviderWatchlistStore.document(prefix: prefix, now: now, defaults: defaults)
        XCTAssertEqual(first, ["a": ms(0)])
        ProviderWatchlistStore.set("a", present: true, prefix: prefix, now: now.addingTimeInterval(60), defaults: defaults)
        XCTAssertEqual(ProviderWatchlistStore.document(prefix: prefix, now: now, defaults: defaults), first)
        ProviderWatchlistStore.set("a", present: false, prefix: prefix, now: now.addingTimeInterval(120), defaults: defaults)
        XCTAssertEqual(ProviderWatchlistStore.ids(prefix: prefix, defaults: defaults), [])
        XCTAssertEqual(ProviderWatchlistStore.document(prefix: prefix, now: now, defaults: defaults), ["a": -ms(120)])
        // Removing a title that isn't on the list records nothing.
        ProviderWatchlistStore.set("z", present: false, prefix: prefix, now: now, defaults: defaults)
        XCTAssertNil(ProviderWatchlistStore.document(prefix: prefix, now: now, defaults: defaults)?["z"])
    }

    func testALocalChangeBeatsTheRecordItReplacesEvenWithASlowClock() {
        _ = ProviderWatchlistStore.apply(["a": -ms(600)], prefix: prefix, now: now, defaults: defaults)
        // This device's clock is behind the one that removed the title.
        ProviderWatchlistStore.set("a", present: true, prefix: prefix, now: now, defaults: defaults)
        let document = ProviderWatchlistStore.document(prefix: prefix, now: now, defaults: defaults)
        XCTAssertEqual(document?["a"], ms(600) + 1)
        XCTAssertEqual(ProviderWatchlistPolicy.merge(document ?? [:], ["a": -ms(600)])["a"], ms(600) + 1)
    }

    func testADeviceWithNoWatchlistSendsNothing() {
        XCTAssertNil(ProviderWatchlistStore.document(prefix: prefix, now: now, defaults: defaults))
        XCTAssertFalse(ProviderWatchlistStore.exists(prefix: prefix, defaults: defaults))
    }

    func testRemovingAProfileClearsItsWatchlist() {
        ProviderWatchlistStore.set("a", present: true, prefix: prefix, now: now, defaults: defaults)
        ProviderWatchlistStore.remove(prefix: prefix, defaults: defaults)
        XCTAssertFalse(ProviderWatchlistStore.exists(prefix: prefix, defaults: defaults))
        XCTAssertEqual(ProviderWatchlistStore.ids(prefix: prefix, defaults: defaults), [])
    }

    // MARK: Size limits

    func testOldAndSurplusRemovalsAreDroppedButItemsAreKept() {
        var document: ProviderWatchlistDocument = ["old": -ms(-400 * 24 * 3600), "recent": -ms(-60)]
        for index in 0..<600 { document["item\(index)"] = ms(TimeInterval(index)) }
        for index in 0..<600 { document["gone\(index)"] = -ms(TimeInterval(-3600 - index)) }
        let pruned = ProviderWatchlistPolicy.pruned(document, now: now)
        XCTAssertNil(pruned["old"])
        XCTAssertNotNil(pruned["recent"])
        XCTAssertEqual(pruned.values.filter { $0 > 0 }.count, 600)
        XCTAssertEqual(pruned.values.filter { $0 < 0 }.count, ProviderWatchlistPolicy.removalLimit)
        // The oldest removals go first.
        XCTAssertNil(pruned["gone599"])

        let sent = ProviderWatchlistPolicy.transported(document, now: now)
        XCTAssertEqual(sent.values.filter { $0 > 0 }.count, ProviderWatchlistPolicy.itemLimit)
        XCTAssertNotNil(sent["item599"])
        XCTAssertNil(sent["item0"])
    }

    /// Jellyfin's IDs are 32 characters, the longest Vivid stores. The vault
    /// keeps each entry's value as Base64, which is what counts.
    func testAFullWatchlistStaysSmallInTheVault() {
        var document: ProviderWatchlistDocument = [:]
        for index in 0..<1000 {
            let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            document[id] = index.isMultiple(of: 2) ? ms(TimeInterval(index)) : -ms(TimeInterval(-index))
        }
        let sent = ProviderWatchlistPolicy.transported(document, now: now)
        XCTAssertEqual(sent.count, ProviderWatchlistPolicy.itemLimit + ProviderWatchlistPolicy.removalLimit)
        let stored = ProviderWatchlistPolicy.encoded(sent).base64EncodedString()
        XCTAssertLessThan(stored.utf8.count, 48 * 1024)
    }

    func testDamagedTimesAreDroppedWhenRead() throws {
        let data = Data(#"{"a":0,"b":-9223372036854775808,"c":9223372036854775807,"d":1800000000000,"e":-1800000000000}"#.utf8)
        XCTAssertEqual(ProviderWatchlistPolicy.decoded(data), ["d": 1_800_000_000_000, "e": -1_800_000_000_000])
        XCTAssertNil(ProviderWatchlistPolicy.decoded(Data("[]".utf8)))
    }

    func testRemovalsAreTheItemsLastTakenOff() {
        XCTAssertEqual(ProviderWatchlistPolicy.removals(["a": ms(10), "b": -ms(40), "c": ProviderWatchlistPolicy.undated]), ["b"])
        XCTAssertTrue(ProviderWatchlistPolicy.removals([:]).isEmpty)
    }

    func testAListIsDatedByItsLatestChange() {
        XCTAssertNil(ProviderWatchlistPolicy.lastChange([:]))
        XCTAssertNil(ProviderWatchlistPolicy.lastChange(["a": ProviderWatchlistPolicy.undated]))
        XCTAssertEqual(ProviderWatchlistPolicy.lastChange(["a": ms(10), "b": -ms(40), "c": ProviderWatchlistPolicy.undated]),
                       Date(timeIntervalSince1970: TimeInterval(ms(40)) / 1000))
    }

    /// The vault must name each watchlist exactly as the provider stores
    /// it: by the server's own user ID, which a saved profile keeps as its
    /// profile ID. The saved account's `userID` is a number made from it.
    @MainActor func testVaultNamesUseTheProvidersOwnStoragePrefix() {
        func account(_ server: String, user: String) -> TVSavedAccount {
            TVSavedAccount(id: UUID().uuidString, serverID: server, userID: "12345", username: "viewer",
                           profile: UserProfile(id: user, name: "Viewer", avatarEmoji: nil, hasPin: false, isChild: false),
                           requiresLogin: false)
        }
        let names = VividCloudPreferences.watchlistPrefixes(accounts: [
            account("emby:one", user: "native-emby-user"),
            account("jellyfin:two", user: "jellyfin-test-user"),
            account("silo-server", user: "silo-profile"),
            TVSavedAccount(id: "x", serverID: "emby:one", userID: "1", username: "viewer", profile: nil, requiresLogin: true),
        ])
        XCTAssertEqual(Set(names.values), [
            "vivid.emby.emby:one.native-emby-user",
            "vivid.jellyfin.jellyfin:two.jellyfin-test-user",
        ])
        for (name, prefix) in names { XCTAssertEqual(name, ProviderWatchlistStore.vaultName(prefix: prefix)) }
    }

    func testAnItemLeftOutOfTheVaultStaysOnItsDevice() {
        var ids: [String] = []
        for index in 0..<520 {
            let id = "item\(index)"
            ids.append(id)
            ProviderWatchlistStore.set(id, present: true, prefix: prefix,
                                       now: now.addingTimeInterval(TimeInterval(index)), defaults: defaults)
        }
        let document = ProviderWatchlistStore.document(prefix: prefix, now: now, defaults: defaults) ?? [:]
        let sent = ProviderWatchlistPolicy.transported(document, now: now)
        XCTAssertEqual(sent.count, ProviderWatchlistPolicy.itemLimit)
        let applied = ProviderWatchlistStore.apply(sent, prefix: prefix, now: now, defaults: defaults)
        XCTAssertFalse(applied.listChanged)
        XCTAssertEqual(ProviderWatchlistStore.ids(prefix: prefix, defaults: defaults), ids)
    }

    // MARK: Vault entries

    private func entry(_ document: ProviderWatchlistDocument?, at offset: TimeInterval, writer: String) -> VividCloudPreference {
        VividCloudPreference(value: document.map(ProviderWatchlistPolicy.encoded),
                             modifiedAt: now.addingTimeInterval(offset), writer: writer)
    }

    func testVaultMergesWatchlistsItemByItemInEitherDirection() {
        let name = ProviderWatchlistStore.vaultName(prefix: prefix)
        let phone = [name: entry(["a": ms(0), "b": -ms(30)], at: 30, writer: "phone")]
        let tv = [name: entry(["b": ms(10), "c": ms(20)], at: 20, writer: "tv")]
        let one = VividCloudPreferencePolicy.merge(phone, tv, now: now)
        let two = VividCloudPreferencePolicy.merge(tv, phone, now: now)
        XCTAssertEqual(one, two)
        XCTAssertEqual(one[name]?.value.flatMap(ProviderWatchlistPolicy.decoded),
                       ["a": ms(0), "b": -ms(30), "c": ms(20)])
        // Merging the result again changes nothing, so devices settle.
        XCTAssertEqual(VividCloudPreferencePolicy.merge(one, tv, now: now), one)
        XCTAssertEqual(VividCloudPreferencePolicy.merge(one, phone, now: now), one)
    }

    func testOtherVaultEntriesStillTakeTheNewerValueWhole() {
        let older = VividCloudPreference(value: Data("a".utf8), modifiedAt: now, writer: "a")
        let newer = VividCloudPreference(value: Data("b".utf8), modifiedAt: now.addingTimeInterval(1), writer: "b")
        XCTAssertEqual(VividCloudPreferencePolicy.merge(["setting|x": older], ["setting|x": newer])["setting|x"], newer)
        XCTAssertEqual(VividCloudPreferencePolicy.merge(["setting|x": newer], ["setting|x": older])["setting|x"], newer)
    }

    func testARemovedProfilesWatchlistWinsOrLosesWholeByDate() {
        let name = ProviderWatchlistStore.vaultName(prefix: prefix)
        let list = entry(["a": ms(0)], at: 0, writer: "phone")
        let removedLater = entry(nil, at: 60, writer: "tv")
        let removedEarlier = entry(nil, at: -60, writer: "tv")
        XCTAssertEqual(VividCloudPreferencePolicy.merge([name: list], [name: removedLater])[name], removedLater)
        XCTAssertEqual(VividCloudPreferencePolicy.merge([name: removedLater], [name: list])[name], removedLater)
        XCTAssertEqual(VividCloudPreferencePolicy.merge([name: list], [name: removedEarlier])[name], list)
    }

    func testWatchlistsBelongToEmbyAndJellyfinUsersOnly() {
        XCTAssertEqual(ProviderWatchlistStore.storagePrefix(provider: .emby, serverID: "emby:s", userID: "u"), "vivid.emby.emby:s.u")
        XCTAssertEqual(ProviderWatchlistStore.storagePrefix(provider: .jellyfin, serverID: "jellyfin:s", userID: "u"), "vivid.jellyfin.jellyfin:s.u")
        XCTAssertNil(ProviderWatchlistStore.storagePrefix(provider: .silo, serverID: "s", userID: "u"))
        XCTAssertNil(ProviderWatchlistStore.storagePrefix(provider: .emby, serverID: "emby:s", userID: ""))
        // Two users of one server, and one user on two servers, never share a list.
        let names = Set([("emby:s", "u"), ("emby:s", "v"), ("emby:t", "u")].compactMap {
            ProviderWatchlistStore.storagePrefix(provider: .emby, serverID: $0.0, userID: $0.1)
                .map(ProviderWatchlistStore.vaultName)
        })
        XCTAssertEqual(names.count, 3)
        XCTAssertTrue(names.allSatisfy { $0.hasPrefix(ProviderWatchlistStore.vaultPrefix) })
    }

    // MARK: MDBList and Simkl

    /// A title removed on another device arrives through the vault as a
    /// local removal. MDBList and Simkl must read that as a removal to pass
    /// on, never as a title to add back.
    func testARemovalFromAnotherDeviceIsPassedOnAndNotUndone() {
        ProviderWatchlistStore.set("a", present: true, prefix: prefix, now: now, defaults: defaults)
        _ = ProviderWatchlistStore.apply(["a": -ms(60)], prefix: prefix, now: now, defaults: defaults)
        let local = ProviderWatchlistStore.ids(prefix: prefix, defaults: defaults).contains("a")
        XCTAssertFalse(local)
        XCTAssertFalse(MDBListWatchlistPolicy.desired(local: local, remote: true, previousLocal: true, previousRemote: true))
        // Once the other device has already told MDBList, nothing is left to write.
        XCTAssertFalse(MDBListWatchlistPolicy.desired(local: local, remote: false, previousLocal: true, previousRemote: true))
        XCTAssertEqual(SimklWatchlistPolicy.action(local: local, remote: nil, mapped: true,
                                                   previousLocal: true, previousRemote: false), .none)
    }

    /// A title MDBList or Simkl removed is removed here through the same
    /// dated route, so the vault carries the removal and no device's older
    /// copy brings the title back.
    func testARemovalMadeBySyncIsDatedAndBeatsAnotherDevicesOlderAdd() {
        ProviderWatchlistStore.set("a", present: true, prefix: prefix, now: now, defaults: defaults)
        XCTAssertFalse(MDBListWatchlistPolicy.desired(local: true, remote: false, previousLocal: true, previousRemote: true))
        ProviderWatchlistStore.set("a", present: false, prefix: prefix, now: now.addingTimeInterval(30), defaults: defaults)
        let otherDevice: ProviderWatchlistDocument = ["a": ms(0)]
        let applied = ProviderWatchlistStore.apply(otherDevice, prefix: prefix, now: now, defaults: defaults)
        XCTAssertFalse(applied.listChanged)
        XCTAssertEqual(applied.document["a"], -ms(30))
        XCTAssertEqual(ProviderWatchlistPolicy.merge(otherDevice, applied.document)["a"], -ms(30))
    }

    /// A title another device added is already on MDBList once that device
    /// has synced, so this device has nothing to send.
    func testAnAddFromAnotherDeviceNeedsNoSecondRemoteWrite() {
        _ = ProviderWatchlistStore.apply(["a": ms(0)], prefix: prefix, now: now, defaults: defaults)
        let local = ProviderWatchlistStore.ids(prefix: prefix, defaults: defaults).contains("a")
        XCTAssertTrue(local)
        XCTAssertTrue(MDBListWatchlistPolicy.desired(local: local, remote: true, previousLocal: nil, previousRemote: nil))
    }
}
