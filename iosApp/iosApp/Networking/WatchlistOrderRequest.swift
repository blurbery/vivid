import Foundation

/// The sort the Watchlist page asks Emby and Jellyfin for: the title added
/// last comes first, then titles with no saved date, A to Z. Silo keeps its
/// own order and is never sent it.
enum WatchlistOrder {
    /// The catalogue `sort` value.
    static let sort = "watchlist_added"
    /// What stands in for a server sort between the route and the request.
    /// No server is sent it.
    static let requestSort = "VividWatchlistAdded"
}

/// A page of the watchlist Vivid keeps for Emby and Jellyfin, newest first.
///
/// Only Vivid knows when each title was added, so no server can sort by it.
/// A list that fits the page is read whole and put in order here. A longer
/// one is first read as IDs alone, which says which titles the server still
/// has, then each page asks for its own titles. Later pages use the same
/// order as the first, so nothing repeats or goes missing between them.
struct WatchlistOrderRequest: Sendable {
    let query: [String: String]
    /// When each title was added. A title that isn't here has no saved date.
    let added: [String: Int64]
    let identity: CapturedOrdinaryRequestAuth?
    let address: URL
    let invalidResponse: any Error
    let fetch: @Sendable ([String: String]) async throws -> Data

    private struct Row {
        let id: String
        let data: Data
    }

    /// `ids` with the newest first. It names the order in the query, so a
    /// saved order is never used once a date has changed.
    static func ids(_ ids: [String], added: [String: Int64]) -> [String] {
        ids.enumerated().sorted { lhs, rhs in
            let left = added[lhs.element] ?? 0
            let right = added[rhs.element] ?? 0
            return left == right ? lhs.offset < rhs.offset : left > right
        }.map(\.element)
    }

    func page(listings: LongIDListings) async throws -> Data {
        let ids = (query["Ids"] ?? "").split(separator: ",")
        let offset = max(0, query["StartIndex"].flatMap { Int($0) } ?? 0)
        let limit = max(0, query["Limit"].flatMap { Int($0) } ?? ids.count)
        var whole = query
        whole["SortBy"] = "SortName"
        whole["SortOrder"] = "Ascending"
        whole["StartIndex"] = "0"
        whole["Limit"] = String(ids.count)
        if offset == 0, ids.count <= limit {
            let rows = newestFirst(try rows(await fetch(whole)))
            return Self.page(rows, offset: 0, total: rows.count)
        }

        let key = LongIDListings.Key(
            identity: identity, address: address,
            query: query.filter { !["StartIndex", "Limit"].contains($0.key) }
        )
        var index = whole
        index["Fields"] = "SortName"
        index["EnableUserData"] = "false"
        index["EnableImages"] = "false"
        let indexQuery = index
        let readOrder: @Sendable () async throws -> [Data] = {
            newestFirst(try rows(await fetch(indexQuery))).map { Data($0.id.utf8) }
        }
        var load = readOrder
        var hasReread = false
        while true {
            let order = try await listings.rows(for: key, offset: offset, load: load)
                .map { String(decoding: $0, as: UTF8.self) }
            let start = min(offset, order.count)
            let wanted = Array(order[start..<min(order.count, start + limit)])
            guard !wanted.isEmpty else { return Self.page([], offset: start, total: order.count) }
            let found = try await titles(wanted, of: whole)
            // Some have left the server since the order was read, which could
            // end the list early, so it's read again, once. What earlier
            // pages held keeps its places, so later ones still follow on.
            if found.count < wanted.count, !hasReread {
                hasReread = true
                let paged = order.prefix(start).map { Data($0.utf8) }
                load = {
                    let held = Set(paged)
                    return paged + (try await readOrder()).filter { !held.contains($0) }
                }
                await listings.forget(key)
                continue
            }
            return Self.page(found, offset: start, total: order.count)
        }
    }

    /// The page's own titles, in the order they're asked for.
    private func titles(_ wanted: [String], of whole: [String: String]) async throws -> [Row] {
        var part = whole
        part["Ids"] = wanted.joined(separator: ",")
        part["Limit"] = String(wanted.count)
        let places = Dictionary(wanted.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return try rows(await fetch(part)).sorted {
            (places[$0.id] ?? wanted.count) < (places[$1.id] ?? wanted.count)
        }
    }

    /// The server's A to Z order decides between titles with the same date
    /// and those with none.
    private func newestFirst(_ rows: [Row]) -> [Row] {
        let dates = Dictionary(added.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: max)
        return rows.enumerated().sorted { lhs, rhs in
            let left = dates[lhs.element.id.lowercased()] ?? 0
            let right = dates[rhs.element.id.lowercased()] ?? 0
            return left == right ? lhs.offset < rhs.offset : left > right
        }.map(\.element)
    }

    private func rows(_ reply: Data) throws -> [Row] {
        guard let page = try JSONSerialization.jsonObject(with: reply) as? [String: Any],
              let items = page["Items"] as? [[String: Any]],
              // More titles than were sent: part of the list is missing.
              (page["TotalRecordCount"] as? Int ?? items.count) <= items.count
        else { throw invalidResponse }
        var seen = Set<String>()
        return try items.compactMap { item in
            guard let id = item["Id"] as? String else { throw invalidResponse }
            guard seen.insert(id).inserted else { return nil }
            return Row(id: id, data: try JSONSerialization.data(withJSONObject: item))
        }
    }

    private static func page(_ rows: [Row], offset: Int, total: Int) -> Data {
        var page = Data("{\"Items\":[".utf8)
        for (index, row) in rows.enumerated() {
            if index > 0 { page.append(UInt8(ascii: ",")) }
            page.append(row.data)
        }
        page.append(Data("],\"StartIndex\":\(offset),\"TotalRecordCount\":\(total)}".utf8))
        return page
    }
}
