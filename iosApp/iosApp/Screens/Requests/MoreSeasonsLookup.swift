import SwiftUI

/// Whether a series page offers Request More Seasons: asks for the series'
/// request detail and applies the request page's own rule to it.
@Observable @MainActor
final class MoreSeasonsLookup {
    static let shared = MoreSeasonsLookup(
        identity: { MediaRequestsSource.identity },
        detail: { try await MediaRequestsSource.detail(type: .series, id: $0) }
    )

    /// How long an answer is used before the series is asked about again.
    static let lifetime: TimeInterval = 5 * 60

    @ObservationIgnored private let identity: @MainActor () -> String
    @ObservationIgnored private let detail: @MainActor (Int) async throws -> RequestMediaDetail
    /// Answers by TMDb ID, all from `source`: one account, profile and
    /// request connection.
    @ObservationIgnored private var answers: [Int: (offers: Bool, date: Date)] = [:]
    @ObservationIgnored private var source = ""
    /// How often each series' requests changed, by TMDb ID. A change for one
    /// series leaves another's lookup alone.
    private var revisions: [Int: Int] = [:]

    /// Changes when the series is requested or its request page loads, so an
    /// open series page looks again.
    func revision(of tmdbId: Int?) -> Int { tmdbId.flatMap { revisions[$0] } ?? 0 }

    init(
        identity: @escaping @MainActor () -> String,
        detail: @escaping @MainActor (Int) async throws -> RequestMediaDetail
    ) {
        self.identity = identity
        self.detail = detail
    }

    /// The current source's answer while it's recent, else nil.
    func recentAnswer(tmdbId: Int, now: Date = Date()) -> Bool? {
        dropOtherSources()
        guard let answer = answers[tmdbId], abs(now.timeIntervalSince(answer.date)) < Self.lifetime else { return nil }
        return answer.offers
    }

    /// Whether the current source has answered for the series, however long
    /// ago.
    func hasAnswer(tmdbId: Int) -> Bool {
        dropOtherSources()
        return answers[tmdbId] != nil
    }

    /// Seconds until the series' answer is too old to use.
    func timeLeft(tmdbId: Int, now: Date = Date()) -> TimeInterval {
        guard let answer = answers[tmdbId] else { return 0 }
        return max(0, Self.lifetime - abs(now.timeIntervalSince(answer.date)))
    }

    /// A recent answer, or a new one. Nil when the request fails, or the
    /// account, the source or the series' requests changed while it ran.
    func check(tmdbId: Int, now: Date = Date()) async -> Bool? {
        if let answer = recentAnswer(tmdbId: tmdbId, now: now) { return answer }
        let (asked, started) = (source, revisions[tmdbId, default: 0])
        guard let loaded = try? await detail(tmdbId), !Task.isCancelled,
              asked == identity(), started == revisions[tmdbId, default: 0] else { return nil }
        answers[tmdbId] = (loaded.offersMoreSeasons, now)
        return loaded.offersMoreSeasons
    }

    /// The series' request page has just loaded `loaded` from the current
    /// source. It replaces any answer still on its way.
    func keep(_ loaded: RequestMediaDetail, tmdbId: Int, now: Date = Date()) {
        dropOtherSources()
        answers[tmdbId] = (loaded.offersMoreSeasons, now)
        revisions[tmdbId, default: 0] += 1
    }

    /// A request for this series was made or cancelled.
    func forget(tmdbId: Int) {
        answers[tmdbId] = nil
        revisions[tmdbId, default: 0] += 1
    }

    private func dropOtherSources() {
        let current = identity()
        guard current != source else { return }
        source = current
        answers = [:]
    }
}

extension View {
    /// Keeps `offers` up to date for a series page: one low-priority request
    /// after the page's episodes have loaded, and another each time a yes gets
    /// too old, cancelled with the page. Nothing is asked while `isCovered`,
    /// such as by the player.
    func checksForMoreSeasons(
        tmdbId: Int?, isPageLoaded: Bool, isCovered: Bool = false, offers: Binding<Bool>
    ) -> some View {
        modifier(MoreSeasonsCheck(tmdbId: tmdbId, isPageLoaded: isPageLoaded, isCovered: isCovered, offers: offers))
    }
}

private struct MoreSeasonsCheck: ViewModifier {
    private struct Trigger: Equatable {
        let tmdbId: Int?
        let source: String
        let hasLoaded: Bool
        let isCovered: Bool
        let revision: Int
    }

    let tmdbId: Int?
    let isPageLoaded: Bool
    let isCovered: Bool
    @Binding var offers: Bool
    /// Stays true, so moving between seasons never asks again.
    @State private var hasLoaded = false

    func body(content: Content) -> some View {
        content
            .onChange(of: isPageLoaded, initial: true) { _, isLoaded in
                if isLoaded { hasLoaded = true }
            }
            .task(
                id: Trigger(
                    tmdbId: tmdbId, source: MediaRequestsSource.identity, hasLoaded: hasLoaded, isCovered: isCovered,
                    revision: MoreSeasonsLookup.shared.revision(of: tmdbId)),
                priority: .utility
            ) {
                guard hasLoaded, !isCovered, let tmdbId else { return }
                let lookup = MoreSeasonsLookup.shared
                // Coming back to an old yes keeps it up until the new answer.
                offers = lookup.recentAnswer(tmdbId: tmdbId) ?? (offers && lookup.hasAnswer(tmdbId: tmdbId))
                // While the page stays open a yes is asked about again once
                // it's too old, and stays up until the new answer. A no, the
                // usual answer, waits for the next visit.
                repeat {
                    let answer = await lookup.check(tmdbId: tmdbId)
                    guard !Task.isCancelled else { return }
                    // Without an answer the item is hidden, unless the
                    // request page left a newer one meanwhile.
                    offers = answer ?? lookup.recentAnswer(tmdbId: tmdbId) ?? false
                    guard offers else { return }
                    try? await Task.sleep(for: .seconds(lookup.timeLeft(tmdbId: tmdbId)))
                } while !Task.isCancelled
            }
    }
}
