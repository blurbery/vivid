import Foundation

/// Reads the Top Shelf rows (Continue Watching and Next Up) straight from an
/// Emby or Jellyfin server. Foundation only, so the extension builds it
/// without any app code.
struct TopShelfNativeClient {
    enum Provider { case emby, jellyfin }
    enum Failure: Error { case invalidURL, invalidItem, status(Int) }

    let provider: Provider
    let serverURL: String
    let userID: String
    let token: String
    var session: URLSession = Self.session

    /// Short-lived and stateless: no cookies, no cache, and redirects are
    /// refused so the token never follows one to another host.
    static let session = URLSession(configuration: {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 8
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        return configuration
    }(), delegate: TopShelfNativeRedirectPolicy(), delegateQueue: nil)

    private static let clientFields =
        "Client=\"Vivid\", Device=\"Apple TV Top Shelf\", DeviceId=\"vivid-topshelf\", Version=\"\(appVersion)\""

    /// Read here rather than through AppleDeviceIdentity, so this file still
    /// compiles on its own in scripts/tests/topshelf-native-tests.py.
    private static let appVersion =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"

    func fetchHomeSections() async throws -> ShelfFeed {
        let user = try safeID(userID)
        let userResumePath = "/Users/\(user)/Items/Resume"
        let resumeRoute: (path: String, query: [String: String], fallback: String?)
        let nextUpQuery: [String: String]
        switch provider {
        case .emby:
            resumeRoute = (userResumePath, ["IncludeNextUp": "false"], nil)
            nextUpQuery = ["LegacyNextUp": "true"]
        case .jellyfin:
            // Older Jellyfin servers only have the per-user route.
            // The totals aren't read, and counting Next Up's can be slow.
            resumeRoute = ("/UserItems/Resume", ["EnableTotalRecordCount": "false"], userResumePath)
            nextUpQuery = ["EnableResumable": "false", "EnableTotalRecordCount": "false"]
        }
        async let resume = entries(resumeRoute.path, query: resumeRoute.query, fallback: resumeRoute.fallback)
        async let next = entries("/Shows/NextUp", query: nextUpQuery)
        return try await ShelfFeed(resume: resume, upNext: next)
    }

    /// Fetches one row. A 404 retries once at `fallback` with the same query.
    private func entries(_ path: String, query: [String: String], fallback: String? = nil) async throws -> [ShelfEntry] {
        let base = [
            "UserId": userID,
            "Limit": "12",
            "MediaTypes": "Video",
            "EnableUserData": "true",
            "EnableImages": "true",
            "ImageTypeLimit": "1",
            // The summary isn't sent unless it's asked for.
            "Fields": "Overview",
        ]
        let query = base.merging(query) { _, new in new }
        var request = URLRequest(url: try url(path, query: query), timeoutInterval: 5)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        switch provider {
        case .emby:
            request.setValue("Emby " + Self.clientFields, forHTTPHeaderField: "X-Emby-Authorization")
            request.setValue(token, forHTTPHeaderField: "X-Emby-Token")
        case .jellyfin:
            request.setValue("MediaBrowser " + Self.clientFields + ", Token=\"\(token)\"", forHTTPHeaderField: "Authorization")
        }

        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw Failure.status(0) }
        if http.statusCode == 404, let fallback {
            return try await entries(fallback, query: query)
        }
        guard (200..<300).contains(http.statusCode) else { throw Failure.status(http.statusCode) }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Failure.invalidItem
        }
        return try (object["Items"] as? [[String: Any]] ?? []).map(item)
    }

    /// One server item as a shelf entry. An episode uses its series' poster,
    /// because its own image is a wide still that suits no poster tile, and
    /// its series' background before that still.
    func item(_ raw: [String: Any]) throws -> ShelfEntry {
        guard let id = raw["Id"] as? String, let name = raw["Name"] as? String else { throw Failure.invalidItem }
        _ = try safeID(id)
        let kind: ShelfEntry.Kind
        switch (raw["Type"] as? String ?? "Movie").lowercased() {
        case "movie": kind = .movie
        case "episode": kind = .episode
        default: kind = .other
        }
        let seriesID = raw["SeriesId"] as? String
        let imageTags = raw["ImageTags"] as? [String: String] ?? [:]
        let userData = raw["UserData"] as? [String: Any] ?? [:]

        let poster: ShelfArtwork
        if kind == .episode, let seriesID {
            poster = try artwork(seriesID, kind: "Primary", tag: raw["SeriesPrimaryImageTag"] as? String, widths: Self.posterWidths)
        } else {
            poster = try artwork(id, kind: "Primary", tag: imageTags["Primary"], widths: Self.posterWidths)
        }

        let position = seconds(fromTicks: userData["PlaybackPositionTicks"])
        let duration = seconds(fromTicks: raw["RunTimeTicks"])
        return ShelfEntry(
            id: id,
            kind: kind,
            title: name,
            seriesID: seriesID,
            seriesTitle: raw["SeriesName"] as? String,
            season: raw["ParentIndexNumber"] as? Int,
            episode: raw["IndexNumber"] as? Int,
            progress: ShelfEntry.progress(positionSeconds: position, durationSeconds: duration),
            remainingSeconds: ShelfEntry.remaining(positionSeconds: position, durationSeconds: duration),
            durationSeconds: ShelfEntry.duration(seconds: duration),
            summary: ShelfEntry.summary(raw["Overview"] as? String),
            poster: poster,
            backdrop: backdrop(for: raw, id: id, kind: kind, stillTag: imageTags["Primary"])
        )
    }

    /// The item's own background. An episode without one takes the one the
    /// server names from its series or season, and then its still, which is
    /// wide too. A film never takes a parent's: that would be its
    /// collection's or library folder's. Unlike a poster, a background is
    /// only used when the server says it has one: without a tag there's no
    /// telling, and a missing picture would leave the whole screen empty.
    private func backdrop(for raw: [String: Any], id: String, kind: ShelfEntry.Kind, stillTag: String?) -> ShelfArtwork? {
        func tagged(_ imageID: String?, _ imageKind: String, _ tag: String?) -> ShelfArtwork? {
            guard let imageID, let tag, !tag.isEmpty else { return nil }
            return try? artwork(imageID, kind: imageKind, tag: tag, widths: Self.backdropWidths)
        }
        if let own = tagged(id, "Backdrop", (raw["BackdropImageTags"] as? [String])?.first) { return own }
        guard kind == .episode else { return nil }
        let parentTag = (raw["ParentBackdropImageTags"] as? [String])?.first
        if let parent = tagged(raw["ParentBackdropItemId"] as? String, "Backdrop", parentTag) { return parent }
        return tagged(id, "Primary", stillTag)
    }

    /// Server ticks (100 ns) as seconds, never negative.
    private func seconds(fromTicks value: Any?) -> Double? {
        guard let number = value as? NSNumber, number.doubleValue.isFinite else { return nil }
        return max(0, number.doubleValue / 10_000_000)
    }

    /// tvOS draws a poster tile 404 points wide and a carousel background
    /// across all 1920, and an Apple TV 4K has two pixels to the point.
    private static let posterWidths = (standard: 404, large: 808)
    private static let backdropWidths = (standard: 1920, large: 3840)

    /// One image at both sizes. The server scales it down to `maxWidth` and
    /// never up, so a small original is sent as it is.
    private func artwork(_ id: String, kind: String, tag: String?, widths: (standard: Int, large: Int)) throws -> ShelfArtwork {
        func sized(_ width: Int) throws -> URL {
            var query = ["maxWidth": String(width), "quality": "90"]
            if let tag, !tag.isEmpty { query["tag"] = tag }
            return try url("/Items/\(safeID(id))/Images/\(kind)", query: query)
        }
        return try ShelfArtwork(standard: sized(widths.standard), large: sized(widths.large))
    }

    /// The ID itself when it's only ASCII letters, digits, `-` and `_`, so it
    /// can go into a path as is.
    private func safeID(_ value: String) throws -> String {
        let isSafe = !value.isEmpty && value.utf8.allSatisfy { byte in
            (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
                || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
                || (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte)
                || byte == UInt8(ascii: "-")
                || byte == UInt8(ascii: "_")
        }
        guard isSafe else { throw Failure.invalidItem }
        return value
    }

    /// `path` under the server address, with the query sorted by name. The
    /// address must be plain http or https with a host and nothing else
    /// (no credentials, query or fragment). Emby routes sit under `/emby`,
    /// which is added unless the address already ends in it.
    func url(_ path: String, query: [String: String]) throws -> URL {
        guard var components = URLComponents(string: serverURL),
              ["https", "http"].contains(components.scheme?.lowercased() ?? ""),
              components.host != nil,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else {
            throw Failure.invalidURL
        }
        var prefix = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if provider == .emby, prefix.split(separator: "/").last?.lowercased() != "emby" {
            prefix += prefix.isEmpty ? "emby" : "/emby"
        }
        components.path = (prefix.isEmpty ? "" : "/" + prefix) + path
        components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = components.url else { throw Failure.invalidURL }
        return url
    }
}

/// Refuses every redirect.
private final class TopShelfNativeRedirectPolicy: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
