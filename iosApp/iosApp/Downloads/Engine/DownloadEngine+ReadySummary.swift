import Foundation

extension DownloadEngine {
    /// What the Downloads page sums up at its top: how many downloads will
    /// play offline, how long is left to watch among them and how many
    /// failed. Worked out from the scope's state in memory, so nothing is
    /// read from disk for it.
    struct ReadySummary: Equatable, Sendable {
        /// Downloads the saved record says Play can start, watched or not: a
        /// finished video with its playback details. No file is looked at
        /// here, so one whose video has gone counts until the storage scan
        /// fails it, and missing playback details aren't noticed.
        let ready: Int
        /// The ready ones not yet finished.
        let unwatched: Int
        /// Seconds left to watch among the ready ones. Nil when a ready,
        /// unfinished title's length isn't known, because a total without it
        /// would be too small.
        let secondsToWatch: Double?
        let failed: Int

        /// A length a server got wrong, a day or more, counts as unknown.
        private static let longestLength: Double = 86_400

        /// `startsOver` says whether a copy plays from its beginning because
        /// the saved position was made on another cut. It's asked only about a
        /// position Play would otherwise resume from.
        init<Records: Sequence>(records: Records, progress: [String: SavedProgress],
                                startsOver: (DownloadRecord, Double) -> Bool = { _, _ in false })
            where Records.Element == DownloadRecord {
            var ready = 0
            var unwatched = 0
            var failed = 0
            var seconds = 0.0
            var everyLengthKnown = true
            for record in records {
                if record.localStatus == .failed { failed += 1 }
                guard record.isPlayableOffline, record.manifestFilename != nil else { continue }
                ready += 1
                let saved = progress[record.leafMediaItemId]
                if saved?.completed == true { continue }
                unwatched += 1
                guard let length = Self.length(of: record, saved: saved) else {
                    everyLengthKnown = false
                    continue
                }
                // Where Play would pick up, by the cut-offs it uses.
                var position = LeafItemUserData.resumePosition(saved?.position, duration: length) ?? 0
                if position > 0, startsOver(record, position) { position = 0 }
                seconds += max(0, length - position)
            }
            self.ready = ready
            self.unwatched = unwatched
            self.failed = failed
            secondsToWatch = everyLengthKnown ? seconds : nil
        }

        /// With the rule the player and the offline pages go by for a place
        /// saved on another cut, read from what's already in memory.
        @MainActor
        init<Records: Sequence>(records: Records, progress: [String: SavedProgress], choices: EditionMemory.Choices)
            where Records.Element == DownloadRecord {
            self.init(records: records, progress: progress) { $0.startsOver(from: $1, choices: choices) }
        }

        /// The copy's own length, else the one the player saved for it.
        static func length(of record: DownloadRecord, saved: SavedProgress?) -> Double? {
            if let own = record.duration, isUsable(own) { return own }
            if let learned = saved?.duration, isUsable(learned) { return learned }
            return nil
        }

        private static func isUsable(_ length: Double) -> Bool {
            length.isFinite && length > 0 && length < longestLength
        }

        /// Whole minutes left to watch, at least 1 while anything is left.
        /// Nil when the time isn't known or nothing is left.
        var minutesToWatch: Int? {
            guard let secondsToWatch, secondsToWatch > 0 else { return nil }
            return max(1, Int((secondsToWatch / 60).rounded()))
        }
    }
}

extension DownloadStoreFile {
    /// Retry for every failed download: each is changed exactly as its own
    /// Retry changes it. False when none had failed.
    mutating func retryEveryFailed() -> Bool {
        let failed = records.values.filter { $0.localStatus == .failed }.map(\.id)
        var retried = false
        for id in failed {
            if retryFailed(recordId: id) { retried = true }
        }
        return retried
    }
}

extension DownloadManager {
    /// The numbers for the top of the Downloads page.
    var readySummary: DownloadEngine.ReadySummary {
        DownloadEngine.ReadySummary(records: file.records.values, progress: file.localProgress,
                                    choices: EditionMemory.shared.activeChoices)
    }

    /// Retry for every failed download at once. The queue then starts them
    /// as it starts any retried download: oldest first, a few at a time,
    /// under Download over Wi-Fi only and each series' storage limit.
    func retryAllFailed() {
        var state = file
        guard state.retryEveryFailed() else { return }
        file = state
        persist()
        runQueue()
    }
}
