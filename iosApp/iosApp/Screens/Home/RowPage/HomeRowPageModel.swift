import Foundation
import Observation

/// What a Home row's See All opens: every title behind the row, on a page
/// of its own. Home only builds this value; nothing loads until the page
/// opens.
struct HomeRowPageRequest: Hashable {
    let sectionId: String
    let sectionType: String
    let title: String
    /// The cards the row already shows, painted while the first page loads.
    let seedItems: [SectionItem]
}

extension HomeRowPageRequest {
    /// The See All request for `section`, or nil when the row already shows
    /// everything it has or Vivid can't load a fuller list for it. Home calls
    /// this while it builds each row, so it must stay cheap: no network, no
    /// disk, no waiting.
    @MainActor
    static func make(for section: ResolvedSection) -> HomeRowPageRequest? {
        nil
    }
}

/// The titles behind one Home row, loaded a page at a time once its page
/// opens. It never touches Home's own model, cache or rows.
@Observable @MainActor
final class HomeRowPageModel {
    let request: HomeRowPageRequest
    private(set) var items: [SectionItem]
    private(set) var isLoading = false
    private(set) var hasMore = true
    private(set) var error: ErrorState?

    init(request: HomeRowPageRequest) {
        self.request = request
        self.items = request.seedItems
    }

    /// Loads the first page, replacing the seed cards when it arrives.
    func load() async {}

    /// Loads the next page; does nothing while a load runs or nothing is left.
    func loadMore() async {}

    /// Starts again from the first page (pull to refresh).
    func refresh() async {}
}
