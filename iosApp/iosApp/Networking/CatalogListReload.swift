import Foundation

extension CatalogResponse {
    /// Reads a paged list again from the top, as far as the `depth` titles
    /// already paged through, so a refresh can be swapped in once without
    /// shortening the list under the viewer. A page that fails fails the
    /// whole read, which leaves what's on screen alone.
    ///
    /// Later pages follow the first page's snapshot, when the server sends one.
    @MainActor
    static func pages(
        covering depth: Int,
        fetch: @MainActor (_ offset: Int, _ snapshot: String?) async throws -> CatalogResponse
    ) async throws -> [CatalogResponse] {
        var pages = [try await fetch(0, nil)]
        var snapshot = pages[0].snapshot
        var end = pages[0].items.count
        while end < depth, let last = pages.last, !last.items.isEmpty, last.continues(past: end) {
            let next = try await fetch(end, snapshot)
            if snapshot == nil { snapshot = next.snapshot }
            pages.append(next)
            end += next.items.count
        }
        return pages
    }

    /// Whether the list goes on past `end`, the offset this page ran to.
    func continues(past end: Int) -> Bool {
        hasMore ?? total.map { end < $0 } ?? false
    }
}
