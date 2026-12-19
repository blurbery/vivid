// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import AVFoundation
import ObjectiveC
import UIKit
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// A core without libmpv that records what it was started with.
private final class WidRecordingCore: VividPlayerCore, @unchecked Sendable {
    var startsContext = true
    private(set) var wid: Int64?
    private(set) weak var layerAtStart: VividSampleBufferLayer?

    override func startContext(wid: Int64) -> Bool {
        self.wid = wid
        layerAtStart = sampleBufferDisplayLayer
        return startsContext
    }
}

/// Where watched objects were deallocated: true for the main thread.
private final class DeallocationLog: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Bool] = []

    var onMain: [Bool] {
        lock.lock(); defer { lock.unlock() }
        return recorded
    }

    func record(onMain: Bool) {
        lock.lock(); defer { lock.unlock() }
        recorded.append(onMain)
    }
}

/// Attached to an object, it goes with it, on the thread that released the
/// object last.
private final class DeallocationProbe {
    private let log: DeallocationLog

    init(log: DeallocationLog) {
        self.log = log
    }

    deinit {
        log.record(onMain: Thread.isMainThread)
    }
}

private nonisolated(unsafe) let deallocationProbeKey = UnsafeRawPointer(
    UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 1))

/// The layer whose address mpv holds as `wid` must outlive the surface until
/// mpv is destroyed (bridge 6.17.2 and 7.2, engine 2.4).
///
/// mpv keeps only the address, and creates a video output from it on its own
/// threads at file start and after every `vid=auto`, until
/// `mpv_terminate_destroy` returns. Closing the player while returning to the
/// foreground used to free the layer on main first, and the new output then
/// retained freed memory. These tests hold the event queue, which is where
/// the destroy step runs, to stand in for an mpv that is still alive.
@MainActor
final class VividPlayerLayerLifetimeTests: XCTestCase {
    private func makeHost() -> (window: UIWindow, host: UIView) {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 640, height: 360))
        let host = UIView(frame: window.bounds)
        host.backgroundColor = .black
        window.addSubview(host)
        window.isHidden = false
        addTeardownBlock { @MainActor in window.isHidden = true }
        return (window, host)
    }

    /// Lets main run what is queued, and Core Animation commit, so nothing
    /// transient still holds a layer.
    private func settleMain() async throws {
        for _ in 0..<3 {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
        try await Task.sleep(for: .milliseconds(100))
    }

    /// Runs after everything already on `queue`.
    private func drain(_ queue: DispatchQueue) async {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume() }
        }
    }

    /// Holds `queue` the way a running drain or `mpv_terminate_destroy`
    /// holds the event queue, until the returned semaphore is signalled.
    private func hold(_ queue: DispatchQueue) -> DispatchSemaphore {
        let release = DispatchSemaphore(value: 0)
        queue.async { release.wait() }
        // A test that throws before it signals must not leave the queue held.
        // A second signal after the test's own is harmless.
        addTeardownBlock { release.signal() }
        return release
    }

    /// Waits, up to `timeout`, for `condition` to hold, letting main run.
    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func watchDeallocation(of layer: CALayer) -> DeallocationLog {
        let log = DeallocationLog()
        objc_setAssociatedObject(layer, deallocationProbeKey, DeallocationProbe(log: log),
                                 .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return log
    }

    private func address(of layer: CALayer) -> Int64 {
        Int64(Int(bitPattern: Unmanaged.passUnretained(layer).toOpaque()))
    }

    func testDisposeKeepsTheWidLayerUntilTheEngineIsDestroyed() async throws {
        let (window, host) = makeHost()
        let core = WidRecordingCore()
        XCTAssertTrue(core.initialize(in: window, hostView: host))
        core.setVisible(true)
        // Declared, then set: `weak let` needs Swift 6.3 and CI builds with 6.2.
        weak var layer: VividSampleBufferLayer?
        layer = core.sampleBufferDisplayLayer
        var deallocations: DeallocationLog?
        try autoreleasepool {
            let created = try XCTUnwrap(core.sampleBufferDisplayLayer)
            XCTAssertEqual(core.wid, address(of: created))
            deallocations = watchDeallocation(of: created)
        }

        let engine = hold(core.eventQueue)
        let destroyed = expectation(description: "destroy step")
        core.dispose { destroyed.fulfill() }

        // The picture leaves the screen at once, as it always has.
        XCTAssertNil(core.sampleBufferDisplayLayer)
        XCTAssertTrue(host.subviews.isEmpty)
        try await settleMain()

        // mpv is still alive here, and a video output it creates now retains
        // whatever is at the `wid` address.
        XCTAssertNotNil(layer, "The layer at wid was freed while mpv could still create a video output from it")
        XCTAssertNil(layer?.superlayer)
        XCTAssertEqual(deallocations?.onMain, [])

        engine.signal()
        await fulfillment(of: [destroyed], timeout: 5)
        try await waitUntil { layer == nil }
        XCTAssertNil(layer, "The layer is let go once mpv is destroyed")
        XCTAssertEqual(deallocations?.onMain, [true], "The layer's last release is on main")
    }

    func testReleasingACoreWithoutDisposeKeepsTheWidLayerUntilTheEngineIsDestroyed() async throws {
        let (window, host) = makeHost()
        var core: WidRecordingCore? = WidRecordingCore()
        XCTAssertEqual(core?.initialize(in: window, hostView: host), true)
        core?.setVisible(true)
        weak var layer: VividSampleBufferLayer?
        layer = core?.sampleBufferDisplayLayer
        var deallocations: DeallocationLog?
        try autoreleasepool {
            deallocations = watchDeallocation(of: try XCTUnwrap(core?.sampleBufferDisplayLayer))
        }
        let eventQueue = try XCTUnwrap(core?.eventQueue)

        let engine = hold(eventQueue)
        weak var released: WidRecordingCore?
        released = core
        core = nil
        XCTAssertNil(released)
        XCTAssertTrue(host.subviews.isEmpty, "deinit disposed and removed the container")
        try await settleMain()
        XCTAssertNotNil(layer, "The layer at wid was freed while mpv could still create a video output from it")

        engine.signal()
        await drain(eventQueue)
        try await waitUntil { layer == nil }
        XCTAssertNil(layer, "The layer is let go once mpv is destroyed")
        XCTAssertEqual(deallocations?.onMain, [true], "The layer's last release is on main")
    }

    func testAFailedStartLetsTheLayerGoAtOnce() async throws {
        let (window, host) = makeHost()
        let core = WidRecordingCore()
        core.startsContext = false
        XCTAssertFalse(core.initialize(in: window, hostView: host))
        XCTAssertNotNil(core.wid)
        try await waitUntil { core.layerAtStart == nil }
        XCTAssertNil(core.layerAtStart, "No context was left that could use the address, so nothing holds the layer")

        let finished = expectation(description: "dispose completion")
        core.dispose { finished.fulfill() }
        await fulfillment(of: [finished], timeout: 5)
    }

    func testDisposeStillCallsItsCompletionOnceOnTheEventQueue() async throws {
        let (window, host) = makeHost()
        let core = WidRecordingCore()
        XCTAssertTrue(core.initialize(in: window, hostView: host))
        let key = DispatchSpecificKey<Bool>()
        core.eventQueue.setSpecific(key: key, value: true)
        let finished = expectation(description: "dispose completion")
        core.dispose {
            XCTAssertEqual(DispatchQueue.getSpecific(key: key), true)
            finished.fulfill()
        }
        await fulfillment(of: [finished], timeout: 5)

        let second = expectation(description: "second dispose completion")
        second.isInverted = true
        core.dispose { second.fulfill() }
        await fulfillment(of: [second], timeout: 0.3)
    }
}
