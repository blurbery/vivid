// SPDX-License-Identifier: GPL-3.0-only
// Additional permission applies to Vivid's adapter only: LICENSE-APPLE-EXCEPTION.
import Foundation
import os

/// One direct source that Vivid reads on Lucid's behalf. Lucid never holds the
/// bearer: every request takes the current headers, so a refreshed access
/// token reaches reconnects and seeks on a live stream.
final class VividManagedStreamSource: @unchecked Sendable {
    let url: URL
    let isEmbyOrJellyfin: Bool
    /// Asks the app for refreshed headers after a 401. Returns nil when no
    /// newer credential is available.
    let refresh: @Sendable () async -> [String: String]?
    private let lock = NSLock()
    private var headers: [String: String]
    private var cancelled = false
    // Lucid can close a failed reader before delivering end-file. Keep
    // the refusal on this load, only once open or read actually fails.
    private var missing = false

    var refusal: PlaybackErrorInfo? {
        lock.lock(); defer { lock.unlock() }
        guard missing, !cancelled else { return nil }
        return PlaybackErrorInfo(kind: .sourceRefused, message: "The media source returned HTTP 404.",
                                 underlyingCode: 404)
    }

    fileprivate func setMissing(_ value: Bool) {
        lock.lock(); defer { lock.unlock() }
        missing = value
    }

    private var readers: [Weak] = []
    private struct Weak { weak var reader: VividManagedStreamReader? }

    init(url: URL, headers: [String: String], isEmbyOrJellyfin: Bool = false,
         refresh: @escaping @Sendable () async -> [String: String]?) {
        self.url = url
        self.isEmbyOrJellyfin = isEmbyOrJellyfin
        self.headers = headers
        self.refresh = refresh
    }

    var currentHeaders: [String: String] {
        lock.lock(); defer { lock.unlock() }
        return headers
    }

    func update(_ headers: [String: String]) {
        lock.lock(); defer { lock.unlock() }
        self.headers = headers
    }

    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    /// Ends every reader of this source, including one still connecting, so
    /// a synchronous Lucid teardown never waits on the network. Never blocks.
    func cancel() {
        lock.lock()
        cancelled = true
        let active = readers.compactMap(\.reader)
        readers = []
        lock.unlock()
        for reader in active { reader.cancel() }
    }

    /// Returns false if the source has already been cancelled.
    fileprivate func attach(_ reader: VividManagedStreamReader) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !cancelled else { return false }
        missing = false
        readers.removeAll { $0.reader == nil }
        readers.append(Weak(reader: reader))
        return true
    }

    /// HTTPS single-file sources qualify, and plain HTTP only on this device's
    /// loopback, where Silo's direct path serves its gateway. A server over
    /// plain HTTP elsewhere stays on Lucid's own reader, so the bearer never
    /// crosses a network in the clear through Vivid's requests.
    static func isEligible(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(), !host.isEmpty else {
            return false
        }
        if scheme == "https" { return true }
        return scheme == "http" && (host == "127.0.0.1" || host == "::1" || host == "[::1]")
    }
}

/// How a ranged response may continue the byte stream that was requested.
enum VividManagedStreamResponse: Equatable {
    case bytes(total: Int64?)
    case endOfStream
    case authentication
    case transient
    case fatal(String)

    static func classify(status: Int, requestedOffset: Int64, contentRange: String?,
                         contentLength: Int64, knownTotal: Int64?) -> Self {
        switch status {
        case 206:
            guard let range = contentRange.flatMap(ContentRange.init) else {
                return .fatal("206 without a usable Content-Range")
            }
            guard range.start == requestedOffset else {
                return .fatal("206 started at \(range.start), requested \(requestedOffset)")
            }
            return consistent(total: range.total, knownTotal: knownTotal)
        case 200:
            // A full response is only a continuation from the first byte. At
            // any other offset it means the range or If-Range was refused,
            // usually because the file changed.
            guard requestedOffset == 0 else { return .fatal("200 for a ranged request") }
            return consistent(total: contentLength >= 0 ? contentLength : nil, knownTotal: knownTotal)
        case 416:
            // A stream of unknown length can be paused right at its last byte,
            // so the next range starts at the end. `bytes */N` gives the size.
            let total = knownTotal ?? contentRange.flatMap(ContentRange.unsatisfiedTotal)
            if let total, requestedOffset >= total { return .endOfStream }
            return .fatal("416 inside the stream")
        case 401, 403:
            return .authentication
        case 408, 425, 429, 500, 502, 503, 504:
            return .transient
        default:
            return .fatal("HTTP \(status)")
        }
    }

    private static func consistent(total: Int64?, knownTotal: Int64?) -> Self {
        if let total, let knownTotal, total != knownTotal {
            return .fatal("size changed from \(knownTotal) to \(total)")
        }
        return .bytes(total: total ?? knownTotal)
    }

    struct ContentRange: Equatable {
        let start: Int64
        /// The last byte sent, inclusive.
        let end: Int64
        let total: Int64?

        /// The size from a 416's `bytes */N`.
        static func unsatisfiedTotal(_ header: String) -> Int64? {
            let trimmed = header.trimmingCharacters(in: .whitespaces)
            guard trimmed.lowercased().hasPrefix("bytes */"), let total = Int64(trimmed.dropFirst(8)),
                  total >= 0 else { return nil }
            return total
        }

        init?(_ header: String) {
            let trimmed = header.trimmingCharacters(in: .whitespaces)
            guard trimmed.lowercased().hasPrefix("bytes ") else { return nil }
            let spec = trimmed.dropFirst(6)
            let parts = spec.split(separator: "/", maxSplits: 1)
            guard parts.count == 2 else { return nil }
            let bounds = parts[0].split(separator: "-", maxSplits: 1)
            guard bounds.count == 2, let start = Int64(bounds[0]), let end = Int64(bounds[1]),
                  start >= 0, end >= start, end < Int64.max else { return nil }
            self.start = start
            self.end = end
            if parts[1] == "*" {
                total = nil
            } else {
                guard let total = Int64(parts[1]), total > end else { return nil }
                self.total = total
            }
        }
    }
}

/// Bounds reconnects for one stalled read. Time resets once bytes flow again,
/// so a long film can reconnect as often as its connection drops.
struct VividManagedStreamRetryPolicy {
    var maxStallSeconds: Double = 45
    var maxAuthAttempts = 3

    func delay(forAttempt attempt: Int) -> Double {
        min(4, 0.25 * pow(2, Double(max(0, attempt - 1))))
    }
}

/// A blocking, seekable byte stream over HTTP ranges for Lucid's stream
/// callbacks. All state is guarded by `condition`; the URLSession callbacks
/// and Lucid's demux thread meet only there.
///
/// The file is fetched as closed ranges (`chunkSize`), up to `maxParallel` at
/// once, no further than `window` bytes ahead of Lucid. One request reads one
/// stretch of the file on the server, so its speed is capped by how fast the
/// server's storage returns a single sequential read; several requests at once
/// read several stretches in parallel. On a shared network mount, one reader
/// of a 4K remux measured 106 to 114 Mbit/s with single 8 MiB reads stalling
/// up to 9.8 s, while four readers together measured 353 Mbit/s.
///
/// After opening or a seek outside what is already fetched, one range is in
/// flight until Lucid has read `rampBytes` in sequence, so the demuxer's probes
/// of the header and the index don't start several ranges each.
final class VividManagedStreamReader: NSObject, @unchecked Sendable {
    private enum TaskState: Equatable {
        case idle
        case connecting
        case streaming
        case ended(Outcome)
    }

    private enum Outcome: Equatable { case complete, transient, authentication, fatal }

    /// One closed range of the file, `start..<end`, and its bytes so far.
    private final class Segment {
        var start: Int64
        var end: Int64
        var data = Data()
        /// The request now filling this range; callbacks from older ones are
        /// ignored. Zero when none is running.
        var requestID = 0
        var responseEnd: Int64 = 0
        var task: URLSessionDataTask?
        var state = TaskState.idle
        // A seek or read can promote this request before its headers arrive.
        var startedAhead = false
        var sourceMissing = false
        var retriedAhead = false
        var attempts = 0
        var authAttempts = 0
        var retryAt: Double?
        var stallStarted: Double?

        init(start: Int64, end: Int64) {
            self.start = start
            self.end = end
            data.reserveCapacity(Int(end - start))
        }

        /// The first byte of the range not yet received.
        var received: Int64 { start + Int64(data.count) }
        var isFilled: Bool { received >= end }
    }

    static let logger = Logger(subsystem: "com.blurbery.vivid", category: "ManagedStream")
    private static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 7 * 24 * 3600
        configuration.waitsForConnectivity = false
        // Room for a reader's parallel ranges plus a range a seek has just
        // cancelled. iOS and tvOS default to four connections per host.
        configuration.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: configuration)
    }

    let source: VividManagedStreamSource
    private let session: URLSession
    private let ownsSession: Bool
    private let retry: VividManagedStreamRetryPolicy
    private let window: Int64
    private let chunkSize: Int64
    private let maxParallel: Int
    private let rampBytes: Int64
    private let refreshTimeout: Double
    private let uptime: @Sendable () -> Double
    private let condition = NSCondition()

    // Guarded by `condition`.
    private var position: Int64 = 0
    /// Contiguous ranges from the one holding `position` onwards.
    private var segments: [Segment] = []
    /// Where reading last started afresh, for the ramp to parallel ranges.
    private var rampAnchor: Int64 = 0
    private var lastRequestID = 0
    private var totalSize: Int64?
    private var wholeResponse = false
    private var acceptedRange = false
    private var gatewayFailed = false

    var supportsSeeking: Bool {
        condition.lock(); defer { condition.unlock() }
        return !wholeResponse
    }
    private var entityTag: String?
    private var validator: String?
    private var openingURL: URL?

    private var allowsReadAhead = false
    private var cancelled = false
    private var refreshInFlight = false
    private var refreshFinished = false

    private(set) var reconnectCount = 0

    init(source: VividManagedStreamSource, session: URLSession? = nil,
         retry: VividManagedStreamRetryPolicy = VividManagedStreamRetryPolicy(),
         window: Int = 64 << 20, chunkSize: Int = 8 << 20, maxParallel: Int = 4,
         rampBytes: Int = 1 << 20, refreshTimeout: Double = 15,
         uptime: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.source = source
        self.session = session ?? Self.makeSession()
        ownsSession = session == nil
        self.retry = retry
        self.window = Int64(max(window, 1))
        self.chunkSize = Int64(max(1, min(chunkSize, window)))
        self.maxParallel = max(1, maxParallel)
        self.rampBytes = Int64(max(0, rampBytes))
        self.refreshTimeout = refreshTimeout
        self.uptime = uptime
    }

    deinit {
        if ownsSession { session.invalidateAndCancel() }
        for segment in segments { segment.task?.cancel() }
    }

    // MARK: Lucid stream callbacks

    /// Connects at the first byte so the size is known before Lucid asks.
    func open(timeout: Double = 30) -> Bool {
        guard source.attach(self) else { return false }
        condition.lock(); defer { condition.unlock() }
        let deadline = Date().addingTimeInterval(timeout)
        scheduleLocked()
        while !cancelled {
            guard let head = segments.first else { return totalSize == 0 }
            if !head.data.isEmpty { return true }
            switch head.state {
            case .streaming:
                return true
            case .ended(.authentication):
                // The bearer is fresh at load. A refusal here belongs to the
                // app's load-failure recovery, not a wait inside Lucid's open.
                return false
            case .ended(.transient):
                guard Date() < deadline else { return false }
                head.attempts += 1
                guard waitForRetryLocked(head, deadline: deadline) else { return false }
                startLocked(head)
            case .ended:
                if head.sourceMissing { source.setMissing(true) }
                return false
            case .idle, .connecting:
                guard condition.wait(until: deadline) || head.state != .connecting else { return false }
            }
        }
        return false
    }

    /// Blocking read with read(2) semantics: bytes, 0 at the real end, -1 on error.
    func read(into destination: UnsafeMutableRawPointer, count: Int) -> Int64 {
        guard count > 0 else { return 0 }
        condition.lock(); defer { condition.unlock() }
        while true {
            if cancelled { return -1 }
            if let totalSize, position >= totalSize { return 0 }
            scheduleLocked()
            guard let head = segments.first else { return -1 }
            let available = head.received - position
            if available > 0 {
                let copied = min(Int(available), count)
                let offset = Int(position - head.start)
                head.data.withUnsafeBytes { bytes in
                    destination.copyMemory(from: bytes.baseAddress! + offset, byteCount: copied)
                }
                head.stallStarted = nil
                position += Int64(copied)
                if wholeResponse {
                    // Release consumed bytes in batches, without retaining a
                    // slice of the entire movie or copying on every read.
                    let consumed = position - head.start
                    if consumed >= min(chunkSize, window / 2) || position == head.received {
                        // Not `removeFirst`: on `Data` that only moves the
                        // start index, and later appends keep every byte
                        // already read in the same storage.
                        let start = head.data.startIndex
                        head.data.removeSubrange(start..<(start + Int(consumed)))
                        head.start = position
                        condition.broadcast()
                    }
                }
                if position >= head.end { segments.removeFirst() }
                scheduleLocked()
                return Int64(copied)
            }
            // Include connection setup and waits for the first byte in the
            // same deadline as back-off. Only progress on this range resets it.
            let now = uptime()
            let started = head.stallStarted ?? now
            head.stallStarted = started
            let remaining = retry.maxStallSeconds - (now - started)
            guard remaining > 0 else {
                cancelLocked(head)
                head.state = .ended(.fatal)
                condition.broadcast()
                Self.logger.error("Managed stream stalled; giving up after \(self.retry.maxStallSeconds, privacy: .public)s")
                return -1
            }
            switch head.state {
            case .idle:
                startLocked(head)
            case .connecting, .streaming:
                let step = min(remaining, Self.stallStep)
                condition.wait(until: Date().addingTimeInterval(step))
                if wasSuspended(since: now, waiting: step) { head.stallStarted = nil }
            case .ended(.complete), .ended(.fatal):
                if head.sourceMissing { source.setMissing(true) }
                return -1
            case .ended(.transient):
                head.attempts += 1
                let backOff = min(remaining, max(0, (head.retryAt ?? now) - now))
                let isDue = waitForRetryLocked(head, deadline: Date().addingTimeInterval(remaining))
                if wasSuspended(since: now, waiting: backOff) {
                    head.stallStarted = nil
                    continue
                }
                guard isDue else { return -1 }
                reconnectCount += 1
                Self.logger.info("Managed stream reconnect offset=\(head.received, privacy: .public) attempt=\(head.attempts, privacy: .public)")
                startLocked(head)
            case .ended(.authentication):
                guard !source.isEmbyOrJellyfin else { return -1 }
                head.authAttempts += 1
                guard head.authAttempts <= retry.maxAuthAttempts else {
                    Self.logger.error("Managed stream credential refused after refresh")
                    return -1
                }
                let limit = min(refreshTimeout, remaining)
                guard refreshLocked(deadline: Date().addingTimeInterval(limit)) else {
                    guard !cancelled, wasSuspended(since: now, waiting: limit) else { return -1 }
                    // The time away isn't the refresh's, so it's asked again.
                    head.authAttempts -= 1
                    head.stallStarted = nil
                    continue
                }
                reconnectCount += 1
                Self.logger.info("Managed stream credential refreshed; resuming offset=\(head.received, privacy: .public)")
                for segment in segments where segment.state == .ended(.authentication) {
                    if segment === head || allowsReadAhead { startLocked(segment) }
                }
            }
        }
    }

    func seek(to offset: Int64) -> Int64? {
        condition.lock(); defer { condition.unlock() }
        guard !cancelled, !gatewayFailed, !wholeResponse, offset >= 0, offset < Int64.max else { return nil }
        if let totalSize, offset > totalSize { return nil }
        if offset == position { return offset }
        // Lucid can abandon a failed probe and resume elsewhere. The old
        // read no longer explains a later end of file.
        source.setMissing(false)
        // An unknown-length response may end before the requested offset.
        // Only its received bytes are safe to reuse in that case.
        if offset > position, let last = segments.last,
           offset < (totalSize == nil ? last.received : last.end) {
            while let head = segments.first, head.end <= offset {
                cancelLocked(head)
                segments.removeFirst()
            }
            if position - rampAnchor < rampBytes { rampAnchor = offset }
            position = offset
            scheduleLocked()
            return offset
        }
        for segment in segments { cancelLocked(segment) }
        segments.removeAll()
        position = offset
        rampAnchor = offset
        return offset
    }

    var size: Int64? {
        condition.lock(); defer { condition.unlock() }
        return totalSize
    }

    /// Bytes received and not yet read by Lucid.
    var bufferedBytes: Int {
        condition.lock(); defer { condition.unlock() }
        return segments.reduce(0) { $0 + Int(max(0, $1.received - max($1.start, position))) }
    }

    #if DEBUG
    /// The storage behind the buffered bytes, the part before them included,
    /// for tests that check consumed bytes are released.
    var debugStorageBytes: Int {
        condition.lock(); defer { condition.unlock() }
        return segments.reduce(0) { $0 + $1.data.endIndex }
    }
    #endif

    /// Interrupts current and future reads. Never blocks.
    func cancel() {
        condition.lock()
        cancelled = true
        for segment in segments { cancelLocked(segment) }
        condition.broadcast()
        condition.unlock()
    }

    // MARK: Transport

    /// The longest a stalled read sleeps before it looks at the clock again.
    private static let stallStep = 1.0
    /// How late a wait must end before it counts as the app being suspended,
    /// well past anything a busy device adds.
    private static let suspensionMargin = 2.0

    /// Whether the system suspended the app during a wait of `seconds` that
    /// began at `start`. `systemUptime` runs on while the app is suspended,
    /// so without this the time away counts as a stall, and a read gives up
    /// on return before it can reconnect.
    private func wasSuspended(since start: Double, waiting seconds: Double) -> Bool {
        uptime() - start > seconds + Self.suspensionMargin
    }

    /// Data and completion callbacks from any request can wake the condition.
    /// Check the deadline again before reconnecting, even after a broadcast.
    private func waitForRetryLocked(_ head: Segment, deadline: Date) -> Bool {
        while !cancelled, segments.first === head, Date() < deadline {
            let remaining = (head.retryAt ?? 0) - uptime()
            if remaining <= 0 { return true }
            condition.wait(until: min(deadline, Date().addingTimeInterval(remaining)))
        }
        return false
    }

    /// Starts ranges until enough are in flight, and restarts a range ahead of
    /// Lucid whose request failed once its back-off has passed. The range
    /// Lucid is waiting on is retried by `read`, which bounds its stall.
    private func scheduleLocked() {
        guard !cancelled, !gatewayFailed, !wholeResponse else { return }
        if segments.isEmpty {
            if let totalSize, position >= totalSize { return }
            startLocked(appendSegmentLocked(at: position))
        }
        guard allowsReadAhead else { return }
        guard !segments.contains(where: { $0.state == .ended(.fatal) || $0.state == .ended(.authentication) }) else { return }
        let now = uptime()
        for segment in segments.dropFirst() where segment.state == .ended(.transient) {
            guard !segment.retriedAhead else { continue }
            if let retryAt = segment.retryAt, retryAt > now { continue }
            segment.retriedAhead = true
            segment.attempts += 1
            reconnectCount += 1
            startLocked(segment)
        }
        // A probe of the header or the index reads only the range it lands in.
        guard position - rampAnchor >= rampBytes else { return }
        // Until the size is known each range must finish before the next
        // starts: only a short or refused range shows where the file ends.
        // Unknown-length replies can be much shorter than a chunk. Do not
        // reserve a new chunk per short reply while earlier bytes are unread.
        guard totalSize != nil else { return }
        let limit = maxParallel
        while segments.count(where: { !$0.isFilled }) < limit, let last = segments.last {
            if let totalSize, last.end >= totalSize { break }
            guard last.end < Int64.max else { break }
            let end = last.end + min(chunkSize, (totalSize ?? Int64.max) - last.end)
            guard end - position <= window else { break }
            startLocked(appendSegmentLocked(at: last.end))
        }
    }

    private func appendSegmentLocked(at start: Int64) -> Segment {
        let end = start + min(chunkSize, (totalSize ?? Int64.max) - start)
        let segment = Segment(start: start, end: end)
        segments.append(segment)
        return segment
    }

    private func startLocked(_ segment: Segment) {
        // A retry or credential refresh can wake after another range got a 421.
        guard !gatewayFailed else {
            failLocked(segment, .fatal)
            return
        }
        segment.task?.cancel()
        // A forward seek may land beyond a capped or interrupted reply.
        // Skip the gap when the current request has finished.
        if segment === segments.first, segment.received < position {
            segment.data.removeAll(keepingCapacity: true)
            segment.start = position
        }
        lastRequestID += 1
        var request = URLRequest(url: source.url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        for (name, value) in source.currentHeaders { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("bytes=\(segment.received)-\(segment.end - 1)", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if let validator { request.setValue(validator, forHTTPHeaderField: "If-Range") }
        let task = session.dataTask(with: request)
        task.delegate = TaskDelegate(reader: self, generation: lastRequestID)
        segment.startedAhead = segment !== segments.first
        segment.requestID = lastRequestID
        segment.task = task
        segment.state = .connecting
        segment.retryAt = nil
        task.resume()
    }

    private func cancelLocked(_ segment: Segment) {
        segment.requestID = 0
        segment.task?.cancel()
        segment.task = nil
    }

    /// The range a callback belongs to, or nil for a request that has since
    /// been cancelled or replaced.
    private func segment(for requestID: Int) -> Segment? {
        guard requestID != 0 else { return nil }
        return segments.first { $0.requestID == requestID }
    }

    private func failLocked(_ segment: Segment, _ outcome: Outcome) {
        segment.task = nil
        segment.requestID = 0
        segment.state = .ended(outcome)
        if outcome == .transient {
            segment.retryAt = uptime() + retry.delay(forAttempt: segment.attempts + 1)
        }
    }

    /// Records the file's size and trims the ranges to it.
    private func adoptTotalLocked(_ total: Int64) {
        if totalSize == nil { totalSize = total }
        segments.removeAll { segment in
            guard segment.start >= total else { return false }
            cancelLocked(segment)
            return true
        }
        for segment in segments where segment.end > total {
            segment.end = total
            if segment.isFilled, segment.task != nil {
                cancelLocked(segment)
                segment.state = .ended(.complete)
            }
        }
    }

    /// Waits, unlocked from the transport, for the app to refresh the bearer.
    /// A nil result still retries: progress may already have rotated it.
    private func refreshLocked(deadline: Date) -> Bool {
        guard !refreshInFlight else { return false }
        refreshInFlight = true
        refreshFinished = false
        let source = source
        Task.detached { [weak self] in
            let headers = await source.refresh()
            if let headers { source.update(headers) }
            self?.finishRefresh()
        }
        while !refreshFinished, !cancelled {
            guard condition.wait(until: deadline) else { break }
        }
        let finished = refreshFinished
        refreshInFlight = false
        return finished && !cancelled
    }

    /// Wakes the read waiting in `refreshLocked`.
    private func finishRefresh() {
        condition.lock()
        refreshFinished = true
        condition.broadcast()
        condition.unlock()
    }

    // A query can select the file. Even a rotating signature must fall
    // back to sequential reads unless the provider guarantees identity.
    private static func sameResource(_ lhs: URL?, _ rhs: URL?) -> Bool {
        guard let lhs, let rhs else { return false }
        return lhs.absoluteString.prefix { $0 != "#" }.utf8.elementsEqual(
            rhs.absoluteString.prefix { $0 != "#" }.utf8)
    }

    private func disableReadAheadLocked() {
        // Keep If-Range for sequential requests. Cancel outstanding
        // speculation, including this request if it is now the head.
        allowsReadAhead = false
        for pending in segments where pending.startedAhead && pending.task != nil {
            cancelLocked(pending)
            pending.state = .idle
        }
    }

    fileprivate func receive(response: URLResponse, generation: Int) -> URLSession.ResponseDisposition {
        condition.lock(); defer { condition.broadcast(); condition.unlock() }
        guard !cancelled, let segment = segment(for: generation) else { return .cancel }
        guard let http = response as? HTTPURLResponse else {
            failLocked(segment, .fatal)
            return .cancel
        }
        if http.statusCode == 421 { gatewayFailed = true }
        let contentRange = http.value(forHTTPHeaderField: "Content-Range")
        let result = VividManagedStreamResponse.classify(
            status: http.statusCode, requestedOffset: segment.received,
            contentRange: contentRange, contentLength: http.expectedContentLength, knownTotal: totalSize)
        switch result {
        case .bytes(let total):
            // Lucid fixes seek_fn at open. Never switch a ranged stream to
            // sequential mode on a retry or a seek back to byte zero.
            if acceptedRange, http.statusCode == 200 {
                failLocked(segment, .fatal)
                return .cancel
            }
            if !acceptedRange { openingURL = http.url }
            if segment.startedAhead, !Self.sameResource(openingURL, http.url) {
                disableReadAheadLocked()
                return .cancel
            }
            let tag = http.value(forHTTPHeaderField: "ETag")?.trimmingCharacters(in: .whitespaces)
            if let tag {
                let opaque = Self.opaqueTag(tag)
                if let entityTag, opaque != entityTag {
                    Self.logger.error("Managed stream refused: the file changed during playback")
                    failLocked(segment, .fatal)
                    return .cancel
                }
                entityTag = opaque
                if validator == nil, Self.isStrongTag(tag) {
                    validator = tag
                    // A later validator protects reconnects but cannot prove
                    // the identity of bytes already read.
                    allowsReadAhead = !acceptedRange && maxParallel > 1
                }
            }
            if segment.startedAhead, let validator, tag?.utf8.elementsEqual(validator.utf8) != true {
                disableReadAheadLocked()
                return .cancel
            }
            if http.statusCode == 206 {
                acceptedRange = true
            } else {
                for pending in segments.dropFirst() { cancelLocked(pending) }
                segments = [segment]
                wholeResponse = true
                segment.end = total ?? Int64.max
            }
            if let total { adoptTotalLocked(total) }
            if http.statusCode == 206, let range = contentRange.flatMap(VividManagedStreamResponse.ContentRange.init) {
                // An origin may cap a range below our chunk size. Never use
                // bytes past the declared end, even if the body is longer.
                segment.responseEnd = min(segment.end, range.end + 1)
                if total == nil { segment.end = segment.responseEnd }
            }
            segment.state = .streaming
            return .allow
        case .endOfStream:
            let total = totalSize ?? contentRange.flatMap(VividManagedStreamResponse.ContentRange.unsatisfiedTotal)
                ?? segment.received
            adoptTotalLocked(total)
            if segments.contains(where: { $0 === segment }) { failLocked(segment, .complete) }
        case .authentication:
            Self.logger.warning("Managed stream HTTP \(http.statusCode, privacy: .public) at offset=\(segment.received, privacy: .public)")
            failLocked(segment, .authentication)
        case .transient:
            failLocked(segment, .transient)
        case .fatal(let reason):
            segment.sourceMissing = http.statusCode == 404 && Self.sameResource(http.url, source.url)
            Self.logger.error("Managed stream refused: \(reason, privacy: .public)")
            failLocked(segment, .fatal)
        }
        return .cancel
    }

    /// Build each hop from scratch. URLSession may copy custom headers such
    /// as X-Emby-Token even when it drops Authorization on an origin change.
    fileprivate func redirect(original: URLRequest, target: URL) -> URLRequest? {
        condition.lock(); defer { condition.unlock() }
        guard !cancelled, !gatewayFailed else { return nil }
        guard let origin = original.url, let scheme = target.scheme?.lowercased(),
              ["http", "https"].contains(scheme), target.host != nil,
              target.user == nil, target.password == nil else { return nil }
        let sameOrigin = scheme == origin.scheme?.lowercased()
            && target.host?.lowercased() == origin.host?.lowercased()
            && (target.port ?? (scheme == "https" ? 443 : 80)) == (origin.port ?? (scheme == "https" ? 443 : 80))
        if sameOrigin {
            var request = original
            request.url = target
            return request
        }
        guard source.isEmbyOrJellyfin, scheme == "https" else { return nil }
        // A Location can itself echo the server login. Keep a CDN's own
        // signed query intact, but never forward the provider token.
        let destination = target.absoluteString.removingPercentEncoding ?? target.absoluteString
        if let token = original.value(forHTTPHeaderField: "X-Emby-Token"),
           !token.isEmpty, destination.contains(token) { return nil }
        if let authorization = original.value(forHTTPHeaderField: "Authorization"),
           let field = authorization.range(of: "Token=\"", options: .caseInsensitive) {
            let token = authorization[field.upperBound...].prefix { $0 != "\"" }
            if !token.isEmpty, destination.contains(token) { return nil }
        }
        var request = URLRequest(url: target, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpShouldHandleCookies = false
        for field in ["Range", "If-Range", "Accept-Encoding"] {
            request.setValue(original.value(forHTTPHeaderField: field), forHTTPHeaderField: field)
        }
        return request
    }

    /// Retrying the same URL would only be redirected again.
    fileprivate func refuseRedirect(generation: Int) {
        condition.lock(); defer { condition.broadcast(); condition.unlock() }
        guard let segment = segment(for: generation) else { return }
        Self.logger.error("Managed stream refused a redirect to another origin")
        failLocked(segment, .fatal)
    }

    private static func isStrongTag(_ tag: String) -> Bool {
        let bytes = tag.utf8
        return bytes.count >= 2 && bytes.first == 0x22 && bytes.last == 0x22
            && bytes.dropFirst().dropLast().allSatisfy { $0 == 0x21 || ($0 >= 0x23 && $0 != 0x7f) }
    }

    static func opaqueTag(_ tag: String) -> String {
        let trimmed = tag.trimmingCharacters(in: .whitespaces)
        return trimmed.hasPrefix("W/") ? String(trimmed.dropFirst(2)) : trimmed
    }

    fileprivate func receive(data: Data, generation: Int) {
        condition.lock(); defer { condition.unlock() }
        guard !cancelled, !data.isEmpty, let segment = segment(for: generation) else { return }
        if wholeResponse {
            // A private session keeps a paused full response from blocking
            // other readers. Suspend for backpressure and bound even a single
            // oversized delivery by waiting for the consumer to make room.
            var rest = data[...]
            while !rest.isEmpty, !segment.isFilled {
                if segment.received - segment.start >= window {
                    segment.task?.suspend()
                    while !cancelled, segment.requestID == generation, segment.received - segment.start >= window {
                        condition.wait()
                    }
                    guard !cancelled, segment.requestID == generation else { return }
                    segment.task?.resume()
                }
                let n = min(rest.count, Int(window) - segment.data.count, Int(segment.end - segment.received))
                segment.data.append(rest.prefix(n))
                rest = rest.dropFirst(n)
                condition.broadcast()
            }
            return
        }
        // A 206 can extend past the requested end. Keep only the range.
        let room = Int(segment.responseEnd - segment.received)
        segment.data.append(data.count > room ? data.prefix(room) : data)
        segment.attempts = 0
        segment.authAttempts = 0
        if segment.received == segment.responseEnd {
            cancelLocked(segment)
            // Ask for a capped response's remainder when Lucid needs it.
            // Tiny caps must not generate a chain of speculative requests.
            segment.state = segment.isFilled ? .ended(.complete) : .idle
        }
        condition.broadcast()
    }

    fileprivate func complete(error: Error?, generation: Int) {
        condition.lock(); defer { condition.broadcast(); condition.unlock() }
        guard let segment = segment(for: generation) else { return }
        switch segment.state {
        case .streaming:
            if wholeResponse {
                if error == nil, totalSize == nil { adoptTotalLocked(segment.received) }
                failLocked(segment, segment.isFilled ? .complete : .fatal)
            } else if segment.isFilled {
                segment.task = nil
                segment.requestID = 0
                segment.state = .ended(.complete)
            } else {
                failLocked(segment, .transient)
            }
        case .connecting:
            failLocked(segment, .transient)
        default:
            segment.task = nil
        }
    }
}

private final class TaskDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private weak var reader: VividManagedStreamReader?
    private let generation: Int

    init(reader: VividManagedStreamReader, generation: Int) {
        self.reader = reader
        self.generation = generation
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        completionHandler(reader?.receive(response: response, generation: generation) ?? .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        reader?.receive(data: data, generation: generation)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        reader?.complete(error: error, generation: generation)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard let original = task.originalRequest, let target = request.url,
              let next = reader?.redirect(original: original, target: target) else {
            reader?.refuseRedirect(generation: generation)
            completionHandler(nil)
            return
        }
        completionHandler(next)
    }
}
