import Foundation
import Synchronization

/// One Emby or Jellyfin sign-in whose request was refused with a 401, with
/// what's needed to ask its server about it. Built by the connection, so the
/// check goes to the address, and carries the headers, any other request of
/// that sign-in does.
struct NativeSignInSubject: Sendable {
    let provider: MediaServerProvider
    let auth: CapturedOrdinaryRequestAuth
    let userID: String
    /// `GET /Users/{id}` for the account's own user, signed.
    let accountRequest: URLRequest
    /// The connection's own session, which refuses redirects.
    let session: URLSession
    /// Stands in for the address check's session in tests.
    let identitySession: URLSession?
}

extension URLError {
    private static let unconfirmedRefusalKey = "VividUnconfirmedRefusal"

    /// What a 401 Vivid couldn't confirm is reported as. It reads and retries
    /// like a server that can't be reached, but a reply did refuse the
    /// request, so nothing may play a downloaded copy in its place.
    static var unconfirmedRefusal: URLError {
        URLError(.cannotConnectToHost, userInfo: [unconfirmedRefusalKey: true])
    }

    var isUnconfirmedRefusal: Bool { errorUserInfo[Self.unconfirmedRefusalKey] != nil }
}

/// Decides whether a 401 from Emby or Jellyfin really ended the sign-in.
///
/// A 401 alone doesn't say so: Jellyfin sends one for a library or
/// collection the user can't see, and so does another server at the same
/// local address on a different network, or a sign-in proxy, for any token.
/// So before anything is deleted the address must report the identity saved
/// for this server, and then one signed request for the account itself must
/// be refused too. The address is asked for its identity again afterwards,
/// in case the device moved to another network in between. Anything unclear
/// keeps the sign-in.
///
/// Requests refused together share one check, the check has `timeLimit` in
/// all, and nothing in it is repeated or checked in turn. An answer that
/// keeps the sign-in also serves requests refused in the next few seconds
/// (`reuseInterval`, counted from the answer and never extended), so a page
/// that asks for one thing after another doesn't start a check for each,
/// while a sign-in that ends later is still noticed.
actor NativeSignInCheck {
    static let shared = NativeSignInCheck()

    enum Verdict: Equatable, Sendable {
        /// The server still accepts the sign-in: only that request was refused.
        case accepted
        /// The server refused the sign-in, which is now cleared.
        case expired
        /// Emby's parental controls don't let the account in right now.
        case restricted
        /// Another server, no server or an unclear answer.
        case unconfirmed
        /// The refused sign-in is no longer the active one.
        case superseded
    }

    /// What's saved about a server that can tell it from another one.
    struct SavedServer: Equatable, Sendable {
        let remoteServerID: String?
        let name: String?
    }

    static let timeLimit: Duration = .seconds(10)
    static let relearnInterval: Duration = .seconds(300)

    /// The store the connection's sign-in lives in.
    nonisolated let tokenStore: TokenStore
    private let reuseInterval: Duration
    private let timeLimit: Duration
    private let savedServer: @Sendable (_ serverID: String) async -> SavedServer?
    private let saveIdentity: @Sendable (_ remoteServerID: String, _ serverID: String) async -> Void
    private let sessionExpired: @Sendable (SessionExpiryEvent) async -> Void
    private let serverUnconfirmed: @Sendable (_ serverURL: String) async -> Void

    private var running = Set<RefreshAccountIdentity>()
    private var waiters: [RefreshAccountIdentity: [UUID: CheckedContinuation<Verdict?, Never>]] = [:]
    private var recent: (account: RefreshAccountIdentity, verdict: Verdict, at: ContinuousClock.Instant)?
    /// When each sign-in's server may be asked for its identity again.
    private nonisolated let identityReads = Mutex<[RefreshAccountIdentity: ContinuousClock.Instant]>([:])

    init(
        tokenStore: TokenStore = .shared,
        reuseInterval: Duration = .seconds(5),
        timeLimit: Duration = NativeSignInCheck.timeLimit,
        savedServer: @escaping @Sendable (String) async -> SavedServer? = { serverID in
            await MainActor.run {
                ServerRegistry.shared.entry(with: serverID).map {
                    SavedServer(remoteServerID: $0.remoteServerID, name: $0.fetchedName)
                }
            }
        },
        saveIdentity: @escaping @Sendable (String, String) async -> Void = { remoteServerID, serverID in
            await MainActor.run {
                ServerRegistry.shared.learnRemoteServerID(remoteServerID, forServerID: serverID, replacingSaved: true)
            }
        },
        sessionExpired: @escaping @Sendable (SessionExpiryEvent) async -> Void = { event in
            await MainActor.run { NotificationCenter.default.post(name: .vividSessionExpired, object: event) }
        },
        serverUnconfirmed: @escaping @Sendable (String) async -> Void = { serverURL in
            // The address in use may be another server's on this network,
            // while another of the server's addresses still reaches it.
            ServerRouteCoordinator.nativeRequestFailed(URLError(.cannotConnectToHost), serverURL: serverURL)
        }
    ) {
        self.tokenStore = tokenStore
        self.reuseInterval = reuseInterval
        self.timeLimit = timeLimit
        self.savedServer = savedServer
        self.saveIdentity = saveIdentity
        self.sessionExpired = sessionExpired
        self.serverUnconfirmed = serverUnconfirmed
    }

    // MARK: - A refused request

    /// The verdict on a refused request's sign-in, joining a check already
    /// running for it. Nil once the caller is cancelled, which it learns at
    /// once; the check itself carries on for the others.
    func verdict(for subject: NativeSignInSubject) async -> Verdict? {
        let account = subject.auth.account
        if let recent, recent.account == account, recent.at.duration(to: .now) < reuseInterval { return recent.verdict }
        let waiter = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: nil)
                    return
                }
                waiters[account, default: [:]][waiter] = continuation
                start(subject)
            }
        } onCancel: {
            Task { await self.stopWaiting(waiter, for: account) }
        }
    }

    private func stopWaiting(_ waiter: UUID, for account: RefreshAccountIdentity) {
        waiters[account]?.removeValue(forKey: waiter)?.resume(returning: nil)
    }

    private func start(_ subject: NativeSignInSubject) {
        guard running.insert(subject.auth.account).inserted else { return }
        Task { finish(subject.auth.account, with: await check(subject)) }
    }

    private func finish(_ account: RefreshAccountIdentity, with verdict: Verdict) {
        running.remove(account)
        switch verdict {
        case .accepted, .restricted, .unconfirmed: recent = (account, verdict, ContinuousClock.now)
        case .expired, .superseded: break
        }
        for continuation in (waiters.removeValue(forKey: account) ?? [:]).values { continuation.resume(returning: verdict) }
    }

    private func check(_ subject: NativeSignInSubject) async -> Verdict {
        let account = subject.auth.account
        let saved = await savedServer(account.serverId)
        switch await answer(for: subject, saved: saved) {
        case .accepted:
            return .accepted
        case .restricted:
            return .restricted
        case .unclear:
            await serverUnconfirmed(account.serverURL)
            return .unconfirmed
        case .refused:
            // Only the sign-in that was refused: a switch or a new sign-in
            // meanwhile has another account epoch, address or token. The
            // profile may have been chosen since, so it's read again.
            guard let current = await tokenStore.captureOrdinaryRequestAuth(),
                  current.account == account, current.accessToken == subject.auth.accessToken,
                  let event = await tokenStore.invalidateNativeToken(current)
            else { return .superseded }
            if await tokenStore.shouldConsumeSessionExpiryEvent(event) { await sessionExpired(event) }
            return .expired
        }
    }

    private enum Answer: Sendable {
        case accepted, refused, restricted, unclear
    }

    /// What the saved server says about the sign-in, in at most `timeLimit`.
    private func answer(for subject: NativeSignInSubject, saved: SavedServer?) async -> Answer {
        guard let saved else { return .unclear }
        let timeLimit = timeLimit
        return await withTaskGroup(of: Answer.self) { group in
            group.addTask {
                guard await Self.isSavedServer(saved, answering: subject) else { return .unclear }
                let answer = await Self.askAccount(subject)
                guard answer == .refused else { return answer }
                return await Self.isSavedServer(saved, answering: subject) ? .refused : .unclear
            }
            group.addTask {
                try? await Task.sleep(for: timeLimit)
                return .unclear
            }
            let first = await group.next() ?? .unclear
            group.cancelAll()
            return first
        }
    }

    /// Whether the address reports the identity saved for this server, asked
    /// without credentials. A server whose identity was never saved (it last
    /// signed in on an older version) counts only when it is the same type
    /// and reports the name saved for it. Without either there's nothing to
    /// tell it from another server, so the sign-in is kept.
    private static func isSavedServer(_ saved: SavedServer, answering subject: NativeSignInSubject) async -> Bool {
        guard let reported = await reportedIdentity(of: subject) else { return false }
        if let id = saved.remoteServerID { return reported.id == id }
        guard let name = saved.name, !name.isEmpty, reported.product ?? subject.provider == subject.provider else { return false }
        return reported.name == name
    }

    private static func reportedIdentity(of subject: NativeSignInSubject) async -> ServerAddressProbe.NativeIdentity? {
        await ServerAddressProbe.nativeIdentity(at: subject.auth.account.serverURL, provider: subject.provider,
                                                session: subject.identitySession)
    }

    /// Asks for the account's own user once. Only a reply that names that
    /// user shows the sign-in works: a proxy's page can answer 200 as well.
    private static func askAccount(_ subject: NativeSignInSubject) async -> Answer {
        guard let (data, response) = try? await subject.session.data(for: subject.accountRequest),
              let http = response as? HTTPURLResponse else { return .unclear }
        switch http.statusCode {
        case 200..<300:
            guard let user = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let id = user["Id"] as? String, comparable(id) == comparable(subject.userID) else { return .unclear }
            return .accepted
        case 401:
            if subject.provider == .emby, EmbyConnection.isParentalRefusal(http) { return .restricted }
            return asksForAProxySignIn(http) ? .unclear : .refused
        default:
            return .unclear
        }
    }

    /// Whether something in front of the server wants its own user name and
    /// password. Emby and Jellyfin never ask for these kinds of sign-in, so
    /// the 401 says nothing about the account.
    private static func asksForAProxySignIn(_ response: HTTPURLResponse) -> Bool {
        // One header can offer several, separated by commas as their own
        // parameters are.
        (response.value(forHTTPHeaderField: "WWW-Authenticate") ?? "").split(separator: ",").contains { part in
            let scheme = part.trimmingCharacters(in: .whitespaces).prefix { $0 != " " }.lowercased()
            return ["basic", "digest", "negotiate", "ntlm"].contains(scheme)
        }
    }

    /// Jellyfin writes the same user ID with and without dashes.
    private static func comparable(_ id: String) -> String {
        id.replacingOccurrences(of: "-", with: "").lowercased()
    }

    // MARK: - Learning a server's identity

    /// Called after every request the server accepted. The first for each
    /// sign-in reads the server's identity in the background, so a later
    /// refusal can be checked against it: a server with one address never
    /// had it saved. A saved identity that no longer matches is replaced,
    /// since a server set up again at the same address reports a new one and
    /// signing in to it again would otherwise never be recognised.
    nonisolated func requestAccepted(_ account: RefreshAccountIdentity, subject: () -> NativeSignInSubject?) {
        guard claimIdentityRead(account), let subject = subject() else { return }
        Task(priority: .utility) { await self.learnIdentity(subject) }
    }

    /// One read at a time. A read that settled nothing may be tried again
    /// after `relearnInterval`.
    private nonisolated func claimIdentityRead(_ account: RefreshAccountIdentity) -> Bool {
        let now = ContinuousClock.now
        return identityReads.withLock { reads in
            if let next = reads[account], now < next { return false }
            reads[account] = now + Self.relearnInterval
            return true
        }
    }

    /// The identity is saved only when the same address reports it both
    /// before and after accepting this sign-in as its own user.
    func learnIdentity(_ subject: NativeSignInSubject) async {
        let account = subject.auth.account
        guard let saved = await savedServer(account.serverId),
              let reported = await Self.reportedIdentity(of: subject) else { return }
        if reported.id != saved.remoteServerID {
            guard await Self.askAccount(subject) == .accepted,
                  await Self.reportedIdentity(of: subject)?.id == reported.id,
                  await tokenStore.refreshAccountIdentity() == account else { return }
            await saveIdentity(reported.id, account.serverId)
            // One that couldn't be saved is read again later.
            guard await savedServer(account.serverId)?.remoteServerID == reported.id else { return }
        }
        // Settled for as long as this sign-in lasts.
        identityReads.withLock { $0[account] = ContinuousClock.now + .seconds(365 * 86_400) }
    }
}
