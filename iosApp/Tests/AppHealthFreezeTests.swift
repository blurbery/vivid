import Darwin
import os
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Where the main thread was during a freeze: reading its stack while it
/// runs, what is kept of it, and that keeping it changes nothing about how
/// reports are identified, counted and merged.
final class AppHealthFreezeTests: XCTestCase {
    private typealias Raw = MainThreadStackSampler.RawSample
    private typealias Builder = AppHealthFreezeBuilder

    private static let now = Date(timeIntervalSince1970: 1_790_000_000)
    private static let app = AppHealthAppInfo(version: "1.1", build: "55", os: "tvOS 27.4.0", device: "AppleTV14,1")
    private static let vivid = Builder.Image(
        name: "Vivid", uuid: "1B2C3D4E-5F60-4718-9A0B-C1D2E3F40516", base: 0x1_0000_0000, isInApp: true)
    private static let system = Builder.Image(
        name: "SwiftUICore", uuid: "2B2C3D4E-5F60-4718-9A0B-C1D2E3F40517", base: 0x1_8000_0000, isInApp: false)

    private var folder: URL!

    override func setUp() {
        super.setUp()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppHealthFreezeTests-" + UUID().uuidString, isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
        super.tearDown()
    }

    // MARK: - Fixtures

    private static func locate(_ address: UInt) -> Builder.Image? {
        if address >= system.base { return system }
        return address >= vivid.base ? vivid : nil
    }

    private func raw(_ addresses: [UInt], lr: UInt = 0, afterMs: Int = 500, cutShort: Bool = false) -> Raw {
        Raw(takenAt: 0, stalledMs: afterMs, linkRegister: lr, addresses: addresses, isCutShort: cutShort)
    }

    /// Stuck in one place in Vivid's code, under some of SwiftUI.
    private func freeze(at place: UInt, system depth: UInt = 1, build: String = "55") throws -> AppHealthFreeze {
        try XCTUnwrap(Builder.freeze(
            from: [raw([Self.system.base + depth, Self.vivid.base + place, Self.system.base + 9, Self.vivid.base + 7])],
            recordedAt: Self.now, durationMs: 1_499, build: build, locate: Self.locate))
    }

    private func hang(_ freeze: AppHealthFreeze?, at date: Date = now) -> AppHealthReport {
        AppHealthReport(
            kind: .hang, source: .watchdog, recordedAt: date, app: Self.app,
            details: ["duration_ms": .int(1_499)],
            context: ["phase": .string("browsing"), "player_open": .bool(false)],
            freezes: freeze.map { [$0] },
            fingerprintSeed: "\(date.timeIntervalSince1970)")
    }

    private func makeStore() -> AppHealthStore {
        AppHealthStore(
            directory: folder, limits: .init(maxReports: 20, maxBytes: 1_048_576, maxAge: 604_800),
            now: { AppHealthFreezeTests.now })
    }

    private func marker(freeze: AppHealthFreeze?) -> AppHealthExitMarker {
        AppHealthExitMarker(
            build: "55", bootTime: 1_000, armedAt: Self.now, debuggerAttached: false, pid: 321,
            context: AppHealthContextSnapshot(), hangInProgressMs: 2_100, freeze: freeze)
    }

    // MARK: - Reading the stack

    func testAFrozenMainThreadIsFoundInTheFunctionBlockingIt() throws {
        let target = try XCTUnwrap(MainThreadStackSampler.Target.main())
        let taken = DispatchSemaphore(value: 0)
        let result = OSAllocatedUnfairLock(initialState: [Raw]())
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) {
            let sampler = MainThreadStackSampler()
            sampler.sample(target, takenAt: 1, stalledMs: 100)
            sampler.sample(target, takenAt: 2, stalledMs: 200)
            let samples = sampler.samples()
            result.withLock { $0 = samples }
            taken.signal()
        }
        freezeTheMainThreadHere(until: taken)

        let samples = result.withLock { $0 }
        XCTAssertEqual(samples.count, 2)
        let names = try XCTUnwrap(samples.first).addresses.compactMap(symbol)
        XCTAssertTrue(names.contains { $0.contains("freezeTheMainThreadHere") }, "\(names)")
        XCTAssertTrue(names.contains { $0.hasPrefix("UIApplicationMain") }, "reaches the outer end: \(names)")

        let freeze = try XCTUnwrap(Builder.freeze(from: samples, recordedAt: Self.now, durationMs: 400, build: "55"))
        XCTAssertEqual(freeze.samples.map(\.count), [2], "two looks at one place are one sample")
        XCTAssertFalse(freeze.images.isEmpty)
        let place = try XCTUnwrap(samples.first?.addresses.first { symbol(at: $0)?.contains("freezeTheMainThreadHere") == true })
        XCTAssertEqual(Builder.loadedImage(containing: place)?.isInApp, true)
        XCTAssertEqual(Builder.loadedImage(containing: try XCTUnwrap(samples.first?.addresses.first))?.isInApp, false)
        for (name, uuid) in freeze.images { XCTAssertNotNil(UUID(uuidString: uuid), "\(name) \(uuid)") }
    }

    func testTheMainThreadIsOnlyFoundFromItself() {
        let found = expectation(description: "asked elsewhere")
        DispatchQueue.global().async {
            XCTAssertNil(MainThreadStackSampler.Target.main())
            found.fulfill()
        }
        wait(for: [found], timeout: 5)
    }

    func testADamagedStackEndsTheWalk() {
        let words = 4_096
        let memory = UnsafeMutablePointer<UInt>.allocate(capacity: words)
        memory.initialize(repeating: 0, count: words)
        defer { memory.deallocate() }
        let bottom = UInt(bitPattern: memory)
        let top = bottom + UInt(words * 8)
        func address(_ word: Int) -> UInt { bottom + UInt(word * 8) }
        func frames(from fp: UInt, top end: UInt? = nil) -> [UInt] {
            let sampler = MainThreadStackSampler()
            sampler.record(
                .init(pc: 1, lr: 0, fp: fp),
                target: .init(port: 0, stackBottom: bottom, stackTop: end ?? top), takenAt: 0, stalledMs: 0)
            return sampler.samples().first?.addresses ?? []
        }
        func link(_ word: Int, to next: UInt, returning address: UInt) {
            memory[word] = next
            memory[word + 1] = address
        }
        // The second record is past the first 16 KB read. Both carry the bits
        // pointer signing and Swift's async frames use.
        let high = UInt(0xF0) << 56
        link(0, to: address(3_000) | high, returning: 0x1_0000_0010 | high)
        link(3_000, to: 0, returning: 0x1_0000_0020)
        XCTAssertEqual(frames(from: address(0)), [1, 0x1_0000_0010, 0x1_0000_0020])
        // Pointing at itself, backwards, off alignment and outside the stack.
        for next in [address(0), address(3_000) + 1, bottom - 64, top, top - 8, UInt(8), UInt.max] {
            link(0, to: next, returning: 0x10)
            XCTAssertEqual(frames(from: address(0)), [1, 0x10], "\(next)")
        }
        link(3_000, to: address(0), returning: 0x20)
        XCTAssertEqual(frames(from: address(3_000)), [1, 0x20])
        for start in [0, 1, address(1) + 1, bottom - 16, top - 8, top, UInt.max] {
            XCTAssertEqual(frames(from: start), [1], "\(start)")
        }

        // Memory that can't be read is an error from the kernel, not a crash.
        var page: vm_address_t = 0
        XCTAssertEqual(vm_allocate(mach_task_self_, &page, vm_size_t(getpagesize()), VM_FLAGS_ANYWHERE), KERN_SUCCESS)
        XCTAssertEqual(vm_protect(mach_task_self_, page, vm_size_t(getpagesize()), 0, VM_PROT_NONE), KERN_SUCCESS)
        defer { vm_deallocate(mach_task_self_, page, vm_size_t(getpagesize())) }
        let sampler = MainThreadStackSampler()
        sampler.record(
            .init(pc: 1, lr: 0, fp: UInt(page)),
            target: .init(port: 0, stackBottom: UInt(page), stackTop: UInt(page) + UInt(getpagesize())),
            takenAt: 0, stalledMs: 0)
        XCTAssertEqual(sampler.samples().first?.addresses, [1])

        // Deeper than is kept.
        for index in 0..<(words / 2 - 1) { link(index * 2, to: address(index * 2 + 2), returning: 0x30) }
        let deep = MainThreadStackSampler()
        deep.record(
            .init(pc: 1, lr: 0, fp: bottom),
            target: .init(port: 0, stackBottom: bottom, stackTop: top), takenAt: 0, stalledMs: 0)
        XCTAssertEqual(deep.samples().first?.addresses.count, MainThreadStackSampler.maxFrames)
        XCTAssertEqual(deep.samples().first?.isCutShort, true)
    }

    func testAThreadThatIsGoneGivesNoSample() {
        let sampler = MainThreadStackSampler()
        XCTAssertFalse(sampler.sample(
            .init(port: 0, stackBottom: 0x1000, stackTop: 0x2000), takenAt: 0, stalledMs: 0))
        XCTAssertTrue(sampler.samples().isEmpty)
    }

    // MARK: - What is kept

    func testFramesKeepOffsetsAndImagesAndNoAddresses() throws {
        let vivid = Self.vivid.base, system = Self.system.base
        let freeze = try XCTUnwrap(Builder.freeze(
            from: [
                raw([system + 0x10, system + 0x20, 0x99, vivid + 0x1a2b], lr: system + 0x18, afterMs: 500),
                raw([system + 0x10, system + 0x20, 0x99, vivid + 0x1a2b], lr: system + 0x18, afterMs: 1_000),
                raw([vivid + 0x30], lr: 0x77, afterMs: 1_500, cutShort: true),
            ],
            recordedAt: Self.now, durationMs: 1_600, build: "55", locate: Self.locate))
        XCTAssertEqual(freeze.samples, [
            .init(afterMs: 500, count: 2, frames: ["SwiftUICore +0x10 +0x20", "(unknown)", "Vivid +0x1a2b"],
                  linkRegister: "SwiftUICore +0x18"),
            .init(afterMs: 1_500, count: 1, frames: ["Vivid +0x30", "(more frames not read)"], linkRegister: nil),
        ])
        XCTAssertEqual(freeze.images, ["Vivid": Self.vivid.uuid, "SwiftUICore": Self.system.uuid])
        XCTAssertNil(Builder.freeze(from: [], recordedAt: Self.now, durationMs: 1, build: "55"))
    }

    func testTwoImagesWithOneNameStayApart() throws {
        let other = Builder.Image(name: "Vivid", uuid: "3B2C3D4E-5F60-4718-9A0B-C1D2E3F40518", base: 0x1_8000_0000, isInApp: true)
        let freeze = try XCTUnwrap(Builder.freeze(
            from: [raw([Self.vivid.base + 1, other.base + 2])], recordedAt: Self.now, durationMs: 1, build: "55",
            locate: { $0 >= other.base ? other : Self.vivid }))
        XCTAssertEqual(freeze.samples.first?.frames, ["Vivid +0x1", "Vivid (2) +0x2"])
        XCTAssertEqual(freeze.images, ["Vivid": Self.vivid.uuid, "Vivid (2)": other.uuid])
    }

    func testTheSameSystemCallFromAnotherLineIsAnotherPlace() throws {
        func signature(lr: UInt, pc: UInt = Self.system.base + 1) throws -> String {
            try XCTUnwrap(Builder.freeze(
                from: [raw([pc, Self.vivid.base + 5, Self.system.base + 9, Self.vivid.base + 7], lr: lr)],
                recordedAt: Self.now, durationMs: 1, build: "55", locate: Self.locate)).signature
        }
        let vivid = Self.vivid.base
        XCTAssertNotEqual(try signature(lr: vivid + 0x10), try signature(lr: vivid + 0x20))
        XCTAssertEqual(try signature(lr: vivid + 0x10), try signature(lr: vivid + 0x10))
        // Inside another library, or with Vivid's own code running, it says
        // nothing about where Vivid is.
        XCTAssertEqual(try signature(lr: Self.system.base + 2), try signature(lr: Self.system.base + 3))
        XCTAssertEqual(try signature(lr: vivid + 0x10, pc: vivid + 1), try signature(lr: vivid + 0x20, pc: vivid + 1))
    }

    func testADeepStackKeepsBothEndsAndVividsOwnFrames() throws {
        var addresses: [UInt] = (0..<1_024).map { (index: Int) -> UInt in Self.system.base + UInt(index) }
        addresses[500] = Self.vivid.base + 0xabc
        let freeze = try XCTUnwrap(Builder.freeze(
            from: [raw(addresses)], recordedAt: Self.now, durationMs: 1, build: "55", locate: Self.locate))
        let frames = try XCTUnwrap(freeze.samples.first).frames
        XCTAssertTrue(try XCTUnwrap(frames.first).hasPrefix("SwiftUICore +0x0 +0x1 "))
        XCTAssertTrue(try XCTUnwrap(frames.last).hasSuffix("+0x3ff"))
        XCTAssertTrue(frames.contains("Vivid +0xabc"))
        XCTAssertEqual(frames.filter { $0.hasSuffix("frames left out)") }, ["(420 frames left out)", "(483 frames left out)"])
    }

    func testAFullReportStaysWellInsideTheStoreAndTheRelay() throws {
        // Every frame kept and none sharing a line, with names of the usual
        // length.
        func full(_ seed: UInt) throws -> AppHealthFreeze {
            // Spelled out: one long expression is too slow to type-check in
            // the Xcode that CI uses.
            var samples: [Raw] = []
            for sample in 0..<MainThreadStackSampler.maxSamples {
                var addresses: [UInt] = []
                for frame in 0..<MainThreadStackSampler.maxFrames {
                    let base: UInt = frame.isMultiple(of: 2) ? Self.vivid.base : Self.system.base
                    let offset: UInt = 0x100_0000 + seed + UInt(sample * 5_000 + frame)
                    addresses.append(base + offset)
                }
                samples.append(raw(addresses))
            }
            return try XCTUnwrap(Builder.freeze(
                from: samples, recordedAt: Self.now, durationMs: 1, build: "55", locate: Self.locate))
        }
        var report = hang(try full(0))
        for seed in 1...5 { report = report.repeated(by: hang(try full(UInt(seed) * 0x10_0000))) }
        XCTAssertEqual(report.freezes?.count, Builder.maxFreezes)
        let size = try AppHealthStore.encoder.encode(report).count
        print("FREEZE SIZE full report bytes=\(size)")
        XCTAssertLessThan(size, 1_048_576 / 10)
        // Settings on Apple TV refuse much larger values than this.
        XCTAssertLessThan(try JSONEncoder().encode(marker(freeze: try full(0))).count, 64 * 1_024)
    }

    // MARK: - Reports are identified, counted and merged as before

    func testAStackDoesNotChangeAReportsIdentity() throws {
        let plain = hang(nil), first = hang(try freeze(at: 1)), second = hang(try freeze(at: 2))
        for report in [first, second] {
            XCTAssertEqual(report.id, plain.id)
            XCTAssertEqual(report.issueID, plain.issueID)
            XCTAssertEqual(report.groupKey, plain.groupKey)
            XCTAssertNil(report.callStackTree)
        }
        XCTAssertEqual(plain.issueID, "VD-CAF7B8", "the ID testers have already quoted for this freeze")
    }

    func testRepeatsKeepAFewDifferentFreezes() throws {
        let store = makeStore()
        XCTAssertTrue(store.add(hang(nil, at: Self.now - 600)), "from an earlier build, without a stack")
        // The same place in Vivid under a different part of SwiftUI.
        XCTAssertFalse(store.add(hang(try freeze(at: 1), at: Self.now - 500)))
        XCTAssertFalse(store.add(hang(try freeze(at: 1, system: 2), at: Self.now - 400)))
        XCTAssertFalse(store.add(hang(try freeze(at: 1, build: "56"), at: Self.now - 300)))
        XCTAssertFalse(store.add(hang(nil, at: Self.now - 250)))
        XCTAssertFalse(store.add(hang(try freeze(at: 2), at: Self.now - 200)))
        XCTAssertFalse(store.add(hang(try freeze(at: 3), at: Self.now - 100)))
        let report = try XCTUnwrap(store.reports().first)
        XCTAssertEqual(store.reports().count, 1)
        XCTAssertEqual(report.occurrenceCount, 7)
        XCTAssertEqual(report.recordedAt, Self.now - 600)
        XCTAssertEqual(report.lastOccurredAt, Self.now - 100)
        XCTAssertEqual(report.freezes, [
            try freeze(at: 1), try freeze(at: 1, build: "56"), try freeze(at: 2),
        ])
        XCTAssertTrue(String(decoding: store.exportData([report]), as: UTF8.self).contains("Vivid +0x2"))
    }

    func testAStackAddedByARepeatStaysInsideTheSizeLimit() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let plain = hang(nil, at: Self.now - 600)
        let used = try AppHealthStore.encoder.encode(plain).count
        let limit = used + 200
        let store = AppHealthStore(
            directory: folder, limits: .init(maxReports: 20, maxBytes: limit, maxAge: 604_800),
            now: { AppHealthFreezeTests.now })
        XCTAssertTrue(store.add(plain))
        XCTAssertFalse(store.add(hang(try freeze(at: 1))))
        // Read straight from disk: `reports()` would apply the limit itself.
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let bytes = try files.reduce(0) { total, file in total + (try Data(contentsOf: file).count) }
        XCTAssertLessThanOrEqual(bytes, limit)
    }

    func testReportsAndMarkersFromEarlierBuildsStillLoad() throws {
        func withoutFreeze(_ data: Data, key: String) throws -> Data {
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertNotNil(object.removeValue(forKey: key))
            return try JSONSerialization.data(withJSONObject: object)
        }
        let report = try withoutFreeze(try AppHealthStore.encoder.encode(hang(try freeze(at: 1))), key: "freezes")
        XCTAssertEqual(try AppHealthStore.decoder.decode(AppHealthReport.self, from: report), hang(nil))

        let current = marker(freeze: try freeze(at: 1))
        let data = try JSONEncoder().encode(current)
        XCTAssertEqual(try JSONDecoder().decode(AppHealthExitMarker.self, from: data), current)
        XCTAssertEqual(
            try JSONDecoder().decode(AppHealthExitMarker.self, from: try withoutFreeze(data, key: "freeze")),
            marker(freeze: nil))
    }

    func testAnExitDuringAFreezeSaysWhereItWasAndStillTakesTheMetricKitCrash() throws {
        let freeze = try freeze(at: 1)
        let exit = marker(freeze: freeze).report(detectedAt: Self.now, app: Self.app)
        XCTAssertEqual(exit.freezes, [freeze])
        XCTAssertEqual(exit.id, marker(freeze: nil).report(detectedAt: Self.now, app: Self.app).id)
        XCTAssertEqual(exit.issueID, marker(freeze: nil).report(detectedAt: Self.now, app: Self.app).issueID)
        let crash = AppHealthExitMarker.crashReport(
            .init(signal: 6), marker: marker(freeze: freeze), detectedAt: Self.now, app: Self.app)
        XCTAssertEqual(crash.freezes, [freeze])

        let store = makeStore()
        store.add(exit)
        let incoming = AppHealthReport(
            kind: .crash, source: .metricKit, recordedAt: Self.now, app: Self.app, details: ["signal": .int(9)],
            callStackTree: .object(["callStacks": .array([])]), fingerprintSeed: "payload")
        XCTAssertTrue(store.merge(metricKitCrash: incoming, pid: 321))
        let merged = try XCTUnwrap(store.reports().first)
        XCTAssertEqual(merged.id, exit.id)
        XCTAssertEqual(merged.kind, .crash)
        XCTAssertNotNil(merged.callStackTree)
        XCTAssertEqual(merged.freezes, [freeze])
        XCTAssertEqual(merged.withoutStoreMarkers.freezes, [freeze])
    }
}

/// The watchdog and the sampler on the real clock. They need the system to run
/// low priority work on time, which it doesn't in a simulator's first minute on
/// a slow Mac. Classes run in order of name, so this one comes well after that.
final class MainThreadWatchdogTests: XCTestCase {
    private typealias Raw = MainThreadStackSampler.RawSample

    func testTheWatchdogSamplesLongFreezesAndIgnoresShortOnes() {
        let recovered = OSAllocatedUnfairLock(initialState: [(Int?, [Raw])]())
        let events = OSAllocatedUnfairLock(initialState: [String]())
        let ongoing = OSAllocatedUnfairLock(initialState: [Raw]())
        let watchdog = MainThreadWatchdog(
            onStall: { _ in events.withLock { $0.append("stall") } },
            onStallSampled: { samples in
                events.withLock { $0.append("sampled") }
                ongoing.withLock { $0 = samples }
            },
            onRecovered: { duration, samples in recovered.withLock { $0.append((duration, samples)) } })
        watchdog.start()
        defer { watchdog.stop() }
        func letTheMainThreadRun(_ seconds: TimeInterval) {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
        }
        letTheMainThreadRun(1)
        // Anything reported so far was the test host starting up.
        recovered.withLock { $0.removeAll() }
        events.withLock { $0.removeAll() }
        freezeTheMainThreadHere(for: 0.6)
        letTheMainThreadRun(0.3)
        XCTAssertTrue(recovered.withLock { $0.isEmpty }, "too short to report")
        XCTAssertTrue(events.withLock { $0.isEmpty })

        let longFreezeStart = DispatchTime.now().uptimeNanoseconds
        freezeTheMainThreadHere(for: 4)
        let deadline = Date(timeIntervalSinceNow: 10)
        while recovered.withLock({ $0.isEmpty }), Date() < deadline { letTheMainThreadRun(0.1) }
        let reported = recovered.withLock { $0 }
        XCTAssertEqual(reported.count, 1)
        XCTAssertGreaterThanOrEqual(reported.first?.0 ?? 0, 2_500)
        XCTAssertEqual(reported.first?.1.count, MainThreadStackSampler.maxSamples)
        XCTAssertEqual(events.withLock { $0 }, ["stall", "sampled"], "the exit marker is written first")
        XCTAssertGreaterThanOrEqual(ongoing.withLock { $0.count }, 3)
        for sample in reported.first?.1 ?? [] {
            XCTAssertGreaterThan(sample.takenAt, longFreezeStart, "left over from the short freeze")
            XCTAssertTrue(sample.addresses.compactMap(symbol).contains { $0.contains("freezeTheMainThreadHere") })
        }
    }

    /// Sampling as fast as it can while the main thread allocates, builds
    /// views and runs its run loop. The app has to keep going throughout.
    @MainActor
    func testSamplingABusyMainThreadNeverStopsIt() throws {
        let target = try XCTUnwrap(MainThreadStackSampler.Target.main())
        let stop = OSAllocatedUnfairLock(initialState: false)
        let done = expectation(description: "finished")
        let outcome = OSAllocatedUnfairLock(initialState: (samples: 0, frames: 0, nanoseconds: UInt64(0), slowest: UInt64(0)))
        DispatchQueue.global(qos: .utility).async {
            let sampler = MainThreadStackSampler()
            while !stop.withLock({ $0 }) {
                sampler.reset()
                let start = DispatchTime.now().uptimeNanoseconds
                let worked = sampler.sample(target, takenAt: start, stalledMs: 0)
                let took = DispatchTime.now().uptimeNanoseconds - start
                let frames = sampler.samples().first?.addresses.count ?? 0
                if worked {
                    outcome.withLock {
                        $0.samples += 1
                        $0.frames += frames
                        $0.nanoseconds += took
                        $0.slowest = max($0.slowest, took)
                    }
                }
            }
            done.fulfill()
        }
        let end = Date(timeIntervalSinceNow: 5)
        var rounds = 0
        while Date() < end {
            autoreleasepool {
                var kept: [String: [Int]] = [:]
                for index in 0..<200 { kept["key \(index)", default: []].append(contentsOf: 0..<(index % 50)) }
                let view = UIView(frame: CGRect(x: 0, y: 0, width: 300, height: 300))
                for _ in 0..<20 {
                    let label = UILabel()
                    label.text = "Round \(rounds)"
                    label.sizeToFit()
                    view.addSubview(label)
                }
                view.layoutIfNeeded()
                RunLoop.main.run(until: Date())
                XCTAssertEqual(kept.count, 200)
            }
            rounds += 1
        }
        stop.withLock { $0 = true }
        wait(for: [done], timeout: 10)
        let result = outcome.withLock { $0 }
        XCTAssertGreaterThan(result.samples, 100)
        XCTAssertGreaterThan(rounds, 10)
        let average = Double(result.nanoseconds) / Double(max(result.samples, 1)) / 1_000
        print("FREEZE COST samples=\(result.samples) rounds=\(rounds) "
            + "averageFrames=\(result.frames / max(result.samples, 1)) "
            + "averageMicroseconds=\(average) slowestMicroseconds=\(Double(result.slowest) / 1_000)")
    }
}

// MARK: - Shared by both

@inline(never)
private func freezeTheMainThreadHere(for seconds: TimeInterval) {
    Thread.sleep(forTimeInterval: seconds)
    XCTAssertTrue(Thread.isMainThread)
}

/// The same until `done`, so what looks at it can't be too late.
@inline(never)
private func freezeTheMainThreadHere(until done: DispatchSemaphore) {
    XCTAssertEqual(done.wait(timeout: .now() + 10), .success)
    XCTAssertTrue(Thread.isMainThread)
}

private func symbol(at address: UInt) -> String? {
    var info = Dl_info()
    guard let pointer = UnsafeRawPointer(bitPattern: address), dladdr(pointer, &info) != 0 else { return nil }
    return info.dli_sname.map { String(cString: $0) }
}
