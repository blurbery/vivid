import Foundation
import Network

/// Where an HLS playlist is really kept, and how long its pieces are.
///
/// Lucid asks for a playlist twice: to see what it is, and to read it. A
/// service that starts a stream for each request counts two, and turns the
/// second away when the account allows one. The address it redirects to
/// belongs to one stream, however often it's read. So Vivid asks where that is
/// itself, and gives Lucid the answer. How far behind live to start depends on
/// the pieces, and Lucid has to be told before it opens.
///
/// It asks over a plain connection. The system writes the whole address of a
/// `URLSession` request in its own log, and this one has a password in it.
enum LiveBroadcastAddress {
    struct Kept: Equatable {
        var address: URL
        var playlist: LiveBroadcastPlaylist
    }

    /// The status it was refused with, nil when nothing answered.
    struct Refusal: Error, Equatable { let status: Int? }

    static func settle(_ address: URL, agent: String?, within limit: TimeInterval = 12) async -> Result<Kept, Refusal> {
        var place = address
        let deadline = Date().addingTimeInterval(limit)
        // A redirect to a redirect to the playlist.
        for _ in 0..<4 {
            let whole = await read(place, agent: agent, within: deadline.timeIntervalSinceNow)
            switch answer(String(decoding: whole.prefix(32_768), as: UTF8.self), to: place) {
            case .success(let next) where next != place: place = next
            case .success: return .success(Kept(address: place, playlist: LiveBroadcastPlaylist(String(decoding: body(of: whole), as: UTF8.self))))
            case .failure(let refusal): return .failure(refusal)
            }
            if Task.isCancelled { break }
        }
        return .failure(Refusal(status: nil))
    }

    private static func read(_ address: URL, agent: String?, within limit: TimeInterval) async -> Data {
        guard limit > 0, let parts = URLComponents(url: address, resolvingAgainstBaseURL: true), let name = address.host,
              let shown = parts.host else { return Data() }
        let isSecure = parts.scheme?.lowercased() == "https"
        guard let port = NWEndpoint.Port(rawValue: UInt16(clamping: parts.port ?? (isSecure ? 443 : 80))) else { return Data() }
        let path = (parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath)
            + (parts.percentEncodedQuery.map { "?" + $0 } ?? "")
        let request = "GET \(path) HTTP/1.1\r\nHost: \(shown)\(parts.port.map { ":\($0)" } ?? "")\r\n"
            + "User-Agent: \(agent ?? "libmpv")\r\nAccept: */*\r\nConnection: close\r\n\r\n"
        let connection = NWConnection(host: NWEndpoint.Host(name), port: port, using: isSecure ? .tls : .tcp)
        return await withTaskCancellationHandler {
            await Reader(connection).read(after: Data(request.utf8), within: limit)
        } onCancel: {
            connection.cancel()
        }
    }

    /// What the first lines of an answer say: this address, or another.
    static func answer(_ text: String, to address: URL) -> Result<URL, Refusal> {
        let lines = text.components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        guard first.count > 1, first[0].hasPrefix("HTTP/"), let status = Int(first[1]) else { return .failure(Refusal(status: nil)) }
        switch status {
        case 200..<300: return .success(address)
        case 300..<400:
            let field = lines.first { $0.lowercased().hasPrefix("location:") }
            let place = field?.dropFirst("location:".count).trimmingCharacters(in: .whitespaces)
            let kept = place.flatMap { URL(string: $0, relativeTo: address)?.absoluteURL }
            guard let kept, ["http", "https"].contains(kept.scheme?.lowercased() ?? "") else { return .failure(Refusal(status: nil)) }
            return .success(kept)
        default: return .failure(Refusal(status: status))
        }
    }

    /// What an answer carries, without its first lines. One sent in chunks has
    /// a length before each, and a chunk can end in the middle of a word.
    /// Stops once it has `enough`.
    static func body(of answer: Data, enough: Int = .max) -> Data {
        guard let gap = answer.range(of: Data("\r\n\r\n".utf8)) else { return Data() }
        let head = String(decoding: answer[..<gap.lowerBound], as: UTF8.self).lowercased()
        var rest = answer[gap.upperBound...]
        let isChunked = head.components(separatedBy: "\r\n").contains { $0.hasPrefix("transfer-encoding:") && $0.contains("chunked") }
        guard isChunked else { return Data(rest) }
        var whole = Data()
        while whole.count < enough, let end = rest.range(of: Data("\r\n".utf8)) {
            // Anything after a semicolon is the server's own note.
            let length = String(decoding: rest[..<end.lowerBound], as: UTF8.self).prefix { $0.isHexDigit }
            guard let count = Int(length, radix: 16), count > 0 else { break }
            rest = rest[end.upperBound...]
            whole += rest.prefix(count)
            // Its own line end comes after it.
            rest = rest.dropFirst(min(count, rest.count)).dropFirst(2)
        }
        return whole
    }

    /// Whether the answer so far is all that's wanted of it. A playlist is
    /// read to its end. Of anything else, only the first lines matter.
    static func isWhole(_ answer: Data) -> Bool {
        guard let gap = answer.range(of: Data("\r\n\r\n".utf8)) else { return answer.count > 32_768 }
        let head = String(decoding: answer[..<gap.lowerBound], as: UTF8.self).lowercased()
        guard head.split(separator: " ").dropFirst().first?.first == "2" else { return true }
        let body = answer[gap.upperBound...]
        let isOver = body.suffix(7) == Data("\r\n0\r\n\r\n".utf8)
        // Some services call a playlist text, so its first word decides, which
        // a chunk can end in the middle of.
        let start = Self.body(of: answer, enough: 64)
        guard start.count >= 16 else { return isOver }
        guard start.prefix(64).range(of: Data("#EXTM3U".utf8)) != nil else { return true }
        let field = head.components(separatedBy: "\r\n").first { $0.hasPrefix("content-length:") }
        if let length = field.flatMap({ Int($0.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) }) {
            return body.count >= length
        }
        return body.count > 262_144 || isOver
    }

    /// Reads an answer as far as it's wanted and hangs up. Unchecked:
    /// everything it changes is only touched on `queue`.
    private final class Reader: @unchecked Sendable {
        /// A playlist that starts and never says it's over.
        private static let longestBody: TimeInterval = 1.5

        private let connection: NWConnection
        private let queue = DispatchQueue(label: "com.blurbery.vivid.live-address")
        private var text = Data()
        private var isTimed = false
        private var waiting: CheckedContinuation<Data, Never>?

        init(_ connection: NWConnection) { self.connection = connection }

        /// Empty when nothing answered in time.
        func read(after request: Data, within limit: TimeInterval) async -> Data {
            await withCheckedContinuation { continuation in
                queue.async { [self] in
                    waiting = continuation
                    connection.stateUpdateHandler = { [self] state in
                        switch state {
                        case .ready:
                            connection.send(content: request, completion: .contentProcessed { _ in })
                            readOn()
                        case .waiting, .failed, .cancelled: finish()
                        default: break
                        }
                    }
                    connection.start(queue: queue)
                    queue.asyncAfter(deadline: .now() + limit) { [self] in finish() }
                }
            }
        }

        private func readOn() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [self] data, _, isOver, error in
                text.append(data ?? Data())
                if isOver || error != nil || LiveBroadcastAddress.isWhole(text) { return finish() }
                if !isTimed, text.range(of: Data("\r\n\r\n".utf8)) != nil {
                    isTimed = true
                    queue.asyncAfter(deadline: .now() + Self.longestBody) { [self] in finish() }
                }
                readOn()
            }
        }

        private func finish() {
            guard let waiting else { return }
            self.waiting = nil
            connection.stateUpdateHandler = nil
            connection.cancel()
            waiting.resume(returning: text)
        }
    }
}
