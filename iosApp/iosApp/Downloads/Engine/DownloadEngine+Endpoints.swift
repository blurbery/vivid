import Foundation

/// The downloads, subscriptions and offline progress endpoints. On Emby and
/// Jellyfin the networking layer answers these paths itself, in Silo's shapes.
extension VividAPI {
    func downloadCapability(auth: CapturedOrdinaryRequestAuth? = nil) async throws -> DownloadCapability {
        try await http.get("/api/v1/downloads/capability", expectedAuth: auth)
    }

    func createDownload(_ request: CreateDownloadRequest, auth: CapturedOrdinaryRequestAuth? = nil) async throws -> [ServerDownloadRow] {
        let created: DownloadEngine.CreatedRows = try await http.post("/api/v1/downloads", body: request, expectedAuth: auth)
        return created.rows
    }

    func listDownloads(auth: CapturedOrdinaryRequestAuth? = nil) async throws -> [ServerDownloadRow] {
        let list: DownloadEngine.RowList = try await http.get("/api/v1/downloads", expectedAuth: auth)
        return list.downloads
    }

    func patchDownloadStatus(id: String, status: String, revision: Int? = nil, updatedAt: Date = Date(),
                             auth: CapturedOrdinaryRequestAuth? = nil) async throws {
        let body = DownloadEngine.StatusUpdate(status: status, revision: revision, updatedAt: updatedAt)
        try await http.patchVoid("/api/v1/downloads/\(id)", body: body, expectedAuth: auth)
    }

    func deleteDownloadRow(id: String, auth: CapturedOrdinaryRequestAuth? = nil) async throws {
        try await http.delete("/api/v1/downloads/\(id)", expectedAuth: auth)
    }

    /// Asks Silo to make a download's file again after it cleaned up its own
    /// copy. The row keeps its id and revision, and comes back unchanged when
    /// the file is still there or already being made. Older servers answer 404.
    func prepareDownloadAgain(id: String, auth: CapturedOrdinaryRequestAuth) async throws -> ServerDownloadRow {
        try await http.post("/api/v1/downloads/\(id)/prepare", expectedAuth: auth)
    }

    func fetchManifest(downloadId: String, auth: CapturedOrdinaryRequestAuth) async throws -> OfflineManifest {
        try await http.get("/api/v1/downloads/\(downloadId)/manifest", expectedAuth: auth)
    }

    /// Artwork, subtitle files and series posters. Emby and Jellyfin fetch
    /// through the connection that matches the identity; Silo only from its
    /// own origin, or from storage it signed when the path is a bare https URL
    /// (or http, for a plain-HTTP Silo server).
    func fetchDownloadAssetData(path: String, auth: CapturedOrdinaryRequestAuth) async throws -> Data {
        // A manifest saved while another of the server's addresses was in use
        // names that address. It's moved onto the address this request was
        // captured with, so the origin checks below still accept it; other
        // hosts are left as they are.
        var path = path
        if let url = URL(string: path), url.scheme != nil,
           let addresses = ServerRegistry.addressesIncludingRemoved(forServerID: auth.account.serverId), addresses.count > 1 {
            let moved = ServerRegistry.rebase(url, serverID: auth.account.serverId, from: addresses,
                                              onto: auth.account.serverURL)
            if moved != url { path = moved.absoluteString }
        }
        switch MediaServerProvider.forServerID(auth.account.serverId) {
        case .jellyfin:
            return try await JellyfinConnection.current(matching: auth).assetData(path)
        case .emby:
            return try await EmbyConnection.current(matching: auth).assetData(path)
        case .silo:
            let location: DownloadEngine.AssetLocation
            do {
                location = try DownloadEngine.AssetLocation(path, serverURL: auth.account.serverURL)
            } catch {
                guard let signed = DownloadEngine.AssetLocation.signedArtworkURL(path, serverURL: auth.account.serverURL) else { throw error }
                return try await Self.signedArtworkData(signed)
            }
            return try await http.getData(location.path, query: location.query, expectedAuth: auth)
        }
    }

    /// A poster Silo signed onto its storage: fetched with no credentials,
    /// images only, at most 20 MB.
    static func signedArtworkData(_ url: URL) async throws -> Data {
        let limit = 20_000_000
        let (bytes, response) = try await DownloadEngine.signedArtworkSession.bytes(from: url)
        guard let http = response as? HTTPURLResponse else { throw HTTPError.invalidURL(url.absoluteString) }
        guard (200...299).contains(http.statusCode) else { throw HTTPError.http(statusCode: http.statusCode, body: nil) }
        guard http.mimeType?.lowercased().hasPrefix("image/") == true, http.expectedContentLength <= Int64(limit) else {
            throw HTTPError.invalidURL(url.absoluteString)
        }
        var data = Data()
        if http.expectedContentLength > 0 { data.reserveCapacity(Int(http.expectedContentLength)) }
        for try await byte in bytes {
            data.append(byte)
            if data.count > limit { throw HTTPError.invalidURL(url.absoluteString) }
        }
        guard !data.isEmpty else { throw HTTPError.invalidURL(url.absoluteString) }
        return data
    }

    /// Where the background session fetches the media file. Nil when it
    /// can't be worked out.
    func downloadFileURL(downloadId: String, auth: CapturedOrdinaryRequestAuth) async -> URL? {
        switch MediaServerProvider.forServerID(auth.account.serverId) {
        case .jellyfin:
            guard let connection = try? await JellyfinConnection.current(matching: auth) else { return nil }
            return try? await JellyfinDownloads.shared.fileURL(id: downloadId, connection: connection)
        case .emby:
            guard let connection = try? await EmbyConnection.current(matching: auth) else { return nil }
            return try? await EmbyDownloads.shared.fileURL(id: downloadId, connection: connection)
        case .silo:
            var server = auth.account.serverURL
            guard !server.isEmpty else { return nil }
            if server.hasSuffix("/") { server.removeLast() }
            guard let url = URL(string: "\(server)/api/v1/downloads/\(downloadId)/file") else { return nil }
            guard let usesV2 = try? await SiloAPIDiscovery.shared.usesV2(for: url, session: .shared) else { return nil }
            guard usesV2 else { return url }
            return (try? SiloAPICompatibility.request(URLRequest(url: url)))?.url
        }
    }

    // MARK: Subscriptions

    // Each request is pinned to the identity its scope captured, so a
    // profile or server change while it's out can't send it to another one.

    func createSubscription(_ request: CreateSubscriptionRequest,
                            auth: CapturedOrdinaryRequestAuth) async throws -> CreateSubscriptionResponse {
        try await http.post("/api/v1/downloads/subscriptions", body: request, expectedAuth: auth)
    }

    /// Asks the server to register new episodes for every subscription now.
    @discardableResult
    func syncSubscriptions(auth: CapturedOrdinaryRequestAuth) async throws -> Int {
        let sync: DownloadEngine.SubscriptionSync = try await http.post(
            "/api/v1/downloads/subscriptions/sync", expectedAuth: auth
        )
        return sync.registered
    }

    func updateSubscription(id: String, _ request: UpdateSubscriptionRequest,
                            auth: CapturedOrdinaryRequestAuth) async throws -> CreateSubscriptionResponse {
        try await http.patch("/api/v1/downloads/subscriptions/\(id)", body: request, expectedAuth: auth)
    }

    func deleteSubscription(id: String, auth: CapturedOrdinaryRequestAuth) async throws {
        try await http.delete("/api/v1/downloads/subscriptions/\(id)", expectedAuth: auth)
    }

    // MARK: Offline progress

    /// Sends offline progress 100 items at a time, pinned to the scope's
    /// identity. Once a chunk has been acknowledged, a later failure returns
    /// what came back so far; the rest go next time.
    func syncProgressBatch(items: [SyncProgressItem],
                           auth identity: CapturedOrdinaryRequestAuth) async throws -> [SyncProgressResult] {
        guard !items.isEmpty else { return [] }
        var results: [SyncProgressResult] = []
        var acknowledged = false
        for start in stride(from: 0, to: items.count, by: 100) {
            let chunk = Array(items[start..<min(start + 100, items.count)])
            do {
                let response: SyncProgressResultsResponse = try await http.post(
                    "/api/v1/sync/progress", body: SyncProgressRequest(items: chunk), expectedAuth: identity
                )
                results += response.results
                acknowledged = true
            } catch {
                if !acknowledged { throw error }
                break
            }
        }
        return results
    }

    /// Emby's and Jellyfin's current state of the queued titles, which take a
    /// stop report without the time it was watched. Empty, with nothing read,
    /// for Silo, which compares the times itself, and when the server answers
    /// but not with something readable: the queue then goes as it is.
    func serverPlaces(for queued: [DownloadEngine.QueuedProgress],
                      auth identity: CapturedOrdinaryRequestAuth) async throws -> [ProgressPullItem] {
        guard !queued.isEmpty, DownloadEngine.ProgressRules.readsCurrentState(
            MediaServerProvider.forServerID(identity.account.serverId)) else { return [] }
        let ids = queued.map(\.mediaItemId)
        var places: [ProgressPullItem] = []
        // A hundred at a time, so one bad answer costs only its own titles.
        for start in stride(from: 0, to: ids.count, by: 100) {
            do {
                places += try await currentProgress(
                    mediaItemIds: Array(ids[start..<min(start + 100, ids.count)]), auth: identity)
            } catch let error as HTTPError where error.isPermanentRejection {
                continue
            } catch HTTPError.invalidResponse {
                continue
            } catch EmbyError.invalidResponse, JellyfinError.invalidResponse {
                continue
            } catch is DecodingError {
                continue
            }
        }
        return places
    }

    /// The titles whose owed watched mark must not be sent, because Silo
    /// already has them watched. Reads Silo v2's completed list, newest change
    /// first, only as far back as the oldest event: a row no newer than its
    /// event has no other device's position to protect. Empty, with nothing
    /// read, for Emby, Jellyfin and a v1 Silo server, whose marks don't count
    /// rewatches.
    func watchedOnServer(_ owed: [DownloadEngine.QueuedProgress],
                         auth: CapturedOrdinaryRequestAuth) async throws -> Set<String> {
        guard let oldest = owed.map(\.updatedAt).min(), try await isSiloV2(auth) else { return [] }
        var missing = Set(owed.map(\.mediaItemId))
        var rows: [ProgressPullItem] = []
        var query = ["status": "completed", "limit": "200"]
        for _ in 0..<100 {
            let list: DownloadEngine.ProgressListPage = try await http.get("/api/v2/progress", query: query, expectedAuth: auth)
            rows += list.items.filter { missing.contains($0.mediaItemId) }
            missing.subtract(list.items.map(\.mediaItemId))
            guard !missing.isEmpty, let cursor = list.page?.nextCursor, !cursor.isEmpty,
                  let last = list.items.last?.updatedAt, last >= oldest else {
                return DownloadEngine.ProgressRules.watchedOnServer(owed, completed: rows)
            }
            query["cursor"] = cursor
        }
        throw HTTPError.invalidResponse
    }

    private func isSiloV2(_ auth: CapturedOrdinaryRequestAuth) async throws -> Bool {
        let server = auth.account.serverURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard MediaServerProvider.forServerID(auth.account.serverId) == .silo,
              let probe = URL(string: server + "/api/v1/progress") else { return false }
        return try await http.apiDiscovery.usesV2(for: probe, session: http.session)
    }

    /// Tells Silo v2 that titles were finished a second before the stop each
    /// event holds, the viewing that came after the finish. Silo keeps the
    /// newest event's position, so that stop can follow, a newer place from
    /// another device stays, and the title counts as watched either way. The
    /// finish is sent as the title's end, which is past any watched threshold
    /// under 100%; a title Silo still doesn't call watched needs its mark.
    /// Does nothing for other servers.
    func finishEarlier(_ owed: [DownloadEngine.QueuedProgress],
                       auth: CapturedOrdinaryRequestAuth) async throws -> DownloadEngine.EarlierFinishes {
        let finishes = owed.filter { $0.duration.isFinite && $0.duration > 0 }.map { event in
            var finish = event
            finish.updatedAt = event.updatedAt.addingTimeInterval(-1)
            return finish
        }
        guard !finishes.isEmpty, try await isSiloV2(auth) else { return .init() }
        let results = try await syncProgressBatch(items: finishes.map {
            SyncProgressItem(mediaItemId: $0.mediaItemId, position: $0.duration, duration: $0.duration,
                             forceOverwrite: false, updatedAt: $0.updatedAt)
        }, auth: auth)
        let taken = Set(results.filter(\.isOK).map(\.mediaItemId))
        let refused = Set(results.filter { !$0.isOK && !$0.isTemporaryFailure }.map(\.mediaItemId))
        let sent = finishes.filter { taken.contains($0.mediaItemId) }
        return .init(settled: try await watchedOnServer(sent, auth: auth),
                     waiting: Set(finishes.map(\.mediaItemId)).subtracting(taken).subtracting(refused))
    }

    func pullProgressDeltas(since cursor: String?, auth: CapturedOrdinaryRequestAuth) async throws -> ProgressPullResponse {
        var query: [String: String] = [:]
        if let cursor, !cursor.isEmpty { query["since"] = cursor }
        return try await http.get("/api/v1/progress", query: query, expectedAuth: auth)
    }

    /// The server's current progress for these items, 100 ids per request.
    func currentProgress(mediaItemIds: [String],
                         auth identity: CapturedOrdinaryRequestAuth) async throws -> [ProgressPullItem] {
        guard !mediaItemIds.isEmpty else { return [] }
        var items: [ProgressPullItem] = []
        for start in stride(from: 0, to: mediaItemIds.count, by: 100) {
            let ids = mediaItemIds[start..<min(start + 100, mediaItemIds.count)].joined(separator: ",")
            let response: ProgressPullResponse = try await http.get(
                "/api/v1/progress", query: ["ids": ids], expectedAuth: identity
            )
            items += response.progress
        }
        return items
    }
}

/// Emby and Jellyfin image and video paths, relative to the account's server.
enum ServerAssetPath {
    /// The path of `url` under `base`, when both are the same server and the
    /// path is an item image or a video. Paths compare decoded.
    static func relative(_ url: URL, base: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == base.scheme?.lowercased(),
              let host = url.host?.lowercased(), host == base.host?.lowercased(),
              url.port == base.port,
              url.user == nil, url.password == nil else { return nil }
        var basePath = base.path
        if basePath.hasSuffix("/") { basePath.removeLast() }
        let path = url.path
        let relative: String
        if basePath.isEmpty {
            relative = path
        } else {
            guard path.hasPrefix(basePath + "/") else { return nil }
            relative = String(path.dropFirst(basePath.count))
        }
        guard relative.hasPrefix("/Items/") || relative.hasPrefix("/Videos/") else { return nil }
        return relative
    }
}

extension DownloadEngine {
    /// Turns an asset or file location into a request path and query on the
    /// account's own server. Absolute locations must be on that server, under
    /// its base path; relative ones are taken as they are. Percent-encoding is
    /// kept as it was.
    struct AssetLocation: Equatable, Sendable {
        let path: String
        let query: [String: String]

        init(_ text: String, serverURL: String) throws {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let asset = URLComponents(string: trimmed) else { throw HTTPError.invalidURL(trimmed) }
            var path = asset.percentEncodedPath
            if asset.scheme != nil || asset.host != nil {
                guard let server = URLComponents(string: serverURL),
                      let scheme = asset.scheme?.lowercased(), scheme == server.scheme?.lowercased(),
                      let host = asset.host?.lowercased(), host == server.host?.lowercased(),
                      Self.effectivePort(asset) == Self.effectivePort(server),
                      asset.user == nil, asset.password == nil else { throw HTTPError.invalidURL(trimmed) }
                let base = server.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                if !base.isEmpty {
                    let prefix = "/" + base
                    guard path == prefix || path.hasPrefix(prefix + "/") else { throw HTTPError.invalidURL(trimmed) }
                    path.removeFirst(prefix.count)
                }
            }
            if path.isEmpty { path = "/" } else if !path.hasPrefix("/") { path = "/" + path }
            self.path = path
            var query: [String: String] = [:]
            for item in asset.serverQueryItems ?? [] { query[item.name] = item.value ?? "" }
            self.query = query
        }

        private static func effectivePort(_ components: URLComponents) -> Int? {
            if let port = components.port { return port }
            switch components.scheme?.lowercased() {
            case "http": return 80
            case "https": return 443
            default: return nil
            }
        }

        /// A location Silo signed onto its storage: an absolute https URL with
        /// a host and no user or password, or a plain http one when the Silo
        /// server itself is plain HTTP.
        static func signedArtworkURL(_ text: String, serverURL: String) -> URL? {
            let serverIsPlainHTTP = URL(string: serverURL)?.scheme?.lowercased() == "http"
            guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
                  scheme == "https" || (scheme == "http" && serverIsPlainHTTP), url.host != nil,
                  url.user == nil, url.password == nil else { return nil }
            return url
        }
    }

    /// No cookies, no cache and no credentials for signed storage links.
    static let signedArtworkSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 30
        return URLSession(configuration: configuration, delegate: PlainHTTPRedirectGuard.SessionDelegate.shared, delegateQueue: nil)
    }()
}
