import XCTest
@testable import Vivid

final class VividCloudPreferenceTests: XCTestCase {
    @MainActor
    func testSharedProfileOnlySurvivesIfAnotherCardRemains() {
        let profile = UserProfile(id: "profile", name: "viewer", avatarEmoji: nil, hasPin: false, isChild: false, isPrimary: true)
        func card(_ id: String, server: String = "server") -> TVSavedAccount {
            TVSavedAccount(id: id, serverID: server, userID: id, username: id, profile: profile, requiresLogin: false)
        }
        let a = card("a"), b = card("b"), other = card("c", server: "other")
        let accounts = [a, b, other]
        func stillUsed(_ card: TVSavedAccount, deleting: [TVSavedAccount]) -> Bool {
            VividCloudPreferences.stillUsesProfile(of: card, accounts: accounts,
                deleting: Set(deleting.map { VividCloudAccountIdentity.key(for: $0) }))
        }
        XCTAssertTrue(stillUsed(a, deleting: [a]))
        XCTAssertFalse(stillUsed(a, deleting: [a, b]))
        XCTAssertFalse(stillUsed(b, deleting: [a, b]))
    }

    @MainActor
    func testFailedDeletionDoesNotAdvanceTheLayoutLifetimeDuringRecapture() throws {
        let key = "tvos.homeSections.v2.server.profile"
        let name = "defaults|" + key
        let initial = VividCloudPreference(value: Data([1]), modifiedAt: Date(), writer: "phone")
        let proposed = [name: VividCloudPreference.homeDeletion(at: Date(), writer: "phone")]
        var live = [name: initial]
        for failCredential in [true, false] {
            var attemptedWrite = false
            do {
                live = try VividCloudPreferences.commitDeletion(proposed, credentials: ["credential"],
                    delete: { _ in !failCredential }, persist: { _ in
                        attemptedWrite = true
                        throw ServerRegistryError.persistenceFailed
                    })
                XCTFail("Expected deletion to fail")
            } catch {
                XCTAssertEqual(attemptedWrite, !failCredential)
            }
            XCTAssertEqual(live[name], initial)
            let captured = VividCloudPreferencePolicy.refreshingHomeLayouts(
                live, keys: [key], writer: "phone"
            ) { _ in Data([2]) }
            XCTAssertEqual(captured[name]?.homeLifetime, initial.homeLifetime)
        }
        live = try VividCloudPreferences.commitDeletion(proposed, credentials: ["credential"],
            delete: { _ in true }, persist: { XCTAssertEqual($0, proposed) })
        XCTAssertEqual(live, proposed)
    }

    /// TMDb keys are retired: the vault deletes them and never restores one.
    /// No other plugin's key may be caught by that.
    @MainActor
    func testOnlyTMDbKeysAreRetired() {
        XCTAssertTrue(VividCloudPreferences.isRetiredCredential(VividCloudPreferences.credentialKey("tmdb", server: "s", profile: "p")))
        XCTAssertFalse(VividCloudPreferences.isRetiredCredential(VividCloudPreferences.credentialKey("seerr", server: "s", profile: "p")))
        XCTAssertFalse(VividCloudPreferences.isRetiredCredential("vivid.mdblist.key.v1.scope"))
        XCTAssertFalse(VividCloudPreferences.isRetiredCredential("vivid.opensubtitles.key.v1.scope"))
    }

    /// Older Vivid builds write every `setting|` entry back to Silo's shared
    /// rows, so Vivid's own Silo interface settings must never use that name.
    @MainActor
    func testSiloInterfaceSettingsUseTheirOwnVaultName() {
        let siloMenu = VividCloudPreferences.settingName(serverId: "silo", profileId: "p", key: "nav.primary_menu")
        let siloCards = VividCloudPreferences.settingName(serverId: "silo", profileId: "p", key: "ui.card_presentation")
        let siloMetadata = VividCloudPreferences.settingName(serverId: "silo", profileId: "p", key: "catalog.metadata_language")
        let embyMenu = VividCloudPreferences.settingName(serverId: "emby:server", profileId: "p", key: "nav.primary_menu")

        XCTAssertTrue(siloMenu.hasPrefix("vivid-setting|"))
        XCTAssertTrue(siloCards.hasPrefix("vivid-setting|"))
        XCTAssertTrue(siloMetadata.hasPrefix("setting|"))
        XCTAssertTrue(embyMenu.hasPrefix("setting|"))
        XCTAssertNotEqual(
            siloMenu,
            VividCloudPreferences.settingName(serverId: "silo", profileId: "other", key: "nav.primary_menu")
        )
    }

    func testPluginCredentialScopePreservesAccountAndProfileIsolation() {
        let scope = VividCloudPreferences.pluginScope(server: "server", user: "user", profile: "profile")
        XCTAssertEqual(scope, "535ebf95cd5b844ea8e78b0b4ca88838b3b430f6cd2995f37a08f0a083896547")
        for args in [("other", "user", "profile"), ("server", "other", "profile"), ("server", "user", "other")] {
            XCTAssertNotEqual(scope, VividCloudPreferences.pluginScope(server: args.0, user: args.1, profile: args.2))
        }
    }

    func testAccountSwitchDoesNotUseAnotherServerOrProfilesCredentials() {
        XCTAssertTrue(VividCloudPreferencePolicy.matchesAccountContext(server: "silo", profile: "a",
            accountServer: "silo", accountProfile: "a", requiresLogin: false))
        for (server, profile, login) in [("silo", "b", false), ("emby", "a", false), ("silo", "a", true), ("silo", "", false)] {
            XCTAssertFalse(VividCloudPreferencePolicy.matchesAccountContext(server: server, profile: profile,
                accountServer: "silo", accountProfile: "a", requiresLogin: login))
        }
        XCTAssertFalse(VividCloudPreferencePolicy.matchesAccountContext(server: "silo", profile: "a",
            accountServer: "silo", accountProfile: nil, requiresLogin: false))
    }

    /// Adding a server, then leaving Vivid to copy its password, must not
    /// switch back to the saved profile that was active before.
    func testSyncKeepsAChosenServerUntilItsProfileIsActive() {
        XCTAssertTrue(VividCloudRestorePolicy.keepsChosenServer(chosenServerID: "new", activeServerID: "new",
                                                                activeAccountServerID: "old"))
        XCTAssertTrue(VividCloudRestorePolicy.keepsChosenServer(chosenServerID: "new", activeServerID: "new",
                                                                activeAccountServerID: nil))
        // A saved profile on the chosen server, a later switch elsewhere and a
        // relaunch (nothing chosen yet) all restore as before.
        XCTAssertFalse(VividCloudRestorePolicy.keepsChosenServer(chosenServerID: "new", activeServerID: "new",
                                                                 activeAccountServerID: "new"))
        XCTAssertFalse(VividCloudRestorePolicy.keepsChosenServer(chosenServerID: "new", activeServerID: "old",
                                                                 activeAccountServerID: "old"))
        XCTAssertFalse(VividCloudRestorePolicy.keepsChosenServer(chosenServerID: nil, activeServerID: "new",
                                                                 activeAccountServerID: "old"))
    }

    func testMissingPluginKeyPreservesSavedCredentialAndRemoteValue() {
        let saved = VividCloudPreference(value: Data("test-key".utf8), modifiedAt: Date(timeIntervalSince1970: 10), writer: "phone")
        let captured = VividCloudPreferencePolicy.capturedPluginCredential(nil, previous: saved,
            modifiedAt: Date(timeIntervalSince1970: 20), writer: "tv")
        XCTAssertEqual(captured, saved)
        XCTAssertEqual(VividCloudPreferencePolicy.merge(["key": captured!], ["key": saved])["key"], saved)
        XCTAssertTrue(VividCloudPreferencePolicy.needsCredentialRestore(saved, stored: nil))
        XCTAssertFalse(VividCloudPreferencePolicy.needsCredentialRestore(saved, stored: saved.value))
    }

    func testMissingUnconfiguredPluginDoesNotCreateDeletion() {
        XCTAssertNil(VividCloudPreferencePolicy.capturedPluginCredential(nil, previous: nil,
            modifiedAt: Date(), writer: "tv"))
    }

    func testExplicitPluginDisconnectStillWinsAndCanBeReconnected() {
        let saved = VividCloudPreference(value: Data("old-key".utf8), modifiedAt: Date(timeIntervalSince1970: 10), writer: "phone")
        let disconnected = VividCloudPreference(value: nil, modifiedAt: Date(timeIntervalSince1970: 20), writer: "phone")
        XCTAssertEqual(VividCloudPreferencePolicy.merge(["key": saved], ["key": disconnected])["key"], disconnected)
        XCTAssertEqual(VividCloudPreferencePolicy.capturedPluginCredential(nil, previous: disconnected,
            modifiedAt: Date(timeIntervalSince1970: 30), writer: "tv"), disconnected)
        XCTAssertTrue(VividCloudPreferencePolicy.needsCredentialRestore(disconnected, stored: saved.value))
        let reconnected = VividCloudPreferencePolicy.capturedPluginCredential(Data("new-key".utf8), previous: disconnected,
            modifiedAt: Date(timeIntervalSince1970: 30), writer: "tv")!
        XCTAssertEqual(VividCloudPreferencePolicy.merge(["key": reconnected], ["key": disconnected])["key"], reconnected)
    }

    func testIndependentEditsAndCredentialDeletionSurviveMerge() {
        let old = Date(timeIntervalSince1970: 10)
        let new = Date(timeIntervalSince1970: 20)
        let local = ["home": VividCloudPreference(value: Data([1]), modifiedAt: new, writer: "phone"),
                     "credential": VividCloudPreference(value: Data([2]), modifiedAt: old, writer: "phone")]
        let remote = ["spotlight": VividCloudPreference(value: Data([3]), modifiedAt: new, writer: "tv"),
                      "credential": VividCloudPreference(value: nil, modifiedAt: new, writer: "tv")]
        let merged = VividCloudPreferencePolicy.merge(local, remote)
        XCTAssertEqual(merged["home"], local["home"])
        XCTAssertEqual(merged["spotlight"], remote["spotlight"])
        XCTAssertNotNil(merged["credential"])
        XCTAssertNil(merged["credential"]?.value)
        XCTAssertEqual(merged, VividCloudPreferencePolicy.merge(remote, local))
    }

    func testEqualTimestampsConvergeRegardlessOfMergeDirection() {
        let a = ["home": VividCloudPreference(value: Data([1]), modifiedAt: .distantPast, writer: "a")]
        let b = ["home": VividCloudPreference(value: Data([2]), modifiedAt: .distantPast, writer: "b")]
        XCTAssertEqual(VividCloudPreferencePolicy.merge(a, b), VividCloudPreferencePolicy.merge(b, a))
    }

    func testProfileOrderPreservesRemoteOrderAndAppendsNewProfilesOnce() {
        XCTAssertEqual(VividCloudPreferencePolicy.ordered(["c", "a", "b", "d"], preferred: ["b", "a", "deleted", "b", "c"]), ["b", "a", "c", "d"])
    }

    func testExplicitProfileMovesPreserveAllIdentities() {
        XCTAssertEqual(VividCloudPreferencePolicy.moving(["a", "b", "c"], id: "b", by: -1), ["b", "a", "c"])
        XCTAssertEqual(VividCloudPreferencePolicy.moving(["a", "b", "c"], id: "b", by: 1), ["a", "c", "b"])
        for (id, offset) in [("a", -1), ("c", 1), ("deleted", 1), ("b", 99)] {
            XCTAssertEqual(VividCloudPreferencePolicy.moving(["a", "b", "c"], id: id, by: offset), ["a", "b", "c"])
        }
        XCTAssertEqual(VividCloudPreferencePolicy.ordered(["c", "a", "new"], preferred: ["b", "a", "c"]), ["a", "c", "new"])
    }

    func testPlaybackAndSubtitleSettingsAreExcluded() {
        for key in ["playback.audio_language", "playback.subtitle_appearance", "player.buffer_ahead", "subtitle.matches_device"] {
            XCTAssertFalse(VividCloudPreferencePolicy.isSharedSetting(key))
        }
        for key in ["nav.primary_menu", "catalog.metadata_language", "ui.card_presentation", "downloads.wifi_only"] {
            XCTAssertTrue(VividCloudPreferencePolicy.isSharedSetting(key))
        }
    }

    /// The health monitor rewrites its exit marker every 30 seconds and after
    /// every hang, and a title with more than one cut saves its place every 10
    /// seconds. Those writes must not wake the capture, but every store a
    /// synced preference lives in still must.
    func testWritesMadeAllThroughPlaybackDoNotWakeCapture() throws {
        for store in [try XCTUnwrap(AppHealthMonitor.store), try XCTUnwrap(EditionMemory.store)] {
            XCTAssertFalse(store === UserDefaults.standard)
            let key = "vivid.tests.storeChange"
            defer { store.removeObject(forKey: key) }
            let posted = expectation(forNotification: UserDefaults.didChangeNotification, object: store)
            store.set(UUID().uuidString, forKey: key)
            wait(for: [posted], timeout: 2)
            XCTAssertFalse(VividCloudPreferences.capturesChange(from: store))
        }
        XCTAssertTrue(VividCloudPreferences.capturesChange(from: UserDefaults.standard))
        XCTAssertTrue(VividCloudPreferences.capturesChange(from: SharedStorage.suite))
        XCTAssertTrue(VividCloudPreferences.capturesChange(from: nil))
    }

    /// A store can write a setting off the main thread while it holds a lock
    /// the main thread wants, as an Emby or Jellyfin watchlist does. That
    /// write must finish without the main thread, or neither ever does.
    @MainActor
    func testASettingIsWrittenWhileTheMainThreadIsBusy() throws {
        let name = "tests.busyMainThread." + UUID().uuidString
        nonisolated(unsafe) let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        // Gone before the write, so nothing here captures this device's own
        // settings. What it registered still hears the write.
        VividCloudPreferences().startObserving()

        let written = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            defaults.set(true, forKey: "value")
            written.signal()
        }
        XCTAssertEqual(written.wait(timeout: .now() + 5), .success)
    }
}

extension VividCloudPreferenceTests {
    func testHomeResetSurvivesMissingAccountAndDelayedHouseholdRecord() throws {
        let account = TVSavedAccount(id: "id", serverID: "server", userID: "user", username: "viewer",
                                     profile: nil, requiresLogin: false, siloProfileID: "profile")
        let scope = try XCTUnwrap(VividHomeScope(account))
        let key = "defaults|tvos.homeSections.v2.server.profile"
        let original = VividCloudPreference(value: Data([1]), modifiedAt: .distantFuture, writer: "tv")
        let uploaded = try VividHomeScope.applyingResets(
            to: [key: original], local: [:], accounts: [account], profiles: [:], servers: [:], writer: "tv")
        let deletion = VividCloudAccountTombstone(deletedAt: Date())
        let missing = try VividHomeScope.applyingResets(
            to: uploaded, local: [:], accounts: [], profiles: [scope.identity: deletion], servers: [:], writer: "phone")
        let delayed = try VividHomeScope.applyingResets(
            to: [key: original], local: [:], accounts: [account], profiles: [:],
            servers: [account.serverID: deletion], writer: "phone")
        for snapshot in [missing, delayed] {
            let reset = try XCTUnwrap(snapshot[key])
            XCTAssertNil(reset.value)
            XCTAssertGreaterThan(reset.homeLifetime, original.homeLifetime)
            let newLayout = reset.replacingHomeValue(Data([2]), writer: "phone")
            let repeatSync = try VividHomeScope.applyingResets(
                to: [key: newLayout], local: [:], accounts: [account], profiles: [:],
                servers: [account.serverID: deletion], writer: "phone")
            XCTAssertEqual(repeatSync[key], newLayout)
        }
    }

    func testOnlyNewLocalRowsSurviveSignInBeforeResetArrives() throws {
        let signIn = Date().addingTimeInterval(-10)
        let reset = VividCloudPreference.homeDeletion(at: signIn.addingTimeInterval(-1), writer: "tv")
        let rows = ["old", "new", "foreign"].map {
            SmartHomeRow(id: $0, name: $0, libraryId: 1, libraryName: "Films", filters: .none, mediaType: .movie)
        }
        var sync = HomeLayoutSync()
        sync.edits["old"] = .init(after: nil, creation: .init(writer: "phone", sequence: 1,
                                                               createdAt: signIn.addingTimeInterval(-20)))
        sync.recordEdit("new", creating: true, writer: "phone")
        sync.recordEdit("foreign", creating: true, writer: "other")
        struct Layout: Codable {
            var sync: HomeLayoutSync
            var smartRows: [SmartHomeRow]
            var orderedSectionIds: [String]
            var hiddenSectionIds: [String]
        }
        let data = try JSONEncoder().encode(Layout(sync: sync, smartRows: rows,
                                                   orderedSectionIds: rows.map(\.id), hiddenSectionIds: []))
        let value = try PropertyListEncoder().encode(["value": data])
        let previous = VividCloudPreference(value: value, modifiedAt: Date(), writer: "phone")
        let fresh = try XCTUnwrap(HomeLayoutSync.afterSignIn(previous, reset: reset, signIn: signIn, writer: "phone"))
        XCTAssertEqual(fresh.homeLifetime, reset.homeLifetime)
        let decoded = try PropertyListDecoder().decode([String: Data].self, from: XCTUnwrap(fresh.value))
        let layout = try JSONDecoder().decode(Layout.self, from: XCTUnwrap(decoded["value"]))
        XCTAssertEqual(layout.smartRows.map(\.id), ["new"])
        XCTAssertEqual(layout.orderedSectionIds, ["new"])
        XCTAssertNil(HomeLayoutSync.afterSignIn(previous, reset: reset, signIn: .distantPast, writer: "phone"))
    }

    func testATrendingFilterChangedAfterCaptureBeatsTheVaultsCopy() {
        let key = CalendarTrendingFilterStore.defaultsKey(serverId: "server", profileId: "profile")
        let name = "defaults|" + key
        let other = "defaults|vivid.libraryRowOrder.v1.server.profile"
        let captured = [
            name: VividCloudPreference(value: Data([1]), modifiedAt: Date(timeIntervalSince1970: 100), writer: "phone"),
            other: VividCloudPreference(value: Data([1]), modifiedAt: Date(timeIntervalSince1970: 100), writer: "phone"),
        ]
        let remote = [
            name: VividCloudPreference(value: Data([2]), modifiedAt: Date(timeIntervalSince1970: 200), writer: "tv"),
            other: VividCloudPreference(value: Data([2]), modifiedAt: Date(timeIntervalSince1970: 200), writer: "tv"),
        ]
        let now = Date(timeIntervalSince1970: 300)
        func merged(_ current: Data?, edited: Bool = false) -> [String: VividCloudPreference] {
            let keys: Set<String> = [key, String(other.dropFirst(9))]
            let baseline = VividCloudPreferencePolicy.Capture(entries: captured, keys: keys, editCount: { _ in 3 })
            let local = VividCloudPreferencePolicy.refreshingTrendingFilters(
                captured, captured: baseline, keys: keys, writer: "phone", now: now,
                editCount: { _ in edited ? 5 : 3 }
            ) { _ in current }
            return VividCloudPreferencePolicy.merge(local, remote)
        }
        // Changed while the sync waited: the edit wins, dated now.
        XCTAssertEqual(merged(Data([3]))[name], VividCloudPreference(value: Data([3]), modifiedAt: now, writer: "phone"))
        // Cleared while the sync waited: the clear wins too.
        XCTAssertEqual(merged(nil)[name], VividCloudPreference(value: nil, modifiedAt: now, writer: "phone"))
        // Untouched since the capture: the vault's newer filter still wins.
        XCTAssertEqual(merged(Data([1]))[name], remote[name])
        // Changed and changed back while the sync waited: the viewer's final
        // choice still wins, though it equals what was captured.
        XCTAssertEqual(merged(Data([1]), edited: true)[name],
                       VividCloudPreference(value: Data([1]), modifiedAt: now, writer: "phone"))
        // Only the Trending filter is read again.
        XCTAssertEqual(merged(Data([3]))[other], remote[other])
    }

    func testFilterEditDuringFetchSurvivesRecaptureAndAConflictRetry() {
        let key = CalendarTrendingFilterStore.defaultsKey(serverId: "server", profileId: "profile")
        let name = "defaults|" + key
        let original = VividCloudPreference(value: Data([1]), modifiedAt: Date(timeIntervalSince1970: 100), writer: "phone")
        let remote = VividCloudPreference(value: Data([2]), modifiedAt: Date(timeIntervalSince1970: 200), writer: "tv")
        let first = VividCloudPreferencePolicy.Capture(entries: [name: original], keys: [key], editCount: { _ in 3 })
        // Two edits during the fetch returned the filter to its original bytes.
        var entries = first.entries
        for time in [300.0, 400.0] {
            let captured = VividCloudPreferencePolicy.Capture(
                entries: entries, keys: [key], baseline: first, editCount: { _ in 5 })
            let now = Date(timeIntervalSince1970: time)
            let local = VividCloudPreferencePolicy.refreshingTrendingFilters(
                captured.entries, captured: captured, keys: [key], writer: "phone", now: now,
                editCount: { _ in 5 }, read: { _ in original.value })
            entries = VividCloudPreferencePolicy.merge(local, [name: remote])
            XCTAssertEqual(entries[name]?.value, original.value)
            XCTAssertEqual(entries[name]?.modifiedAt, now)
        }
    }

    func testBackgroundCaptureDoesNotConsumeAnEditBackToTheOriginalFilter() {
        let key = CalendarTrendingFilterStore.defaultsKey(serverId: "server", profileId: "profile")
        let name = "defaults|" + key
        let original = VividCloudPreference(value: Data([1]), modifiedAt: Date(timeIntervalSince1970: 100), writer: "phone")
        let remote = VividCloudPreference(value: Data([2]), modifiedAt: Date(timeIntervalSince1970: 200), writer: "tv")
        var edits = 0
        func capture() -> VividCloudPreferencePolicy.Capture {
            .init(entries: [name: original], keys: [key], editCount: { _ in edits })
        }
        let active = capture()
        edits += 2
        let background = capture()
        func winner(_ baseline: VividCloudPreferencePolicy.Capture) -> Data? {
            let local = VividCloudPreferencePolicy.refreshingTrendingFilters(
                background.entries, captured: baseline, keys: [key], writer: "phone", now: Date(timeIntervalSince1970: 300),
                editCount: { _ in edits }, read: { _ in original.value })
            return VividCloudPreferencePolicy.merge(local, [name: remote])[name]?.value
        }
        XCTAssertEqual(winner(active), original.value)
        XCTAssertEqual(winner(background), remote.value, "No further edits since the second capture")
    }

    func testAStoreIsToldWhatChangedEvenWhenALaterStepThrows() {
        var told = 0
        XCTAssertThrowsError(try VividCloudPreferencePolicy.notifying({ told += 1 }) { changed in
            changed = true
            throw ServerRegistryError.persistenceFailed
        })
        XCTAssertEqual(told, 1)
        XCTAssertThrowsError(try VividCloudPreferencePolicy.notifying({ told += 1 }) { _ in
            throw ServerRegistryError.persistenceFailed
        })
        XCTAssertEqual(told, 1)
        XCTAssertEqual(VividCloudPreferencePolicy.notifying({ told += 1 }) { changed in changed = true; return 7 }, 7)
        XCTAssertEqual(told, 2)
        XCTAssertEqual(VividCloudPreferencePolicy.notifying({ told += 1 }) { _ in 7 }, 7)
        XCTAssertEqual(told, 2)
    }
}

// MARK: - Settings sync safety

extension VividCloudPreferenceTests {
    private func stores() throws -> (suite: UserDefaults, standard: UserDefaults) {
        let names = ["cloud-prefs-suite-\(UUID().uuidString)", "cloud-prefs-standard-\(UUID().uuidString)"]
        addTeardownBlock { names.forEach { UserDefaults().removePersistentDomain(forName: $0) } }
        return (try XCTUnwrap(UserDefaults(suiteName: names[0])), try XCTUnwrap(UserDefaults(suiteName: names[1])))
    }

    private func entry(_ byte: UInt8?, at time: TimeInterval, writer: String = "phone") -> VividCloudPreference {
        VividCloudPreference(value: byte.map { Data([$0]) }, modifiedAt: Date(timeIntervalSince1970: time), writer: writer)
    }

    /// Finding 01. The Tab Bar switches are edited in the standard defaults
    /// only. After another device's value was written to both stores, the
    /// App Group copy went stale and the next upload carried it.
    func testTabBarSwitchChangedAfterARemoteValueIsWhatUploads() throws {
        let (suite, standard) = try stores()
        let scope = Data("server|profile".utf8).base64EncodedString()
        for base in ["vivid.mobile.showCalendarTab", "vivid.mobile.showLiveTab", "vivid.mobile.showDownloadsTab", "vivid.mobile.swapMenuUtilities"] {
            let key = "\(base).profile.\(scope)"
            XCTAssertTrue(VividCloudPreferencePolicy.isAppStorageDefault(key))
            // A value from another device is written to both stores.
            suite.set(true, forKey: key)
            standard.set(true, forKey: key)
            // The person flips the switch, then flips it back, then off again.
            for flipped in [false, true, false] {
                standard.set(flipped, forKey: key)
                let read = VividCloudPreferencePolicy.storedDefault(key, suite: suite, standard: standard) as? Bool
                XCTAssertEqual(read, flipped, base)
                XCTAssertEqual(suite.object(forKey: key) as? Bool, flipped, "the mirror is repaired")
            }
            // Only one store holds it: an older build's value is still read.
            standard.removeObject(forKey: key)
            suite.set(true, forKey: key)
            XCTAssertEqual(VividCloudPreferencePolicy.storedDefault(key, suite: suite, standard: standard) as? Bool, true)
        }
        // Every other synced default still reads the App Group copy first.
        let layout = "tvos.homeCards.v1.server.profile"
        XCTAssertFalse(VividCloudPreferencePolicy.isAppStorageDefault(layout))
        suite.set("group", forKey: layout)
        standard.set("standard", forKey: layout)
        XCTAssertEqual(VividCloudPreferencePolicy.storedDefault(layout, suite: suite, standard: standard) as? String, "group")
        XCTAssertEqual(suite.string(forKey: layout), "group")
    }

    /// Finding 02. Emby and Jellyfin answer every setting on the device, so
    /// one read is enough. On Silo the server's part may fail without
    /// taking the on-device menu and cards with it.
    @MainActor
    func testSiloServerFailureStillReturnsTheInterfaceRows() async throws {
        let keys: [SettingKey] = [.navPrimaryMenu, .uiCardPresentation, .catalogMetadataLanguage]
        func row(_ key: SettingKey) -> EffectiveSettingValue {
            EffectiveSettingValue(key: key.rawValue, value: .string(key.rawValue), source: .contractDefault)
        }
        var asked: [[SettingKey]] = []
        let offline: ([SettingKey]) async throws -> [EffectiveSettingValue] = { keys in
            asked.append(keys)
            guard keys.allSatisfy({ SiloLocalInterfaceSettings.owns($0) }) else { throw URLError(.notConnectedToInternet) }
            return keys.map(row)
        }
        let silo = try await VividCloudPreferencePolicy.sharedSettingRows(keys: keys, serverId: "silo", fetch: offline)
        XCTAssertEqual(Set(silo.map(\.key)), ["nav.primary_menu", "ui.card_presentation"])
        XCTAssertEqual(asked.count, 2, "the interface settings are read apart from the server's")

        let online = try await VividCloudPreferencePolicy.sharedSettingRows(keys: keys, serverId: "silo") { $0.map(row) }
        XCTAssertEqual(Set(online.map(\.key)), Set(keys.map(\.rawValue)))

        // Other providers keep one read, and its failure is still reported.
        asked = []
        do {
            _ = try await VividCloudPreferencePolicy.sharedSettingRows(keys: keys, serverId: "emby:server", fetch: offline)
            XCTFail("An Emby read that fails must throw")
        } catch {}
        XCTAssertEqual(asked, [keys])
    }

    /// Finding 03. The menu and card entries are named per device family.
    @MainActor
    func testMenuAndCardEntriesAreNamedPerDeviceFamily() {
        for server in ["silo", "emby:server"] {
            for key in ["nav.primary_menu", "ui.card_presentation"] {
                let shared = VividCloudPreferences.settingName(serverId: server, profileId: "p", key: key)
                let names = ["mobile", "tablet", "tv"].map {
                    VividCloudPreferences.settingName(serverId: server, profileId: "p", key: key, family: $0)
                }
                XCTAssertEqual(Set(names + [shared]).count, 4, "\(server) \(key)")
                // Deleting a profile matches its entries by this prefix.
                for name in names { XCTAssertTrue(name.hasPrefix(shared + "|")) }
            }
            // Settings that follow the profile keep the name they always had.
            XCTAssertEqual(
                VividCloudPreferences.settingName(serverId: server, profileId: "p", key: "catalog.metadata_language", family: "tv"),
                VividCloudPreferences.settingName(serverId: server, profileId: "p", key: "catalog.metadata_language"))
        }
        // The names older builds wrote are unchanged, so their data stays readable.
        XCTAssertEqual(VividCloudPreferences.settingName(serverId: "emby:server", profileId: "p", key: "nav.primary_menu"),
                       "setting|" + Data("emby:server|p".utf8).base64EncodedString() + "|nav.primary_menu")
        XCTAssertEqual(VividCloudPreferences.settingName(serverId: "silo", profileId: "p", key: "nav.primary_menu"),
                       "vivid-setting|" + Data("silo|p".utf8).base64EncodedString() + "|nav.primary_menu")
    }

    /// Finding 03, the migration. The entry older builds shared between
    /// every kind of device seeds a family once, and never replaces a
    /// different menu this device already has.
    func testSharedMenuEntrySeedsAFamilyOnceAndKeepsADifferentLocalMenu() {
        let now = Date(timeIntervalSince1970: 500)
        let phoneMenu = Data([1]), tvMenu = Data([2]), defaultMenu = Data([0])
        let shared = VividCloudPreference(value: tvMenu, modifiedAt: Date(timeIntervalSince1970: 200), writer: "tv")
        func capture(_ value: Data, scope: SettingScope?, observed: Data? = nil, entry: VividCloudPreference? = nil,
                     legacy: VividCloudPreference?) -> (entry: VividCloudPreference?, observed: Data?) {
            VividCloudPreferencePolicy.capturedSetting(value: value, scope: scope, observed: observed, edited: false,
                                                       entry: entry, legacy: legacy, now: now, writer: "me")
        }

        // An Apple TV that last wrote the shared entry keeps it, date included.
        let tv = capture(tvMenu, scope: .profileClient, legacy: shared)
        XCTAssertEqual(tv.entry, shared)

        // An iPhone whose own menu differs keeps that menu. It gets the
        // lowest priority, as an untouched menu always has.
        let phone = capture(phoneMenu, scope: .profileClient, legacy: shared)
        XCTAssertEqual(phone.entry, VividCloudPreference(value: phoneMenu, modifiedAt: .distantPast, writer: "me"))
        XCTAssertEqual(phone.observed, phoneMenu)

        // A device with no menu of its own takes the shared one, once.
        let fresh = capture(defaultMenu, scope: nil, legacy: shared)
        XCTAssertEqual(fresh.entry, shared)
        XCTAssertEqual(fresh.observed, defaultMenu)

        // After that the shared entry is never read again, whatever an
        // older build on another device writes to it.
        let later = VividCloudPreference(value: Data([7]), modifiedAt: Date(timeIntervalSince1970: 900), writer: "old-tv")
        let second = capture(phoneMenu, scope: .profileClient, observed: phoneMenu, entry: phone.entry, legacy: later)
        XCTAssertEqual(second.entry, phone.entry)

        // A removed profile's shared entry seeds nothing.
        let removed = VividCloudPreference(value: nil, modifiedAt: Date(timeIntervalSince1970: 200), writer: "tv")
        XCTAssertNil(capture(defaultMenu, scope: nil, legacy: removed).entry)

        // Settings that follow the profile have no shared entry to migrate.
        XCTAssertNil(capture(defaultMenu, scope: nil, legacy: nil).entry)
    }

    func testLegacyObservationCannotPromoteAnUneditedFamilyRow() {
        let shared = entry(2, at: 100)
        let remote = entry(3, at: 200)
        let value = Data([1])
        // Older builds could observe a device override that has since gone.
        for edited in [false, true] {
            let captured = VividCloudPreferencePolicy.capturedSetting(
                value: value, scope: .profileClient, observed: nil, edited: edited, entry: nil,
                legacy: shared, now: Date(timeIntervalSince1970: 300), writer: "phone")
            XCTAssertEqual(captured.observed, value)
            XCTAssertEqual(captured.entry, edited ? entry(1, at: 300) :
                VividCloudPreference(value: value, modifiedAt: .distantPast, writer: "phone"))
            let winner = VividCloudPreferencePolicy.merge(captured.entry.map { ["menu": $0] } ?? [:], ["menu": remote])
            XCTAssertEqual(winner["menu"], edited ? captured.entry : remote)
        }
    }

    @MainActor
    func testEditDuringFetchKeepsTheMarkerAndSkipsTheStaleRow() async throws {
        let (defaults, _) = try stores()
        for server in ["silo", "emby:server", "jellyfin:server"] {
            let identity = HTTPRequestIdentity(serverId: server, serverURL: "http://test.invalid",
                                               profileId: "p", clientFamily: "mobile")
            let key = SettingKey.navPrimaryMenu
            let name = VividCloudPreferences.settingName(serverId: server, profileId: "p", key: key.rawValue, family: "mobile")
            // A second save leaves an already set Boolean marker unchanged.
            VividCloudPreferences.noteSettingEdit(identity, key: key, defaults: defaults)
            let rows = try await VividCloudPreferencePolicy.sharedSettingRows(
                keys: [key, .catalogMetadataLanguage], serverId: server
            ) { keys in
                let snapshot = keys.map { EffectiveSettingValue(key: $0.rawValue, value: .string("old"), source: .contractDefault) }
                if keys.contains(.catalogMetadataLanguage) {
                    VividCloudPreferences.noteSettingEdit(identity, key: key, defaults: defaults)
                }
                return snapshot
            }
            XCTAssertEqual(rows.map(\.key), [SettingKey.catalogMetadataLanguage.rawValue])
            XCTAssertTrue(defaults.bool(forKey: "vivid.cloud.edited." + name))
            let next = try await VividCloudPreferencePolicy.sharedSettingRows(keys: [key], serverId: server) { _ in
                [EffectiveSettingValue(key: key.rawValue, value: .string("new"), source: .contractDefault)]
            }
            XCTAssertEqual(next.first?.value, .string("new"))
        }
    }

    /// Finding 04. A menu changed before this device ever observed it must
    /// beat an older value from another device.
    func testAMenuEditedBeforeTheFirstObservationBeatsAnOlderRemoteValue() {
        let now = Date(timeIntervalSince1970: 500)
        let name = "setting|scope|nav.primary_menu|mobile"
        let remote = entry(2, at: 200, writer: "other")
        func merged(edited: Bool, entry: VividCloudPreference?) -> VividCloudPreference? {
            let captured = VividCloudPreferencePolicy.capturedSetting(
                value: Data([1]), scope: .profileClient, observed: nil, edited: edited, entry: entry, now: now, writer: "me")
            XCTAssertEqual(captured.observed, Data([1]))
            return VividCloudPreferencePolicy.merge(captured.entry.map { [name: $0] } ?? [:], [name: remote])[name]
        }
        let mine = VividCloudPreference(value: Data([1]), modifiedAt: now, writer: "me")
        // The vault's entry had already arrived for this inactive profile.
        XCTAssertEqual(merged(edited: true, entry: remote), mine)
        // Nothing had arrived yet: the edit is still dated, not a bootstrap value.
        XCTAssertEqual(merged(edited: true, entry: nil), mine)
        // An untouched installation keeps the lowest priority.
        XCTAssertEqual(merged(edited: false, entry: remote), remote)
        XCTAssertEqual(merged(edited: false, entry: nil), remote)
        // An edit that ends on the value already recorded is still the person's choice.
        let same = VividCloudPreferencePolicy.capturedSetting(
            value: Data([2]), scope: .profileClient, observed: Data([2]), edited: true, entry: remote, now: now, writer: "me")
        XCTAssertEqual(same.entry, VividCloudPreference(value: Data([2]), modifiedAt: now, writer: "me"))
    }

    /// Finding 04. The mark is kept per server, profile and device family.
    @MainActor
    func testASettingEditIsMarkedForItsOwnProfileAndFamily() throws {
        let (defaults, _) = try stores()
        let identity = HTTPRequestIdentity(serverId: "emby:server", serverURL: "http://test.invalid", profileId: "p", clientFamily: "tv")
        VividCloudPreferences.noteSettingEdit(identity, key: .navPrimaryMenu, defaults: defaults)
        let name = VividCloudPreferences.settingName(serverId: "emby:server", profileId: "p", key: "nav.primary_menu", family: "tv")
        XCTAssertEqual(defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("vivid.cloud.edited.") },
                       ["vivid.cloud.edited." + name])
    }

    /// Finding E. A device's own override is neither sent as the family's
    /// value nor replaced by it.
    func testADeviceOverrideStaysOnItsDevice() {
        let family = entry(1, at: 100)
        let observed = Data([1])
        let captured = VividCloudPreferencePolicy.capturedSetting(
            value: Data([9]), scope: .profileDevice, observed: observed, edited: false, entry: family, writer: "me")
        XCTAssertEqual(captured.entry, family, "the override is not recorded as an edit")
        XCTAssertEqual(captured.observed, observed, "nor as the baseline for the family's value")
        let unseen = VividCloudPreferencePolicy.capturedSetting(
            value: Data([9]), scope: .profileDevice, observed: nil, edited: false, entry: nil,
            legacy: family, writer: "me")
        XCTAssertNil(unseen.entry, "an override seeds nothing elsewhere")
        XCTAssertNil(unseen.observed)

        // Clearing the override reveals the family's unchanged value: no new edit.
        let revealed = VividCloudPreferencePolicy.capturedSetting(
            value: Data([1]), scope: .profileClient, observed: captured.observed, edited: false,
            entry: captured.entry, writer: "me")
        XCTAssertEqual(revealed.entry, family)

        // A value from the vault is never written to a device's own row.
        XCTAssertNil(VividCloudPreferencePolicy.settingWriteScope(row: .profileDevice, default: .profileClient))
        XCTAssertNil(VividCloudPreferencePolicy.settingWriteScope(row: nil, default: .profileDevice))
        XCTAssertEqual(VividCloudPreferencePolicy.settingWriteScope(row: .profileClient, default: .profile), .profileClient)
        XCTAssertEqual(VividCloudPreferencePolicy.settingWriteScope(row: nil, default: .profileClient), .profileClient)
        // A profile row is still rewritten at the setting's own scope, as before.
        XCTAssertEqual(VividCloudPreferencePolicy.settingWriteScope(row: .profile, default: .profileClient), .profileClient)
        XCTAssertEqual(VividCloudPreferencePolicy.settingWriteScope(row: .profile, default: .profile), .profile)
        XCTAssertEqual(VividCloudPreferencePolicy.settingWriteScope(row: .account, default: .profile), .account)
        XCTAssertNil(VividCloudPreferencePolicy.settingWriteScope(row: .profileLibrary, default: .profile))
    }

    /// Finding C. Preferences can arrive before the household record that
    /// holds their profile. They must be written once the profile arrives,
    /// and never read as deleted in between.
    func testPreferencesReceivedBeforeTheirProfileAreAppliedWhenItArrives() throws {
        let names = ["defaults|tvos.homeSections.v2.server.member", "defaults|tvos.homeCards.v1.server.member.captions",
                     "defaults|vivid.mobile.showCalendarTab.profile.c2VydmVyfG1lbWJlcg==",
                     "keychain|vivid.cloud.credential.seerr.c2VydmVyfG1lbWJlcg=="]
        let remote = Dictionary(uniqueKeysWithValues: names.enumerated().map { ($1, entry(UInt8($0 + 1), at: 100, writer: "tv")) })
        let mine = "defaults|tvos.homeCards.v1.server.owner"
        let own = [mine: entry(9, at: 50)]
        func capture(_ ledger: [String: VividCloudPreference], stored: (String) -> Data?) -> [String: VividCloudPreference] {
            var result = ledger
            for name in names {
                result[name] = VividCloudPreferencePolicy.capturedDefault(
                    stored(name), previous: ledger[name], isHomeLayout: HomeLayoutSync.matches(name),
                    bootstrap: false, writer: "phone")
            }
            return result
        }

        // First pass: the household record can't be read, so the member isn't saved here.
        let firstMerge = VividCloudPreferencePolicy.merge(own, remote)
        XCTAssertEqual(Set(firstMerge.keys), Set(names + [mine]), "the vault keeps every entry")
        var ledger = VividCloudPreferencePolicy.ledger(firstMerge, local: own) { _ in false }
        XCTAssertEqual(Set(ledger.keys), [mine])

        // The member signs in here by hand before the record is readable:
        // nothing is stored for them yet, and that is not a deletion.
        XCTAssertEqual(capture(ledger) { _ in nil }, ledger)

        // Second pass: the member arrives, and every value is written.
        let secondMerge = VividCloudPreferencePolicy.merge(ledger, remote)
        for name in names {
            XCTAssertTrue(VividCloudPreferencePolicy.installsDefault(
                try XCTUnwrap(secondMerge[name]), ledger: ledger[name], newlyEligible: true, stored: nil), name)
        }
        ledger = VividCloudPreferencePolicy.ledger(secondMerge, local: ledger) { _ in true }
        XCTAssertEqual(ledger, secondMerge)

        // Third pass: quiet. Nothing is written again and nothing is deleted.
        XCTAssertEqual(capture(ledger) { remote[$0]?.value }, ledger)
        for name in names {
            XCTAssertFalse(VividCloudPreferencePolicy.installsDefault(
                try XCTUnwrap(ledger[name]), ledger: ledger[name], newlyEligible: false, stored: remote[name]?.value))
        }

        // A real reset afterwards is still a deletion that travels.
        let reset = capture(ledger) { $0 == names[1] ? nil : remote[$0]?.value }
        XCTAssertNil(reset[names[1]]?.value)
        XCTAssertNotNil(reset[names[1]])
        XCTAssertGreaterThan(try XCTUnwrap(reset[names[1]]).modifiedAt, try XCTUnwrap(remote[names[1]]).modifiedAt)
        XCTAssertEqual(reset[names[0]], remote[names[0]])
    }

    /// Finding C, for a ledger an earlier build already filled before the
    /// profile was saved here: the missing value is still written.
    func testAnEntryAnEarlierBuildReceivedTooEarlyIsStillApplied() {
        let received = entry(1, at: 100, writer: "tv")
        XCTAssertTrue(VividCloudPreferencePolicy.installsDefault(received, ledger: received, newlyEligible: true, stored: nil))
        // Not over a value already here, a deletion, or for a profile that was already saved.
        XCTAssertFalse(VividCloudPreferencePolicy.installsDefault(received, ledger: received, newlyEligible: true, stored: Data([5])))
        XCTAssertFalse(VividCloudPreferencePolicy.installsDefault(received, ledger: received, newlyEligible: false, stored: nil))
        let deleted = entry(nil, at: 100, writer: "tv")
        XCTAssertFalse(VividCloudPreferencePolicy.installsDefault(deleted, ledger: deleted, newlyEligible: true, stored: nil))
        // Entries this device already kept, and other kinds of entry, stay in the ledger.
        let kept = ["defaults|gone": received, "accountOrder": received, "setting|x|nav.primary_menu": received,
                    "homeScope|id": received, "watchlist|x": received]
        XCTAssertEqual(VividCloudPreferencePolicy.ledger(kept, local: ["defaults|gone": received]) { _ in false }, kept)
    }

    /// Finding K. A default changed or reset while the merge waited is
    /// read again, so a newer value from another device can't replace it.
    func testADefaultChangedWhileTheMergeWaitedBeatsTheVaultsCopy() {
        let key = "tvos.homeCards.v1.server.profile.captions"
        let name = "defaults|" + key
        let tab = "vivid.mobile.showCalendarTab.profile.c2VydmVyfHByb2ZpbGU="
        let untouched = "tvos.homeSpotlight.v1.server.profile"
        let keys: Set<String> = [key, tab, untouched]
        let ledger = Dictionary(uniqueKeysWithValues: keys.map { ("defaults|" + $0, entry(1, at: 100)) })
        let remote = Dictionary(uniqueKeysWithValues: keys.map { ("defaults|" + $0, entry(2, at: 200, writer: "tv")) })
        let captured = VividCloudPreferencePolicy.Capture(entries: ledger, keys: keys, editCount: { _ in 0 })
        let now = Date(timeIntervalSince1970: 300)
        var stored: [String: Data?] = [key: Data([3]), tab: nil, untouched: Data([1])]
        func resume(_ ledger: [String: VividCloudPreference], _ captured: VividCloudPreferencePolicy.Capture,
                    at now: Date) -> [String: VividCloudPreference] {
            let local = VividCloudPreferencePolicy.refreshingEditedDefaults(
                ledger, captured: captured, keys: keys, writer: "phone", now: now) { stored[$0] ?? nil }
            return VividCloudPreferencePolicy.merge(local, remote)
        }
        var merged = resume(ledger, captured, at: now)
        // Changed while the merge waited: the edit wins, dated now.
        XCTAssertEqual(merged[name], VividCloudPreference(value: Data([3]), modifiedAt: now, writer: "phone"))
        // Reset to no value while the merge waited: the reset wins too.
        XCTAssertEqual(merged["defaults|" + tab], VividCloudPreference(value: nil, modifiedAt: now, writer: "phone"))
        // Untouched since the capture: the vault's newer value still wins.
        XCTAssertEqual(merged["defaults|" + untouched], remote["defaults|" + untouched])
        stored[untouched] = Data([2])

        // A second, quiet sync dates nothing again.
        let quiet = VividCloudPreferencePolicy.Capture(entries: merged, keys: keys, editCount: { _ in 0 })
        merged = resume(merged, quiet, at: Date(timeIntervalSince1970: 400))
        XCTAssertEqual(merged[name]?.modifiedAt, now)
        XCTAssertEqual(merged["defaults|" + tab]?.modifiedAt, now)

        // A value the ledger already holds, such as a cleanup's deletion or
        // one the defaults observer captured meanwhile, is not dated again.
        let cleanup = VividCloudPreference(value: nil, modifiedAt: Date(timeIntervalSince1970: 250), writer: "phone")
        let afterCleanup = VividCloudPreferencePolicy.refreshingEditedDefaults(
            [name: cleanup], captured: captured, keys: keys, writer: "phone", now: now) { _ in nil }
        XCTAssertEqual(afterCleanup[name], cleanup)

        // A profile that arrived after the capture wasn't read by it, so
        // its missing values are not resets.
        let late = VividCloudPreferencePolicy.refreshingEditedDefaults(
            [:], captured: .init(entries: [:], keys: [], editCount: { _ in 0 }), keys: keys, writer: "phone", now: now) { _ in Data([8]) }
        XCTAssertTrue(late.isEmpty)
    }

    @MainActor
    func testEmptyCapturePreservesBothSavedOrders() throws {
        let keychain = SharedKeychain(service: "cloud-order-\(UUID().uuidString)", accessGroup: nil)
        defer { keychain.delete("vivid.cloud.preferences.ledger.v1") }
        let preferences = VividCloudPreferences(keychain: keychain)
        let a = TVSavedAccount(id: "a", serverID: "s", userID: "a", username: "a", profile: nil, requiresLogin: false)
        let member = TVSavedAccount(id: "m", serverID: "s", userID: "a", username: "m", profile: nil,
                                    requiresLogin: false, siloProfileID: "m")
        try preferences.setAccountOrder([member, a])
        let saved = try preferences.capture(accounts: [member, a]).entries
        XCTAssertNotNil(saved[VividCloudAccountOrder.legacyKey]?.value)
        XCTAssertNotNil(saved[VividCloudAccountOrder.fullKey]?.value)
        XCTAssertEqual(try preferences.capture(accounts: []).entries, saved)
    }

    @MainActor
    func testDeletionFiltersTheWinningOrderWithoutDatingAMove() throws {
        let keychain = SharedKeychain(service: "cloud-order-\(UUID().uuidString)", accessGroup: nil)
        defer { keychain.delete("vivid.cloud.preferences.ledger.v1") }
        let preferences = VividCloudPreferences(keychain: keychain)
        func account(_ id: String) -> TVSavedAccount {
            TVSavedAccount(id: id, serverID: "s", userID: id, username: id, profile: nil, requiresLogin: false)
        }
        let a = account("a"), b = account("b"), removed = account("removed")
        let key = VividCloudAccountIdentity.key(for:)
        let captured = try preferences.capture(accounts: [a, removed, b])
        let date = Date(timeIntervalSince1970: 200)
        try preferences.removeAccountPreferences(removed, deletedAt: date)
        func order(_ ids: [String]) throws -> VividCloudPreference {
            VividCloudPreference(value: try JSONEncoder().encode(ids), modifiedAt: date, writer: "other")
        }
        let legacy = VividCloudAccountOrder.legacyKey, full = VividCloudAccountOrder.fullKey
        let remote = [legacy: try order([key(b), key(a)]), full: try order([key(b), "member", key(removed), key(a)])]
        let merged = try preferences.reconcile(remote, accounts: [a, b], captured: captured,
                                               deletedAccounts: [key(removed)])
        XCTAssertEqual(merged[legacy], remote[legacy])
        XCTAssertEqual(merged[full], try order([key(b), "member", key(a)]))
        XCTAssertEqual(try preferences.capture(accounts: [b, a]).entries[legacy], remote[legacy])
    }

    func testNewProfileCanMoveAheadOfStoredProfilesInBothOrders() {
        func account(_ id: String) -> TVSavedAccount {
            TVSavedAccount(id: id, serverID: "s", userID: id, username: id, profile: nil, requiresLogin: false)
        }
        let a = account("a"), b = account("b"), new = account("new")
        let key = VividCloudAccountIdentity.key(for:)
        let moved = VividCloudAccountOrder.values(for: [new, a, b], storedLegacy: [key(a), key(b)],
                                                 storedFull: [key(a), "member", key(b)])
        XCTAssertEqual(moved.legacy, [key(new), key(a), key(b)])
        XCTAssertEqual(moved.full, [key(new), "member", key(a), key(b)])
    }

    /// Finding N. Two devices that each hold a different eight of nine
    /// profiles must stop rewriting the order with their own partial list.
    func testPassiveSyncKeepsProfilesThisDeviceDoesNotHoldInPlace() {
        let all = (1...9).map { "p\($0)" }
        func accounts(_ ids: [String], members: Set<String> = []) -> [TVSavedAccount] {
            ids.map { TVSavedAccount(id: $0, serverID: "server", userID: $0, username: $0, profile: nil,
                                     requiresLogin: false, siloProfileID: members.contains($0) ? "member" : nil) }
        }
        func identities(_ ids: [String], members: Set<String> = []) -> [String] {
            accounts(ids, members: members).map { VividCloudAccountIdentity.key(for: $0) }
        }
        var stored = identities(all)
        // Alternating syncs from two devices with different subsets converge.
        for subset in [Array(all.dropLast()), Array(all.dropFirst()), Array(all.dropLast()), Array(all.dropFirst())] {
            let order = VividCloudAccountOrder.values(for: accounts(subset), storedLegacy: stored, storedFull: nil)
            XCTAssertEqual(order.legacy, stored, "a passive sync must not rewrite the order")
            XCTAssertNil(order.full)
            stored = order.legacy
        }
        // One explicit move on the device without p9: p9 keeps its place.
        let moved = ["p2", "p1"] + all.dropFirst(2).dropLast()
        stored = VividCloudAccountOrder.values(for: accounts(moved), storedLegacy: stored, storedFull: nil).legacy
        XCTAssertEqual(stored, identities(["p2", "p1"] + all.dropFirst(2)))
        // A genuine deletion (the ledger drops the identity) stays deleted.
        let p3 = identities(["p3"])[0]
        stored.removeAll { $0 == p3 }
        let remaining = moved.filter { $0 != "p3" }
        XCTAssertEqual(VividCloudAccountOrder.values(for: accounts(remaining), storedLegacy: stored, storedFull: nil).legacy, stored)
        // A profile added here goes last.
        let added = VividCloudAccountOrder.values(for: accounts(remaining + ["new"]), storedLegacy: stored, storedFull: nil).legacy
        XCTAssertEqual(added, stored + identities(["new"]))
        // With nothing stored, the order is this device's own.
        XCTAssertEqual(VividCloudAccountOrder.values(for: accounts(moved), storedLegacy: nil, storedFull: nil).legacy,
                       identities(moved))
    }

    /// Finding N. A device that can't see any household member must not
    /// delete the order that places them.
    func testTheHouseholdOrderSurvivesADeviceThatCannotSeeItsMembers() {
        func account(_ id: String, member: Bool = false) -> TVSavedAccount {
            TVSavedAccount(id: id, serverID: "server", userID: member ? "owner" : id, username: id, profile: nil,
                           requiresLogin: false, siloProfileID: member ? id : nil)
        }
        let a = account("a"), b = account("b"), kid = account("kid", member: true)
        let key = VividCloudAccountIdentity.key(for:)
        let full = [key(a), key(kid), key(b)]
        // The household record is unreadable: only a and b are saved here.
        let partial = VividCloudAccountOrder.values(for: [a, b], storedLegacy: [key(a), key(b)], storedFull: full)
        XCTAssertEqual(partial.full, full)
        // Moving b first here keeps the member's place.
        let moved = VividCloudAccountOrder.values(for: [b, a], storedLegacy: [key(a), key(b)], storedFull: full)
        XCTAssertEqual(moved.legacy, [key(b), key(a)])
        XCTAssertEqual(moved.full, [key(b), key(kid), key(a)])
        // With the member saved here, its own order is used as before.
        XCTAssertEqual(VividCloudAccountOrder.values(for: [kid, a, b], storedLegacy: nil, storedFull: full).full,
                       [key(kid), key(a), key(b)])
        // Once the last member is really deleted, the full order goes.
        XCTAssertNil(VividCloudAccountOrder.values(for: [a, b], storedLegacy: [key(a), key(b)],
                                                   storedFull: [key(a), key(b)]).full)
        XCTAssertNil(VividCloudAccountOrder.values(for: [a, b], storedLegacy: nil, storedFull: nil).full)
    }
}

// MARK: - Credential sync safety

extension VividCloudPreferenceTests {
    /// Finding 12. Keychain can be unreadable for a moment. Reading the
    /// Seerr connection as missing then must not become a disconnect that
    /// every other device applies.
    @MainActor
    func testASeerrConnectionThatCannotBeReadIsNotADisconnect() throws {
        let name = "keychain|" + VividCloudPreferences.credentialKey("seerr", server: "server", profile: "profile")
        let saved = VividCloudPreference(value: Data("connection".utf8), modifiedAt: Date(timeIntervalSince1970: 10), writer: "phone")
        let now = Date(timeIntervalSince1970: 20)
        XCTAssertTrue(VividCloudPreferencePolicy.isPluginCredential(name))
        let captured = VividCloudPreferencePolicy.capturedCredential(
            name, observed: nil, previous: saved, bootstrap: false, now: now, writer: "tv")
        XCTAssertEqual(captured, saved)
        XCTAssertEqual(VividCloudPreferencePolicy.merge([name: try XCTUnwrap(captured)], [name: saved])[name], saved)
        // The device then restores its copy from the ledger.
        XCTAssertTrue(VividCloudPreferencePolicy.needsCredentialRestore(saved, stored: nil))
        // Never configured: still no entry.
        XCTAssertNil(VividCloudPreferencePolicy.capturedCredential(name, observed: nil, previous: nil, bootstrap: false, writer: "tv"))
        // A connection saved by an earlier build is still picked up.
        XCTAssertEqual(
            VividCloudPreferencePolicy.capturedCredential(name, observed: saved.value, previous: nil, bootstrap: false, now: now, writer: "tv"),
            VividCloudPreference(value: saved.value, modifiedAt: now, writer: "tv"))

        // MDBList and OpenSubtitles keep the same protection.
        for plugin in ["keychain|vivid.mdblist.key.v1.scope", "keychain|vivid.opensubtitles.key.v1.scope"] {
            XCTAssertEqual(VividCloudPreferencePolicy.capturedCredential(
                plugin, observed: nil, previous: saved, bootstrap: false, now: now, writer: "tv"), saved)
        }
        // The retired TMDb key is still recorded as gone once it is deleted.
        let tmdb = "keychain|" + VividCloudPreferences.credentialKey("tmdb", server: "server", profile: "profile")
        XCTAssertEqual(
            VividCloudPreferencePolicy.capturedCredential(tmdb, observed: nil, previous: saved, bootstrap: false, now: now, writer: "tv"),
            VividCloudPreference(value: nil, modifiedAt: now, writer: "tv"))
    }

    /// Finding 12. Connecting and disconnecting are recorded as they
    /// happen, so a real disconnect still reaches the other devices.
    func testAnExplicitSeerrDisconnectStillTravelsAndCanBeUndone() throws {
        let name = "keychain|vivid.cloud.credential.seerr.scope"
        let saved = VividCloudPreference(value: Data("old".utf8), modifiedAt: Date(timeIntervalSince1970: 10), writer: "phone")
        var stored: String? = "old"
        var persisted: [VividCloudPreference] = []
        func commit(_ value: String?, at time: TimeInterval, readFails: Bool = false, saveFails: Bool = false) throws -> VividCloudPreference {
            try VividCloudPreferencePolicy.commitCredential(
                value, now: Date(timeIntervalSince1970: time), writer: "phone",
                read: {
                    if readFails { throw KeychainReadFailure(status: errSecInteractionNotAllowed) }
                    return stored
                },
                write: { stored = $0; return true }, delete: { stored = nil; return true },
                persist: {
                    if saveFails { throw ServerRegistryError.persistenceFailed }
                    persisted.append($0)
                })
        }

        // Keychain can't be read: nothing is written, deleted or recorded.
        XCTAssertThrowsError(try commit(nil, at: 20, readFails: true))
        XCTAssertEqual(stored, "old")
        // Before the fix, the failed ledger save then rolled back to "no
        // credential", deleting the one it couldn't read.
        XCTAssertThrowsError(try commit("new", at: 20, readFails: true, saveFails: true))
        XCTAssertEqual(stored, "old")
        XCTAssertTrue(persisted.isEmpty)

        // The ledger can't be saved: the credential is put back.
        XCTAssertThrowsError(try commit(nil, at: 20, saveFails: true))
        XCTAssertEqual(stored, "old")

        // A disconnect that succeeds is a dated deletion that beats the saved copy.
        let disconnected = try commit(nil, at: 30)
        XCTAssertNil(stored)
        XCTAssertEqual(disconnected, VividCloudPreference(value: nil, modifiedAt: Date(timeIntervalSince1970: 30), writer: "phone"))
        XCTAssertEqual(VividCloudPreferencePolicy.merge([name: disconnected], [name: saved])[name], disconnected)
        // A later capture that reads nothing keeps the deletion as it is.
        XCTAssertEqual(VividCloudPreferencePolicy.capturedCredential(
            name, observed: nil, previous: disconnected, bootstrap: false, writer: "phone"), disconnected)

        // Connecting again beats the deletion.
        let reconnected = try commit("new", at: 40)
        XCTAssertEqual(stored, "new")
        XCTAssertEqual(VividCloudPreferencePolicy.merge([name: reconnected], [name: disconnected])[name], reconnected)
        XCTAssertEqual(persisted, [disconnected, reconnected])
    }
}

// MARK: - Profile removal cleanup

extension VividCloudPreferenceTests {
    /// Finding 07. Removing a profile removes what sync last observed for
    /// its settings, and any edit mark, so a profile added again starts
    /// clean. Other profiles' observations stay.
    @MainActor
    func testRemovingAProfileForgetsWhatSyncObservedForIt() throws {
        let name = "cloud-observations-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        func keys(server: String, profile: String) -> [String] {
            let menu = VividCloudPreferences.settingName(serverId: server, profileId: profile, key: "nav.primary_menu", family: "mobile")
            let shared = VividCloudPreferences.settingName(serverId: server, profileId: profile, key: "nav.primary_menu")
            let language = VividCloudPreferences.settingName(serverId: server, profileId: profile, key: "catalog.metadata_language")
            return ["vivid.cloud.observed." + menu, "vivid.cloud.observed." + shared, "vivid.cloud.observed." + language,
                    "vivid.cloud.edited." + menu]
        }
        let removed = keys(server: "silo", profile: "a") + keys(server: "emby:server", profile: "a")
        let kept = keys(server: "silo", profile: "b") + keys(server: "silo", profile: "ab") + keys(server: "other", profile: "a")
        for key in removed + kept { defaults.set(Data([1]), forKey: key) }
        defaults.set(true, forKey: "vivid.unrelated")

        VividCloudPreferences.forgetSettingObservations(serverID: "silo", profileID: "a", defaults: defaults)
        VividCloudPreferences.forgetSettingObservations(serverID: "emby:server", profileID: "a", defaults: defaults)

        for key in removed { XCTAssertNil(defaults.object(forKey: key), key) }
        for key in kept { XCTAssertNotNil(defaults.object(forKey: key), key) }
        XCTAssertTrue(defaults.bool(forKey: "vivid.unrelated"))
    }

    /// Finding I. Disconnecting OpenSubtitles on another device removes the
    /// files remembered for that profile here, and only for that profile.
    @MainActor
    func testADisconnectFromAnotherDeviceForgetsThatProfilesSubtitleFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("os-memory-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let memory = OpenSubtitlesSelectionMemory(directory: directory)
        let result = OpenSubtitleResult(id: 7, name: "file", language: "en", hearingImpaired: false)
        for scope in ["scope-a", "scope-b"] {
            memory.remember(result, data: Data("1".utf8), scope: scope, contentID: "item", fileID: 1)
        }
        let name = "keychain|vivid.opensubtitles.key.v1.scope-a"
        let saved = VividCloudPreference(value: Data("key".utf8), modifiedAt: Date(timeIntervalSince1970: 10), writer: "tv")
        let disconnected = VividCloudPreference(value: nil, modifiedAt: Date(timeIntervalSince1970: 20), writer: "tv")

        // A key that merely couldn't be read keeps its entry: nothing to clear.
        XCTAssertNil(VividCloudPreferencePolicy.disconnectedSubtitleScope(name, entry: saved, ledger: saved))
        // A deletion this device already holds (its own Disconnect) isn't new.
        XCTAssertNil(VividCloudPreferencePolicy.disconnectedSubtitleScope(name, entry: disconnected, ledger: disconnected))
        // Other credentials never name a subtitle scope.
        XCTAssertNil(VividCloudPreferencePolicy.disconnectedSubtitleScope(
            "keychain|vivid.mdblist.key.v1.scope-a", entry: disconnected, ledger: saved))

        let scope = try XCTUnwrap(VividCloudPreferencePolicy.disconnectedSubtitleScope(name, entry: disconnected, ledger: saved))
        XCTAssertEqual(scope, "scope-a")
        memory.clear(scope: scope)

        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("scope-a").path))
        XCTAssertNil(OpenSubtitlesSelectionMemory(directory: directory).restore(scope: "scope-a", contentID: "item", fileID: 1))
        XCTAssertNotNil(OpenSubtitlesSelectionMemory(directory: directory).restore(scope: "scope-b", contentID: "item", fileID: 1))
    }
}
