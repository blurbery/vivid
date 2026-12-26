import Foundation

/// Offline Next Up: the downloaded episode that plays after the one playing
/// from the device. It follows streaming's order (the rest of the season,
/// then the next season that isn't specials) over the episodes on the device
/// only, so a gap (S01E01 and S01E03 with E02 not downloaded) offers the next
/// downloaded episode and names the one in between when that's certain.
/// Specials only follow specials, as when streaming. Another download with
/// the playing episode's own season and episode number (the same episode from
/// another library, say) never comes next. Nothing here asks the server.
enum OfflineNextUp {
    /// The episode playing, as its saved manifest describes it.
    struct Current: Equatable, Sendable {
        let leafId: String
        let seriesId: String
        let seasonNumber: Int
        let episodeNumber: Int
    }

    /// The first playable download after `current`, or nil when it's the last
    /// one on the device. `isPlayable` checks the files, so a download whose
    /// video or manifest has gone is passed over for the one after it.
    static func next(after current: Current, in records: [DownloadRecord],
                     isPlayable: (DownloadRecord) -> Bool) -> DownloadRecord? {
        let currentIsSpecial = current.seasonNumber <= 0
        let currentPosition = (current.seasonNumber, current.episodeNumber)
        let candidates: [(key: SortKey, record: DownloadRecord)] = records.compactMap { record in
            guard record.isPlayableOffline,
                  record.leafMediaItemId != current.leafId,
                  seriesKey(record) == current.seriesId,
                  let season = record.seasonNumber,
                  let episode = record.episodeNumber else { return nil }
            let key = SortKey(season: season, episode: episode, leafId: record.leafMediaItemId)
            let isSpecial = season <= 0
            // Only a later episode number follows: the id just keeps the sort stable.
            let isLater = currentPosition < (season, episode)
            if isSpecial {
                // Specials never follow a regular episode.
                guard currentIsSpecial, isLater else { return nil }
            } else if !currentIsSpecial {
                guard isLater else { return nil }
            }
            return (key, record)
        }
        // Several records of one episode: the first by id, so the choice is
        // stable.
        let ordered = candidates.sorted { lhs, rhs in
            lhs.key == rhs.key ? lhs.record.id < rhs.record.id : lhs.key < rhs.key
        }
        return ordered.first { isPlayable($0.record) }?.record
    }

    /// The first episode between `current` and `next` that isn't downloaded, or
    /// nil when that isn't certain: only a jump in number inside one regular
    /// season is. `lastNumber` is the last episode the playing file holds (see
    /// `OfflineManifest.lastEpisodeNumber`), so a double episode is no gap.
    static func missingEpisodeNumber(after current: Current, lastNumber: Int?, before next: DownloadRecord) -> Int? {
        guard let lastNumber, lastNumber >= current.episodeNumber, current.episodeNumber > 0,
              current.seasonNumber > 0, next.seasonNumber == current.seasonNumber,
              let nextNumber = next.episodeNumber, nextNumber > lastNumber, nextNumber - lastNumber > 1 else { return nil }
        return lastNumber + 1
    }

    /// Whether a playable download of the series that could belong to
    /// `current`'s season has no number (Emby and Jellyfin's read as 0). It
    /// could be the episode a gap would name. `isPlayable` checks the files, as
    /// for `next`, so one whose video or manifest has gone doesn't count.
    static func hasUnnumberedEpisode(besides current: Current, in records: some Sequence<DownloadRecord>,
                                     isPlayable: (DownloadRecord) -> Bool) -> Bool {
        records.contains { record in
            guard record.isPlayableOffline, record.leafMediaItemId != current.leafId,
                  seriesKey(record) == current.seriesId else { return false }
            let season = record.seasonNumber ?? 0
            guard record.seasonNumber == nil
                || (record.episodeNumber ?? 0) < 1 && (season < 1 || season == current.seasonNumber) else { return false }
            return isPlayable(record)
        }
    }

    /// Episode rows a reconcile added carry the series id as content id
    /// until preparation sets the series.
    static func seriesKey(_ record: DownloadRecord) -> String? {
        record.seriesId ?? (record.episodeId != nil ? record.contentId : nil)
    }

    private struct SortKey: Comparable {
        let season: Int
        let episode: Int
        let leafId: String

        static func < (lhs: SortKey, rhs: SortKey) -> Bool {
            (lhs.season, lhs.episode, lhs.leafId) < (rhs.season, rhs.episode, rhs.leafId)
        }
    }
}

extension DownloadManager {
    /// The downloaded episode after `current` in the loaded scope, with its
    /// video file and manifest still on the device.
    func offlineNextUp(after current: OfflineNextUp.Current) -> DownloadRecord? {
        OfflineNextUp.next(after: current, in: Array(file.records.values)) { record in
            hasPlayableFiles(record)
        }
    }

    /// Whether the loaded scope has an unnumbered download beside `current`.
    func hasUnnumberedEpisode(besides current: OfflineNextUp.Current) -> Bool {
        OfflineNextUp.hasUnnumberedEpisode(besides: current, in: file.records.values) { record in
            hasPlayableFiles(record)
        }
    }

    /// The record's video file and manifest are both on the device. A file
    /// that is there but damaged only shows when it's opened.
    func hasPlayableFiles(_ record: DownloadRecord) -> Bool {
        guard let media = mediaFileURL(for: record), FileManager.default.fileExists(atPath: media.path),
              let name = record.manifestFilename, let manifest = savedFileURL(named: name, forRecord: record.id),
              FileManager.default.fileExists(atPath: manifest.path) else { return false }
        return true
    }
}

extension OfflineManifest {
    /// The last episode number the file holds, its own when it's a single
    /// episode, or nil when that isn't known. Downloads from Emby and Jellyfin
    /// say, once made since `episodeNumberEnd` was saved. Silo's name no range,
    /// so there a file much longer than the episode's listed runtime may hold
    /// more than one. Silo's alone carry a stable identity: the runtime in the
    /// others is the file's own length and tells nothing.
    var lastEpisodeNumber: Int? {
        guard let episodeNumber, episodeNumber > 0 else { return nil }
        if let episodeNumberEnd { return max(episodeNumber, episodeNumberEnd) }
        guard stableIdentity != nil, let runtime, runtime > 0, let durationSeconds, durationSeconds > 0,
              durationSeconds < Double(runtime) * 60 * 1.25 else { return nil }
        return episodeNumber
    }
}

extension PlayerNextUpEpisode {
    /// A downloaded episode as Next Up shows it. It has no still: the
    /// download's artwork is a poster, and Next Up's backdrop needs a wide
    /// image, so it shows the name as text, as it does when offline.
    init(download record: DownloadRecord, seriesId: String, seriesTitle: String?,
         missingEpisode: PlayerNextUpMissingEpisode? = nil) {
        let season = record.seasonNumber ?? 0
        let episode = record.episodeNumber ?? 0
        let trimmedTitle = record.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title: String
        if let trimmedTitle, !trimmedTitle.isEmpty {
            title = trimmedTitle
        } else {
            title = String(localized: "Episode \(String(episode))", comment: "Fallback title for an untitled episode")
        }
        self.init(
            contentId: record.leafMediaItemId, seriesId: seriesId, seriesTitle: seriesTitle ?? record.seriesTitle,
            seasonNumber: season, episodeNumber: episode, title: title, overview: nil, runtime: nil,
            stillUrl: nil, stillThumbhash: nil, airDate: nil, offlineDownloadId: record.id,
            missingEpisode: missingEpisode
        )
    }
}
