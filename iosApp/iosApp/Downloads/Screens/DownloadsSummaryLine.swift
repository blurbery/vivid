#if os(iOS)
import Foundation

extension DownloadScreens {
    /// The line under the storage figure on the Downloads page, such as
    /// "12 ready · 9 hr 40 min to watch · 1 failed". Nil with nothing ready
    /// and nothing failed, so the page then shows no line.
    ///
    /// The time is left out when it isn't known, and "all watched" stands in
    /// for it once every ready download has been finished. Downloads still in
    /// progress stay on the header's own line below this one.
    ///
    /// Spaces inside a part don't break, so with larger text the line wraps
    /// between parts rather than through one.
    static func summaryLine(_ summary: DownloadEngine.ReadySummary) -> String? {
        var parts: [String] = []
        if summary.ready > 0 {
            parts.append(String(
                localized: "\(summary.ready) ready",
                comment: "Lowercase count of downloads that can be played offline, in the Downloads summary, e.g. 12 ready"
            ))
            if summary.unwatched == 0 {
                parts.append(String(localized: "all watched"))
            } else if let minutes = summary.minutesToWatch {
                if minutes < 60 {
                    parts.append(String(
                        localized: "\(minutes) min to watch",
                        comment: "Lowercase time left to watch among the downloads on the device, e.g. 40 min to watch"
                    ))
                } else {
                    parts.append(String(
                        localized: "\(minutes / 60) hr \(minutes % 60) min to watch",
                        comment: "Lowercase time left to watch among the downloads on the device, e.g. 9 hr 40 min to watch"
                    ))
                }
            }
        }
        if summary.failed > 0 {
            parts.append(String(
                localized: "\(summary.failed) failed",
                comment: "Lowercase count of downloads that failed, in the Downloads summary, e.g. 1 failed"
            ))
        }
        guard !parts.isEmpty else { return nil }
        return parts.map { $0.replacingOccurrences(of: " ", with: "\u{00A0}") }.joined(separator: DownloadEngine.dot)
    }
}
#endif
