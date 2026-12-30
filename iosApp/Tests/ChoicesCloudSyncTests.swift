import CloudKit
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Two of a person's devices keeping their choices in step through one iCloud
/// record, which is kept in memory here. No real iCloud is used.
@MainActor
final class ChoicesCloudSyncTests: XCTestCase {
    /// The record, with iCloud's rule that a save needs the latest copy.
    @MainActor private final class FakeCloud {
        var payload: Data?
        var version = 0
        var reads = 0
        var saves = 0
        var user = "someone"
        var failsToRead = false
        var failsToNameUser = false
        var failsToSave = false
        /// Runs once, as another device would, before the next save.
        var beforeSave: (() -> Void)?
        /// Runs once while a read is on its way.
        var duringRead: (() -> Void)?

        var cloud: ChoicesCloudSync.Cloud {
            .init(user: { [self] in
                if failsToNameUser { throw CKError(.networkFailure) }
                return user
            }, read: { [self] in
                reads += 1
                if failsToRead { throw CKError(.networkFailure) }
                let copy = CKRecord(recordType: "Test")
                copy["version"] = version as NSNumber
                let payload = payload
                await Task.yield()
                duringRead?()
                duringRead = nil
                return (payload, copy)
            }, save: { [self] data, copy in
                beforeSave?()
                beforeSave = nil
                if failsToSave { throw CKError(.quotaExceeded) }
                guard copy["version"] as? Int == version else { return false }
                saves += 1
                version += 1
                payload = data
                return true
            })
        }

        var record: SyncedChoicesRecord {
            get throws { try payload.map { try JSONDecoder().decode(SyncedChoicesRecord.self, from: $0) } ?? SyncedChoicesRecord() }
        }

        func write(_ record: SyncedChoicesRecord) throws {
            payload = try JSONEncoder().encode(record)
            version += 1
        }
    }

    /// One of a person's devices, with its own storage.
    @MainActor private final class Device {
        let defaults: UserDefaults
        private(set) var series: SeriesTrackPreferences
        private(set) var settings: PlayerSettings
        let scope: String
        let account: TVSavedAccount
        let id: String
        var accounts: [TVSavedAccount]
        var activeScope: String?
        var isBusy = false
        private(set) var cloudSync: ChoicesCloudSync!

        init(_ name: String, server: String, defaults: UserDefaults, cloud: FakeCloud) {
            id = name
            self.defaults = defaults
            series = SeriesTrackPreferences(defaults: defaults)
            let scope = Data("https://choices.invalid|profile|\(name)".utf8).base64EncodedString()
            self.scope = scope
            let settings = PlayerSettings(defaults: defaults, activeScope: { scope })
            self.settings = settings
            account = TVSavedAccount(id: name, serverID: server, userID: "user", username: "viewer",
                                     profile: UserProfile(id: "profile", name: "viewer", avatarEmoji: nil, hasPin: false,
                                                          isChild: false, isPrimary: true), requiresLogin: false)
            accounts = [account]
            self.cloud = cloud
            relaunch()
        }

        private let cloud: FakeCloud

        /// Starts again with only what's on disk.
        func relaunch() {
            let scope = scope
            series = SeriesTrackPreferences(defaults: defaults)
            let settings = PlayerSettings(defaults: defaults, activeScope: { scope })
            self.settings = settings
            cloudSync = ChoicesCloudSync(
                cloud: cloud.cloud, defaults: defaults, series: series, accounts: { [weak self] in self?.accounts ?? [] },
                isBusy: { [weak self] in self?.isBusy ?? true }, playerScope: { _ in scope }, activeScope: { [weak self] in self?.activeScope },
                playerSettings: { settings }, settle: .zero, spacing: .zero
            )
            series.changed = { [weak self] in self?.cloudSync.choicesChanged() }
        }

        /// The saved profiles sync, and the choices after them.
        /// `own` are the removals noted on this device.
        func sync(removals: [String: Date] = [:], own: [String: Date] = [:]) async {
            cloudSync.accountsSynchronized(removals: removals, own: own, session: cloudSync.session)
            await cloudSync.running?.value
        }

        var audio: [String: String?] { series.choices(for: id).mapValues(\.audio) }
        /// Settings read again, as the next launch would.
        var reloaded: PlayerSettings {
            let scope = scope
            return PlayerSettings(defaults: defaults, activeScope: { scope })
        }
        func remember(_ audio: String?, _ series: String, now: Date = Date()) {
            self.series.update(profile: id, series: series, now: now) { $0.audio = audio }
        }
    }

    private func suite() throws -> UserDefaults {
        let name = "vivid-choices-cloud-" + UUID().uuidString
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        return try XCTUnwrap(UserDefaults(suiteName: name))
    }

    private func devices() throws -> (Device, Device, FakeCloud) {
        let server = "server-" + UUID().uuidString, cloud = FakeCloud()
        return (Device("phone", server: server, defaults: try suite(), cloud: cloud),
                Device("tv", server: server, defaults: try suite(), cloud: cloud), cloud)
    }

    private func identity(_ device: Device) -> String { VividCloudAccountIdentity.key(for: device.account) }
    private func seriesName(_ device: Device) -> String { SyncedChoicesRecord.seriesName(identity(device)) }
    private func spoilersName(_ device: Device) -> String {
        SyncedChoicesRecord.spoilersName(server: device.account.serverID, profile: "profile")
    }

    private func until(line: UInt = #line, _ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), "timed out", line: line)
    }

    // MARK: In step

    func testAChoiceReachesTheOtherDeviceAndNothingKeepsSyncing() async throws {
        let (phone, tv, cloud) = try devices()
        phone.remember("ja", "a")
        await phone.sync()
        await tv.sync()
        XCTAssertEqual(tv.audio, ["a": "ja"])
        let saves = cloud.saves
        for device in [phone, tv, phone, tv] { await device.sync() }
        XCTAssertEqual(cloud.saves, saves, "nothing changed, so nothing is sent")
        tv.remember(nil, "a")
        await tv.sync()
        await phone.sync()
        XCTAssertEqual(phone.audio, [:])
        await tv.sync()
        XCTAssertEqual(tv.audio, [:])
    }

    func testSpoilersThatWereNeverSetAreNoChoice() async throws {
        let (phone, tv, cloud) = try devices()
        // The TV's settings have loaded and saved every default.
        await tv.sync()
        XCTAssertNil(cloud.payload)
        phone.settings.episodeSpoilerScope = .allUnwatched
        phone.settings.hideEpisodeSpoilersOnHome = true
        for device in [phone, tv, phone] { await device.sync() }
        for device in [phone, tv] {
            XCTAssertEqual(device.reloaded.episodeSpoilerScope, .allUnwatched)
            XCTAssertTrue(device.reloaded.hidesSpoilersOnHome)
        }
        let saves = cloud.saves
        await tv.sync()
        XCTAssertEqual(cloud.saves, saves)
    }

    func testDevicesThatDisagreeAtFirstHideAndThenTheLatestChangeWins() async throws {
        let (phone, tv, _) = try devices()
        phone.settings.episodeSpoilerScope = .later
        phone.settings.episodeSpoilerContent = .images
        tv.settings.episodeSpoilerScope = .allUnwatched
        tv.settings.episodeSpoilerContent = .descriptions
        tv.settings.hideFutureEpisodeTitles = true
        for device in [phone, tv, phone] { await device.sync() }
        for device in [phone, tv] {
            XCTAssertEqual(device.reloaded.episodeSpoilerScope, .allUnwatched)
            XCTAssertEqual(device.reloaded.episodeSpoilerContent, .imagesAndDescriptions)
            XCTAssertTrue(device.reloaded.hidesEpisodeTitles)
        }
        // Now that both have been seen, turning it off is a choice.
        phone.reloaded.episodeSpoilerScope = .off
        await phone.sync()
        await tv.sync()
        XCTAssertEqual(tv.reloaded.episodeSpoilerScope, .off)
        XCTAssertTrue(tv.reloaded.hideFutureEpisodeTitles, "Only what changed goes")
        await phone.sync()
        XCTAssertEqual(phone.reloaded.episodeSpoilerScope, .off)
    }

    /// The phone's change was made first and reached iCloud last.
    func testASpoilerChangeIsDatedWhenItsMade() async throws {
        let (phone, tv, _) = try devices()
        phone.settings.episodeSpoilerScope = .later
        await phone.sync()
        await tv.sync()
        phone.settings.episodeSpoilerScope = .off
        EpisodeSpoilerChoices.noteEdits(scopeID: phone.scope, defaults: phone.defaults, now: Date().addingTimeInterval(-3600))
        tv.reloaded.episodeSpoilerScope = .allUnwatched
        for device in [tv, phone, tv] { await device.sync() }
        XCTAssertEqual(phone.reloaded.episodeSpoilerScope, .allUnwatched)
        XCTAssertEqual(tv.reloaded.episodeSpoilerScope, .allUnwatched)
    }

    /// Hiding turned on before this device's first sync, and after another
    /// device turned it off.
    func testAChangeBeforeTheFirstSyncHasItsDate() async throws {
        let (phone, tv, _) = try devices()
        await phone.sync()
        phone.settings.episodeSpoilerScope = .later
        await phone.sync()
        phone.reloaded.episodeSpoilerScope = .off
        EpisodeSpoilerChoices.noteEdits(scopeID: phone.scope, defaults: phone.defaults, now: Date().addingTimeInterval(-3600))
        await phone.sync()
        // As the app does when it opens, whether or not it can sync.
        EpisodeSpoilerChoices.noteEdits(scopeID: tv.scope, defaults: tv.defaults)
        tv.settings.episodeSpoilerScope = .allUnwatched
        await tv.sync()
        await phone.sync()
        XCTAssertEqual(tv.reloaded.episodeSpoilerScope, .allUnwatched)
        XCTAssertEqual(phone.reloaded.episodeSpoilerScope, .allUnwatched)
    }

    /// A new device's settings load, and save their defaults, before the
    /// first sync has brought anything.
    func testANewDevicesDefaultsNeverUndoAChoice() async throws {
        let (phone, tv, _) = try devices()
        phone.settings.episodeSpoilerScope = .later
        await phone.sync()
        // Received before the settings loaded, as while another profile was in use.
        tv.defaults.dictionaryRepresentation().keys.filter { $0.contains(tv.scope) }.forEach(tv.defaults.removeObject(forKey:))
        await tv.sync()
        XCTAssertEqual(tv.reloaded.episodeSpoilerScope, .later)
        // Its settings go with the profile, and load again as defaults.
        tv.settings.forget(scopeID: tv.scope)
        XCTAssertEqual(tv.reloaded.episodeSpoilerScope, .off)
        await tv.sync()
        await phone.sync()
        XCTAssertEqual(phone.reloaded.episodeSpoilerScope, .later)
        XCTAssertEqual(tv.reloaded.episodeSpoilerScope, .later)
    }

    /// Only the spoiler choices are written when one arrives.
    func testAnArrivingChoiceLeavesTheRestOfTheSettingsAlone() throws {
        let defaults = try suite(), scope = Data("https://choices.invalid|profile|here".utf8).base64EncodedString()
        let settings = PlayerSettings(defaults: defaults, activeScope: { scope })
        settings.setPlaybackSpeed(1.5)
        settings.setAudioDelayMs(100)
        let before = defaults.dictionaryRepresentation().filter { $0.key.contains(scope) }
        var choices = SyncedChoices()
        choices.set(2, group: EpisodeSpoilerChoices.group, field: "hide", now: Date())
        choices.set("images", group: EpisodeSpoilerChoices.group, field: "what", now: Date())
        EpisodeSpoilerChoices.install(choices, scopeID: scope, defaults: defaults, settings: settings)
        XCTAssertEqual(settings.episodeSpoilerScope, .allUnwatched)
        XCTAssertEqual(settings.episodeSpoilerContent, .images)
        let after = defaults.dictionaryRepresentation().filter { $0.key.contains(scope) }
        let changed = after.filter { before[$0.key] as? NSObject != $0.value as? NSObject }.keys.map { String($0.split(separator: ".").last!) }
        XCTAssertEqual(Set(changed), ["hideFutureEpisodeSpoilers", "hideAllUnwatchedEpisodes", "episodeSpoilerContent", "syncedSpoilerChoices"])
        // Read back as nothing new to send.
        XCTAssertNil(EpisodeSpoilerChoices.changes(since: choices, scopeID: scope, defaults: defaults))
    }

    /// Signed out as the choice arrives, then in to the same profile.
    func testAChoiceThatArrivedWhileSignedOutShowsOnSigningIn() async throws {
        let (phone, tv, _) = try devices()
        await tv.sync()
        phone.settings.episodeSpoilerScope = .allUnwatched
        await phone.sync()
        await tv.sync()
        tv.cloudSync.viewerChanged()
        XCTAssertEqual(tv.settings.episodeSpoilerScope, .off)
        tv.activeScope = tv.scope
        tv.cloudSync.viewerChanged()
        XCTAssertEqual(tv.settings.episodeSpoilerScope, .allUnwatched)
    }

    /// Nothing changes here, but another device's choice hasn't arrived.
    func testAResetCountsForOptionsAlreadyAtTheirUsualValue() async throws {
        let (phone, tv, _) = try devices()
        await phone.sync()
        await tv.sync()
        tv.settings.episodeSpoilerScope = .allUnwatched
        tv.settings.hideFutureEpisodeTitles = true
        EpisodeSpoilerChoices.noteEdits(scopeID: tv.scope, defaults: tv.defaults, now: Date().addingTimeInterval(-3600))
        EpisodeSpoilerChoices.noteReset(scopeID: phone.scope, defaults: phone.defaults)
        await phone.sync()
        await tv.sync()
        XCTAssertEqual(tv.reloaded.episodeSpoilerScope, .off)
        XCTAssertFalse(tv.reloaded.hideFutureEpisodeTitles)
    }

    // MARK: Both at once, and when iCloud isn't there

    func testTwoDevicesSavingAtOnceKeepBothChoices() async throws {
        let (phone, tv, cloud) = try devices()
        // One sync and no other, as a second would hide a save that was lost.
        for device in [phone, tv] { device.series.changed = {} }
        phone.remember("ja", "a")
        tv.remember("ko", "b")
        // The TV's save lands between the phone's read and its save.
        cloud.beforeSave = {
            var record = SyncedChoicesRecord()
            record.merge(tv.series.syncedChoices(for: "tv")!, into: self.seriesName(tv))
            try? cloud.write(record)
        }
        await phone.sync()
        XCTAssertEqual(cloud.reads, 2, "read again, not written over")
        XCTAssertEqual(try cloud.record.choices(seriesName(phone))?.groups.keys.sorted(), ["a", "b"])
        XCTAssertEqual(phone.audio, ["a": "ja", "b": "ko"])
        await tv.sync()
        XCTAssertEqual(tv.audio, ["a": "ja", "b": "ko"])
    }

    func testAChoiceMadeDuringAReadIsKept() async throws {
        let (phone, tv, cloud) = try devices()
        tv.remember("ko", "a", now: Date().addingTimeInterval(-60))
        await tv.sync()
        cloud.duringRead = { phone.remember("ja", "a") }
        await phone.sync()
        XCTAssertEqual(phone.audio, ["a": "ja"])
        await tv.sync()
        XCTAssertEqual(tv.audio, ["a": "ja"])
    }

    /// A full iCloud, no network and being signed out all end the same way.
    func testWhateverFailsTheChoicesStayAndGoUpLater() async throws {
        let (phone, tv, cloud) = try devices()
        var theirs = SyncedChoices()
        theirs.set("fr", group: "x", field: "a", now: Date())
        var record = SyncedChoicesRecord()
        record.merge(theirs, into: "series|theirs")
        try cloud.write(record)
        let before = cloud.payload
        phone.remember("ja", "a")
        phone.settings.episodeSpoilerScope = .later
        cloud.failsToNameUser = true
        await phone.sync()
        XCTAssertEqual(cloud.reads, 0)
        cloud.failsToNameUser = false
        // A record that can't be read isn't an empty one.
        cloud.failsToRead = true
        await phone.sync()
        XCTAssertGreaterThan(cloud.reads, 0)
        XCTAssertEqual(cloud.saves, 0)
        cloud.failsToRead = false
        cloud.failsToSave = true
        await phone.sync()
        XCTAssertEqual(cloud.payload, before)
        XCTAssertEqual(phone.audio, ["a": "ja"])
        XCTAssertEqual(phone.reloaded.episodeSpoilerScope, .later)
        cloud.failsToSave = false
        await phone.sync()
        await tv.sync()
        XCTAssertEqual(tv.audio, ["a": "ja"])
        XCTAssertEqual(tv.reloaded.episodeSpoilerScope, .later)
        XCTAssertEqual(try cloud.record.choices("series|theirs"), theirs)
    }

    /// Until then a profile removed elsewhere may still be saved here.
    func testNothingIsReadBeforeTheSavedProfilesHaveSynced() async throws {
        let (phone, tv, cloud) = try devices()
        phone.remember("ja", "a")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(cloud.reads, 0)
        await phone.sync()
        XCTAssertEqual(cloud.saves, 1, "what was chosen before is in the first one")
        // From then on a change goes up by itself.
        phone.remember("ko", "b")
        try await until { cloud.saves == 2 }
        await tv.sync()
        XCTAssertEqual(tv.audio, ["a": "ja", "b": "ko"])
        // One that arrives isn't a change of this device's.
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(cloud.saves, 2)
    }

    /// Another person's iCloud, or the same person's new one.
    func testANewICloudAccountGetsWhatIsHereAndKeepsWhatItHas() async throws {
        let (phone, _, cloud) = try devices()
        phone.remember("ja", "a")
        phone.settings.episodeSpoilerScope = .later
        await phone.sync()
        var theirs = SyncedChoices()
        theirs.set("fr", group: "x", field: "a", now: Date())
        var record = SyncedChoicesRecord()
        record.merge(theirs, into: "series|theirs")
        cloud.user = "someone else"
        try cloud.write(record)
        phone.cloudSync.cloudAccountChanged()
        await phone.sync()
        XCTAssertEqual(phone.audio, ["a": "ja"], "and nothing of theirs")
        XCTAssertEqual(phone.reloaded.episodeSpoilerScope, .later)
        XCTAssertEqual(try cloud.record.choices("series|theirs"), theirs)
        XCTAssertEqual(try cloud.record.choices(seriesName(phone))?.groups["a"]?["a"]?.value, "ja")
        // Emptied, as by deleting Vivid's data in iCloud's settings.
        cloud.payload = nil
        await phone.sync()
        XCTAssertEqual(phone.audio, ["a": "ja"])
        XCTAssertEqual(try cloud.record.choices(seriesName(phone))?.groups["a"]?["a"]?.value, "ja")
    }

    func testARecordItCantReadIsNeverWrittenOver() async throws {
        let (phone, _, cloud) = try devices()
        for text in [#"{"v":2,"p":{"new":true}}"#, "damaged", ""] {
            cloud.payload = Data(text.utf8)
            phone.remember("ja", text)
            await phone.sync()
            XCTAssertEqual(cloud.payload, Data(text.utf8))
            XCTAssertEqual(phone.audio[text], "ja")
        }
        XCTAssertEqual(cloud.saves, 0)
    }

    func testALaterVersionsEntryIsKeptAndTheRestStillSync() async throws {
        let (phone, _, cloud) = try devices()
        cloud.payload = Data(#"{"v":1,"p":{"\#(spoilersName(phone))":{"v":2,"new":[1,2.5,null]},"else":{"v":3}}}"#.utf8)
        phone.remember("ja", "a")
        phone.settings.episodeSpoilerScope = .later
        await phone.sync()
        let record = try cloud.record
        XCTAssertEqual(record.entries[spoilersName(phone)],
                       .unknown(.object(["v": 2, "new": .array([.int(1), .double(2.5), .null])])))
        XCTAssertEqual(record.entries["else"], .unknown(.object(["v": 3])))
        XCTAssertEqual(record.choices(seriesName(phone))?.groups["a"]?["a"]?.value, "ja")
        XCTAssertEqual(phone.reloaded.episodeSpoilerScope, .later)

        cloud.payload = Data(#"{"v":1,"p":{"\#(seriesName(phone))":{"v":2,"new":true}}}"#.utf8)
        cloud.version += 1
        await phone.sync(removals: [identity(phone): Date()])
        XCTAssertEqual(try cloud.record.entries[seriesName(phone)], .unknown(.object(["v": 2, "new": true])))
        XCTAssertEqual(phone.audio, ["a": "ja"])
    }

    func testARecordTooLargeForICloudIsNeverSent() async throws {
        let (phone, _, cloud) = try devices()
        cloud.payload = try JSONEncoder().encode(SyncedChoicesRecord(entries: [
            "else": .unknown(.string(String(repeating: "x", count: SyncedChoicesRecord.sizeLimit))),
        ]))
        phone.remember("ja", "a")
        await phone.sync()
        XCTAssertEqual(cloud.saves, 0)
        XCTAssertEqual(phone.audio, ["a": "ja"])
    }

    // MARK: Apart from the sign-ins

    func testTheChoicesAreNeverInTheSavedProfilesRecords() throws {
        XCTAssertFalse(["account-vault-v1", "account-vault-profiles-v1"].contains(SyncedChoicesRecord.recordName))
        // Neither kind of choice is saved under a name the sign-ins' sync
        // takes in, for this profile or by its rule for settings.
        let (phone, _, _) = try devices()
        phone.remember("ja", "a")
        phone.settings.episodeSpoilerScope = .later
        EpisodeSpoilerChoices.noteEdits(scopeID: phone.scope, defaults: phone.defaults)
        let ours = phone.defaults.dictionaryRepresentation().keys.filter {
            $0.hasPrefix("vivid.seriesTracks") || $0.hasPrefix("vivid.syncedChoices") || $0.hasSuffix("SpoilerChoices")
                || $0.contains("Spoiler")
        }
        XCTAssertTrue(ours.contains("vivid.seriesTracks.v1"))
        XCTAssertTrue(ours.contains { $0.hasSuffix("syncedSpoilerChoices") })
        // Even if another device's record named them.
        let taken = VividCloudPreferences.shared.defaultsKeys(accounts: [phone.account], remoteNames: ours.map { "defaults|" + $0 })
        XCTAssertFalse(taken.isEmpty)
        XCTAssertTrue(taken.isDisjoint(with: ours))
    }

    // MARK: Removed profiles

    func testADeletedProfilesChoicesDontComeBack() async throws {
        let (phone, tv, cloud) = try devices()
        phone.remember("ja", "a")
        phone.settings.episodeSpoilerScope = .later
        await phone.sync()
        await tv.sync()

        // Removed on the phone.
        phone.accounts = []
        phone.series.clear(profile: "phone")
        phone.settings.forget(scopeID: phone.scope)
        let removals = [identity(phone): Date()]
        await phone.sync(removals: removals)
        XCTAssertEqual(try cloud.record.choices(seriesName(phone))?.groups, [:])
        XCTAssertEqual(try cloud.record.choices(spoilersName(phone))?.groups, [:])

        // The TV was away, and comes back once the phone has signed in again.
        phone.accounts = [phone.account]
        phone.remember("ko", "b")
        await phone.sync()
        await tv.sync()
        XCTAssertEqual(tv.audio, ["b": "ko"])
        XCTAssertEqual(tv.reloaded.episodeSpoilerScope, .later, "what hides spoilers here isn't turned off by itself")
        await phone.sync()
        XCTAssertEqual(phone.audio, ["b": "ko"])
        XCTAssertEqual(phone.reloaded.episodeSpoilerScope, .off)
    }

    /// The device that hears of the removal never had any of the choices.
    func testARemovalCountsForChoicesOnlyAnAwayDeviceHas() async throws {
        let (phone, tv, cloud) = try devices()
        tv.remember("ja", "a", now: Date().addingTimeInterval(-86_400 * 30))
        let removals = [identity(phone): Date().addingTimeInterval(-3600)]
        await phone.sync(removals: removals)
        XCTAssertNotNil(try cloud.record.choices(seriesName(phone))?.resetAt)
        phone.remember("ko", "b")
        await phone.sync(removals: removals)
        await tv.sync()
        XCTAssertEqual(tv.audio, ["b": "ko"])
        await phone.sync(removals: removals)
        XCTAssertEqual(phone.audio, ["b": "ko"], "chosen since the removal")
        let saves = cloud.saves
        await phone.sync(removals: removals)
        await tv.sync(removals: removals)
        XCTAssertEqual(cloud.saves, saves, "the same removal again changes nothing")
    }

    func testRemovingOneProfileLeavesTheSpoilersOfAnotherThatSharesThem() async throws {
        let (phone, _, cloud) = try devices()
        phone.settings.episodeSpoilerScope = .later
        await phone.sync()
        var record = try cloud.record
        XCTAssertEqual(record.choices(spoilersName(phone))?.owners, [identity(phone)])
        record.merge(SyncedChoices(owners: ["another"]), into: spoilersName(phone))
        try cloud.write(record)
        phone.accounts = []
        await phone.sync(removals: [identity(phone): Date()])
        XCTAssertNotNil(try cloud.record.choices(spoilersName(phone))?.groups[EpisodeSpoilerChoices.group])
        // Until that one is removed too.
        await phone.sync(removals: [identity(phone): Date(), "another": Date()])
        XCTAssertEqual(try cloud.record.choices(spoilersName(phone))?.groups, [:])
    }

    /// Signing in again retires the removal with the saved profiles, whether
    /// or not the choices heard of it.
    func testARemovalWaitsForASaveThatWorks() async throws {
        let (phone, _, cloud) = try devices()
        phone.remember("ja", "a", now: Date().addingTimeInterval(-60))
        await phone.sync()
        phone.accounts = []
        phone.series.clear(profile: "phone")
        cloud.failsToSave = true
        await phone.sync(removals: [identity(phone): Date()])
        XCTAssertNotNil(try cloud.record.choices(seriesName(phone))?.groups["a"])
        cloud.failsToSave = false
        phone.accounts = [phone.account]
        phone.relaunch()
        await phone.sync()
        XCTAssertEqual(phone.audio, [:])
        XCTAssertEqual(try cloud.record.choices(seriesName(phone))?.groups, [:])
    }

    /// The same, with Vivid closed before iCloud said whose account it is.
    func testARemovalOutlivesARelaunchBeforeTheAccountIsKnown() async throws {
        let (phone, tv, cloud) = try devices()
        tv.remember("ja", "a", now: Date().addingTimeInterval(-60))
        await tv.sync()
        phone.accounts = []
        cloud.failsToNameUser = true
        await phone.sync(removals: [identity(phone): Date()])
        cloud.failsToNameUser = false
        phone.accounts = [phone.account]
        phone.relaunch()
        await phone.sync()
        XCTAssertEqual(phone.audio, [:])
        XCTAssertEqual(try cloud.record.choices(seriesName(phone))?.groups, [:])

        // In another account than the last time, it's nobody's.
        phone.accounts = []
        cloud.failsToNameUser = true
        phone.relaunch()
        await phone.sync(removals: ["another": Date()])
        cloud.failsToNameUser = false
        cloud.user = "someone else"
        phone.relaunch()
        await phone.sync()
        XCTAssertNil(try cloud.record.choices(SyncedChoicesRecord.seriesName("another")))
    }

    /// The one that stays was added while the choices couldn't sync, so the
    /// record has only ever heard of the other.
    func testAProfileTheRecordHasntHeardOfKeepsTheSharedOptions() async throws {
        let (phone, _, cloud) = try devices()
        phone.settings.episodeSpoilerScope = .later
        await phone.sync()
        let second = TVSavedAccount(id: "other", serverID: phone.account.serverID, userID: "second", username: "viewer",
                                    profile: phone.account.profile, requiresLogin: false)
        phone.accounts = [second]
        await phone.sync(removals: [identity(phone): Date()])
        let kept = try XCTUnwrap(cloud.record.choices(spoilersName(phone)))
        XCTAssertNotNil(kept.groups[EpisodeSpoilerChoices.group])
        XCTAssertTrue(kept.owners.contains(VividCloudAccountIdentity.key(for: second)))
    }

    /// iCloud had none of its spoiler options when the profile was removed.
    func testSpoilerOptionsAnAwayDeviceNeverSentDontReturnEither() async throws {
        let (phone, tv, cloud) = try devices()
        tv.settings.episodeSpoilerScope = .later
        EpisodeSpoilerChoices.noteEdits(scopeID: tv.scope, defaults: tv.defaults, now: Date().addingTimeInterval(-86_400))
        tv.settings.episodeSpoilerContent = .images
        EpisodeSpoilerChoices.noteEdits(scopeID: tv.scope, defaults: tv.defaults, now: Date().addingTimeInterval(-86_400))
        await phone.sync(removals: [identity(phone): Date()])
        await tv.sync()
        XCTAssertEqual(try cloud.record.choices(spoilersName(tv))?.groups, [:])
        XCTAssertEqual(tv.reloaded.episodeSpoilerScope, .later, "kept where it is")
        await phone.sync()
        XCTAssertEqual(phone.reloaded.episodeSpoilerScope, .off)
        // One chosen since counts.
        tv.reloaded.episodeSpoilerScope = .allUnwatched
        await tv.sync()
        await phone.sync()
        XCTAssertEqual(phone.reloaded.episodeSpoilerScope, .allUnwatched)
    }

    /// Profiles removed in one iCloud account say nothing about another's.
    func testRemovalsStayWithTheirICloudAccount() async throws {
        let (phone, _, cloud) = try devices()
        var theirs = SyncedChoices()
        theirs.set("fr", group: "x", field: "a", now: Date().addingTimeInterval(-3600))
        var record = SyncedChoicesRecord()
        record.merge(theirs, into: seriesName(phone))
        phone.accounts = []
        let session = phone.cloudSync.session

        // Seen in the first account, but never saved there.
        cloud.failsToSave = true
        await phone.sync(removals: [identity(phone): Date()])
        cloud.failsToSave = false
        cloud.user = "someone else"
        try cloud.write(record)
        phone.cloudSync.cloudAccountChanged()
        // A sync of the saved profiles that began before the change.
        phone.cloudSync.accountsSynchronized(removals: [identity(phone): Date()], own: [:], session: session)
        phone.cloudSync.choicesChanged()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(phone.cloudSync.accountsAreCurrent)
        XCTAssertEqual(try cloud.record, record)
        await phone.sync()
        XCTAssertEqual(try cloud.record, record)
        // The same after a relaunch, when nothing said the account changed.
        cloud.user = "someone"
        cloud.failsToSave = true
        phone.cloudSync.cloudAccountChanged()
        await phone.sync(removals: [identity(phone): Date()])
        cloud.failsToSave = false
        cloud.user = "someone else"
        phone.relaunch()
        await phone.sync()
        XCTAssertEqual(try cloud.record, record)
    }

    /// This device still knows when its first iCloud account lost the profile.
    func testWhatADeviceRemembersOfARemovalStaysOutOfAnotherAccount() async throws {
        let (phone, _, cloud) = try devices()
        phone.remember("ja", "a", now: Date().addingTimeInterval(-7200))
        phone.settings.episodeSpoilerScope = .later
        EpisodeSpoilerChoices.noteEdits(scopeID: phone.scope, defaults: phone.defaults, now: Date().addingTimeInterval(-7200))
        await phone.sync()
        await phone.sync(removals: [identity(phone): Date().addingTimeInterval(-60)])
        var theirs = SyncedChoices()
        theirs.set("fr", group: "x", field: "a", now: Date().addingTimeInterval(-3600))
        var record = SyncedChoicesRecord()
        record.merge(theirs, into: seriesName(phone))
        record.merge(theirs, into: spoilersName(phone))
        cloud.user = "someone else"
        try cloud.write(record)
        phone.cloudSync.cloudAccountChanged()
        await phone.sync()
        XCTAssertEqual(try cloud.record.choices(seriesName(phone))?.groups["x"]?["a"]?.value, "fr")
        XCTAssertEqual(try cloud.record.choices(spoilersName(phone))?.groups["x"]?["a"]?.value, "fr")
        XCTAssertEqual(phone.audio["x"], "fr", "and is used here")
        let saves = cloud.saves
        await phone.sync()
        XCTAssertEqual(cloud.saves, saves, "and it settles")
    }

    /// Removed here while nothing could sync, and signed in to again before
    /// the next sync.
    func testAProfileRemovedHereOfflineCountsOnlyInTheAccountItWasRemovedIn() async throws {
        let (phone, _, cloud) = try devices()
        await phone.sync()
        var theirs = SyncedChoices()
        theirs.set("fr", group: "x", field: "a", now: Date().addingTimeInterval(-3600))
        var record = SyncedChoicesRecord()
        record.merge(theirs, into: seriesName(phone))
        try cloud.write(record)
        let own = [identity(phone): Date().addingTimeInterval(-60)]

        // Another account, with and without word that it changed.
        cloud.user = "someone else"
        phone.relaunch()
        await phone.sync(own: own)
        XCTAssertEqual(try cloud.record.choices(seriesName(phone))?.groups["x"]?["a"]?.value, "fr")
        cloud.user = "a third"
        phone.cloudSync.cloudAccountChanged()
        await phone.sync(own: own)
        XCTAssertEqual(try cloud.record.choices(seriesName(phone))?.groups["x"]?["a"]?.value, "fr")

        // The same account, and it counts.
        phone.relaunch()
        await phone.sync(own: own)
        XCTAssertEqual(try cloud.record.choices(seriesName(phone))?.groups, [:])
        XCTAssertEqual(phone.audio, [:])
        let saves = cloud.saves
        await phone.sync(own: own)
        XCTAssertEqual(cloud.saves, saves, "and it settles")
    }

    /// iCloud didn't say whose account it was before the account changed.
    func testARemovalNobodyCouldPlaceIsNotGivenToTheNextAccount() async throws {
        let (phone, _, cloud) = try devices()
        var theirs = SyncedChoices()
        theirs.set("fr", group: "x", field: "a", now: Date().addingTimeInterval(-3600))
        var record = SyncedChoicesRecord()
        record.merge(theirs, into: seriesName(phone))
        record.merge(theirs, into: SyncedChoicesRecord.seriesName("another"))
        try cloud.write(record)
        phone.accounts = []
        cloud.failsToNameUser = true
        await phone.sync(removals: [identity(phone): Date()])
        cloud.failsToNameUser = false
        cloud.user = "someone else"
        phone.cloudSync.cloudAccountChanged()
        // The new account's own still counts.
        await phone.sync(removals: ["another": Date()])
        XCTAssertEqual(try cloud.record.choices(seriesName(phone)), theirs)
        XCTAssertEqual(try cloud.record.choices(SyncedChoicesRecord.seriesName("another"))?.groups, [:])
    }

    /// The two profiles that share the options go one after the other.
    func testSharedSpoilerOptionsGoWithTheLastProfile() async throws {
        let (phone, tv, cloud) = try devices()
        var other = phone.account
        other = TVSavedAccount(id: "other", serverID: other.serverID, userID: "second", username: "viewer",
                               profile: other.profile, requiresLogin: false)
        phone.accounts.append(other)
        phone.settings.episodeSpoilerScope = .later
        await phone.sync()
        var removals = [VividCloudAccountIdentity.key(for: other): Date()]
        phone.accounts.removeLast()
        await phone.sync(removals: removals)
        XCTAssertNotNil(try cloud.record.choices(spoilersName(phone))?.groups[EpisodeSpoilerChoices.group])
        phone.reloaded.episodeSpoilerScope = .allUnwatched
        await phone.sync(removals: removals)
        phone.accounts = []
        removals[identity(phone)] = Date().addingTimeInterval(1)
        await phone.sync(removals: removals)
        XCTAssertEqual(try cloud.record.choices(spoilersName(phone))?.groups, [:])
        await tv.sync()
        XCTAssertEqual(tv.reloaded.episodeSpoilerScope, .off)
    }

    func testAReadFromBeforeAnAccountChangeIsDropped() async throws {
        let (phone, _, cloud) = try devices()
        phone.remember("ja", "a")
        cloud.duringRead = { phone.cloudSync.cloudAccountChanged() }
        await phone.sync()
        XCTAssertEqual(cloud.saves, 0)
        await phone.sync()
        XCTAssertEqual(cloud.saves, 1)
    }

    /// Its choices are cleared before its card goes.
    func testNothingIsPutBackWhileAProfileIsBeingRemoved() async throws {
        let (phone, _, cloud) = try devices()
        phone.remember("ja", "a")
        await phone.sync()
        cloud.duringRead = {
            phone.isBusy = true
            phone.series.clear(profile: "phone")
        }
        await phone.sync()
        XCTAssertNil(phone.series.syncedChoices(for: "phone"))
        phone.isBusy = false
        phone.accounts = []
        await phone.sync(removals: [identity(phone): Date()])
        XCTAssertNil(phone.series.syncedChoices(for: "phone"))
        XCTAssertEqual(try cloud.record.choices(seriesName(phone))?.groups, [:])
    }
}
