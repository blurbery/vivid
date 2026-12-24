import XCTest
@testable import Vivid

/// Health reports: what MetricKit and the exit marker produce, how the store
/// keeps, prunes, counts and exports them, and how problems are titled.
final class AppHealthReportTests: XCTestCase {
    private static let now = Date(timeIntervalSince1970: 1_790_000_000)
    private static let app = AppHealthAppInfo(version: "0.14.3", build: "42", os: "iOS 18.1.0", device: "iPhone16,2")
    private static let appleTVApp = AppHealthAppInfo(version: "0.14.3", build: "42", os: "tvOS 26.0.0", device: "AppleTV14,1")
    private static let middleDot = " \u{00B7} "

    private var folder: URL!
    private var now: Date { Self.now }

    override func setUp() {
        super.setUp()
        DiagLog.resetSensitiveHostsForTesting()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppHealthReportTests-" + UUID().uuidString, isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
        DiagLog.resetSensitiveHostsForTesting()
        super.tearDown()
    }

    // MARK: - Fixtures

    private func makeStore(
        reports: Int, bytes: Int, age: TimeInterval, appErrors: Int = 5, in directory: URL? = nil
    ) -> AppHealthStore {
        AppHealthStore(
            directory: directory ?? folder,
            limits: .init(maxReports: reports, maxBytes: bytes, maxAge: age, maxAppErrors: appErrors),
            now: { AppHealthReportTests.now })
    }

    private func callStackJSON() throws -> Data {
        let child: [String: Any] = [
            "binaryUUID": "2B2C3D4E-5F60-4718-9A0B-C1D2E3F40517",
            "binaryName": "libsystem_kernel.dylib",
            "offsetIntoBinaryTextSegment": 42,
            "address": 4_296_000_000,
            "sampleCount": 3,
        ]
        let frame: [String: Any] = [
            "binaryUUID": "1B2C3D4E-5F60-4718-9A0B-C1D2E3F40516",
            "binaryName": "Vivid",
            "offsetIntoBinaryTextSegment": 123_456,
            "address": 4_295_000_000,
            "sampleCount": 3,
            "filePath": "/private/var/mobile/Media/Some.Movie.2019.mkv",
            "subFrames": [child],
        ]
        return try JSONSerialization.data(withJSONObject: [
            "callStackPerThread": true,
            "callStacks": [["threadAttributed": true, "callStackRootFrames": [frame]]],
            "unexpectedTopLevel": "drop me",
        ] as [String: Any])
    }

    private func crashInput() throws -> MetricKitDiagnosticInput {
        MetricKitDiagnosticInput(
            kind: .crash,
            payloadEnd: now,
            appVersion: "0.14.3",
            appBuild: "42",
            osVersion: "iPhone OS 18.1 (22B83)",
            deviceType: "iPhone16,2",
            values: ["signal": .int(11), "exception_type": .int(1), "region_format": .string("AU"), "pid": .int(1_234)],
            text: [
                "termination_reason": "Namespace SIGNAL, Code 11",
                "exception_message": "Request to https://media.example.com/Videos/abc/stream failed, Authorization: Bearer abcdefghijklmnop1234",
                "virtual_memory_region_info": "mapped file /private/var/mobile/Containers/Data/Some.Movie.2019.mkv",
            ],
            callStackTreeJSON: try callStackJSON())
    }

    private func exitMarker(build: String = "42", bootTime: Int = 1_000, debugger: Bool = false, hangMs: Int? = nil) -> AppHealthExitMarker {
        AppHealthExitMarker(
            build: build,
            bootTime: bootTime,
            armedAt: now,
            debuggerAttached: debugger,
            context: AppHealthContextSnapshot(phase: "browsing", playerOpen: true, playMethod: "DirectPlay", memoryWarnings: 2),
            hangInProgressMs: hangMs)
    }

    private func metricKitHang(at date: Date, seed: String, padding: Int = 0) -> AppHealthReport {
        AppHealthReport(
            kind: .hang, source: .metricKit, recordedAt: date, app: Self.app,
            details: ["duration_ms": .int(1_500), "padding": .string(String(repeating: "x", count: padding))],
            fingerprintSeed: seed)
    }

    private func exitReport(at date: Date, phase: String, playerOpen: Bool = false) -> AppHealthReport {
        AppHealthReport(
            kind: .unexpectedExit, source: .exitMarker, recordedAt: date, app: Self.app,
            details: ["likely_cause": .string("unknown")],
            context: ["phase": .string(phase), "player_open": .bool(playerOpen)],
            fingerprintSeed: String(date.timeIntervalSince1970))
    }

    private func report(_ kind: AppHealthReport.Kind, at date: Date, seed: String) -> AppHealthReport {
        AppHealthReport(
            kind: kind, source: kind == .appError ? .app : .exitMarker, recordedAt: date, app: Self.app,
            details: ["tag": .string("HTTP"), "method": .string("GET"), "path": .string("/api/" + seed)],
            fingerprintSeed: seed)
    }

    private func crashReport(signal: Int, foreground: Bool, playerOpen: Bool) -> AppHealthReport {
        AppHealthReport(
            kind: .crash, source: .exitMarker, recordedAt: now, app: Self.appleTVApp,
            details: ["signal": .int(signal), "foreground": .bool(foreground), "pid": .int(321)],
            context: ["phase": .string("browsing"), "player_open": .bool(playerOpen)],
            fingerprintSeed: "\(signal)|\(foreground)|\(playerOpen)")
    }

    private func settingsError(
        at date: Date,
        path: String = "/api/v2/settings/values/{id}",
        method: String = "PUT",
        app: AppHealthAppInfo = AppHealthAppInfo(version: "0.14.3", build: "54", os: "iOS 26.0", device: "iPhone17,1")
    ) -> AppHealthReport {
        AppHealthReport(
            kind: .appError, source: .app, recordedAt: date, app: app,
            details: [
                "category": .string("network"), "tag": .string("HTTP"), "method": .string(method),
                "path": .string(path), "status": .int(422),
            ],
            context: ["phase": .string("launching")],
            fingerprintSeed: "\(date.timeIntervalSince1970)-\(app.device)-\(method) \(path)")
    }

    private func downloadReport(_ failure: DownloadFailureReport, at date: Date) -> AppHealthReport {
        AppHealthReport(
            kind: .downloadFailure, source: .app, recordedAt: date, app: Self.app,
            details: failure.details, fingerprintSeed: String(date.timeIntervalSince1970))
    }

    // MARK: - Summarising MetricKit diagnostics

    func testCallStackKeepsSymbolicationFieldsAndDropsUnknownKeys() throws {
        let report = MetricKitReportSummariser.report(from: try crashInput())
        let text = String(decoding: try AppHealthStore.encoder.encode(report), as: UTF8.self)
        for kept in ["1B2C3D4E-5F60-4718-9A0B-C1D2E3F40516", "123456", "libsystem_kernel.dylib"] {
            XCTAssertTrue(text.contains(kept), kept)
        }
        for dropped in ["filePath", "Some.Movie", "unexpectedTopLevel"] {
            XCTAssertFalse(text.contains(dropped), dropped)
        }
    }

    // MARK: - Deep call stacks

    /// One linear stack `depth` frames deep, in MetricKit's nested form.
    private func nestedStackTree(depth: Int) -> [String: Any] {
        var frame: [String: Any] = ["binaryName": "libswiftCore.dylib", "offsetIntoBinaryTextSegment": depth - 1]
        for level in stride(from: depth - 2, through: 0, by: -1) {
            frame = [
                "binaryUUID": "1B2C3D4E-5F60-4718-9A0B-C1D2E3F40516",
                "binaryName": "Vivid",
                "offsetIntoBinaryTextSegment": level,
                "subFrames": [frame],
            ]
        }
        return ["callStackPerThread": true, "callStacks": [["threadAttributed": true, "callStackRootFrames": [frame]]]]
    }

    /// Hands a value from the test thread back to the test, under a lock.
    private final class Box<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Value?
        var value: Value? {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }

    /// Runs `body` on a thread with the 512 KB stack of a dispatch queue
    /// thread, where MetricKit payloads are read.
    private func onDispatchSizedStack<Value>(_ body: @escaping @Sendable () throws -> Value) throws -> Value {
        try onThread(stackSize: 512 * 1024, body)
    }

    private func onThread<Value>(stackSize: Int, _ body: @escaping @Sendable () throws -> Value) throws -> Value {
        let result = Box<Result<Value, Error>>()
        let done = expectation(description: "\(stackSize / 1024) KB thread")
        let thread = Thread {
            result.value = Result { try body() }
            done.fulfill()
        }
        thread.stackSize = stackSize
        thread.start()
        wait(for: [done], timeout: 60)
        return try XCTUnwrap(result.value).get()
    }

    private func frames(of report: AppHealthReport) -> [[String: DiagnosticsJSONValue]] {
        guard case .object(let tree) = report.callStackTree,
              case .array(let stacks) = tree["callStacks"],
              case .object(let stack) = stacks.first,
              case .array(let frames) = stack[MetricKitReportSummariser.framesKey] else { return [] }
        return frames.compactMap { if case .object(let frame) = $0 { return frame } else { return nil } }
    }

    /// Build 31 crashed at launch: a crash stack hundreds of frames deep,
    /// nested one JSON level per frame, overflowed the ingest thread's stack
    /// while it was encoded. Flat frames keep every step shallow.
    func testDeepCallStackIsKeptFlatAndStoredOnADispatchSizedStack() throws {
        var deepInput = try crashInput()
        deepInput.callStackTreeJSON = try JSONSerialization.data(withJSONObject: nestedStackTree(depth: 240))
        let input = deepInput
        let store = makeStore(reports: 10, bytes: 10_000_000, age: 86_400)
        let (report, reloaded, export) = try onDispatchSizedStack { () throws -> (AppHealthReport, [AppHealthReport], Data) in
            let report = MetricKitReportSummariser.report(from: input)
            store.add(report)
            let reloaded = store.reports()
            return (report, reloaded, store.exportData(reloaded))
        }
        let kept = frames(of: report)
        XCTAssertEqual(kept.count, 240)
        XCTAssertEqual(kept.first?["depth"], .int(0))
        XCTAssertEqual(kept.last?["depth"], .int(239))
        XCTAssertEqual(kept.last?["binaryName"], .string("libswiftCore.dylib"))
        XCTAssertEqual(reloaded.map(\.id), [report.id])
        XCTAssertEqual(reloaded.first?.callStackTree, report.callStackTree)
        let exported = try AppHealthStore.decoder.decode(AppHealthExport.self, from: export)
        XCTAssertEqual(exported.reports.map(\.report.callStackTree), [report.callStackTree])
        XCTAssertFalse(String(decoding: export, as: UTF8.self).contains("subFrames"))
    }

    func testCallStackFramesAreFlattenedDepthFirst() throws {
        func frame(_ offset: Int, _ subFrames: [[String: Any]] = []) -> [String: Any] {
            var frame: [String: Any] = ["binaryName": "Vivid", "offsetIntoBinaryTextSegment": offset]
            if !subFrames.isEmpty { frame["subFrames"] = subFrames }
            return frame
        }
        let roots = [frame(1, [frame(2, [frame(3)]), frame(4)]), frame(5)]
        var input = try crashInput()
        input.callStackTreeJSON = try JSONSerialization.data(withJSONObject: [
            "callStacks": [["threadAttributed": true, "callStackRootFrames": roots]],
        ] as [String: Any])
        let kept = frames(of: MetricKitReportSummariser.report(from: input))
        XCTAssertEqual(kept.map { $0["offsetIntoBinaryTextSegment"] }, [1, 2, 3, 4, 5].map { .int($0) })
        XCTAssertEqual(kept.map { $0["depth"] }, [0, 1, 2, 1, 0].map { .int($0) })
    }

    /// `JSONSerialization` refuses JSON nested past 512 levels, about 254
    /// frames, so the depth cap is checked on an already parsed tree.
    func testCallStackDepthLimitStillApplies() throws {
        let tree = try XCTUnwrap(MetricKitReportSummariser.allowListedCallStackTree(
            nestedStackTree(depth: MetricKitReportSummariser.maxDepth + 40)))
        let report = AppHealthReport(
            kind: .crash, source: .metricKit, recordedAt: now, app: Self.app,
            details: [:], callStackTree: tree, fingerprintSeed: "depth")
        let kept = frames(of: report)
        XCTAssertEqual(kept.count, MetricKitReportSummariser.maxDepth)
        XCTAssertEqual(kept.last?["depth"], .int(MetricKitReportSummariser.maxDepth - 1))
    }

    func testCallStackFrameBudgetIsSharedAcrossStacks() throws {
        let wide: [[String: Any]] = (0..<2_000).map { ["binaryName": "Vivid", "offsetIntoBinaryTextSegment": $0] }
        let tree = try XCTUnwrap(MetricKitReportSummariser.allowListedCallStackTree([
            "callStacks": [["callStackRootFrames": wide], ["callStackRootFrames": wide]],
        ]))
        guard case .object(let fields) = tree, case .array(let stacks) = fields["callStacks"] else {
            return XCTFail("no stacks")
        }
        let counts = stacks.map { stack -> Int in
            guard case .object(let fields) = stack,
                  case .array(let frames) = fields[MetricKitReportSummariser.framesKey] else { return -1 }
            return frames.count
        }
        XCTAssertEqual(counts, [2_000, MetricKitReportSummariser.maxFrames - 2_000])
    }

    /// A call stack as earlier builds kept it, each caller nested inside the
    /// frame it called. This is those builds' own code.
    private static func earlierBuildTree(_ root: [String: Any]) -> DiagnosticsJSONValue? {
        guard let stacks = root["callStacks"] as? [[String: Any]] else { return nil }
        var budget = MetricKitReportSummariser.maxFrames
        var keptStacks: [DiagnosticsJSONValue] = []
        for stack in stacks.prefix(MetricKitReportSummariser.maxStacks) {
            var keptStack: [String: DiagnosticsJSONValue] = [:]
            if let attributed = stack["threadAttributed"] as? Bool { keptStack["threadAttributed"] = .bool(attributed) }
            let roots = stack["callStackRootFrames"] as? [[String: Any]] ?? []
            keptStack["callStackRootFrames"] = .array(earlierBuildFrames(roots, depth: 0, budget: &budget))
            keptStacks.append(.object(keptStack))
        }
        var kept: [String: DiagnosticsJSONValue] = ["callStacks": .array(keptStacks)]
        if let perThread = root["callStackPerThread"] as? Bool { kept["callStackPerThread"] = .bool(perThread) }
        return .object(kept)
    }

    private static func earlierBuildFrames(_ frames: [[String: Any]], depth: Int, budget: inout Int) -> [DiagnosticsJSONValue] {
        guard depth < MetricKitReportSummariser.maxDepth else { return [] }
        var kept: [DiagnosticsJSONValue] = []
        for frame in frames {
            guard budget > 0 else { break }
            budget -= 1
            var keptFrame: [String: DiagnosticsJSONValue] = [:]
            if let uuid = frame["binaryUUID"] as? String, UUID(uuidString: uuid) != nil {
                keptFrame["binaryUUID"] = .string(uuid.uppercased())
            }
            if let name = frame["binaryName"] as? String {
                keptFrame["binaryName"] = .string(MetricKitReportSummariser.binaryNameToken(name))
            }
            for key in ["offsetIntoBinaryTextSegment", "address", "sampleCount"] {
                if let number = frame[key] as? Int { keptFrame[key] = .int(number) }
            }
            if let subFrames = frame["subFrames"] as? [[String: Any]], !subFrames.isEmpty {
                keptFrame["subFrames"] = .array(earlierBuildFrames(subFrames, depth: depth + 1, budget: &budget))
            }
            kept.append(.object(keptFrame))
        }
        return kept
    }

    /// What an earlier build stored for `input`, made the way that build
    /// made it: the stack nested, the ID from that nested form, and the
    /// store's encoder. Encoding it recurses once per level, so it has a
    /// thread with a deep stack.
    private func earlierBuildReport(from input: MetricKitDiagnosticInput) throws -> (id: String, data: Data) {
        try onThread(stackSize: 16 * 1024 * 1024) {
            let fresh = MetricKitReportSummariser.report(from: input)
            let root = try XCTUnwrap(
                JSONSerialization.jsonObject(with: try XCTUnwrap(input.callStackTreeJSON)) as? [String: Any])
            let tree = Self.earlierBuildTree(root)
            let details = String(decoding: try AppHealthStore.encoder.encode(fresh.details), as: UTF8.self)
            let canonicalTree = String(decoding: try AppHealthStore.encoder.encode(tree), as: UTF8.self)
            let report = AppHealthReport(
                kind: input.kind, source: .metricKit, recordedAt: input.payloadEnd, app: fresh.app,
                details: fresh.details, callStackTree: tree,
                fingerprintSeed: "\(input.payloadEnd.timeIntervalSince1970)|\(fresh.app.build)|\(details)|\(canonicalTree)")
            return (report.id, try AppHealthStore.encoder.encode(report))
        }
    }

    /// Saves the report an earlier build made from `input`, with the server
    /// host salted by another launch. Returns its ID and file.
    @discardableResult
    private func writeEarlierBuildReport(
        from input: MetricKitDiagnosticInput, in directory: URL? = nil
    ) throws -> (id: String, file: URL) {
        let earlier = try earlierBuildReport(from: input)
        let stored = String(decoding: earlier.data, as: UTF8.self)
        XCTAssertTrue(stored.contains("[host:"))
        let salted = stored.replacingOccurrences(
            of: "\\[host:[0-9a-f]{12}\\]", with: "[host:0123456789ab]", options: .regularExpression)
        XCTAssertNotEqual(salted, stored)
        let directory = directory ?? folder!
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent(earlier.id).appendingPathExtension("json")
        try Data(salted.utf8).write(to: file)
        return (earlier.id, file)
    }

    /// A crash payload whose report period ends part way through a second,
    /// which the stored copy rounds to whole seconds.
    private func deepCrashInput(depth: Int, endingAfter seconds: TimeInterval = 0.75) throws -> MetricKitDiagnosticInput {
        var input = try crashInput()
        input.payloadEnd = now.addingTimeInterval(seconds)
        input.callStackTreeJSON = try JSONSerialization.data(withJSONObject: nestedStackTree(depth: depth))
        return input
    }

    /// At launch the subscriber adds the payloads first, before anything else
    /// reads the store: the earlier build's copy is flattened, keeps its ID
    /// and is rewritten, and the same payload is not added again under its
    /// new ID.
    func testNestedStackFromAnEarlierBuildIsFlattenedOnLoad() throws {
        let input = try deepCrashInput(depth: 200)
        let fresh = MetricKitReportSummariser.report(from: input)
        let (earlierID, file) = try writeEarlierBuildReport(from: input)
        XCTAssertNotEqual(earlierID, fresh.id, "the ID changed with the stack's stored form")
        let store = makeStore(reports: 10, bytes: 10_000_000, age: 86_400)
        let (addedAgain, loaded) = try onDispatchSizedStack { () -> (Bool, [AppHealthReport]) in
            (store.add(fresh), store.reports())
        }
        XCTAssertFalse(addedAgain)
        XCTAssertEqual(loaded.map(\.id), [earlierID])
        XCTAssertEqual(loaded.first?.callStackTree, fresh.callStackTree)
        XCTAssertEqual(loaded.first?.flattenedFromNestedStack, true)
        let rewritten = String(decoding: try Data(contentsOf: file), as: UTF8.self)
        XCTAssertFalse(rewritten.contains(MetricKitReportSummariser.legacyFramesKey))
        XCTAssertFalse(rewritten.contains("subFrames"))
        // The store's marker stays out of what is sent.
        XCTAssertFalse(String(decoding: store.exportData(loaded), as: UTF8.self).contains("flattenedFromNestedStack"))
    }

    func testEarlierBuildReplayAtTheFrameLimitDistinguishesCutChildrenFromALeaf() throws {
        var roots = Array(repeating: ["address": 1] as [String: Any], count: 2_999)
        roots.append(["address": 2, "subFrames": [["address": 3]]])
        var input = try crashInput()
        input.callStackTreeJSON = try JSONSerialization.data(withJSONObject: [
            "callStacks": [["callStackRootFrames": roots]],
        ])
        let (earlierID, _) = try writeEarlierBuildReport(from: input)
        let store = makeStore(reports: 10, bytes: 10_000_000, age: 86_400)
        let replay = MetricKitReportSummariser.report(from: input)
        XCTAssertEqual(MetricKitReportSummariser.earlierBuildID(of: replay), earlierID)
        XCTAssertFalse(store.add(replay))
        XCTAssertEqual(store.reports().map(\.id), [earlierID])

        roots[2_999]["subFrames"] = nil
        input.callStackTreeJSON = try JSONSerialization.data(withJSONObject: [
            "callStacks": [["callStackRootFrames": roots]],
        ])
        let leaf = MetricKitReportSummariser.report(from: input)
        XCTAssertEqual(MetricKitReportSummariser.earlierBuildID(of: leaf), try earlierBuildReport(from: input).id)
        XCTAssertTrue(store.add(leaf))
    }

    func testAFlattenedReportDoesNotHideADifferentPayload() throws {
        try writeEarlierBuildReport(from: try deepCrashInput(depth: 40))
        let store = makeStore(reports: 10, bytes: 10_000_000, age: 86_400)
        let later = MetricKitReportSummariser.report(from: try deepCrashInput(depth: 40, endingAfter: 2))
        let otherStack = MetricKitReportSummariser.report(from: try deepCrashInput(depth: 41))
        XCTAssertTrue(store.add(later))
        XCTAssertTrue(store.add(otherStack))
        XCTAssertEqual(store.reports().count, 3)
    }

    /// A stored date keeps whole seconds, but the earlier build's ID was made
    /// from the payload's end to the fraction of a second. Another payload
    /// that ends within the same second, with the same details and frames,
    /// is another report, and a replay of either is still turned away.
    func testAFlattenedReportDoesNotHideAPayloadEndingInTheSameSecond() throws {
        let kept = try deepCrashInput(depth: 40, endingAfter: 0.1)
        let (earlierID, _) = try writeEarlierBuildReport(from: kept)
        let other = MetricKitReportSummariser.report(from: try deepCrashInput(depth: 40, endingAfter: 0.9))
        let store = makeStore(reports: 10, bytes: 10_000_000, age: 86_400)
        XCTAssertFalse(store.add(MetricKitReportSummariser.report(from: kept)), "the payload the earlier build kept")
        XCTAssertTrue(store.add(other), "another payload, 0.8 s later")
        XCTAssertFalse(store.add(other))
        XCTAssertFalse(store.add(MetricKitReportSummariser.report(from: kept)))
        let reports = store.reports()
        XCTAssertEqual(Set(reports.map(\.id)), [earlierID, other.id])
        XCTAssertEqual(reports.map(\.callStackTree), [other.callStackTree, other.callStackTree], "the same frames in both")
    }

    /// The deepest stack an earlier build could keep, as that build's own
    /// bytes. Its encoder refuses a report nested past 253 frames, so none
    /// deeper was ever stored. Read on the thread size payloads are read on,
    /// the report keeps its ID and every frame, and the same payload is not
    /// added again.
    func testTheDeepestEarlierBuildStackIsFlattenedOnADispatchSizedStack() throws {
        let depth = 253
        let input = try deepCrashInput(depth: depth)
        let fresh = MetricKitReportSummariser.report(from: input)
        XCTAssertEqual(frames(of: fresh).count, depth)
        let (earlierID, file) = try writeEarlierBuildReport(from: input)
        XCTAssertNotNil(AppHealthStore.decodeNestedCallStackReport(try Data(contentsOf: file)),
                        "flattened, not left to the decoder")
        let store = makeStore(reports: 10, bytes: 10_000_000, age: 86_400)
        let (addedAgain, loaded) = try onDispatchSizedStack { () -> (Bool, [AppHealthReport]) in
            (store.add(fresh), store.reports())
        }
        XCTAssertFalse(addedAgain)
        XCTAssertEqual(loaded.map(\.id), [earlierID])
        XCTAssertEqual(loaded.first.map { frames(of: $0).count }, depth)
        XCTAssertEqual(loaded.first?.callStackTree, fresh.callStackTree)
        XCTAssertEqual(loaded.first?.flattenedFromNestedStack, true)
        XCTAssertFalse(String(decoding: try Data(contentsOf: file), as: UTF8.self).contains("subFrames"))

        // One frame more and the earlier build's encoder gives up, so the
        // report was never written.
        XCTAssertThrowsError(try earlierBuildReport(from: try deepCrashInput(depth: depth + 1)))
        // Past 254 frames MetricKit's own tree isn't read at all, in this
        // build or an earlier one.
        XCTAssertNil(MetricKitReportSummariser.report(from: try deepCrashInput(depth: depth + 2)).callStackTree)
    }

    /// A file that names the old key and can't be read without recursion is
    /// removed, never handed to the decoder: nested past what
    /// `JSONSerialization` takes, or nested with a field that doesn't decode.
    func testANestedReportThatCannotBeReadIsRemovedWithoutDecodingIt() throws {
        let earlier = try earlierBuildReport(from: try deepCrashInput(depth: 253))
        let text = String(decoding: earlier.data, as: UTF8.self)
        let badField = text.replacingOccurrences(of: "\"kind\" : \"crash\"", with: "\"kind\" : \"crash\",\n  \"lastSeenAt\" : 5")
        XCTAssertNotEqual(badField, text)
        let nesting = 600
        let tooDeep = "{\"callStackTree\":{\"callStacks\":[{\"\(MetricKitReportSummariser.legacyFramesKey)\":"
            + String(repeating: "[", count: nesting) + String(repeating: "]", count: nesting) + "}]}}"
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = [folder.appendingPathComponent("badfield.json"), folder.appendingPathComponent("toodeep.json")]
        try Data(badField.utf8).write(to: files[0])
        try Data(tooDeep.utf8).write(to: files[1])
        let store = makeStore(reports: 10, bytes: 10_000_000, age: 86_400)
        let loaded = try onDispatchSizedStack { store.reports() }
        XCTAssertEqual(loaded.map(\.id), [])
        for file in files { XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), file.lastPathComponent) }
    }

    /// When the flat copy can't be written, the earlier build's file stays
    /// as it was and is still read and matched. Only that file is locked, so
    /// the store can still add other reports: the replay is turned away
    /// because it was matched, not because nothing can be written.
    func testAFailedRewriteKeepsTheEarlierBuildsReport() throws {
        let input = try deepCrashInput(depth: 40)
        let fresh = MetricKitReportSummariser.report(from: input)
        let (earlierID, file) = try writeEarlierBuildReport(from: input)
        let original = try Data(contentsOf: file)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: file.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: file.path) }
        let store = makeStore(reports: 10, bytes: 10_000_000, age: 86_400)
        let loaded = store.reports()
        XCTAssertEqual(loaded.map(\.id), [earlierID])
        XCTAssertEqual(loaded.first?.callStackTree, fresh.callStackTree)
        XCTAssertEqual(try Data(contentsOf: file), original, "the rewrite failed")
        XCTAssertTrue(store.add(MetricKitReportSummariser.report(from: try deepCrashInput(depth: 41))), "other reports are still written")
        XCTAssertFalse(store.add(fresh), "the earlier build's copy is still matched")
        XCTAssertEqual(store.reports().count, 2)
        XCTAssertEqual(try Data(contentsOf: file), original)
    }

    /// A flat report whose text happens to name the old key is read as it
    /// is, not emptied and rewritten.
    func testAFlatReportNamingTheOldKeyIsLeftAlone() throws {
        var input = try crashInput()
        input.text["exception_name"] = MetricKitReportSummariser.legacyFramesKey
        let report = MetricKitReportSummariser.report(from: input)
        let store = makeStore(reports: 10, bytes: 10_000_000, age: 86_400)
        XCTAssertTrue(store.add(report))
        let file = folder.appendingPathComponent(report.id).appendingPathExtension("json")
        let written = try Data(contentsOf: file)
        XCTAssertTrue(AppHealthStore.mayHaveNestedCallStack(written))
        let loaded = store.reports()
        XCTAssertEqual(loaded.first?.callStackTree, report.callStackTree)
        XCTAssertFalse(frames(of: try XCTUnwrap(loaded.first)).isEmpty)
        XCTAssertNil(loaded.first?.flattenedFromNestedStack)
        XCTAssertEqual(try Data(contentsOf: file), written)
    }

    /// Issue IDs and groups come from the stack's top frame, which is the
    /// same frame in the flat form and the earlier nested one.
    func testTopFrameIsTheSameInTheFlatAndNestedForms() throws {
        func crash(_ tree: DiagnosticsJSONValue?) -> AppHealthReport {
            AppHealthReport(
                kind: .crash, source: .metricKit, recordedAt: now, app: Self.app,
                details: ["signal": .int(11)], callStackTree: tree, fingerprintSeed: UUID().uuidString)
        }
        func tree(topOffset: Int) -> [String: Any] {
            ["callStacks": [["threadAttributed": true, "callStackRootFrames": [[
                "binaryName": "Vivid", "offsetIntoBinaryTextSegment": topOffset,
                "subFrames": [["binaryName": "Vivid", "offsetIntoBinaryTextSegment": 7]],
            ]]]]]
        }
        let nested = try AppHealthStore.decoder.decode(
            DiagnosticsJSONValue.self, from: JSONSerialization.data(withJSONObject: tree(topOffset: 123)))
        let flat = crash(MetricKitReportSummariser.allowListedCallStackTree(tree(topOffset: 123)))
        let otherTop = crash(MetricKitReportSummariser.allowListedCallStackTree(tree(topOffset: 456)))
        XCTAssertEqual(flat.issueID, crash(nested).issueID)
        XCTAssertEqual(flat.groupKey, crash(nested).groupKey)
        XCTAssertNotEqual(flat.issueID, otherTop.issueID)
        XCTAssertNotEqual(flat.groupKey, otherTop.groupKey)
        XCTAssertNotEqual(flat.issueID, crash(nil).issueID)
    }

    /// Matching by content is only for reports flattened from an earlier
    /// build. Two payloads that end within the same second stay apart.
    func testMetricKitReportsInTheFlatFormAreMatchedByIDOnly() throws {
        var first = try crashInput()
        var second = first
        first.payloadEnd = now.addingTimeInterval(0.1)
        second.payloadEnd = now.addingTimeInterval(0.8)
        let store = makeStore(reports: 10, bytes: 10_000_000, age: 86_400)
        XCTAssertTrue(store.add(MetricKitReportSummariser.report(from: first)))
        XCTAssertTrue(store.add(MetricKitReportSummariser.report(from: second)))
        XCTAssertFalse(store.add(MetricKitReportSummariser.report(from: second)))
        XCTAssertEqual(store.reports().count, 2)
    }

    func testFreeTextIsRedactedAndUnlistedFieldsAreDropped() throws {
        let report = MetricKitReportSummariser.report(from: try crashInput())
        let text = String(decoding: try AppHealthStore.encoder.encode(report), as: UTF8.self)
        XCTAssertEqual(report.details["signal"], .int(11))
        XCTAssertNotNil(report.details["termination_reason"])
        XCTAssertNil(report.details["region_format"])
        XCTAssertNil(report.details["pid"])
        XCTAssertNil(report.details["virtual_memory_region_info"])
        XCTAssertFalse(text.contains("media.example.com"))
        XCTAssertFalse(text.contains("abcdefghijklmnop1234"))
        XCTAssertFalse(text.contains("\"AU\""))
    }

    func testOddBinaryNamesAreReplaced() {
        XCTAssertEqual(MetricKitReportSummariser.binaryNameToken("Vivid"), "Vivid")
        XCTAssertEqual(MetricKitReportSummariser.binaryNameToken("/Users/someone/Vivid"), "[redacted]")
        XCTAssertEqual(MetricKitReportSummariser.binaryNameToken(""), "[redacted]")
    }

    func testSamePayloadProducesSameReportID() throws {
        let input = try crashInput()
        XCTAssertEqual(MetricKitReportSummariser.report(from: input).id, MetricKitReportSummariser.report(from: input).id)
        var later = input
        later.payloadEnd = input.payloadEnd.addingTimeInterval(86_400)
        XCTAssertNotEqual(MetricKitReportSummariser.report(from: later).id, MetricKitReportSummariser.report(from: input).id)
    }

    // MARK: - Exit markers and context tokens

    func testExitMarkerVerdicts() {
        XCTAssertEqual(AppHealthExitMarker.evaluate(nil, currentBuild: "42", currentBootTime: 1_000), .none)
        XCTAssertEqual(AppHealthExitMarker.evaluate(exitMarker(debugger: true), currentBuild: "42", currentBootTime: 1_000),
                       .discarded(reason: "debugger"))
        XCTAssertEqual(AppHealthExitMarker.evaluate(exitMarker(), currentBuild: "43", currentBootTime: 1_000),
                       .discarded(reason: "build_changed"))
        XCTAssertEqual(AppHealthExitMarker.evaluate(exitMarker(), currentBuild: "42", currentBootTime: 1_100),
                       .discarded(reason: "device_restarted"))
        XCTAssertEqual(AppHealthExitMarker.evaluate(exitMarker(), currentBuild: "42", currentBootTime: 1_003),
                       .unexpectedExit(exitMarker()))
    }

    func testExitDuringHangIsLabelledAsHang() {
        let report = exitMarker(hangMs: 4_500).report(detectedAt: Date(), app: Self.appleTVApp)
        XCTAssertEqual(report.kind, .unexpectedExit)
        XCTAssertEqual(report.details["likely_cause"], .string("hang"))
        XCTAssertEqual(report.details["hang_in_progress_ms"], .int(4_500))
        XCTAssertEqual(report.context?["player_open"], .bool(true))
        XCTAssertEqual(report.context?["play_method"], .string("DirectPlay"))
    }

    func testPlayMethodTokenRejectsAnythingButShortWords() {
        XCTAssertEqual(AppHealthContextSnapshot.playMethodToken("DirectPlay"), "DirectPlay")
        XCTAssertEqual(AppHealthContextSnapshot.playMethodToken("remux_hls"), "remux_hls")
        XCTAssertNil(AppHealthContextSnapshot.playMethodToken("https://media.example.com/x"))
        XCTAssertNil(AppHealthContextSnapshot.playMethodToken(String(repeating: "a", count: 40)))
        XCTAssertNil(AppHealthContextSnapshot.playMethodToken(nil))
    }

    // MARK: - Storing, limits and export

    func testStoreSkipsDuplicatesAndKeepsNewestFirst() {
        let store = makeStore(reports: 10, bytes: 1_000_000, age: 86_400)
        XCTAssertTrue(store.add(metricKitHang(at: now - 60, seed: "a")))
        XCTAssertFalse(store.add(metricKitHang(at: now - 60, seed: "a")))
        XCTAssertTrue(store.add(metricKitHang(at: now, seed: "b")))
        XCTAssertEqual(store.reports().map(\.recordedAt), [now, now - 60])
    }

    func testStoreEnforcesCountAgeAndSizeLimits() {
        let counted = makeStore(reports: 2, bytes: 1_000_000, age: 3_600)
        counted.add(metricKitHang(at: now - 7_200, seed: "expired"))
        counted.add(metricKitHang(at: now - 30, seed: "older"))
        counted.add(metricKitHang(at: now - 20, seed: "middle"))
        counted.add(metricKitHang(at: now - 10, seed: "newest"))
        XCTAssertEqual(counted.reports().map(\.recordedAt), [now - 10, now - 20])

        let small = makeStore(reports: 10, bytes: 3_000, age: 3_600, in: folder.appendingPathComponent("small", isDirectory: true))
        small.add(metricKitHang(at: now - 20, seed: "big-old", padding: 1_500))
        small.add(metricKitHang(at: now - 10, seed: "big-new", padding: 1_500))
        XCTAssertEqual(small.reports().count, 1)
    }

    func testRemoveAllAndExport() throws {
        let store = makeStore(reports: 10, bytes: 1_000_000, age: 86_400)
        store.add(metricKitHang(at: now, seed: "a"))
        let export = try AppHealthStore.decoder.decode(AppHealthExport.self, from: store.exportData(store.reports()))
        XCTAssertEqual(export.reports.count, 1)
        XCTAssertEqual(export.format, AppHealthReport.formatVersion)
        store.removeAll()
        XCTAssertTrue(store.reports().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    // MARK: - Grouping and sent state

    func testSimilarReportsShareAGroupNewestFirst() {
        let groups = AppHealthReportGroup.grouping([
            exitReport(at: now - 300, phase: "launching"),
            exitReport(at: now, phase: "launching"),
            exitReport(at: now - 100, phase: "browsing", playerOpen: true),
        ])
        XCTAssertEqual(groups.map(\.summary), [
            "Closed unexpectedly while opening (cause unknown)",
            "Closed unexpectedly during playback (cause unknown)",
        ])
        XCTAssertEqual(groups.first?.reports.count, 2)
        XCTAssertEqual(groups.first?.latest.recordedAt, now)
    }

    func testUnsentExcludesSentReports() {
        let first = exitReport(at: now, phase: "launching")
        let second = exitReport(at: now - 600, phase: "launching")
        XCTAssertEqual(AppHealthSendState.unsent(in: [first, second], sentIDs: []).count, 2)
        XCTAssertEqual(AppHealthSendState.unsent(in: [first, second], sentIDs: [second.id]).map(\.id), [first.id])
    }

    // MARK: - Pruning by kind, and trail lines

    func testAppErrorsAreDroppedBeforeCrashes() {
        let store = makeStore(reports: 3, bytes: 1_000_000, age: 86_400, appErrors: 5)
        store.add(report(.crash, at: now - 500, seed: "old-crash"))
        store.add(report(.appError, at: now - 10, seed: "error-1"))
        store.add(report(.appError, at: now - 5, seed: "error-2"))
        store.add(report(.hang, at: now, seed: "hang"))
        let kinds = store.reports().map(\.kind)
        XCTAssertTrue(kinds.contains(.crash))
        XCTAssertTrue(kinds.contains(.hang))
        XCTAssertEqual(kinds.filter { $0 == .appError }.count, 1)
    }

    func testAppErrorsHaveTheirOwnCap() {
        let store = makeStore(reports: 20, bytes: 1_000_000, age: 86_400, appErrors: 2)
        for index in 0..<4 {
            store.add(report(.appError, at: now + TimeInterval(index), seed: "error-\(index)"))
        }
        XCTAssertEqual(store.reports().count, 2)
    }

    func testRecentEventLinesAreReadableAndRedacted() throws {
        let rendered = try XCTUnwrap(DiagLog.renderedLine(
            level: .warning, category: .network, tag: "HTTP",
            message: "request failed for https://media.example.com/Videos/abc/Movie.Name.2019.mkv",
            attrs: ["status": .int(500)], timestamp: now, captureSessionID: "-"))
        let readable = try XCTUnwrap(AppHealthTrail.readableLine(fromRendered: rendered))
        XCTAssertTrue(readable.contains("W network/HTTP request failed"))
        XCTAssertTrue(readable.hasSuffix("status=500"))
        XCTAssertFalse(readable.contains("media.example.com"))
        XCTAssertFalse(readable.contains("Movie.Name"))
    }

    // MARK: - Problem titles and filtering

    func testCrashTitlesSayWhatWasHappening() {
        let segv = crashReport(signal: 11, foreground: true, playerOpen: true)
        XCTAssertEqual(segv.groupSummary, "Crashed during playback: invalid memory access")
        XCTAssertEqual(segv.technicalCode, "SIGSEGV")
        XCTAssertEqual(crashReport(signal: 5, foreground: true, playerOpen: false).groupSummary,
                       "Crashed while browsing: internal check failed")
        XCTAssertEqual(crashReport(signal: 5, foreground: false, playerOpen: true).groupSummary,
                       "Crashed during playback: internal check failed")
        XCTAssertEqual(crashReport(signal: 6, foreground: false, playerOpen: false).groupSummary,
                       "Crashed in the background: app stopped itself")
        XCTAssertNotEqual(segv.groupKey, crashReport(signal: 11, foreground: true, playerOpen: false).groupKey)
    }

    func testOnlyAppSideNetworkErrorsAreReported() {
        XCTAssertTrue(AppHealthMonitor.isAppSideNetworkError(["outcome": .string("decode_failed")]))
        XCTAssertTrue(AppHealthMonitor.isAppSideNetworkError(["status": .int(400)]))
        XCTAssertTrue(AppHealthMonitor.isAppSideNetworkError(["status": .int(422)]))
        for status in [401, 403, 404, 408, 429, 500, 502, 503] {
            XCTAssertFalse(AppHealthMonitor.isAppSideNetworkError(["status": .int(status)]), "\(status)")
        }
        XCTAssertFalse(AppHealthMonitor.isAppSideNetworkError([
            "outcome": .string("transport_error"), "error_code": .string("timed_out"),
        ]))
    }

    func testASessionTheServerEndedOnPurposeIsNotAnAppError() throws {
        func attributes(_ status: Int, _ body: String?) -> [String: DiagLogAttributeValue] {
            ["status": .int(status), "outcome": .string("http_error"),
             "error_code": .string(HTTPDiagnosticsErrorCode.http(status: status, body: body))]
        }
        let problem = "https://siloserver.org/docs/api/v2/problems/"
        let ended = [
            ("playback_session_paused_timeout", #"{"error":"playback_session_paused_timeout","message":"Server words"}"#),
            ("playback_session_ended", #"{"error":"playback_session_ended","message":"Server words"}"#),
            ("playback_session_ended", #"{"type":"\#(problem)playback_session_ended","status":410,"detail":"Server words"}"#),
        ]
        for (code, body) in ended {
            let attrs = attributes(410, body)
            XCTAssertFalse(AppHealthMonitor.isAppSideNetworkError(attrs), body)
            // The recent-events line still says what happened, by code only.
            let rendered = try XCTUnwrap(DiagLog.renderedLine(
                level: .error, category: .network, tag: "HTTP", message: "http error", attrs: attrs, captureSessionID: "-"))
            let line = try XCTUnwrap(AppHealthTrail.readableLine(fromRendered: rendered))
            XCTAssertTrue(line.hasSuffix("error_code=\(code) outcome=http_error status=410"), line)
        }
        // Any other 410, and the same code on another status, still count.
        let others: [(Int, String?)] = [
            (410, nil), (410, ""), (410, "Gone"), (410, #"{"error":"some_other_code"}"#),
            (410, #"{"type":"\#(problem)client_upgrade_required","status":410}"#),
            (400, #"{"error":"playback_session_ended"}"#), (422, #"{"error":"playback_session_paused_timeout"}"#),
        ]
        for (status, body) in others {
            XCTAssertTrue(AppHealthMonitor.isAppSideNetworkError(attributes(status, body)), "\(status) \(body ?? "nil")")
            XCTAssertEqual(HTTPDiagnosticsErrorCode.http(status: status, body: body), "http_\(status)")
        }
    }

    func testPlaybackFailuresOutsideTheAppAreSkipped() {
        var context = AppHealthContextSnapshot(phase: "browsing", playerOpen: true)
        XCTAssertTrue(AppHealthMonitor.shouldReportPlaybackFailure(reason: "decode", context: context))
        XCTAssertTrue(AppHealthMonitor.shouldReportPlaybackFailure(reason: "network", context: context))
        XCTAssertFalse(AppHealthMonitor.shouldReportPlaybackFailure(reason: "cancelled", context: context))
        context.serverReachable = false
        XCTAssertFalse(AppHealthMonitor.shouldReportPlaybackFailure(reason: "network", context: context))
        XCTAssertFalse(AppHealthMonitor.shouldReportPlaybackFailure(reason: "timeout", context: context))
        XCTAssertTrue(AppHealthMonitor.shouldReportPlaybackFailure(reason: "decode", context: context))
        context.serverReachable = true
        context.deviceOnline = false
        XCTAssertFalse(AppHealthMonitor.shouldReportPlaybackFailure(reason: "network", context: context))
    }

    func testMetricKitCrashMergesIntoTheSameProcessReport() throws {
        let store = makeStore(reports: 10, bytes: 1_000_000, age: 86_400)
        let crash = crashReport(signal: 11, foreground: true, playerOpen: true)
        store.add(crash)
        let incoming = MetricKitReportSummariser.report(from: try crashInput())
        XCTAssertFalse(store.merge(metricKitCrash: incoming, pid: 999))
        XCTAssertTrue(store.merge(metricKitCrash: incoming, pid: 321))
        let stored = store.reports()
        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(stored.first?.id, crash.id)
        XCTAssertNotNil(stored.first?.callStackTree)
        XCTAssertEqual(stored.first?.context?["player_open"], .bool(true))
        XCTAssertEqual(stored.first?.metricKitID, incoming.id)
        XCTAssertFalse(String(decoding: store.exportData(stored), as: UTF8.self).contains("metricKitID"))
        if !store.merge(metricKitCrash: incoming, pid: 321) {
            XCTAssertFalse(store.add(incoming))
        }
        XCTAssertEqual(store.reports().map(\.id), [crash.id])
        var later = try crashInput()
        later.payloadEnd = now.addingTimeInterval(0.5)
        let another = MetricKitReportSummariser.report(from: later)
        XCTAssertFalse(store.merge(metricKitCrash: another, pid: 321))
        XCTAssertTrue(store.add(another))
    }

    func testReplayOfAnEarlierBuildCrashMergedIntoAnExitMarker() throws {
        let input = try deepCrashInput(depth: 5)
        let crash = crashReport(signal: 11, foreground: true, playerOpen: true)
        let earlier = try earlierBuildReport(from: input)
        let payload = try AppHealthStore.decoder.decode(AppHealthReport.self, from: earlier.data)
        let merged = crash.merging(metricKit: payload)
        // Earlier builds only kept the exit marker's ID and recording time.
        let data = try AppHealthStore.encoder.encode(merged.withoutStoreMarkers)
        let stored = String(decoding: data, as: UTF8.self).replacingOccurrences(
            of: "\\[host:[0-9a-f]{12}\\]", with: "[host:0123456789ab]", options: .regularExpression)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(stored.utf8).write(to: folder.appendingPathComponent(crash.id + ".json"))

        let store = makeStore(reports: 10, bytes: 1_000_000, age: 86_400)
        func ingest(_ input: MetricKitDiagnosticInput, pid: Int) {
            let report = MetricKitReportSummariser.report(from: input)
            if !store.merge(metricKitCrash: report, pid: pid) { store.add(report) }
        }
        ingest(input, pid: 321)
        XCTAssertEqual(store.reports().map(\.id), [crash.id])
        XCTAssertEqual(store.reports().first?.context, crash.context)

        var different = input
        different.values["signal"] = .int(6)
        ingest(different, pid: 321)
        var missing = input
        missing.values["exception_type"] = nil
        ingest(missing, pid: 321)
        ingest(try deepCrashInput(depth: 6), pid: 321)
        ingest(input, pid: 999)
        XCTAssertEqual(store.reports().count, 5)
    }

    func testIssueIDMatchesTheSameProblemAcrossDevicesAndDays() {
        let first = crashReport(signal: 11, foreground: true, playerOpen: true)
        let second = AppHealthReport(
            kind: .crash, source: .exitMarker, recordedAt: Date(timeIntervalSince1970: 1_800_000_000),
            app: AppHealthAppInfo(version: "0.15.0", build: "50", os: "iOS 18.2.0", device: "iPhone17,1"),
            details: ["signal": .int(11), "foreground": .bool(true), "pid": .int(777)],
            context: ["phase": .string("browsing"), "player_open": .bool(true), "memory_warnings": .int(2)],
            fingerprintSeed: "other")
        XCTAssertEqual(first.issueID, second.issueID)
        XCTAssertTrue(first.issueID.hasPrefix("VD-"))
        XCTAssertEqual(first.issueID.count, 9)
        XCTAssertNotEqual(first.issueID, crashReport(signal: 11, foreground: true, playerOpen: false).issueID)
        XCTAssertNotEqual(first.issueID, crashReport(signal: 5, foreground: true, playerOpen: true).issueID)
    }

    func testHangDurationDoesNotSplitIssueIDs() {
        func hang(_ milliseconds: Int) -> AppHealthReport {
            AppHealthReport(
                kind: .hang, source: .watchdog, recordedAt: Date(), app: Self.app,
                details: ["duration_ms": .int(milliseconds)],
                context: ["phase": .string("browsing"), "player_open": .bool(true)],
                fingerprintSeed: String(milliseconds))
        }
        XCTAssertEqual(hang(1_200).issueID, hang(4_800).issueID)
    }

    // MARK: - Counting repeats, and issue IDs per request

    func testRepeatsWithinADayAreCountedOnOneReport() {
        let store = makeStore(reports: 10, bytes: 1_000_000, age: 604_800)
        XCTAssertTrue(store.add(settingsError(at: now - 3_600)))
        XCTAssertFalse(store.add(settingsError(at: now - 60)))
        XCTAssertFalse(store.add(settingsError(at: now)))
        let reports = store.reports()
        XCTAssertEqual(reports.count, 1)
        XCTAssertEqual(reports.first?.occurrenceCount, 3)
        XCTAssertEqual(reports.first?.recordedAt, now - 3_600)
        XCTAssertEqual(reports.first?.lastOccurredAt, now)
        XCTAssertEqual(AppHealthReportGroup.grouping(reports).first?.occurrenceCount, 3)
    }

    func testRepeatAfterSendingMarksTheReportUnsent() {
        AppHealthSendState.clear()
        defer { AppHealthSendState.clear() }
        let store = makeStore(reports: 10, bytes: 1_000_000, age: 604_800)
        XCTAssertTrue(store.add(settingsError(at: now - 3_600)))
        AppHealthSendState.markSent(store.reports())
        XCTAssertTrue(AppHealthSendState.unsent(in: store.reports()).isEmpty)
        XCTAssertFalse(store.add(settingsError(at: now)))
        XCTAssertEqual(AppHealthSendState.unsent(in: store.reports()).map(\.occurrenceCount), [2])
    }

    func testSameReportAddedTwiceIsNotCountedAsARepeat() {
        let store = makeStore(reports: 10, bytes: 1_000_000, age: 86_400)
        let report = settingsError(at: now)
        XCTAssertTrue(store.add(report))
        XCTAssertFalse(store.add(report))
        XCTAssertEqual(store.reports().map(\.occurrenceCount), [1])
    }

    func testRepeatAfterADayAddsANewReport() {
        let store = makeStore(reports: 10, bytes: 1_000_000, age: 604_800)
        XCTAssertTrue(store.add(settingsError(at: now - AppHealthStore.repeatWindow - 60)))
        XCTAssertTrue(store.add(settingsError(at: now)))
        XCTAssertEqual(store.reports().map(\.occurrenceCount), [1, 1])
    }

    func testDifferentRequestsGetDifferentIssueIDs() {
        let settings = settingsError(at: now)
        let push = settingsError(at: now, path: "/api/v2/devices/push/apple", method: "POST")
        XCTAssertNotEqual(settings.issueID, push.issueID)
        XCTAssertNotEqual(settings.groupKey, push.groupKey)
        XCTAssertEqual(settings.groupSummary, "Server rejected a settings change")
        XCTAssertEqual(push.groupSummary, "Server rejected a request")
        XCTAssertEqual(settings.technicalCode,
                       ["HTTP", "HTTP 422", "PUT /api/v2/settings/values/{id}"].joined(separator: Self.middleDot))
        let store = makeStore(reports: 10, bytes: 1_000_000, age: 86_400)
        XCTAssertTrue(store.add(settings))
        XCTAssertTrue(store.add(push))
    }

    func testSameRequestGetsTheSameIssueIDAcrossDevicesAndLaunches() {
        let first = settingsError(at: Date(timeIntervalSince1970: 1_790_000_000))
        let second = settingsError(
            at: Date(timeIntervalSince1970: 1_800_000_000),
            app: AppHealthAppInfo(version: "0.15.0", build: "60", os: "iOS 26.1", device: "iPad16,3"))
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertEqual(first.issueID, second.issueID)
        XCTAssertEqual(first.groupKey, second.groupKey)
    }

    func testDecodeFailuresKeepTheirTitle() {
        let report = AppHealthReport(
            kind: .appError, source: .app, recordedAt: Date(),
            app: AppHealthAppInfo(version: "0.14.3", build: "54", os: "iOS 26.0", device: "iPhone17,1"),
            details: ["tag": .string("Decode"), "path": .string("/api/v2/settings/values"), "outcome": .string("decode_failed")],
            fingerprintSeed: "decode")
        XCTAssertEqual(report.groupSummary, "Couldn't read a server response")
    }

    // MARK: - Rules owned by other areas

    func testPermanentSettingsRejectionsAreDropped() {
        let permanent: [Error] = [
            HTTPError.http(statusCode: 422, body: nil),
            HTTPError.http(statusCode: 400, body: nil),
            SettingsAPIError.invalidValue(message: "bad"),
        ]
        for error in permanent {
            XCTAssertTrue(UICustomizationPreferences.isPermanentRejection(error), "\(error)")
        }
        let temporary: [Error] = [
            HTTPError.http(statusCode: 401, body: nil),
            HTTPError.http(statusCode: 408, body: nil),
            HTTPError.http(statusCode: 409, body: nil),
            HTTPError.http(statusCode: 429, body: nil),
            SettingsAPIError.transport(description: "offline"),
            SettingsAPIError.serverUpgradeRequired,
        ]
        for error in temporary {
            XCTAssertFalse(UICustomizationPreferences.isPermanentRejection(error), "\(error)")
        }
    }

    func testNotificationDeepLinksOnlyFollowVividLinks() {
        let key = NotificationDeepLinkCoordinator.urlUserInfoKey
        XCTAssertEqual(NotificationDeepLinkCoordinator.deepLinkURL(from: [key: "vivid://downloads"]), URL(string: "vivid://downloads"))
        XCTAssertEqual(NotificationDeepLinkCoordinator.deepLinkURL(from: [key: " vivid://downloads\n"]), URL(string: "vivid://downloads"))
        XCTAssertNil(NotificationDeepLinkCoordinator.deepLinkURL(from: [key: "https://example.com/downloads"]))
        XCTAssertNil(NotificationDeepLinkCoordinator.deepLinkURL(from: [key: "silo://item/1"]))
        XCTAssertNil(NotificationDeepLinkCoordinator.deepLinkURL(from: [:]))
    }

    func testExitReportsCarryMemoryUseAndPlaybackLength() {
        var context = AppHealthContextSnapshot()
        context.phase = "browsing"
        context.playerOpen = true
        context.playerOpenedAt = now
        context.memoryWarnings = 2
        context.memoryMB = 1_480
        context.peakMemoryMB = 1_510
        context.memoryAvailableMB = 60
        context.memorySampledAt = now + 860
        let attributes = context.attributes
        XCTAssertEqual(attributes["memory_mb"], .int(1_480))
        XCTAssertEqual(attributes["peak_memory_mb"], .int(1_510))
        XCTAssertEqual(attributes["memory_available_mb"], .int(60))
        XCTAssertEqual(attributes["playing_min"], .int(14))
        context.playerOpen = false
        XCTAssertNil(context.attributes["playing_min"])
        XCTAssertNotNil(AppHealthMemory.footprintMB())
    }

    // MARK: - Downloads

    func testDownloadFailureKeepsOnlyTokensAndNumbers() throws {
        let plain = DownloadFailureReport(
            stage: .transfer, server: "emby", urlErrorCode: -3_003, error: "network", quality: "5mbps", batch: true, retries: 4)
        XCTAssertEqual(plain.details, [
            "stage": .string("transfer"), "server": .string("emby"), "url_error": .int(-3_003), "error": .string("network"),
            "quality": .string("5mbps"), "batch": .bool(true), "retries": .int(4),
        ])
        let report = downloadReport(plain, at: now)
        XCTAssertEqual(report.kind.rawValue, "download_failure")
        XCTAssertEqual(report.groupSummary, "Download stopped before it finished")
        XCTAssertEqual(report.technicalCode, ["transfer", "URLError -3003"].joined(separator: Self.middleDot))

        let refused = try XCTUnwrap(DownloadFailureReport(
            stage: .registration, error: HTTPError.http(statusCode: 500, body: "Secret Title S01E02"),
            server: "silo", quality: "Odd Value/../x", batch: false, retries: 0))
        XCTAssertEqual(refused.status, 500)
        XCTAssertEqual(refused.quality, "other")
        XCTAssertFalse(String(describing: refused.details).contains("Secret"))
        XCTAssertEqual(downloadReport(refused, at: Date()).technicalCode,
                       ["registration", "HTTP 500"].joined(separator: Self.middleDot))

        let unsupported = try XCTUnwrap(DownloadFailureReport(
            stage: .registration, error: EmbyError.unsupportedFeature, server: "emby", quality: "original", batch: false, retries: 0))
        XCTAssertEqual(unsupported.error, "unsupported_feature")
    }

    func testExpectedDownloadOutcomesAreNotFailures() {
        let expected: [Error] = [
            CancellationError(),
            URLError(.cancelled),
            HTTPError.requestIdentityChanged,
            DownloadError.registrationAlreadyInFlight,
            DownloadError.scopeChangedDuringRegistration,
            EmbyDownloads.BatchError.alreadyDownloaded,
            JellyfinDownloads.BatchError.noEpisodes,
        ]
        for error in expected {
            XCTAssertNil(DownloadFailureReport(
                stage: .registration, error: error, server: "emby", quality: nil, batch: true, retries: 0), "\(error)")
        }
    }

    func testDownloadNetworkFailuresOutsideTheAppAreSkipped() {
        func transfer(_ code: URLError.Code) -> DownloadFailureReport {
            DownloadFailureReport(
                stage: .transfer, server: "silo", urlErrorCode: code.rawValue, error: "network",
                quality: "original", batch: false, retries: 4)
        }
        let refused = DownloadFailureReport(
            stage: .transfer, server: "silo", status: 403, error: "http", quality: "original", batch: false, retries: 0)
        var context = AppHealthContextSnapshot()
        for code: URLError.Code in [.notConnectedToInternet, .cannotConnectToHost, .timedOut, .networkConnectionLost, .secureConnectionFailed] {
            XCTAssertFalse(AppHealthMonitor.shouldReportDownloadFailure(transfer(code), context: context), "\(code)")
        }
        XCTAssertTrue(AppHealthMonitor.shouldReportDownloadFailure(transfer(.badServerResponse), context: context))
        XCTAssertTrue(AppHealthMonitor.shouldReportDownloadFailure(transfer(.cannotWriteToFile), context: context))

        context.serverReachable = false
        XCTAssertFalse(AppHealthMonitor.shouldReportDownloadFailure(transfer(.badServerResponse), context: context))
        XCTAssertTrue(AppHealthMonitor.shouldReportDownloadFailure(refused, context: context))

        context.serverReachable = true
        context.deviceOnline = false
        XCTAssertFalse(AppHealthMonitor.shouldReportDownloadFailure(transfer(.badServerResponse), context: context))
        XCTAssertTrue(AppHealthMonitor.shouldReportDownloadFailure(refused, context: context))
    }

    func testOnlyLastingSubtitleFetchFailuresStopTheBackfill() {
        let retryable: [Error] = [
            URLError(.timedOut),
            HTTPError.requestIdentityChanged,
            EmbyError.signInRequired,
            JellyfinError.signInRequired,
            HTTPError.http(statusCode: 401, body: nil),
            HTTPError.http(statusCode: 429, body: nil),
            HTTPError.http(statusCode: 503, body: nil),
        ]
        for error in retryable {
            XCTAssertTrue(DownloadFailureReport.isRetryable(error), "\(error)")
        }
        let lasting: [Error] = [
            HTTPError.http(statusCode: 403, body: nil),
            HTTPError.http(statusCode: 404, body: nil),
            EmbyError.invalidURL,
            DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "")),
        ]
        for error in lasting {
            XCTAssertFalse(DownloadFailureReport.isRetryable(error), "\(error)")
        }
    }

    func testRepeatedDownloadFailuresAreCountedOnOneReport() {
        let store = makeStore(reports: 10, bytes: 1_000_000, age: 604_800)
        let failure = DownloadFailureReport(
            stage: .preparing, server: "jellyfin", status: 404, error: "http", quality: "original", batch: true, retries: 0)
        XCTAssertTrue(store.add(downloadReport(failure, at: now - 60)))
        XCTAssertFalse(store.add(downloadReport(failure, at: now)))
        XCTAssertEqual(store.reports().map(\.occurrenceCount), [2])
    }

    // MARK: - Sending

    /// Very large retry times still give whole minutes, rounded up, without
    /// overflowing, right up to the largest whole number.
    func testHugeRetryTimeGivesWholeMinutesWithoutOverflow() {
        func message(_ seconds: Int) -> String { DiagnosticsUploader.Failure.rateLimited(retryAfter: seconds).message }
        let earlierInMinute = message(9_223_372_036_854_775_748)
        let laterInMinute = message(9_223_372_036_854_775_749)
        let largest = message(Int.max)
        XCTAssertFalse(laterInMinute.isEmpty)
        XCTAssertFalse(largest.isEmpty)
        XCTAssertEqual(earlierInMinute, laterInMinute)
        XCTAssertNotEqual(laterInMinute, largest)
    }
}
