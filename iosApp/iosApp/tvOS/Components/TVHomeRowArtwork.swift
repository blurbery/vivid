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

/// Opt-in for local measurements. A dedicated hardware build can run
/// without a debugger. Ordinary Release builds ignore the launch arguments.
enum TVHomeRowTrial {
    #if DEBUG || VIVID_HOME_ROW_TRIAL
    private static let arguments = ProcessInfo.processInfo.arguments
    static let count: Int? = {
        if let index = arguments.firstIndex(of: "--home-trial-rows") {
            guard let value = arguments.dropFirst(index + 1).first,
                  let count = Int(value), [6, 8, 12, 16, 20].contains(count) else { return nil }
            return count
        }
        #if VIVID_HOME_ROW_TRIAL
        return 12
        #else
        return nil
        #endif
    }()
    static let includeHidden = arguments.contains("--home-trial-include-hidden")
    #else
    static let count: Int? = nil
    static let includeHidden = false
    #endif

    static func expand(_ visible: [ResolvedSection], candidates: [ResolvedSection], to count: Int) -> [ResolvedSection] {
        guard !visible.isEmpty, count > visible.count else { return visible }
        var rows = visible
        var ids = Set(rows.map(\.id))
        for row in candidates where rows.count < count && !row.items.isEmpty && ids.insert(row.id).inserted {
            rows.append(row)
        }
        // A small library can still exercise a long focus graph. Keep the
        // media IDs intact and give each rail independent focus memory.
        var serial = 0
        while rows.count < count {
            let source = visible[serial % visible.count]
            serial += 1
            let id = "vivid.trial.\(serial).\(source.id)"
            guard ids.insert(id).inserted else { continue }
            rows.append(ResolvedSection(
                id: id, sectionType: source.sectionType, title: source.title,
                featured: source.featured, itemLimit: source.itemLimit, totalCount: source.totalCount,
                isCustom: source.isCustom, customized: source.customized, items: source.items
            ))
        }
        return rows
    }
}


/// Only horizontal collections move in and out of the view hierarchy.
/// Their fixed row frames stay in the vertical scroll view.
final class TVHomeRailPool {
    static let standardLimit = 6
    private(set) var current = 0
    var rows: [ObjectIdentifier: @MainActor (Int) -> Void] = [:]

    @MainActor func move(to index: Int) {
        current = index
        updateVisibleRows()
    }

    // A hold can end before the viewport catches up with focus. Check the
    // final frames once at rest so passed rows leave the focus hierarchy.
    @MainActor func updateVisibleRows() {
        for update in rows.values { update(current) }
    }
}

final class TVHomeRowArtworkWindow {
    private var current = 0
    let pool = TVHomeRailPool()
    private var rowCount = TVHomeRowTrial.count ?? 6

    @MainActor func resize(to count: Int, focusedIndex: Int?) {
        guard count != rowCount || (focusedIndex != nil && focusedIndex != current) else { return }
        rowCount = count
        let target = focusedIndex ?? min(current, max(0, count - 1))
        pool.move(to: target)
        focus(index: target)
    }

    private var gates: [Int: TVHomeRowArtworkGate] = [:]
    private var settle: DispatchWorkItem?

    func register(_ gate: TVHomeRowArtworkGate, index: Int) {
        gates[index] = gate
        update(gate, index: index)
    }

    func unregister(_ gate: TVHomeRowArtworkGate, index: Int) {
        if gates[index] === gate { gates.removeValue(forKey: index) }
    }

    @MainActor func focus(index: Int) {
        guard current != index else { return }
        current = index
        if rowCount > TVHomeRailPool.standardLimit, pool.current != index { pool.move(to: index) }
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

    func releaseDistantArtwork() {
        stopPendingPreparation()
        for (index, gate) in gates where abs(index - current) > 1 && gate.enabled {
            gate.enabled = false
        }
    }

    deinit { settle?.cancel() }

    private func update(_ gate: TVHomeRowArtworkGate, index: Int) {
        if (current - 1 ... current + 2).contains(index) {
            if !gate.enabled { gate.enabled = true }
        } else if rowCount <= TVHomeRailPool.standardLimit, abs(index - current) > 4, gate.enabled {
            // The long feed already bounds its cell pools. Closing a slot's
            // shared gate at either end discards its decoded images.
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
                window.releaseDistantArtwork()
            }
    }
}

private struct TVHomeArtworkWarmupKey: Equatable {
    let rowID: String?
    let sections: [ResolvedSection]
    let presentation: CardPresentationPreference
    let scenePhase: ScenePhase
    let coversStills: Bool
}

/// Observe the focus owner here, without invalidating the enclosing scroll view.
struct TVHomeArtworkWarmupWorker: View {
    let sections: [ResolvedSection]
    let presentation: CardPresentationPreference
    let focus: TVHomeFocusOwnership
    let memory: TVHomeRowFocusMemory
    /// Home's Continue Watching and Next Up show series backgrounds; warm those.
    var seriesBackdrops = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var artworkWarmup = TVHomeArtworkWarmup()

    var body: some View {
        Color.clear.allowsHitTesting(false)
            .task(id: TVHomeArtworkWarmupKey(rowID: focus.rowID, sections: sections,
                presentation: presentation, scenePhase: scenePhase,
                coversStills: PlayerSettings.shared.hidesSpoilersOnHome
                    && PlayerSettings.shared.episodeSpoilerContent.hidesImages)) {
                // Cached Home starts warming immediately. Repeated row changes
                // defer request construction and reprioritisation until a pause.
                if focus.rowID != nil {
                    let delay = sections.count > TVHomeRailPool.standardLimit ? 350 : 120
                    do { try await Task.sleep(for: .milliseconds(delay)) }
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
        // Collections sits after the final media section. Returning upwards
        // needs that section, not the artwork at the top of Home.
        let current = focus.rowID == TVHomeDiscoveryFeed.collectionsOwner
            ? sections.count - 1 : sections.firstIndex { $0.id == focus.rowID } ?? 0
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
            let remembered = memory.items[section.id]
            let focusedIndex = remembered == TVHomeRowCard.seeAllID ? section.items.count
                : section.items.firstIndex { $0.contentId == remembered } ?? 0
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
                if HomeEpisodeSpoilers.coversArtwork(value, of: item) {
                    // The small softened copy its card shows, not the sharp still.
                    let covered = EpisodeSpoilerPolicy.coveredStillDecodeSize
                    return PosterImageCache.displayRequest(
                        url: url, pixelSize: CGSize(width: covered.width * PosterImageCache.displayScale,
                                                    height: covered.height * PosterImageCache.displayScale),
                        priority: .low, softening: EpisodeSpoilerPolicy.coveredStillSoftening
                    )
                }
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
