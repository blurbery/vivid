import Foundation

/// Which of a title's files the detail page shows, and so which one
/// playback starts with when nothing else is chosen.
enum DetailVersionSelection {
    /// The chosen file, else the one a part-watched title was last played
    /// on (`LeafItemUserData.resumeFileId`), else the best fit for the
    /// Settings quality. The higher bitrate wins a tie, then the earliest.
    static func displayVersion(versions: [FileVersion], selectedFileId: Int?, lastFileId: Int?, preferredQualityId: String? = nil) -> FileVersion? {
        if let selectedFileId, let chosen = versions.first(where: { $0.fileId == selectedFileId }) {
            return chosen
        }
        if let lastFileId, let last = versions.first(where: { $0.fileId == lastFileId }) {
            return last
        }
        let preferenceTier = qualityPreference(preferredQualityId).map { resolutionTier($0) }
        var best: FileVersion?
        var bestPoints = Int.min
        for version in versions {
            let points = score(version, preferenceTier: preferenceTier)
            let winsTie = points == bestPoints && (version.bitrate ?? 0) > (best?.bitrate ?? 0)
            if points > bestPoints || winsTie {
                best = version
                bestPoints = points
            }
        }
        return best
    }

    /// Settings qualities that cap the resolution, including the capped
    /// 1080p and 720p modes (`vivid-1080p`, `vivid-720p`). 4K keeps an 8K
    /// file out, as the player does. Original and Auto don't cap, and neither
    /// does anything unrecognised.
    private static let cappingQualities: Set<String> = [
        ApplePlaybackQuality.ultraHDId, PlaybackFallbackMode.ultraHD.rawValue,
        "1080p-high", "1080p-medium", "1080p", "1080p-8",
        "720p-high", "720p-medium", "720p", "480p", "328p",
        PlaybackFallbackMode.fullHD.rawValue, PlaybackFallbackMode.hd.rawValue,
    ]

    private static func qualityPreference(_ raw: String?) -> String? {
        let value = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value == "420p" { return "328p" }
        if value == "4k" || value == "uhd" { return ApplePlaybackQuality.ultraHDId }
        return cappingQualities.contains(value) ? value : nil
    }

    /// A `1440x1080` size is ranked by its height, so a 1080-line file stays
    /// in the 1080p tier; a label such as `1440p` keeps its own tier.
    static func resolutionTier(_ text: String?) -> Int {
        var value = (text ?? "").lowercased()
        let parts = value.split(separator: "x", omittingEmptySubsequences: false)
        if parts.count == 2, let height = parts.last, !height.isEmpty, height.allSatisfy(\.isNumber),
           parts[0].allSatisfy(\.isNumber) {
            value = String(height)
        }
        if value.contains("4320") || value.contains("8k") { return 6 }
        if value.contains("2160") || value.contains("4k") { return 5 }
        if value.contains("1440") { return 4 }
        if value.contains("1080") { return 3 }
        if value.contains("720") { return 2 }
        if value.contains("480") { return 1 }
        return 0
    }

    /// Ten points per resolution tier. With a quality cap, a file within it
    /// gains 100 and a file above it loses 100, below an unknown resolution.
    static func score(_ version: FileVersion, preferenceTier: Int?) -> Int {
        let tier = resolutionTier(version.resolution)
        var points = tier * 10
        if let preferenceTier {
            if tier > 0 && tier <= preferenceTier {
                points += 100
            } else if tier > preferenceTier {
                points -= 100
            }
        }
        return points
    }
}

/// Groups a title's files into editions (Theatrical, Director's Cut and so
/// on). Untagged files share the Standard edition.
enum PlaybackEditions {
    struct Edition: Identifiable, Hashable {
        /// The normalised grouping key.
        let id: String
        let label: String
        /// In server order.
        let versions: [FileVersion]
    }

    static func editions(from versions: [FileVersion]) -> [Edition] {
        var order: [String] = []
        var grouped: [String: [FileVersion]] = [:]
        for version in versions {
            let key = groupingKey(version)
            if grouped[key] == nil { order.append(key) }
            grouped[key, default: []].append(version)
        }
        return order.compactMap { key in
            guard let members = grouped[key], let first = members.first else { return nil }
            return Edition(id: key, label: displayLabel(for: first), versions: members)
        }
    }

    static func displayLabel(for version: FileVersion) -> String {
        for candidate in [version.editionRaw, version.edition] {
            let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmed.isEmpty { return trimmed }
        }
        return String(localized: "Standard")
    }

    /// The runtime in minutes a detail page shows: the shown file's own
    /// length when it's a named edition or the title's files run for
    /// different lengths (a Theatrical and an Extended cut), so the runtime
    /// follows the chosen version; otherwise the title's runtime.
    /// A title runtime of 0 (Emby and Jellyfin send that when they don't
    /// know it) counts as unknown.
    static func runtimeMinutes(version: FileVersion?, versions: [FileVersion], fallback: Int?) -> Int? {
        let fallback = fallback.flatMap { $0 > 0 ? $0 : nil }
        guard let seconds = version?.duration, let minutes = wholeMinutes(seconds) else { return fallback }
        // A length that can't be right says nothing about the cut.
        let lengths = versions.compactMap(\.duration).filter { wholeMinutes($0) != nil }
        let differ = (lengths.max() ?? 0) - (lengths.min() ?? 0) > cutToleranceSeconds
        let named = [version?.editionKey, version?.editionRaw, version?.edition].contains { value in
            !(value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard differ || named || fallback == nil else { return fallback }
        return minutes
    }

    /// A file's length in minutes, or nil for bad data: under a minute, not a
    /// number, or too large to be one.
    private static func wholeMinutes(_ seconds: Double) -> Int? {
        guard seconds.isFinite, seconds >= 60 else { return nil }
        return Int(exactly: (seconds / 60).rounded())
    }

    /// Files whose lengths differ by no more than this are the same cut.
    private static let cutToleranceSeconds: Double = 60

    /// The shown file's edition, for the hero's facts, when the title has
    /// more than one (Theatrical and Extended, say).
    static func shownLabel(versions: [FileVersion], current: FileVersion?) -> [String] {
        let all = editions(from: versions)
        guard all.count > 1 else { return [] }
        let shown = current.flatMap { file in all.first { $0.versions.contains { $0.fileId == file.fileId } } } ?? all.first
        return shown.map { [$0.label] } ?? []
    }

    /// The edition holding a file, if any.
    static func edition(owning fileId: Int?, in versions: [FileVersion]) -> Edition? {
        guard let fileId else { return nil }
        return editions(from: versions).first { edition in
            edition.versions.contains { $0.fileId == fileId }
        }
    }

    /// The ID of a version's cut, for a start or a queued title to keep.
    /// Nil when the title has only one.
    static func editionId(of version: FileVersion?, in versions: [FileVersion]) -> String? {
        guard editions(from: versions).count > 1 else { return nil }
        return edition(owning: version?.fileId, in: versions)?.id
    }

    /// The name of a file's cut, for a download or a queued title to show.
    /// Nil when the title has only one, or doesn't list the file.
    static func name(ofFile fileId: Int?, in versions: [FileVersion]) -> String? {
        guard editions(from: versions).count > 1 else { return nil }
        return edition(owning: fileId, in: versions)?.label
    }

    /// The ID of the edition a download's saved details name, or nil when
    /// they name none.
    static func savedEdition(key: String?, label: String?) -> String? {
        [key, label].lazy
            .map { ($0 ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .first { !$0.isEmpty }
    }

    /// The edition key, else the English edition label, so untagged files
    /// group under "standard" in every language.
    private static func groupingKey(_ version: FileVersion) -> String {
        let key = (version.editionKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return key.isEmpty ? version.editionDisplayLabel.lowercased() : key
    }
}
