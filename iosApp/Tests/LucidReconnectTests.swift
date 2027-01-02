// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import Network
import UIKit
import XCTest
@testable import Vivid

/// Lucid's own HTTP reader against a real loopback server that drops the
/// connection part-way through a file three times in a row, well after the
/// file has opened, as a flaky Wi-Fi connection does while the reader fills
/// its cache.
///
/// mpv's file reader (`stream_lavf`) turns FFmpeg's `reconnect` on by itself,
/// so a direct-play file resumes at the first byte it didn't get with or
/// without Vivid's `stream-lavf-o`. Vivid's option matters for server HLS,
/// which FFmpeg's HLS demuxer opens without mpv's file defaults; this
/// server doesn't keep connections alive, so it can't show that part.
@MainActor
final class LucidReconnectTests: XCTestCase {
    /// Past what opening the file reads, so the drops land in read-ahead.
    /// Three in a row, each 100 KB on from the last.
    private let cuts = [900_000, 1_000_000, 1_100_000]

    func testReaderResumesADroppedFileAtTheByteItReached() async throws {
        let media = try fixtureMedia()
        XCTAssertGreaterThan(media.count, cuts.last! + 100_000)
        // Every load, and Silo's direct path, which doesn't add Vivid's option.
        for directPath in [false, true] {
            let label = directPath ? "Silo direct path" : "every other load"
            let server = try DroppingMediaServer(media: media, cuts: cuts)
            let url = try await server.start()
            defer { server.stop() }
            var spec = try VividLoadSpec(directURL: url, headers: [:], startPosition: 0, audioOnly: true)
            spec.usesDirectTransport = directPath
            XCTAssertEqual(spec.options.reconnectsDroppedConnections, !directPath, label)

            let controller = try VividPlaybackController()
            let window = playbackWindow(for: controller.engine)
            defer { window.isHidden = true; window.rootViewController = nil }
            controller.setMuted(true)
            defer { controller.stop() }
            let epoch = controller.beginLoad(spec, shouldPlayWhenReady: false)
            try await controller.finishLoad(epoch)
            await waitForRequests(server, toInclude: "bytes=\(cuts.last!)-", seconds: 5)

            XCTAssertNil(controller.engine.errorInfo, label)
            for cut in cuts {
                XCTAssertTrue(server.ranges.contains("bytes=\(cut)-"),
                              "\(label) resumed at \(cut), requests: \(server.ranges)")
            }
        }
    }

    func testLucidFollowsMediaRedirectToAnotherPort() async throws {
        let media = try fixtureMedia()
        let target = try DroppingMediaServer(media: media, cuts: [])
        let destination = try await target.start()
        defer { target.stop() }
        let origin = try DroppingMediaServer(media: media, cuts: [], redirect: destination)
        let url = try await origin.start()
        defer { origin.stop() }
        let spec = try VividLoadSpec(directURL: url, headers: [:], startPosition: 0, audioOnly: true)
        XCTAssertFalse(spec.options.managedHTTPReader)
        let controller = try VividPlaybackController()
        let window = playbackWindow(for: controller.engine)
        defer { window.isHidden = true; window.rootViewController = nil }
        controller.setMuted(true)
        defer { controller.stop() }
        let epoch = controller.beginLoad(spec, shouldPlayWhenReady: false)
        try await controller.finishLoad(epoch)
        XCTAssertFalse(target.ranges.isEmpty)
        XCTAssertNil(controller.engine.errorInfo)
    }

    /// A recording's key goes in a header, and FFmpeg would take it along.
    func testALoadThatStaysOnItsServerFollowsNoRedirect() async throws {
        let media = try fixtureMedia()
        let target = try DroppingMediaServer(media: media, cuts: [])
        let destination = try await target.start()
        defer { target.stop() }
        let origin = try DroppingMediaServer(media: media, cuts: [], redirect: destination)
        let url = try await origin.start()
        defer { origin.stop() }
        let spec = try VividLoadSpec(directURL: url, headers: ["X-API-Key": "harbour-key"], startPosition: 0, audioOnly: true, followsRedirects: false)
        let controller = try VividPlaybackController()
        let window = playbackWindow(for: controller.engine)
        defer { window.isHidden = true; window.rootViewController = nil }
        controller.setMuted(true)
        defer { controller.stop() }
        let epoch = controller.beginLoad(spec, shouldPlayWhenReady: false)
        do {
            try await controller.finishLoad(epoch)
            XCTFail("It opened")
        } catch {}
        XCTAssertEqual(target.ranges, [], "nothing was asked of the other address")
    }

    // MARK: - Helpers

    private func fixtureMedia() throws -> Data {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "delayed_truehd_probe", withExtension: "mkv"))
        return try Data(contentsOf: url)
    }

    /// Read-ahead runs on after the load opens, so the request at the cut
    /// can come a moment later.
    private func waitForRequests(_ server: DroppingMediaServer, toInclude range: String, seconds: Double) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !server.ranges.contains(range), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private func playbackWindow(for engine: VividEngine) -> UIWindow {
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
        } else {
            window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        }
        let host = UIViewController()
        window.rootViewController = host
        host.view.addSubview(engine.surface)
        engine.surface.frame = host.view.bounds
        engine.surface.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        return window
    }
}

/// A loopback media server that answers ranged requests, except that the
/// responses running past each of `cuts`, in turn, stop there and close the
/// connection, as a dropped network does. It records
/// each request's `Range` value. Unchecked because its state is a plain
/// array and flag, only touched on `queue`.
private final class DroppingMediaServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "VividTests.droppingMedia")
    private let media: Data
    private var pendingCuts: [Int]
    private var connections: [NWConnection] = []
    private var recordedRanges: [String] = []

    /// The `Range` value of every request so far, or `none` for a request
    /// without one.
    var ranges: [String] { queue.sync { recordedRanges } }

    private let redirect: URL?

    init(media: Data, cuts: [Int], redirect: URL? = nil) throws {
        self.redirect = redirect
        self.media = media
        pendingCuts = cuts
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            // Only read and written on `queue`, so the continuation resumes once.
            nonisolated(unsafe) var waiting = true
            listener.stateUpdateHandler = { [weak self] state in
                guard let self, waiting else { return }
                switch state {
                case .ready:
                    guard let port = self.listener.port else { return }
                    waiting = false
                    continuation.resume(returning: URL(string: "http://127.0.0.1:\(port.rawValue)/media.mkv")!)
                case .failed(let error):
                    waiting = false
                    continuation.resume(throwing: error)
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { connection.cancel(); return }
                self.connections.append(connection)
                connection.start(queue: self.queue)
                self.receive(connection, accumulated: Data())
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        queue.sync {
            listener.cancel()
            connections.forEach { $0.cancel() }
            connections.removeAll()
        }
    }

    private func receive(_ connection: NWConnection, accumulated: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, complete, error in
            guard let self else { connection.cancel(); return }
            var request = accumulated
            if let data { request.append(data) }
            guard request.count <= 32_768, error == nil else { connection.cancel(); return }
            if let text = String(data: request, encoding: .utf8), text.contains("\r\n\r\n") {
                self.respond(connection, request: text)
            } else if complete {
                connection.cancel()
            } else {
                self.receive(connection, accumulated: request)
            }
        }
    }

    private func respond(_ connection: NWConnection, request: String) {
        let rangeLine = request.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("range:") }
        let rangeValue = rangeLine.map { $0.dropFirst("range:".count).trimmingCharacters(in: .whitespaces) }
        recordedRanges.append(rangeValue ?? "none")
        if let redirect {
            let headers = "HTTP/1.1 302 Found\r\nLocation: \(redirect.absoluteString)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(headers.utf8), completion: .contentProcessed { _ in connection.cancel() })
            return
        }
        var start = 0
        var end = media.count - 1
        if let rangeValue {
            let bounds = rangeValue.dropFirst("bytes=".count).split(separator: "-", omittingEmptySubsequences: false)
            guard rangeValue.lowercased().hasPrefix("bytes="), bounds.count == 2,
                  let lower = Int(bounds[0]), lower >= 0, lower < media.count else {
                let headers = "HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */\(media.count)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(headers.utf8), completion: .contentProcessed { _ in connection.cancel() })
                return
            }
            start = lower
            end = min(Int(bounds[1]) ?? end, end)
        }
        let status = rangeValue == nil ? "200 OK" : "206 Partial Content"
        let contentRange = rangeValue == nil ? "" : "Content-Range: bytes \(start)-\(end)/\(media.count)\r\n"
        let headers = "HTTP/1.1 \(status)\r\nContent-Type: application/octet-stream\r\nAccept-Ranges: bytes\r\n\(contentRange)Content-Length: \(end - start + 1)\r\nConnection: close\r\n\r\n"
        // A response that starts mid-file and runs past the next cut
        // promises the whole range but stops at the cut. The reader reads
        // the header from byte 0, seeks to the index at the end and plays
        // from the first cluster, so those are the responses it reads through.
        var bodyEnd = end + 1
        if let cut = pendingCuts.first, start > 0, start < cut, cut < bodyEnd {
            pendingCuts.removeFirst()
            bodyEnd = cut
        }
        let response = Data(headers.utf8) + media.subdata(in: start..<bodyEnd)
        connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
    }
}
