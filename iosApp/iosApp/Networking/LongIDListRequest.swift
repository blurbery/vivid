import Foundation

/// An Emby or Jellyfin item query for a list of IDs, which is how Vivid's own
/// watchlist is read. The IDs go in the address, so a long list can pass the
/// longest request line a server accepts, and then every page fails.
///
/// A list that fits is sent exactly as it is. A longer one is read in
/// batches of IDs with the same filters, then put in one order here and paged
/// from that, so its pages and totals read as one reply's would. Any batch
/// that fails, or answers with less than it counted, fails the whole read:
/// tracker sync takes a missing title as a removal.
struct LongIDListRequest: Sendable {
    /// What a server sort name orders by, as the items report it.
    struct SortField: Sendable {
        enum Kind: Sendable { case name, date, number }

        let property: String
        let kind: Kind
        /// The `Fields` name that makes the server send it, when it needs one.
        var field: String? = nil
        /// Set when only a series has the value.
        var seriesOnly = false
    }

    let query: [String: String]
    let identity: CapturedOrdinaryRequestAuth?
    /// Server sort name > what it orders by. A sort that isn't here can't be
    /// repeated across batches, so a long list refuses it.
    let sortFields: [String: SortField]
    let unsupportedSort: any Error
    let invalidResponse: any Error
    let url: @Sendable ([String: String]) throws -> URL
    let fetch: @Sendable ([String: String]) async throws -> Data

    /// The longest request line sent in one piece: the default limit of
    /// Kestrel, Jellyfin's web server, and of nginx.
    static let longestLine = 8192
    /// Batches stay well under it, for a proxy with a lower limit.
    static let batchLine = 4096
    /// Room for IDs in a batch whose other filters already fill that.
    static let minimumIDBytes = 1024
    static let concurrentBatches = 3

    /// The reply for the query's page.
    func page(listings: LongIDListings) async throws -> Data {
        var seen = Set<String>()
        let ids = (query["Ids"] ?? "").split(separator: ",").map(String.init).filter { seen.insert($0).inserted }
        guard ids.count > 1 else { return try await fetch(query) }
        let offset = max(0, query["StartIndex"].flatMap { Int($0) } ?? 0)
        let limit = query["Limit"].flatMap { Int($0) }
        let key = LongIDListings.Key(
            identity: identity, address: try url([:]),
            query: query.filter { !["StartIndex", "Limit"].contains($0.key) }
        )

        // Judged by the longest address any page of the list needs, so every
        // page is read the same way.
        var lastPage = query
        if let limit, limit < ids.count { lastPage["StartIndex"] = String(max(offset, ids.count - 1)) }
        if try Self.lineLength(url(lastPage)) <= Self.longestLine {
            if offset > 0, let rows = await listings.rows(for: key) {
                return Self.page(rows, offset: offset, limit: limit)
            }
            do {
                return try await fetch(query)
            } catch HTTPError.http(statusCode: 414, body: _) {
                // Something on the way accepts less than the server does.
            }
        }
        let rows = try await listings.rows(for: key, offset: offset) { try await mergedRows(ids) }
        return Self.page(rows, offset: offset, limit: limit)
    }

    /// The bytes of the request line `url` is asked for with, line end included.
    static func lineLength(_ url: URL) -> Int {
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let query = components?.percentEncodedQuery.map { $0.utf8.count + 1 } ?? 0
        return "GET ".utf8.count + (components?.percentEncodedPath.utf8.count ?? 0) + query + " HTTP/1.1\r\n".utf8.count
    }

    private static func page(_ rows: [Data], offset: Int, limit: Int?) -> Data {
        let start = min(offset, rows.count)
        let end = min(rows.count, start + max(0, min(limit ?? rows.count, rows.count)))
        var page = Data("{\"Items\":[".utf8)
        for (index, row) in rows[start..<end].enumerated() {
            if index > 0 { page.append(UInt8(ascii: ",")) }
            page.append(row)
        }
        page.append(Data("],\"StartIndex\":\(start),\"TotalRecordCount\":\(rows.count)}".utf8))
        return page
    }

    // MARK: - Batches

    private func mergedRows(_ ids: [String]) async throws -> [Data] {
        // Checked first, so a sort that can't be repeated costs no requests.
        let sort = try sortKeys()
        let queries = try batches(ids, fields: (sort ?? []).compactMap(\.field))
        let replies = try await withThrowingTaskGroup(of: (Int, Data).self) { group in
            var replies = [Data](repeating: Data(), count: queries.count)
            var next = 0
            while next < min(Self.concurrentBatches, queries.count) {
                let index = next
                group.addTask { (index, try await fetch(queries[index])) }
                next += 1
            }
            // The first failure leaves the group, which cancels the others.
            while let (finished, reply) = try await group.next() {
                replies[finished] = reply
                guard next < queries.count else { continue }
                let index = next
                group.addTask { (index, try await fetch(queries[index])) }
                next += 1
            }
            return replies
        }
        return try merge(replies, sort: sort)
    }

    /// The query for each batch, which asks for every title in it at once.
    private func batches(_ ids: [String], fields: [String]) throws -> [[String: String]] {
        var base = query
        base["StartIndex"] = "0"
        base["Limit"] = String(ids.count)
        base["Ids"] = ""
        let asked = (query["Fields"] ?? "").split(separator: ",").map(String.init)
        base["Fields"] = (asked + fields.filter { !asked.contains($0) }).joined(separator: ",")
        let room = max(Self.batchLine - Self.lineLength(try url(base)), Self.minimumIDBytes)

        var batches: [[String]] = []
        var used = 0
        for id in ids {
            // Its ID and a comma. Anything that isn't a plain ID may be escaped.
            let plain = id.utf8.allSatisfy { $0 < 128 && (isalnum(Int32($0)) != 0 || $0 == UInt8(ascii: "-") || $0 == UInt8(ascii: "_")) }
            let length = id.utf8.count * (plain ? 1 : 3) + 1
            if batches.isEmpty || used + length > room {
                batches.append([])
                used = 0
            }
            batches[batches.count - 1].append(id)
            used += length
        }
        return batches.map { batch in
            base.merging(["Ids": batch.joined(separator: ","), "Limit": String(batch.count)]) { _, new in new }
        }
    }

    // MARK: - Order

    /// What the query sorts by, first to last, or nil for a random order.
    private func sortKeys() throws -> [SortField]? {
        // A search is ordered by how well each title matches, which no item reports.
        guard (query["SearchTerm"] ?? "").isEmpty else { throw unsupportedSort }
        let names = (query["SortBy"] ?? "SortName").split(separator: ",").map(String.init)
        if names == ["Random"] { return nil }
        var keys = try names.map { name in
            guard let field = sortFields[name] else { throw unsupportedSort }
            return field
        }
        // Jellyfin settles equal sort names by name.
        if names.first == "SortName" { keys.insert(SortField(property: "Name", kind: .name), at: 1) }
        return keys
    }

    private enum Value {
        case missing
        case number(Double)
        case text(String)
    }

    private struct Row {
        let data: Data
        let values: [Value]
        /// 1 January of its year, for a title with no release date.
        let year: Value
    }

    /// The details of a server's order that its version or database decides.
    private struct Rules {
        enum Names: CaseIterable { case exact, ignoringCase, natural }

        let names: Names
        let yearFillsReleaseDate: Bool
    }

    /// Every batch's titles in one order. The sort is stable, so titles the
    /// server ranks equal stay in the order it gave them, batch by batch.
    private func merge(_ replies: [Data], sort: [SortField]?) throws -> [Data] {
        var seen = Set<String>()
        var hasSortedTitles = false
        var hasSortValue = false
        let batches = try replies.map { reply -> [Row] in
            guard !reply.isEmpty,
                  let page = try JSONSerialization.jsonObject(with: reply) as? [String: Any],
                  let items = page["Items"] as? [[String: Any]],
                  // More titles than were sent: part of the batch is missing.
                  (page["TotalRecordCount"] as? Int ?? items.count) <= items.count
            else { throw invalidResponse }
            return try items.compactMap { item in
                guard let id = item["Id"] as? String else { throw invalidResponse }
                guard seen.insert(id).inserted else { return nil }
                if let first = sort?.first, !first.seriesOnly || item["Type"] as? String == "Series" {
                    hasSortedTitles = true
                    if let raw = item[first.property], !(raw is NSNull) { hasSortValue = true }
                }
                return Row(
                    data: try JSONSerialization.data(withJSONObject: item),
                    values: (sort ?? []).map { Self.value(item[$0.property], kind: $0.kind) },
                    year: (item["ProductionYear"] as? Int).map { .text(String(format: "%04d-01-01T00:00:00.", $0)) } ?? .missing
                )
            }
        }
        guard let sort else { return batches.joined().shuffled().map(\.data) }
        // The server left the value out of every title, so there's no order to give.
        if hasSortedTitles, !hasSortValue { throw unsupportedSort }

        let descending = query["SortOrder"] == "Descending"
        func order(_ lhs: Row, _ rhs: Row, _ rules: Rules) -> Int {
            for (index, key) in sort.enumerated() {
                let usesYear = key.property == "PremiereDate" && rules.yearFillsReleaseDate
                let result = Self.compare(
                    Self.filled(lhs.values[index], with: usesYear ? lhs.year : .missing),
                    Self.filled(rhs.values[index], with: usesYear ? rhs.year : .missing),
                    names: key.kind == .name ? rules.names : .exact
                )
                if result != 0 { return descending ? -result : result }
            }
            return 0
        }
        // Each batch arrives in the server's own order, so the rules that
        // best explain it are the ones the server uses. Jellyfin compares
        // names exactly and, from 10.11, uses the year for a missing release
        // date. Emby doesn't document its rules.
        let choices = Rules.Names.allCases.flatMap { names in
            [true, false].map { Rules(names: names, yearFillsReleaseDate: $0) }
        }
        var rules = choices[0]
        var fewest = Int.max
        for choice in choices {
            let misplaced = batches.reduce(0) { total, rows in
                total + zip(rows, rows.dropFirst()).filter { order($0, $1, choice) > 0 }.count
            }
            if misplaced < fewest { (rules, fewest) = (choice, misplaced) }
            if fewest == 0 { break }
        }
        return batches.joined().enumerated().sorted { lhs, rhs in
            let result = order(lhs.element, rhs.element, rules)
            return result == 0 ? lhs.offset < rhs.offset : result < 0
        }.map(\.element.data)
    }

    private static func value(_ raw: Any?, kind: SortField.Kind) -> Value {
        switch kind {
        case .name:
            return (raw as? String).map(Value.text) ?? .missing
        case .number:
            return (raw as? NSNumber).map { .number($0.doubleValue) } ?? .missing
        case .date:
            // Servers trim a fraction's trailing zeros on some dates only.
            // Year 1 is how Jellyfin writes no date.
            guard let date = raw as? String, date.utf8.count >= 19, !date.hasPrefix("0001-") else { return .missing }
            var fraction = date.dropFirst(19).drop { $0 == "." }.prefix { $0.isNumber }
            while fraction.last == "0" { fraction.removeLast() }
            return .text(date.prefix(19) + "." + fraction)
        }
    }

    private static func filled(_ value: Value, with other: Value) -> Value {
        if case .missing = value { return other }
        return value
    }

    /// Below 0, 0 or above 0, as `lhs` comes before, with or after `rhs`. A
    /// missing value is the lowest, as in the servers' SQLite.
    private static func compare(_ lhs: Value, _ rhs: Value, names: Rules.Names) -> Int {
        switch (lhs, rhs) {
        case (.missing, .missing): return 0
        case (.missing, _): return -1
        case (_, .missing): return 1
        case (.number(let lhs), .number(let rhs)): return lhs == rhs ? 0 : lhs < rhs ? -1 : 1
        case (.text(let lhs), .text(let rhs)):
            switch names {
            case .exact: return compare(lhs, rhs)
            case .ignoringCase: return compare(lhs.lowercased(), rhs.lowercased())
            case .natural:
                return lhs.compare(
                    rhs, options: [.caseInsensitive, .diacriticInsensitive, .numeric], range: nil,
                    locale: Locale(identifier: "en_US_POSIX")
                ).rawValue
            }
        default: return 0
        }
    }

    /// Byte by byte, as SQLite compares text.
    private static func compare(_ lhs: String, _ rhs: String) -> Int {
        if lhs.utf8.elementsEqual(rhs.utf8) { return 0 }
        return lhs.utf8.lexicographicallyPrecedes(rhs.utf8) ? -1 : 1
    }
}

/// Long lists already merged, so later pages don't ask for every batch again.
/// The first page always asks. An entry answers only the same sign-in,
/// address, filters, sort and IDs, so a changed watchlist, account, profile
/// or server never reads an older one, and it lasts a minute, because the
/// titles carry their watched state.
actor LongIDListings {
    static let shared = LongIDListings()

    struct Key: Equatable, Sendable {
        let identity: CapturedOrdinaryRequestAuth?
        let address: URL
        let query: [String: String]
    }

    private struct Listing {
        let key: Key
        let started: Int
        let expires: Date
        let rows: [Data]
    }

    static let lifetime: TimeInterval = 60
    private static let capacity = 4
    private var listings: [Listing] = []
    private var started = 0

    func rows(for key: Key, now: Date = Date()) -> [Data]? {
        listings.removeAll { $0.expires <= now }
        return listings.first { $0.key == key }?.rows
    }

    /// The saved listing for a later page, otherwise a new one from `load`.
    /// One that finishes after a newer read of the same list isn't kept, and
    /// neither is one that fails.
    func rows(for key: Key, offset: Int, load: @Sendable () async throws -> [Data]) async throws -> [Data] {
        if offset > 0, let rows = rows(for: key) { return rows }
        started += 1
        let order = started
        let rows = try await load()
        if listings.contains(where: { $0.key == key && $0.started > order }) { return rows }
        listings.removeAll { $0.key == key }
        if listings.count >= Self.capacity { listings.removeFirst() }
        listings.append(Listing(key: key, started: order, expires: Date().addingTimeInterval(Self.lifetime), rows: rows))
        return rows
    }
}
