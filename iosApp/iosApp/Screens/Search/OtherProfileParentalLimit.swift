import Foundation

/// Whether the signed-in Emby or Jellyfin account has a parental limit, which
/// keeps its search to its own library as a Silo kids profile's is. The
/// server is asked before each search, so a limit set meanwhile counts at once.
/// Only a limit it reports is kept, for half a minute in memory and for that
/// sign-in only, so a limited account's typing doesn't ask again each time.
actor OtherProfileParentalLimit {
    static let shared = OtherProfileParentalLimit()
    /// A limit lifted on the server counts within this long.
    static let lifetime: Duration = .seconds(30)

    typealias Read = @Sendable (CapturedOrdinaryRequestAuth) async -> Bool?

    private let signIn: @Sendable () async -> CapturedOrdinaryRequestAuth?
    private let read: Read
    private var limited: (account: RefreshAccountIdentity, at: ContinuousClock.Instant)?

    /// The arguments are for tests.
    init(signIn: @escaping @Sendable () async -> CapturedOrdinaryRequestAuth? = OtherProfileParentalLimit.liveSignIn,
         read: @escaping Read = OtherProfileParentalLimit.readFromServer) {
        self.signIn = signIn
        self.read = read
    }

    /// The account's limit, or nil while it isn't known. Nil too when the
    /// live session isn't on `serverID`, or changed while the server was
    /// answering.
    func isLimited(serverID: String) async -> Bool? {
        guard let auth = await signIn(), auth.account.serverId == serverID else { return nil }
        if let limited, limited.account == auth.account, limited.at.duration(to: .now) < Self.lifetime { return true }
        guard let isLimited = await read(auth), await signIn()?.account == auth.account else { return nil }
        limited = isLimited ? (auth.account, .now) : nil
        return isLimited
    }

    @Sendable static func liveSignIn() async -> CapturedOrdinaryRequestAuth? {
        await TokenStore.shared.captureOrdinaryRequestAuth()
    }

    @Sendable static func readFromServer(_ auth: CapturedOrdinaryRequestAuth) async -> Bool? {
        switch MediaServerProvider.forServerID(auth.account.serverId) {
        case .emby: await (try? EmbyConnection.current(matching: auth))?.hasParentalLimit()
        case .jellyfin: await (try? JellyfinConnection.current(matching: auth))?.hasParentalLimit()
        case .silo: nil
        }
    }
}
