import Foundation

/// Asks the address form's addresses for a server, in order of preference,
/// overlapping their waits so silent ones don't add up.
///
/// - The next address is asked as soon as the latest one asked fails, or
///   after `headStart` without an answer from it.
/// - The earliest address that answers wins, however late it is: a later
///   answer waits until every address before it has failed, by its own time
///   limit if need be. HTTPS comes first, so plain HTTP wins only when HTTPS
///   doesn't work.
/// - Once an address has answered, no later one is asked.
@MainActor
enum ServerAddressSearch {
    static let headStart: Duration = .seconds(2)

    typealias Pause = @Sendable (Duration) async -> Void

    /// The answer, or every address's error in the order given. Without
    /// `overlaps` an address is asked only once the one before has failed.
    /// Returning and cancelling both stop whatever is still being asked,
    /// without waiting for it: Silo's shared version check can't be cancelled.
    static func first<Answer: Sendable>(
        of addresses: [String],
        overlaps: Bool,
        pause: @escaping Pause,
        ask: @escaping @MainActor @Sendable (String) async throws -> Answer
    ) async -> (answer: Answer?, failures: [(address: String, error: any Error)]) {
        guard !addresses.isEmpty, !Task.isCancelled else { return (nil, []) }
        // No reply means the address's head start is over.
        let (events, report) = AsyncStream.makeStream(of: (index: Int, reply: Result<Answer, any Error>?).self)
        var running: [Task<Void, Never>] = []
        defer {
            running.forEach { $0.cancel() }
            report.finish()
        }
        var replies: [Result<Answer, any Error>?] = addresses.map { _ in nil }
        var asked = 0
        var hasAnswer = false

        func askNext() {
            guard asked < addresses.count else { return }
            let index = asked, address = addresses[asked]
            asked += 1
            running.append(Task {
                // Silo's version check would go out even when cancelled.
                guard !Task.isCancelled else { return }
                do {
                    let answer = try await ask(address)
                    report.yield((index, .success(answer)))
                } catch {
                    report.yield((index, .failure(error)))
                }
            })
            guard overlaps, asked < addresses.count else { return }
            running.append(Task {
                await pause(headStart)
                report.yield((index, nil))
            })
        }

        askNext()
        for await (index, reply) in events {
            guard !Task.isCancelled else { break }
            if let reply {
                replies[index] = reply
                if case .success = reply { hasAnswer = true }
            }
            var failures: [(address: String, error: any Error)] = []
            for (address, reply) in zip(addresses, replies) {
                guard let reply else { break }
                switch reply {
                case .success(let answer): return (answer, [])
                case .failure(let error): failures.append((address, error))
                }
            }
            if failures.count == addresses.count { return (nil, failures) }
            if index == asked - 1, !hasAnswer { askNext() }
        }
        // Cancelled.
        return (nil, [])
    }
}
