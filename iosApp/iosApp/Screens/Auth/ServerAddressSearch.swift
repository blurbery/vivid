import Foundation

/// Asks the address form's addresses for a server, in order of preference,
/// without waiting for a silent one to give up before asking the next.
///
/// - The next address is asked as soon as the latest one asked fails, or
///   after `headStart` without an answer from it.
/// - An address that answers wins at once when every address before it has
///   failed. Otherwise those before it get `grace` more to answer, and the
///   earliest that did wins. HTTPS comes first, so plain HTTP never wins
///   only for replying sooner.
/// - Once an address has answered, no later one is asked.
///
/// `ask` must only look: a losing address may answer too.
@MainActor
enum ServerAddressSearch {
    static let headStart: Duration = .seconds(2)
    static let grace: Duration = .seconds(3)

    typealias Pause = @Sendable (Duration) async -> Void

    private enum Event<Answer: Sendable>: Sendable {
        case replied(index: Int, Result<Answer, any Error>)
        case headStartOver(index: Int)
        case graceOver
    }

    /// The answer, or every address's error in the order given. Returning
    /// and cancelling both stop whatever is still being asked, without
    /// waiting for it: Silo's shared version check can't be cancelled.
    static func first<Answer: Sendable>(
        of addresses: [String],
        pause: @escaping Pause,
        ask: @escaping @MainActor @Sendable (String) async throws -> Answer
    ) async -> (answer: Answer?, failures: [(address: String, error: any Error)]) {
        let (events, report) = AsyncStream.makeStream(of: Event<Answer>.self)
        var running: [Task<Void, Never>] = []
        defer {
            running.forEach { $0.cancel() }
            report.finish()
        }
        var replies: [Result<Answer, any Error>?] = addresses.map { _ in nil }
        var asked = 0
        var inGrace = false

        func askNext() {
            guard asked < addresses.count else { return }
            let index = asked, address = addresses[asked]
            asked += 1
            running.append(Task {
                do {
                    let answer = try await ask(address)
                    report.yield(.replied(index: index, .success(answer)))
                } catch {
                    report.yield(.replied(index: index, .failure(error)))
                }
            })
            guard asked < addresses.count else { return }
            running.append(Task {
                await pause(headStart)
                report.yield(.headStartOver(index: index))
            })
        }

        /// The earliest address that has answered so far.
        func leader() -> (index: Int, answer: Answer)? {
            for (index, reply) in replies.enumerated() {
                if case .success(let answer)? = reply { return (index, answer) }
            }
            return nil
        }

        guard !addresses.isEmpty else { return (nil, []) }
        askNext()
        for await event in events {
            guard !Task.isCancelled else { break }
            switch event {
            case .replied(let index, let reply):
                replies[index] = reply
                if case .failure = reply, index == asked - 1, leader() == nil { askNext() }
            case .headStartOver(let index):
                if index == asked - 1, leader() == nil { askNext() }
            case .graceOver:
                return (leader()?.answer, [])
            }
            if let best = leader() {
                if replies[..<best.index].allSatisfy({ $0 != nil }) { return (best.answer, []) }
                guard !inGrace else { continue }
                inGrace = true
                running.append(Task {
                    await pause(grace)
                    report.yield(.graceOver)
                })
            } else {
                let failures = zip(addresses, replies).compactMap { address, reply -> (address: String, error: any Error)? in
                    guard case .failure(let error)? = reply else { return nil }
                    return (address, error)
                }
                if failures.count == addresses.count { return (nil, failures) }
            }
        }
        // Cancelled.
        return (nil, [])
    }
}
