// SPDX-License-Identifier: GPL-3.0-only
// Additional permission applies to Vivid's adapter only: LICENSE-APPLE-EXCEPTION.
#if os(iOS) || os(tvOS)
import UIKit

// MARK: - The packet cache's memory

extension VividMPVPlayer {
    /// Traces the load's split with the memory it was chosen from. On a
    /// reload the previous load's cache may not be freed yet, so the split
    /// can come out smaller than the device's target.
    func recordCacheBudget(_ budget: VividDemuxerCacheBudget, availableMemory: UInt64?) {
        let mib = VividDemuxerCacheBudget.mebibyte
        trace?.event("mpv_cache_budget", fields: "forward_mib=\(budget.forwardBytes / mib) "
            + "back_mib=\(budget.backBytes / mib) "
            + "physical_mib=\(ProcessInfo.processInfo.physicalMemory / UInt64(mib)) "
            + "available_mib=\(availableMemory.map { String($0 / UInt64(mib)) } ?? "unknown")")
    }

    /// Until this load stops, a memory warning cuts its back buffer to the
    /// floor, once. mpv applies the cut when its demuxer next runs (see
    /// `VividDemuxerCacheBudget.memoryWarningOptions`).
    func startCacheMemoryWatch(token: UInt64) {
        stopCacheMemoryWatch()
        cacheMemoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.shedCacheAfterMemoryWarning(token: token) }
        }
    }

    func stopCacheMemoryWatch() {
        guard let observer = cacheMemoryWarningObserver else { return }
        NotificationCenter.default.removeObserver(observer)
        cacheMemoryWarningObserver = nil
    }

    func shedCacheAfterMemoryWarning(token: UInt64) {
        guard generation == token, let core else { return }
        stopCacheMemoryWatch()
        for option in VividDemuxerCacheBudget.memoryWarningOptions {
            core.setProperty(option.name, value: option.value)
        }
        trace?.event("mpv_cache_shed_requested", fields: "back_mib=\(VividDemuxerCacheBudget.floor.backBytes / VividDemuxerCacheBudget.mebibyte) "
            + "available_mib=\(AppHealthMemory.availableMB())")
    }
}
#endif
