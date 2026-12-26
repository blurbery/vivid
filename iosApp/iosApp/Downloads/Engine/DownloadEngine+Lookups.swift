import Foundation

extension DownloadManager {
    // MARK: Capability

    var downloadsOffForAccount: Bool { hasDownloadAnswer && !downloadsEnabled }

    var allowsSeasonRequests: Bool { downloadsEnabled && capability?.seasonDownload == true }

    var allowsBatchQuality: Bool {
        downloadsEnabled && capability?.bulkQuality == true && offeredQualities.count > 1
    }

    /// Silo when its server offers subscriptions; Emby and Jellyfin always,
    /// since their monitoring runs on the device.
    var allowsMonitoring: Bool { downloadsEnabled && (monitorsOnDevice || capability?.seriesMonitoring == true) }

    /// The capability's presets this app knows, in the capability's order.
    var offeredQualities: [DownloadFormat] {
        (capability?.qualityPresets ?? []).compactMap(DownloadFormat.init(rawValue:))
    }

    /// The server's modes this app knows on Silo, never the device rule. Emby
    /// and Jellyfin offer only the device rule.
    var offeredMonitoringRules: [MonitoringRule] {
        if monitorsOnDevice { return [.nextUnwatched] }
        return (capability?.monitoringModes ?? []).compactMap(MonitoringRule.init(rawValue:)).filter {
            $0 != .nextUnwatched
        }
    }

    /// The server's own height for a preset when it gives one, else the ladder's.
    func tallestOutput(of format: DownloadFormat) -> Int? {
        capability?.qualityOptions.first { $0.preset == format.rawValue }?.maxHeight ?? format.ladderMaxHeight
    }

    func qualityTitle(for format: DownloadFormat) -> String {
        format.qualityLabel(maxHeight: tallestOutput(of: format))
    }

    func qualityTitle(forRaw raw: String) -> String {
        DownloadFormat(rawValue: raw).map { qualityTitle(for: $0) } ?? raw
    }

    func hasPendingRequest(contentId: String) -> Bool {
        registrationKeys[contentId] != nil
    }

    // MARK: Records

    /// Any record whose content id or episode id is this one. An episode
    /// record carries its series id as content id, so a series id finds some
    /// episode of that series; which one is not defined.
    func record(forContentId contentId: String) -> DownloadRecord? {
        file.records.values.first { $0.contentId == contentId || $0.episodeId == contentId }
    }

    func record(withId id: String) -> DownloadRecord? {
        file.records[id]
    }

    var unfinishedRecords: [DownloadRecord] {
        DownloadEngine.Shelf.newestFirst(file.records.values.filter { $0.localStatus.isActive })
    }

    func unfinishedRecords(inSeries seriesId: String) -> [DownloadRecord] {
        unfinishedRecords.filter { $0.seriesId == seriesId || $0.contentId == seriesId }
    }

    // MARK: Monitoring and progress

    var monitoredSeries: [MonitoredSeries] { file.subscriptions }

    func monitoring(forSeries seriesId: String) -> MonitoredSeries? {
        file.subscriptions.first { $0.seriesId == seriesId }
    }

    func savedProgress(for mediaItemId: String) -> SavedProgress? {
        file.localProgress[mediaItemId]
    }

    func isFinishedWatching(_ record: DownloadRecord) -> Bool {
        file.localProgress[record.leafMediaItemId]?.completed == true
    }

    func smoothedRate(forRecord id: String) -> Double? {
        transferRates[id]
    }

    // MARK: Files

    /// The record's poster, else any other episode's of the same series.
    /// Built from saved names and not checked on disk.
    func posterFile(for record: DownloadRecord) -> URL? {
        if let name = record.posterFilename { return savedFileURL(named: name, forRecord: record.id) }
        guard let seriesId = record.seriesId,
              let sibling = file.records.values.first(where: { $0.seriesId == seriesId && $0.posterFilename != nil }),
              let name = sibling.posterFilename else { return nil }
        return savedFileURL(named: name, forRecord: sibling.id)
    }

    /// The record's saved manifest, read off the main actor.
    func readManifest(for record: DownloadRecord) async -> OfflineManifest? {
        guard let name = record.manifestFilename, let url = savedFileURL(named: name, forRecord: record.id) else { return nil }
        return await store.readManifest(at: url)
    }

    /// The length of every copy, and an episode's season, number and series
    /// title, from the saved manifests of records that lack them (saved
    /// before these fields were kept).
    func fillMissingDetails() async {
        let lacking = file.records.values.filter {
            $0.manifestFilename != nil
                && ($0.duration == nil || $0.seriesId != nil && ($0.seasonNumber == nil || $0.seriesTitle == nil))
        }
        guard !lacking.isEmpty else { return }
        let generation = self.generation
        var readAny = false
        for record in lacking {
            let manifest = await readManifest(for: record)
            // The scope was left meanwhile, even if it's back. Its next load
            // fills in what's still missing.
            guard generation == self.generation else { return }
            guard let manifest, var current = file.records[record.id] else { continue }
            readAny = true
            let before = current
            // The server may have replaced the file while this read.
            if current.mediaFileId == record.mediaFileId, current.revision == record.revision {
                current.duration = current.duration ?? manifest.durationSeconds ?? 0
            }
            guard current.seriesId != nil else {
                if current != before { file.records[record.id] = current }
                continue
            }
            current.seasonNumber = current.seasonNumber ?? manifest.seasonNumber
            current.episodeNumber = current.episodeNumber ?? manifest.episodeNumber
            current.seriesTitle = current.seriesTitle ?? manifest.seriesTitle
            if current != before { file.records[record.id] = current }
        }
        if readAny { persist() }
    }

    // MARK: Grouped views

    var storageSplit: StorageSplit {
        var series: Int64 = 0
        var movies: Int64 = 0
        var unfinished: Int64 = 0
        for record in file.records.values {
            if record.isPlayableOffline {
                if record.seriesId != nil { series += record.fileSize } else { movies += record.fileSize }
            }
            if record.localStatus.isActive { unfinished += record.bytesDownloaded }
        }
        return StorageSplit(
            seriesBytes: series, movieBytes: movies, unfinishedBytes: unfinished,
            otherBytes: max(0, bytesOnDisk - series - movies)
        )
    }

    var savedSeries: [DownloadedSeries] {
        series(from: DownloadEngine.Shelf.onDevice(Array(file.records.values)))
    }

    private func series(from onDevice: [DownloadRecord]) -> [DownloadedSeries] {
        DownloadEngine.Shelf.series(
            from: onDevice,
            isWatched: { self.isFinishedWatching($0) },
            subscriptionTitle: { seriesId in self.monitoring(forSeries: seriesId)?.seriesTitle },
            isMonitored: { seriesId in self.monitoring(forSeries: seriesId) != nil }
        )
    }

    func shelfEntries(orderedBy order: DownloadListOrder) -> [DownloadShelfEntry] {
        let onDevice = DownloadEngine.Shelf.onDevice(Array(file.records.values))
        let movies = onDevice.filter { $0.seriesId == nil }
        let entries = series(from: onDevice).map(DownloadShelfEntry.show) + movies.map(DownloadShelfEntry.film)
        return DownloadEngine.Shelf.sorted(entries, by: order)
    }

    var watchedToClear: [DownloadRecord] {
        DownloadEngine.Shelf.onDevice(file.records.values.filter {
            $0.localStatus == .completed && isFinishedWatching($0)
        })
    }
}
