import Security
import Synchronization
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Saved Home rows with rules (a runtime limit, days since added, a minimum
/// TMDb score), and the older versions of Vivid that share their layout
/// through iCloud. Those decode the layout as one value and write it back
/// without fields they don't know, so they must never be given such a row.
@MainActor
final class HomeRowRulesTests: XCTestCase {
    nonisolated private static let key = "tvos.homeSections.v2.server.profile"
    nonisolated private static let rulesKey = "tvos.homeSectionsRules.v1.server.profile"
    nonisolated private static let layoutName = "defaults|" + key
    nonisolated private static let rulesName = "defaults|" + rulesKey

    // MARK: - Mixed versions

    /// Written by the version before the rules. Loading it, and changing an
    /// ordinary row, must leave exactly the keys that version writes.
    func testALayoutFromBeforeTheRulesKeepsItsFormat() throws {
        let device = try Device()
        device.layout = Data(Self.earlierLayout.utf8)
        let store = device.store()
        XCTAssertEqual(store.orderedSectionIds, ["b", "smart:plain", "a"])
        XCTAssertEqual(store.hiddenSectionIds, ["a"])
        let row = try XCTUnwrap(store.smartRows.first)
        XCTAssertFalse(row.filters.hasHomeRules)
        XCTAssertEqual(row.filters.genres, ["Horror"])
        store.enforceVisibleRowLimit(in: Device.server, provider: .emby)
        XCTAssertEqual(device.layout, Data(Self.earlierLayout.utf8), "Nothing changed, so nothing is written")

        var renamed = row
        renamed.name = "Scary"
        XCTAssertNil(store.saveSmartRow(renamed, expectedKey: Self.key, original: row, revision: store.smartRevision(row.id)))
        let before = try Self.json(Data(Self.earlierLayout.utf8)), after = try Self.json(XCTUnwrap(device.layout))
        XCTAssertEqual(Set(after.keys), Set(before.keys))
        let old = try XCTUnwrap((before["smartRows"] as? [[String: Any]])?.first)
        let new = try XCTUnwrap((after["smartRows"] as? [[String: Any]])?.first)
        XCTAssertEqual(new["name"] as? String, "Scary")
        XCTAssertEqual(new["filters"] as? NSDictionary, old["filters"] as? NSDictionary)
        XCTAssertNil(device.rules, "No row has a rule, so the second list is never made")
    }

    /// Why the rows are kept apart: the same row inside the layout comes back
    /// from an older version as the whole library.
    func testAnOlderVersionWouldWidenARuleRowInsideTheLayout() throws {
        let row = Self.row("smart:rule", score: 7)
        let layout = try Self.sorted(EarlierVersion.Layout(
            sync: nil, smartRows: [EarlierVersion.Row(Self.row("smart:rule"))], orderedSectionIds: ["smart:rule"],
            hiddenSectionIds: [], combineEmbyNextUp: false, combineJellyfinNextUp: false, combineSiloNextUp: false,
            seenSectionIds: []))
        var json = try Self.json(layout)
        json["smartRows"] = [try Self.json(JSONEncoder().encode(row))]
        let returned = try EarlierVersion.edit(JSONSerialization.data(withJSONObject: json)) { _ in }
        XCTAssertFalse(String(decoding: returned, as: UTF8.self).contains("minimumScore"))
    }

    func testAnOlderVersionNeitherSeesNorChangesARuleRow() throws {
        let device = try Device()
        let store = device.store()
        store.enforceVisibleRowLimit(in: Device.server, provider: .emby)
        let plain = Self.row("smart:plain"), rule = Self.row("smart:rule", score: 7)
        XCTAssertNil(store.saveSmartRow(plain, expectedKey: Self.key))
        XCTAssertNil(store.saveSmartRow(rule, expectedKey: Self.key))
        store.setOrder(["a", rule.id, "b", plain.id])
        let layout = String(decoding: try XCTUnwrap(device.layout), as: UTF8.self)
        XCTAssertFalse(layout.contains(rule.id))
        XCTAssertFalse(layout.contains("minimumScore"))
        let kept = try XCTUnwrap(device.rules)

        // It reorders, hides and renames what it can see, then writes back.
        device.layout = try EarlierVersion.edit(XCTUnwrap(device.layout)) { layout in
            XCTAssertEqual(layout.smartRows?.map(\.id), [plain.id])
            XCTAssertEqual(layout.orderedSectionIds, ["a", "b", plain.id])
            layout.orderedSectionIds = [plain.id, "b", "a"]
            layout.hiddenSectionIds = ["b"]
            layout.smartRows?[0].name = "Renamed"
        }
        XCTAssertEqual(device.rules, kept)

        let reopened = device.store()
        XCTAssertEqual(reopened.orderedSectionIds, [plain.id, "b", "a", rule.id], "It still follows the row it followed")
        XCTAssertEqual(reopened.smartRows.first { $0.id == rule.id }, rule)
        XCTAssertEqual(reopened.smartRows.first { $0.id == plain.id }?.name, "Renamed")
        XCTAssertEqual(reopened.hiddenSectionIds, ["b"])
        XCTAssertTrue(reopened.isVisible(rule.id))

        // The running store picks the same change up before its next edit.
        XCTAssertTrue(store.removeSmartRow(rule, expectedKey: Self.key, revision: store.smartRevision(rule.id)))
        XCTAssertEqual(store.orderedSectionIds, [plain.id, "b", "a"])
        XCTAssertEqual(device.store().smartRows.map(\.id), [plain.id])
    }

    func testAHiddenRuleRowStaysHiddenWhileAnOlderVersionEdits() throws {
        let device = try Device()
        let store = device.store()
        store.enforceVisibleRowLimit(in: Device.server, provider: .emby)
        let rule = Self.row("smart:rule", score: 7)
        XCTAssertNil(store.saveSmartRow(rule, expectedKey: Self.key))
        store.setVisible(false, sectionId: rule.id)
        XCTAssertFalse(String(decoding: try XCTUnwrap(device.layout), as: UTF8.self).contains(rule.id))
        device.layout = try EarlierVersion.edit(XCTUnwrap(device.layout)) { $0.hiddenSectionIds = ["a"] }
        let reopened = device.store()
        XCTAssertEqual(reopened.hiddenSectionIds, ["a", rule.id])
        reopened.enforceVisibleRowLimit(in: Device.server, provider: .emby)
        XCTAssertFalse(reopened.isVisible(rule.id))
        reopened.setVisible(true, sectionId: rule.id)
        XCTAssertTrue(device.store().isVisible(rule.id))
    }

    /// An older version counts only the rows it can see, so it can show a
    /// twelfth beside a row with rules. That row must not be switched off.
    func testARowAnOlderVersionTurnedOnStaysOnWhenHomeIsFull() throws {
        let device = try Device()
        let limit = HomeSectionPreferences.maximumVisibleRows
        let server = (1...limit).map { id in
            ResolvedSection(id: "s-\(id)", sectionType: "latest", title: "", featured: false, itemLimit: nil,
                            totalCount: 0, isCustom: false, customized: false, items: [])
        }
        let last = "s-\(limit)"
        let rule = Self.row("smart:rule", score: 7)
        let store = device.store()
        store.enforceVisibleRowLimit(in: server, provider: .emby)
        store.setVisible(false, sectionId: last)
        XCTAssertNil(store.saveSmartRow(rule, expectedKey: Self.key))
        store.setOrder([rule.id] + server.map(\.id))
        XCTAssertEqual(store.visibleRowCount, limit)

        device.layout = try EarlierVersion.edit(XCTUnwrap(device.layout)) { $0.hiddenSectionIds = [] }
        let reopened = device.store()
        reopened.enforceVisibleRowLimit(in: server, provider: .emby)
        XCTAssertEqual(reopened.hiddenSectionIds, [rule.id])
        XCTAssertEqual(try EarlierVersion.decode(XCTUnwrap(device.layout)).hiddenSectionIds, [])
        XCTAssertEqual(device.store().smartRows, [rule], "Hidden, not removed")

        // A row the server adds still gives way to the ones already showing.
        reopened.setVisible(false, sectionId: last)
        reopened.setVisible(true, sectionId: rule.id)
        let added = ResolvedSection(id: "s-new", sectionType: "latest", title: "", featured: false, itemLimit: nil,
                                    totalCount: 0, isCustom: false, customized: false, items: [])
        reopened.enforceVisibleRowLimit(in: server + [added], provider: .emby)
        XCTAssertEqual(reopened.hiddenSectionIds, [last, added.id])
    }

    /// A device that never arranged Home lists no order at all, and its
    /// layout can win over the one the row was placed in.
    func testARuleRowKeepsItsPlaceWhenTheLayoutListsNoOrder() {
        func placed(_ saved: [String], _ order: [String]) -> [String] {
            HomeSectionPreferences.placing(["r1", "r2"], savedIn: saved, into: order)
        }
        XCTAssertEqual(placed(["a", "r1", "r2", "b"], ["b", "a"]), ["b", "a", "r1", "r2"])
        XCTAssertEqual(placed(["r1", "a", "r2"], ["a", "b"]), ["r1", "a", "r2", "b"])
        XCTAssertEqual(placed(["a", "gone", "r1", "b"], ["a", "b"]), ["a", "r1", "b"])
        XCTAssertEqual(placed(["a", "b", "r1"], []), ["a", "b", "r1"])
        let whole = ["a", "r1", "b", "r2"]
        XCTAssertEqual(placed(whole, placed(whole, ["a", "b"])), whole)
    }

    func testAListThisVersionCannotReadIsLeftAlone() throws {
        for unreadable in [
            Data("not a layout".utf8),
            // A later rule, which this version would drop.
            try Self.sorted(EarlierVersion.Layout(
                sync: nil, smartRows: [EarlierVersion.Row(Self.row("smart:later"))], orderedSectionIds: ["smart:later"],
                hiddenSectionIds: [], combineEmbyNextUp: false, combineJellyfinNextUp: false, combineSiloNextUp: false,
                seenSectionIds: [])),
        ] {
            let device = try Device()
            device.rules = unreadable
            let store = device.store()
            store.enforceVisibleRowLimit(in: Device.server, provider: .emby)
            XCTAssertTrue(store.smartRows.isEmpty)
            XCTAssertNotNil(store.saveSmartRow(Self.row("smart:rule", score: 7), expectedKey: Self.key))
            XCTAssertNil(store.saveSmartRow(Self.row("smart:plain"), expectedKey: Self.key))
            store.setOrder(["b", "a"])
            XCTAssertEqual(device.rules, unreadable)
        }
    }

    // MARK: - Gaining and losing a rule

    func testARowKeepsItsPlaceAndVisibilityWhenItGainsAndLosesARule() throws {
        let device = try Device()
        let store = device.store()
        store.enforceVisibleRowLimit(in: Device.server, provider: .emby)
        let plain = Self.row("smart:row")
        XCTAssertNil(store.saveSmartRow(plain, expectedKey: Self.key))
        store.setOrder(["a", plain.id, "b"])
        store.setVisible(false, sectionId: plain.id)
        let stale = try XCTUnwrap(device.layout)

        var edited = plain
        edited.filters.minimumScore = 7
        XCTAssertNil(store.saveSmartRow(edited, expectedKey: Self.key, original: plain, revision: store.smartRevision(plain.id)))
        var reopened = device.store()
        let rule = try XCTUnwrap(reopened.smartRows.first)
        XCTAssertEqual(reopened.smartRows.count, 1)
        XCTAssertEqual(rule.filters.minimumScore, 7)
        XCTAssertNotEqual(rule.id, plain.id)
        XCTAssertEqual(store.screenID(rule.id), plain.id, "The open editor still knows its row")
        XCTAssertEqual(reopened.orderedSectionIds, ["a", rule.id, "b"])
        XCTAssertEqual(reopened.hiddenSectionIds, [rule.id])
        XCTAssertNil(try EarlierVersion.decode(XCTUnwrap(device.layout)).smartRows)

        // An older version still holding the row can't bring it back.
        let held = VividCloudPreference(value: try Self.envelope(stale), modifiedAt: .distantFuture, writer: "tv")
        let sent = VividCloudPreference(value: try Self.envelope(XCTUnwrap(device.layout)), modifiedAt: Date(), writer: "phone")
        let merged = HomeLayoutSync.merge(held, sent)
        XCTAssertNil(try EarlierVersion.decode(Self.opened(merged)).smartRows)

        var cleared = rule
        cleared.filters.minimumScore = nil
        XCTAssertNil(reopened.saveSmartRow(cleared, expectedKey: Self.key, original: rule, revision: reopened.smartRevision(rule.id)))
        XCTAssertEqual(reopened.screenID(try XCTUnwrap(reopened.smartRows.first).id), rule.id)
        reopened = device.store()
        let last = try XCTUnwrap(reopened.smartRows.first)
        XCTAssertEqual(reopened.smartRows.count, 1)
        XCTAssertFalse(last.filters.hasHomeRules)
        XCTAssertEqual(reopened.orderedSectionIds, ["a", last.id, "b"])
        XCTAssertEqual(reopened.hiddenSectionIds, [last.id])
        XCTAssertEqual(try EarlierVersion.decode(XCTUnwrap(device.layout)).smartRows?.map(\.id), [last.id])
    }

    // MARK: - iCloud

    /// Two devices with rules, and an older one between them that syncs last.
    func testRuleRowsMergeAroundAnOlderVersion() throws {
        let phone = try Device(), tv = try Device()
        for (device, id) in [(phone, "smart:phone"), (tv, "smart:tv")] {
            let store = device.store()
            store.enforceVisibleRowLimit(in: Device.server, provider: .emby)
            XCTAssertNil(store.saveSmartRow(Self.row(id, score: 7), expectedKey: Self.key))
        }
        var remote = try phone.ledger(at: 1, writer: "phone")
        // The older version doesn't know the list's name, so it keeps the
        // entry it was given, and changes only the layout.
        let untouched = remote[Self.rulesName]
        let reordered = try EarlierVersion.edit(Self.opened(XCTUnwrap(remote[Self.layoutName]))) { $0.orderedSectionIds = ["b", "a"] }
        remote[Self.layoutName] = VividCloudPreference(
            value: try Self.envelope(reordered), modifiedAt: Date(timeIntervalSince1970: 9), writer: "old")
        XCTAssertEqual(remote[Self.rulesName], untouched)

        let local = try tv.ledger(at: 2, writer: "tv")
        let merged = VividCloudPreferencePolicy.merge(local, remote)
        XCTAssertEqual(merged, VividCloudPreferencePolicy.merge(remote, local))
        XCTAssertEqual(merged, VividCloudPreferencePolicy.merge(merged, remote))
        let result = try Device()
        result.layout = try Self.opened(XCTUnwrap(merged[Self.layoutName]))
        result.rules = try Self.opened(XCTUnwrap(merged[Self.rulesName]))
        let store = result.store()
        XCTAssertEqual(Set(store.smartRows.map(\.id)), ["smart:phone", "smart:tv"])
        XCTAssertTrue(store.smartRows.allSatisfy { $0.filters.minimumScore == 7 })

        // Removed here, it stays removed when the older copy comes back.
        let row = try XCTUnwrap(store.smartRows.first { $0.id == "smart:phone" })
        XCTAssertTrue(store.removeSmartRow(row, expectedKey: Self.key, revision: store.smartRevision(row.id)))
        let again = VividCloudPreferencePolicy.merge(try result.ledger(at: 3, writer: "tv"), remote)
        XCTAssertFalse(String(decoding: try Self.opened(XCTUnwrap(again[Self.rulesName])), as: UTF8.self).contains(#""name":"smart:phone""#))
    }

    /// An older version that deletes a profile resets its layout only, and a
    /// later sign-in clears the deletion itself.
    func testRuleRowsGoWithAProfileAnOlderVersionDeleted() throws {
        let account = TVSavedAccount(id: "id", serverID: "server", userID: "user", username: "viewer",
                                     profile: nil, requiresLogin: false, siloProfileID: "profile")
        XCTAssertTrue(try XCTUnwrap(VividHomeScope(account)).names.contains(Self.rulesName))
        let stale = VividCloudPreference(value: Data([1]), modifiedAt: .distantFuture, writer: "tv")
        let reset = VividCloudPreference.homeDeletion(at: Date(), writer: "tv")
        let layout = reset.replacingHomeValue(Data([2]), writer: "tv")
        func applied(_ remote: [String: VividCloudPreference], local: [String: VividCloudPreference]) throws -> [String: VividCloudPreference] {
            try VividHomeScope.applyingResets(to: remote, local: local, accounts: [account], profiles: [:], servers: [:], writer: "phone")
        }
        for (remote, local) in [([Self.layoutName: layout, Self.rulesName: stale], [:]),
                                ([Self.layoutName: layout], [Self.rulesName: stale])] {
            let result = try applied(remote, local: local)
            XCTAssertNil(try XCTUnwrap(result[Self.rulesName]).value)
            XCTAssertEqual(result[Self.rulesName]?.homeLifetime, reset.homeLifetime)
            XCTAssertNil(VividCloudPreferencePolicy.merge(local, result)[Self.rulesName]?.value)
        }
        XCTAssertNil(try applied([Self.layoutName: layout], local: [:])[Self.rulesName], "No rows to reset")

        // A row made since then belongs to the new layout, and stays.
        let fresh = VividCloudPreferencePolicy.refreshingHomeLayouts(
            [Self.layoutName: layout], keys: [Self.key, Self.rulesKey], writer: "phone"
        ) { $0 == Self.rulesKey ? Data([3]) : Data([2]) }
        XCTAssertEqual(fresh[Self.rulesName]?.homeLifetime, reset.homeLifetime)
        let kept = try applied([Self.layoutName: layout], local: fresh)
        XCTAssertEqual(VividCloudPreferencePolicy.merge(fresh, kept)[Self.rulesName]?.value, Data([3]))
        XCTAssertEqual(try applied([Self.layoutName: layout, Self.rulesName: try XCTUnwrap(fresh[Self.rulesName])], local: [:])[Self.rulesName],
                       fresh[Self.rulesName])
    }

    /// Vivid 1.0.2 kept every iCloud entry in its ledger but wrote only the
    /// defaults it knew, which didn't include today's layout or the rows with
    /// rules. After its update they are in the ledger and nowhere else, which
    /// must not read as the person removing them.
    func testALayoutOnlyTheLedgerHoldsIsInstalledRatherThanDeleted() throws {
        let sync = try SyncedDevice()
        let held = try sync.home("one", at: 100)
        let newer = try sync.home("two", at: 200, moves: 3)
        for (remote, rows, first) in [
            (held, ["smart:one", "smart:one-rule"], "smart:one-rule"), // iCloud has the copy the ledger has
            (newer, ["smart:one", "smart:one-rule", "smart:two", "smart:two-rule"], "smart:two-rule"), // changed since
            ([:], ["smart:one", "smart:one-rule"], "smart:one-rule"), // the ledger has the only copy
        ] {
            sync.reset(ledger: held)
            let captured = try sync.capture().entries
            XCTAssertEqual(captured[sync.layoutName], held[sync.layoutName], "Missing here isn't a deletion")
            XCTAssertEqual(captured[sync.rulesName], held[sync.rulesName])

            let uploaded = try sync.synchronize(with: remote)
            let store = sync.store()
            XCTAssertEqual(store.smartRows.map(\.id).sorted(), rows)
            XCTAssertEqual(store.orderedSectionIds.first, first)
            XCTAssertEqual(store.hiddenSectionIds, ["a"])
            XCTAssertEqual(try Self.rowIDs(XCTUnwrap(uploaded[sync.layoutName])).union(Self.rowIDs(XCTUnwrap(uploaded[sync.rulesName]))), Set(rows))

            // Settled: the next two syncs change nothing, here or in iCloud.
            let stored = sync.stored
            for _ in 0..<2 {
                XCTAssertEqual(try sync.synchronize(with: uploaded), uploaded)
                XCTAssertEqual(sync.stored, stored)
            }
        }
    }

    /// The layout 1.0.2 kept has an older name, which is only ever read.
    func testADeviceWithOnlyTheOlderLayoutKeepsItAndTakesTheNewerOne() throws {
        let sync = try SyncedDevice()
        let older = Data(#"{"hiddenSectionIds":["b"],"orderedSectionIds":["b","a"],"seenSectionIds":["a","b"]}"#.utf8)
        let olderEntry = VividCloudPreference(value: try Self.envelope(older), modifiedAt: Date(timeIntervalSince1970: 50), writer: "tv")
        let phone = try sync.home("one", at: 100)

        // No newer layout anywhere: nothing is recorded for one, and the
        // older one is taken over when Home opens.
        sync.reset(ledger: [sync.olderName: olderEntry])
        sync.older = older
        var uploaded = try sync.synchronize(with: [sync.olderName: olderEntry])
        XCTAssertEqual(uploaded, [sync.olderName: olderEntry])
        sync.openHome()
        XCTAssertEqual(sync.store().orderedSectionIds, ["b", "a"])
        uploaded = try sync.synchronize(with: uploaded)
        XCTAssertEqual(uploaded[sync.olderName], olderEntry)
        XCTAssertNotNil(uploaded[sync.layoutName]?.value)
        XCTAssertEqual(try sync.synchronize(with: uploaded), uploaded)

        // A newer one from the phone wins, whether Home or sync comes first.
        for opensHomeFirst in [false, true] {
            sync.reset(ledger: phone.merging([sync.olderName: olderEntry]) { old, _ in old })
            sync.older = older
            if opensHomeFirst { sync.openHome() }
            uploaded = try sync.synchronize(with: phone.merging([sync.olderName: olderEntry]) { old, _ in old })
            let store = sync.store()
            XCTAssertEqual(store.smartRows.map(\.id).sorted(), ["smart:one", "smart:one-rule"])
            XCTAssertEqual(store.orderedSectionIds.first, "smart:one-rule")
            XCTAssertEqual(store.hiddenSectionIds, ["a"])
            XCTAssertEqual(sync.older, older)
            XCTAssertEqual(try sync.synchronize(with: uploaded), uploaded)
        }
    }

    func testDeletingAProfileStillRemovesItsHome() throws {
        let sync = try SyncedDevice()
        let home = try sync.home("one", at: 100)
        let names = [sync.layoutName, sync.rulesName]
        let deletion = VividCloudPreference.homeDeletion(at: Date(timeIntervalSince1970: 200), writer: "tv")
        let deleted = Dictionary(uniqueKeysWithValues: names.map { ($0, deletion) })
        // Deleted here, which records it before anything is removed, while
        // iCloud still holds the layout.
        sync.reset(ledger: deleted)
        XCTAssertEqual(try sync.capture().entries[sync.layoutName], deletion)
        XCTAssertEqual(try sync.synchronize(with: home), deleted)
        XCTAssertTrue(sync.stored.isEmpty)
        // Deleted on another device, whether or not the layout reached this
        // one. An older device resets its layout and leaves the list with rules.
        let byOlderDevice = try VividHomeScope.applyingResets(
            to: [sync.layoutName: deletion, sync.rulesName: XCTUnwrap(home[sync.rulesName])], local: home,
            accounts: [sync.account], profiles: [:], servers: [:], writer: "phone")
        for remote in [deleted, byOlderDevice] {
            for installed in [true, false] {
                sync.reset(ledger: home)
                if installed { try sync.install(home) }
                let uploaded = try sync.synchronize(with: remote)
                for name in names {
                    XCTAssertNotNil(uploaded[name], name)
                    XCTAssertNil(uploaded[name]?.value, name)
                }
                XCTAssertTrue(sync.stored.isEmpty)
                XCTAssertEqual(try sync.synchronize(with: uploaded), uploaded)
                XCTAssertTrue(sync.stored.isEmpty)
            }
        }
        // The last saved rows removed by hand: empty lists, which aren't missing.
        sync.reset(ledger: home)
        try sync.install(home)
        let store = sync.store()
        for row in store.smartRows {
            XCTAssertTrue(store.removeSmartRow(row, expectedKey: sync.key, revision: store.smartRevision(row.id)))
        }
        let uploaded = try sync.synchronize(with: home)
        for name in names { XCTAssertEqual(try Self.rowIDs(XCTUnwrap(uploaded[name])), []) }
    }

    // MARK: - Each server's rules

    func testEachServerIsAskedOnlyForRulesItRuns() throws {
        var row = Self.row("smart:rule", score: 7)
        for provider in [MediaServerProvider.emby, .jellyfin] {
            XCTAssertTrue(SmartHomeQuery.supports(row, provider: provider))
            let query = SmartHomeQuery.query(row, provider: provider, offset: 0, limit: 20, snapshot: nil)
            XCTAssertEqual(query["min_score"], "7")
            for path in [\CatalogFilterState.maxRuntimeMinutes, \.addedWithinDays] {
                var other = row
                other.filters[keyPath: path] = 30
                XCTAssertFalse(SmartHomeQuery.supports(other, provider: provider), "It would show too much")
            }
        }
        row.filters.maxRuntimeMinutes = 90
        row.filters.addedWithinDays = 30
        XCTAssertTrue(SmartHomeQuery.supports(row, provider: .silo))
        let query = SmartHomeQuery.query(row, provider: .silo, offset: 0, limit: 20, snapshot: nil)
        XCTAssertNil(query["min_score"])
        var components = URLComponents(string: "http://silo.invalid/api/v1/catalog")!
        components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        let routed = try SiloAPICompatibility.request(URLRequest(url: try XCTUnwrap(components.url)))
        let items = URLComponents(url: try XCTUnwrap(routed.url), resolvingAgainstBaseURL: false)?.queryItems
        let text = try XCTUnwrap(items?.first { $0.name == "groups" }?.value)
        for rule in [#"{"field":"runtime","op":"lte","value":90}"#, #"{"field":"added_at","op":"in_last","value":"30d"}"#,
                     #"{"field":"rating_tmdb","op":"gte","value":7}"#] {
            XCTAssertTrue(text.contains(rule), "\(rule) in \(text)")
        }
        row.filters.maxRuntimeMinutes = 0
        XCTAssertFalse(SmartHomeQuery.supports(row, provider: .silo))
    }

    func testOnlyTheFirstPageCountsAsRefusingTheRules() {
        for status in [400, 422] {
            XCTAssertTrue(SmartHomeQuery.isRefusal(status: status, query: ["offset": "0"]))
            XCTAssertFalse(SmartHomeQuery.isRefusal(status: status, query: ["offset": "20", "snapshot": "old"]))
        }
        for status in [401, 403, 404, 500, 503] {
            XCTAssertFalse(SmartHomeQuery.isRefusal(status: status, query: ["offset": "0"]))
        }
    }

    func testLibraryPagesDoNotOfferTheRules() {
        for type in [BrowseMediaType.movie, .series, .mixed] {
            XCTAssertTrue(Set(CatalogFacet.available(for: type)).isDisjoint(with: CatalogFacet.homeRules))
        }
    }

    func testAChosenRuleStaysListedWhenTheServerStopsOfferingIt() {
        var chosen = CatalogFilterState()
        chosen.maxRuntimeMinutes = 90
        func values(_ facet: CatalogFacet, _ offered: Set<CatalogFacet>) -> [String] {
            CatalogFacets().homeRowPairs(for: facet, offered: offered, chosen: chosen, hasProfile: true).map(\.value)
        }
        XCTAssertEqual(values(.runtime, [.runtime]), ["30", "60", "90", "120"])
        XCTAssertEqual(values(.runtime, []), ["90"])
        XCTAssertEqual(values(.score, []), [])
    }

    func testRulesToggleCountResetAndTellRowsApart() {
        var filters = CatalogFilterState()
        let plain = filters.cacheKeyFragment
        var keys: Set<String> = [plain]
        for (facet, value) in [(CatalogFacet.runtime, "90"), (.dateAdded, "30"), (.score, "7")] {
            filters.toggle(facet, value: value)
            XCTAssertTrue(filters.isSelected(facet, value: value))
            XCTAssertTrue(filters.hasHomeRules)
            keys.insert(filters.cacheKeyFragment)
        }
        XCTAssertEqual(keys.count, 4)
        XCTAssertEqual(filters.activeFacetCount, 3)
        XCTAssertEqual(filters.activeChips.map(\.label),
                       [CatalogFilterState.runtimeLabel(90), CatalogFilterState.dateAddedLabel(30), "TMDb 7+"])
        XCTAssertEqual(SmartHomeDraft.suggestion("Films", filters),
                       (["Films"] + filters.activeChips.map(\.label)).joined(separator: " · "))
        filters.toggle(.score, value: "8")
        XCTAssertEqual(filters.minimumScore, 8)
        filters.toggle(.score, value: "8")
        XCTAssertNil(filters.minimumScore)
        filters.resetFilters()
        XCTAssertFalse(filters.hasHomeRules)
        XCTAssertEqual(filters.cacheKeyFragment, plain)
    }

    func testAnOlderSiloIsNotOfferedTheNewerRules() async {
        let all = Set(CatalogFacet.homeRules)
        for (status, body, expected) in [
            (200, #"{"state":"available","extended_query_rules":true}"#, all),
            (200, #"{"state":"available"}"#, [.dateAdded]), (404, "{}", [.dateAdded]), (500, "{}", [.dateAdded]),
        ] as [(Int, String, Set<CatalogFacet>)] {
            let http = await signIn()
            RulesStub.answer(status, body)
            let offered = await SiloCatalogRules.offered(by: .silo, http: http)
            XCTAssertEqual(offered, expected, body)
        }
        let http = await signIn()
        RulesStub.answer(500, "{}")
        for provider in [MediaServerProvider.emby, .jellyfin] {
            let offered = await SiloCatalogRules.offered(by: provider, http: http)
            XCTAssertEqual(offered, [.score])
        }
        XCTAssertEqual(RulesStub.asked, 0, "Emby and Jellyfin aren't asked")
    }

    // MARK: - Helpers

    /// One installation's own defaults, away from the simulator's.
    private final class Device {
        let defaults: SharedDefaults
        static let server = ["a", "b"].map { id in
            ResolvedSection(id: id, sectionType: "latest", title: id, featured: false, itemLimit: nil,
                            totalCount: 0, isCustom: false, customized: false, items: [])
        }

        init() throws {
            let name = "HomeRowRulesTests." + UUID().uuidString
            let suite = try XCTUnwrap(UserDefaults(suiteName: name))
            defaults = SharedDefaults(suite: suite, standard: suite)
        }

        var layout: Data? {
            get { defaults.data(forKey: HomeRowRulesTests.key) }
            set { newValue.map { defaults.set($0, forKey: HomeRowRulesTests.key) } }
        }

        var rules: Data? {
            get { defaults.data(forKey: HomeRowRulesTests.rulesKey) }
            set { newValue.map { defaults.set($0, forKey: HomeRowRulesTests.rulesKey) } }
        }

        @MainActor func store() -> HomeSectionPreferences {
            HomeSectionPreferences(defaults: defaults, storageKey: { HomeRowRulesTests.key })
        }

        /// What sync would capture, with this device's own creation counter.
        @MainActor func ledger(at time: Double, writer: String) throws -> [String: VividCloudPreference] {
            var result: [String: VividCloudPreference] = [:]
            for (name, data) in [(HomeRowRulesTests.layoutName, layout), (HomeRowRulesTests.rulesName, rules)] {
                guard let data else { continue }
                let text = String(decoding: data, as: UTF8.self)
                    .replacingOccurrences(of: VividCloudPreferences.shared.writer, with: writer)
                result[name] = VividCloudPreference(value: try HomeRowRulesTests.envelope(Data(text.utf8)),
                                                    modifiedAt: Date(timeIntervalSince1970: time), writer: writer)
            }
            return result
        }

        deinit {
            let suite = defaults.suite
            for key in [HomeRowRulesTests.key, HomeRowRulesTests.rulesKey] { suite.removeObject(forKey: key) }
        }
    }

    /// One device's sync over its own Keychain, with made-up IDs so nothing
    /// the simulator has saved matches them.
    @MainActor private final class SyncedDevice {
        let account = TVSavedAccount(
            id: "account-\(UUID().uuidString)", serverID: "emby-\(UUID().uuidString.lowercased())", userID: "1", username: "viewer",
            profile: UserProfile(id: "profile", name: "Viewer", avatarEmoji: nil, hasPin: false, isChild: false),
            requiresLogin: false)
        let key: String, layoutName: String, rulesName: String, olderName: String
        private let keys: [String]
        private let items = MemoryKeychain()
        private var preferences: VividCloudPreferences

        init() throws {
            key = "tvos.homeSections.v2.\(account.serverID).profile"
            keys = [key, HomeSectionPreferences.rulesKey(for: key), "tvos.homeSections.v1.\(account.serverID).profile"]
            layoutName = "defaults|" + keys[0]
            rulesName = "defaults|" + keys[1]
            olderName = "defaults|" + keys[2]
            preferences = VividCloudPreferences(keychain: items.keychain)
        }

        deinit {
            for name in keys { SharedDefaults.shared.removeObject(forKey: name) }
        }

        /// The app opening for the first time with this ledger and nothing
        /// of Home in its defaults.
        func reset(ledger: [String: VividCloudPreference]) {
            for name in keys { SharedDefaults.shared.removeObject(forKey: name) }
            items.ledger = try? JSONEncoder().encode(ledger)
            preferences = VividCloudPreferences(keychain: items.keychain)
        }

        /// What the defaults hold of Home.
        var stored: [String: Data] {
            Dictionary(uniqueKeysWithValues: keys.compactMap { key in SharedDefaults.shared.data(forKey: key).map { (key, $0) } })
        }

        var older: Data? {
            get { SharedDefaults.shared.data(forKey: keys[2]) }
            set { newValue.map { SharedDefaults.shared.set($0, forKey: keys[2]) } }
        }

        func install(_ home: [String: VividCloudPreference]) throws {
            for (name, entry) in home {
                SharedDefaults.shared.set(try HomeRowRulesTests.opened(entry), forKey: String(name.dropFirst("defaults|".count)))
            }
        }

        func openHome() {
            store().enforceVisibleRowLimit(in: Device.server, provider: .emby)
        }

        func capture() throws -> VividCloudPreferencePolicy.Capture { try preferences.capture(accounts: [account]) }

        /// The same steps as VividCloudAccountSync, returning what it uploads.
        /// Refusing the ledger stops reconcile after it writes the defaults
        /// and before it reloads the app's shared stores, which no test may
        /// reach. The extra entry makes sure there is something to save.
        func synchronize(with remote: [String: VividCloudPreference]) throws -> [String: VividCloudPreference] {
            let captured = try preferences.capture(accounts: [account], baseline: capture())
            var remote = remote
            remote["setting|\(UUID().uuidString)"] = VividCloudPreference(value: Data([1]), modifiedAt: .distantPast, writer: "other")
            items.refusesLedger = true
            XCTAssertThrowsError(try preferences.reconcile(remote, accounts: [account], captured: captured))
            items.refusesLedger = false
            return try capture().entries.filter { [layoutName, rulesName, olderName].contains($0.key) }
        }

        func store() -> HomeSectionPreferences {
            let key = key
            return HomeSectionPreferences(defaults: .shared, storageKey: { key })
        }

        /// A Home with an ordinary saved row, one with a rule leading it and
        /// the server's "a" hidden, as another device would have sent it.
        func home(_ id: String, at time: Double, moves: Int = 1) throws -> [String: VividCloudPreference] {
            let device = try Device()
            let store = device.store()
            store.enforceVisibleRowLimit(in: Device.server, provider: .emby)
            let plain = "smart:" + id, rule = plain + "-rule"
            XCTAssertNil(store.saveSmartRow(HomeRowRulesTests.row(plain), expectedKey: HomeRowRulesTests.key))
            XCTAssertNil(store.saveSmartRow(HomeRowRulesTests.row(rule, score: 7), expectedKey: HomeRowRulesTests.key))
            store.setVisible(false, sectionId: "a")
            // Each move is one more edit, and the most edited layout wins.
            for move in 0..<moves {
                store.setOrder(move.isMultiple(of: 2) ? [rule, "b", plain, "a"] : ["b", rule, plain, "a"])
            }
            let sent = try device.ledger(at: time, writer: id)
            return [layoutName: try XCTUnwrap(sent[HomeRowRulesTests.layoutName]),
                    rulesName: try XCTUnwrap(sent[HomeRowRulesTests.rulesName])]
        }
    }

    private static func rowIDs(_ entry: VividCloudPreference) throws -> Set<String> {
        Set((try json(opened(entry))["smartRows"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String })
    }

    private static func row(_ id: String, score: Int? = nil) -> SmartHomeRow {
        var filters = CatalogFilterState()
        filters.genres = ["Horror"]
        filters.minimumScore = score
        // Two rows with the same filters in one library count as a duplicate.
        return SmartHomeRow(id: id, name: id, libraryId: id.count, libraryName: "Films", filters: filters, mediaType: .movie)
    }

    fileprivate static func json(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    fileprivate static func sorted<Value: Encodable>(_ value: Value) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(value)
    }

    private static func envelope(_ data: Data) throws -> Data {
        try PropertyListEncoder().encode(["value": data])
    }

    private static func opened(_ entry: VividCloudPreference) throws -> Data {
        try XCTUnwrap(PropertyListDecoder().decode([String: Data].self, from: XCTUnwrap(entry.value))["value"])
    }

    /// Bytes the version before the rules wrote for a Home with one saved
    /// row, reordered, with a row hidden.
    private static let earlierLayout =
        #"{"combineEmbyNextUp":false,"combineJellyfinNextUp":false,"combineSiloNextUp":false,"hiddenSectionIds":["a"],"#
        + #""orderedSectionIds":["b","smart:plain","a"],"#
        + #""seenSectionIds":["a","b","smart:plain"],"smartRows":[{"filters":{"audioLanguages":[],"contentRatings":[],"countries":[],"decades":[],"dolbyVision":false,"genres":["Horror"],"hdr":false,"matchAll":true,"networks":[],"originalLanguages":[],"resolutions":[],"sort":"added_at","studios":[],"subtitleLanguages":[],"watchStatus":"unwatched"},"id":"smart:plain","libraryId":7,"libraryName":"Films","mediaType":"movie","name":"Films · Horror"}],"#
        + #""sync":{"edits":{"smart:plain":{"creation":{"createdAt":819847740.995269,"sequence":1,"writer":"11111111-2222-3333-4444-555555555555"},"generation":1,"nonce":"2B43F64C-3E45-4BE4-B271-C6DAF1CD246E"}},"layout":{"generation":2,"nonce":"9769D747-F065-4762-9C12-2AD2B0A30CAD"},"observed":{"11111111-2222-3333-4444-555555555555":1},"removed":[]}}"#

    private func signIn() async -> HTTPClient {
        let name = "HomeRowRulesTests." + UUID().uuidString
        let suite = UserDefaults(suiteName: name)!
        let tokens = TokenStore(keychain: SharedKeychain(service: name, accessGroup: nil),
                                defaults: SharedDefaults(suite: suite, standard: suite))
        await tokens.switchActiveServer(serverId: "server-a")
        await tokens.setServerUrl("http://silo-rules-test.invalid")
        await tokens.setProfileId("profile-a")
        await tokens.saveTokens(accessToken: "fake", refreshToken: "dummy")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RulesStub.self]
        let session = URLSession(configuration: config)
        addTeardownBlock {
            session.invalidateAndCancel()
            UserDefaults().removePersistentDomain(forName: name)
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: name,
                kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            ]
            SecItemDelete(query as CFDictionary)
        }
        return HTTPClient(apiDiscovery: SiloAPIDiscovery(), session: session, tokenStore: tokens)
    }
}

/// How Vivid read and wrote the Home layout before the rules, kept as it was:
/// one value, decoded whole, with fields it doesn't know left behind.
private enum EarlierVersion {
    struct Filters: Codable {
        var sort: CatalogSortKey
        var order: CatalogSortOrder?
        var matchAll: Bool
        var mediaScope: String?
        var genres: Set<String>
        var contentRatings: Set<String>
        var studios: Set<String>
        var networks: Set<String>
        var countries: Set<String>
        var resolutions: Set<String>
        var audioLanguages: Set<String>
        var subtitleLanguages: Set<String>
        var originalLanguages: Set<String>
        var decades: Set<Int>
        var hdr: Bool
        var dolbyVision: Bool
        var watchStatus: CatalogFilterState.WatchStatus?
        var namePrefix: String?
    }

    struct Row: Codable {
        let id: String
        var name: String
        let libraryId: Int
        let libraryName: String
        var filters: Filters
        let mediaType: BrowseMediaType

        init(_ row: SmartHomeRow) throws {
            self = try JSONDecoder().decode(Self.self, from: JSONEncoder().encode(row))
        }
    }

    struct Layout: Codable {
        var sync: HomeLayoutSync?
        var smartRows: [Row]?
        var orderedSectionIds: [String]
        var hiddenSectionIds: [String]
        var combineEmbyNextUp: Bool
        var combineJellyfinNextUp: Bool
        var combineSiloNextUp: Bool
        var seenSectionIds: [String]
    }

    static func decode(_ data: Data) throws -> Layout {
        try JSONDecoder().decode(Layout.self, from: data)
    }

    /// Reads the layout, changes it and writes it back, as an edit there does.
    @MainActor static func edit(_ data: Data, _ change: (inout Layout) -> Void) throws -> Data {
        var layout = try decode(data)
        change(&layout)
        var sync = layout.sync ?? HomeLayoutSync()
        sync.layout = HomeLayoutSync.Edit(after: sync.layout)
        layout.sync = sync
        return try HomeRowRulesTests.sorted(layout)
    }
}

/// A Keychain in memory that can refuse to save sync's ledger.
private final class MemoryKeychain {
    private static let ledgerAccount = "vivid.cloud.preferences.ledger.v1"
    private var items: [String: Data] = [:]
    var refusesLedger = false

    var ledger: Data? {
        get { items[Self.ledgerAccount] }
        set { items[Self.ledgerAccount] = newValue }
    }

    var keychain: SharedKeychain {
        func account(_ query: [String: Any]) -> String { query[kSecAttrAccount as String] as? String ?? "" }
        return SharedKeychain(
            service: "home-row-rules-tests", accessGroup: "TEST.home-row-rules", usesUserIndependentKeychain: false,
            allowsAppLocalFallback: false,
            readItem: { query in
                let item = self.items[account(query)]
                return (item == nil ? errSecItemNotFound : errSecSuccess, item)
            },
            removeItem: { self.items.removeValue(forKey: account($0)) == nil ? errSecItemNotFound : errSecSuccess },
            writeItem: { query in
                if self.refusesLedger, account(query) == Self.ledgerAccount { return errSecInteractionNotAllowed }
                self.items[account(query)] = query[kSecValueData as String] as? Data
                return errSecSuccess
            }
        )
    }
}

/// Answers the capabilities request, and counts it.
private final class RulesStub: URLProtocol {
    private struct State {
        var reply = (404, "{}")
        var asked = 0
    }

    private static let state = Mutex(State())

    static func answer(_ status: Int, _ body: String) { state.withLock { $0 = State(reply: (status, body)) } }
    static var asked: Int { state.withLock { $0.asked } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let (status, body) = Self.state.withLock { state -> (Int, String) in
            guard url.path == SiloCatalogRules.capabilityPath else {
                return url.path == "/api/v2/system/info" ? (200, #"{"api_major":2}"#) : (404, "{}")
            }
            state.asked += 1
            return state.reply
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
