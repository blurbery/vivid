import Foundation

/// Asks an Xtream service for its live channels and their guide, and for
/// nothing else. Films and series can't be asked for: `Action` is every
/// action there is, `xmltv.php` holds the guide of the live channels and
/// nothing more, and a request or redirect to anything else is never sent.
///
/// It has a session of its own, with no cookies and nothing on disk, and
/// never uses a media server's client or sign-in. Every address holds the
/// password, so neither an address nor a system error leaves this file.
struct XtreamClient: Sendable {
    enum Action: String, CaseIterable, Sendable {
        case groups = "get_live_categories"
        case channels = "get_live_streams"
        case guide = "get_short_epg"
        /// One channel's whole guide with its past, for Past Programmes.
        case table = "get_simple_data_table"
    }

    enum Failure: Error, Equatable, Sendable {
        case wrongLogin
        /// Turned away for now: too many requests, or the service is busy.
        case refused
        case unreachable
        /// Something answered, but not an Xtream service.
        case notXtream
        /// It answered on https with a certificate this device doesn't trust.
        /// Only said when there's another address to try, which then mustn't
        /// be: plain http would hand the login to whoever answered.
        case untrusted
    }

    /// Sends one request and gives back the body and HTTP status.
    typealias Send = @Sendable (URLRequest) async throws -> (Data, Int)

    var send: Send
    var wait: @Sendable (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    /// Fetches a whole guide. Nil where there's no way to, as in most tests.
    var download: XMLTVDownloader?

    static let live = XtreamClient(send: { request in
        let (data, response) = try await session.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }, download: .live)

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        // Services turn away anything that looks like a crowd. This leaves
        // room for the rows on screen, a playlist's lists and a logo or two.
        configuration.httpMaximumConnectionsPerHost = 6
        configuration.timeoutIntervalForResource = 180
        return URLSession(configuration: configuration, delegate: XtreamRedirects(), delegateQueue: nil)
    }()

    // MARK: Asking

    /// `isQuick` when there's another address to try.
    func account(_ login: LivePlaylistLogin, isQuick: Bool = false) async throws -> XtreamAccount {
        let data = try await read(Self.request(nil, login, timeout: isQuick ? 8 : 20), tries: isQuick ? 1 : 3, saysUntrusted: isQuick)
        return try XtreamReply.account(data)
    }

    /// `orNothing` false when there were categories before: `false` or `null`
    /// in their place is then the service failing, not a playlist without any.
    func groups(_ login: LivePlaylistLogin, tries: Int = 3, orNothing: Bool = true) async throws -> [XtreamGroup] {
        try XtreamReply.list(XtreamGroup.self, await read(Self.request(.groups, login, timeout: 30), tries: tries), orNothing: orNothing)
    }

    /// Tens of thousands of channels take a while to arrive and a moment to
    /// read, which is never done on the main actor.
    func channels(_ login: LivePlaylistLogin, tries: Int = 3) async throws -> [XtreamChannel] {
        try XtreamReply.list(XtreamChannel.self, await read(Self.request(.channels, login, timeout: 60), tries: tries))
    }

    struct Lists: Sendable {
        var groups: [XtreamGroup]
        var channels: [XtreamChannel]
        /// The service turned a second request away while it answered another.
        var takesOne: Bool
    }

    /// The categories and channels, asked for together. A service that won't
    /// have that is asked again for what it turned away, one at a time.
    ///
    /// Some services answer for their categories with an error every time.
    /// Unless there were categories before, which that would lose, the
    /// channels are taken without any.
    func lists(_ login: LivePlaylistLogin, takesOne: Bool, needsGroups: Bool = true) async throws -> Lists {
        func groupsAgain() async throws -> [XtreamGroup] {
            do { return try await groups(login, orNothing: !needsGroups) } catch Failure.refused where !needsGroups { return [] }
        }
        guard !takesOne else { return Lists(groups: try await groupsAgain(), channels: try await channels(login), takesOne: true) }
        async let first = Result.of { try await self.groups(login, tries: 1, orNothing: !needsGroups) }
        async let second = Result.of { try await self.channels(login, tries: 1) }
        // Named apart from the methods, which an older compiler takes them for.
        let (categories, listing) = await (first, second)
        var wasRefused = false
        for failure in [categories.problem, listing.problem].compactMap({ $0 }) {
            guard failure as? Failure == .refused else { throw failure }
            wasRefused = true
        }
        if wasRefused { try await wait(0.5) }
        let known = try? categories.get(), listed = try? listing.get()
        return Lists(groups: known == nil ? try await groupsAgain() : known ?? [],
                     channels: listed == nil ? try await self.channels(login) : listed ?? [], takesOne: wasRefused)
    }

    /// The service's guide for all its live channels, or nil when there's no
    /// way to fetch one.
    func wholeGuide(_ login: LivePlaylistLogin) -> (@Sendable (_ isAutomatic: Bool, XMLTVValidators?) async throws -> XMLTVDelivery)? {
        guard let download else { return nil }
        let address = Self.base(login) + "/" + Self.guidePage + "?username=" + Self.encoded(login.username) + "&password=" + Self.encoded(login.password)
        guard let url = URL(string: address), Self.isWholeGuide(url) else { return nil }
        return { isAutomatic, validators in
            try await download.open(XMLTVRequest(url: url, isAutomatic: isAutomatic, validators: validators,
                                                 // Some services have no such page, which isn't a failure.
                                                 nothingThere: .notAGuide, allows: { old, new in
                Self.isWholeGuide(new) && (new.scheme == (old ?? url).scheme || new.scheme == "https")
            }))
        }
    }

    /// What's on now and what follows. Empty when the service has no guide
    /// for it.
    func guide(_ login: LivePlaylistLogin, streamID: Int, limit: Int) async throws -> [XtreamListing] {
        let more = [("stream_id", String(streamID)), ("limit", String(limit))]
        return try XtreamReply.guide(await read(Self.request(.guide, login, more, timeout: 15), tries: 1))
    }

    /// A reply longer than this is no channel's guide.
    static let largestTable = 8 << 20

    /// Everything the service has of one channel's guide, what has been on
    /// with it. Asked for when someone opens that channel's past, and never by
    /// itself. Empty when the service has none. `notXtream` only when it has
    /// no such page: something else in the table's place is `refused`.
    ///
    /// Dispatcharr leaves out what has been on unless it's told how many days
    /// of it are wanted. So a channel that keeps its past, and whose table has
    /// programmes and none that's over, is asked for once more with `days`.
    /// Whatever comes of that, what came first isn't lost.
    func table(_ login: LivePlaylistLogin, streamID: Int, days: Int? = nil, now: Date = Date()) async throws -> [XtreamPastListing] {
        // The service's clock and this device's can be a little apart.
        let over = Int(now.timeIntervalSince1970) - 5 * 60
        var listings = try await table(login, [("stream_id", String(streamID))], tries: 2)
        if let days, !listings.isEmpty, !listings.contains(where: { $0.end <= over }) {
            let more = [("stream_id", String(streamID)), (Self.pastDays, String(days))]
            let whole = try? await table(login, more, tries: 1)
            try Task.checkCancellation()
            if let whole, whole.contains(where: { $0.end <= over }) { listings = whole }
        }
        // It can't have kept what isn't over, so saying so means nothing yet.
        for place in listings.indices where listings[place].end > Int(now.timeIntervalSince1970) { listings[place].isKept = nil }
        return listings
    }

    private func table(_ login: LivePlaylistLogin, _ more: [(String, String)], tries: Int) async throws -> [XtreamPastListing] {
        let data = try await read(Self.request(.table, login, more, timeout: 20), tries: tries)
        guard data.count <= Self.largestTable else { throw Failure.refused }
        return try XtreamReply.table(data)
    }

    /// Some services refuse a second request in quick succession, so one
    /// that's turned away is tried again a little later.
    private func read(_ request: URLRequest?, tries: Int, saysUntrusted: Bool = false) async throws -> Data {
        guard let request, let url = request.url, Self.isAllowed(url) else { throw Failure.unreachable }
        var left = tries, pause = 1.5
        while true {
            left -= 1
            do {
                return try await readOnce(request, saysUntrusted: saysUntrusted)
            } catch Failure.refused where left > 0 {
                try await wait(pause)
                pause *= 2
            }
        }
    }

    private func readOnce(_ request: URLRequest, saysUntrusted: Bool) async throws -> Data {
        let data: Data, status: Int
        do {
            (data, status) = try await send(request)
        } catch {
            try Task.checkCancellation()
            // The system's error holds the address, and the address the
            // password, so it stops here.
            throw saysUntrusted && Self.isUntrusted(error) ? Failure.untrusted : Failure.unreachable
        }
        try Task.checkCancellation()
        switch status {
        case 200..<300: return data
        case 401: throw Failure.wrongLogin
        case 403, 429, 458, 500...: throw Failure.refused
        default: throw Failure.notXtream
        }
    }

    /// Whether a request failed because something answered on https with a
    /// certificate that isn't trusted. A port that doesn't speak https at all
    /// fails another way, and is the one case plain http is tried for.
    static func isUntrusted(_ error: Error) -> Bool {
        let codes: [URLError.Code] = [.serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot,
                                      .serverCertificateNotYetValid, .clientCertificateRejected, .clientCertificateRequired]
        return (error as? URLError).map { codes.contains($0.code) } ?? false
    }

    // MARK: Addresses

    private static let page = "player_api.php"
    private static let guidePage = "xmltv.php"
    /// Dispatcharr's own word for how much of the past to send.
    private static let pastDays = "prev_days"

    static func request(_ action: Action?, _ login: LivePlaylistLogin, _ more: [(String, String)] = [],
                        timeout: TimeInterval = 20) -> URLRequest? {
        var fields = [("username", login.username), ("password", login.password)]
        if let action { fields.append(("action", action.rawValue)) }
        let query = (fields + more).map { $0.0 + "=" + encoded($0.1) }.joined(separator: "&")
        guard let url = URL(string: base(login) + "/" + page + "?" + query) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Vivid/\(AppleDeviceIdentity.bundleAppVersion)", forHTTPHeaderField: "User-Agent")
        return request
    }

    /// Whether an address asks for something Vivid may ask for.
    static func isAllowed(_ url: URL) -> Bool {
        guard url.lastPathComponent == page, let parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return false }
        let items = parts.queryItems ?? []
        guard Set(items.map(\.name)).isSubset(of: ["username", "password", "action", "stream_id", "limit", pastDays]) else { return false }
        let actions = items.filter { $0.name == "action" }.map { $0.value.flatMap(Action.init) }
        // A whole table is only ever one channel's, and only that has a past.
        let days = items.filter { $0.name == pastDays }
        guard days.isEmpty || (actions.contains(.table) && days.count == 1 && days[0].value.flatMap(Int.init).map((1...LivePast.longestDays).contains) == true)
        else { return false }
        if actions.contains(.table), items.map(\.name).filter({ $0 != pastDays }).sorted() != ["action", "password", "stream_id", "username"] { return false }
        return !actions.contains(nil)
    }

    /// The one other page there is: the live channels' guide, asked for with
    /// the login and nothing else.
    static func isWholeGuide(_ url: URL) -> Bool {
        guard url.lastPathComponent == guidePage, let parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return false }
        return (parts.queryItems ?? []).map(\.name).sorted() == ["password", "username"]
    }

    /// A service may move its page to another host, but not turn the request
    /// into another one or drop its encryption. `old` is the address that
    /// sends it on, which after one redirect isn't the one first asked for.
    static func mayRedirect(from old: URL, to new: URL) -> Bool {
        func action(_ url: URL) -> String? {
            URLComponents(url: url, resolvingAgainstBaseURL: true)?.queryItems?.first { $0.name == "action" }?.value
        }
        return isAllowed(new) && action(old) == action(new) && (old.scheme == new.scheme || new.scheme == "https")
    }

    /// Where a channel plays, best first. A stream that never ends comes
    /// before HLS: its connection closes with it, while a service goes on
    /// counting an HLS viewer for a while, and many accounts allow only one.
    ///
    /// Each address holds the login. Hand it to the player and nothing else.
    static func streams(_ login: LivePlaylistLogin, streamID: Int, formats: [String]) -> [URL] {
        let path = place(login, "live") + String(streamID)
        return extensions(formats).compactMap { URL(string: path + "." + $0) }
    }

    /// The kinds of stream an account gives, best first. Both when it doesn't
    /// say.
    static func extensions(_ formats: [String]) -> [String] {
        let known = ["ts", "m3u8"], allowed = known.filter(formats.contains)
        return allowed.isEmpty ? known : allowed
    }

    /// Where a service keeps one kind of stream for an account. It holds the
    /// login, as does everything made from it.
    static func place(_ login: LivePlaylistLogin, _ kind: String) -> String {
        base(login) + "/" + kind + "/" + encoded(login.username) + "/" + encoded(login.password) + "/"
    }

    static func base(_ login: LivePlaylistLogin) -> String {
        let text = login.server.absoluteString
        return text.hasSuffix("/") ? String(text.dropLast()) : text
    }

    private static let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")

    /// Safe anywhere in an address, whatever is in the password.
    static func encoded(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: plain) ?? "" }
}

final class XtreamRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        // From the answer that sends it on, not the first address: a service
        // that moved to https can't then be sent back to http.
        guard let old = response.url, let new = request.url, XtreamClient.mayRedirect(from: old, to: new) else { return nil }
        return request
    }
}

extension Result where Failure == Error {
    fileprivate static func of(_ work: () async throws -> Success) async -> Self {
        do { return .success(try await work()) } catch { return .failure(error) }
    }

    fileprivate var problem: Error? {
        if case .failure(let error) = self { error } else { nil }
    }
}
