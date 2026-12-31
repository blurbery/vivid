import Foundation

/// A guide being asked for.
struct XMLTVRequest: Sendable {
    let url: URL
    /// Nobody asked for it just now, so it isn't fetched in Low Data Mode.
    var isAutomatic = false
    /// What the service gave with the one that's here.
    var validators: XMLTVValidators?
    /// What it means when there's nothing at the address.
    var nothingThere = LiveExternalGuideProblem.unreachable
    /// The only addresses it may be read from: its own, where `from` is nil,
    /// and any it's sent on to from another.
    var allows: @Sendable (_ from: URL?, _ to: URL) -> Bool = { _, new in XMLTVAddress.isAllowed(new) }

    /// Whether it may be sent on from one address to another: only to one it
    /// allows, and never from https to plain http, however many times it's
    /// sent on. An address can hold a login.
    func follows(from old: URL, to new: URL) -> Bool {
        allows(old, new) && (old.scheme?.lowercased() != "https" || new.scheme?.lowercased() == "https")
    }
}

enum XMLTVDelivery: Sendable {
    /// It's on its way, and can be read as it comes.
    case guide(XMLTVIncoming)
    /// The one that's here is still the latest.
    case unchanged
    /// Low Data Mode is on, and nobody asked.
    case later
}

/// Fetches a guide, handing it over as soon as the service begins to send it.
/// The address can hold a login, so neither it nor a system error leaves
/// here.
struct XMLTVDownloader: Sendable {
    var open: @Sendable (XMLTVRequest) async throws -> XMLTVDelivery

    /// Far more than any guide once it's unpacked. It only stops one that
    /// never ends.
    static let largest: Int64 = 4_000_000_000

    static let live = XMLTVDownloader(open: { request in
        guard request.allows(nil, request.url) else { throw LiveExternalGuideProblem.notAnAddress }
        return try await XMLTVDownload(request).open()
    })
}

/// A guide on its way to a temporary file, read by one thread while another
/// is still writing it. What's in memory is only ever the piece in hand.
final class XMLTVIncoming: @unchecked Sendable {
    private enum State { case coming, here, failed(Error) }

    let url: URL
    private let changed = NSCondition()
    private let file: FileHandle?
    private var written = 0
    private var state = State.coming
    private var taken = 0
    private var receipt: (bytes: Int64, waited: Double, validators: XMLTVValidators) = (0, 0, .init())
    fileprivate var stop: (@Sendable () -> Void)?

    fileprivate init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent(LiveGuideLibrary.leftover + UUID().uuidString)
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw LiveExternalGuideProblem.notSaved }
        file = try FileHandle(forUpdating: url)
    }

    /// One that's all here. The file goes with it.
    init(_ url: URL, validators: XMLTVValidators = .init()) {
        self.url = url
        file = try? FileHandle(forReadingFrom: url)
        written = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        receipt = (Int64(written), 0, validators)
        state = file == nil ? .failed(LiveExternalGuideProblem.unreachable) : .here
    }

    deinit {
        try? file?.close()
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: Reading

    /// The next part, waiting for it if it isn't here yet. Empty at the end.
    func next() throws -> Data {
        changed.lock()
        while case .coming = state, taken >= written { changed.wait() }
        let state = state, size = min(128 * 1024, written - taken)
        changed.unlock()
        if case .failed(let error) = state { throw error }
        guard size > 0, let file else { return Data() }
        var data = Data(count: size)
        let got = data.withUnsafeMutableBytes { pread(file.fileDescriptor, $0.baseAddress, size, off_t(taken)) }
        guard got > 0 else { throw LiveExternalGuideProblem.notSaved }
        taken += got
        return got == size ? data : data.prefix(got)
    }

    func rewind() { taken = 0 }

    /// Throws once it's been given up on.
    func check() throws {
        changed.lock()
        defer { changed.unlock() }
        if case .failed(let error) = state { throw error }
    }

    /// Whoever wanted it doesn't any more. Whoever is reading it stops.
    func cancel() {
        fail(CancellationError())
        stop?()
    }

    /// Whoever was reading it has finished with it, read to its end or not:
    /// what hasn't arrived yet stops coming. What was read stands.
    func leave() { stop?() }

    /// What came over the network, and what to ask with next time. Complete
    /// once it has all been read.
    var result: (bytes: Int64, waited: Double, validators: XMLTVValidators) {
        changed.lock()
        defer { changed.unlock() }
        return receipt
    }

    // MARK: Arriving

    fileprivate func add(_ data: Data) {
        guard let file else { return }
        do { try file.write(contentsOf: data) } catch { return fail(LiveExternalGuideProblem.notSaved) }
        changed.lock()
        written += data.count
        changed.broadcast()
        changed.unlock()
    }

    fileprivate func began(_ validators: XMLTVValidators) {
        changed.lock()
        receipt.validators = validators
        changed.unlock()
    }

    fileprivate func end(bytes: Int64, waited: Double) {
        changed.lock()
        receipt.bytes = bytes
        receipt.waited = waited
        if case .coming = state { state = .here }
        changed.broadcast()
        changed.unlock()
    }

    fileprivate func fail(_ error: Error) {
        changed.lock()
        if case .failed = state {} else { state = .failed(error) }
        changed.broadcast()
        changed.unlock()
    }

    fileprivate var size: Int {
        changed.lock()
        defer { changed.unlock() }
        return written
    }
}

private final class XMLTVDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let request: XMLTVRequest
    private let lock = NSLock()
    private var waiter: CheckedContinuation<XMLTVDelivery, Error>?
    private var problem: LiveExternalGuideProblem?
    private var incoming: XMLTVIncoming?
    private var received: Int64 = 0
    private let asked = Date()

    init(_ request: XMLTVRequest) { self.request = request }

    func open() async throws -> XMLTVDelivery {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 30 * 60
        configuration.allowsConstrainedNetworkAccess = !request.isAutomatic
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var ask = URLRequest(url: request.url)
        ask.setValue("Vivid/\(AppleDeviceIdentity.bundleAppVersion)", forHTTPHeaderField: "User-Agent")
        // The system asks for it compressed, and unpacks it, by itself.
        ask.setValue(request.validators?.etag, forHTTPHeaderField: "If-None-Match")
        ask.setValue(request.validators?.lastModified, forHTTPHeaderField: "If-Modified-Since")
        let task = session.dataTask(with: ask)
        // Playing and channel lists come before a guide.
        task.priority = URLSessionTask.lowPriority
        do {
            let delivery = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    lock.withLock { waiter = continuation }
                    task.resume()
                }
            } onCancel: { task.cancel() }
            if Task.isCancelled, case .guide(let guide) = delivery { guide.cancel() }
            try Task.checkCancellation()
            return delivery
        } catch {
            // Cancelled, it ends with an error like any other.
            try Task.checkCancellation()
            throw error
        }
    }

    private func answer(_ result: Result<XMLTVDelivery, Error>) {
        let waiter = lock.withLock {
            defer { self.waiter = nil }
            return self.waiter
        }
        waiter?.resume(with: result)
    }

    private func stop(_ task: URLSessionTask, _ problem: LiveExternalGuideProblem) {
        lock.withLock { self.problem = self.problem ?? problem }
        task.cancel()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        guard let url = request.url, let old = response.url, self.request.follows(from: old, to: url) else {
            stop(task, .notAGuide)
            return nil
        }
        return request
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse) async -> URLSession.ResponseDisposition {
        let http = response as? HTTPURLResponse, status = http?.statusCode ?? 0
        if status == 304, request.validators != nil {
            answer(.success(.unchanged))
            return .cancel
        }
        guard (200..<300).contains(status) else {
            stop(dataTask, [401, 403].contains(status) ? .refused : (400..<500).contains(status) && status != 429 ? request.nothingThere : .unreachable)
            return .cancel
        }
        guard let incoming = try? XMLTVIncoming() else {
            stop(dataTask, .notSaved)
            return .cancel
        }
        incoming.stop = { dataTask.cancel() }
        incoming.began(XMLTVValidators(etag: http?.value(forHTTPHeaderField: "ETag"), lastModified: http?.value(forHTTPHeaderField: "Last-Modified")))
        lock.withLock { self.incoming = incoming }
        answer(.success(.guide(incoming)))
        return .allow
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let incoming = lock.withLock({ self.incoming }) else { return }
        incoming.add(data)
        if incoming.size > XMLTVDownloader.largest {
            incoming.fail(LiveExternalGuideProblem.tooLarge)
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        // As it was sent, before the system unpacked it.
        lock.withLock { received = metrics.transactionMetrics.reduce(0) { $0 + $1.countOfResponseBodyBytesReceived } }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (incoming, problem, bytes) = lock.withLock { (self.incoming, self.problem, received) }
        if let incoming {
            if error == nil { incoming.end(bytes: bytes, waited: Date().timeIntervalSince(asked)) } else { incoming.fail(problem ?? .unreachable) }
        }
        if let problem { return answer(.failure(problem)) }
        switch (error as? URLError)?.networkUnavailableReason {
        case .constrained: answer(.success(.later))
        default: answer(.failure(error.map(XtreamClient.isUntrusted) == true ? LiveExternalGuideProblem.untrusted : .unreachable))
        }
    }
}
