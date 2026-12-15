import Foundation

/// Estimates how far each peer's clock is from this device's, NTP style.
///
/// A ping carries this device's send time `t0`; the peer answers with the
/// time it received the ping `t1` and the time it replied `t2`; the reply
/// arrives at `t3`. Then the round trip is `(t3 - t0) - (t2 - t1)` and the
/// peer's clock is ahead by `((t1 - t0) + (t2 - t3)) / 2`. Network delay is
/// uneven, so the estimate from the sample with the shortest round trip,
/// among the last few, is the one used. Until a peer has answered, its
/// clock is assumed to match: devices keep network time, so that is usually
/// within a fraction of a second already.
struct PrismClockSync: Sendable {
    struct Sample: Equatable, Sendable {
        var offset: Double
        var roundTrip: Double
    }

    /// Samples kept per peer.
    static let sampleLimit = 8
    /// A round trip longer than this says little about the clock, so it is
    /// dropped.
    static let maximumRoundTrip: Double = 5

    private var samples: [PrismPeerID: [Sample]] = [:]

    /// Records a pong and returns the sample it gave, or nil when it was
    /// unusable.
    @discardableResult
    mutating func record(
        peer: PrismPeerID,
        pingSentAt t0: Double,
        receivedAt t1: Double,
        repliedAt t2: Double,
        arrivedAt t3: Double
    ) -> Sample? {
        let roundTrip = (t3 - t0) - (t2 - t1)
        guard [t0, t1, t2, t3].allSatisfy(\.isFinite),
              t3 >= t0, t2 >= t1,
              roundTrip >= 0, roundTrip <= Self.maximumRoundTrip else { return nil }
        let sample = Sample(offset: ((t1 - t0) + (t2 - t3)) / 2, roundTrip: roundTrip)
        var list = samples[peer, default: []]
        list.append(sample)
        if list.count > Self.sampleLimit {
            list.removeFirst(list.count - Self.sampleLimit)
        }
        samples[peer] = list
        return sample
    }

    /// How far the peer's clock is ahead of this device's, in seconds.
    func offset(for peer: PrismPeerID) -> Double {
        bestSample(for: peer)?.offset ?? 0
    }

    /// The shortest recent round trip to the peer, when there is one.
    func roundTrip(for peer: PrismPeerID) -> Double? {
        bestSample(for: peer)?.roundTrip
    }

    func hasEstimate(for peer: PrismPeerID) -> Bool {
        !(samples[peer]?.isEmpty ?? true)
    }

    /// Converts a time on the peer's clock to this device's clock.
    func localTime(fromPeer peer: PrismPeerID, time: Double) -> Double {
        time - offset(for: peer)
    }

    mutating func forget(_ peer: PrismPeerID) {
        samples[peer] = nil
    }

    mutating func reset() {
        samples.removeAll()
    }

    private func bestSample(for peer: PrismPeerID) -> Sample? {
        samples[peer]?.min { $0.roundTrip < $1.roundTrip }
    }
}
