import Foundation

/// What to do when a channel's past won't open, or stops. Kept apart from the
/// rules for a live channel, which differ: a service that refuses a programme
/// usually doesn't have it, and a stream that ends has only run out.
struct LiveArchiveTries: Equatable, Sendable {
    enum Trouble: Equatable, Sendable {
        /// It played this much that was new, and ended or broke.
        case stopped(after: TimeInterval)
        case refused(Int)
        /// No answer, or nothing that could be played.
        case wontOpen
        case noAddress
    }

    enum Reason: Equatable, Sendable {
        /// The service doesn't have it.
        case gone
        /// The account is in use, or not let in.
        case busy
        /// The service has a fault.
        case fault
        case noAddress
    }

    enum Step: Equatable, Sendable {
        /// `usesOtherName`: under the other of Vivid's two player names.
        case ask(after: TimeInterval, usesOtherName: Bool = false)
        case stop(Reason)
    }

    /// Seconds to wait each time the account is busy, and after a fault or a
    /// stream that stopped at once.
    let busyWaits: [TimeInterval]
    let waits: [TimeInterval]
    /// Playing this long earns every try back.
    let steadyPlay: TimeInterval

    /// Which of the service's forms of address to ask with. The one that
    /// worked is kept for the channel's next stretch.
    private(set) var form = 0
    private var refused: Set<Int> = []
    private var wasBusy = false
    private var hadFault = false
    private var busyTries = 0
    private var tries = 0
    private var triedOtherName = false
    /// The furthest moment any stream has played to.
    private var furthest: Date?

    init(busyWaits: [TimeInterval], waits: [TimeInterval], steadyPlay: TimeInterval) {
        self.busyWaits = busyWaits
        self.waits = waits
        self.steadyPlay = steadyPlay
    }

    /// Every try back, for another moment. The form that worked stays first.
    mutating func startAgain() {
        let form = form
        self = LiveArchiveTries(busyWaits: busyWaits, waits: waits, steadyPlay: steadyPlay)
        self.form = form
    }

    /// How much of `played` the viewer hadn't seen, now that it has stopped at
    /// `place`. A service can have only the start of a programme, and send
    /// that again each time it's asked for the minute it stopped in.
    mutating func isNew(_ played: TimeInterval, upTo place: Date) -> TimeInterval {
        let new = furthest.map { min(played, max(0, place.timeIntervalSince($0))) } ?? played
        furthest = max(furthest ?? place, place)
        return new
    }

    /// - Parameters:
    ///   - forms: How many forms of address there are.
    ///   - isAtEdge: The moment is about as old as the service keeps.
    mutating func next(after trouble: Trouble, forms: Int, isAtEdge: Bool) -> Step {
        switch trouble {
        case .noAddress: return .stop(.noAddress)
        case .stopped(let played):
            guard played < steadyPlay else {
                let furthest = furthest
                startAgain()
                self.furthest = furthest
                return .ask(after: 0)
            }
            return again(.gone)
        case .refused(let status) where [423, 429, 458].contains(status): return wait()
        case .refused(let status) where [401, 403].contains(status) && !isAtEdge:
            wasBusy = true
            guard triedOtherName else {
                triedOtherName = true
                return .ask(after: busyWaits.first ?? 0, usesOtherName: true)
            }
            return otherForm(of: forms)
        case .refused(let status) where status >= 500:
            hadFault = true
            if forms > 0 { form = (form + 1) % forms }
            return again(.fault)
        case .refused, .wontOpen: return otherForm(of: forms)
        }
    }

    private mutating func wait() -> Step {
        guard busyTries < busyWaits.count else { return .stop(.busy) }
        defer { busyTries += 1 }
        return .ask(after: busyWaits[busyTries])
    }

    private mutating func again(_ reason: Reason) -> Step {
        guard tries < waits.count else { return .stop(reason) }
        defer { tries += 1 }
        return .ask(after: waits[tries])
    }

    /// Each form has its turn at once. One that was refused isn't asked again.
    private mutating func otherForm(of forms: Int) -> Step {
        guard forms > 0 else { return .stop(.gone) }
        form %= forms
        refused.insert(form)
        guard let next = (1..<max(2, forms)).map({ (form + $0) % forms }).first(where: { !refused.contains($0) }) else {
            form = 0
            return .stop(wasBusy ? .busy : hadFault ? .fault : .gone)
        }
        form = next
        return .ask(after: 0)
    }
}
