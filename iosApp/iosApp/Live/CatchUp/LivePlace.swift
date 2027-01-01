import Foundation

/// Where a viewer who isn't at live has got to, as a time on the clock.
///
/// It's the moment asked for plus what has played since. A stream's own
/// length says nothing, and its own clock can start anywhere and jump.
struct LivePlaceClock: Equatable, Sendable {
    /// The moment of the channel that's on the screen.
    private(set) var moment: Date
    /// The stream's own time then, nil until it has one.
    private(set) var stream: Double?
    /// The stream's time a seek is on its way to.
    private var landing: Double?
    /// Its time as that seek began.
    private var leaving: Double?

    init(moment: Date, stream: Double? = nil) {
        self.moment = moment
        self.stream = stream
    }

    /// The stream's clock moved. A step back, or a big one, is the stream's
    /// own jump and not time that has played.
    mutating func moved(to time: Double) {
        guard time.isFinite else { return }
        if let landing {
            // Where it was is still reported until the seek lands.
            guard abs(time - landing) < 1.5, leaving.map({ abs(time - landing) <= abs(time - $0) }) ?? true else { return }
            self.landing = nil
            moment += time - landing
        } else if let stream, time > stream, time - stream < 5 {
            moment += time - stream
        }
        stream = time
    }

    /// Goes to `date` in the same stream. The stream's time to seek to, nil
    /// before it has one.
    mutating func seek(to date: Date) -> Double? {
        guard let time = time(at: date) else { return nil }
        landing = time
        leaving = stream
        stream = time
        moment = date
        return time
    }

    /// The seek is over, wherever the stream says it landed.
    mutating func landed(at time: Double) {
        guard let landing, time.isFinite else { return }
        self.landing = nil
        moment += time - landing
        stream = time
    }

    func time(at date: Date) -> Double? { stream.map { $0 + date.timeIntervalSince(moment) } }
    func date(at time: Double) -> Date? { stream.map { moment + (time - $0) } }
}

/// What the engine holds of a stream, from its own report.
struct LiveHeld: Equatable, Sendable {
    /// Ahead of the picture.
    var bytes = 0
    var end: Double?
    /// No more of it is coming.
    var isOver = false
    /// How often the engine has asked its server for another part.
    var asks = 0
    /// What it can go to without asking for anything.
    var ranges: [ClosedRange<Double>] = []

    init(_ state: [String: Any]) {
        func number(_ value: Any?) -> Double? { (value as? NSNumber).map(\.doubleValue).flatMap { $0.isFinite ? $0 : nil } }
        bytes = number(state["fw-bytes"]).map { Int(max(0, $0)) } ?? 0
        end = number(state["cache-end"])
        isOver = state["eof"] as? Bool ?? false
        asks = number(state["debug-low-level-seeks"]).map { Int($0) } ?? 0
        ranges = (state["seekable-ranges"] as? [[String: Any]] ?? []).compactMap { range in
            guard let start = number(range["start"]), let end = number(range["end"]), start <= end else { return nil }
            return start...end
        }
    }

    /// The stretch round `time` that a seek is sure to find. A seek the engine
    /// doesn't hold never finishes, and an exact one starts looking half a
    /// second before its place.
    func reachable(around time: Double) -> ClosedRange<Double>? {
        guard let range = ranges.first(where: { $0.lowerBound - 2 <= time && time <= $0.upperBound + 2 }),
              range.upperBound - range.lowerBound > 2.5 else { return nil }
        return (range.lowerBound + 1)...(range.upperBound - 1)
    }
}

/// How much more of a channel there's room for while it's paused.
struct LiveRoom: Equatable, Sendable {
    /// Nothing more for this long is a line that has dropped, a server that
    /// has hung up, or Vivid having been stopped meanwhile. HLS can come in
    /// pieces of ten seconds and more.
    static let quiet: TimeInterval = 30

    let bytes: Int
    private let asks: Int
    /// There's no more room, or nothing more is coming.
    private(set) var hasRunOut = false
    /// The stream's time where what it held then stops.
    private(set) var end: Double?
    private var last: Double?
    private var grewAt: TimeInterval?

    init(bytes: Int, asks: Int = 0) {
        self.bytes = bytes
        self.asks = asks
    }

    /// The engine went back to the server, and what it held went with it. It
    /// does on a return from Control Centre where a server says that parts of
    /// a channel can be asked for, which for a live one is never true.
    func wasLost(_ held: LiveHeld) -> Bool { held.asks > asks }

    /// Another pause begins. What was noticed in the one before is old.
    mutating func pausedAgain() { grewAt = nil }

    /// Called about once a second while it's paused.
    mutating func take(_ held: LiveHeld, at time: TimeInterval) {
        guard !hasRunOut else { return }
        if grewAt == nil || held.end != last {
            last = held.end
            // A long gap between two looks is a gap in what was kept too.
            if let grewAt, time - grewAt > Self.quiet { return runOut(held) }
            grewAt = time
        }
        if held.isOver || held.bytes >= bytes || time - (grewAt ?? time) > Self.quiet { runOut(held) }
    }

    private mutating func runOut(_ held: LiveHeld) {
        hasRunOut = true
        end = held.end
    }
}

/// How a jump on a channel is made.
enum LiveJump: Equatable, Sendable {
    /// This close to now a service may not have it yet, so it's live.
    static let joinsLive: TimeInterval = 120

    /// The engine still has it.
    case held(Date)
    /// The service is asked for it.
    case past(Date)
    case live
    /// There's nowhere to go.
    case stay

    /// - Parameters:
    ///   - place: The moment on the screen now.
    ///   - held: What the engine can go to by itself.
    ///   - reach: How far back the service has the channel, nil for not at all.
    static func way(to target: Date, from place: Date, now: Date, held: ClosedRange<Date>?, reach: TimeInterval?) -> LiveJump {
        let isForward = target > place
        if isForward, now.timeIntervalSince(target) < 2 { return .live }
        if let held, held.contains(target) { return .held(target) }
        if let reach {
            let target = max(target, now - reach)
            if abs(target.timeIntervalSince(place)) < 1 { return .stay }
            if now.timeIntervalSince(target) >= joinsLive { return .past(target) }
        }
        if isForward { return .live }
        // Going back, and too close to now to ask for: as near as it can be.
        if let held, place.timeIntervalSince(held.lowerBound) > 1 { return .held(held.lowerBound) }
        let nearest = now - joinsLive
        guard let reach, reach > joinsLive, place.timeIntervalSince(nearest) > 1 else { return .stay }
        return .past(nearest)
    }
}

extension LiveArchiveSpan {
    /// What to ask for to play on from `place`: to the end of what's on then
    /// and five minutes more, as programmes run late, from a whole minute.
    static func stretch(from place: Date, programmeEnds end: Date?) -> LiveArchiveSpan {
        func minutes(_ date: Date) -> Double { date.timeIntervalSince1970 / 60 }
        let start = Date(timeIntervalSince1970: minutes(place).rounded(.down) * 60)
        let wanted = (end.flatMap { $0 > place ? $0 : nil } ?? place + 3_600) + 300
        let whole = Date(timeIntervalSince1970: minutes(wanted).rounded(.up) * 60)
        return LiveArchiveSpan(start: start, end: min(whole, start + 12 * 3_600), from: place > start ? place : nil)
    }
}

/// Where the viewer is on a channel, for the controls. It changes about once a
/// second, in whole seconds.
struct LiveStanding: Equatable, Sendable {
    /// The moment of the channel on the screen, or the one the viewer's
    /// presses have got to. The channel has been broadcast as far as `now`.
    var moment: Date
    var now: Date
    /// It's playing as it's broadcast. False once it has been paused.
    var isLive: Bool
    /// Seconds in hand after the picture.
    var held: TimeInterval = 0
    /// How far back its past can be played, nil when it has none.
    var reach: TimeInterval?

    var behind: TimeInterval { isLive ? 0 : max(0, now.timeIntervalSince(moment)) }
    var oldest: Date? { reach.map { now - $0 } }
}
