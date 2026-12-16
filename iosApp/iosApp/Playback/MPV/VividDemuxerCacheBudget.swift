// SPDX-License-Identifier: GPL-3.0-only
// Additional permission applies to Vivid's adapter only: LICENSE-APPLE-EXCEPTION.
import Foundation
import os

/// How much of the stream Lucid keeps in memory for one load: ahead of the
/// playhead (`demuxer-max-bytes`), to ride out a slow network, and behind it
/// (`demuxer-max-back-bytes`), so a skip back plays from memory instead of
/// opening a new request.
///
/// mpv lends the back buffer whatever the forward buffer isn't using, so
/// over a long play the packet cache grows to the sum of the two. That sum
/// is the budget's real memory ceiling, and the forward limit only decides
/// how it's split when the stream fills both. At high bitrates it always
/// does: an 80 Mbps remux needs about 9.5 MiB a second, so a 10 second skip
/// back needs about 100 MiB behind the playhead.
///
/// The split is chosen once, at load, from the device's memory and the
/// memory the process can still use. A memory warning during playback cuts
/// the back buffer to the floor (`memoryWarningOptions`) the next time mpv's
/// demuxer runs.
struct VividDemuxerCacheBudget: Equatable, Sendable {
    enum Platform: Sendable {
        case iOS, tvOS

        #if os(tvOS)
        static let current = Platform.tvOS
        #else
        static let current = Platform.iOS
        #endif
    }

    static let mebibyte = 1_048_576

    /// The smallest split, used when memory is short: the back buffer Vivid
    /// shipped with before, and a forward buffer that still rides out a few
    /// seconds of a stalled remux.
    static let floor = VividDemuxerCacheBudget(forwardBytes: 64 * mebibyte, backBytes: 16 * mebibyte)

    /// The packet cache may use at most this share of the memory the
    /// process has left at load. Decoders, the video output's pools and
    /// subtitles allocate after the measurement, so most of it stays free.
    static let availableMemoryDivisor = 3

    let forwardBytes: Int
    let backBytes: Int
    /// The memory the packet cache can grow to: forward and back together.
    var totalBytes: Int { forwardBytes + backBytes }

    /// The split for a device of this size, before the check against the
    /// memory the process has left. Apple TV HD and 3 GB iPhones and iPads
    /// keep the 272 MiB ceiling every device had before, split differently.
    static func target(platform: Platform, physicalMemory: UInt64) -> VividDemuxerCacheBudget {
        let mib = mebibyte
        // Devices report a little under their marketed size.
        switch (platform, physicalMemory) {
        case (.tvOS, ..<2_500_000_000):
            // Apple TV HD (2 GB) decodes up to 1080p: 80 MiB is 16 s at 40 Mbps.
            return VividDemuxerCacheBudget(forwardBytes: 192 * mib, backBytes: 80 * mib)
        case (.tvOS, ..<3_500_000_000):
            // Apple TV 4K, first and second generations (3 GB).
            return VividDemuxerCacheBudget(forwardBytes: 192 * mib, backBytes: 128 * mib)
        case (.tvOS, _):
            // Apple TV 4K, third generation (4 GB).
            return VividDemuxerCacheBudget(forwardBytes: 256 * mib, backBytes: 160 * mib)
        case (.iOS, ..<3_500_000_000):
            // iPhone XR, iPhone SE (2nd generation), iPad (7th to 9th generation).
            return VividDemuxerCacheBudget(forwardBytes: 192 * mib, backBytes: 80 * mib)
        case (.iOS, ..<5_000_000_000):
            return VividDemuxerCacheBudget(forwardBytes: 256 * mib, backBytes: 128 * mib)
        case (.iOS, ..<7_000_000_000):
            return VividDemuxerCacheBudget(forwardBytes: 256 * mib, backBytes: 192 * mib)
        case (.iOS, _):
            // 8 GB and more: 256 MiB is 27 s at 80 Mbps.
            return VividDemuxerCacheBudget(forwardBytes: 256 * mib, backBytes: 256 * mib)
        }
    }

    /// The device's target, shrunk in proportion when it's more than a third
    /// of `availableMemory`, the bytes `os_proc_available_memory` reports.
    /// Nil means unknown and leaves the target as it is. Neither side drops
    /// below `floor`; when one side is raised to it, the other gives up the
    /// difference, so the total stays within the allowance while the floor fits.
    static func make(platform: Platform, physicalMemory: UInt64, availableMemory: UInt64?) -> VividDemuxerCacheBudget {
        let target = target(platform: platform, physicalMemory: physicalMemory)
        guard let availableMemory else { return target }
        let allowed = availableMemory / UInt64(availableMemoryDivisor)
        guard UInt64(target.totalBytes) > allowed else { return target }
        let scale = Double(allowed) / Double(target.totalBytes)
        var forward = roundedToMebibytes(Double(target.forwardBytes) * scale)
        var back = roundedToMebibytes(Double(target.backBytes) * scale)
        // A side raised to its floor takes its extra from the other side, so
        // the total stays within the allowance whenever both floors fit.
        let room = Int(clamping: allowed)
        if forward < floor.forwardBytes {
            forward = floor.forwardBytes
            back = max(floor.backBytes, min(back, roundedToMebibytes(Double(room - forward))))
        } else if back < floor.backBytes {
            back = floor.backBytes
            forward = max(floor.forwardBytes, min(forward, roundedToMebibytes(Double(room - back))))
        }
        return VividDemuxerCacheBudget(forwardBytes: forward, backBytes: back)
    }

    /// The memory this process can still use, or nil in the Simulator,
    /// which has no memory limit and reports 0. On a device 0 means the
    /// process is already over its limit, so it counts as nothing left.
    static func availableMemory() -> UInt64? {
        #if targetEnvironment(simulator)
        return nil
        #else
        return UInt64(os_proc_available_memory())
        #endif
    }

    /// The budget for this device, given the memory it has left.
    static func current(availableMemory: UInt64?) -> VividDemuxerCacheBudget {
        make(platform: .current, physicalMemory: ProcessInfo.processInfo.physicalMemory,
             availableMemory: availableMemory)
    }

    /// The split chosen for one title, kept so a reload of the same title in
    /// the same playback session reuses it.
    struct Memo: Equatable, Sendable {
        /// The URL the split was chosen for. A stream URL names one version
        /// of one item on one server.
        let source: URL
        /// The device's target when it was chosen, standing for its memory class.
        let target: VividDemuxerCacheBudget
        let budget: VividDemuxerCacheBudget
        /// What `os_proc_available_memory` reported then, nil if unknown.
        let availableMemory: UInt64?
    }

    /// The split for a load of `source`. A reload of the title `previous` was
    /// chosen for, on a device of the same memory class, reuses its split:
    /// measuring again would count the previous load's cache, which may not
    /// be freed yet, and give the rest of the title a smaller back buffer.
    /// Anything else measures afresh. `availableMemory` is only called then.
    static func forLoad(source: URL, previous: Memo?, platform: Platform, physicalMemory: UInt64,
                        availableMemory: () -> UInt64?) -> (memo: Memo, reused: Bool) {
        let target = target(platform: platform, physicalMemory: physicalMemory)
        if let previous, previous.source == source, previous.target == target {
            return (previous, true)
        }
        let available = availableMemory()
        let budget = make(platform: platform, physicalMemory: physicalMemory, availableMemory: available)
        return (Memo(source: source, target: target, budget: budget, availableMemory: available), false)
    }

    /// Set during playback after a memory warning. mpv drops everything
    /// behind the playhead beyond the floor's back buffer and stops lending
    /// it unused forward space. The forward buffer is left alone, so playback
    /// doesn't stall.
    ///
    /// mpv applies demuxer options only when its demuxer thread next runs,
    /// and nothing wakes it for an option change. While playing it runs on
    /// the next packet read, so the cut is immediate. While paused, or once
    /// the whole file has been read, it waits until playback resumes or the
    /// next seek. Without lending, the back buffer stays at 16 MiB even where
    /// unused read-ahead used to extend it, until the next load.
    static let memoryWarningOptions: [(name: String, value: String)] = [
        ("demuxer-donate-buffer", "no"),
        ("demuxer-max-back-bytes", String(floor.backBytes)),
    ]

    private static func roundedToMebibytes(_ bytes: Double) -> Int {
        Int(bytes / Double(mebibyte)) * mebibyte
    }
}
