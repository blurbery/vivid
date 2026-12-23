import Foundation
import os

/// Emby and Jellyfin build Home from one request per row. A row the server
/// answers with an error fails Home only when Home has shown that row before:
/// Home then keeps what it shows and tries again, as it always has. A row
/// Home has never shown is left empty, so one library the server can't list
/// doesn't keep the rest of Home from loading. Failures that aren't about
/// one row (no connection, a timeout, rate limiting, a cancelled load, a
/// changed or ended sign-in) always fail Home, and so does every row failing.
enum HomeRowRecovery {
    /// A row whose request failed.
    struct Failure {
        let id: String
        let sectionType: String
        let error: Error
    }

    /// The rows Home has shown with something in them.
    struct ShownRows: Sendable, Equatable {
        var ids: Set<String> = []
        var sectionTypes: Set<String> = []

        static let none = ShownRows()

        init(ids: Set<String> = [], sectionTypes: Set<String> = []) {
            self.ids = ids
            self.sectionTypes = sectionTypes
        }

        /// The rows among these that have something in them.
        init(sections: [ResolvedSection]) {
            for section in sections where !section.items.isEmpty {
                insert(id: section.id, sectionType: section.sectionType)
            }
        }

        /// Next Up can be shown inside a combined Continue Watching row, so
        /// it counts as shown whenever Continue Watching has been.
        func contains(_ failure: Failure) -> Bool {
            ids.contains(failure.id)
                || (failure.sectionType == "next_up" && sectionTypes.contains("continue_watching"))
        }

        mutating func insert(id: String, sectionType: String) {
            ids.insert(id)
            sectionTypes.insert(sectionType)
        }

        func union(_ other: ShownRows) -> ShownRows {
            ShownRows(ids: ids.union(other.ids), sectionTypes: sectionTypes.union(other.sectionTypes))
        }
    }

    /// Whether a row's failure fails Home rather than only that row.
    static func failsHome(_ error: Error) -> Bool {
        if error is CancellationError || error is URLError { return true }
        if case EmbyError.signInRequired = error { return true }
        if case EmbyError.accountRestricted = error { return true }
        if case JellyfinError.signInRequired = error { return true }
        guard let http = error as? HTTPError else { return false }
        switch http {
        case .requestIdentityChanged, .serverUrlNotConfigured, .invalidURL, .network: return true
        // A refused session, a request the server gave up waiting for, and
        // rate limiting aren't about the row that happened to meet them.
        case .http(let status, _): return [401, 408, 429].contains(status)
        case .invalidResponse, .encodingFailed, .decodingFailed: return false
        }
    }

    /// The error to fail Home with, if these row failures call for it: the
    /// earliest that isn't about its own row; or the earliest of all when
    /// every row that was asked for failed; or the earliest from a row Home
    /// has shown before. Nil when the failed rows can be left empty.
    static func homeFailure(in failures: [Failure], rowsLoaded: Int, shown: ShownRows) -> Error? {
        if let fatal = failures.first(where: { failsHome($0.error) }) { return fatal.error }
        if failures.count == rowsLoaded, let first = failures.first { return first.error }
        return failures.first(where: shown.contains)?.error
    }

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.vivid.app",
        category: "HomeRows"
    )

    /// Records the rows left empty, which nothing else reports.
    static func noteLeftEmpty(_ failures: [Failure]) {
        for failure in failures {
            logger.notice("Home row \(logKind(failure.sectionType), privacy: .public) left empty: \(logReason(failure.error), privacy: .public)")
        }
    }

    /// A row's kind for the log. A Latest row's type ends in the server's
    /// own ID for its library, which stays out of the log.
    static func logKind(_ sectionType: String) -> String {
        sectionType.hasPrefix("latestmedia_") ? "latestmedia" : sectionType
    }

    /// Why a row failed, for the log: the status or the kind of error, never
    /// anything the server sent.
    static func logReason(_ error: Error) -> String {
        if case HTTPError.http(let status, _) = error { return "HTTP \(status)" }
        return String(describing: type(of: error))
    }

    /// The rows Home has shown: those loaded since the app started, those
    /// in the Home cache, and those in the saved Home it opened with. The
    /// saved Home outlasts the cache, which playback and watchlist changes
    /// drop while its rows are still on screen.
    static func shownRows(scope: String) async -> ShownRows {
        let saved = await MainActor.run { () -> ShownRows in
            let cached = ResponseCache.shared.get(CacheKey.homeSections, as: SectionsResponse.self)?.sections ?? []
            let snapshot = TVHomeMetadataCache.shared.snapshot.rows.map(\.section)
            return ShownRows(sections: cached).union(ShownRows(sections: snapshot))
        }
        return saved.union(HomeRowMemory.shared.rows(scope: scope))
    }
}

/// The rows each account's Home has loaded with something in them since the
/// app started, for `HomeRowRecovery`. A scope names one server, user and
/// Home. The Home cache is dropped after playback and watchlist changes, and
/// the saved Home isn't always written, so neither alone says what is on
/// screen.
final class HomeRowMemory: Sendable {
    static let shared = HomeRowMemory()

    private let shown = OSAllocatedUnfairLock(initialState: [String: HomeRowRecovery.ShownRows]())

    func rows(scope: String) -> HomeRowRecovery.ShownRows {
        shown.withLock { $0[scope] ?? .none }
    }

    func remember(id: String, sectionType: String, scope: String) {
        shown.withLock { $0[scope, default: .none].insert(id: id, sectionType: sectionType) }
    }

    func removeAll() {
        shown.withLock { $0.removeAll() }
    }
}
