#if os(iOS) || os(tvOS)
import Foundation

/// Choices a profile carries between its devices, each with the time it was
/// last changed: the audio, subtitles and speed remembered for a series, and
/// Hide Episode Spoilers with its options. Two copies merge choice by choice,
/// so the later change to each one wins and changes made on two devices at
/// once both survive.
struct SyncedChoices: Codable, Equatable {
    struct Entry: Equatable {
        /// Nil once it's removed, which is kept so that another device's
        /// copy can't bring it back.
        var value: SettingJSONValue?
        /// When it was last changed, in milliseconds since 1970.
        var changedAt: Int64
    }

    /// A place in the order choices were changed in. Its name settles two of
    /// the same time.
    struct Mark: Comparable {
        var changedAt: Int64
        var name: String

        static func < (lhs: Mark, rhs: Mark) -> Bool { (lhs.changedAt, lhs.name) < (rhs.changedAt, rhs.name) }
    }

    /// The time given to a choice found on a device from before changes were
    /// dated. Any dated change beats it.
    static let undated: Int64 = 1
    /// 1 January 2200. A later time is damage, and could never be beaten.
    private static let latest: Int64 = 7_258_118_400_000
    /// What one profile's choices may take in iCloud. Every profile's have to
    /// fit in one record.
    static let sizeLimit = 16 * 1024
    /// A choice longer than this stays on its device.
    private static let valueLimit = 1024
    private static let format = 1

    /// By group, which is a series or the spoiler options, then by choice.
    var groups: [String: [String: Entry]] = [:]
    /// When the profile was last removed. It stays with what is chosen after
    /// signing in again, so a device that was away can't bring back what
    /// went with the profile.
    var resetAt: Int64?
    /// When one kind of choice was last reset in every group at once.
    var resets: [String: Int64] = [:]
    /// The newest choice left out of iCloud for want of room. Nothing up
    /// to it is sent by any device, whether that was a choice or a removal.
    /// It only ever moves forward, so devices can't keep putting back what
    /// another left out, and a removal that was left out can't be undone by
    /// an older copy.
    var cutoff: Mark?
    /// The saved profiles these belong to, by identity, where the record's
    /// name for them doesn't say.
    var owners: Set<String> = []

    // MARK: Changes

    /// Later than anything it has to beat, so a change made on a device
    /// whose clock is behind still counts.
    mutating func set(_ value: SettingJSONValue?, group: String, field: String, now: Date) {
        let previous = [groups[group]?[field]?.changedAt, resetAt, resets[field], cutoff?.changedAt].compactMap { $0 }.max() ?? 0
        groups[group, default: [:]][field] = Entry(value: value, changedAt: max(Self.milliseconds(now), previous + 1))
    }

    /// Forgets one kind of choice in every group, here and elsewhere.
    mutating func reset(field: String, now: Date) {
        // One left out for want of room can be newer than any here.
        let newest = (groups.values.compactMap { $0[field]?.changedAt } + [cutoff?.changedAt ?? 0]).max() ?? 0
        resets[field] = max(Self.milliseconds(now), max(newest, resets[field] ?? 0))
        self = pruned
    }

    /// What a profile removed at `date` leaves: nothing but when, which takes
    /// anything from then or before with it on every device.
    static func cleared(at date: Date) -> Self { Self(resetAt: milliseconds(date)) }

    private static func milliseconds(_ date: Date) -> Int64 {
        max(undated + 1, Int64((date.timeIntervalSince1970 * 1000).rounded(.down)))
    }

    // MARK: Merging

    /// Chooses between two different values changed at the same time, which
    /// is how two devices' undated choices meet. It has to give the same
    /// answer whichever way round it's asked.
    typealias Tie = (_ field: String, SettingJSONValue, SettingJSONValue) -> SettingJSONValue

    static func merged(_ lhs: Self, _ rhs: Self, tie: Tie = eitherWay) -> Self {
        var result = lhs
        for (group, fields) in rhs.groups {
            for (field, entry) in fields {
                guard let mine = result.groups[group]?[field] else {
                    result.groups[group, default: [:]][field] = entry
                    continue
                }
                result.groups[group]?[field] = later(mine, entry) { tie(field, $0, $1) }
            }
        }
        result.resetAt = [lhs.resetAt, rhs.resetAt].compactMap { $0 }.max()
        result.resets.merge(rhs.resets, uniquingKeysWith: max)
        result.cutoff = [lhs.cutoff, rhs.cutoff].compactMap { $0 }.max()
        result.owners.formUnion(rhs.owners)
        return result.pruned
    }

    /// The later change. A removal wins a tie.
    private static func later(_ lhs: Entry, _ rhs: Entry,
                              tie: (SettingJSONValue, SettingJSONValue) -> SettingJSONValue) -> Entry {
        if lhs.changedAt != rhs.changedAt { return lhs.changedAt > rhs.changedAt ? lhs : rhs }
        guard let left = lhs.value, let right = rhs.value else { return lhs.value == nil ? lhs : rhs }
        return Entry(value: left == right ? left : tie(left, right), changedAt: lhs.changedAt)
    }

    /// Either will do for most choices, as long as every device agrees.
    static func eitherWay(_ field: String, _ lhs: SettingJSONValue, _ rhs: SettingJSONValue) -> SettingJSONValue {
        text(lhs) >= text(rhs) ? lhs : rhs
    }

    private static func text(_ value: SettingJSONValue) -> String {
        (try? encoder.encode([value])).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    private func keeping(_ isKept: (_ group: String, _ field: String, Entry) -> Bool) -> Self {
        var result = self
        result.groups = groups.reduce(into: [:]) { groups, group in
            let kept = group.value.filter { isKept(group.key, $0.key, $0.value) }
            if !kept.isEmpty { groups[group.key] = kept }
        }
        return result
    }

    private static func mark(_ group: String, _ field: String, _ entry: Entry) -> Mark {
        Mark(changedAt: entry.changedAt, name: group + "|" + field)
    }

    /// Without what a reset took, or removals iCloud has no room for.
    private var pruned: Self {
        // It names a series, which goes with the rest of what a reset took.
        if let cutoff, cutoff.changedAt <= resetAt ?? 0 {
            var result = self
            result.cutoff = nil
            return result.pruned
        }
        return keeping { group, field, entry in
            guard entry.changedAt > max(resetAt ?? 0, resets[field] ?? 0) else { return false }
            guard entry.value == nil, let cutoff else { return true }
            return Self.mark(group, field, entry) > cutoff
        }
    }

    /// What goes to iCloud: the choices and removals changed most
    /// recently that fit in `limit` bytes. One left out stays on the devices
    /// that have it, because a missing choice is never read as a removal.
    func transported(limit: Int = sizeLimit) -> Self {
        var sent = pruned
        if let cutoff { sent = sent.keeping { Self.mark($0, $1, $2) > cutoff } }
        for (group, fields) in sent.groups {
            for (field, entry) in fields where Self.size(of: entry.value) > Self.valueLimit {
                // Says there's a later choice without saying what it is.
                sent.groups[group]?[field]?.value = .null
            }
        }
        guard let size = sent.encoded?.count, size > limit else { return sent }
        let entries = sent.groups.flatMap { group in group.value.map { (group: group.key, field: $0.key, entry: $0.value) } }
            .sorted { Self.mark($0.group, $0.field, $0.entry) > Self.mark($1.group, $1.field, $1.entry) }
        // With room for the name of the one that doesn't fit.
        let longest = Mark(changedAt: Self.latest, name: String(repeating: "-", count: 128))
        var used = Self(resetAt: resetAt, resets: resets, cutoff: longest, owners: owners).encoded?.count ?? 0
        var seen = Set<String>()
        for (group, field, entry) in entries {
            if seen.insert(group).inserted { used += Self.size(of: [group: [String: Entry]()]) }
            used += Self.size(of: [field: entry])
            guard used > limit else { continue }
            let cutoff = Self.mark(group, field, entry)
            sent = sent.keeping { Self.mark($0, $1, $2) > cutoff }
            sent.cutoff = cutoff
            break
        }
        return sent
    }

    private static func size(of value: some Encodable) -> Int { (try? encoder.encode([value]))?.count ?? 0 }

    // MARK: Encoding

    private enum CodingKeys: String, CodingKey {
        case format = "v", groups = "c", resetAt = "r", resets = "f", cutoff = "l", owners = "o"
    }

    init(groups: [String: [String: Entry]] = [:], resetAt: Int64? = nil, resets: [String: Int64] = [:],
         cutoff: Mark? = nil, owners: Set<String> = []) {
        self.groups = groups
        self.resetAt = resetAt
        self.resets = resets
        self.cutoff = cutoff
        self.owners = owners
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        guard try values.decode(Int.self, forKey: .format) == Self.format else {
            throw DecodingError.dataCorruptedError(forKey: .format, in: values, debugDescription: "Another version's choices")
        }
        func isTime(_ time: Int64) -> Bool { (1...Self.latest).contains(time) }
        resetAt = try values.decodeIfPresent(Int64.self, forKey: .resetAt).flatMap { isTime($0) ? $0 : nil }
        resets = try values.decodeIfPresent([String: Int64].self, forKey: .resets)?.filter { isTime($0.value) } ?? [:]
        cutoff = try values.decodeIfPresent(Mark.self, forKey: .cutoff).flatMap { isTime($0.changedAt) ? $0 : nil }
        owners = Set(try values.decodeIfPresent([String].self, forKey: .owners) ?? [])
        groups = try values.decode([String: [String: Entry]].self, forKey: .groups).compactMapValues { fields in
            let kept = fields.filter { isTime($0.value.changedAt) }
            return kept.isEmpty ? nil : kept
        }
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(Self.format, forKey: .format)
        try values.encode(groups, forKey: .groups)
        try values.encodeIfPresent(resetAt, forKey: .resetAt)
        if !resets.isEmpty { try values.encode(resets, forKey: .resets) }
        try values.encodeIfPresent(cutoff, forKey: .cutoff)
        if !owners.isEmpty { try values.encode(owners.sorted(), forKey: .owners) }
    }

    /// Unchanged choices encode to the same bytes, so sync doesn't see a new
    /// value each time it looks.
    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    var encoded: Data? { try? Self.encoder.encode(self) }

    /// Nil for damaged data, or a later version's.
    static func decoded(_ data: Data) -> Self? { try? JSONDecoder().decode(Self.self, from: data) }
}

/// Written as `[time, value]`, or `[time]` once removed, to keep it short.
extension SyncedChoices.Entry: Codable {
    init(from decoder: Decoder) throws {
        var values = try decoder.unkeyedContainer()
        changedAt = try values.decode(Int64.self)
        value = values.isAtEnd ? nil : try values.decode(SettingJSONValue.self)
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.unkeyedContainer()
        try values.encode(changedAt)
        if let value { try values.encode(value) }
    }
}

/// Written as `[time, name]`.
extension SyncedChoices.Mark: Codable {
    init(from decoder: Decoder) throws {
        var values = try decoder.unkeyedContainer()
        changedAt = try values.decode(Int64.self)
        name = try values.decode(String.self)
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.unkeyedContainer()
        try values.encode(changedAt)
        try values.encode(name)
    }
}

/// Every profile's choices, as the record in iCloud holds them. One written
/// by a later version is kept as it came.
struct SyncedChoicesRecord: Codable, Equatable {
    enum Entry: Equatable {
        case choices(SyncedChoices)
        case unknown(SettingJSONValue)
    }

    /// Apart from the saved profiles' records, which hold the sign-ins.
    static let recordName = "playback-choices-v1"
    /// iCloud refuses a record over 1 MB. Nobody gets near this.
    static let sizeLimit = 700 * 1024
    static let format = 1
    var entries: [String: Entry] = [:]

    /// Series choices belong to a saved profile.
    static func seriesName(_ identity: String) -> String { "series|" + identity }

    private static let spoilersPrefix = "spoilers|"

    /// The spoiler options are kept per server and profile, as the player's
    /// settings are.
    static func spoilersName(server: String, profile: String) -> String {
        spoilersPrefix + VividCloudAccountIdentity.key(serverID: server, userID: profile)
    }

    /// Nil when there are none, or when only a later version can read them.
    func choices(_ name: String) -> SyncedChoices? {
        if case .choices(let choices)? = entries[name] { choices } else { nil }
    }

    /// False for an entry this version has to leave alone.
    func isReadable(_ name: String) -> Bool {
        if case .unknown? = entries[name] { false } else { true }
    }

    /// Merges in what a device has, and returns what the profile's devices
    /// now agree on. When a profile was removed is for `apply` alone to say:
    /// a device can remember it from another iCloud account.
    @discardableResult
    mutating func merge(_ local: SyncedChoices, into name: String) -> SyncedChoices {
        var local = local
        local.resetAt = nil
        return join(local, into: name)
    }

    @discardableResult
    private mutating func join(_ local: SyncedChoices, into name: String) -> SyncedChoices {
        guard isReadable(name) else { return local }
        let tie = name.hasPrefix(Self.spoilersPrefix) ? EpisodeSpoilerChoices.moreHidden : SyncedChoices.eitherWay
        let merged = SyncedChoices.merged(choices(name) ?? SyncedChoices(), local, tie: tie)
        let sent = merged.transported()
        if sent != SyncedChoices() { entries[name] = .choices(sent) }
        return merged
    }

    /// Clears what removed profiles left. That's recorded even for one with
    /// nothing here, because a device that was away may have its choices and
    /// would bring them back after a new sign-in. What was chosen since stays,
    /// and so do the spoiler options while another saved profile shares them.
    mutating func apply(_ deletions: [String: Date]) {
        for (identity, date) in deletions { clear(Self.seriesName(identity), upTo: date) }
        for (name, entry) in entries where name.hasPrefix(Self.spoilersPrefix) {
            guard case .choices(let choices) = entry, !choices.owners.isEmpty else { continue }
            let dates = choices.owners.compactMap { deletions[$0] }
            if dates.count == choices.owners.count, let last = dates.max() { clear(name, upTo: last) }
        }
    }

    /// Adds profiles that share options already here, so that removing another
    /// one that does isn't taken for the last.
    mutating func note(owners: Set<String>, of name: String) {
        guard var choices = choices(name), !choices.groups.isEmpty else { return }
        choices.owners.formUnion(owners)
        entries[name] = .choices(choices)
    }

    /// The same for spoiler options the record had none of when the profile
    /// was removed. A device that was away then can still bring its own, so
    /// what `owners`' series choices kept of the removals clears them. Every
    /// owner has to have one, and the earliest counts.
    mutating func applyKeptRemovals(to name: String, owners: Set<String>) {
        let all = owners.union(choices(name)?.owners ?? [])
        let resets = all.compactMap { choices(Self.seriesName($0))?.resetAt }
        guard !all.isEmpty, resets.count == all.count, let first = resets.min() else { return }
        clear(name, upTo: Date(timeIntervalSince1970: TimeInterval(first) / 1000))
    }

    private mutating func clear(_ name: String, upTo date: Date) {
        guard isReadable(name) else { return }
        join(.cleared(at: date), into: name)
    }

    // MARK: Encoding

    private enum CodingKeys: String, CodingKey { case format = "v", entries = "p" }

    init(entries: [String: Entry] = [:]) { self.entries = entries }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        guard try values.decode(Int.self, forKey: .format) == Self.format else {
            throw DecodingError.dataCorruptedError(forKey: .format, in: values, debugDescription: "Another version's record")
        }
        entries = try values.decode([String: Entry].self, forKey: .entries)
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(Self.format, forKey: .format)
        try values.encode(entries, forKey: .entries)
    }
}

extension SyncedChoicesRecord.Entry: Codable {
    init(from decoder: Decoder) throws {
        if let choices = try? SyncedChoices(from: decoder) {
            self = .choices(choices)
        } else {
            self = .unknown(try SettingJSONValue(from: decoder))
        }
    }

    func encode(to encoder: Encoder) throws {
        switch self {
        case .choices(let choices): try choices.encode(to: encoder)
        case .unknown(let value): try value.encode(to: encoder)
        }
    }
}
#endif
