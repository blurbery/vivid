#if os(iOS)
import UIKit

/// The link Share sends for a movie or series:
/// `https://vividapp.co/title/movie/tmdb-603`.
///
/// It names the title by its public TMDb or IMDb ID alone, so it opens on
/// whichever Silo, Emby or Jellyfin server the person who gets it uses. It
/// never carries a server's address or its own item ID, a sign-in, a
/// profile or a name. The website offers the same path as
/// `vivid://title/movie/tmdb-603`, which is also how the app queues it.
struct SharedTitleLink: Equatable, Sendable {
    enum Kind: String, Sendable {
        case movie, series
    }

    enum PublicID: Equatable, Sendable {
        case tmdb(Int)
        case imdb(String)
    }

    let kind: Kind
    let id: PublicID

    static let host = "vividapp.co"

    /// Nil for anything but a movie or series, and for one without a TMDb or
    /// IMDb ID. A TVDb ID alone can't be looked up on the other side.
    init?(detail: ItemDetail) {
        guard let kind = Kind(rawValue: detail.type.lowercased()) else { return nil }
        if let id = Self.tmdbID(detail.tmdbId) {
            self.init(kind: kind, id: .tmdb(id))
        } else if let id = detail.imdbId.flatMap(Self.imdbID) {
            self.init(kind: kind, id: .imdb(id))
        } else {
            return nil
        }
    }

    init(kind: Kind, id: PublicID) {
        self.kind = kind
        self.id = id
    }

    /// Reads either form of the link. Anyone can write one, so only this
    /// exact shape counts.
    init?(url: URL) {
        var parts = url.path(percentEncoded: true).split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        switch url.scheme?.lowercased() {
        case "https":
            guard url.host?.lowercased() == Self.host, parts.first == "title" else { return nil }
            parts.removeFirst()
        case "vivid":
            guard url.host?.lowercased() == "title" else { return nil }
        default:
            return nil
        }
        guard parts.count == 2, let kind = Kind(rawValue: parts[0]) else { return nil }
        if parts[1].hasPrefix("tmdb-"), let id = Self.tmdbID(String(parts[1].dropFirst(5))) {
            self.init(kind: kind, id: .tmdb(id))
        } else if parts[1].hasPrefix("imdb-"), let id = Self.imdbID(String(parts[1].dropFirst(5))) {
            self.init(kind: kind, id: .imdb(id))
        } else {
            return nil
        }
    }

    /// The link to send.
    var webURL: URL { URL(string: "https://\(Self.host)/title/\(path)")! }

    /// The same link in Vivid's own scheme.
    var appURL: URL { URL(string: "vivid://title/\(path)")! }

    private var path: String {
        switch id {
        case .tmdb(let id): "\(kind.rawValue)/tmdb-\(id)"
        case .imdb(let id): "\(kind.rawValue)/imdb-\(id)"
        }
    }

    /// At most ten digits, as the website and the TMDb relay take them.
    private static func tmdbID(_ value: String?) -> Int? {
        PrismTitle.canonicalNumericID(value).flatMap { $0.count <= 10 ? Int($0) : nil }
    }

    /// The form TMDb looks up: `tt` and seven to ten digits.
    private static func imdbID(_ value: String) -> String? {
        let id = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return id.range(of: "^tt[0-9]{7,10}$", options: .regularExpression) == nil ? nil : id
    }
}

/// What a shared link opens on this device.
enum SharedTitleAnswer: Equatable, Sendable {
    /// The active library's own movie or series.
    case item(String)
    /// Not in the library, on an account that can request titles.
    case request(RequestMediaType, Int)
    /// Not in the library. The name is TMDb's, when it gave one.
    case notInLibrary(String?)
    /// The server or TMDb couldn't be asked.
    case failed
}

/// Why a shared title didn't open.
enum SharedTitleProblem: Equatable, Sendable {
    case notInLibrary(String?)
    case failed

    /// The alert waiting for a closing page.
    @MainActor private static var waiting: Task<Void, Never>?

    /// A newer link has taken over from the one this alert is about.
    @MainActor
    static func cancelWaiting() {
        waiting?.cancel()
        waiting = nil
    }

    /// Shown over whatever is on top, since a title's page or Search would
    /// hide an alert on the root view.
    @MainActor
    static func show(_ problem: SharedTitleProblem, retry: @escaping @MainActor () -> Void) {
        let alert: UIAlertController
        switch problem {
        case .notInLibrary(let name):
            alert = UIAlertController(
                title: String(localized: "Not on Your Server", comment: "Shared title alert title"),
                message: name.map {
                    String(localized: "\($0) isn't in your library.", comment: "Shared title alert; the argument is a movie or series name")
                } ?? String(localized: "This title isn't in your library.", comment: "Shared title alert"),
                preferredStyle: .alert
            )
        case .failed:
            alert = UIAlertController(
                title: String(localized: "Couldn't Open Link", comment: "Shared title alert title"),
                message: String(localized: "Can't reach the server. Check your connection and try again."),
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: String(localized: "Try Again"), style: .default) { _ in
                MainActor.assumeIsolated { retry() }
            })
        }
        alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .cancel))
        cancelWaiting()
        waiting = Task { @MainActor in
            // UIKit won't present over a page that's still closing.
            for _ in 0..<20 where !Task.isCancelled {
                if let presenter = PrismCenter.topViewController(), presenter.presentedViewController == nil {
                    presenter.present(alert, animated: true)
                    return
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }
}

/// Finds a shared title on the active server, with Prism's lookups and
/// matching rules.
struct SharedTitleResolver: Sendable {
    /// What TMDb says about the title: its IDs, every name worth searching
    /// for, the app's language first, and its year. A server may hold only
    /// the IMDb or TVDb ID, which also tells it from another of the same name.
    struct Facts: Equatable, Sendable {
        var tmdbID: Int
        var imdbID: String?
        var tvdbID: String?
        var names: [String]
        var year: Int?
    }

    var library: any PrismLibraryLookup
    /// Nil when TMDb has no such title.
    var facts: @Sendable (SharedTitleLink) async throws -> Facts?
    var canRequest: @MainActor @Sendable () async -> Bool

    static let live = SharedTitleResolver(
        library: PrismServerLookup(),
        facts: { try await SharedTitleFacts.read($0) },
        canRequest: {
            // On a cold launch the link opens before Silo has been asked.
            if MediaRequestsSource.isPending { await RequestsFeatureStore.shared.refresh() }
            // An expired sign-in is asked again a few seconds later. `resolve`
            // cancels this once its limit is up, and offers Try Again.
            while MediaRequestsSource.isPending, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
            }
            return MediaRequestsSource.isAvailable
        }
    )

    /// Gives up after `limit`, so a page never opens long after the tap.
    func resolve(_ link: SharedTitleLink, within limit: Duration = .seconds(20)) async -> SharedTitleAnswer {
        // Not a task group, which would wait for a read that's slow to notice
        // it was cancelled.
        let (answers, continuation) = AsyncStream.makeStream(of: SharedTitleAnswer.self)
        let work = Task { continuation.yield(await find(link)) }
        let timer = Task {
            try await Task.sleep(for: limit)
            continuation.yield(.failed)
        }
        defer {
            work.cancel()
            timer.cancel()
        }
        for await answer in answers { return answer }
        return .failed
    }

    private func find(_ link: SharedTitleLink) async -> SharedTitleAnswer {
        do {
            // The saved library index answers most links without a search.
            if case .tmdb(let id) = link.id, let saved = try await savedItem(kind: link.kind, tmdbID: id) {
                return .item(saved)
            }
            // The link carries no name, so TMDb gives the ones to search for.
            guard let facts = try await facts(link) else { return .notInLibrary(nil) }
            if case .imdb = link.id, let saved = try await savedItem(kind: link.kind, tmdbID: facts.tmdbID) {
                return .item(saved)
            }
            let resolver = PrismContentResolver(lookup: library)
            // A match by name alone waits until every name has been tried for
            // the title's own ID.
            var sameName: String?
            for name in facts.names {
                try Task.checkCancellation()
                let title = PrismTitle(
                    mediaType: link.kind == .movie ? .movie : .episode,
                    tmdbId: String(facts.tmdbID), imdbId: facts.imdbID, tvdbId: facts.tvdbID,
                    title: link.kind == .movie ? name : "",
                    seriesTitle: link.kind == .series ? name : nil,
                    year: facts.year
                ).sanitised()
                guard let (found, method) = try await resolver.findTitle(title, kind: Self.candidateKind(link.kind)) else { continue }
                if method != .title { return .item(found.itemID) }
                sameName = sameName ?? found.itemID
            }
            if let sameName { return .item(sameName) }
            if await canRequest() {
                return .request(link.kind == .movie ? .movie : .series, facts.tmdbID)
            }
            return .notInLibrary(facts.names.first)
        } catch {
            return .failed
        }
    }

    private func savedItem(kind: SharedTitleLink.Kind, tmdbID: Int) async throws -> String? {
        let id = PrismProviderID.tmdb(String(tmdbID))
        let kind = Self.candidateKind(kind)
        return try await library.titles(kind: kind, providerID: id).first { $0.kind == kind && id.matches($0) }?.itemID
    }

    private static func candidateKind(_ kind: SharedTitleLink.Kind) -> PrismCandidate.Kind {
        kind == .movie ? .movie : .series
    }
}

/// Reads a shared title's names from TMDb through Vivid's relay. It sends
/// the title's public ID and, outside English, Vivid's language.
private enum SharedTitleFacts {
    /// The names are the app language's, English and the original, without
    /// repeats.
    static func read(_ link: SharedTitleLink) async throws -> SharedTitleResolver.Facts? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        let media = link.kind == .movie ? "movie" : "tv"
        let id: Int
        var imdbID: String?
        switch link.id {
        case .tmdb(let tmdb):
            id = tmdb
        case .imdb(let imdb):
            let request = TVTMDbStore.urlRequest("find/" + imdb, query: ["external_source": "imdb_id"])
            guard let found: Matches = try await answer(to: request, from: session),
                  let match = (link.kind == .movie ? found.movie_results : found.tv_results).first?.id, match > 0
            else { return nil }
            id = match
            imdbID = imdb
        }
        let path = "\(media)/\(id)"
        let ownRequest = VividAppLanguage.tmdbLanguage.map { TVTMDbStore.urlRequest(path, language: $0) }
        // TMDb gives a movie's IMDb ID with its names, and a series' IDs apart.
        let externalRequest = link.kind == .series ? TVTMDbStore.urlRequest(path + "/external_ids") : nil
        async let englishRead: Names? = answer(to: TVTMDbStore.urlRequest(path), from: session)
        async let ownRead: Names? = answer(to: ownRequest, from: session)
        async let externalRead: ExternalIDs? = answer(to: externalRequest, from: session)
        guard let english = try await englishRead else { return nil }
        let external = try await externalRead
        // The other names are enough when this one can't be read.
        let own = try? await ownRead
        let names = [own?.name, english.name, english.original]
        var seen = Set<String>()
        return SharedTitleResolver.Facts(
            tmdbID: id,
            imdbID: imdbID ?? english.imdb_id ?? external?.imdb_id,
            tvdbID: external?.tvdb_id.map(String.init),
            names: names.compactMap { PrismTitle.cleanedText($0) }
                .filter { seen.insert(PrismTitle.normalisedName($0)).inserted },
            year: english.year
        )
    }

    /// Nil when there's nothing to ask, or TMDb says there's no such title.
    private static func answer<T: Decodable>(to request: URLRequest?, from session: URLSession) async throws -> T? {
        guard let request else { return nil }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode
        if status == 404 { return nil }
        guard status == 200, data.count <= 2_000_000 else { throw TVTMDbStore.Failure.unavailable }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private struct Matches: Decodable {
        struct Match: Decodable { let id: Int }
        let movie_results: [Match]
        let tv_results: [Match]
    }

    private struct ExternalIDs: Decodable {
        let imdb_id: String?
        let tvdb_id: Int?
    }

    /// A movie's and a series' names, which TMDb keys differently.
    private struct Names: Decodable {
        let title: String?
        let seriesName: String?
        let original_title: String?
        let original_name: String?
        let release_date: String?
        let first_air_date: String?
        let imdb_id: String?

        private enum CodingKeys: String, CodingKey {
            case title, original_title, original_name, release_date, first_air_date, imdb_id
            case seriesName = "name"
        }

        var name: String? { title ?? seriesName }
        var original: String? { original_title ?? original_name }
        var year: Int? { (release_date ?? first_air_date).flatMap { Int($0.prefix(4)) } }
    }
}
#endif
