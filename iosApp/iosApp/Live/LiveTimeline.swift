import Foundation

/// Swift's own division rounds towards zero, which would fold time before a
/// channel's start back on itself.
private func floorDivide(_ value: Int, by divisor: Int) -> (quotient: Int, remainder: Int) {
    let (quotient, remainder) = value.quotientAndRemainder(dividingBy: divisor)
    return remainder < 0 ? (quotient - 1, remainder + divisor) : (quotient, remainder)
}

/// One set of titles running for ever in both directions, worked out from the
/// time alone.
///
/// The length of everything before round `r` is a formula: each film's length
/// for every round it was in, and for each series whole passes plus part of
/// one. It only grows with `r`, so the round that's on at any moment, however
/// long after the channel began, takes a short search and nothing in between
/// is visited.
struct LiveLine: Sendable {
    struct Slot: Sendable {
        var start: Int
        var end: Int
        let round: Int
        /// Its place in the round.
        let index: Int
        var item: LivePool.Item
    }

    /// One title's place in a round's shuffle.
    private struct Entry {
        let id: String
        let rank: UInt64
        let item: LivePool.Item
    }

    let pool: LivePool
    let position: LivePosition
    /// Where each strand joins in round 0, skips included.
    private let firsts: [Int]
    /// When round 0 began.
    private var origin = 0

    /// Nil when there's nothing to play.
    init?(_ pool: LivePool, _ position: LivePosition) {
        guard !pool.isEmpty else { return nil }
        self.pool = pool
        self.position = position
        firsts = pool.strands.map { strand in
            floorDivide(strand.first + (position.skips[strand.id] ?? 0), by: strand.items.count).remainder
        }
        var before = length(before: position.round)
        if let after = position.after {
            before += entries(in: position.round).reduce(0) { $1.rank <= after ? $0 + $1.item.seconds : $0 }
        }
        origin = position.time - before
    }

    // MARK: Rounds

    func length(before round: Int) -> Int {
        let films = floorDivide(round, by: pool.singlesEvery)
        var length = films.quotient * pool.singleSums[pool.singlesEvery] + pool.singleSums[films.remainder]
        for (index, strand) in pool.strands.enumerated() {
            let passes = floorDivide(round, by: strand.items.count)
            length += passes.quotient * strand.total
            let first = firsts[index], last = first + passes.remainder
            length += last <= strand.items.count ? strand.sums[last] - strand.sums[first]
                : strand.total - strand.sums[first] + strand.sums[last - strand.items.count]
        }
        return length
    }

    /// The round that's on. `time` counts from the start of round 0.
    private func round(at time: Int) -> Int {
        var average = Double(pool.singleSums[pool.singlesEvery]) / Double(pool.singlesEvery)
        for strand in pool.strands { average += Double(strand.total) / Double(strand.items.count) }
        var low = Int((Double(time) / average).rounded(.down)), step = 1
        while length(before: low) > time {
            low -= step
            step *= 2
        }
        step = 1
        var high = low + 1
        while length(before: high) <= time {
            low = high
            high += step
            step *= 2
        }
        while high - low > 1 {
            let middle = low + (high - low) / 2
            if length(before: middle) <= time { low = middle } else { high = middle }
        }
        return low
    }

    /// With one or two titles every round is the same, since any other order
    /// of two would play one of them twice running.
    private var hasOneOrder: Bool { pool.singles.count + pool.strands.count <= 2 }

    private func rank(_ key: UInt64, in round: Int) -> UInt64 {
        let round = hasOneOrder ? 0 : UInt64(truncatingIfNeeded: round)
        return LiveHash.mix(key ^ LiveHash.mix(pool.seed &+ round &* 0x9E37_79B9_7F4A_7C15))
    }

    private func entries(in round: Int) -> [Entry] {
        let turn = floorDivide(round, by: pool.singlesEvery).remainder
        var entries: [Entry] = []
        entries.reserveCapacity(pool.singles.count + pool.strands.count)
        for single in pool.singles where single.turn == turn {
            entries.append(Entry(id: single.id, rank: rank(single.key, in: round), item: single.item))
        }
        for (index, strand) in pool.strands.enumerated() {
            let episode = floorDivide(firsts[index] + round, by: strand.items.count).remainder
            entries.append(Entry(id: strand.id, rank: rank(strand.key, in: round), item: strand.items[episode]))
        }
        return entries
    }

    private static func isBefore(_ lhs: Entry, _ rhs: Entry) -> Bool {
        lhs.rank != rhs.rank ? lhs.rank < rhs.rank : lhs.id < rhs.id
    }

    /// The round in the order it plays. The title that ended the last round
    /// doesn't open this one: the first two change places. That needs only
    /// the two shuffles, as the change never reaches a round's last title.
    private func order(of round: Int) -> (entries: [Entry], isSwapped: Bool) {
        var entries = entries(in: round).sorted(by: Self.isBefore)
        guard !hasOneOrder, entries.count > 2, let last = self.entries(in: round - 1).max(by: Self.isBefore),
              entries[0].id == last.id else { return (entries, false) }
        // Unless the channel changed between the two, when one had played.
        if round == position.round, let after = position.after, entries[0].rank <= after, entries[1].rank > after { return (entries, false) }
        entries.swapAt(0, 1)
        return (entries, true)
    }

    // MARK: Asking for a time

    /// Everything on between two moments. A longer stretch around the same
    /// moments gives the same titles at the same times.
    func slots(from start: Int, to end: Int) -> [Slot] {
        guard start < end else { return [] }
        var slots: [Slot] = []
        var round = round(at: start - origin)
        var time = origin + length(before: round)
        while time < end {
            for (index, entry) in order(of: round).entries.enumerated() {
                let next = time + entry.item.seconds
                if next > start, time < end {
                    slots.append(Slot(start: time, end: next, round: round, index: index, item: entry.item))
                }
                time = next
            }
            round += 1
        }
        return slots
    }

    func slot(at time: Int) -> Slot { slots(from: time, to: time + 1)[0] }

    /// Something else from the same round for a title that won't play here,
    /// as close to its length as there is. A series in order gives its next.
    func standIn(for slot: Slot, blocked: Set<String>, beside: [Int]) -> LivePool.Item? {
        if pool.singles.isEmpty, pool.strands.count == 1 {
            let items = pool.strands[0].items
            guard let index = items.firstIndex(where: { $0.contentID == slot.item.contentID }) else { return nil }
            return (1..<max(1, items.count)).lazy.map { items[(index + $0) % items.count] }.first { !blocked.contains($0.contentID) }
        }
        let others = entries(in: slot.round).filter { !blocked.contains($0.item.contentID) && $0.item.contentID != slot.item.contentID }
        let isSeries = pool.variant.mode == .shuffled
        let apart = others.filter { isSeries || !beside.contains($0.item.title) }
        return (apart.isEmpty ? others : apart).min { lhs, rhs in
            let left = abs(lhs.item.seconds - slot.item.seconds), right = abs(rhs.item.seconds - slot.item.seconds)
            return left != right ? left < right : Self.isBefore(lhs, rhs)
        }?.item
    }

    // MARK: Changing titles

    /// Where the channel carries on when its titles, their order or its seed
    /// change. What's on at `time` plays to its end. Then the round goes on
    /// from the same point in its shuffle, with new titles in their places,
    /// and each series from its next episode.
    ///
    /// `kept` is what still plays as it was: what's on, and in one case the
    /// title after it. `onAir` is on now when that isn't one of these titles
    /// at all, because an earlier change hasn't finished playing out.
    static func position(continuing old: LiveLine, with pool: LivePool, at time: Int, onAir: LiveProgramme? = nil) -> (position: LivePosition, kept: [Slot]) {
        var kept = [old.slot(at: time)]
        // Part-way through two that changed places, the shuffle alone
        // couldn't say which had played.
        if kept[0].index == 0, old.order(of: kept[0].round).isSwapped { kept.append(old.slot(at: kept[0].end)) }
        let last = kept[kept.count - 1]
        var position = LivePosition(time: last.end, lineup: pool.fingerprint)
        let fresh = LiveLine(pool, LivePosition(time: 0))
        let keepsShuffle = pool.seed == old.pool.seed && pool.variant.mode == old.pool.variant.mode
            && pool.singlesEvery == old.pool.singlesEvery && !old.hasOneOrder && fresh?.hasOneOrder == false
        if keepsShuffle {
            position.round = last.round
            position.after = old.entries(in: last.round).sorted(by: isBefore)[last.index].rank
        } else {
            // A new shuffle.
            let isSameKind = pool.variant.mode == old.pool.variant.mode && pool.seed == old.pool.seed
            position.round = isSameKind ? last.round + 1 : 0
        }
        // What's on has had its turn, so it isn't next as well.
        let onAirID = onAir.map { pool.variant.mode == .shuffled ? $0.contentID : $0.title.id } ?? old.titleID(of: last)
        if pool.singles.count + pool.strands.count > 1, let line = LiveLine(pool, position) {
            let next = line.slot(at: position.time)
            if line.titleID(of: next) == onAirID, let entry = line.entries(in: next.round).first(where: { $0.id == onAirID }) {
                position.round = next.round
                position.after = entry.rank
            }
        }
        position.skips = skips(from: old, after: last, to: pool, position, fresh)
        return (position, kept)
    }

    private func titleID(of slot: Slot) -> String {
        pool.variant.mode == .shuffled ? slot.item.contentID : pool.titles[slot.item.title].id
    }

    private static func skips(from old: LiveLine, after last: Slot, to pool: LivePool, _ position: LivePosition,
                              _ fresh: LiveLine?) -> [String: Int] {
        guard let fresh, pool.variant.mode == old.pool.variant.mode else { return [:] }
        let played = Set(old.order(of: last.round).entries.prefix(last.index + 1).map(\.id))
        var known: [String: Int] = [:]
        for (index, strand) in old.pool.strands.enumerated() { known[strand.id] = index }
        var skips: [String: Int] = [:]
        for strand in pool.strands {
            guard let index = known[strand.id] else { continue }
            let was = old.pool.strands[index]
            let next = floorDivide(old.firsts[index] + last.round + (played.contains(strand.id) ? 1 : 0), by: was.items.count).remainder
            // The episode it was about to give, or the one after it.
            let episode = strand.places.firstIndex { $0 >= was.places[next] } ?? 0
            let waits = position.after.map { fresh.rank(strand.key, in: position.round) <= $0 } ?? false
            let skip = floorDivide(episode - strand.first - position.round - (waits ? 1 : 0), by: strand.items.count).remainder
            if skip != 0 { skips[strand.id] = skip }
        }
        return skips
    }
}

/// A channel's timetable: what's on at any moment, past or future, from the
/// clock, the channel and its titles' lengths. Nothing here is saved, and
/// every device that sees the same library gets the same answer.
struct LiveTimeline: Sendable {
    let channel: LiveChannel
    /// The titles by set. One set, 0, unless the channel's series take turns.
    let pools: [Int: LivePool]
    /// What was on when the channel last changed here. It stays to its end
    /// even if the new titles don't include it.
    var kept: [LiveProgramme] = []
    /// What won't play on this device for now.
    var blocked: Set<String> = []

    private let lines: [Int: LiveLine]

    init(_ channel: LiveChannel, pools: [Int: LivePool]) {
        self.channel = channel
        self.pools = pools
        var lines: [Int: LiveLine] = [:]
        for (set, pool) in pools { lines[set] = LiveLine(pool, channel.position(ofSet: set)) }
        self.lines = lines
    }

    var isEmpty: Bool { lines.isEmpty }

    // MARK: Turns

    /// Turn `number` of a rotation, whose set has had `visit` turns before.
    private struct Turn {
        let start: Int
        let line: LiveLine
        /// From the set's own time to the clock.
        let shift: Int

        func slots(from start: Int, to end: Int) -> [LiveLine.Slot] {
            line.slots(from: start - shift, to: end - shift).map { slot in
                var slot = slot
                slot.start += shift
                slot.end += shift
                return slot
            }
        }
    }

    /// When a turn starts, before its hand-over is settled.
    private func start(ofTurn number: Int, _ rotation: LiveRotation) -> Int {
        channel.start + number * rotation.turn
    }

    private func turn(_ number: Int, _ rotation: LiveRotation) -> Turn? {
        guard let set = Self.set(ofTurn: number, rotation, isEmpty: { pools[$0]?.isEmpty == true }), let line = lines[set.number] else { return nil }
        let start = start(ofTurn: number, rotation)
        return Turn(start: start, line: line, shift: start - set.visit * Self.ownTime(rotation))
    }

    /// How much of its own time a set moves on each turn. The turn itself is
    /// longer by the hand-over at each end, so the next one starts at or
    /// before where this one leaves off and no title is ever passed over.
    static func ownTime(_ rotation: LiveRotation) -> Int { rotation.turn - rotation.handover }

    /// The set on in a turn and how many it has had. A set with nothing to
    /// play gives its turn to one half the rotation away.
    static func set(ofTurn number: Int, _ rotation: LiveRotation, isEmpty: (Int) -> Bool) -> (number: Int, visit: Int)? {
        let (visit, own) = floorDivide(number, by: rotation.sets)
        guard isEmpty(own) else { return (own, visit) }
        for offset in 0..<rotation.sets {
            let other = (own + rotation.sets / 2 + offset) % rotation.sets
            if !isEmpty(other) { return (other, visit) }
        }
        return nil
    }

    /// The turns that decide what's on between two moments.
    static func turns(_ channel: LiveChannel, _ rotation: LiveRotation, from start: Int, to end: Int) -> ClosedRange<Int> {
        let first = floorDivide(start - rotation.handover - channel.start, by: rotation.turn).quotient
        let last = floorDivide(end - channel.start, by: rotation.turn).quotient
        return max(0, first)...max(0, last)
    }

    /// Where turn `number` takes over: the moment, and the incoming title,
    /// which would have started at `joining`. Of all the pairs in the
    /// hand-over the closest is taken, so the title loses a minute or two of
    /// its slot and none of its picture.
    private func handover(to number: Int, _ rotation: LiveRotation) -> (time: Int, joining: Int)? {
        guard number > 0, let incoming = turn(number, rotation), let outgoing = turn(number - 1, rotation) else { return nil }
        let start = incoming.start, end = start + rotation.handover
        let starts = incoming.slots(from: start, to: end).map(\.start).filter { $0 >= start }
        var best: (time: Int, joining: Int)?
        for slot in outgoing.slots(from: start - 1, to: end) where slot.end >= start && slot.end <= end {
            guard let joining = starts.last(where: { $0 <= slot.end }) else { continue }
            if best.map({ slot.end - joining < $0.time - $0.joining }) ?? true { best = (slot.end, joining) }
        }
        return best
    }

    private func slots(from start: Int, to end: Int) -> [LiveLine.Slot] {
        guard let rotation = channel.rotation else { return lines[0]?.slots(from: start, to: end) ?? [] }
        var slots: [LiveLine.Slot] = []
        for number in Self.turns(channel, rotation, from: start, to: end) {
            guard let turn = turn(number, rotation) else { continue }
            let opening = handover(to: number, rotation), closing = handover(to: number + 1, rotation)
            let first = opening?.time ?? (number == 0 ? start : turn.start)
            let last = closing?.time ?? turn.start + rotation.turn
            for var slot in turn.slots(from: max(start, first), to: min(end, last)) {
                if let opening {
                    guard slot.start >= opening.joining else { continue }
                    slot.start = max(slot.start, opening.time)
                }
                slots.append(slot)
            }
        }
        return slots
    }

    // MARK: Programmes

    /// What's on between two moments, as the guide shows it.
    func programmes(from start: Date, to end: Date, calendar: Calendar = .current) -> [LiveProgramme] {
        let first = Int(start.timeIntervalSince1970.rounded(.down)), last = Int(end.timeIntervalSince1970.rounded(.up))
        guard first < last else { return [] }
        let slots = slots(from: first, to: last)
        let films = channel.options.tonightsFilm ? tonightsFilms(among: slots, calendar: calendar) : []
        let programmes = slots.compactMap { programme($0, isTonightsFilm: films.contains($0.start)) }
        if let begins = kept.first?.start, let ends = kept.last?.end, begins < end, ends > start {
            return programmes.filter { $0.end <= begins } + kept.filter { $0.end > start && $0.start < end }
                + programmes.filter { $0.start >= ends }
        }
        return programmes
    }

    func programme(at date: Date) -> LiveProgramme? {
        programmes(from: date, to: date.addingTimeInterval(1)).first { $0.isOn(at: date) }
    }

    private func pool(of slot: LiveLine.Slot) -> LiveLine? {
        guard let rotation = channel.rotation else { return lines[0] }
        for number in Self.turns(channel, rotation, from: slot.start, to: slot.start + 1) {
            if let turn = turn(number, rotation), turn.line.pool.contentIDs.contains(slot.item.contentID) { return turn.line }
        }
        return nil
    }

    private func programme(_ slot: LiveLine.Slot, isTonightsFilm: Bool) -> LiveProgramme? {
        guard let line = pool(of: slot) else { return nil }
        var item = slot.item
        if blocked.contains(item.contentID) {
            // Looked up afresh, so the choice doesn't depend on where the
            // stretch asked for begins and ends.
            let beside = slots(from: slot.start - 1, to: slot.end + 1).filter { $0.start != slot.start }.map(\.item.title)
            item = line.standIn(for: slot, blocked: blocked, beside: beside) ?? item
        }
        return LiveProgramme(
            channelID: channel.id,
            start: Date(timeIntervalSince1970: TimeInterval(slot.start)), end: Date(timeIntervalSince1970: TimeInterval(slot.end)),
            title: line.pool.titles[item.title], episode: item.episode.map { line.pool.episodes[$0] },
            isTonightsFilm: isTonightsFilm && item.episode == nil
        )
    }

    /// The first film to start from 8:30 pm on each day, by the device's own
    /// clock. An evening whose first film starts after midnight has none.
    private func tonightsFilms(among slots: [LiveLine.Slot], calendar: Calendar) -> Set<Int> {
        var films: Set<Int> = []
        var day: DateInterval?
        for slot in slots where slot.item.episode == nil {
            let start = Date(timeIntervalSince1970: TimeInterval(slot.start))
            if let day, start >= day.start, start < day.end { continue }
            guard let today = calendar.dateInterval(of: .day, for: start) else { continue }
            day = today
            // Asked for afresh each evening, so the answer doesn't depend on
            // where the guide's window happens to begin.
            guard let evening = calendar.date(bySettingHour: 20, minute: 30, second: 0, of: start) else { continue }
            let from = Int(evening.timeIntervalSince1970), to = Int(today.end.timeIntervalSince1970)
            let film = self.slots(from: from, to: to).first { $0.item.episode == nil && $0.start >= from }
            if let film { films.insert(film.start) }
        }
        return films
    }

    // MARK: Changing

    /// The same timetable for a channel whose name, film marker, options or
    /// synced place has changed.
    func renamed(_ channel: LiveChannel) -> LiveTimeline {
        var timeline = LiveTimeline(channel, pools: pools)
        timeline.kept = kept
        timeline.blocked = blocked
        return timeline
    }

    /// Where a change takes over from. When something is still playing out
    /// from the last change, that's as it ends.
    private func carryingOn(from now: Int) -> Int {
        max(now, (kept.last.map { Int($0.end.timeIntervalSince1970) } ?? now) - 1)
    }

    /// The channel with other options or another seed.
    func following(_ channel: LiveChannel, pools: [Int: LivePool], now: Int) -> LiveTimeline {
        let keepsOrder = channel.seed == self.channel.seed && LiveVariant(channel).mode == LiveVariant(self.channel).mode
        return keepsOrder ? renamed(channel).changing(to: pools, now: now) : handingOver(to: channel, pools: pools, now: now)
    }

    /// Leaves a title out on this device. When that would be everything, the
    /// trouble is the server's and not the titles', so nothing is.
    mutating func block(_ contentIDs: Set<String>) {
        let all = pools.values.reduce(into: Set<String>()) { $0.formUnion($1.contentIDs) }
        blocked = all.intersection(contentIDs)
        if blocked.count == all.count { blocked = [] }
        kept.removeAll { blocked.contains($0.contentID) }
    }

    mutating func apply(_ details: [String: LiveTitleDetail]) {
        var pools = pools
        for set in pools.keys { pools[set]?.apply(details) }
        var timeline = LiveTimeline(channel, pools: pools)
        timeline.kept = kept
        timeline.blocked = blocked
        self = timeline
    }

    /// The sets on at any time between two moments.
    static func sets(_ channel: LiveChannel, from start: Date, to end: Date, isEmpty: (Int) -> Bool = { _ in false }) -> Set<Int> {
        guard let rotation = channel.rotation else { return [0] }
        let turns = turns(channel, rotation, from: Int(start.timeIntervalSince1970), to: Int(end.timeIntervalSince1970))
        return Set(turns.compactMap { set(ofTurn: $0, rotation, isEmpty: isEmpty)?.number })
    }

    /// The same channel with other titles, carrying on from what's on at
    /// `now`. Sets whose titles are unchanged, or whose change another device
    /// has already dealt with, stay where they are.
    func changing(to pools: [Int: LivePool], now: Int) -> LiveTimeline {
        var channel = channel
        var kept: [LiveProgramme] = self.kept.filter { $0.end.timeIntervalSince1970 > Double(now) }
        let now = carryingOn(from: now)
        let onAir = channel.rotation.map { Self.turns(channel, $0, from: now, to: now + 1) }
        for (set, pool) in pools {
            guard let line = lines[set], line.pool.fingerprint != pool.fingerprint,
                  channel.positions[set]?.lineup != pool.fingerprint, !pool.isEmpty else { continue }
            var own = now, isOn = true
            if let rotation = channel.rotation, let onAir {
                // From its turn now, or the start of its next.
                let number = onAir.last { Self.set(ofTurn: $0, rotation, isEmpty: { _ in false })?.number == set }
                let turn = number ?? onAir.upperBound + floorDivide(set - onAir.upperBound, by: rotation.sets).remainder
                let begins = start(ofTurn: turn, rotation)
                isOn = number != nil
                own = max(now, begins) - begins + turn / rotation.sets * Self.ownTime(rotation)
            }
            let next = LiveLine.position(continuing: line, with: pool, at: own, onAir: isOn ? kept.last : nil)
            channel.positions[set] = next.position
            if isOn, kept.isEmpty {
                let until = channel.rotation == nil ? next.position.time : now + 1
                kept = programmes(from: Date(timeIntervalSince1970: TimeInterval(now)), to: Date(timeIntervalSince1970: TimeInterval(until)))
            }
        }
        var changed = LiveTimeline(channel, pools: pools)
        changed.kept = channel == self.channel ? self.kept : kept
        changed.blocked = blocked
        return changed
    }

    /// Another channel in place of this one, such as after Shuffle Again or a
    /// change of order: what's on plays out and the new one starts there.
    func handingOver(to channel: LiveChannel, pools: [Int: LivePool], now: Int) -> LiveTimeline {
        var channel = channel
        channel.positions = [:]
        let moment = Date(timeIntervalSince1970: TimeInterval(now)), last = carryingOn(from: now)
        var kept = programmes(from: moment, to: Date(timeIntervalSince1970: TimeInterval(last + 1)))
        if self.channel.rotation == nil, channel.rotation == nil, let line = lines[0], let pool = pools[0], !pool.isEmpty {
            let next = LiveLine.position(continuing: line, with: pool, at: last, onAir: self.kept.last { $0.end > moment })
            channel.positions[0] = next.position
            kept = programmes(from: moment, to: Date(timeIntervalSince1970: TimeInterval(next.position.time)))
        } else {
            channel.anchor = channel.anchor(startingAt: kept.last?.end ?? moment)
        }
        var changed = LiveTimeline(channel, pools: pools)
        changed.kept = kept
        changed.blocked = blocked
        return changed
    }
}

extension LiveChannel {
    /// How far into its first titles a new shuffled channel joins, so it's
    /// part-way in, as any channel is.
    private static let longestLead: UInt64 = 90 * 60

    /// When the first title began, in seconds since 1970. A series in order
    /// begins with its first episode at the anchor.
    var start: Int {
        let anchor = Int(anchor.timeIntervalSince1970.rounded(.down))
        return anchor - lead
    }

    private var lead: Int {
        source.kind == .series && options.playsInOrder ? 0 : Int(LiveHash.mix(seed) % Self.longestLead)
    }

    /// The anchor that has its first title start at `moment`.
    func anchor(startingAt moment: Date) -> Date { moment.addingTimeInterval(TimeInterval(lead)) }

    func position(ofSet set: Int) -> LivePosition {
        positions[set] ?? LivePosition(time: rotation == nil ? start : 0)
    }
}
