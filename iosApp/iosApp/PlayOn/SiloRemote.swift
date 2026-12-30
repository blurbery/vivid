import Foundation
import os

/// Silo Control: the devices signed in to one Silo profile that have an app
/// open, and starting a title on one of them. Silo keeps the list and passes
/// the messages on, so the devices never talk to each other and it needs no
/// local network access. A server without it isn't asked again.
/// See Silo's `docs/playback-api.md`, Remote devices.
enum SiloRemote {
    struct Device: Decodable, Equatable, Sendable, Identifiable {
        let id: String
        let name: String
        let platform: String
        var sessionId: String?
        var contentId: String?

        var isPlaying: Bool { sessionId?.isEmpty == false }
    }

    /// Something this device is asked to do.
    struct Command: Decodable, Equatable, Sendable {
        let id: String
        let action: String
        var operationId: String?
        var operationAction: String?
        var contentId: String?
        var fileId: String?
        var position: Double?
        var sessionId: String?
        var playbackAttemptId: String?
        var requestedByName: String?
        var executeAtMs: Int64?
        let expiresAtMs: Int64
    }

    struct Operation: Decodable, Equatable, Sendable {
        let id: String
        let status: String
        var reason: String?
    }

    struct Snapshot: Decodable, Equatable, Sendable {
        let selfId: String
        let revision: Int64
        let serverMs: Int64
        let devices: [Device]
        let commands: [Command]
        let operations: [Operation]
    }

    /// What this device plays now, for the others' lists.
    struct Playing: Equatable, Sendable {
        let sessionId: String
        let contentId: String
        let position: Double
        let isPaused: Bool
    }

    struct Launch: Equatable, Sendable {
        let contentId: String
        let fileId: Int
        let position: Double
    }

    enum Result: String, Sendable {
        case ready, failed, ended, started, applied
    }

    struct Response: Equatable, Sendable {
        let commandId: String
        let result: Result
        var sessionId: String?
        var position: Double?
    }

    static let launchFeature = "playback_launch_v1"
}

/// The requests, so tests can stand in for the server.
protocol SiloRemoteService: Sendable {
    /// False when the active server isn't a Silo with Silo Control.
    func isAvailable() async throws -> Bool
    /// Reports this device and returns the list. With a `revision` it waits
    /// up to ten seconds for something to change. Nil when the active account
    /// is no longer on such a server.
    func sync(playing: SiloRemote.Playing?, revision: Int64?) async throws -> SiloRemote.Snapshot?
    func launch(_ title: SiloRemote.Launch, on deviceID: String, id: UUID) async throws -> SiloRemote.Snapshot?
    func respond(_ response: SiloRemote.Response) async throws
    /// Nothing more will be asked.
    func end() async
}

extension SiloRemoteService {
    func end() async {}
}

struct SiloRemoteClient: SiloRemoteService {
    /// Nil sends as this device's own sign-in, which is what the Apple TV
    /// plays with.
    var controller: SiloRemoteController?

    func end() async { await controller?.end() }

    func isAvailable() async throws -> Bool {
        if let controller, !(await controller.canOpen()) { return false }
        guard await MainActor.run(body: { MediaServerProvider.active == .silo }) else { return false }
        return try await VividAPI.shared.playbackV3Capability().features.contains(SiloRemote.launchFeature)
    }

    func sync(playing: SiloRemote.Playing?, revision: Int64?) async throws -> SiloRemote.Snapshot? {
        struct Body: Encodable {
            let name: String
            let platform: String
            let session_id: String?
            let content_id: String?
            let position: Double?
            let paused: Bool?
            let revision: Int64?
            let wait_ms: Int?
        }
        return try await send("sync", Body(
            name: PlayOnDevice.name, platform: PlayOnDevice.platform,
            session_id: playing?.sessionId, content_id: playing?.contentId, position: playing?.position,
            paused: playing?.isPaused, revision: revision, wait_ms: revision == nil ? nil : 10_000
        ))
    }

    func launch(_ title: SiloRemote.Launch, on deviceID: String, id: UUID) async throws -> SiloRemote.Snapshot? {
        struct Body: Encodable {
            let id: String
            let action = "launch"
            let target_ids: [String]
            let content_id: String
            let file_id: String
            let position: Double
        }
        return try await send("operations", Body(
            id: id.uuidString.lowercased(), target_ids: [deviceID], content_id: title.contentId,
            file_id: String(title.fileId), position: title.position
        ))
    }

    func respond(_ response: SiloRemote.Response) async throws {
        struct Body: Encodable {
            let command_id: String
            let result: String
            let session_id: String?
            let position: Double?
        }
        let _: SiloRemote.Snapshot? = try await send("responses", Body(
            command_id: response.commandId, result: response.result.rawValue,
            session_id: response.sessionId, position: response.position
        ))
    }

    private func send<Answer: Decodable>(_ route: String, _ body: some Encodable) async throws -> Answer? {
        let data = try JSONEncoder().encode(body)
        let path = "/api/v2/playback/remote/" + route
        if let controller {
            return try HTTPClient.makeJSONDecoder().decode(Answer.self, from: try await controller.send(path: path, body: data))
        }
        // The server has said it has this, so an expired sign-in is renewed.
        guard let response = try await HTTPClient.shared.optionalSiloV2Request(
            method: "POST", path: path, body: data,
            quietStatuses: [403, 404, 409], refreshesSession: true
        ) else { return nil }
        return try HTTPClient.makeJSONDecoder().decode(Answer.self, from: response.data)
    }
}

/// The phone's own sign-in to Silo Control. Silo tells devices apart by
/// their sign-in, and iCloud gives a person's devices the same one, so with
/// it the phone would take the Apple TV's place in the list. This one is
/// approved by the profile in use, and ended with the panel. Until Silo has
/// ended it, its access token is kept in this device's Keychain, so one left
/// by a crash is ended on the next launch. A profile with a PIN can't use
/// it: Silo ties the PIN's proof to the sign-in it was typed in.
actor SiloRemoteController {
    func canOpen() async -> Bool {
        guard let auth = await TokenStore.shared.captureOrdinaryRequestAuth(), auth.accessToken != nil else { return false }
        return auth.profileToken == nil
    }

    private var opened: (auth: CapturedOrdinaryRequestAuth, own: CapturedOrdinaryRequestAuth)?
    private var isEnded = false

    /// Fails once another account or profile is in use, so nothing asked
    /// for one is ever sent as the other.
    func send(path: String, body: Data) async throws -> Data {
        let session = try await open()
        guard await TokenStore.shared.currentOrdinaryRequestAuth(matchingIdentityOf: session.auth) != nil else {
            throw HTTPError.requestIdentityChanged
        }
        return try await HTTPClient.shared.post(path: path, body: body, as: session.own)
    }

    private func open() async throws -> (auth: CapturedOrdinaryRequestAuth, own: CapturedOrdinaryRequestAuth) {
        if let opened { return opened }
        guard !isEnded, let auth = await TokenStore.shared.captureOrdinaryRequestAuth(), auth.accessToken != nil else {
            throw CancellationError()
        }
        guard auth.profileToken == nil else { throw CancellationError() }
        // Closing the panel cancels this. Silo can have made the session by
        // then, so its answer is always heard, and ended below.
        let approved = try await Task { try await AuthService.shared.approvedSiloSession(as: auth) }.value
        SiloRemoteLeftovers.add(serverURL: auth.account.serverURL, accessToken: approved.accessToken)
        let own = CapturedOrdinaryRequestAuth(
            account: auth.account, credentialOwner: auth.credentialOwner, accessToken: approved.accessToken,
            profileId: auth.profileId, profileToken: nil
        )
        // Asked first: the panel can close, and `end()` run, while it waits.
        let isSameSignIn = await TokenStore.shared.currentOrdinaryRequestAuth(matchingIdentityOf: auth) != nil
        guard isSameSignIn, !isEnded, !Task.isCancelled else {
            SiloRemoteLeftovers.release(accessToken: approved.accessToken)
            Task { await SiloRemoteLeftovers.signOut() }
            throw CancellationError()
        }
        opened = (auth, own)
        return (auth, own)
    }

    func end() async {
        isEnded = true
        guard let token = opened?.own.accessToken else { return }
        opened = nil
        SiloRemoteLeftovers.release(accessToken: token)
        await SiloRemoteLeftovers.signOut()
    }
}

/// The panel's sign-ins Silo hasn't confirmed ended, in this device's
/// Keychain only.
enum SiloRemoteLeftovers {
    struct Session: Codable, Equatable {
        let serverURL: String
        let accessToken: String
    }

    private struct State {
        /// The access tokens an open panel is using, which stay.
        var inUse: Set<String> = []
        /// The list, while the Keychain won't save it.
        var unsaved: [Session]?
    }

    private static let key = "vivid.silo.panel.sessions.v1"
    private static let state = OSAllocatedUnfairLock(initialState: State())

    static func add(serverURL: String, accessToken: String) {
        change {
            $1.insert(accessToken)
            $0.append(Session(serverURL: serverURL, accessToken: accessToken))
        }
    }

    /// The panel is done with its own.
    static func release(accessToken: String) {
        _ = state.withLock { $0.inUse.remove(accessToken) }
    }

    /// The ones no open panel is using.
    static func all() -> [Session] {
        state.withLock { state in read(state).filter { !state.inUse.contains($0.accessToken) } }
    }

    /// Ends each of those. A server that can't be reached or can't answer, or
    /// an account switch under way, is tried again, and after that on the next
    /// launch.
    static func signOut(
        pause: Duration = .seconds(3),
        end: @Sendable (Session) async -> Bool = {
            await HTTPClient.shared.logoutSession(serverURL: $0.serverURL, accessToken: $0.accessToken)
        }
    ) async {
        for attempt in 1...3 {
            for session in all() where await end(session) {
                change { sessions, _ in sessions.removeAll { $0 == session } }
            }
            if all().isEmpty || attempt == 3 { return }
            try? await Task.sleep(for: pause)
        }
    }

    private static func change(_ edit: @Sendable (inout [Session], inout Set<String>) -> Void) {
        state.withLock { state in
            var sessions = read(state)
            edit(&sessions, &state.inUse)
            let keychain = SharedKeychain(audience: .currentUser)
            var isSaved = false
            if sessions.isEmpty {
                isSaved = keychain.delete(key)
            } else if let data = try? JSONEncoder().encode(sessions) {
                isSaved = keychain.set(String(decoding: data, as: UTF8.self), for: key)
            }
            state.unsaved = isSaved ? nil : sessions
        }
    }

    private static func read(_ state: State) -> [Session] {
        if let unsaved = state.unsaved { return unsaved }
        guard let raw = SharedKeychain(audience: .currentUser).get(key) else { return [] }
        return (try? JSONDecoder().decode([Session].self, from: Data(raw.utf8))) ?? []
    }
}

extension HTTPClient {
    /// A signed request as one captured sign-in, whichever is in use now. It
    /// never renews that sign-in.
    fileprivate func post(path: String, body: Data, as auth: CapturedOrdinaryRequestAuth) async throws -> Data {
        let dispatchRevision = try captureRequestDispatchRevision()
        var request = try buildRequest(serverUrl: auth.account.serverURL, method: "POST", path: path, query: [:], body: nil)
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        attachOrdinaryAuthHeaders(&request, auth: auth)
        let (data, response) = try await perform(request: request, dispatchRevision: dispatchRevision, reportReachability: false)
        try ensureSuccess(data, response, method: "POST", quietStatuses: [401, 403, 404, 409])
        return data
    }
}

/// How this device appears in the others' lists.
enum PlayOnDevice {
    #if os(tvOS)
    static let platform = "tvos"
    #else
    static let platform = "ios"
    #endif

    /// "Living Room" where tvOS tells. UIKit gives an app only the model, so
    /// the network name is used instead: "Living-Room.local". An Apple TV
    /// always adds a short code, so two are never taken for each other.
    /// Vivid's own list leaves it out.
    static let name: String = {
        let device = AppleDeviceIdentity.current
        #if os(tvOS)
        var name = device.name
        #if !targetEnvironment(simulator)
        var buffer = [CChar](repeating: 0, count: 256)
        if name == "Apple TV", gethostname(&buffer, buffer.count - 1) == 0,
           let room = roomName(networkName: String(cString: buffer)) { name = room }
        #endif
        return coded(name: name, id: device.id)
        #else
        return device.name
        #endif
    }()

    static func coded(name: String, id: String) -> String {
        "\(name) (\(id.filter { $0.isLetter || $0.isNumber }.suffix(4).uppercased()))"
    }

    /// The name without that code.
    static func plain(_ name: String) -> String {
        name.replacingOccurrences(of: #" \([0-9A-Z]{4}\)$"#, with: "", options: .regularExpression)
    }

    /// Nil for a name that doesn't come from the person's own.
    static func roomName(networkName: String) -> String? {
        let host = networkName.split(separator: ".").first.map(String.init) ?? ""
        let name = host.replacingOccurrences(of: "-", with: " ").trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name.lowercased() != "localhost", name.lowercased() != "apple tv",
              name.contains(where: \.isLetter) else { return nil }
        return String(name.prefix(60))
    }
}

/// The playback attempt Silo set aside for a title another device started
/// here. The player's next start of that file has to use it, and only once,
/// or Silo counts it as a different playback.
final class SiloReservedStart: Sendable {
    static let shared = SiloReservedStart()

    private struct Reservation {
        let attemptID: String
        let contentID: String
        let fileID: Int
    }

    /// The title would play another file than the one asked for.
    struct OtherFile: Error {}

    private let reservation = OSAllocatedUnfairLock<Reservation?>(initialState: nil)

    func reserve(attemptID: String, contentID: String, fileID: Int) {
        reservation.withLock { $0 = Reservation(attemptID: attemptID, contentID: contentID, fileID: fileID) }
    }

    /// The attempt to start this file with, or nil for an ordinary start.
    /// Another title's start ends the reservation: something else was
    /// played. Another file of the same title throws, as the asked one is gone.
    func take(contentID: String, fileID: Int) throws -> String? {
        try reservation.withLock { held in
            defer { held = nil }
            guard let held, held.contentID == contentID else { return nil }
            guard held.fileID == fileID else { throw OtherFile() }
            return held.attemptID
        }
    }

    func clear() {
        reservation.withLock { $0 = nil }
    }
}
