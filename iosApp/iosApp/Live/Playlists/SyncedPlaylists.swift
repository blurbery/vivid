import CryptoKit
import Foundation

/// One server and profile's playlists and favourites as the person's devices
/// share them. Everything carries the time it was last changed, so two copies
/// merge part by part: the later change to each wins, playlists added on two
/// devices are both kept, and a removal is remembered.
///
/// It holds logins. It only ever goes into the encrypted part of an iCloud
/// record, and each device keeps the passwords in it in its own Keychain.
struct SyncedPlaylists: Equatable, Sendable {
    /// Something chosen, and when. Nil once it's taken away.
    struct Dated<Value: Codable & Equatable & Sendable>: Equatable, Sendable {
        var value: Value?
        /// In milliseconds since 1970.
        var at: Int64
    }

    struct Login: Codable, Equatable, Sendable {
        var server: String
        var username: String
        var password: String

        /// The same account, whatever its password.
        fileprivate var account: String { server + "\u{0}" + username }
    }

    struct Playlist: Equatable, Sendable {
        /// Nil once it's removed.
        var login: Dated<Login>?
        var name: Dated<String>?
        var sort: Dated<String>?
        /// Hours between refreshes.
        var interval: Dated<Int>?
        /// The external guide's address.
        var guide: Dated<String>?
        /// When it was last removed. It stays if the playlist is added again,
        /// so a device that was away can't bring back what went with it.
        var removedAt: Int64?
        /// What's hidden and renamed, and in what order. It isn't written with
        /// the rest: see `SyncedSidebars` and `SyncedNames`.
        var sidebar: LiveSidebarChoices?
        /// Each copy's `sidebar` by its account, only while two are merged:
        /// what's hidden goes by an account's own numbers, which mean other
        /// things on another.
        /// It isn't private, as an older Xcode would then keep making a playlist to
        /// this file.
        var sidebars: [String: LiveSidebarChoices] = [:]
        /// How it records on its own server, by the account it was connected
        /// on. Nor is it written with the rest: see `SyncedRecordings`.
        var recordings: [UInt32: SyncedRecordings.Dated] = [:]

        /// Another account's may be another server's.
        fileprivate mutating func chooseRecording() {
            let account = login?.value.map { SyncedPlaylists.account(server: $0.server, username: $0.username) }
            recordings = recordings.filter { $0.key == account }
        }

        fileprivate mutating func setSidebarApart() {
            sidebars = sidebar.map { [login?.value?.account ?? "": $0] } ?? [:]
            sidebar = nil
        }

        /// The one for the account it has in the end. A copy that couldn't say
        /// which was its own is for that one.
        fileprivate mutating func chooseSidebar() {
            let own = login?.value.flatMap { sidebars[$0.account] }, unsaid = sidebars[""]
            sidebar = own.flatMap { own in unsaid.map { LiveSidebarChoices.merged(own, $0) } } ?? own ?? unsaid
            sidebars = [:]
        }

        var isHere: Bool { login?.value != nil }
    }

    /// Which one it is, and when it was last removed by itself, so an old copy
    /// of it can't bring back what went before they were joined.
    struct Joined: Codable, Equatable, Sendable {
        var into: String
        var removedAt: Int64?

        fileprivate static func merged(_ lhs: Self, _ rhs: Self) -> Self {
            Self(into: min(lhs.into, rhs.into), removedAt: [lhs.removedAt, rhs.removedAt].compactMap { $0 }.max())
        }
    }

    struct Favourite: Codable, Equatable, Sendable {
        /// A playlist channel's name, to show until its list is read.
        var name: String?
        /// In milliseconds since 1970, or nil when that isn't known.
        var addedAt: Int64?
    }

    /// The time given to what a device had from before changes were dated. Any
    /// dated change beats it.
    static let undated: Int64 = 1
    /// 1 January 2200. A later time is damage, and could never be beaten.
    static let latest: Int64 = 7_258_118_400_000
    /// How long a removal is remembered.
    static let removalLifetime: Int64 = 365 * 24 * 3600 * 1000

    var playlists: [String: Playlist] = [:]
    /// By channel ID, with the playlist's shared ID in it.
    var favourites: [String: Dated<Favourite>] = [:]
    /// The viewer's own order. A favourite added elsewhere while it was being
    /// changed follows the rest.
    var order: Dated<[String]>?
    var favouriteSort: Dated<String>?
    /// Playlists that turned out to be another one.
    var joined: [String: Joined] = [:]
    /// When the profile was last removed.
    var resetAt: Int64?
    /// The saved profiles these belong to, by identity.
    var owners: Set<String> = []
    /// The playlists' own order, by shared ID. Nil until one is moved. It's
    /// written with the sidebar's choices.
    var playlistOrder: Dated<[String]>?
    /// The viewer's own groups, and their order. Nil until one is moved. They
    /// aren't written with the rest: see `SyncedGroups`.
    var groups: [String: Group] = [:]
    var groupOrder: Dated<[String]>?

    /// The same on every device that adds the same account, so adding it on
    /// two gives one playlist.
    static func sharedID(server: URL, username: String) -> String {
        SHA256.hash(data: Data((server.absoluteString + "\u{0}" + username).utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    static func milliseconds(_ date: Date) -> Int64 { max(undated + 1, Int64((date.timeIntervalSince1970 * 1000).rounded(.down))) }

    /// Nothing in it that another device needs.
    var isEmpty: Bool {
        playlists.isEmpty && favourites.isEmpty && groups.isEmpty && order == nil && favouriteSort == nil && resetAt == nil
    }

    /// The favourites in the viewer's order.
    var orderedFavourites: [(id: String, favourite: Favourite, at: Int64)] {
        var seen = Set<String>()
        let placed = (order?.value ?? []).filter { favourites[$0]?.value != nil && seen.insert($0).inserted }
        let others = favourites.filter { $0.value.value != nil && !seen.contains($0.key) }
            .sorted { ($0.value.at, $0.key) < ($1.value.at, $1.key) }.map(\.key)
        return (placed + others).compactMap { id in
            favourites[id].flatMap { entry in entry.value.map { (id, $0, entry.at) } }
        }
    }

    // MARK: Merging

    /// Both copies' changes. The same two merge the same way in either order,
    /// and again and again.
    static func merged(_ lhs: Self, _ rhs: Self, now: Date) -> Self {
        var result = lhs, rhs = rhs
        for id in lhs.playlists.keys { result.playlists[id]?.setSidebarApart() }
        for id in rhs.playlists.keys { rhs.playlists[id]?.setSidebarApart() }
        for (id, playlist) in rhs.playlists { result.playlists[id] = result.playlists[id].map { merged($0, playlist) } ?? playlist }
        for (id, favourite) in rhs.favourites { result.favourites[id] = later(result.favourites[id], favourite) }
        for (id, group) in rhs.groups { result.groups[id] = result.groups[id].map { merged($0, group) } ?? group }
        result.groupOrder = later(lhs.groupOrder, rhs.groupOrder)
        result.favouriteSort = later(lhs.favouriteSort, rhs.favouriteSort)
        result.joined.merge(rhs.joined, uniquingKeysWith: Joined.merged)
        result.resetAt = [lhs.resetAt, rhs.resetAt].compactMap { $0 }.max()
        result.owners.formUnion(rhs.owners)
        result = result.settled(now: now)
        // Compared once both name the same playlists the same.
        result.order = later(result.moved(lhs.order), result.moved(rhs.order))
        if let at = result.order?.at, at <= result.resetAt ?? 0 { result.order = nil }
        result.playlistOrder = later(result.movedPlaylists(lhs.playlistOrder), result.movedPlaylists(rhs.playlistOrder))
        if let at = result.playlistOrder?.at, at <= result.resetAt ?? 0 { result.playlistOrder = nil }
        // One that was removed has no place to come back to.
        if let order = result.playlistOrder {
            result.playlistOrder?.value = order.value?.filter { result.playlists[$0]?.isHere == true }
        }
        return result
    }

    static func merged(_ lhs: Playlist, _ rhs: Playlist) -> Playlist {
        Playlist(login: later(lhs.login, rhs.login), name: later(lhs.name, rhs.name), sort: later(lhs.sort, rhs.sort),
                 interval: later(lhs.interval, rhs.interval), guide: later(lhs.guide, rhs.guide),
                 removedAt: [lhs.removedAt, rhs.removedAt].compactMap { $0 }.max(),
                 sidebar: lhs.sidebar.flatMap { left in rhs.sidebar.map { LiveSidebarChoices.merged(left, $0) } } ?? lhs.sidebar ?? rhs.sidebar,
                 sidebars: lhs.sidebars.merging(rhs.sidebars, uniquingKeysWith: LiveSidebarChoices.merged),
                 recordings: SyncedRecordings.merged(lhs.recordings, rhs.recordings))
    }

    /// The later change. Something taken away wins a tie, and between two that
    /// were changed at the same moment either will do, as long as every device
    /// takes the same one.
    static func later<Value>(_ lhs: Dated<Value>?, _ rhs: Dated<Value>?) -> Dated<Value>? {
        guard let lhs, let rhs else { return lhs ?? rhs }
        // Most of what two devices have is the same.
        guard lhs != rhs else { return lhs }
        if lhs.at != rhs.at { return lhs.at > rhs.at ? lhs : rhs }
        guard let left = lhs.value, let right = rhs.value else { return lhs.value == nil ? lhs : rhs }
        return text(left) >= text(right) ? lhs : rhs
    }

    private static func text(_ value: some Encodable) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode([value])).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    /// With duplicates joined, and without what removals took.
    private func settled(now: Date) -> Self {
        var result = self
        result.followJoined()
        result.drop(now: now)
        // Two with one account: added on two devices, or signed in to the
        // same one since.
        let accounts = Dictionary(grouping: result.playlists.filter { $0.value.isHere }.keys) { result.playlists[$0]?.login?.value?.account ?? "" }
        for ids in accounts.values where ids.count > 1 {
            guard let kept = ids.min() else { continue }
            for id in ids where id != kept { result.joined[id] = Joined(into: kept, removedAt: result.playlists[id]?.removedAt) }
        }
        result.followJoined()
        result.drop(now: now)
        for id in result.playlists.keys {
            result.playlists[id]?.chooseSidebar()
            result.playlists[id]?.chooseRecording()
            if result.playlists[id]?.sidebar?.isEmpty == true { result.playlists[id]?.sidebar = nil }
        }
        // Once two of the same are one, or what both have is counted twice.
        result.trimSidebars()
        return result
    }

    /// Where something kept under a joined playlist's ID belongs.
    func home(of id: String) -> String {
        var id = id, steps = 0
        while let next = joined[id]?.into, next != id, steps < 32 {
            id = next
            steps += 1
        }
        return id
    }

    func home(ofFavourite id: String) -> String {
        guard let (playlist, stream) = LiveBroadcast.parts(of: id) else { return id }
        return LiveBroadcast.prefix + home(of: playlist) + "." + String(stream)
    }

    private mutating func followJoined() {
        guard !joined.isEmpty else { return }
        for id in playlists.keys.sorted() where home(of: id) != id {
            guard var other = playlists.removeValue(forKey: id) else { continue }
            let known = joined[id]?.removedAt ?? 0, removed = max(known, other.removedAt ?? 0)
            Self.drop(&other, upTo: removed)
            joined[id]?.removedAt = removed == 0 ? nil : removed
            // Removed since by a device that didn't know they were one, it's
            // gone. Any earlier removal was only ever about itself.
            other.removedAt = !other.isHere && removed > known ? removed : nil
            let home = home(of: id)
            playlists[home] = Self.merged(playlists[home] ?? Playlist(), other)
        }
        for id in favourites.keys.sorted() where home(ofFavourite: id) != id {
            guard let other = favourites.removeValue(forKey: id) else { continue }
            let removed = LiveBroadcast.parts(of: id).flatMap { joined[$0.playlistID]?.removedAt } ?? 0
            guard other.at > removed else { continue }
            let home = home(ofFavourite: id)
            favourites[home] = Self.later(favourites[home], other)
        }
        moveGroupChannels()
    }

    private func moved(_ order: Dated<[String]>?) -> Dated<[String]>? {
        guard let order, let ids = order.value, !joined.isEmpty else { return order }
        var seen = Set<String>()
        return Dated(value: ids.map { home(ofFavourite: $0) }.filter { seen.insert($0).inserted }, at: order.at)
    }

    private func movedPlaylists(_ order: Dated<[String]>?) -> Dated<[String]>? {
        guard let order, let ids = order.value, !joined.isEmpty else { return order }
        var seen = Set<String>()
        return Dated(value: ids.map(home(of:)).filter { seen.insert($0).inserted }, at: order.at)
    }

    private static func drop(_ playlist: inout Playlist, upTo time: Int64) {
        for account in playlist.sidebars.keys { playlist.sidebars[account]?.drop(upTo: time) }
        playlist.recordings = playlist.recordings.filter { $0.value.at > time }
        if let at = playlist.login?.at, at <= time { playlist.login = nil }
        if let at = playlist.name?.at, at <= time { playlist.name = nil }
        if let at = playlist.sort?.at, at <= time { playlist.sort = nil }
        if let at = playlist.interval?.at, at <= time { playlist.interval = nil }
        if let at = playlist.guide?.at, at <= time { playlist.guide = nil }
    }

    private mutating func trimSidebars() {
        var sidebars = playlists.compactMapValues(\.sidebar)
        guard !sidebars.isEmpty else { return }
        LiveSidebarChoices.trim(&sidebars)
        for (id, sidebar) in sidebars { playlists[id]?.sidebar = sidebar }
    }

    private mutating func drop(now: Date) {
        let oldest = Self.milliseconds(now) - Self.removalLifetime, reset = resetAt ?? 0
        for (id, playlist) in playlists {
            var playlist = playlist
            Self.drop(&playlist, upTo: max(reset, playlist.removedAt ?? 0))
            if let removedAt = playlist.removedAt, removedAt <= max(reset, playlist.isHere ? 0 : oldest) { playlist.removedAt = nil }
            // A removed one is only when it went.
            if !playlist.isHere, playlist.removedAt != nil { playlist = Playlist(removedAt: playlist.removedAt) }
            // What was hidden on one that isn't here says nothing.
            if !playlist.isHere { (playlist.sidebars, playlist.recordings) = ([:], [:]) }
            playlist.recordings = playlist.recordings.filter { $0.value.value?.login != nil || $0.value.at > oldest }
            for account in playlist.sidebars.keys { playlist.sidebars[account]?.forget(upTo: oldest) }
            playlist.sidebars = playlist.sidebars.filter { !$0.value.isEmpty }
            playlists[id] = playlist == Playlist() ? nil : playlist
        }
        favourites = favourites.filter { id, favourite in
            let playlist = LiveBroadcast.parts(of: id).flatMap { playlists[$0.playlistID] }, removed = playlist?.removedAt ?? 0
            // One marked by a device that hadn't heard goes with its playlist.
            if removed > 0, playlist?.isHere == false { return false }
            return favourite.at > max(reset, removed) && (favourite.value != nil || favourite.at > oldest)
        }
        if let at = favouriteSort?.at, at <= reset { favouriteSort = nil }
        dropGroups(oldest: oldest, reset: reset)
        for (id, other) in joined where other.removedAt ?? .max <= reset { joined[id]?.removedAt = nil }
    }
}

/// Printed or logged by mistake, it says nothing.
extension SyncedPlaylists: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String { "SyncedPlaylists" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: []) }
}

extension SyncedPlaylists.Login: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String { "Login" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: []) }
}

extension SyncedPlaylists.Playlist: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String { "Playlist" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: []) }
}

// MARK: Encoding

/// Written as `[time, value]`, or `[time]` once it's taken away.
extension SyncedPlaylists.Dated: Codable {
    init(from decoder: Decoder) throws {
        var values = try decoder.unkeyedContainer()
        at = try values.decode(Int64.self)
        value = values.isAtEnd ? nil : try values.decode(Value.self)
        guard (1...SyncedPlaylists.latest).contains(at) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not a time"))
        }
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.unkeyedContainer()
        try values.encode(at)
        if let value { try values.encode(value) }
    }
}

extension SyncedPlaylists.Playlist: Codable {
    private enum CodingKeys: String, CodingKey {
        case login = "a", name = "n", sort = "s", interval = "i", guide = "g", removedAt = "r"
    }
}

extension SyncedPlaylists: Codable {
    private static let format = 1

    private enum CodingKeys: String, CodingKey {
        case format = "v", playlists = "p", favourites = "f", order = "o", favouriteSort = "s", joined = "j", resetAt = "r", owners = "w"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        guard try values.decode(Int.self, forKey: .format) == Self.format else {
            throw DecodingError.dataCorruptedError(forKey: .format, in: values, debugDescription: "Another version's playlists")
        }
        playlists = try values.decodeIfPresent([String: Playlist].self, forKey: .playlists) ?? [:]
        favourites = try values.decodeIfPresent([String: Dated<Favourite>].self, forKey: .favourites) ?? [:]
        order = try values.decodeIfPresent(Dated<[String]>.self, forKey: .order)
        favouriteSort = try values.decodeIfPresent(Dated<String>.self, forKey: .favouriteSort)
        joined = try values.decodeIfPresent([String: Joined].self, forKey: .joined) ?? [:]
        resetAt = try values.decodeIfPresent(Int64.self, forKey: .resetAt)
        owners = Set(try values.decodeIfPresent([String].self, forKey: .owners) ?? [])
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(Self.format, forKey: .format)
        if !playlists.isEmpty { try values.encode(playlists, forKey: .playlists) }
        if !favourites.isEmpty { try values.encode(favourites, forKey: .favourites) }
        try values.encodeIfPresent(order, forKey: .order)
        try values.encodeIfPresent(favouriteSort, forKey: .favouriteSort)
        if !joined.isEmpty { try values.encode(joined, forKey: .joined) }
        try values.encodeIfPresent(resetAt, forKey: .resetAt)
        if !owners.isEmpty { try values.encode(owners.sorted(), forKey: .owners) }
    }
}

/// What's hidden on a server and profile's playlists, and their order, in an
/// entry of its own beside theirs.
///
/// Vivid 1.50 and earlier drop whatever they don't know from a playlist when
/// they save it, and read any entry marked `SyncedPlaylists`' format as
/// playlists. They keep one marked otherwise exactly as it came. The same goes
/// for this version and the next: anything added here needs another format.
struct SyncedSidebars: Equatable, Sendable {
    /// By the playlist's shared ID.
    var playlists: [String: LiveSidebarChoices] = [:]
    /// Which account each was chosen on. Vivid 1.50 and earlier can sign a
    /// playlist in to another and leave these as they were.
    var accounts: [String: UInt32] = [:]
    var order: SyncedPlaylists.Dated<[String]>?
}

extension SyncedSidebars: Codable {
    private static let format = 2, kind = "sidebar"

    private enum CodingKeys: String, CodingKey { case format = "v", kind = "k", playlists = "p", accounts = "a", order = "o" }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        guard try values.decode(Int.self, forKey: .format) == Self.format, try values.decode(String.self, forKey: .kind) == Self.kind else {
            throw DecodingError.dataCorruptedError(forKey: .format, in: values, debugDescription: "Another version's sidebar")
        }
        playlists = try values.decodeIfPresent([String: LiveSidebarChoices].self, forKey: .playlists) ?? [:]
        accounts = try values.decodeIfPresent([String: UInt32].self, forKey: .accounts) ?? [:]
        order = try values.decodeIfPresent(SyncedPlaylists.Dated<[String]>.self, forKey: .order)
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(Self.format, forKey: .format)
        try values.encode(Self.kind, forKey: .kind)
        if !playlists.isEmpty { try values.encode(playlists, forKey: .playlists) }
        if !accounts.isEmpty { try values.encode(accounts, forKey: .accounts) }
        try values.encodeIfPresent(order, forKey: .order)
    }
}

/// The viewer's own names for the categories and channels on a server and
/// profile's playlists, in another entry of their own.
///
/// Vivid 1.51 would drop them from `SyncedSidebars` as it saved a change of its
/// own. It keeps an entry of any other format exactly as it came, as 1.50 does,
/// and never looks in it.
struct SyncedNames: Equatable, Sendable {
    /// By the playlist's shared ID, with nothing in them but names.
    var playlists: [String: LiveSidebarChoices] = [:]
    /// Which account each was chosen on, as `SyncedSidebars` has it.
    var accounts: [String: UInt32] = [:]
}

extension SyncedNames: Codable {
    private static let format = 3, kind = "names"

    private enum CodingKeys: String, CodingKey { case format = "v", kind = "k", playlists = "p", accounts = "a" }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        guard try values.decode(Int.self, forKey: .format) == Self.format, try values.decode(String.self, forKey: .kind) == Self.kind else {
            throw DecodingError.dataCorruptedError(forKey: .format, in: values, debugDescription: "Another version's names")
        }
        playlists = (try values.decodeIfPresent([String: LiveSidebarChoices].self, forKey: .playlists) ?? [:]).mapValues(\.names)
        accounts = try values.decodeIfPresent([String: UInt32].self, forKey: .accounts) ?? [:]
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(Self.format, forKey: .format)
        try values.encode(Self.kind, forKey: .kind)
        if !playlists.isEmpty { try values.encode(playlists, forKey: .playlists) }
        if !accounts.isEmpty { try values.encode(accounts, forKey: .accounts) }
    }
}

extension SyncedPlaylists {
    /// Puts the sidebar's choices with their playlists, so they're merged,
    /// joined and removed with them. A playlist that isn't here has none.
    mutating func join(_ sidebars: SyncedSidebars) {
        for (id, choices) in sidebars.playlists where playlists[home(of: id)] != nil {
            // Chosen on another account, whose numbers mean other things.
            if let chosenOn = sidebars.accounts[id], let account = account(of: id) ?? account(of: home(of: id)), account != chosenOn { continue }
            playlists[id, default: Playlist()].sidebar = choices
        }
        playlistOrder = sidebars.order
    }

    /// Puts the names with them, after the rest.
    mutating func join(_ names: SyncedNames) {
        for (id, choices) in names.playlists where playlists[home(of: id)] != nil {
            if let chosenOn = names.accounts[id], let account = account(of: id) ?? account(of: home(of: id)), account != chosenOn { continue }
            let sidebar = playlists[id]?.sidebar
            playlists[id, default: Playlist()].sidebar = sidebar.map { LiveSidebarChoices.merged($0, choices) } ?? choices
        }
    }

    private func account(of id: String) -> UInt32? { playlists[id]?.login?.value.map { LiveSidebarChoices.hash(of: $0.account) } }

    /// Takes the names out again, to be written apart. Call before
    /// `splitSidebars`. Nil when there are none.
    mutating func splitNames() -> SyncedNames? {
        var all = SyncedNames()
        for (id, playlist) in playlists {
            guard let choices = playlist.sidebar else { continue }
            let names = choices.names
            guard !names.isEmpty else { continue }
            all.playlists[id] = names
            all.accounts[id] = account(of: id)
            playlists[id]?.sidebar = choices.withoutNames
        }
        return all == SyncedNames() ? nil : all
    }

    /// Takes them out again, to be written apart. Nil when there are none.
    mutating func splitSidebars() -> SyncedSidebars? {
        var sidebars = SyncedSidebars(order: playlists.values.contains(where: \.isHere) ? playlistOrder : nil)
        playlistOrder = nil
        for (id, playlist) in playlists {
            guard let choices = playlist.sidebar else { continue }
            if !choices.isEmpty {
                sidebars.playlists[id] = choices
                sidebars.accounts[id] = account(of: id)
            }
            var playlist = playlist
            playlist.sidebar = nil
            playlists[id] = playlist == Playlist() ? nil : playlist
        }
        return sidebars == SyncedSidebars() ? nil : sidebars
    }
}

/// Every profile's playlists, as the record in iCloud holds them. What a later
/// version wrote is kept as it came.
struct LivePlaylistsRecord: Codable, Equatable, Sendable {
    enum Entry: Equatable, Sendable {
        case playlists(SyncedPlaylists)
        /// Under the playlists' name and `sidebarSuffix`.
        case sidebars(SyncedSidebars)
        /// Under the playlists' name and `namesSuffix`.
        case names(SyncedNames)
        /// Under the playlists' name and `groupsSuffix`.
        case groups(SyncedGroups)
        /// Under the playlists' name and `recordingSuffix`.
        case recordings(SyncedRecordings)
        case unknown(SettingJSONValue)

        /// What stays behind when there isn't room for everything.
        fileprivate var isChoices: Bool {
            switch self {
            case .sidebars, .names, .groups: true
            // As small as a login, and one that's been taken away has to get
            // there.
            case .playlists, .recordings, .unknown: false
            }
        }
    }

    /// Apart from the saved profiles' records and the playback choices'.
    static let recordName = "live-playlists-v1"
    /// iCloud refuses a record over 1 MB. That's thousands of favourites.
    static let sizeLimit = 700 * 1024
    static let sidebarSuffix = ".sidebar", namesSuffix = ".names", groupsSuffix = ".groups", recordingSuffix = ".recording"
    /// Room the sidebars always leave, out of `limit`. Vivid 1.50 and earlier
    /// can't take them out to make some, and would stop sending favourites
    /// and logins.
    private static func room(in limit: Int) -> Int { limit * 2 / 7 }
    private static let format = 1

    var entries: [String: Entry] = [:]
    /// Saved profiles that were removed, by identity, and when.
    var removals: [String: Int64] = [:]

    static func name(server: String, profile: String) -> String { VividCloudAccountIdentity.key(serverID: server, userID: profile) }

    /// Nil when there are none, or when only a later version can read them.
    func playlists(_ name: String) -> SyncedPlaylists? {
        guard case .playlists(var playlists)? = entries[name] else { return nil }
        if case .sidebars(let sidebars)? = entries[name + Self.sidebarSuffix] { playlists.join(sidebars) }
        if case .names(let names)? = entries[name + Self.namesSuffix] { playlists.join(names) }
        if case .groups(let groups)? = entries[name + Self.groupsSuffix] { playlists.join(groups) }
        if case .recordings(let recordings)? = entries[name + Self.recordingSuffix] { playlists.join(recordings) }
        return playlists
    }

    /// An entry of choices that only a later version can read stays as it is.
    mutating func set(_ playlists: SyncedPlaylists, for name: String) {
        var playlists = playlists
        let names = playlists.splitNames(), sidebars = playlists.splitSidebars(), groups = playlists.splitGroups(), recordings = playlists.splitRecordings()
        entries[name] = .playlists(playlists)
        switch entries[name + Self.sidebarSuffix] {
        case nil, .sidebars?: entries[name + Self.sidebarSuffix] = sidebars.map(Entry.sidebars)
        case .playlists?, .names?, .groups?, .recordings?, .unknown?: break
        }
        switch entries[name + Self.namesSuffix] {
        case nil, .names?: entries[name + Self.namesSuffix] = names.map(Entry.names)
        case .playlists?, .sidebars?, .groups?, .recordings?, .unknown?: break
        }
        switch entries[name + Self.groupsSuffix] {
        case nil, .groups?: entries[name + Self.groupsSuffix] = groups.map(Entry.groups)
        case .playlists?, .sidebars?, .names?, .recordings?, .unknown?: break
        }
        switch entries[name + Self.recordingSuffix] {
        case nil, .recordings?: entries[name + Self.recordingSuffix] = recordings.map(Entry.recordings)
        case .playlists?, .sidebars?, .names?, .groups?, .unknown?: break
        }
    }

    /// False for an entry this version has to leave alone.
    func isReadable(_ name: String) -> Bool {
        switch entries[name] {
        case nil, .playlists?: true
        case .sidebars?, .names?, .groups?, .recordings?, .unknown?: false
        }
    }

    /// Clears choices and keys whose playlist or profile an earlier version removed,
    /// as it leaves these behind.
    private mutating func clearSidebars() {
        for (name, entry) in entries {
            if case .names(var names) = entry, name.hasSuffix(Self.namesSuffix) {
                switch entries[String(name.dropLast(Self.namesSuffix.count))] {
                case nil: entries[name] = nil
                case .playlists(let playlists)?:
                    names.playlists = names.playlists.filter { playlists.playlists[playlists.home(of: $0.key)]?.isHere == true }
                    names.accounts = names.accounts.filter { names.playlists[$0.key] != nil }
                    entries[name] = names == SyncedNames() ? nil : .names(names)
                case .sidebars?, .names?, .groups?, .recordings?, .unknown?: break
                }
                continue
            }
            if case .recordings(var recordings) = entry, name.hasSuffix(Self.recordingSuffix) {
                switch entries[String(name.dropLast(Self.recordingSuffix.count))] {
                case nil: entries[name] = nil
                case .playlists(let playlists)?:
                    recordings.playlists = recordings.playlists.filter { playlists.playlists[playlists.home(of: $0.key)]?.isHere == true }
                    entries[name] = recordings == SyncedRecordings() ? nil : .recordings(recordings)
                case .sidebars?, .names?, .groups?, .recordings?, .unknown?: break
                }
                continue
            }
            if case .groups = entry, name.hasSuffix(Self.groupsSuffix) {
                // A group can have Vivid's own channels, so it goes with the
                // profile and not with a playlist.
                if entries[String(name.dropLast(Self.groupsSuffix.count))] == nil { entries[name] = nil }
                continue
            }
            guard case .sidebars(var sidebars) = entry, name.hasSuffix(Self.sidebarSuffix) else { continue }
            switch entries[String(name.dropLast(Self.sidebarSuffix.count))] {
            case nil: entries[name] = nil
            case .playlists(let playlists)?:
                sidebars.playlists = sidebars.playlists.filter { playlists.playlists[playlists.home(of: $0.key)]?.isHere == true }
                sidebars.accounts = sidebars.accounts.filter { sidebars.playlists[$0.key] != nil }
                if !playlists.playlists.values.contains(where: \.isHere) { sidebars.order = nil }
                entries[name] = sidebars == SyncedSidebars() ? nil : .sidebars(sidebars)
            case .sidebars?, .names?, .groups?, .recordings?, .unknown?: break
            }
        }
    }

    /// What to send: this record, or as much of it as iCloud has room for.
    /// Changes to the sidebars and the viewer's names are the first to stay
    /// behind, and then all of both, so they never hold up a login or a
    /// favourite. Nil when it's too large even without them.
    func fitted(after before: Self, limit: Int = sizeLimit) throws -> (record: Self, data: Data)? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var record = self
        for attempt in 0..<3 {
            if attempt > 0 {
                record.entries = entries.reduce(into: [:]) { kept, entry in
                    guard entry.value.isChoices else { return kept[entry.key] = entry.value }
                    if attempt == 1, let old = before.entries[entry.key], old.isChoices { kept[entry.key] = old }
                }
            }
            let data = try encoder.encode(record)
            let hasSidebars = record.entries.values.contains(where: \.isChoices)
            if data.count <= (hasSidebars ? limit - Self.room(in: limit) : limit) { return (record, data) }
        }
        return nil
    }

    /// Clears what removed profiles left, once every saved profile that shares
    /// it has gone. `current` are the ones on this device now, whose earlier
    /// removal is over.
    mutating func apply(_ deletions: [String: Date], current: Set<String>, now: Date) {
        for (identity, date) in deletions { removals[identity] = max(removals[identity] ?? 0, SyncedPlaylists.milliseconds(date)) }
        let oldest = SyncedPlaylists.milliseconds(now) - SyncedPlaylists.removalLifetime
        // One that shares playlists still here is needed until the last of the
        // profiles sharing them goes, however long that is, or their logins
        // would stay in iCloud for good.
        let needed = entries.values.reduce(into: Set<String>()) { needed, entry in
            if case .playlists(let playlists) = entry, !playlists.playlists.isEmpty || !playlists.favourites.isEmpty { needed.formUnion(playlists.owners) }
        }
        removals = removals.filter { ($0.value > oldest || needed.contains($0.key)) && (deletions[$0.key] != nil || !current.contains($0.key)) }
        for name in entries.keys {
            guard let playlists = playlists(name), !playlists.owners.isEmpty else { continue }
            let dates = playlists.owners.compactMap { removals[$0] }
            guard dates.count == playlists.owners.count, let last = dates.max() else { continue }
            set(.merged(playlists, SyncedPlaylists(resetAt: last), now: now), for: name)
        }
        clearSidebars()
    }

    // MARK: Encoding

    private enum CodingKeys: String, CodingKey { case format = "v", entries = "p", removals = "d" }

    init(entries: [String: Entry] = [:]) { self.entries = entries }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        guard try values.decode(Int.self, forKey: .format) == Self.format else {
            throw DecodingError.dataCorruptedError(forKey: .format, in: values, debugDescription: "Another version's record")
        }
        entries = try values.decode([String: Entry].self, forKey: .entries)
        removals = try values.decodeIfPresent([String: Int64].self, forKey: .removals) ?? [:]
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(Self.format, forKey: .format)
        try values.encode(entries, forKey: .entries)
        if !removals.isEmpty { try values.encode(removals, forKey: .removals) }
    }
}

extension LivePlaylistsRecord.Entry: Codable {
    init(from decoder: Decoder) throws {
        if let playlists = try? SyncedPlaylists(from: decoder) {
            self = .playlists(playlists)
        } else if let sidebars = try? SyncedSidebars(from: decoder) {
            self = .sidebars(sidebars)
        } else if let names = try? SyncedNames(from: decoder) {
            self = .names(names)
        } else if let groups = try? SyncedGroups(from: decoder) {
            self = .groups(groups)
        } else if let recordings = try? SyncedRecordings(from: decoder) {
            self = .recordings(recordings)
        } else {
            self = .unknown(try SettingJSONValue(from: decoder))
        }
    }

    func encode(to encoder: Encoder) throws {
        switch self {
        case .playlists(let playlists): try playlists.encode(to: encoder)
        case .sidebars(let sidebars): try sidebars.encode(to: encoder)
        case .names(let names): try names.encode(to: encoder)
        case .groups(let groups): try groups.encode(to: encoder)
        case .recordings(let recordings): try recordings.encode(to: encoder)
        case .unknown(let value): try value.encode(to: encoder)
        }
    }
}
