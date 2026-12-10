#if os(tvOS)
import SwiftUI
import Observation
import UIKit

/// The collection carries this reference without observing its value. Only
/// hosted card leaves observe changes, so artwork gating cannot refresh a rail.
@Observable
final class TVHomeRowArtworkGate {
    var enabled = false {
        didSet {
            if oldValue != enabled {
                VividImageDiagnostics.shared.count(enabled ? "gate.enabled" : "gate.disabled")
            }
        }
    }
}

private struct TVHomeRowArtworkGateKey: EnvironmentKey {
    static var defaultValue: TVHomeRowArtworkGate? { nil }
}

extension EnvironmentValues {
    var tvHomeRowArtworkGate: TVHomeRowArtworkGate? {
        get { self[TVHomeRowArtworkGateKey.self] }
        set { self[TVHomeRowArtworkGateKey.self] = newValue }
    }
}

/// Non-observable bookkeeping: a focus event updates only gates whose state
/// changes. Nearby rows remain enabled across short Up/Down reversals.
final class TVHomeRowArtworkWindow {
    private var current = 0
    private var gates: [Int: TVHomeRowArtworkGate] = [:]
    private var settle: DispatchWorkItem?

    func register(_ gate: TVHomeRowArtworkGate, index: Int) {
        gates[index] = gate
        update(gate, index: index)
    }

    func unregister(_ gate: TVHomeRowArtworkGate, index: Int) {
        if gates[index] === gate { gates.removeValue(forKey: index) }
    }

    func focus(index: Int) {
        guard current != index else { return }
        current = index
        // Only the immediate destinations are enabled in the focus callback.
        for offset in -1...1 {
            if let gate = gates[index + offset], !gate.enabled { gate.enabled = true }
        }
        settle?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            for (index, gate) in gates { update(gate, index: index) }
            settle = nil
        }
        settle = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    func stopPendingPreparation() {
        settle?.cancel()
        settle = nil
    }

    deinit { settle?.cancel() }

    private func update(_ gate: TVHomeRowArtworkGate, index: Int) {
        if (current - 1 ... current + 2).contains(index) {
            if !gate.enabled { gate.enabled = true }
        } else if abs(index - current) > 4, gate.enabled {
            gate.enabled = false
        }
    }

}

struct TVHomeRowArtworkVisibility: ViewModifier {
    let index: Int
    let window: TVHomeRowArtworkWindow
    @State private var gate = TVHomeRowArtworkGate()

    func body(content: Content) -> some View {
        content
            .environment(\.tvHomeRowArtworkGate, gate)
            .onAppear { window.register(gate, index: index) }
            .onDisappear { window.unregister(gate, index: index) }
            .onChange(of: index) { oldIndex, newIndex in
                window.unregister(gate, index: oldIndex)
                window.register(gate, index: newIndex)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                window.stopPendingPreparation()
                gate.enabled = false
            }
    }
}

private struct TVHomeArtworkWarmupKey: Equatable {
    let sections: [ResolvedSection]
    let presentation: CardPresentationPreference
    let rowID: String?
    let scenePhase: ScenePhase
}

struct TVHomeArtworkWarmupModifier: ViewModifier {
    let sections: [ResolvedSection]
    let presentation: CardPresentationPreference
    let focus: TVHomeFocusOwnership
    let memory: TVHomeRowFocusMemory
    /// Home's Continue Watching and Next Up show series backgrounds; warm those.
    var seriesBackdrops = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var artworkWarmup = TVHomeArtworkWarmup()

    func body(content: Content) -> some View {
        content
            .task(id: TVHomeArtworkWarmupKey(sections: sections, presentation: presentation,
                rowID: focus.rowID, scenePhase: scenePhase)) {
                // Cached Home starts warming immediately. Repeated row changes
                // defer request construction and reprioritisation until a pause.
                if focus.rowID != nil {
                    do { try await Task.sleep(for: .milliseconds(120)) }
                    catch { return }
                }
                guard !Task.isCancelled else { return }
                artworkWarmup.update(homeArtworkRequests)
            }
            .onDisappear { artworkWarmup.stop() }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                artworkWarmup.stop()
            }
    }

    private var homeArtworkRequests: [VividImageRequest] {
        guard scenePhase == .active, !sections.isEmpty else { return [] }
        let current = sections.firstIndex { $0.id == focus.rowID } ?? 0
        let indices = [current] + Array((current + 1)..<min(sections.count, current + 4))
            + (current > 0 ? [current - 1] : [])
        let viewportWidth = max(1, UIScreen.main.bounds.width - VividTheme.safePadding * 2)
        var priorityCards: [VividImageRequest] = []
        var rows: [[VividImageRequest]] = []
        for index in indices {
            let section = sections[index]
            let wide = section.tvHomeUsesLandscapeArtwork
            let baseWidth = wide ? VividTheme.thumbnailCardWidth : VividTheme.Skyline.densePosterCardWidth
            let ratio = wide ? VividTheme.thumbnailCardHeight / VividTheme.thumbnailCardWidth
                : VividTheme.posterCardHeight / VividTheme.posterCardWidth
            // Use the same arithmetic as the card before rounding to pixel keys.
            let width = (baseWidth * presentation.posterSize.scale).rounded()
            let height = (width * ratio).rounded()
            let size = CGSize(width: width * PosterImageCache.displayScale,
                              height: height * PosterImageCache.displayScale)
            let visibleCount = max(1, Int(ceil((viewportWidth + 40) / (width + 40))))
            let focusedIndex = section.items.firstIndex { $0.contentId == memory.items[section.id] } ?? 0
            // Each collection keeps its horizontal offset when another row
            // takes focus. Warm that destination, including the full final
            // screenful, instead of decoding card 1 again for a row at card 20.
            let start = min(max(0, focusedIndex - 1), max(0, section.items.count - visibleCount))
            let end = min(section.items.count, start + visibleCount)
            let seriesArt = wide && seriesBackdrops && HomeSeriesBackdrops.applies(toSectionType: section.sectionType)
            let rowRequests: [VividImageRequest] = section.items[start..<end].compactMap { item in
                let value = seriesArt ? HomeSeriesBackdrops.shared.art(for: item).url
                    : wide ? (item.backdropUrl.flatMap { $0.isEmpty ? nil : $0 } ?? item.posterUrl) : item.posterUrl
                guard let value, let url = URL(string: value),
                      ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
                return PosterImageCache.displayRequest(url: url, pixelSize: size, priority: .low)
            }
            if index == current {
                priorityCards = Array(rowRequests.prefix(3))
            }
            rows.append(rowRequests)
        }
        // Keep the focused card's neighbours ready, then favour vertical
        // travel before filling the remainder of the current screenful.
        // Card memory is non-observable: horizontal moves do not requeue work.
        let upcomingCount = min(3, sections.count - current - 1)
        let upcoming = rows.dropFirst().prefix(upcomingCount).flatMap { $0 }
        let remaining = (rows.first ?? []) + rows.dropFirst(1 + upcomingCount).flatMap { $0 }
        var seen = Set<VividImageRequest>()
        let requests = (priorityCards + upcoming + remaining).filter { seen.insert($0).inserted }
        return requests
    }

}

@MainActor
private final class TVHomeArtworkWarmup {
    private let prefetcher = VividImagePrefetcher(
        pipeline: VividImagePipeline.shared, destination: .memoryCache,
        maxConcurrentRequestCount: 2
    )

    func update(_ requests: [VividImageRequest]) {
        guard !requests.isEmpty else { stop(); return }
        // Finish at most two active requests, then favour the newly focused row.
        PosterImageCache.setHomeBrowsingMemoryBudget(true)
        prefetcher.replacePendingPrefetching(with: requests.filter {
            VividImagePipeline.shared.cache[$0] == nil
        })
    }

    func stop() {
        prefetcher.stopPrefetching()
        PosterImageCache.setHomeBrowsingMemoryBudget(false)
    }
}

#endif
