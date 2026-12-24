import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Silo's advisory age on movie and series pages: what is read from the
/// server, when a page may show it, and the profile setting that decides.
///
/// Nothing here reaches a server or reads this device's servers and
/// profiles: the store under test gets its own transport and identity.
@MainActor
final class SiloAdvisoryAgeTests: XCTestCase {

    // MARK: - Reading it from the server

    private func detail(_ json: String, path: String = "/api/v1/catalog/items/movie:heat-1995") throws -> ItemDetail {
        // As a reply from a v2 Silo server arrives: mapped back to the v1
        // shape, then through the shared client's decoder.
        let mapped = try SiloAPICompatibility.response(Data(json.utf8), path: path)
        return try HTTPClient.makeJSONDecoder().decode(ItemDetail.self, from: mapped)
    }

    func testAV2DetailCarriesTheAgeAndItsSource() throws {
        let movie = try detail("""
            {"content_id":"movie:heat-1995","type":"movie","title":"Heat","genres":[],"status":"matched",
             "content_rating":"R","advisory_age":15,"advisory_source":"commonsense"}
            """)
        XCTAssertEqual(movie.advisoryAge, 15)
        XCTAssertEqual(movie.advisorySource, "commonsense")
        XCTAssertEqual(movie.contentRating, "R", "The certification is still its own field")

        let series = try detail("""
            {"content_id":"series:bluey","type":"series","title":"Bluey","genres":[],"status":"matched",
             "advisory_age":3,"advisory_source":"mdblist"}
            """, path: "/api/v1/catalog/items/series:bluey")
        XCTAssertEqual(series.advisoryAge, 3)
        XCTAssertEqual(series.advisorySource, "mdblist")
    }

    /// Silo's v1 detail never sends the advisory, and a v2 title that hasn't
    /// been looked up yet leaves both members out.
    func testADetailWithoutAnAdvisoryDecodesAsBefore() throws {
        let json = """
            {"content_id":"movie:heat-1995","type":"movie","title":"Heat","genres":[],"content_rating":"R"}
            """
        let v1 = try HTTPClient.makeJSONDecoder().decode(ItemDetail.self, from: Data(json.utf8))
        XCTAssertNil(v1.advisoryAge)
        XCTAssertNil(v1.advisorySource)
        let v2 = try detail(json)
        XCTAssertNil(v2.advisoryAge)
        XCTAssertNil(v2.advisorySource)
        XCTAssertNil(SiloAdvisoryAge.label(for: v2, provider: .silo, isShown: true))
    }

    /// A movie's page shows the catalogue detail with its playback fields
    /// merged in, and the advisory has to come through that.
    func testMergingPlaybackFieldsKeepsTheAdvisory() throws {
        let item = try detail("""
            {"content_id":"movie:heat-1995","type":"movie","title":"Heat","genres":[],
             "advisory_age":15,"advisory_source":"commonsense"}
            """)
        let watch = try HTTPClient.makeJSONDecoder().decode(WatchDetail.self, from: Data("""
            {"content_id":"movie:heat-1995","type":"movie","title":"Heat"}
            """.utf8))
        let merged = ItemDetailViewModel.merging(watch, into: item)
        XCTAssertEqual(merged.advisoryAge, 15)
        XCTAssertEqual(merged.advisorySource, "commonsense")
    }

    // MARK: - What a page shows

    private func label(age: Int? = 13, source: String? = "commonsense", type: String = "movie",
                       provider: MediaServerProvider = .silo, isShown: Bool = true) -> SiloAdvisoryAge.Label? {
        SiloAdvisoryAge.label(age: age, source: source, type: type, provider: provider, isShown: isShown)
    }

    func testTheLabelNamesWhoSuggestedTheAge() {
        XCTAssertEqual(label()?.text, "Common Sense 13+")
        XCTAssertEqual(label(age: 7, source: "mdblist", type: "series")?.text, "MDBList 7+")
        // VoiceOver hears a sentence, through the same catalog as the app.
        let name = "Common Sense"
        let age = 13
        XCTAssertEqual(label()?.accessibilityLabel, String(localized: "\(name) suggests age \(age) and up"))
    }

    func testTheProfileSettingDecides() {
        XCTAssertNil(label(isShown: false), "Off, or not answered yet: nothing")
        XCTAssertNotNil(label(isShown: true))
    }

    /// A bare age would read as a certification, so a source Vivid can't
    /// name shows nothing. Neither does half an advisory.
    func testAnUnknownSourceOrHalfAnAdvisoryShowsNothing() {
        for source in ["kijkwijzer", "", "CommonSense", " commonsense"] {
            XCTAssertNil(label(source: source), source)
        }
        XCTAssertNil(label(source: nil))
        XCTAssertNil(label(age: nil))
        for age in [0, -3, 22, 130] {
            XCTAssertNil(label(age: age), "\(age)")
        }
        XCTAssertNotNil(label(age: 1))
        XCTAssertNotNil(label(age: 21))
    }

    func testOnlyMoviesAndSeriesShowIt() {
        for type in ["episode", "season", "audiobook", ""] {
            XCTAssertNil(label(type: type), type)
        }
        XCTAssertNotNil(label(type: "movie"))
        XCTAssertNotNil(label(type: "series"))
    }

    /// Emby and Jellyfin have no advisory. Whatever a detail carries and
    /// whatever a setting said for another server, their pages show nothing.
    func testEmbyAndJellyfinNeverShowIt() {
        XCTAssertNil(label(provider: .emby))
        XCTAssertNil(label(provider: .jellyfin))
        XCTAssertNotNil(label(provider: .silo))
    }

    // MARK: - Server support

    private func capabilities(revision: Int, apiVersion: Int = 1, batched: Bool = true) -> SettingsContractCapabilities {
        SettingsContractCapabilities(
            apiVersion: apiVersion, revision: revision, contractEtag: "\"etag\"", definitionCount: 60,
            scopes: ["profile"], supportsBatchedEffective: batched, supportsIdempotentWrites: true,
            supportsAtomicShortcuts: true
        )
    }

    /// The setting arrived in manifest revision 10. Support is read from the
    /// server's contract, not from its version.
    func testSupportFollowsTheContractRevisionThatIntroducedTheSetting() {
        let key = LaterSettingKey.catalogShowAdvisoryAge
        XCTAssertEqual(key.rawValue, "catalog.show_advisory_age")
        XCTAssertNil(SettingKey(rawValue: key.rawValue), "A later key that joins the generated keys must leave LaterSettingKey")
        XCTAssertFalse(capabilities(revision: 5).supports(key))
        XCTAssertFalse(capabilities(revision: 9).supports(key))
        XCTAssertTrue(capabilities(revision: 10).supports(key))
        XCTAssertTrue(capabilities(revision: 38).supports(key))
        XCTAssertFalse(capabilities(revision: 38, apiVersion: 2).supports(key))
        XCTAssertFalse(capabilities(revision: 38, batched: false).supports(key))
    }

    func testOnlyTrueIsOn() {
        XCTAssertTrue(SiloAdvisoryAge.isOn(.bool(true)))
        for value in [SettingJSONValue.bool(false), .null, .string("true"), .int(1)] {
            XCTAssertFalse(SiloAdvisoryAge.isOn(value))
        }
        XCTAssertFalse(SiloAdvisoryAge.isOn(nil))
    }

    // MARK: - The profile setting

    private func identity(server: String = "silo-1", profile: String = "p-1") -> HTTPRequestIdentity {
        HTTPRequestIdentity(serverId: server, serverURL: "https://silo.example", profileId: profile, clientFamily: "tv")
    }

    private func store(_ transport: FakeAdvisoryTransport, _ session: Session) -> SiloAdvisoryAgeSetting {
        SiloAdvisoryAgeSetting(transport: transport, activeIdentity: { session.identity })
    }

    func testOffByDefaultOnASupportingServer() async {
        let transport = FakeAdvisoryTransport(revision: 38, isOn: false)
        let setting = store(transport, Session(identity()))
        XCTAssertNil(setting.isOn, "Nothing is known before the server answers")
        XCTAssertFalse(setting.showsAge)
        XCTAssertFalse(setting.isOffered)

        await setting.refresh()
        XCTAssertEqual(setting.isOn, false)
        XCTAssertFalse(setting.showsAge)
        XCTAssertTrue(setting.isOffered, "The switch is offered so the profile can turn it on")
    }

    func testOnWhenTheProfileTurnedItOn() async {
        let transport = FakeAdvisoryTransport(revision: 10, isOn: true)
        let setting = store(transport, Session(identity()))
        await setting.refresh()
        XCTAssertEqual(setting.isOn, true)
        XCTAssertTrue(setting.showsAge)
    }

    /// A server whose contract predates the setting is never asked for it.
    func testAnOlderServerOffersNothingAndIsNotAskedForTheValue() async {
        let transport = FakeAdvisoryTransport(revision: 9, isOn: true)
        let setting = store(transport, Session(identity()))
        await setting.refresh()
        XCTAssertNil(setting.isOn)
        XCTAssertFalse(setting.showsAge)
        XCTAssertFalse(setting.isOffered)
        let calls = await transport.calls
        XCTAssertEqual(calls, ["capabilities"])

        let none = FakeAdvisoryTransport(capabilities: .serverUpgradeRequired, isOn: true)
        let other = store(none, Session(identity()))
        await other.refresh()
        XCTAssertFalse(other.isOffered)
    }

    /// Emby and Jellyfin keep their settings on the device, so nothing is
    /// sent for them at all.
    func testEmbyAndJellyfinAreNeverAsked() async {
        for server in ["emby:abc", "jellyfin:abc"] {
            let transport = FakeAdvisoryTransport(revision: 38, isOn: true)
            let setting = store(transport, Session(identity(server: server)))
            await setting.refresh()
            XCTAssertFalse(setting.isOffered, server)
            XCTAssertFalse(setting.showsAge, server)
            let calls = await transport.calls
            XCTAssertEqual(calls, [], server)
        }
    }

    func testNoProfileMeansNothingIsAskedOrShown() async {
        let transport = FakeAdvisoryTransport(revision: 38, isOn: true)
        let setting = store(transport, Session(nil))
        await setting.refresh()
        XCTAssertFalse(setting.showsAge)
        let calls = await transport.calls
        XCTAssertEqual(calls, [])
    }

    /// A read that fails says nothing about the setting: no age and no
    /// switch on a first read, and an earlier answer stays on a later one.
    func testAFailedReadShowsNothingAndKeepsAnEarlierAnswer() async {
        let transport = FakeAdvisoryTransport(revision: 38, isOn: true)
        await transport.failReads(true)
        let setting = store(transport, Session(identity()))
        await setting.refresh()
        XCTAssertNil(setting.isOn)
        XCTAssertFalse(setting.showsAge)

        await transport.failReads(false)
        await setting.refresh()
        XCTAssertTrue(setting.showsAge)

        await transport.failReads(true)
        await setting.refresh()
        XCTAssertTrue(setting.showsAge, "A dropped connection doesn't take the age off the page")
        await transport.setCapabilities(.failed(.transport(description: "offline")))
        await setting.refresh()
        XCTAssertTrue(setting.showsAge)
    }

    /// One profile's answer is never another's, and a slow reply for the
    /// profile that was left doesn't land on the one in use.
    func testAnAnswerBelongsToItsServerAndProfile() async {
        let transport = FakeAdvisoryTransport(revision: 38, isOn: true)
        let session = Session(identity(profile: "parent"))
        let setting = store(transport, session)
        await setting.refresh()
        XCTAssertTrue(setting.showsAge)

        session.identity = identity(profile: "child")
        XCTAssertNil(setting.isOn, "The parent's answer isn't the child's")
        XCTAssertFalse(setting.showsAge)

        // The child's read is under way when the profile changes back.
        await transport.setValue(false)
        await transport.holdReads()
        let slow = Task { await setting.refresh() }
        await transport.waitForHeldRead()
        session.identity = identity(profile: "parent")
        await transport.releaseReads()
        await slow.value
        XCTAssertEqual(setting.isOn, true, "The child's reply must not replace the parent's answer")
    }

    /// Sign-in, a profile change and Settings opening can all ask together.
    func testOverlappingReadsForOneProfileAskTheServerOnce() async {
        let transport = FakeAdvisoryTransport(revision: 38, isOn: true)
        let setting = store(transport, Session(identity()))
        await transport.holdReads()
        let first = Task { await setting.refresh() }
        await transport.waitForHeldRead()
        let second = Task { await setting.refresh() }
        // Lets the second call reach the read already under way.
        await Task.yield()
        await transport.releaseReads()
        await first.value
        await second.value
        XCTAssertTrue(setting.showsAge)
        let calls = await transport.calls
        XCTAssertEqual(calls, ["capabilities", "read"])

        // A later call asks again.
        await setting.refresh()
        let later = await transport.calls
        XCTAssertEqual(later, ["capabilities", "read", "capabilities", "read"])
    }

    func testTurningItOnIsShownAtOnceAndSavedToTheProfile() async {
        let transport = FakeAdvisoryTransport(revision: 38, isOn: false)
        let setting = store(transport, Session(identity()))
        await setting.refresh()

        await setting.setOn(true)
        XCTAssertTrue(setting.showsAge)
        XCTAssertFalse(setting.saveFailed)
        let stored = await transport.value
        XCTAssertTrue(stored)
        let writes = await transport.writes
        XCTAssertEqual(writes.map(\.value), [true])
        XCTAssertEqual(writes.first?.profile, "p-1")
        XCTAssertFalse(writes.first?.mutationId.isEmpty ?? true)

        // Asking for what it already is sends nothing.
        await setting.setOn(true)
        let after = await transport.writes
        XCTAssertEqual(after.count, 1)
    }

    func testAFailedSavePutsTheSwitchBack() async {
        let transport = FakeAdvisoryTransport(revision: 38, isOn: false)
        let setting = store(transport, Session(identity()))
        await setting.refresh()
        await transport.failWrites(true)

        await setting.setOn(true)
        XCTAssertEqual(setting.isOn, false, "The server still holds off")
        XCTAssertFalse(setting.showsAge)
        XCTAssertTrue(setting.saveFailed)

        await transport.failWrites(false)
        await setting.setOn(true)
        XCTAssertTrue(setting.showsAge)
        XCTAssertFalse(setting.saveFailed)
    }

    /// The switch can't be used before the server has answered, so a title
    /// page can't be made to show an age the profile never asked for.
    func testNothingIsSavedBeforeTheServerHasAnswered() async {
        let transport = FakeAdvisoryTransport(revision: 38, isOn: false)
        let setting = store(transport, Session(identity()))
        await setting.setOn(true)
        XCTAssertFalse(setting.showsAge)
        let writes = await transport.writes
        XCTAssertTrue(writes.isEmpty)
    }

    /// A read that started before a change must not put the old value back.
    func testAReadUnderWayDoesNotUndoAChange() async {
        let transport = FakeAdvisoryTransport(revision: 38, isOn: false)
        let setting = store(transport, Session(identity()))
        await setting.refresh()

        await transport.holdReads()
        let slow = Task { await setting.refresh() }
        await transport.waitForHeldRead()
        await setting.setOn(true)
        await transport.releaseReads(answering: false)
        await slow.value
        XCTAssertTrue(setting.showsAge)
    }
}

/// The active server and profile, which a test can change mid-flight.
@MainActor
private final class Session {
    var identity: HTTPRequestIdentity?

    init(_ identity: HTTPRequestIdentity?) {
        self.identity = identity
    }
}

/// A settings service that answers from memory and records what it was asked.
private actor FakeAdvisoryTransport: SiloAdvisoryAgeTransport {
    struct Write: Equatable {
        let value: Bool
        let profile: String
        let mutationId: String
    }

    private var capabilitiesAnswer: SettingsCapabilitiesResult
    private(set) var value: Bool
    private(set) var calls: [String] = []
    private(set) var writes: [Write] = []
    private var readsFail = false
    private var writesFail = false
    private var holdsReads = false
    private var heldRead: CheckedContinuation<Bool?, Never>?
    private var heldReadWaiter: CheckedContinuation<Void, Never>?

    init(capabilities: SettingsCapabilitiesResult, isOn: Bool) {
        capabilitiesAnswer = capabilities
        value = isOn
    }

    init(revision: Int, isOn: Bool) {
        self.init(capabilities: .available(SettingsContractCapabilities(
            apiVersion: 1, revision: revision, contractEtag: "\"etag\"", definitionCount: 60,
            scopes: ["profile"], supportsBatchedEffective: true, supportsIdempotentWrites: true,
            supportsAtomicShortcuts: true
        )), isOn: isOn)
    }

    func setCapabilities(_ answer: SettingsCapabilitiesResult) { capabilitiesAnswer = answer }
    func setValue(_ value: Bool) { self.value = value }
    func failReads(_ fail: Bool) { readsFail = fail }
    func failWrites(_ fail: Bool) { writesFail = fail }
    func holdReads() { holdsReads = true }

    /// Returns once a read is waiting to be released.
    func waitForHeldRead() async {
        guard heldRead == nil else { return }
        await withCheckedContinuation { heldReadWaiter = $0 }
    }

    /// Lets the waiting read finish, with `answering` in place of the stored
    /// value when it's given.
    func releaseReads(answering: Bool? = nil) {
        holdsReads = false
        heldRead?.resume(returning: answering)
        heldRead = nil
    }

    func capabilities(_ identity: HTTPRequestIdentity) async -> SettingsCapabilitiesResult {
        calls.append("capabilities")
        return capabilitiesAnswer
    }

    func isOn(_ identity: HTTPRequestIdentity) async throws -> Bool {
        calls.append("read")
        if holdsReads {
            let answer = await withCheckedContinuation { (continuation: CheckedContinuation<Bool?, Never>) in
                heldRead = continuation
                heldReadWaiter?.resume()
                heldReadWaiter = nil
            }
            if let answer { return answer }
        }
        if readsFail { throw SettingsAPIError.transport(description: "offline") }
        return value
    }

    func setOn(_ value: Bool, mutationId: String, identity: HTTPRequestIdentity) async throws {
        calls.append("write")
        if writesFail { throw SettingsAPIError.transport(description: "offline") }
        writes.append(Write(value: value, profile: identity.profileId, mutationId: mutationId))
        self.value = value
    }
}
