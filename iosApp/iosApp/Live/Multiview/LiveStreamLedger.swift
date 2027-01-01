import Foundation

/// Whose streams multiview has open, and how many more each account may have.
///
/// It counts by account and never by playlist: two playlists can be the same
/// login. Plain values, so all of it can be tested.
struct LiveStreamLedger: Sendable {
    /// A server and username (`LiveBroadcastFeed.account`). Not to be logged or
    /// shown.
    typealias Account = [String]

    private struct Stream: Sendable {
        let id: String
        let account: Account
        /// When it was asked for. Nil for one that was already on, or is only
        /// being opened again.
        var asked: TimeInterval?
        /// The same, and later when its first picture came. Coming back after a
        /// drop doesn't make it new again.
        var fresh: TimeInterval?
        var hasShown = false
        /// Until its service has been asked, it can't have ended another.
        var hasAsked = false
        /// When its service was last asked for it, and when it last stopped.
        var lastAsked: TimeInterval
        var stopped: TimeInterval?
    }

    /// Two streams that keep ending each other, as an account does that allows
    /// fewer than it says.
    private struct Feud: Sendable {
        /// The one that was ended last.
        var victim: String
        var at: TimeInterval
    }

    /// A service goes on counting an HLS viewer for this long after they've
    /// gone.
    static let lingers: TimeInterval = 10
    /// A stream that's lost this soon after another opened was cut off for it.
    static let cutOff: TimeInterval = 5
    /// An HLS channel's last piece can have come this long before it was.
    private static let piece: TimeInterval = 7
    /// What an endless stream sends is looked for once a second. One that had
    /// stopped longer before than this wasn't ended by the other.
    private static let glance: TimeInterval = 1.5

    private var streams: [Stream] = []
    private var leaving: [(account: Account, until: TimeInterval)] = []
    /// What accounts turned out to allow, where that's less than they say, or
    /// they say nothing. Kept until Vivid closes.
    private var learned: [Account: Int] = [:]
    /// The same by a guess that can be wrong, for this multiview only.
    private var suspected: [Account: Int] = [:]
    private var feuds: [Account: Feud] = [:]
    /// The two have to end each other again within this long to be at it.
    private static let feudLasts: TimeInterval = 60

    /// How many streams the account may have open. Nil when nobody has said,
    /// and then there's no limit to keep to.
    func allowed(_ account: Account, saying said: Int?) -> Int? {
        [said, learned[account], suspected[account]].compactMap { $0 }.min()
    }

    func open(on account: Account, besides id: String? = nil) -> Int {
        streams.count { $0.account == account && $0.id != id }
    }

    func isOpen(_ id: String) -> Bool { streams.contains { $0.id == id } }

    /// Whether `id` may have a stream as well as what's open.
    func hasRoom(for id: String, on account: Account, saying said: Int?) -> Bool {
        allowed(account, saying: said).map { open(on: account, besides: id) < $0 } ?? true
    }

    /// How many the account allows `id`, itself and any to spare, with the
    /// others taken off. Nil when nobody has said.
    func share(of id: String, on account: Account, saying said: Int?) -> Int? {
        allowed(account, saying: said).map { max(1, $0 - open(on: account, besides: id)) }
    }

    /// The HLS viewers who have gone and whom the service still counts.
    func lingering(on account: Account, at now: TimeInterval) -> Int {
        leaving.count { $0.account == account && $0.until > now }
    }

    /// How long until the service has stopped counting enough of the HLS
    /// viewers who have gone for `id` to have its stream.
    mutating func wait(for id: String, on account: Account, saying said: Int?, at now: TimeInterval) -> TimeInterval {
        leaving.removeAll { $0.until <= now }
        guard let allowed = allowed(account, saying: said) else { return 0 }
        let gone = leaving.filter { $0.account == account }.map(\.until).sorted()
        let tooMany = open(on: account, besides: id) + gone.count + 1 - allowed
        guard tooMany > 0, !gone.isEmpty else { return 0 }
        return gone[min(tooMany, gone.count) - 1] - now
    }

    // MARK: What happens

    /// `isNew` for one the viewer has just added, and not one that was on
    /// already.
    mutating func opens(_ id: String, on account: Account, isNew: Bool, at now: TimeInterval) {
        streams.removeAll { $0.id == id }
        streams.append(Stream(id: id, account: account, asked: isNew ? now : nil, fresh: isNew ? now : nil, lastAsked: now))
    }

    mutating func showedPicture(_ id: String, at now: TimeInterval) {
        guard let place = streams.firstIndex(where: { $0.id == id }), !streams[place].hasShown else { return }
        if streams[place].fresh != nil { streams[place].fresh = now }
        streams[place].hasShown = true
    }

    /// Its service is about to be asked for it, for the first time or again.
    mutating func asks(_ id: String, at now: TimeInterval) {
        guard let place = streams.firstIndex(where: { $0.id == id }) else { return }
        if !streams[place].hasAsked, !streams[place].hasShown, streams[place].fresh != nil { (streams[place].asked, streams[place].fresh) = (now, now) }
        streams[place].hasAsked = true
        streams[place].lastAsked = now
    }

    /// Multiview is over. What was only suspected is given another chance.
    mutating func forgetSuspicions() {
        suspected = [:]
        feuds = [:]
    }

    /// `wasHLS` for one the service goes on counting.
    mutating func closed(_ id: String, wasHLS: Bool, at now: TimeInterval) {
        guard let place = streams.firstIndex(where: { $0.id == id }) else { return }
        let stream = streams.remove(at: place)
        if wasHLS { leaving.append((stream.account, now + Self.lingers)) }
    }

    /// A stream that was playing was lost by itself, and the last of it came at
    /// `stopped`. Answers with the one that
    /// the service cut it off for, when another has only just opened on the
    /// same account. That one has to go, and the account allows one fewer than
    /// were open.
    mutating func lost(_ id: String, at stopped: TimeInterval, isHLS: Bool = false) -> String? {
        guard let place = streams.firstIndex(where: { $0.id == id }) else { return nil }
        defer { streams[place].stopped = stopped }
        let stream = streams[place]
        let newer = streams.last { other in
            guard other.id != id, other.account == stream.account, other.hasAsked, let asked = other.asked, let fresh = other.fresh else { return false }
            return stopped > asked - (isHLS ? Self.piece : Self.glance) && stopped <= fresh + Self.cutOff
        }
        guard let newer else { return feud(over: stream, at: stopped) }
        // One that was itself only just added says nothing of the others.
        if let fresh = stream.fresh, let later = newer.fresh, fresh >= later { return feud(over: stream, at: stopped) }
        learned[stream.account] = max(1, open(on: stream.account) - 1)
        return newer.id
    }

    /// Neither is new, but each ends as the other comes back: the other stopped
    /// when this one was asked for, and this one when the other was. Seen twice
    /// running, with the two changing places, it's the account and not the line.
    /// A line that drops stops both together.
    ///
    /// Answers with whichever of the two was added last.
    private mutating func feud(over stream: Stream, at stopped: TimeInterval) -> String? {
        let other = streams.last { other in
            guard other.id != stream.id, other.account == stream.account, let gone = other.stopped, abs(gone - stopped) > 0.3 else { return false }
            return other.lastAsked > stream.lastAsked && isTogether(gone, stream.lastAsked) && isTogether(stopped, other.lastAsked)
        }
        guard let other else { return nil }
        defer { feuds[stream.account] = Feud(victim: stream.id, at: stopped) }
        guard let last = feuds[stream.account], last.victim == other.id, stopped - last.at <= Self.feudLasts else { return nil }
        suspected[stream.account] = max(1, open(on: stream.account) - 1)
        return (stream.asked ?? 0) >= (other.asked ?? 0) ? stream.id : other.id
    }

    /// One stopped for the other, as near as can be told: an HLS channel's last
    /// piece can have come well before.
    private func isTogether(_ stopped: TimeInterval, _ asked: TimeInterval) -> Bool {
        stopped > asked - Self.piece && stopped <= asked + Self.cutOff
    }
}
