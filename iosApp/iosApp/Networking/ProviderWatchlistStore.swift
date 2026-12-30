import Foundation

/// The watchlist Vivid keeps itself for one Emby or Jellyfin user, as a set
/// of dated changes: item ID to the time it last changed, in milliseconds
/// since 1970. A positive time means the item was added then, a negative one
/// that it was removed then. Two copies merge item by item, so an add on one
/// device and a removal on another both survive, and the later change to the
/// same item wins.
typealias ProviderWatchlistDocument = [String: Int64]

enum ProviderWatchlistPolicy {
    /// The time given to items found on a list from before changes were
    /// dated. Any dated change beats it, so a removal made on another device
    /// isn't undone by an older copy of the list.
    static let undated: Int64 = 1
    /// Limits on what is kept and sent, so the iCloud vault stays small.
    static let itemLimit = 400
    static let removalLimit = 200
    static let removalLifetime: TimeInterval = 365 * 24 * 3600

    static func milliseconds(_ date: Date) -> Int64 {
        max(undated + 1, Int64((date.timeIntervalSince1970 * 1000).rounded()))
    }

    /// The later change to each item wins. A removal wins a tie, so both
    /// directions of a merge agree.
    static func merge(_ lhs: ProviderWatchlistDocument, _ rhs: ProviderWatchlistDocument) -> ProviderWatchlistDocument {
        lhs.merging(rhs) { a, b in
            if abs(a) != abs(b) { return abs(a) > abs(b) ? a : b }
            return min(a, b)
        }
    }

    /// Drops removals that are old or over the limit, oldest first. Items
    /// still on the list are all kept.
    static func pruned(_ document: ProviderWatchlistDocument, now: Date) -> ProviderWatchlistDocument {
        let cutoff = milliseconds(now.addingTimeInterval(-removalLifetime))
        let removals = document.filter { $0.value < 0 && -$0.value >= cutoff }
            .sorted { ($0.value, $0.key) < ($1.value, $1.key) }
            .prefix(removalLimit)
        var result = document.filter { $0.value > 0 }
        for (id, time) in removals { result[id] = time }
        return result
    }

    /// What goes into the vault: the pruned document with at most
    /// `itemLimit` items, newest first. An item left out stays on the device
    /// that has it, because a missing item is never read as a removal.
    static func transported(_ document: ProviderWatchlistDocument, now: Date) -> ProviderWatchlistDocument {
        var result = pruned(document, now: now)
        let items = result.filter { $0.value > 0 }
        guard items.count > itemLimit else { return result }
        let dropped = items.sorted { ($0.value, $0.key) > ($1.value, $1.key) }.dropFirst(itemLimit)
        for (id, _) in dropped { result.removeValue(forKey: id) }
        return result
    }

    /// The list's order after a merge: the order it had, without removed
    /// items, then new items oldest first.
    static func ids(previous: [String], document: ProviderWatchlistDocument) -> [String] {
        var seen = Set<String>()
        let kept = previous.filter { (document[$0] ?? 0) > 0 && seen.insert($0).inserted }
        let added = document.filter { $0.value > 0 && !seen.contains($0.key) }
            .sorted { ($0.value, $0.key) < ($1.value, $1.key) }
            .map(\.key)
        return kept + added
    }

    /// Dates every item on a list from before changes were dated.
    static func seeded(_ document: ProviderWatchlistDocument, ids: [String]) -> ProviderWatchlistDocument {
        var result = document
        for id in ids where result[id] == nil { result[id] = undated }
        return result
    }

    /// The items whose latest change is a removal.
    static func removals(_ document: ProviderWatchlistDocument) -> Set<String> {
        Set(document.filter { $0.value < 0 }.keys)
    }

    static func encoded(_ document: ProviderWatchlistDocument) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(document)) ?? Data("{}".utf8)
    }

    /// Times that can't be a date are dropped, so a damaged entry can't
    /// overflow the arithmetic or outrank every real change.
    static func decoded(_ data: Data) -> ProviderWatchlistDocument? {
        (try? JSONDecoder().decode(ProviderWatchlistDocument.self, from: data))?
            .filter { $0.value != 0 && $0.value.magnitude <= UInt64(latest) }
    }
    /// 1 January 2200, in milliseconds.
    static let latest: Int64 = 7_258_118_400_000

    /// When the document last changed, or nil when nothing in it is dated.
    /// The vault uses it to weigh the list against a removed profile.
    static func lastChange(_ document: ProviderWatchlistDocument) -> Date? {
        guard let latest = document.values.map({ abs($0) }).max(), latest > undated else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(latest) / 1000)
    }
}

/// Reads and writes that watchlist in the device's defaults. The list of IDs
/// stays where it has always been (`<prefix>.watchlist`), and the dated
/// changes sit beside it. Every change goes through here, whoever makes it:
/// the person, MDBList, Simkl or Trakt sync, or the iCloud vault.
enum ProviderWatchlistStore {
    private static let lock = NSLock()

    static func listKey(_ prefix: String) -> String { prefix + ".watchlist" }
    static func changesKey(_ prefix: String) -> String { prefix + ".watchlist.changes.v1" }

    /// The vault name for one server user's watchlist. `prefix` is the
    /// provider's own storage prefix, which holds the server and user IDs.
    static func vaultName(prefix: String) -> String {
        "watchlist|" + Data(prefix.utf8).base64EncodedString()
    }
    static let vaultPrefix = "watchlist|"

    static func storagePrefix(provider: MediaServerProvider, serverID: String, userID: String) -> String? {
        guard provider.usesNativeUser, !serverID.isEmpty, !userID.isEmpty else { return nil }
        return "vivid." + provider.rawValue + "." + serverID + "." + userID
    }

    static func ids(prefix: String, defaults: UserDefaults = .standard) -> [String] {
        defaults.stringArray(forKey: listKey(prefix)) ?? []
    }

    /// When each title on the list was added. One from before changes were
    /// dated is left out.
    static func addedDates(prefix: String, defaults: UserDefaults = .standard) -> [String: Int64] {
        lock.lock(); defer { lock.unlock() }
        return load(prefix, defaults).document.filter { $0.value > ProviderWatchlistPolicy.undated }
    }

    private static func load(_ prefix: String, _ defaults: UserDefaults) -> (ids: [String], document: ProviderWatchlistDocument) {
        let ids = defaults.stringArray(forKey: listKey(prefix)) ?? []
        let saved = defaults.data(forKey: changesKey(prefix)).flatMap(ProviderWatchlistPolicy.decoded) ?? [:]
        return (ids, ProviderWatchlistPolicy.seeded(saved, ids: ids))
    }

    private static func save(_ prefix: String, ids: [String], document: ProviderWatchlistDocument, _ defaults: UserDefaults) {
        if defaults.stringArray(forKey: listKey(prefix)) != ids { defaults.set(ids, forKey: listKey(prefix)) }
        let data = ProviderWatchlistPolicy.encoded(document)
        if defaults.data(forKey: changesKey(prefix)) != data { defaults.set(data, forKey: changesKey(prefix)) }
    }

    /// Adds or removes one item and dates the change. Setting an item to
    /// what it already is changes nothing, so its date stays.
    static func set(_ id: String, present: Bool, prefix: String, now: Date = Date(), defaults: UserDefaults = .standard) {
        lock.lock(); defer { lock.unlock() }
        var (ids, document) = load(prefix, defaults)
        guard ids.contains(id) != present else { return }
        let time = max(ProviderWatchlistPolicy.milliseconds(now), abs(document[id] ?? 0) + 1)
        if present { ids.append(id) } else { ids.removeAll { $0 == id } }
        document[id] = present ? time : -time
        save(prefix, ids: ids, document: ProviderWatchlistPolicy.pruned(document, now: now), defaults)
    }

    /// The dated changes to send to the vault, or nil when there has never
    /// been a watchlist here.
    static func document(prefix: String, now: Date = Date(), defaults: UserDefaults = .standard) -> ProviderWatchlistDocument? {
        lock.lock(); defer { lock.unlock() }
        guard defaults.object(forKey: listKey(prefix)) != nil || defaults.object(forKey: changesKey(prefix)) != nil else { return nil }
        return ProviderWatchlistPolicy.pruned(load(prefix, defaults).document, now: now)
    }

    /// Merges changes from the vault into this device's list. Returns the
    /// merged document and whether the list or its order changed.
    static func apply(_ remote: ProviderWatchlistDocument, prefix: String, now: Date = Date(),
                      defaults: UserDefaults = .standard) -> (document: ProviderWatchlistDocument, listChanged: Bool) {
        lock.lock(); defer { lock.unlock() }
        let (ids, local) = load(prefix, defaults)
        let merged = ProviderWatchlistPolicy.pruned(ProviderWatchlistPolicy.merge(local, remote), now: now)
        let mergedIDs = ProviderWatchlistPolicy.ids(previous: ids, document: merged)
        save(prefix, ids: mergedIDs, document: merged, defaults)
        // A title added again elsewhere moves up the page, so that reloads it too.
        let dates = { (document: ProviderWatchlistDocument) in document.filter { $0.value > ProviderWatchlistPolicy.undated } }
        return (merged, mergedIDs != ids || dates(merged) != dates(local))
    }

    /// Whether this device holds anything for the watchlist.
    static func exists(prefix: String, defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: listKey(prefix)) != nil || defaults.object(forKey: changesKey(prefix)) != nil
    }

    static func remove(prefix: String, defaults: UserDefaults = .standard) {
        lock.lock(); defer { lock.unlock() }
        defaults.removeObject(forKey: listKey(prefix))
        defaults.removeObject(forKey: changesKey(prefix))
    }
}
