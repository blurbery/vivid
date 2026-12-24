import SwiftUI

/// Whether a series page offers Request More Seasons: asks for the series'
/// request detail and applies the request page's own rule to it.
@MainActor
final class MoreSeasonsLookup {
    static let shared = MoreSeasonsLookup(
        identity: { MediaRequestsSource.identity },
        detail: { try await MediaRequestsSource.detail(type: .series, id: $0) }
    )

    /// How long an answer is used before the series is asked about again.
    static let lifetime: TimeInterval = 5 * 60

    private let identity: @MainActor () -> String
    private let detail: @MainActor (Int) async throws -> RequestMediaDetail
    /// Answers by TMDb ID, all from `source`: one account, profile and
    /// request connection.
    private var answers: [Int: (offers: Bool, date: Date)] = [:]
    private var source = ""
    private var revision = 0

    init(
        identity: @escaping @MainActor () -> String,
        detail: @escaping @MainActor (Int) async throws -> RequestMediaDetail
    ) {
        self.identity = identity
        self.detail = detail
    }

    /// The last answer from the current source, however old. False without
    /// one.
    func lastAnswer(tmdbId: Int) -> Bool {
        dropOtherSources()
        return answers[tmdbId]?.offers ?? false
    }

    /// A recent answer, or a new one. Nil when the request fails, or the
    /// account, the source or the series' requests changed while it ran.
    func check(tmdbId: Int, now: Date = Date()) async -> Bool? {
        dropOtherSources()
        if let answer = answers[tmdbId], abs(now.timeIntervalSince(answer.date)) < Self.lifetime {
            return answer.offers
        }
        let (asked, started) = (source, revision)
        guard let loaded = try? await detail(tmdbId), !Task.isCancelled,
              asked == identity(), started == revision else { return nil }
        answers[tmdbId] = (loaded.offersMoreSeasons, now)
        return loaded.offersMoreSeasons
    }

    /// The series' request page has just loaded `loaded` from the current
    /// source. It replaces any answer still on its way.
    func keep(_ loaded: RequestMediaDetail, tmdbId: Int, now: Date = Date()) {
        dropOtherSources()
        answers[tmdbId] = (loaded.offersMoreSeasons, now)
        revision += 1
    }

    /// A request for this series was made or cancelled.
    func forget(tmdbId: Int) {
        answers[tmdbId] = nil
        revision += 1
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
    /// after the page's episodes have loaded, cancelled with the page.
    func checksForMoreSeasons(tmdbId: Int?, isPageLoaded: Bool, offers: Binding<Bool>) -> some View {
        modifier(MoreSeasonsCheck(tmdbId: tmdbId, isPageLoaded: isPageLoaded, offers: offers))
    }
}

private struct MoreSeasonsCheck: ViewModifier {
    private struct Trigger: Equatable {
        let tmdbId: Int?
        let source: String
        let hasLoaded: Bool
    }

    let tmdbId: Int?
    let isPageLoaded: Bool
    @Binding var offers: Bool
    /// Stays true, so moving between seasons never asks again.
    @State private var hasLoaded = false

    func body(content: Content) -> some View {
        content
            .onChange(of: isPageLoaded, initial: true) { _, isLoaded in
                if isLoaded { hasLoaded = true }
            }
            .task(
                id: Trigger(tmdbId: tmdbId, source: MediaRequestsSource.identity, hasLoaded: hasLoaded),
                priority: .utility
            ) {
                guard hasLoaded, let tmdbId else { return }
                offers = MoreSeasonsLookup.shared.lastAnswer(tmdbId: tmdbId)
                guard let answer = await MoreSeasonsLookup.shared.check(tmdbId: tmdbId), !Task.isCancelled else { return }
                offers = answer
            }
    }
}
