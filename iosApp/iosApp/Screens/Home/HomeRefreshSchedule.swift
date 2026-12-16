import Foundation

/// When Home asks the server again while it stays in front.
///
/// Home refreshes on the events that change it: coming to the foreground,
/// coming back to Home, playback or a watched change, and pull to refresh.
/// This schedule is only the fallback for changes made elsewhere, such as
/// playback on another device: a refresh `fallbackInterval` after the last
/// one that succeeded, whatever started it. A failed refresh tries again
/// after `firstRetryDelay`, doubling each time up to `maximumRetryDelay`.
struct HomeRefreshSchedule: Equatable {
    /// How long Home goes without asking while it stays in front.
    static let standardFallbackInterval: Duration = .seconds(300)
    /// Apple TV's Silo fallback. Silo signs its artwork links in each Home
    /// response, so every refresh republishes the rows and their artwork
    /// under focus; half an hour keeps the links valid, as before.
    static let televisionSiloFallbackInterval: Duration = .seconds(1_800)
    /// The wait after a failed refresh, doubled for each failure in a row.
    static let firstRetryDelay: Duration = .seconds(10)
    /// The longest wait between retries, so Home recovers within a minute of
    /// the server coming back.
    static let maximumRetryDelay: Duration = .seconds(60)
    /// Rows fetched this recently count as current, so coming back to Home,
    /// or Home's first showing just after the launch prefetch, doesn't ask
    /// again.
    static let freshFor: TimeInterval = 30

    let fallbackInterval: Duration
    private(set) var lastSuccessAt: Date?
    private(set) var lastFailureAt: Date?
    private(set) var consecutiveFailures = 0

    init(fallbackInterval: Duration = Self.standardFallbackInterval) {
        self.fallbackInterval = fallbackInterval
    }

    /// Every provider waits five minutes, except Silo on Apple TV.
    static func fallbackInterval(for provider: MediaServerProvider, onTelevision: Bool) -> Duration {
        onTelevision && provider == .silo ? televisionSiloFallbackInterval : standardFallbackInterval
    }

    mutating func recordSuccess(at date: Date) {
        lastSuccessAt = date
        lastFailureAt = nil
        consecutiveFailures = 0
    }

    mutating func recordFailure(at date: Date) {
        lastFailureAt = date
        consecutiveFailures += 1
    }

    /// True when something finished at `date` less than `freshFor` before
    /// `now`. A `date` after `now`, as after the clock is set back, is never
    /// fresh.
    static func isFresh(_ date: Date, at now: Date) -> Bool {
        let age = now.timeIntervalSince(date)
        return age >= 0 && age < freshFor
    }

    /// How long to wait from `now` before the next scheduled refresh; zero
    /// when one is already due. Never longer than the wait itself, even if
    /// the clock has been set back.
    func delay(at now: Date) -> Duration {
        let start: Date
        let wait: Duration
        if consecutiveFailures > 0, let lastFailureAt {
            start = lastFailureAt
            wait = Self.retryDelay(afterFailures: consecutiveFailures)
        } else if let lastSuccessAt {
            start = lastSuccessAt
            wait = fallbackInterval
        } else {
            return .zero
        }
        let elapsed = max(0, now.timeIntervalSince(start))
        let remaining = Self.seconds(wait) - elapsed
        guard remaining > 0 else { return .zero }
        return min(.milliseconds(Int64((remaining * 1_000).rounded(.up))), wait)
    }

    /// 10 s, 20 s, 40 s, then a minute between tries.
    static func retryDelay(afterFailures failures: Int) -> Duration {
        guard failures > 0 else { return .zero }
        var delay = firstRetryDelay
        for _ in 1..<min(failures, 16) {
            delay *= 2
            if delay >= maximumRetryDelay { return maximumRetryDelay }
        }
        return min(delay, maximumRetryDelay)
    }

    private static func seconds(_ duration: Duration) -> TimeInterval {
        let parts = duration.components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
    }
}

/// The rows a shared Home fetch returned, and when it finished.
struct RecentHomeSections {
    let response: SectionsResponse
    let fetchedAt: Date
    #if os(iOS)
    /// The session the rows were asked for, for the Home Screen widgets.
    let session: HomeWidgetPublisher.Session?

    init(response: SectionsResponse, fetchedAt: Date, session: HomeWidgetPublisher.Session? = nil) {
        self.response = response
        self.fetchedAt = fetchedAt
        self.session = session
    }
    #endif
}
