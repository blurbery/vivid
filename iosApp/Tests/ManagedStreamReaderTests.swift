import Synchronization
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// A scripted origin. Each request is answered by `respond`, which sees the
/// request and its index and returns a status, headers and body, optionally
/// cutting the connection after `dropAfter` bytes.
private final class ScriptedOrigin: URLProtocol {
    struct Reply {
        var status = 206
        var headers: [String: String] = [:]
        var body = Data()
        var dropAfter: Int?
        var delay: TimeInterval = 0
        var redirect: URL?
    }

    // Requests run concurrently with test assertions. Snapshot the array
    // under the same lock that serialises the scripted replies.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: ((URLRequest, Int) -> Reply)?
    nonisolated(unsafe) private static var recorded: [URLRequest] = []
    nonisolated(unsafe) private static var active = 0
    nonisolated(unsafe) private static var peak = 0
    nonisolated(unsafe) private static var epoch = 0

    static var requests: [URLRequest] {
        get { lock.withLock { recorded } }
        set { lock.withLock { recorded = newValue } }
    }

    static var respond: ((URLRequest, Int) -> Reply)? {
        get { lock.withLock { handler } }
        set { lock.withLock { handler = newValue } }
    }

    static var peakActive: Int { lock.withLock { peak } }

    static func reset() {
        lock.withLock {
            epoch += 1
            recorded = []
            handler = nil
            active = 0
            peak = 0
        }
    }

    private static func finished(_ generation: Int) {
        lock.withLock { if generation == epoch { active -= 1 } }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private let isStopped = Mutex(false)
    private var stopped: Bool { isStopped.withLock { $0 } }

    override func startLoading() {
        Self.lock.lock()
        let generation = Self.epoch
        let index = Self.recorded.count
        Self.recorded.append(request)
        let reply = Self.handler?(request, index) ?? Reply(status: 500)
        Self.active += 1
        Self.peak = max(Self.peak, Self.active)
        Self.lock.unlock()
        // A delayed reply goes out from a global queue on purpose. URLProtocol
        // isn't Sendable, so the capture opts out of the check.
        nonisolated(unsafe) let origin = self
        let deliver: @Sendable () -> Void = {
            defer { ScriptedOrigin.finished(generation) }
            if let target = reply.redirect, let url = origin.request.url,
               let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1",
                                              headerFields: ["Location": target.absoluteString]) {
                origin.client?.urlProtocol(origin, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
                origin.client?.urlProtocolDidFinishLoading(origin)
                return
            }
            guard !origin.stopped, let url = origin.request.url,
                  let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1",
                                                 headerFields: reply.headers) else { return }
            origin.client?.urlProtocol(origin, didReceive: response, cacheStoragePolicy: .notAllowed)
            if let dropAfter = reply.dropAfter {
                // Let the received bytes reach the reader before the drop, as
                // they would from a real socket.
                origin.client?.urlProtocol(origin, didLoad: reply.body.prefix(dropAfter))
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) {
                    guard !origin.stopped else { return }
                    origin.client?.urlProtocol(origin, didFailWithError: URLError(.networkConnectionLost))
                }
                return
            }
            // Deliver in several chunks like a real socket.
            var offset = 0
            while offset < reply.body.count {
                let end = min(reply.body.count, offset + 64 * 1024)
                origin.client?.urlProtocol(origin, didLoad: reply.body.subdata(in: offset..<end))
                offset = end
            }
            origin.client?.urlProtocolDidFinishLoading(origin)
        }
        if reply.delay > 0 {
            DispatchQueue.global().asyncAfter(deadline: .now() + reply.delay, execute: deliver)
        } else {
            deliver()
        }
    }

    override func stopLoading() { isStopped.withLock { $0 = true } }
}

/// The device's uptime, plus time a test says the app spent suspended.
private final class JumpingClock: Sendable {
    private let away = Mutex(0.0)
    var now: Double { ProcessInfo.processInfo.systemUptime + away.withLock { $0 } }
    func jump(by seconds: Double) { away.withLock { $0 += seconds } }
}

final class ManagedStreamReaderTests: XCTestCase {
    private let url = URL(string: "https://silo.example/api/v2/stream/session")!
    private var file = Data()
    private var session: URLSession!

    override func setUp() {
        super.setUp()
        file = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
        ScriptedOrigin.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ScriptedOrigin.self]
        session = URLSession(configuration: configuration)
    }

    override func tearDown() {
        session.invalidateAndCancel()
        ScriptedOrigin.respond = nil
        super.tearDown()
    }

    /// The first byte of a request's `Range`.
    private func offset(of request: URLRequest) -> Int {
        bounds(of: request).start
    }

    /// The bytes a request's `Range` asks for: `bytes=a-b`, or `bytes=a-`.
    private func bounds(of request: URLRequest) -> (start: Int, end: Int?) {
        let range = request.value(forHTTPHeaderField: "Range") ?? "bytes=0-"
        let parts = range.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
        return (Int(parts.first ?? "") ?? 0, parts.count > 1 ? Int(parts[1]) : nil)
    }

    /// A correct 206 for whatever range was asked.
    private func ranged(_ request: URLRequest, etag: String = "\"v1\"") -> ScriptedOrigin.Reply {
        let (start, last) = bounds(of: request)
        let end = min(file.count, (last ?? file.count - 1) + 1)
        return ScriptedOrigin.Reply(
            status: 206,
            headers: ["Content-Range": "bytes \(start)-\(end - 1)/\(file.count)", "ETag": etag,
                      "Content-Length": "\(end - start)"],
            body: file.subdata(in: start..<end))
    }

    private func makeReader(headers: [String: String] = ["Authorization": "Bearer old"],
                            refresh: @escaping @Sendable () async -> [String: String]? = { nil },
                            window: Int = 16 << 20, chunkSize: Int = 8 << 20, maxParallel: Int = 4,
                            rampBytes: Int = 1 << 20,
                            retry: VividManagedStreamRetryPolicy = VividManagedStreamRetryPolicy(maxStallSeconds: 5),
                            uptime: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime }) -> VividManagedStreamReader {
        VividManagedStreamReader(source: VividManagedStreamSource(url: url, headers: headers, refresh: refresh),
                                 session: session, retry: retry, window: window, chunkSize: chunkSize,
                                 maxParallel: maxParallel, rampBytes: rampBytes, refreshTimeout: 3, uptime: uptime)
    }

    private func readAll(_ reader: VividManagedStreamReader, chunk: Int = 100_000) -> Data? {
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: chunk)
        while true {
            let count = buffer.withUnsafeMutableBytes { reader.read(into: $0.baseAddress!, count: chunk) }
            if count < 0 { return nil }
            if count == 0 { return output }
            output.append(contentsOf: buffer[0..<Int(count)])
        }
    }

    func testReadsWholeFileAndReportsSize() {
        ScriptedOrigin.respond = { request, _ in self.ranged(request) }
        let reader = makeReader()
        XCTAssertTrue(reader.open())
        XCTAssertEqual(reader.size, Int64(file.count))
        XCTAssertEqual(readAll(reader), file)
        XCTAssertEqual(ScriptedOrigin.requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer old")
    }

    func testDroppedConnectionResumesAtTheExactByte() {
        ScriptedOrigin.respond = { request, index in
            var reply = self.ranged(request)
            if index < 2 { reply.dropAfter = 700_000 }
            return reply
        }
        let reader = makeReader()
        XCTAssertTrue(reader.open())
        XCTAssertEqual(readAll(reader), file, "Bytes across reconnects must be identical")
        let offsets = ScriptedOrigin.requests.map(offset(of:))
        XCTAssertEqual(offsets, [0, 700_000, 1_400_000])
        XCTAssertEqual(ScriptedOrigin.requests.last?.value(forHTTPHeaderField: "If-Range"), "\"v1\"")
    }

    func testExpiredBearerIsRefreshedAndTheStreamContinues() {
        let refreshed = expectation(description: "refresh")
        ScriptedOrigin.respond = { request, index in
            switch index {
            case 0: var reply = self.ranged(request); reply.dropAfter = 1_000_000; return reply
            case 1: return ScriptedOrigin.Reply(status: 401)
            default:
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer new")
                return self.ranged(request)
            }
        }
        let reader = makeReader(refresh: { refreshed.fulfill(); return ["Authorization": "Bearer new"] })
        XCTAssertTrue(reader.open())
        XCTAssertEqual(readAll(reader), file)
        wait(for: [refreshed], timeout: 1)
        XCTAssertEqual(ScriptedOrigin.requests.map(offset(of:)), [0, 1_000_000, 1_000_000])
    }

    func testProactiveHeaderUpdateIsUsedOnTheNextReconnect() {
        ScriptedOrigin.respond = { request, index in
            if index == 0 { var reply = self.ranged(request); reply.dropAfter = 500_000; return reply }
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer rotated")
            return self.ranged(request)
        }
        let reader = makeReader(refresh: { XCTFail("No refresh should be needed"); return nil })
        XCTAssertTrue(reader.open())
        reader.source.update(["Authorization": "Bearer rotated"])
        XCTAssertEqual(readAll(reader), file)
    }

    func testPersistentRejectionFailsInsteadOfLooping() {
        ScriptedOrigin.respond = { request, index in
            if index == 0 { var reply = self.ranged(request); reply.dropAfter = 100_000; return reply }
            return ScriptedOrigin.Reply(status: 401)
        }
        let reader = makeReader(refresh: { ["Authorization": "Bearer still-bad"] })
        XCTAssertTrue(reader.open())
        XCTAssertNil(readAll(reader))
        XCTAssertLessThanOrEqual(ScriptedOrigin.requests.count, 5)
    }

    func testSeekOutsideTheBufferRequestsTheNewRange() {
        ScriptedOrigin.respond = { request, _ in self.ranged(request) }
        let reader = makeReader(window: 256 * 1024)
        XCTAssertTrue(reader.open())
        XCTAssertEqual(reader.seek(to: 2_500_000), 2_500_000)
        XCTAssertEqual(readAll(reader), file.subdata(in: 2_500_000..<file.count))
        XCTAssertEqual(Array(ScriptedOrigin.requests.map(offset(of:)).prefix(2)), [0, 2_500_000])
        XCTAssertNil(reader.seek(to: Int64(file.count + 1)))
    }

    /// The origin sends past the range it was asked for, as fast as it can,
    /// and URLSession may merge it into very large deliveries. The reader
    /// must never hold more than its window, continue with new ranges, and
    /// still return the bytes exactly.
    func testBufferStaysBoundedAgainstAFastOrigin() {
        file = Self.nonRepeating(count: 12_000_000)
        ScriptedOrigin.respond = { request, _ in
            // The whole rest of the file, whatever the range's end.
            let start = self.offset(of: request)
            return ScriptedOrigin.Reply(
                status: 206,
                headers: ["Content-Range": "bytes \(start)-\(self.file.count - 1)/\(self.file.count)", "ETag": "\"v1\""],
                body: self.file.subdata(in: start..<self.file.count))
        }
        let highWater = 256 * 1024
        let reader = makeReader(window: highWater, chunkSize: 64 * 1024, rampBytes: 128 * 1024)
        XCTAssertTrue(reader.open())
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 32 * 1024)
        var peak = 0
        while true {
            // Give the origin time to overrun the buffer if nothing stops it.
            Thread.sleep(forTimeInterval: 0.002)
            peak = max(peak, reader.bufferedBytes)
            let count = buffer.withUnsafeMutableBytes { reader.read(into: $0.baseAddress!, count: 32 * 1024) }
            XCTAssertGreaterThanOrEqual(count, 0)
            if count <= 0 { break }
            output.append(contentsOf: buffer[0..<Int(count)])
        }
        XCTAssertEqual(output, file)
        XCTAssertLessThanOrEqual(peak, highWater)
        let offsets = ScriptedOrigin.requests.map(offset(of:))
        XCTAssertGreaterThan(offsets.count, 1, "the transfer continues with new ranges")
        XCTAssertEqual(offsets.sorted(), Array(stride(from: 0, to: file.count, by: 64 * 1024)))
    }

    func testSeekToStartAfterOpenDoesNotReconnect() {
        ScriptedOrigin.respond = { request, _ in self.ranged(request) }
        let reader = makeReader()
        XCTAssertTrue(reader.open())
        XCTAssertEqual(reader.seek(to: 0), 0)
        XCTAssertEqual(readAll(reader), file)
        XCTAssertEqual(ScriptedOrigin.requests.count, 1)
    }

    func testCancelUnblocksAWaitingRead() {
        ScriptedOrigin.respond = { request, index in
            var reply = self.ranged(request)
            if index > 0 { reply.delay = 30 }
            return reply
        }
        // A small window, so the seek lands outside every range fetched.
        let reader = makeReader(window: 256 * 1024, retry: VividManagedStreamRetryPolicy(maxStallSeconds: 60))
        XCTAssertTrue(reader.open())
        XCTAssertEqual(reader.seek(to: 2_500_000), 2_500_000)
        let finished = expectation(description: "read returns")
        DispatchQueue.global().async {
            var byte: UInt8 = 0
            XCTAssertEqual(reader.read(into: &byte, count: 1), -1)
            finished.fulfill()
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { reader.cancel() }
        wait(for: [finished], timeout: 3)
    }

    func testDropBeforeAnyReadKeepsBufferedBytes() {
        ScriptedOrigin.respond = { request, index in
            var reply = self.ranged(request)
            if index == 0 { reply.dropAfter = 0 }
            return reply
        }
        let reader = makeReader()
        XCTAssertTrue(reader.open())
        XCTAssertEqual(readAll(reader), file)
    }

    func testChangedFileIsRefusedRatherThanSpliced() {
        ScriptedOrigin.respond = { request, index in
            if index == 0 { var reply = self.ranged(request); reply.dropAfter = 300_000; return reply }
            // If-Range mismatch: the origin answers with the whole new file.
            return ScriptedOrigin.Reply(status: 200, headers: ["Content-Length": "\(self.file.count)"], body: self.file)
        }
        let reader = makeReader()
        XCTAssertTrue(reader.open())
        XCTAssertNil(readAll(reader))
    }

    func testStallLimitEventuallyFails() {
        ScriptedOrigin.respond = { request, index in
            if index == 0 { var reply = self.ranged(request); reply.dropAfter = 100_000; return reply }
            return ScriptedOrigin.Reply(status: 503)
        }
        let reader = makeReader(retry: VividManagedStreamRetryPolicy(maxStallSeconds: 1))
        XCTAssertTrue(reader.open())
        let started = Date()
        XCTAssertNil(readAll(reader))
        XCTAssertLessThan(Date().timeIntervalSince(started), 8)
        XCTAssertLessThanOrEqual(ScriptedOrigin.requests.count, 4)
    }

    func testStoppingThePlayerUnblocksAConnectingOpen() {
        ScriptedOrigin.respond = { request, _ in var reply = self.ranged(request); reply.delay = 30; return reply }
        let reader = makeReader()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { reader.source.cancel() }
        let started = Date()
        XCTAssertFalse(reader.open(timeout: 30))
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.5)
    }

    func testCancelledSourceRefusesNewReaders() {
        ScriptedOrigin.respond = { request, _ in self.ranged(request) }
        let source = VividManagedStreamSource(url: url, headers: [:], refresh: { nil })
        source.cancel()
        let reader = VividManagedStreamReader(source: source, session: session)
        XCTAssertFalse(reader.open(timeout: 1))
        XCTAssertTrue(ScriptedOrigin.requests.isEmpty)
    }

    /// Lucid can cancel a stream from another thread just after closing it.
    /// That cancel must find nothing rather than reach the released reader.
    func testCancelAfterCloseFindsNoReader() {
        var reader: VividManagedStreamReader? = makeReader()
        weak var released = reader
        let cookie = VividManagedStreamProtocol.track(reader!)
        reader = nil
        XCTAssertNotNil(VividManagedStreamProtocol.reader(for: cookie))

        VividManagedStreamProtocol.close(cookie)
        XCTAssertNil(released)
        XCTAssertNil(VividManagedStreamProtocol.reader(for: cookie))

        let next = VividManagedStreamProtocol.track(makeReader())
        XCTAssertNotEqual(next, cookie)
        VividManagedStreamProtocol.close(next)
    }

    func testRejectedBearerAtOpenFailsFastWithoutRefreshing() {
        ScriptedOrigin.respond = { _, _ in ScriptedOrigin.Reply(status: 401) }
        let reader = makeReader(refresh: { XCTFail("Open must not refresh"); return nil })
        let started = Date()
        XCTAssertFalse(reader.open(timeout: 30))
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }

    func testRedirectsNeverCarryTheBearerElsewhere() {
        let targets = [URL(string: "https://other.example/stream")!,
                       URL(string: "http://silo.example/api/v2/stream/session")!]
        for target in targets {
            ScriptedOrigin.requests = []
            ScriptedOrigin.respond = { request, index in
                if index == 0 { return ScriptedOrigin.Reply(status: 302, redirect: target) }
                return self.ranged(request)
            }
            let started = Date()
            XCTAssertFalse(makeReader().open(timeout: 10), "\(target)")
            XCTAssertLessThan(Date().timeIntervalSince(started), 2, "A refused redirect fails without retrying")
            XCTAssertEqual(ScriptedOrigin.requests.count, 1)
            XCTAssertFalse(ScriptedOrigin.requests.contains { $0.url?.host != "silo.example" || $0.url?.scheme != "https" },
                           "No request may reach \(target)")
        }
    }

    func testChangedEntityTagIsRefusedEvenFromTheFirstByte() {
        ScriptedOrigin.respond = { request, index in
            if index == 0 { return self.ranged(request) }
            // A restart from byte 0 gets a 200 with the same size but a new file.
            return ScriptedOrigin.Reply(status: 200, headers: ["Content-Length": "\(self.file.count)", "ETag": "\"v2\""],
                                        body: self.file)
        }
        let reader = makeReader()
        XCTAssertTrue(reader.open())
        var byte: UInt8 = 0
        XCTAssertEqual(reader.read(into: &byte, count: 1), 1)
        XCTAssertEqual(reader.seek(to: 2_000_000), 2_000_000)
        XCTAssertEqual(reader.seek(to: 0), 0)
        XCTAssertNil(readAll(reader))
    }

    func testOriginIgnoringIfRangeCannotSpliceANewFile() {
        for changed in ["\"v2\"", "W/\"v2\""] {
            ScriptedOrigin.requests = []
            ScriptedOrigin.respond = { request, index in
                if index == 0 { var reply = self.ranged(request); reply.dropAfter = 500_000; return reply }
                return self.ranged(request, etag: changed)
            }
            let reader = makeReader()
            XCTAssertTrue(reader.open())
            XCTAssertNil(readAll(reader), "Reconnect tagged \(changed) must be refused")
        }
    }

    func testHeadReconnectKeepsStrongValidatorWhenTagIsMissingOrWeak() {
        for tag in [nil, "W/\"v1\""] {
            ScriptedOrigin.reset()
            ScriptedOrigin.respond = { request, index in
                var reply = self.ranged(request)
                if index == 0 { reply.dropAfter = 500_000 }
                else { reply.headers["ETag"] = tag }
                return reply
            }
            let reader = makeReader(chunkSize: 1 << 20, maxParallel: 1)
            XCTAssertTrue(reader.open())
            XCTAssertEqual(readAll(reader), file)
            XCTAssertEqual(ScriptedOrigin.requests.map(offset(of:)), [0, 500_000, 1 << 20, 2 << 20])
            for request in ScriptedOrigin.requests.dropFirst() {
                XCTAssertEqual(request.value(forHTTPHeaderField: "If-Range"), "\"v1\"")
            }
            reader.cancel()
        }
    }

    @MainActor
    func testSource404() async throws {
        let model = PlayerViewModel()
        model.activePlaybackSessionId = "session"
        for provider in [true, false] {
            for opening in [true, false] {
                ScriptedOrigin.reset()
                ScriptedOrigin.respond = { request, index in
                    opening || index > 0 ? .init(status: 404) : self.ranged(request)
                }
                let player = VividMPVPlayer()
                let source = VividManagedStreamSource(url: url, headers: [:], isEmbyOrJellyfin: provider) { nil }
                player.debugAttachManagedSource(source)
                let reader = VividManagedStreamReader(source: source, session: session, chunkSize: 1 << 20)
                XCTAssertEqual(reader.open(), !opening)
                if opening {
                    player.debugReceiveEvent("end-file", data: ["error": -13])
                } else {
                    XCTAssertNil(readAll(reader))
                    player.debugReceiveProperty("eof-reached", value: true)
                    // The player looks again before it takes that for the end.
                    let deadline = ContinuousClock.now + .seconds(10)
                    while player.errorInfo == nil, ContinuousClock.now < deadline {
                        try await Task.sleep(for: .milliseconds(20))
                    }
                }
                XCTAssertTrue(model.isExpiredPlaybackSessionSource(player.errorInfo))
                reader.cancel()
            }
        }
    }

    func testFailedReconnectDoesNotPoisonPlaybackAfterASeek() {
        ScriptedOrigin.respond = { request, index in
            if index == 1 { return .init(status: 404) }
            var reply = self.ranged(request)
            if index == 0 { reply.dropAfter = 1024 }
            return reply
        }
        let reader = makeReader()
        XCTAssertTrue(reader.open())
        XCTAssertNil(readAll(reader))
        XCTAssertEqual(reader.source.refusal?.underlyingCode, 404)
        XCTAssertEqual(reader.seek(to: 0), 0)
        XCTAssertEqual(readAll(reader), file)
        XCTAssertNil(reader.source.refusal)
    }

    @MainActor
    func testRedirect404() {
        let target = URL(string: "https://cdn.example/missing")!
        ScriptedOrigin.respond = { request, _ in
            request.url == self.url ? .init(redirect: target) : .init(status: 404)
        }
        let player = VividMPVPlayer()
        let source = VividManagedStreamSource(url: url, headers: [:], isEmbyOrJellyfin: true) { nil }
        player.debugAttachManagedSource(source)
        XCTAssertFalse(VividManagedStreamReader(source: source, session: session).open())
        player.debugReceiveEvent("end-file", data: ["error": -13])
        XCTAssertEqual(player.errorInfo?.kind, .softwarePipelineFailed)
    }

    func testOnlyRegisteredMediaURLCanOpenTheSource() throws {
        let source = VividManagedStreamSource(url: url, headers: [:]) { nil }
        let media = try XCTUnwrap(VividManagedStreamProtocol.add(source))
        defer { VividManagedStreamProtocol.remove(media) }
        XCTAssertTrue(VividManagedStreamProtocol.source(for: media.absoluteString) === source)
        for name in ["subtitle.vtt", "segment.ts"] {
            let other = media.deletingLastPathComponent().appendingPathComponent(name)
            XCTAssertNil(VividManagedStreamProtocol.source(for: other.absoluteString))
        }
    }

    func testChangedResource() {
        let size = 256 << 10
        let original = URL(string: "https://cdn.example/media?id=1")!
        for other in ["other.example/media?id=1", "cdn.example/different?id=1",
                      "cdn.example:8443/media?id=1", "cdn.example/media?id=2"] {
            ScriptedOrigin.reset()
            let changed = URL(string: "https://\(other)")!
            ScriptedOrigin.respond = { request, index in
                if request.url == self.url { return .init(redirect: index == 2 ? changed : original) }
                var response = self.ranged(request)
                if request.url == changed { response.body = Data(repeating: 0xff, count: response.body.count) }
                return response
            }
            let source = VividManagedStreamSource(url: url, headers: [:], isEmbyOrJellyfin: true) { nil }
            let reader = VividManagedStreamReader(source: source, session: session, window: 2 * size,
                                                  chunkSize: size, rampBytes: 1)
            XCTAssertTrue(reader.open())
            var byte: UInt8 = 0
            XCTAssertEqual(reader.read(into: &byte, count: 1), 1)
            Thread.sleep(forTimeInterval: 0.1)
            XCTAssertEqual(readAll(reader), file.dropFirst())
            XCTAssertEqual(ScriptedOrigin.requests.filter { $0.url == self.url && offset(of: $0) == size }.count, 2)
            reader.cancel()
        }
    }

    func testOpenFailsForAMissingSession() {
        ScriptedOrigin.respond = { _, _ in ScriptedOrigin.Reply(status: 404) }
        XCTAssertFalse(makeReader().open(timeout: 3))
    }

    // MARK: Parallel ranges

    /// Later ranges answer first; Lucid must still get every byte in order,
    /// and the ranges must have been in flight together.
    func testParallelRangesArriveOutOfOrderAndReassembleExactly() {
        file = Self.nonRepeating(count: 3_000_000)
        ScriptedOrigin.respond = { request, index in
            var reply = self.ranged(request)
            // Every other range is slow, so the next one finishes before it.
            reply.delay = index % 2 == 1 ? 0.15 : 0.02
            return reply
        }
        let chunk = 128 * 1024
        let reader = makeReader(window: 1 << 20, chunkSize: chunk, maxParallel: 4, rampBytes: chunk / 2)
        XCTAssertTrue(reader.open())
        XCTAssertEqual(readAll(reader, chunk: 16 * 1024), file)
        XCTAssertGreaterThan(ScriptedOrigin.peakActive, 1, "ranges ahead are fetched together")
        XCTAssertLessThanOrEqual(ScriptedOrigin.peakActive, 4)
        let ranges = ScriptedOrigin.requests.map(bounds(of:))
        XCTAssertEqual(ranges.map { $0.start }.sorted(), Array(stride(from: 0, to: file.count, by: chunk)),
                       "each byte is asked for once, in closed ranges")
        XCTAssertTrue(ranges.allSatisfy { $0.end != nil })
    }

    /// Opening a file and probing its index read only the range each probe
    /// lands in; parallel ranges start once reading turns sequential.
    func testProbesFetchOneRangeEachUntilReadingIsSequential() {
        ScriptedOrigin.respond = { request, _ in self.ranged(request) }
        let chunk = 128 * 1024
        let reader = makeReader(window: 1 << 20, chunkSize: chunk, maxParallel: 4, rampBytes: 512 * 1024)
        XCTAssertTrue(reader.open())
        var probe = [UInt8](repeating: 0, count: 64)
        let probes = [0, file.count - 100, 1_000_000]
        for offset in probes {
            XCTAssertEqual(reader.seek(to: Int64(offset)), Int64(offset))
            XCTAssertEqual(probe.withUnsafeMutableBytes { reader.read(into: $0.baseAddress!, count: 64) }, 64)
            XCTAssertEqual(Data(probe), file.subdata(in: offset..<(offset + 64)))
        }
        XCTAssertEqual(ScriptedOrigin.requests.map(offset(of:)), probes)
        XCTAssertEqual(ScriptedOrigin.requests.last.map(bounds(of:))?.end, 1_000_000 + chunk - 1)
        XCTAssertEqual(readAll(reader), file.subdata(in: 1_000_064..<file.count))
    }

    /// A range ahead of Lucid that fails is retried from its first missing
    /// byte, and a seek forward into fetched ranges keeps them.
    func testFailedRangeAheadIsRetriedAndForwardSeekKeepsFetchedRanges() {
        file = Self.nonRepeating(count: 3_000_000)
        let chunk = 256 * 1024
        // Called one request at a time, under the origin's lock.
        var failed = Set<Int>()
        ScriptedOrigin.respond = { request, _ in
            var reply = self.ranged(request)
            let start = self.offset(of: request)
            // The third range drops part-way once, the fifth answers 503 once.
            if start == 2 * chunk, failed.insert(start).inserted { reply.dropAfter = 1000 }
            if start == 4 * chunk, failed.insert(start).inserted { return ScriptedOrigin.Reply(status: 503) }
            return reply
        }
        let reader = makeReader(window: 2 << 20, chunkSize: chunk, maxParallel: 4, rampBytes: chunk / 4)
        XCTAssertTrue(reader.open())
        var head = [UInt8](repeating: 0, count: chunk / 2)
        XCTAssertEqual(head.withUnsafeMutableBytes { reader.read(into: $0.baseAddress!, count: chunk / 2) }, Int64(chunk / 2))
        // Wait for the ranges ahead to be asked for, then skip into them.
        let deadline = Date().addingTimeInterval(3)
        while ScriptedOrigin.requests.count < 4, Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        let before = ScriptedOrigin.requests.count
        XCTAssertEqual(reader.seek(to: Int64(chunk + 10)), Int64(chunk + 10))
        XCTAssertFalse(ScriptedOrigin.requests.dropFirst(before).contains { self.offset(of: $0) == chunk + 10 },
                       "a seek into a fetched range asks for nothing new")
        XCTAssertEqual(readAll(reader), file.subdata(in: (chunk + 10)..<file.count))
        let starts = ScriptedOrigin.requests.map(offset(of:))
        XCTAssertTrue(starts.contains(2 * chunk + 1000), "the dropped range resumes at its first missing byte")
        XCTAssertEqual(starts.filter { $0 == 4 * chunk }.count, 2, "the refused range is asked for again")
    }

    /// Bytes that never repeat at a short period, so a range continued at the
    /// wrong offset cannot return the same bytes by coincidence.
    private static func nonRepeating(count: Int) -> Data {
        var state: UInt32 = 0x9E37_79B9
        return Data((0..<count).map { _ in
            state = state &* 1_664_525 &+ 1_013_904_223
            return UInt8(truncatingIfNeeded: state >> 24)
        })
    }

    /// With no total in Content-Range, a pause on the last delivery leaves the
    /// next range starting at the end. The 416 that follows must end the
    /// stream cleanly rather than fail it.
    func testUnknownLengthEndsCleanlyAfterAPauseAtTheLastByte() {
        // Exactly 16 ranges, so a range ends on the last byte.
        file = Self.nonRepeating(count: 16 * 64 * 1024)
        ScriptedOrigin.respond = { request, _ in
            let start = self.offset(of: request)
            guard start < self.file.count else {
                return ScriptedOrigin.Reply(status: 416, headers: ["Content-Range": "bytes */\(self.file.count)"])
            }
            return ScriptedOrigin.Reply(
                status: 206,
                headers: ["Content-Range": "bytes \(start)-\(self.file.count - 1)/*", "ETag": "\"v1\""],
                body: self.file.subdata(in: start..<self.file.count))
        }
        let reader = makeReader(window: 64 * 1024, chunkSize: 64 * 1024)
        XCTAssertTrue(reader.open())
        XCTAssertEqual(readAll(reader), file)
        XCTAssertEqual(ScriptedOrigin.requests.map(offset(of:)).last, file.count)
    }

    func testProviderRedirectKeepsOnlyRangeHeaders() {
        let target = URL(string: "https://cdn.example/file?signature=abc")!
        ScriptedOrigin.respond = { request, _ in
            if request.url == self.url { return ScriptedOrigin.Reply(redirect: target) }
            return self.ranged(request)
        }
        let headers = ["X-Emby-Token": "secret", "Authorization": "MediaBrowser Token=\"secret\"",
                       "X-Emby-Authorization": "client", "Cookie": "session=secret"]
        let source = VividManagedStreamSource(url: url, headers: headers, isEmbyOrJellyfin: true) { nil }
        let reader = VividManagedStreamReader(source: source, session: session, chunkSize: 1 << 20)
        guard reader.open() else { return XCTFail("The provider's CDN must be reachable") }
        XCTAssertEqual(readAll(reader), file)
        let requests = ScriptedOrigin.requests.filter { $0.url == target }
        XCTAssertEqual(requests.count, 3)
        for request in requests {
            for key in headers.keys { XCTAssertNil(request.value(forHTTPHeaderField: key)) }
            XCTAssertNotNil(request.value(forHTTPHeaderField: "Range"))
        }
    }

    func testProviderRefusalDoesNotRefreshSilo() {
        ScriptedOrigin.respond = { request, index in
            index == 0 ? self.ranged(request) : ScriptedOrigin.Reply(status: 401)
        }
        let source = VividManagedStreamSource(url: url, headers: [:], isEmbyOrJellyfin: true) {
            XCTFail("Provider credentials cannot be refreshed here")
            return nil
        }
        let reader = VividManagedStreamReader(source: source, session: session, chunkSize: 128 << 10)
        XCTAssertTrue(reader.open())
        XCTAssertNil(readAll(reader))
        XCTAssertEqual(ScriptedOrigin.requests.count, 2)
    }

    func testWholeResponseSurvivesRangeBoundary() {
        for known in [true, false] {
            ScriptedOrigin.requests = []
            ScriptedOrigin.respond = { _, _ in
                ScriptedOrigin.Reply(status: 200, headers: known ? ["Content-Length": "\(self.file.count)"] : [:],
                                     body: self.file)
            }
            let reader = makeReader(window: 512 << 10, chunkSize: 128 << 10, rampBytes: 0)
            XCTAssertTrue(reader.open())
            XCTAssertEqual(readAll(reader), file)
            XCTAssertEqual(reader.size, Int64(file.count))
            XCTAssertEqual(ScriptedOrigin.requests.count, 1)
        }
    }

    /// A whole response is one growing buffer, so the bytes already read
    /// have to leave its storage and not only its count.
    func testWholeResponseReleasesTheBytesAlreadyRead() {
        ScriptedOrigin.respond = { _, _ in
            ScriptedOrigin.Reply(status: 200, headers: ["Content-Length": "\(self.file.count)"], body: self.file)
        }
        let window = 512 << 10
        let reader = makeReader(window: window, chunkSize: 128 << 10, rampBytes: 0)
        XCTAssertTrue(reader.open())
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 50_000)
        var peak = 0
        while true {
            let count = buffer.withUnsafeMutableBytes { reader.read(into: $0.baseAddress!, count: 50_000) }
            XCTAssertGreaterThanOrEqual(count, 0)
            if count <= 0 { break }
            output.append(contentsOf: buffer[0..<Int(count)])
            peak = max(peak, reader.debugStorageBytes)
        }
        XCTAssertEqual(output, file)
        XCTAssertLessThanOrEqual(peak, window, "Bytes already read must not stay in memory")
    }

    func testJumpWithinProbeDoesNotCountAsSequentialReading() {
        ScriptedOrigin.respond = { request, _ in self.ranged(request) }
        let reader = makeReader(chunkSize: 512 << 10, rampBytes: 128 << 10)
        XCTAssertTrue(reader.open())
        XCTAssertEqual(reader.seek(to: 300_000), 300_000)
        var byte: UInt8 = 0
        XCTAssertEqual(reader.read(into: &byte, count: 1), 1)
        Thread.sleep(forTimeInterval: 0.1)
        XCTAssertEqual(ScriptedOrigin.requests.count, 1)
    }

    func testSpeculativeDataDoesNotShortenHeadBackoff() {
        ScriptedOrigin.respond = { request, index in
            if index == 0 { var reply = self.ranged(request); reply.dropAfter = 1000; return reply }
            var reply = self.ranged(request)
            if self.offset(of: request) != 1000 { reply.delay = 0.16 }
            return reply
        }
        let reader = makeReader(chunkSize: 512 << 10, rampBytes: 1)
        XCTAssertTrue(reader.open())
        var bytes = [UInt8](repeating: 0, count: 1000)
        XCTAssertEqual(reader.read(into: &bytes, count: 1000), 1000)
        let start = ProcessInfo.processInfo.systemUptime
        XCTAssertEqual(reader.read(into: &bytes, count: 1000), 1000)
        XCTAssertGreaterThanOrEqual(ProcessInfo.processInfo.systemUptime - start, 0.23)
        reader.cancel()
    }

    func testDirectPathFailureDrainsEarlierBytesWithoutRetryingTheGateway() {
        let chunk = 128 << 10
        ScriptedOrigin.respond = { request, _ in
            self.offset(of: request) == chunk ? ScriptedOrigin.Reply(status: 421) : self.ranged(request)
        }
        let reader = makeReader(chunkSize: chunk, rampBytes: 1)
        XCTAssertTrue(reader.open())
        var bytes = [UInt8](repeating: 0, count: 4096)
        var delivered = 0
        while delivered < chunk {
            let count = reader.read(into: &bytes, count: 4096)
            guard count > 0 else { return XCTFail("Lost bytes before the failed range") }
            delivered += Int(count)
        }
        XCTAssertEqual(reader.read(into: &bytes, count: 4096), -1)
        XCTAssertEqual(ScriptedOrigin.requests.map(offset(of:)).filter { $0 == chunk }.count, 1)
        reader.cancel()
    }

    func testOnlyStrongInitialTagAllowsReadAhead() {
        let size = 256 << 10
        for tag in [nil, "W/\"v1\"", "invalid"] {
            ScriptedOrigin.reset()
            ScriptedOrigin.respond = { request, index in
                var reply = self.ranged(request)
                if index == 0 || tag == "invalid" { reply.headers["ETag"] = tag }
                return reply
            }
            let reader = makeReader(chunkSize: size, rampBytes: 1)
            XCTAssertTrue(reader.open())
            var byte: UInt8 = 0
            XCTAssertEqual(reader.read(into: &byte, count: 1), 1)
            Thread.sleep(forTimeInterval: 0.1)
            XCTAssertEqual(ScriptedOrigin.requests.count, 1)
            XCTAssertEqual(reader.seek(to: Int64(size)), Int64(size))
            XCTAssertEqual(reader.read(into: &byte, count: 1), 1)
            Thread.sleep(forTimeInterval: 0.1)
            XCTAssertEqual(ScriptedOrigin.requests.count, 2)
            XCTAssertEqual(readAll(reader), file.dropFirst(size + 1))
            let third = ScriptedOrigin.requests.dropFirst(2).first
            XCTAssertEqual(third?.value(forHTTPHeaderField: "If-Range"), tag == "invalid" ? nil : "\"v1\"")
            reader.cancel()
        }
    }

    func testRangeStartedAheadStillRequiresProofAfterBecomingHead() {
        let size = file.count / 2
        ScriptedOrigin.respond = { request, index in
            var reply = self.ranged(request)
            if index == 1 {
                reply.delay = 0.2
                reply.headers["ETag"] = nil
                reply.body = Data(repeating: 0xff, count: reply.body.count)
            }
            return reply
        }
        let reader = makeReader(chunkSize: size, rampBytes: 1)
        XCTAssertTrue(reader.open())
        var byte: UInt8 = 0
        XCTAssertEqual(reader.read(into: &byte, count: 1), 1)
        XCTAssertEqual(reader.seek(to: Int64(size)), Int64(size))
        XCTAssertEqual(readAll(reader), file.dropFirst(size))
        XCTAssertEqual(ScriptedOrigin.requests.map(offset(of:)), [0, size, size])
    }

    func testUnverifiedRangeAheadIsDiscardedAndReadAgainSequentially() {
        let size = 256 << 10
        for tag in [nil, "W/\"v1\""] {
            ScriptedOrigin.reset()
            ScriptedOrigin.respond = { request, index in
                var reply = self.ranged(request)
                if index == 1 {
                    reply.headers["ETag"] = tag
                    reply.body = Data(repeating: 0xff, count: reply.body.count)
                }
                return reply
            }
            // Fit just one range ahead. Hold the head until its neighbour responds.
            let reader = makeReader(window: 2 * size, chunkSize: size, rampBytes: 1)
            XCTAssertTrue(reader.open())
            var byte: UInt8 = 0
            XCTAssertEqual(reader.read(into: &byte, count: 1), 1)
            Thread.sleep(forTimeInterval: 0.1)
            XCTAssertEqual(ScriptedOrigin.requests.map(offset(of:)), [0, size])
            XCTAssertEqual(readAll(reader), file.dropFirst())
            let offsets = ScriptedOrigin.requests.map(offset(of:))
            XCTAssertEqual(offsets, [0, size] + Array(stride(from: size, to: file.count, by: size)))

            // A seek and reliable tags must not turn parallel reads back on.
            ScriptedOrigin.reset()
            ScriptedOrigin.respond = { request, _ in
                var reply = self.ranged(request)
                reply.delay = 0.02
                return reply
            }
            XCTAssertEqual(reader.seek(to: 0), 0)
            XCTAssertEqual(reader.read(into: &byte, count: 1), 1)
            Thread.sleep(forTimeInterval: 0.1)
            XCTAssertEqual(ScriptedOrigin.requests.count, 1)
            XCTAssertEqual(readAll(reader), file.dropFirst())
            XCTAssertEqual(ScriptedOrigin.peakActive, 1)
            reader.cancel()
        }
    }

    func testDifferentTagAheadFailsWithoutRefetching() {
        ScriptedOrigin.respond = { request, index in
            self.ranged(request, etag: index == 0 ? "\"v1\"" : "W/\"v2\"")
        }
        let reader = makeReader(window: 512 << 10, chunkSize: 256 << 10, rampBytes: 1)
        XCTAssertTrue(reader.open())
        var byte: UInt8 = 0
        XCTAssertEqual(reader.read(into: &byte, count: 1), 1)
        Thread.sleep(forTimeInterval: 0.1)
        XCTAssertEqual(ScriptedOrigin.requests.count, 2)
        XCTAssertNil(readAll(reader))
        XCTAssertEqual(ScriptedOrigin.requests.count, 2)
    }

    func testProviderRejectsSignedHTTPDowngrade() {
        let target = URL(string: "http://cdn.example/file?signature=abc")!
        ScriptedOrigin.respond = { request, _ in
            request.url == self.url ? ScriptedOrigin.Reply(redirect: target) : self.ranged(request)
        }
        let source = VividManagedStreamSource(url: url, headers: [:], isEmbyOrJellyfin: true) { nil }
        let reader = VividManagedStreamReader(source: source, session: session)
        XCTAssertFalse(reader.open())
        XCTAssertEqual(ScriptedOrigin.requests.count, 1)
    }

    func testRangedOpenRejectsWholeRetryAtZero() {
        ScriptedOrigin.respond = { request, index in
            if index == 0 { return self.ranged(request) }
            return ScriptedOrigin.Reply(status: 200, headers: ["ETag": "\"v1\""], body: self.file)
        }
        let reader = makeReader()
        XCTAssertTrue(reader.open())
        XCTAssertTrue(reader.supportsSeeking)
        var byte: UInt8 = 0
        XCTAssertEqual(reader.read(into: &byte, count: 1), 1)
        XCTAssertEqual(reader.seek(to: 0), 0)
        XCTAssertNil(readAll(reader))
        XCTAssertTrue(reader.supportsSeeking)
    }

    func testGatewayFailureSurvivesSeek() {
        let chunk = 128 << 10
        let target = url.appendingPathComponent("redirect")
        ScriptedOrigin.respond = { request, _ in
            let offset = self.offset(of: request)
            if offset == chunk { return ScriptedOrigin.Reply(status: 421) }
            if offset == 2 * chunk, request.url == self.url {
                return ScriptedOrigin.Reply(delay: 0.2, redirect: target)
            }
            return self.ranged(request)
        }
        let reader = makeReader(chunkSize: chunk, rampBytes: 1)
        XCTAssertTrue(reader.open())
        var byte: UInt8 = 0
        XCTAssertEqual(reader.read(into: &byte, count: 1), 1)
        // Wait for the 421 and the later same-origin redirect on a sibling.
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            let drained = Mutex(false)
            let checked = expectation(description: "Checked outstanding gateway requests")
            session.getAllTasks { tasks in
                drained.withLock { $0 = tasks.isEmpty }
                checked.fulfill()
            }
            wait(for: [checked], timeout: 1)
            if drained.withLock({ $0 }) { break }
            Thread.sleep(forTimeInterval: 0.02)
        }
        XCTAssertTrue(ScriptedOrigin.requests.map(offset(of:)).contains(2 * chunk))
        XCTAssertFalse(ScriptedOrigin.requests.contains { $0.url == target })
        let count = ScriptedOrigin.requests.count
        XCTAssertNil(reader.seek(to: Int64(2 * chunk)))
        XCTAssertNil(reader.seek(to: 2_000_000))
        XCTAssertNil(readAll(reader))
        XCTAssertEqual(ScriptedOrigin.requests.count, count)
    }

    func testSpeculativeRetryStopsUntilDemand() {
        let chunk = 128 << 10
        var failures = 0
        ScriptedOrigin.respond = { request, _ in
            if self.offset(of: request) == chunk, failures < 3 {
                failures += 1
                return ScriptedOrigin.Reply(status: 503)
            }
            return self.ranged(request)
        }
        let reader = makeReader(chunkSize: chunk, rampBytes: 1)
        XCTAssertTrue(reader.open())
        var byte: UInt8 = 0
        for _ in 0..<24 {
            XCTAssertEqual(reader.read(into: &byte, count: 1), 1)
            Thread.sleep(forTimeInterval: 0.05)
        }
        XCTAssertEqual(ScriptedOrigin.requests.map(offset(of:)).filter { $0 == chunk }.count, 2)
        XCTAssertEqual(readAll(reader), file.dropFirst(24))
    }

    func testTeardownCancelsAllActiveRanges() {
        ScriptedOrigin.respond = { request, index in
            var reply = self.ranged(request)
            if index > 0 { reply.delay = 5 }
            return reply
        }
        let reader = makeReader(chunkSize: 128 << 10, rampBytes: 1)
        XCTAssertTrue(reader.open())
        var byte: UInt8 = 0
        XCTAssertEqual(reader.read(into: &byte, count: 1), 1)
        let deadline = Date().addingTimeInterval(2)
        while ScriptedOrigin.requests.count < 4, Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        let done = expectation(description: "All delayed requests cancelled")
        session.getAllTasks { tasks in
            let running = tasks.filter { $0.state == .running }
            XCTAssertGreaterThanOrEqual(running.count, 3)
            reader.cancel()
            XCTAssertTrue(running.allSatisfy { $0.state == .canceling || $0.state == .completed })
            done.fulfill()
        }
        wait(for: [done], timeout: 2)
    }

    func testParallelTasksCancelOnSeek() {
        ScriptedOrigin.respond = { request, index in
            var reply = self.ranged(request)
            if index > 0 { reply.delay = 5 }
            return reply
        }
        let reader = makeReader(chunkSize: 128 << 10, rampBytes: 1)
        XCTAssertTrue(reader.open())
        var byte: UInt8 = 0
        XCTAssertEqual(reader.read(into: &byte, count: 1), 1)
        let deadline = Date().addingTimeInterval(2)
        while ScriptedOrigin.requests.count < 4, Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        XCTAssertGreaterThanOrEqual(ScriptedOrigin.requests.count, 4)
        XCTAssertEqual(reader.seek(to: 2_000_000), 2_000_000)
        let done = expectation(description: "All superseded tasks left the session")
        session.getAllTasks { tasks in
            XCTAssertFalse(tasks.contains { $0.state == .running })
            done.fulfill()
        }
        wait(for: [done], timeout: 2)
        reader.cancel()
    }

    func testWeakValidatorStillDetectsChangedFile() {
        ScriptedOrigin.respond = { request, index in
            self.ranged(request, etag: index == 0 ? "W/\"first\"" : "W/\"second\"")
        }
        let reader = makeReader(chunkSize: 512 << 10)
        XCTAssertTrue(reader.open())
        XCTAssertNil(readAll(reader))
        XCTAssertNil(ScriptedOrigin.requests.last?.value(forHTTPHeaderField: "If-Range"))
    }

    func testProviderCannotReflectTokenIntoRedirectURL() {
        let target = URL(string: "https://cdn.example/file?api_key=providerSecret")!
        ScriptedOrigin.respond = { request, index in
            index == 0 ? ScriptedOrigin.Reply(redirect: target) : self.ranged(request)
        }
        for headers in [["X-Emby-Token": "providerSecret"], ["Authorization": "MediaBrowser Token=\"providerSecret\""]] {
            ScriptedOrigin.requests = []
            let source = VividManagedStreamSource(url: url, headers: headers, isEmbyOrJellyfin: true) { nil }
            let reader = VividManagedStreamReader(source: source, session: session)
            XCTAssertFalse(reader.open())
            XCTAssertEqual(ScriptedOrigin.requests.count, 1)
        }
    }

    func testSeekBeyondShortUnknownLengthResponseRequestsTarget() {
        file = Data(repeating: 42, count: 1_000_000)
        ScriptedOrigin.respond = { request, _ in
            let start = self.offset(of: request)
            if start >= self.file.count {
                return ScriptedOrigin.Reply(status: 416, headers: ["Content-Range": "bytes */1000000"])
            }
            let end = min(start + 100_000, self.file.count)
            var reply = ScriptedOrigin.Reply(headers: ["Content-Range": "bytes \(start)-\(end - 1)/*"],
                                             body: self.file.subdata(in: start..<end))
            if start == 0 {
                reply.headers["Content-Range"] = "bytes 0-999999/*"
                reply.dropAfter = 100_000
            }
            return reply
        }
        let reader = makeReader()
        XCTAssertTrue(reader.open())
        var byte: UInt8 = 0
        XCTAssertEqual(reader.read(into: &byte, count: 1), 1)
        XCTAssertEqual(reader.seek(to: 800_000), 800_000)
        XCTAssertEqual(readAll(reader), file.suffix(200_000))
        XCTAssertEqual(ScriptedOrigin.requests.map(offset(of:)), [0, 800_000, 900_000, 1_000_000])
    }

    func testSeekBeyondCappedKnownLengthResponseRequestsTarget() {
        file = Data(repeating: 42, count: 1_000_000)
        ScriptedOrigin.respond = { request, _ in
            let start = self.offset(of: request)
            let end = min(start + 100_000, self.file.count)
            return ScriptedOrigin.Reply(headers: ["Content-Range": "bytes \(start)-\(end - 1)/1000000"],
                                        body: self.file.subdata(in: start..<end))
        }
        let reader = makeReader()
        XCTAssertTrue(reader.open())
        var byte: UInt8 = 0
        XCTAssertEqual(reader.read(into: &byte, count: 1), 1)
        XCTAssertEqual(reader.seek(to: 800_000), 800_000)
        XCTAssertEqual(readAll(reader), file.suffix(200_000))
        XCTAssertEqual(ScriptedOrigin.requests.map(offset(of:)), [0, 800_000, 900_000])
    }

    func testStallDeadlineIncludesConnectingRetry() {
        ScriptedOrigin.respond = { request, index in
            var reply = self.ranged(request)
            if index == 0 { reply.dropAfter = 1000 } else { reply.delay = 2 }
            return reply
        }
        let reader = makeReader(retry: VividManagedStreamRetryPolicy(maxStallSeconds: 0.6))
        XCTAssertTrue(reader.open())
        let start = ProcessInfo.processInfo.systemUptime
        XCTAssertNil(readAll(reader))
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - start, 1.5)
    }

    /// The system can suspend the app while a read waits on the network, and
    /// drops its connections meanwhile. The time away isn't a stall, so the
    /// read has to reconnect on return.
    func testSuspensionWhileAReadWaitsStillReconnects() {
        let clock = JumpingClock()
        ScriptedOrigin.respond = { request, index in
            var reply = self.ranged(request)
            if index == 0 { reply.dropAfter = 500_000 }
            if index == 1 {
                // The app is away for a minute, then finds the connection gone.
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { clock.jump(by: 60) }
                reply.delay = 1.5
                reply.dropAfter = 0
            }
            return reply
        }
        let reader = makeReader(uptime: { clock.now })
        XCTAssertTrue(reader.open())
        XCTAssertEqual(readAll(reader), file)
        XCTAssertEqual(ScriptedOrigin.requests.map(offset(of:)), [0, 500_000, 500_000])
    }

    func testCappedRangeDoesNotDeliverUndeclaredBytes() {
        file = Data(0..<12)
        ScriptedOrigin.respond = { request, _ in
            let start = self.offset(of: request)
            let end = min(start + 4, self.file.count)
            return ScriptedOrigin.Reply(headers: ["Content-Range": "bytes \(start)-\(end - 1)/12"],
                                        body: self.file.subdata(in: start..<end) + Data(repeating: 255, count: 4))
        }
        let reader = makeReader()
        XCTAssertTrue(reader.open())
        XCTAssertEqual(readAll(reader), file)
        XCTAssertEqual(ScriptedOrigin.requests.map(offset(of:)), [0, 4, 8])
        XCTAssertEqual(reader.reconnectCount, 0)
    }

    @MainActor
    func testOnlyStableProviderFilesUseManagedRanges() throws {
        for flag in ["IsInfiniteStream", "IsRecording", "LiveStreamId", "none"] {
            var media: [String: Any] = ["Id": "file", "SupportsDirectPlay": true]
            if flag == "LiveStreamId" { media[flag] = "live" } else { media[flag] = true }
            let offer = try XCTUnwrap(ServerSubtitleBurnIn.Offer(
                ["MediaSources": [media], "PlaySessionId": "session"], sourceID: "file"))
            for address in ["https://media.example/file?Static=true", "https://media.example/file",
                            "http://media.example/file?Static=true"] {
                let spec = try VividLoadSpec(directURL: XCTUnwrap(URL(string: address)), headers: [:],
                                             startPosition: 0, audioOnly: false, nativeHLS: !offer.direct,
                                             isGrowingStream: offer.isGrowingStream, panelIsInHDRMode: false)
                XCTAssertEqual(spec.options.readsStoredFile, address.hasSuffix("?Static=true"))
                XCTAssertEqual(spec.options.managedHTTPReader,
                               flag == "none" && address == "https://media.example/file?Static=true")
            }
        }
    }

    func testRangeLimitsAndLoopback() {
        XCTAssertNil(VividManagedStreamResponse.ContentRange("bytes 0-9223372036854775807/*"))
        XCTAssertTrue(VividManagedStreamSource.isEligible(URL(string: "http://[::1]:9123/media")!))
        let reader = makeReader()
        XCTAssertNil(reader.seek(to: Int64.max))
    }

    func testResponseClassification() {
        typealias R = VividManagedStreamResponse
        XCTAssertEqual(R.classify(status: 206, requestedOffset: 10, contentRange: "bytes 10-99/100", contentLength: 90, knownTotal: nil), .bytes(total: 100))
        XCTAssertEqual(R.classify(status: 206, requestedOffset: 10, contentRange: "bytes 11-99/100", contentLength: 89, knownTotal: nil), .fatal("206 started at 11, requested 10"))
        XCTAssertEqual(R.classify(status: 206, requestedOffset: 0, contentRange: "bytes 0-9/*", contentLength: 10, knownTotal: 100), .bytes(total: 100))
        XCTAssertEqual(R.classify(status: 206, requestedOffset: 0, contentRange: "bytes 0-9/50", contentLength: 10, knownTotal: 100), .fatal("size changed from 100 to 50"))
        XCTAssertEqual(R.classify(status: 200, requestedOffset: 0, contentRange: nil, contentLength: 100, knownTotal: nil), .bytes(total: 100))
        XCTAssertEqual(R.classify(status: 200, requestedOffset: 5, contentRange: nil, contentLength: 100, knownTotal: 100), .fatal("200 for a ranged request"))
        XCTAssertEqual(R.classify(status: 416, requestedOffset: 100, contentRange: nil, contentLength: 0, knownTotal: 100), .endOfStream)
        XCTAssertEqual(R.classify(status: 416, requestedOffset: 100, contentRange: "bytes */100", contentLength: 0, knownTotal: nil), .endOfStream)
        XCTAssertEqual(R.classify(status: 416, requestedOffset: 50, contentRange: "bytes */100", contentLength: 0, knownTotal: nil), .fatal("416 inside the stream"))
        XCTAssertEqual(R.classify(status: 416, requestedOffset: 100, contentRange: nil, contentLength: 0, knownTotal: nil), .fatal("416 inside the stream"))
        XCTAssertEqual(R.classify(status: 401, requestedOffset: 0, contentRange: nil, contentLength: 0, knownTotal: nil), .authentication)
        XCTAssertEqual(R.classify(status: 503, requestedOffset: 0, contentRange: nil, contentLength: 0, knownTotal: nil), .transient)
        XCTAssertEqual(R.classify(status: 404, requestedOffset: 0, contentRange: nil, contentLength: 0, knownTotal: nil), .fatal("HTTP 404"))
        XCTAssertNil(R.ContentRange("bytes 9-1/100"))
        XCTAssertEqual(R.ContentRange("bytes 10-99/100")?.end, 99)
        XCTAssertFalse(VividManagedStreamSource.isEligible(URL(string: "http://lan.example/stream")!))
        XCTAssertFalse(VividManagedStreamSource.isEligible(URL(string: "http://192.0.2.21/stream")!))
        XCTAssertTrue(VividManagedStreamSource.isEligible(url))
        XCTAssertTrue(VividManagedStreamSource.isEligible(URL(string: "http://127.0.0.1:49152/token/stream")!),
                      "Silo's direct path serves its gateway on the loopback")
    }
}
