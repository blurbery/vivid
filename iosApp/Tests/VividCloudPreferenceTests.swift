import XCTest
@testable import Vivid

final class VividCloudPreferenceTests: XCTestCase {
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
    /// every hang. Those writes must not wake the capture, but every store a
    /// synced preference lives in still must.
    func testHealthMonitorWritesDoNotWakeCapture() throws {
        let health = try XCTUnwrap(AppHealthMonitor.store)
        XCTAssertFalse(health === UserDefaults.standard)
        let key = "vivid.tests.healthStoreChange"
        defer { health.removeObject(forKey: key) }
        let posted = expectation(forNotification: UserDefaults.didChangeNotification, object: health)
        health.set(UUID().uuidString, forKey: key)
        wait(for: [posted], timeout: 2)

        XCTAssertFalse(VividCloudPreferences.capturesChange(from: health))
        XCTAssertTrue(VividCloudPreferences.capturesChange(from: UserDefaults.standard))
        XCTAssertTrue(VividCloudPreferences.capturesChange(from: SharedStorage.suite))
        XCTAssertTrue(VividCloudPreferences.capturesChange(from: nil))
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
