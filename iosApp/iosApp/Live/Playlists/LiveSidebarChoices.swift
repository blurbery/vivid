import Foundation

/// What the viewer has hidden, pinned and renamed on one playlist, and the
/// order they put its categories in.
///
/// It's the same on the device and in iCloud, as it goes by the service's own
/// IDs. Everything carries the time it was chosen, so two copies merge like
/// the rest of `SyncedPlaylists`: the later choice wins.
///
/// Reading one never fails, as it's inside the document that has the
/// playlists: whatever can't be read is left out.
struct LiveSidebarChoices: Equatable, Sendable {
    typealias Dated = SyncedPlaylists.Dated

    /// One category's own choice, whatever was chosen for all of them.
    struct Category: Equatable, Sendable {
        var isHidden: Bool
        /// `hash(of:)` its name when it was chosen, for when the playlist is
        /// signed in to another account.
        var name: UInt32
    }

    struct Order: Equatable, Sendable {
        var ids: [String] = []
        /// `hash(of:)` each one's name.
        var names: [UInt32] = []
    }

    /// The viewer's own name for a category or a channel. It's only ever for
    /// showing: the playlist's own is how anything is known to be the same.
    struct Name: Equatable, Sendable {
        var text: String
        /// `hash(of:)` what the playlist called it when this was typed, for
        /// when the playlist is signed in to another account. A channel's is
        /// without the event in its name, which is gone tomorrow.
        var own: UInt32

        /// In characters, and in bytes, as one character can take many.
        static let longest = 60, mostBytes = 240

        /// What was typed or pasted, on one line with single spaces. Empty
        /// when there's nothing in it to read.
        static func tidied(_ typed: String) -> String {
            let words = typed.split { $0.isWhitespace || $0.isNewline }.map { word in
                String(String.UnicodeScalarView(word.unicodeScalars.filter { $0.properties.generalCategory != .control }))
            }.filter { !$0.isEmpty }
            var text = String(words.joined(separator: " ").prefix(longest))
            while text.utf8.count > mostBytes { text.removeLast() }
            guard text.unicodeScalars.contains(where: { !$0.properties.isDefaultIgnorableCodePoint && !$0.properties.isWhitespace }) else { return "" }
            return text.trimmingCharacters(in: .whitespaces)
        }
    }

    /// Hidden channels, over every playlist of a server and profile. Each is
    /// some 30 bytes, in a record and in settings that both have a limit.
    static let channelLimit = 1_000
    /// The same for the categories chosen one by one.
    static let categoryLimit = 1_000
    /// How many an order remembers. Any after those follow in the playlist's
    /// order.
    static let orderLimit = 2_000
    /// Pinned categories, over every playlist of a server and profile.
    static let pinLimit = 100
    /// The viewer's names, of each kind, over every playlist of a server and
    /// profile.
    static let nameLimit = 500
    static let nameBytes = 48 * 1024
    /// The last place a pin can have.
    static let lastPlace = 1_000_000
    /// A service can use IDs of any length, so what they take up has a limit
    /// as well: Apple TV ends an app whose settings pass 1 MB.
    static let categoryBytes = 64 * 1024, orderBytes = 96 * 1024, pinBytes = 16 * 1024

    /// Hide All or Show All, for every category there is and any the service
    /// adds. A category chosen by itself since goes its own way.
    var all: Dated<Bool>?
    /// By the service's ID. One without a value follows the rest.
    var categories: [String: Dated<Category>] = [:]
    /// The categories that stand under Favourites, whatever their playlist's
    /// list does: by the service's ID, with `hash(of:)` the name. One without
    /// a value was unpinned, and shows in its list whatever was hidden there
    /// before that.
    var pins: [String: Dated<UInt32>] = [:]
    /// Where each comes among every playlist's pins, apart from whether it's
    /// pinned, so moving one on a device never pins another again. Two
    /// devices can give the same place, and then the earlier pin is first.
    var pinPlaces: [String: Dated<Int>] = [:]
    /// When every pin was last taken out at once.
    var pinsClearedAt: Int64?
    /// Hidden channels, by stream, with `hash(of:)` the name. One without a
    /// value is shown again.
    var channels: [Int: Dated<UInt32>] = [:]
    /// When every hidden channel was last shown again at once.
    var channelsShownAt: Int64?
    /// Without a value it was reset.
    var order: Dated<Order>?
    /// The viewer's names, by the service's ID and by stream. One without a
    /// value goes by the playlist's again.
    var categoryNames: [String: Dated<Name>] = [:]
    var channelNames: [Int: Dated<Name>] = [:]
    /// When every name was last taken out at once.
    var namesClearedAt: Int64?

    static func hash(of name: String) -> UInt32 { UInt32(truncatingIfNeeded: LiveHash.mix(LiveHash.of(name))) }

    // MARK: Reading

    var isEmpty: Bool { self == Self() }

    /// Whether categories the service adds later stay hidden.
    var hidesNew: Bool { all?.value == true }

    /// A pinned one never is, whatever was chosen for it or for all of them.
    func isHidden(category id: String) -> Bool {
        let own = categories[id]
        if let pin = pins[id] {
            if pin.value != nil { return false }
            // Taking a pin out shows it, until something else is chosen.
            if pin.at > max(own?.at ?? 0, all?.at ?? 0) { return false }
        }
        return own?.value?.isHidden ?? hidesNew
    }

    func isPinned(_ id: String) -> Bool { pins[id]?.value != nil }

    /// Taking its pin out is all that shows it.
    private func isShownByItsPin(_ id: String) -> Bool {
        pins[id].map { $0.value == nil } == true && !isHidden(category: id) && categories[id]?.value?.isHidden ?? hidesNew
    }

    var hasPins: Bool { pins.values.contains { $0.value != nil } }

    func isHidden(channel stream: Int) -> Bool { channels[stream]?.value != nil }

    var hiddenChannels: Set<Int> { Set(channels.lazy.filter { $0.value.value != nil }.map(\.key)) }

    var hasOrder: Bool { order?.value?.ids.isEmpty == false }

    func name(ofCategory id: String) -> String? { categoryNames[id]?.value?.text }
    func name(ofChannel stream: Int) -> String? { channelNames[stream]?.value?.text }
    var hasNames: Bool { categoryNames.values.contains { $0.value != nil } || channelNames.values.contains { $0.value != nil } }

    /// The names by themselves, and the rest without them: the person's other
    /// devices get them apart. See `SyncedNames`.
    var names: Self { Self(categoryNames: categoryNames, channelNames: channelNames, namesClearedAt: namesClearedAt) }
    var withoutNames: Self {
        var rest = self
        rest.categoryNames = [:]
        rest.channelNames = [:]
        rest.namesClearedAt = nil
        return rest
    }

    /// When the last of them was made.
    var latest: Int64? {
        let own = [all?.at, channelsShownAt, order?.at, pinsClearedAt, namesClearedAt, categoryNames.values.lazy.map(\.at).max(),
                   channelNames.values.lazy.map(\.at).max()].compactMap { $0 }
        return [own.max(), categories.values.lazy.map(\.at).max(), channels.values.lazy.map(\.at).max(), pins.values.lazy.map(\.at).max(),
                pinPlaces.values.lazy.map(\.at).max()].compactMap { $0 }.max()
    }

    // MARK: Choosing

    mutating func set(category id: String, _ name: String, isHidden: Bool, at time: Int64) {
        categories[id] = .init(value: Category(isHidden: isHidden, name: Self.hash(of: name)), at: time)
    }

    mutating func setAll(isHidden: Bool, at time: Int64) {
        all = .init(value: isHidden, at: time)
        categories = [:]
    }

    mutating func pin(_ id: String, _ name: String, place: Int, at time: Int64) {
        pins[id] = .init(value: Self.hash(of: name), at: time)
        pinPlaces[id] = .init(value: place, at: time)
    }

    /// It's back in its playlist's list, and shows there even after Hide All.
    /// `saysShown` is false when there's no room to say so for it by itself,
    /// and then the pin that's out is what shows it.
    mutating func unpin(_ id: String, saysShown: Bool = true, at time: Int64) {
        let name = pins[id]?.value
        pins[id] = .init(value: nil, at: time)
        pinPlaces[id] = nil
        // Said with its name, which a pin that's out doesn't have.
        if saysShown, let name, categories[id]?.value?.isHidden ?? hidesNew { categories[id] = .init(value: Category(isHidden: false, name: name), at: time) }
    }

    mutating func hide(channel stream: Int, _ name: String, at time: Int64) {
        channels[stream] = .init(value: Self.hash(of: name), at: time)
    }

    mutating func show(channel stream: Int, at time: Int64) { channels[stream] = .init(value: nil, at: time) }

    mutating func showAllChannels(at time: Int64) {
        channels = [:]
        channelsShownAt = time
    }

    /// `groups` in their new order. Categories the service has dropped keep
    /// their place behind the one they followed, for when they're back.
    mutating func setOrder(_ groups: [LivePlaylistGroup], at time: Int64) {
        let old = order?.value ?? Order(), listed = Set(groups.map(\.id))
        var first: [(String, UInt32)] = [], behind: [String: [(String, UInt32)]] = [:], last: String?
        for (id, name) in zip(old.ids, old.names) {
            if listed.contains(id) { last = id } else if let last { behind[last, default: []].append((id, name)) } else { first.append((id, name)) }
        }
        let new = (first + groups.flatMap { [($0.id, Self.hash(of: $0.lastingName))] + (behind[$0.id] ?? []) }).prefix(Self.orderLimit)
        order = .init(value: Order(ids: new.map(\.0), names: new.map(\.1)), at: time)
    }

    /// `name` is nil for the playlist's own. That's remembered too, or another
    /// device would bring the old one back.
    mutating func rename(category id: String, _ name: Name?, at time: Int64) {
        guard name != nil || categoryNames[id] != nil else { return }
        categoryNames[id] = .init(value: name, at: time)
    }

    mutating func rename(channel stream: Int, _ name: Name?, at time: Int64) {
        guard name != nil || channelNames[stream] != nil else { return }
        channelNames[stream] = .init(value: name, at: time)
    }

    /// Everything shown under its own name, in the playlist's order, with
    /// nothing pinned.
    mutating func reset(at time: Int64) {
        categoryNames = [:]
        channelNames = [:]
        namesClearedAt = time
        pins = [:]
        pinPlaces = [:]
        pinsClearedAt = time
        setAll(isHidden: false, at: time)
        showAllChannels(at: time)
        order = .init(value: nil, at: time)
    }

    /// The playlist is for another account now, whose IDs can mean other
    /// things. What was chosen stays where the ID still has the same name.
    mutating func check(channels channel: (Int) -> LiveBroadcast?, at time: Int64) {
        for (stream, choice) in channels {
            if let name = choice.value, channel(stream).map({ Self.hash(of: $0.name) }) != name { channels[stream] = .init(value: nil, at: time) }
        }
    }

    /// The same for the viewer's names. `called` is what the playlist calls a
    /// channel without the event in its name, or nil when it isn't there.
    mutating func check(channelNames called: (Int) -> String?, at time: Int64) {
        for (stream, choice) in channelNames {
            if let name = choice.value, called(stream).map(Self.hash) != name.own { channelNames[stream] = .init(value: nil, at: time) }
        }
    }

    /// The same for its categories, once there are any: a service can turn
    /// them away at any moment, which says nothing about them.
    mutating func check(_ groups: [LivePlaylistGroup], at time: Int64) {
        guard !groups.isEmpty else { return }
        let names = Dictionary(groups.map { ($0.id, Self.hash(of: $0.lastingName)) }) { first, _ in first }
        let byPin = pins.keys.filter(isShownByItsPin)
        let hadShown = hasPins || !byPin.isEmpty || categories.values.contains { $0.value?.isHidden == false }
        for id in byPin {
            // Its own hide has the name. Without one nothing says what it was.
            let own = categories[id]?.value
            categories[id] = .init(value: own.flatMap { names[id] == $0.name ? Category(isHidden: false, name: $0.name) : nil }, at: time)
        }
        for (id, pin) in pins {
            guard let name = pin.value, names[id] != name else { continue }
            pins[id] = .init(value: nil, at: time)
            pinPlaces[id] = nil
            // Another category, which goes with the rest of its playlist.
            categories[id] = .init(value: nil, at: time)
        }
        for (id, choice) in categoryNames { if let name = choice.value, names[id] != name.own { categoryNames[id] = .init(value: nil, at: time) } }
        for (id, choice) in categories { if let value = choice.value, names[id] != value.name { categories[id] = .init(value: nil, at: time) } }
        // The few that were kept have gone, and hiding the rest would leave
        // nothing at all.
        if hidesNew, hadShown, !hasPins, !categories.values.contains(where: { $0.value?.isHidden == false }) { setAll(isHidden: false, at: time) }
        if let old = order?.value {
            let kept = zip(old.ids, old.names).filter { names[$0.0] == $0.1 }
            if kept.count != old.ids.count {
                order = .init(value: kept.isEmpty ? nil : Order(ids: kept.map(\.0), names: kept.map(\.1)), at: time)
            }
        }
    }

    // MARK: Merging

    static func merged(_ lhs: Self, _ rhs: Self) -> Self {
        var result = lhs
        result.all = SyncedPlaylists.later(lhs.all, rhs.all)
        result.categories.merge(rhs.categories) { SyncedPlaylists.later($0, $1) ?? $0 }
        result.pins.merge(rhs.pins) { SyncedPlaylists.later($0, $1) ?? $0 }
        result.pinPlaces.merge(rhs.pinPlaces) { SyncedPlaylists.later($0, $1) ?? $0 }
        result.pinsClearedAt = [lhs.pinsClearedAt, rhs.pinsClearedAt].compactMap { $0 }.max()
        result.channels.merge(rhs.channels) { SyncedPlaylists.later($0, $1) ?? $0 }
        result.channelsShownAt = [lhs.channelsShownAt, rhs.channelsShownAt].compactMap { $0 }.max()
        result.order = SyncedPlaylists.later(lhs.order, rhs.order)
        result.categoryNames.merge(rhs.categoryNames) { SyncedPlaylists.later($0, $1) ?? $0 }
        result.channelNames.merge(rhs.channelNames) { SyncedPlaylists.later($0, $1) ?? $0 }
        result.namesClearedAt = [lhs.namesClearedAt, rhs.namesClearedAt].compactMap { $0 }.max()
        result.settle()
        return result
    }

    /// A choice for all of them takes any from before it, or from the same
    /// moment.
    private mutating func settle() {
        if let at = all?.at { categories = categories.filter { $0.value.at > at } }
        if let at = channelsShownAt { channels = channels.filter { $0.value.at > at } }
        if let at = pinsClearedAt { pins = pins.filter { $0.value.at > at } }
        if let at = namesClearedAt {
            categoryNames = categoryNames.filter { $0.value.at > at }
            channelNames = channelNames.filter { $0.value.at > at }
        }
        pinPlaces = pinPlaces.filter { isPinned($0.key) }
    }

    /// Takes whatever was chosen up to a time, as its playlist was removed.
    mutating func drop(upTo time: Int64) {
        guard time > 0 else { return }
        if let at = all?.at, at <= time { all = nil }
        categories = categories.filter { $0.value.at > time }
        pins = pins.filter { $0.value.at > time }
        pinPlaces = pinPlaces.filter { $0.value.at > time }
        if let at = pinsClearedAt, at <= time { pinsClearedAt = nil }
        channels = channels.filter { $0.value.at > time }
        if let at = channelsShownAt, at <= time { channelsShownAt = nil }
        if let at = order?.at, at <= time { order = nil }
        categoryNames = categoryNames.filter { $0.value.at > time }
        channelNames = channelNames.filter { $0.value.at > time }
        if let at = namesClearedAt, at <= time { namesClearedAt = nil }
    }

    /// Forgets what only says that something is as it would be anyway, once
    /// every device has had a year to hear it.
    mutating func forget(upTo oldest: Int64) {
        settle()
        if let all, all.value != true, all.at <= oldest { self.all = nil }
        let hidesNew = hidesNew
        // One that was taken out may be all that shows its category, over Hide
        // All or a hide from another device.
        pins = pins.filter { id, pin in
            pin.at > oldest || pin.value != nil || isShownByItsPin(id)
        }
        if let at = pinsClearedAt, at <= oldest { pinsClearedAt = nil }
        categories = categories.filter { $0.value.at > oldest || $0.value.value.map { $0.isHidden || hidesNew } ?? false }
        channels = channels.filter { $0.value.at > oldest || $0.value.value != nil }
        if let at = channelsShownAt, at <= oldest { channelsShownAt = nil }
        if let order, order.value == nil, order.at <= oldest { self.order = nil }
        categoryNames = categoryNames.filter { $0.value.at > oldest || $0.value.value != nil }
        channelNames = channelNames.filter { $0.value.at > oldest || $0.value.value != nil }
        if let at = namesClearedAt, at <= oldest { namesClearedAt = nil }
    }

    /// Dates all of it after a removal that isn't this device's. What was
    /// chosen later stays later, as which of two came last can be what shows a
    /// category.
    mutating func outlive(_ removed: Int64) {
        let own = [all?.at, channelsShownAt, order?.at, pinsClearedAt, namesClearedAt].compactMap { $0 } + categoryNames.values.map(\.at) + channelNames.values.map(\.at)
        let dates = Set(own + categories.values.map(\.at) + channels.values.map(\.at) + pins.values.map(\.at) + pinPlaces.values.map(\.at)).sorted()
        guard let first = dates.first, first <= removed else { return }
        var last = removed, moved: [Int64: Int64] = [:]
        for date in dates {
            last = max(date, last + 1)
            moved[date] = last
        }
        func after<Value>(_ choice: Dated<Value>) -> Dated<Value> { .init(value: choice.value, at: moved[choice.at] ?? choice.at) }
        all = all.map(after)
        order = order.map(after)
        categories = categories.mapValues(after)
        pins = pins.mapValues(after)
        pinPlaces = pinPlaces.mapValues(after)
        channels = channels.mapValues(after)
        channelsShownAt = channelsShownAt.flatMap { moved[$0] }
        pinsClearedAt = pinsClearedAt.flatMap { moved[$0] }
        categoryNames = categoryNames.mapValues(after)
        channelNames = channelNames.mapValues(after)
        namesClearedAt = namesClearedAt.flatMap { moved[$0] }
    }

    /// Keeps a server and profile's choices within their limits, as two
    /// devices' meet. The latest stay, and the same ones on every device.
    static func trim(_ playlists: inout [String: Self]) {
        trim(&playlists, \.channels, to: channelLimit) { $2.value != nil }
        trim(&playlists, \.channels, to: channelLimit) { $2.value == nil }
        trim(&playlists, \.categories, to: categoryLimit, bytes: categoryBytes, size: { id, _ in size(of: id) + 40 }) { $2.value != nil }
        trim(&playlists, \.pins, to: pinLimit, bytes: pinBytes, size: { id, _ in size(of: id) + 40 }) { $2.value != nil }
        // The ones taken out are remembered for far longer, or a copy that
        // hasn't heard would put them back. Those that are all that shows a
        // category have room of their own, and `isTooMuch` refuses one more.
        trim(&playlists, \.pins, to: categoryLimit, bytes: categoryBytes, size: { id, _ in size(of: id) + 40 }) { $2.value == nil && $0.isShownByItsPin($1) }
        trim(&playlists, \.pins, to: categoryLimit, bytes: categoryBytes, size: { id, _ in size(of: id) + 40 }) { $2.value == nil && !$0.isShownByItsPin($1) }
        trim(&playlists, \.categories, to: categoryLimit, bytes: categoryBytes, size: { id, _ in size(of: id) + 40 }) { $2.value == nil }
        // The ones taken out have room of their own, as with pins.
        for isNamed in [true, false] {
            trim(&playlists, \.categoryNames, to: nameLimit, bytes: nameBytes, size: { size(of: $0) + size(of: $1) }) { ($2.value != nil) == isNamed }
            trim(&playlists, \.channelNames, to: nameLimit, bytes: nameBytes, size: { size(of: String($0)) + size(of: $1) }) { ($2.value != nil) == isNamed }
        }
        for (id, choices) in playlists where !choices.pinPlaces.isEmpty { playlists[id]?.pinPlaces = choices.pinPlaces.filter { choices.isPinned($0.key) } }
        var left = orderBytes
        let dates = playlists.compactMap { id, choices in choices.order.map { (at: $0.at, playlist: id) } }
        for (_, id) in dates.sorted(by: { ($1.at, $0.playlist) < ($0.at, $1.playlist) }) {
            guard let old = playlists[id]?.order?.value else { continue }
            let kept = old.ids.prefix { id in
                left -= size(of: id) + 14
                return left >= 0
            }.count
            if kept < old.ids.count { playlists[id]?.order?.value = Order(ids: Array(old.ids.prefix(kept)), names: Array(old.names.prefix(kept))) }
        }
    }

    private static func trim<Key: Hashable & Comparable, Value>(
        _ playlists: inout [String: Self], _ part: WritableKeyPath<Self, [Key: Dated<Value>]>, to limit: Int, bytes: Int = .max,
        size: (Key, Dated<Value>) -> Int = { _, _ in 0 }, where isCounted: (Self, Key, Dated<Value>) -> Bool
    ) {
        var count = 0, total = 0
        for choices in playlists.values {
            for (key, choice) in choices[keyPath: part] where isCounted(choices, key, choice) {
                count += 1
                total += size(key, choice)
            }
        }
        guard count > limit || total > bytes else { return }
        let all = playlists.flatMap { id, choices in choices[keyPath: part].filter { isCounted(choices, $0.key, $0.value) }.map { (at: $0.value.at, playlist: id, key: $0.key, size: size($0.key, $0.value)) } }
        count = 0
        total = 0
        for choice in all.sorted(by: { ($1.at, $0.playlist, $0.key) < ($0.at, $1.playlist, $1.key) }) {
            count += 1
            total += choice.size
            if count > limit || total > bytes { playlists[choice.playlist]?[keyPath: part][choice.key] = nil }
        }
    }

    /// What an ID takes up once it's written.
    private static func size(of id: String) -> Int {
        id.utf8.reduce(2) { $0 + ($1 < 0x20 ? 6 : $1 == 0x22 || $1 == 0x2F || $1 == 0x5C ? 2 : 1) }
    }

    /// The same for one of the viewer's names, apart from its ID: the time, the
    /// hash and the marks around them.
    private static func size(of name: Dated<Name>) -> Int { 33 + (name.value.map { size(of: $0.text) } ?? 0) }

    /// Whether another category, or another channel, can be renamed, with
    /// room for the longest name there can be.
    static func canName(_ playlists: [Self], isChannel: Bool) -> Bool {
        var count = 0, bytes = 0
        for choices in playlists {
            if isChannel {
                for (id, name) in choices.channelNames where name.value != nil { (count, bytes) = (count + 1, bytes + size(of: String(id)) + size(of: name)) }
            } else {
                for (id, name) in choices.categoryNames where name.value != nil { (count, bytes) = (count + 1, bytes + size(of: id) + size(of: name)) }
            }
        }
        return count < nameLimit && bytes + Name.mostBytes + 100 <= nameBytes
    }

    /// Whether trimming would lose something the viewer chose, on any of the
    /// playlists. An edit that comes to that isn't made.
    static func isTooMuch(_ playlists: [String: Self]) -> Bool {
        var trimmed = playlists
        trim(&trimmed)
        return playlists.contains { id, choices in
            guard let kept = trimmed[id] else { return true }
            return kept.order != choices.order || kept.pins.values.count { $0.value != nil } != choices.pins.values.count { $0.value != nil }
                || kept.hiddenChannels.count != choices.hiddenChannels.count
                || kept.categories.values.count { $0.value != nil } != choices.categories.values.count { $0.value != nil }
                || kept.pins.keys.count(where: kept.isShownByItsPin) != choices.pins.keys.count(where: choices.isShownByItsPin)
                || kept.categoryNames.values.count { $0.value != nil } != choices.categoryNames.values.count { $0.value != nil }
                || kept.channelNames.values.count { $0.value != nil } != choices.channelNames.values.count { $0.value != nil }
        }
    }
}

// MARK: Encoding

/// Written as one number, which is odd when it's hidden.
extension LiveSidebarChoices.Category: Codable {
    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(Int64.self)
        self.init(isHidden: value & 1 == 1, name: UInt32(truncatingIfNeeded: value >> 1))
    }

    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        try value.encode(Int64(name) << 1 | (isHidden ? 1 : 0))
    }
}

/// Written as `[hash, text]`.
extension LiveSidebarChoices.Name: Codable {
    init(from decoder: Decoder) throws {
        var values = try decoder.unkeyedContainer()
        own = try values.decode(UInt32.self)
        text = Self.tidied(try values.decode(String.self))
        guard !text.isEmpty else { throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not a name")) }
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.unkeyedContainer()
        try values.encode(own)
        try values.encode(text)
    }
}

extension LiveSidebarChoices.Order: Codable {
    private enum CodingKeys: String, CodingKey { case ids = "i", names = "n" }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        ids = try values.decode([String].self, forKey: .ids)
        names = try values.decode([UInt32].self, forKey: .names)
        guard ids.count == names.count else {
            throw DecodingError.dataCorruptedError(forKey: .names, in: values, debugDescription: "Not a name for each")
        }
    }
}

extension LiveSidebarChoices: Codable {
    private enum CodingKeys: String, CodingKey {
        case all = "a", categories = "c", channels = "h", channelsShownAt = "x", order = "o", pins = "p", pinPlaces = "q", pinsClearedAt = "y"
        case categoryNames = "n", channelNames = "m", namesClearedAt = "z"
    }

    /// Nil for one that can't be read, and the others still are.
    private struct Lenient<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
    }

    init(from decoder: Decoder) throws {
        self.init()
        guard let values = try? decoder.container(keyedBy: CodingKeys.self) else { return }
        all = try? values.decode(Dated<Bool>.self, forKey: .all)
        categories = (try? values.decode([String: Lenient<Dated<Category>>].self, forKey: .categories))?.compactMapValues(\.value) ?? [:]
        channels = (try? values.decode([Int: Lenient<Dated<UInt32>>].self, forKey: .channels))?.compactMapValues(\.value) ?? [:]
        channelsShownAt = (try? values.decode(Int64.self, forKey: .channelsShownAt)).flatMap { (1...SyncedPlaylists.latest).contains($0) ? $0 : nil }
        order = try? values.decode(Dated<Order>.self, forKey: .order)
        pins = (try? values.decode([String: Lenient<Dated<UInt32>>].self, forKey: .pins))?.compactMapValues(\.value) ?? [:]
        pinPlaces = (try? values.decode([String: Lenient<Dated<Int>>].self, forKey: .pinPlaces))?.compactMapValues(\.value)
            .filter { (0...Self.lastPlace).contains($0.value.value ?? -1) } ?? [:]
        pinsClearedAt = (try? values.decode(Int64.self, forKey: .pinsClearedAt)).flatMap { (1...SyncedPlaylists.latest).contains($0) ? $0 : nil }
        categoryNames = (try? values.decode([String: Lenient<Dated<Name>>].self, forKey: .categoryNames))?.compactMapValues(\.value) ?? [:]
        channelNames = (try? values.decode([Int: Lenient<Dated<Name>>].self, forKey: .channelNames))?.compactMapValues(\.value) ?? [:]
        namesClearedAt = (try? values.decode(Int64.self, forKey: .namesClearedAt)).flatMap { (1...SyncedPlaylists.latest).contains($0) ? $0 : nil }
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encodeIfPresent(all, forKey: .all)
        if !categories.isEmpty { try values.encode(categories, forKey: .categories) }
        if !channels.isEmpty { try values.encode(channels, forKey: .channels) }
        try values.encodeIfPresent(channelsShownAt, forKey: .channelsShownAt)
        try values.encodeIfPresent(order, forKey: .order)
        if !pins.isEmpty { try values.encode(pins, forKey: .pins) }
        if !pinPlaces.isEmpty { try values.encode(pinPlaces, forKey: .pinPlaces) }
        try values.encodeIfPresent(pinsClearedAt, forKey: .pinsClearedAt)
        if !categoryNames.isEmpty { try values.encode(categoryNames, forKey: .categoryNames) }
        if !channelNames.isEmpty { try values.encode(channelNames, forKey: .channelNames) }
        try values.encodeIfPresent(namesClearedAt, forKey: .namesClearedAt)
    }
}
