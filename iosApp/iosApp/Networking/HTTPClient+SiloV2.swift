import Foundation

// MARK: - Silo v2

extension HTTPClient {
    typealias Transport = (URLRequest) async throws -> (Data, HTTPURLResponse)

    /// A v1-shaped request sent to a v2 server: the route and body are
    /// mapped, playback calls carry the installation (and progress its
    /// sequence), catalogue pages keep their window cursor, subscription
    /// syncs and paged lists are walked to the end, conditional edits send
    /// the current `ETag`, and the reply is turned back into the v1 shape.
    /// A non-2xx from any step is returned as it is for the caller to handle.
    func performSiloV2(
        original request: URLRequest,
        url: URL,
        legacyPath: String,
        timeout: HTTPTimeout,
        dispatchRevision: UInt64,
        reportReachability: Bool,
        transport: Transport
    ) async throws -> (Data, HTTPURLResponse) {
        var mapped = try SiloAPICompatibility.request(request)
        let authority = SiloAPICompatibility.discoveryURL(for: url)!
        if legacyPath.hasPrefix("/api/v1/playback/"), legacyPath != "/api/v1/playback/capability" {
            if let failure = try await addPlaybackInstallation(to: &mapped, legacyPath: legacyPath, authority: authority, transport: transport) {
                return failure
            }
        }
        let windowKey: String?
        switch try await applyCatalogueWindow(to: &mapped, original: request, transport: transport) {
        case .failed(let response): return response
        case .key(let key): windowKey = key
        }
        if legacyPath == "/api/v1/downloads/subscriptions/sync", mapped.httpMethod == "POST" {
            return try await syncSubscriptions(
                original: request, url: url, mapped: mapped, timeout: timeout,
                dispatchRevision: dispatchRevision, reportReachability: reportReachability, transport: transport
            )
        }
        // Collection and download monitor edits carry the validator read for
        // this exact account and profile, so a concurrent edit fails its
        // precondition.
        let isConditionalEdit = (legacyPath.hasPrefix("/api/v1/collections/") || legacyPath.hasPrefix("/api/v1/downloads/subscriptions/"))
            && ["PATCH", "DELETE"].contains(mapped.httpMethod ?? "")
        if isConditionalEdit {
            var read = mapped
            read.httpMethod = "GET"
            read.httpBody = nil
            let (readData, readResponse) = try await transport(read)
            guard (200..<300).contains(readResponse.statusCode) else { return (readData, readResponse) }
            guard let etag = readResponse.value(forHTTPHeaderField: "ETag"), !etag.isEmpty else {
                throw SiloAPICompatibility.Failure.invalidDiscovery
            }
            mapped.setValue(etag, forHTTPHeaderField: "If-Match")
        }

        var (data, response) = try await transport(mapped)
        guard (200..<300).contains(response.statusCode) else {
            let failure = HTTPError.http(statusCode: response.statusCode, body: String(data: data, encoding: .utf8))
            if failure.serverErrorCode == "installation_changed" {
                siloPlaybackInstallations[authority] = nil
                forgetRefusedInstallation(of: mapped, legacyPath: legacyPath)
            }
            return (data, response)
        }
        if legacyPath == "/api/v1/downloads" || legacyPath == "/api/v1/downloads/subscriptions" || legacyPath.hasSuffix("/manifests") {
            switch try await collectRemainingPages(of: data, mapped: mapped, transport: transport) {
            case .failed(let failure): return failure
            case .data(let collected): data = collected
            }
        }
        if legacyPath.hasPrefix("/api/v1/playback/"), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            rememberPlaybackState(from: object, legacyPath: legacyPath, mapped: mapped, authority: authority)
        }
        if let windowKey,
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let cursor = object["window_cursor"] as? String {
            if siloCatalogWindows.count >= 64 { siloCatalogWindows.removeAll() }
            siloCatalogWindows[windowKey] = cursor
        }
        return (try SiloAPICompatibility.response(data, path: legacyPath, requestURL: mapped.url), response)
    }

    /// Adds the installation (fetched once per server from the playback
    /// capabilities) to a playback write, with the progress sequence (a stop's
    /// final sample has one too), a route event's ID or a stop's ID. Returns the capability response when it
    /// isn't a 2xx.
    private func addPlaybackInstallation(
        to mapped: inout URLRequest,
        legacyPath: String,
        authority: URL,
        transport: Transport
    ) async throws -> (Data, HTTPURLResponse)? {
        var body = mapped.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let sessionKey = Self.playbackSessionID(body: body, legacyPath: legacyPath)
        var installation = sessionKey.flatMap { siloPlaybackSessions[$0]?.installation } ?? siloPlaybackInstallations[authority]
        if installation == nil {
            var capability = mapped
            capability.httpMethod = "GET"
            capability.httpBody = nil
            capability.url = URL(string: authority.absoluteString.replacingOccurrences(of: "/system/info", with: "/playback/capabilities"))
            let revision = requestDispatchRevision
            let (capabilityData, capabilityResponse) = try await transport(capability)
            // A move to another address can end while the answer is handed
            // back. It cleared the installations, so this one isn't kept.
            guard revision == requestDispatchRevision else { throw HTTPError.requestIdentityChanged }
            guard (200..<300).contains(capabilityResponse.statusCode) else { return (capabilityData, capabilityResponse) }
            installation = (try JSONSerialization.jsonObject(with: capabilityData) as? [String: Any])?["installation_id"] as? String
            siloPlaybackInstallations[authority] = installation
        }
        guard let installation, !installation.isEmpty else { throw HTTPError.invalidResponse }
        guard mapped.httpMethod != "GET" else { return nil }

        body["installation_id"] = installation
        // A stop can carry the final sample, numbered like any other report.
        let isFinalSample = mapped.httpMethod == "DELETE" && body["position"] != nil
        if legacyPath.hasSuffix("/progress") || isFinalSample, let sessionKey {
            let sequence = (siloPlaybackSessions[sessionKey]?.sequence ?? 0) + 1
            siloPlaybackSessions[sessionKey] = (installation, sequence)
            body["sequence"] = sequence
        }
        if legacyPath.hasSuffix("/route-events") { body["event_id"] = UUID().uuidString.lowercased() }
        if mapped.httpMethod == "DELETE" { body["stop_id"] = UUID().uuidString.lowercased() }
        mapped.httpBody = try JSONSerialization.data(withJSONObject: body)
        mapped.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return nil
    }

    /// The session a playback request is about, from its body or its path.
    private static func playbackSessionID(body: [String: Any], legacyPath: String) -> String? {
        let parts = legacyPath.split(separator: "/")
        let pathSessionID: String? = if parts.count >= 5, parts[3] == "sessions" {
            String(parts[4])
        } else if parts.count >= 4, !["start", "route-events", "sessions"].contains(String(parts[3])) {
            String(parts[3])
        } else {
            nil
        }
        return body["session_id"] as? String ?? pathSessionID
    }

    /// Makes the session's next request read the installation again, unless a
    /// newer one has replaced the refused one meanwhile. The count stays: the
    /// server may still have the session, and restarting at one would leave
    /// its reports stale.
    private func forgetRefusedInstallation(of refused: URLRequest, legacyPath: String) {
        guard legacyPath.hasPrefix("/api/v1/playback/"),
              let body = refused.httpBody.flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }),
              let installation = body["installation_id"] as? String,
              let sessionID = Self.playbackSessionID(body: body, legacyPath: legacyPath),
              siloPlaybackSessions[sessionID]?.installation == installation else { return }
        siloPlaybackSessions[sessionID]?.installation = nil
    }

    /// A v1 server's stop takes no sample: it saves wherever the session is.
    /// So the sample goes first, and the stop only once the server has it. A
    /// session left open ends by itself, where its last report put it.
    func performV1Stop(_ request: URLRequest, transport: Transport) async throws -> (Data, HTTPURLResponse) {
        var sample = request
        sample.httpMethod = "POST"
        sample.url = request.url?.appendingPathComponent("progress")
        var reply = try? await transport(sample)
        if reply.map({ !(200..<300).contains($0.1.statusCode) && $0.1.statusCode != 404 }) ?? true {
            try Task.checkCancellation()
            reply = try await transport(sample)
        }
        guard let reply, (200..<300).contains(reply.1.statusCode) else {
            guard let reply else { throw HTTPError.invalidResponse }
            return reply
        }
        var stop = request
        stop.httpBody = nil
        return try await transport(stop)
    }

    private enum CatalogueWindow {
        case key(String?)
        case failed((Data, HTTPURLResponse))
    }

    /// v2 catalogue pages after the first need the window's cursor. The
    /// window is keyed by the query (without paging) and the credentials, so
    /// a refreshed token starts a new window rather than crossing identities;
    /// without a remembered cursor the first page is read to get one.
    private func applyCatalogueWindow(to mapped: inout URLRequest, original: URLRequest, transport: Transport) async throws -> CatalogueWindow {
        guard var components = mapped.url.flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false) }),
              components.path.hasSuffix("/api/v2/catalog")
        else { return .key(nil) }
        var query = components.queryItems ?? []
        let seek = query.first { $0.name == "seek" }?.value
        components.queryItems = query.filter { !["seek", "cursor", "skip_total"].contains($0.name) }
        let key = [
            components.url?.absoluteString ?? "",
            original.value(forHTTPHeaderField: "Authorization") ?? "",
            original.value(forHTTPHeaderField: "X-Profile-Id") ?? "",
            original.value(forHTTPHeaderField: "X-Profile-Token") ?? "",
        ].joined(separator: "|")
        if seek != nil, !query.contains(where: { $0.name == "cursor" }) {
            var cursor = siloCatalogWindows[key]
            if cursor == nil {
                var first = mapped
                first.url = components.url
                let (data, response) = try await transport(first)
                guard (200..<300).contains(response.statusCode) else { return .failed((data, response)) }
                cursor = (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["window_cursor"] as? String
            }
            guard let cursor, !cursor.isEmpty else { throw SiloAPICompatibility.Failure.missingWindow }
            query.append(URLQueryItem(name: "cursor", value: cursor))
        }
        components.queryItems = query
        mapped.url = components.url
        return .key(key)
    }

    /// v1's single subscription sync becomes a sync of every active monitor,
    /// each walked through its pages, answering with the total registered.
    private func syncSubscriptions(
        original request: URLRequest,
        url: URL,
        mapped: URLRequest,
        timeout: HTTPTimeout,
        dispatchRevision: UInt64,
        reportReachability: Bool,
        transport: Transport
    ) async throws -> (Data, HTTPURLResponse) {
        var list = request
        list.httpMethod = "GET"
        list.httpBody = nil
        list.url = URL(string: String(url.absoluteString.dropLast(5)))
        let (listData, listResponse) = try await perform(request: list, timeout: timeout, dispatchRevision: dispatchRevision,
                                                         reportReachability: reportReachability)
        guard (200..<300).contains(listResponse.statusCode) else { return (listData, listResponse) }
        guard let document = try JSONSerialization.jsonObject(with: listData) as? [String: Any],
              let monitors = document["subscriptions"] as? [[String: Any]]
        else { throw HTTPError.invalidResponse }

        var total = 0
        for monitor in monitors where monitor["active"] as? Bool == true {
            guard let id = monitor["id"] as? String, let etag = monitor["etag"] as? String else { throw HTTPError.invalidResponse }
            var sync = mapped
            sync.setValue("application/json", forHTTPHeaderField: "Content-Type")
            sync.httpBody = try JSONSerialization.data(withJSONObject: ["subscription_id": id, "etag": etag])
            var seen = Set<String>()
            while true {
                let (pageData, pageResponse) = try await transport(sync)
                guard (200..<300).contains(pageResponse.statusCode) else { return (pageData, pageResponse) }
                guard let pageDocument = try JSONSerialization.jsonObject(with: pageData) as? [String: Any],
                      let count = pageDocument["registered"] as? Int
                else { throw HTTPError.invalidResponse }
                total += count
                guard let page = pageDocument["page"] as? [String: Any], page["has_more"] as? Bool == true else { break }
                guard let cursor = page["next_cursor"] as? String,
                      seen.insert(cursor).inserted, seen.count <= 2000,
                      var components = sync.url.flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false) })
                else { throw HTTPError.invalidResponse }
                components.queryItems = [URLQueryItem(name: "cursor", value: cursor)]
                sync.url = components.url
            }
        }
        return (try JSONSerialization.data(withJSONObject: ["registered": total]), listResponse)
    }

    private enum CollectedPages {
        case data(Data)
        case failed((Data, HTTPURLResponse))
    }

    /// Reads every following page of a cursor-paged v2 list (at most 2,000,
    /// with no cursor repeated) and returns the first page with all the items.
    private func collectRemainingPages(of data: Data, mapped: URLRequest, transport: Transport) async throws -> CollectedPages {
        guard var document = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              var items = document["items"] as? [Any]
        else { return .data(data) }
        var seen = Set<String>()
        while let page = document["page"] as? [String: Any], page["has_more"] as? Bool == true {
            try Task.checkCancellation()
            guard let cursor = page["next_cursor"] as? String, !cursor.isEmpty,
                  seen.insert(cursor).inserted, seen.count <= 2000,
                  var components = mapped.url.flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false) })
            else { throw SiloAPICompatibility.Failure.missingWindow }
            var query = (components.queryItems ?? []).filter { $0.name != "cursor" }
            query.append(URLQueryItem(name: "cursor", value: cursor))
            components.queryItems = query
            var next = mapped
            next.url = components.url
            let (nextData, nextResponse) = try await transport(next)
            guard (200..<300).contains(nextResponse.statusCode) else { return .failed((nextData, nextResponse)) }
            guard let nextDocument = try JSONSerialization.jsonObject(with: nextData) as? [String: Any],
                  let nextItems = nextDocument["items"] as? [Any]
            else { throw HTTPError.invalidResponse }
            items.append(contentsOf: nextItems)
            document = nextDocument
        }
        document["items"] = items
        return .data(try JSONSerialization.data(withJSONObject: document))
    }

    /// Remembers the installation a capability reply names, and the
    /// installation a new playback session was started with.
    private func rememberPlaybackState(from object: [String: Any], legacyPath: String, mapped: URLRequest, authority: URL) {
        if legacyPath == "/api/v1/playback/capability", let installation = object["installation_id"] as? String {
            siloPlaybackInstallations[authority] = installation
        }
        if let sessionID = object["session_id"] as? String,
           let body = mapped.httpBody.flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }),
           let installation = body["installation_id"] as? String {
            if siloPlaybackSessions[sessionID] == nil { siloPlaybackSessions[sessionID] = (installation, 0) }
        }
    }
}
