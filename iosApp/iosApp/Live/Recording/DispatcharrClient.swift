import Foundation

/// Asks the viewer's own Dispatcharr server to record, and what it has
/// recorded, and nothing else: `Ask` is every request there is. It can't read
/// or change users, channels, providers or settings, whatever its key may do.
///
/// It has a session of its own, with no cookies and nothing on disk, and never
/// uses a media server's client or a playlist's login. The key goes only in a
/// header, only to the address it's for, and never into an error or a log.
struct DispatcharrClient: Sendable {
    enum Ask: Hashable, Sendable {
        case version
        /// Once, for a token that lasts half an hour and is never kept.
        case signIn(username: String, password: String)
        /// Who the key or token belongs to.
        case user
        case key
        /// Replaces any key there was, so it's asked for only when there's none.
        case makeKey
        case recordings
        case record(LiveRecordingOrder)
        case stop(Int)
        /// One that's still to come, or one that's been made, with its file.
        case delete(Int)
    }

    enum Credential: Hashable, Sendable {
        case nobody
        case token(String)
        case key(String)
    }

    /// Sends one request and gives back the body and HTTP status.
    typealias Send = @Sendable (URLRequest) async throws -> (Data, Int)

    var send: Send

    static let live = DispatcharrClient(send: { request in
        let (data, response) = try await session.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    })

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForResource = 60
        return URLSession(configuration: configuration, delegate: DispatcharrRedirects(), delegateQueue: nil)
    }()

    // MARK: Signing in

    /// The first version that lets a user who isn't its admin record.
    static let oldest = [0, 30]

    /// What the server calls itself, such as "0.35.1".
    func version(_ server: URL) async throws -> String {
        guard let version = DispatcharrReply.version(try await ask(.version, of: server, as: .nobody)) else { throw LiveRecordingError.notDispatcharr }
        let numbers = version.split(separator: ".").prefix(2).map { Int($0.prefix { $0.isNumber }) ?? 0 }
        // A version nobody can read isn't held against it.
        if numbers.count == 2, numbers.lexicographicallyPrecedes(Self.oldest) { throw LiveRecordingError.tooOld(version) }
        return version
    }

    /// Signs in once with the password of the server's web page, for the key
    /// that user has. Only a user without one is given one, as another app may
    /// be using it. Neither the password nor the token is kept.
    func key(_ server: URL, username: String, password: String) async throws -> String {
        guard let token = DispatcharrReply.token(try await ask(.signIn(username: username, password: password), of: server, as: .nobody)) else {
            throw LiveRecordingError.notDispatcharr
        }
        if let key = try DispatcharrReply.key(await ask(.key, of: server, as: .token(token))) { return key }
        guard let key = try DispatcharrReply.key(await ask(.makeKey, of: server, as: .token(token))) else { throw LiveRecordingError.fault }
        return key
    }

    func user(_ login: LiveRecordingLogin) async throws -> DispatcharrUser {
        try DispatcharrReply.user(await ask(.user, of: login.server, as: .key(login.key)))
    }

    // MARK: Recordings

    func recordings(_ login: LiveRecordingLogin, now: Date) async throws -> [LiveRecording] {
        try DispatcharrReply.recordings(await ask(.recordings, of: login.server, as: .key(login.key)), now: now)
    }

    func record(_ order: LiveRecordingOrder, _ login: LiveRecordingLogin, now: Date) async throws -> LiveRecording {
        guard let made = try DispatcharrReply.recording(await ask(.record(order), of: login.server, as: .key(login.key)), now: now) else {
            throw LiveRecordingError.fault
        }
        return made
    }

    /// What there is of it is kept. One that has just ended by itself is as
    /// good as stopped.
    func stop(_ id: Int, _ login: LiveRecordingLogin) async throws { _ = try await ask(.stop(id), of: login.server, as: .key(login.key)) }

    /// One that has gone already is as good as deleted.
    func delete(_ id: Int, _ login: LiveRecordingLogin) async throws {
        do { _ = try await ask(.delete(id), of: login.server, as: .key(login.key)) } catch LiveRecordingError.gone {}
    }

    /// Where a finished recording plays from. The key isn't in it: it goes in
    /// `header`, which nobody else may be sent.
    static func file(_ id: Int, on server: URL) -> URL? { address("/api/channels/recordings/\(id)/file/", on: server) }
    static func header(_ key: String) -> [String: String] { ["X-API-Key": key] }

    // MARK: Asking

    private func ask(_ ask: Ask, of server: URL, as who: Credential) async throws -> Data {
        guard let request = Self.request(ask, of: server, as: who) else { throw LiveRecordingError.unreachable }
        let data: Data, status: Int
        do {
            (data, status) = try await send(request)
        } catch {
            try Task.checkCancellation()
            throw XtreamClient.isUntrusted(error) ? LiveRecordingError.untrusted : .unreachable
        }
        try Task.checkCancellation()
        if let problem = Self.problem(status, data, ask) { throw problem }
        return data
    }

    /// Scheme, host and port: what's typed or kept for a playlist may have a
    /// page's path on it, and the server answers only at the top.
    static func root(_ url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), let host = url.host(percentEncoded: true), !host.isEmpty else { return nil }
        var parts = URLComponents()
        parts.scheme = scheme
        parts.percentEncodedHost = host
        parts.port = url.port
        return parts.url
    }

    private static func address(_ path: String, on server: URL) -> URL? {
        guard let root = root(server) else { return nil }
        // Every one ends in a slash, without which a change isn't taken.
        return URL(string: root.absoluteString + path)
    }

    static func request(_ ask: Ask, of server: URL, as who: Credential) -> URLRequest? {
        var body: Data?
        let path: String, method: String
        switch ask {
        case .version: (path, method) = ("/api/core/version/", "GET")
        case .signIn(let username, let password):
            (path, method) = ("/api/accounts/token/", "POST")
            body = try? JSONEncoder().encode(["username": username, "password": password])
        case .user: (path, method) = ("/api/accounts/users/me/", "GET")
        case .key: (path, method) = ("/api/accounts/api-keys/", "GET")
        case .makeKey: (path, method) = ("/api/accounts/api-keys/generate/", "POST")
        case .recordings: (path, method) = ("/api/channels/recordings/", "GET")
        case .record(let order):
            (path, method) = ("/api/channels/recordings/", "POST")
            body = try? encoder.encode(DispatcharrOrder(order))
        case .stop(let id): (path, method) = ("/api/channels/recordings/\(id)/stop/", "POST")
        case .delete(let id): (path, method) = ("/api/channels/recordings/\(id)/", "DELETE")
        }
        guard let url = address(path, on: server) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Vivid/\(AppleDeviceIdentity.bundleAppVersion)", forHTTPHeaderField: "User-Agent")
        if method == "POST" {
            request.httpBody = body ?? Data("{}".utf8)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        switch who {
        case .nobody: break
        case .token(let token): request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        case .key(let key): header(key).forEach { request.setValue($1, forHTTPHeaderField: $0) }
        }
        return request
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    /// What an answer means, or nil when it's a yes.
    static func problem(_ status: Int, _ data: Data, _ ask: Ask) -> LiveRecordingError? {
        switch status {
        // It answers an address it doesn't know with its web page, and a page
        // that stands in front of it does the same.
        case 200..<300: return data.isEmpty || DispatcharrReply.isJSON(data) ? nil : .notDispatcharr
        case 300..<400: return .notDispatcharr
        case 401: return .wrongLogin
        // Who the key belongs to can be asked by anyone who may ask at all.
        case 403: return ask == .user || ask == .version ? .blockedNetwork : .notAllowed
        case 404: return DispatcharrReply.isJSON(data) ? .gone : .notDispatcharr
        case 409: if case .stop = ask { return nil }
            return .fault
        case 429: return .tooMany
        case 400:
            if case .signIn = ask { return .wrongLogin }
            if case .record = ask { return DispatcharrReply.names(data, "channel") ? .gone : .over }
            return .fault
        default: return .fault
        }
    }

    /// A redirect stays on the same server and the same page: the key would go
    /// along with it.
    static func mayRedirect(from old: URL, to new: URL) -> Bool {
        func place(_ url: URL) -> [String?] { [url.scheme?.lowercased(), url.host()?.lowercased(), url.port.map(String.init), url.path(percentEncoded: true)] }
        return place(old) == place(new)
    }
}

private final class DispatcharrRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        guard let old = response.url, let new = request.url, DispatcharrClient.mayRedirect(from: old, to: new) else { return nil }
        return request
    }
}

/// A recording as the server wants it asked for. It looks the programme up by
/// itself for the file's name and picture.
private struct DispatcharrOrder: Encodable {
    struct Programme: Encodable {
        let title: String
        let sub_title: String?
        let description: String?
        let start_time: Date
        let end_time: Date
    }

    struct Properties: Encodable { let program: Programme? }

    let channel: Int
    let start_time: Date
    let end_time: Date
    let custom_properties: Properties

    init(_ order: LiveRecordingOrder) {
        channel = order.channel
        start_time = order.start
        end_time = order.end
        custom_properties = Properties(program: order.programme.map {
            Programme(title: $0.title, sub_title: $0.subtitle, description: $0.overview, start_time: $0.start, end_time: $0.end)
        })
    }
}
