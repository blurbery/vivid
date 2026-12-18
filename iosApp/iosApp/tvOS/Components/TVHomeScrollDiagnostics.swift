#if os(tvOS)
import SwiftUI
import UIKit

// Temporary local diagnostics. Inert unless explicitly enabled at launch.
// Records geometry and timing only, never titles, URLs or account information.
struct TVHomeDiagnosticRow: ViewModifier {
    let diagnostics: TVHomeScrollDiagnostics
    let index: Int

    @ViewBuilder func body(content: Content) -> some View {
        if diagnostics.enabled && !VividImageDiagnostics.shared.enabled {
            content.onGeometryChange(for: CGRect.self) {
                $0.frame(in: .named("vivid.home.diagnostics"))
            } action: { frame in
                diagnostics.row(index, frame: frame)
            }
            .onAppear { diagnostics.event("mount", index: index) }
            .onDisappear { diagnostics.event("unmount", index: index) }
        } else { content }
    }
}

struct TVHomeDiagnosticFeed: ViewModifier {
    let diagnostics: TVHomeScrollDiagnostics

    @ViewBuilder func body(content: Content) -> some View {
        if diagnostics.enabled {
            content.coordinateSpace(name: "vivid.home.diagnostics")
                .onScrollGeometryChange(for: TVHomeDiagnosticGeometry.self) { geometry in
                    TVHomeDiagnosticGeometry(offset: geometry.contentOffset,
                        content: geometry.contentSize, viewport: geometry.containerSize)
                } action: { _, geometry in
                    diagnostics.scroll(geometry)
                }
                .onScrollPhaseChange { _, phase in
                    diagnostics.event("phase.\(phase)")
                }
                .onAppear { diagnostics.arm() }
                .onDisappear { diagnostics.finish() }
        } else { content }
    }
}

struct TVHomeDiagnosticGeometry: Equatable {
    let offset: CGPoint
    let content: CGSize
    let viewport: CGSize
    var values: [Double] {
        [offset.x, offset.y, content.width, content.height, viewport.width, viewport.height]
    }
}

@MainActor
final class TVHomeScrollDiagnostics: NSObject {
    let enabled = ProcessInfo.processInfo.arguments.contains("--home-scroll-diagnostics")
    private let includesPinnedRows = ProcessInfo.processInfo.arguments.contains("--home-diagnostics-pinned")
    private struct Sample: Codable, Sendable {
        let time: Double
        let event: String
        let index: Int?
        let values: [Double]
    }
    private struct Capture: Codable, Sendable {
        let status: String
        let duration: Double
        let samples: [Sample]
    }
    private var samples: [Sample] = []
    private var geometry: TVHomeDiagnosticGeometry?
    private var rows: [Int: CGRect] = [:]
    private var mountedRails = 0

    func rail(_ index: Int?, mounted: Bool) {
        guard enabled, let index else { return }
        mountedRails += mounted ? 1 : -1
        event(mounted ? "rail.mount" : "rail.unmount", index: index, values: [Double(mountedRails)])
    }

    private var focusedRow = -1
    private var focusedCard = -1
    private var started: Double?
    private var previousFrame: Double?
    private var previousResources: (time: Double, cpu: Double)?
    private var displayLink: CADisplayLink?
    private var deadline: DispatchWorkItem?
    private var armed = false
    private var awaitingFirstRow = false
    private var outputURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("vivid-home-navigation-diagnostics.json")
    }

    func arm() {
        guard enabled, !armed else { return }
        armed = true
        let callback: CFNotificationCallback = { _, observer, name, _, _ in
            guard let observer else { return }
            let recorder = Unmanaged<TVHomeScrollDiagnostics>.fromOpaque(observer).takeUnretainedValue()
            let isStart = name?.rawValue as String? == "com.blurbery.vivid.home-diagnostics.start"
            Task { @MainActor [weak recorder] in
                if isStart { recorder?.start() } else { recorder?.finish() }
            }
        }
        for name in ["com.blurbery.vivid.home-diagnostics.start", "com.blurbery.vivid.home-diagnostics.stop"] {
            CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                Unmanaged.passUnretained(self).toOpaque(), callback, name as CFString,
                nil, .deliverImmediately)
        }
        write(Capture(status: "armed", duration: 0, samples: []))
        if ProcessInfo.processInfo.arguments.contains("--home-scroll-diagnostics-autostart") {
            if VividImageDiagnostics.shared.enabled {
                awaitingFirstRow = true
                write(Capture(status: "waitingForRowFocus", duration: 0, samples: []))
                if focusedRow >= 0 { awaitingFirstRow = false; start() }
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in self?.start() }
            }
        }
    }

    private func start() {
        guard started == nil else { return }
        samples.removeAll(keepingCapacity: true)
        samples.reserveCapacity(16000)
        started = CACurrentMediaTime()
        VividImageDiagnostics.shared.begin()
        previousFrame = nil
        previousResources = nil
        if let geometry { event("scroll", values: geometry.values) }
        for (index, frame) in rows { row(index, frame: frame) }
        event("focus", index: focusedRow, values: [Double(focusedCard)])
        resources()
        write(Capture(status: "recording", duration: 0, samples: samples))
        let link = CADisplayLink(target: self, selector: #selector(frame(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
        let stop = DispatchWorkItem { [weak self] in self?.finish() }
        deadline = stop
        let duration: Double = includesPinnedRows ? 180 : (VividImageDiagnostics.shared.enabled ? 90 : 60)
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: stop)
    }

    func scroll(_ geometry: TVHomeDiagnosticGeometry) {
        self.geometry = geometry
        event("scroll", values: geometry.values)
    }

    func row(_ index: Int, frame: CGRect) {
        rows[index] = frame
        event("row", index: index, values: [frame.minX, frame.minY, frame.width, frame.height])
    }

    func pinnedFocus(studios: Bool, card: Int?, count: Int) {
        guard includesPinnedRows, let card else { return }
        let row = studios ? -1 : 100
        focus(row: row, card: card)
        event("pinned.count", index: row, values: [Double(count)])
    }

    func focus(row: Int, card: Int) {
        guard enabled else { return }
        focusedRow = row
        focusedCard = card
        if awaitingFirstRow {
            awaitingFirstRow = false
            start()
            return
        }
        event("focus", index: row, values: [Double(card)])
    }

    func event(_ event: String, index: Int? = nil, values: [Double] = []) {
        guard enabled, let started else { return }
        samples.append(Sample(time: CACurrentMediaTime() - started,
            event: event, index: index, values: values))
    }

    @objc private func frame(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        if let previousFrame {
            event("frame", values: [now - previousFrame, link.targetTimestamp - link.timestamp])
        }
        previousFrame = now
        if now - (previousResources?.time ?? 0) >= 1 { resources() }
    }

    private func resources() {
        let now = CACurrentMediaTime()
        sampleImages()
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return }
        let cpu = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
        let percent = previousResources.map { (cpu - $0.cpu) / max(0.001, now - $0.time) * 100 } ?? 0
        previousResources = (now, cpu)
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        event("rail.count", values: [Double(mountedRails)])
        event("resources", values: [percent, result == KERN_SUCCESS ? Double(info.phys_footprint) : -1])
    }

    func finish() {
        guard let started else { return }
        let duration = CACurrentMediaTime() - started
        sampleImages()
        VividImageDiagnostics.shared.end()
        self.started = nil
        displayLink?.invalidate()
        displayLink = nil
        deadline?.cancel()
        deadline = nil
        write(Capture(status: "finished", duration: duration, samples: samples))
        samples.removeAll(keepingCapacity: true)
    }

    private func sampleImages() {
        guard VividImageDiagnostics.shared.enabled else { return }
        for (name, values) in VividImageDiagnostics.shared.drain() { event(name, values: values) }
        event("image.decode.operations", values: VividImagePipeline.shared.diagnosticDecodeOperations())
    }

    private func write(_ capture: Capture) {
        let url = outputURL
        Task.detached(priority: .utility) {
            guard let data = try? JSONEncoder().encode(capture) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    deinit {
        if armed {
            CFNotificationCenterRemoveEveryObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                Unmanaged.passUnretained(self).toOpaque())
        }
    }
}

#endif
