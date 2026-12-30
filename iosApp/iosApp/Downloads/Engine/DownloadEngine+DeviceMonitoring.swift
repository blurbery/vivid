import Foundation

// MARK: - Rules

extension DownloadEngine {
    /// Series monitoring for Emby and Jellyfin, run on the device. These
    /// servers keep no download records, so Vivid keeps the next unwatched
    /// episodes of a monitored series downloaded itself, and deletes the
    /// watched ones when the rule asks. Rules live only in the scope's
    /// `store.json`, on this device, for that server account and profile;
    /// nothing about them is sent anywhere. Silo's subscriptions run on its
    /// server and never come here.
    enum DeviceMonitoring {
        /// The picker's counts, in order.
        static let keepChoices = [1, 2, 3, 5, 10]

        static func applies(to provider: MediaServerProvider) -> Bool {
            provider.monitorsSeriesOnDevice
        }

        static func isDeviceRule(_ subscription: MonitoredSeries) -> Bool {
            subscription.mode == MonitoringRule.nextUnwatched.rawValue
        }

        /// The device rules that download: active, keeping at least one.
        static func activeRules(_ subscriptions: [MonitoredSeries]) -> [MonitoredSeries] {
            subscriptions.filter { isDeviceRule($0) && $0.active && ($0.keepUnwatched ?? 0) > 0 }
        }

        /// The counts the picker offers, with a saved count that isn't one
        /// of them kept in its place.
        static func keepChoices(including current: Int) -> [Int] {
            Set(keepChoices + [max(1, current)]).sorted()
        }

        static func makeRule(seriesId: String, seriesTitle: String?, keepUnwatched: Int, deleteWatched: Bool,
                             maxStorageBytes: Int64, quality: String? = nil) -> MonitoredSeries {
            MonitoredSeries(
                id: "device-" + UUID().uuidString, seriesId: seriesId, seriesTitle: seriesTitle,
                mode: MonitoringRule.nextUnwatched.rawValue, targetSeason: nil, seasonNumbers: nil,
                deleteWatched: deleteWatched, maxStorageBytes: max(0, maxStorageBytes), active: true,
                keepUnwatched: max(1, keepUnwatched), quality: savedQuality(quality)
            )
        }

        /// How a rule saves its quality: Original as nil.
        static func savedQuality(_ quality: String?) -> String? {
            quality == DownloadFormat.original.rawValue ? nil : quality
        }

        /// The quality a rule asks for now. Nil when the server doesn't offer
        /// it to this account at the moment: the rule then waits, as asking
        /// anyway would fetch the much larger original.
        static func quality(of rule: MonitoredSeries, offered: [String]) -> String? {
            guard let quality = rule.quality else { return DownloadFormat.original.rawValue }
            return offered.contains(quality) ? quality : nil
        }

        /// Whether monitoring may ask for downloads now: online, and off an
        /// expensive network (cellular, a Personal Hotspot or Low Data Mode)
        /// while Download over Wi-Fi only is on. Deleting watched episodes needs neither.
        static func networkAllowsDownloads(isOnline: Bool, isExpensive: Bool, wifiOnly: Bool) -> Bool {
            isOnline && !(wifiOnly && isExpensive)
        }

        // MARK: Choosing episodes

        /// What the device already has of an episode.
        enum Existing: Equatable, Sendable {
            /// Nothing: a candidate to download.
            case none
            /// Downloaded, on its way or being asked for: it fills a place.
            case kept
            /// Its download failed. It's left for the person to retry rather
            /// than asked for again at every foreground, and it keeps its
            /// place, so a failure that repeats (a full disk, a file the
            /// server refuses) can't walk the window through the series.
            case failed
        }

        /// The episodes a rule keeps, and those of them to ask for.
        struct Window: Equatable, Sendable {
            var kept: [String] = []
            var toDownload: [EpisodeListItem] = []
            /// The window found as many episodes as the rule keeps.
            var isFull = false
        }

        /// The next `keep` unwatched episodes with a file, in season and
        /// episode order, after the furthest one watched. Specials are left
        /// out, as streaming's Next Up leaves them out of the order. An episode
        /// in progress counts as unwatched.
        static func window(keep: Int, episodes: [EpisodeListItem], isWatched: (EpisodeListItem) -> Bool,
                           existing: (EpisodeListItem) -> Existing) -> Window {
            var window = Window()
            guard keep > 0 else {
                window.isFull = true
                return window
            }
            var seen: Set<String> = []
            let ordered = episodes
                .filter { $0.seasonNumber > 0 && seen.insert($0.contentId).inserted }
                .sorted { lhs, rhs in
                    (lhs.seasonNumber, lhs.episodeNumber, lhs.contentId) < (rhs.seasonNumber, rhs.episodeNumber, rhs.contentId)
                }
            let start = (ordered.lastIndex(where: isWatched).map { $0 + 1 }) ?? 0
            for episode in ordered[start...] {
                guard window.kept.count < keep else { break }
                // A missing episode (no file yet) isn't downloadable.
                if let files = episode.files, files.isEmpty { continue }
                guard !isWatched(episode) else { continue }
                switch existing(episode) {
                case .failed, .kept:
                    window.kept.append(episode.contentId)
                case .none:
                    window.kept.append(episode.contentId)
                    window.toDownload.append(episode)
                }
            }
            window.isFull = window.kept.count >= keep
            return window
        }

        /// What the device has of an episode from all its records: kept when
        /// any of them is not a failure (a failed download tried again leaves
        /// its failed record behind), failed only when every one failed.
        static func existing(of contentId: String, in records: [DownloadRecord], inFlight: Bool) -> Existing {
            if inFlight { return .kept }
            let matching = records.filter { $0.leafMediaItemId == contentId }
            guard !matching.isEmpty else { return .none }
            return matching.contains { $0.localStatus != .failed } ? .kept : .failed
        }

        /// Whether an episode counts as watched: the server says so, or it
        /// was finished on this device and the device's copy of that is still
        /// kept current. That copy is current while the download is on the
        /// device (each sync reads the server's state for it) or while its
        /// offline progress waits to be sent; after the download is deleted it
        /// is no longer refreshed, so an episode marked unwatched on the server
        /// later isn't held back by it.
        static func isWatched(playedOnServer: Bool, finishedHere: Bool, stillTracked: Bool) -> Bool {
            playedOnServer || (finishedHere && stillTracked)
        }

        // MARK: Choosing seasons

        /// The regular seasons in order. Specials are never monitored.
        static func regularSeasons(_ seasons: [Season]) -> [Season] {
            seasons.filter { $0.seasonNumber > 0 && $0.isSpecials != true }.sorted { $0.seasonNumber < $1.seasonNumber }
        }

        /// The first season worth reading: the one after the last season
        /// watched to the end, since nothing before it can be unwatched and
        /// after the furthest episode watched.
        static func firstSeasonToRead(_ regular: [Season]) -> Int {
            (regular.lastIndex { $0.userData?.played == true }.map { $0 + 1 }) ?? 0
        }

        /// A season that may hold a watched episode, which would move the
        /// window past it. A season with no counts may.
        static func mayHoldWatched(_ season: Season) -> Bool {
            guard let state = season.userData else { return true }
            if state.played { return true }
            guard let watched = state.watchedCount else { return true }
            return watched > 0 || (state.inProgressCount ?? 0) > 0
        }

        // MARK: Deleting watched episodes

        /// Whether a download belongs to a monitored series: by the series
        /// its manifest names, or by the series it was asked for. Emby can
        /// file an episode under another series item for the same show, and
        /// the download keeps the series it was asked for as its content id.
        static func belongs(_ record: DownloadRecord, toSeries seriesId: String) -> Bool {
            record.seriesId == seriesId || (record.episodeId != nil && record.contentId == seriesId)
        }

        /// The finished downloads of series whose rule deletes watched
        /// episodes, leaving out any a player has open (`deferred` is true
        /// when one was kept for that reason) and any whose offline progress
        /// still waits to be sent (`unsent`, by leaf id). Until the server has
        /// that progress, the download's record is what tells the window which
        /// episode was watched last, so it goes at the pass after the sync.
        static func watchedToDelete(records: [DownloadRecord], seriesIds: Set<String>, held: Set<String>,
                                    unsent: Set<String> = [],
                                    isWatched: (DownloadRecord) -> Bool) -> (ids: [String], deferred: Bool) {
            guard !seriesIds.isEmpty else { return ([], false) }
            var ids: [String] = []
            var deferred = false
            for record in records where record.localStatus == .completed {
                guard seriesIds.contains(where: { belongs(record, toSeries: $0) }), isWatched(record) else { continue }
                if held.contains(record.id) {
                    deferred = true
                } else if !unsent.contains(record.leafMediaItemId) {
                    ids.append(record.id)
                }
            }
            return (ids.sorted(), deferred)
        }

        /// What device retention deletes in a scope's saved state. A download
        /// counts as watched only from progress saved since it was registered:
        /// an older note belongs to an earlier download of the same episode,
        /// which the server's state no longer refreshes once that download was
        /// deleted, so an episode marked unwatched to watch again and
        /// downloaded again isn't deleted the moment it finishes.
        static func retention(in state: DownloadStoreFile, held: Set<String>) -> (ids: [String], deferred: Bool) {
            let series = Set(state.subscriptions.filter { isDeviceRule($0) && $0.deleteWatched }.map(\.seriesId))
            return watchedToDelete(
                records: Array(state.records.values), seriesIds: series, held: held,
                unsent: Set(state.progressQueue.map(\.mediaItemId))
            ) { record in
                guard let progress = state.localProgress[record.leafMediaItemId], progress.completed else { return false }
                return progress.updatedAt >= record.registeredAt
            }
        }

        // MARK: Running the rules

        /// One pass over the rules, with everything it reads and does passed
        /// in. Each rule reads the series' seasons, then season by season
        /// only as far as it needs, and asks for what its window lacks. A
        /// changed scope, or the network going, stops the pass; a rule
        /// stopped meanwhile is skipped; a rule whose episodes can't be read
        /// asks for nothing.
        @MainActor
        struct Pass {
            var rules: [MonitoredSeries]
            var seasons: @MainActor (String) async throws -> [Season]
            var episodes: @MainActor (String, Int) async throws -> [EpisodeListItem]
            /// Still the scope and generation the pass started in.
            var isCurrent: @MainActor () async -> Bool
            /// The rule is still saved, active and unchanged. An edited rule
            /// is skipped here; the edit runs its own pass.
            var ruleIsActive: @MainActor (MonitoredSeries) -> Bool
            var networkAllows: @MainActor () -> Bool
            var existing: @MainActor (EpisodeListItem) -> Existing
            var isWatched: @MainActor (EpisodeListItem) -> Bool
            /// The series has an episode of this season finished on the device
            /// that the server may not know about yet, which moves the window
            /// as a watched episode the server counts does.
            var finishedHereInSeason: @MainActor (String, Int) -> Bool = { _, _ in false }
            /// Asks for the episodes and returns how many were added.
            var request: @MainActor (MonitoredSeries, [EpisodeListItem]) async -> Int

            struct Outcome: Equatable, Sendable {
                var added = 0
                var seriesTitles: Set<String> = []
                var stopped = false
            }

            func run() async -> Outcome {
                var outcome = Outcome()
                for rule in rules {
                    guard await isCurrent(), networkAllows() else {
                        outcome.stopped = true
                        return outcome
                    }
                    guard ruleIsActive(rule), let keep = rule.keepUnwatched, keep > 0 else { continue }
                    let window: Window
                    do {
                        guard let found = try await readWindow(rule: rule, keep: keep) else {
                            outcome.stopped = true
                            return outcome
                        }
                        window = found
                    } catch {
                        DownloadEngine.log.debug("Series monitoring couldn't read a series: \(DiagLog.publicLogText(error), privacy: .public)")
                        continue
                    }
                    guard await isCurrent(), networkAllows() else {
                        outcome.stopped = true
                        return outcome
                    }
                    guard ruleIsActive(rule), !window.toDownload.isEmpty else { continue }
                    let added = await request(rule, window.toDownload)
                    outcome.added += added
                    if added > 0, let title = rule.seriesTitle { outcome.seriesTitles.insert(title) }
                }
                return outcome
            }

            /// Nil when the scope changed or the network stopped allowing it
            /// while reading.
            private func readWindow(rule: MonitoredSeries, keep: Int) async throws -> Window? {
                let regular = DeviceMonitoring.regularSeasons(try await seasons(rule.seriesId))
                guard await isCurrent() else { return nil }
                var fetched: [EpisodeListItem] = []
                var index = DeviceMonitoring.firstSeasonToRead(regular)
                while index < regular.count {
                    let sofar = DeviceMonitoring.window(keep: keep, episodes: fetched, isWatched: isWatched,
                                                        existing: existing)
                    if sofar.isFull, !regular[index...].contains(where: { season in
                        DeviceMonitoring.mayHoldWatched(season)
                            || finishedHereInSeason(rule.seriesId, season.seasonNumber)
                    }) { break }
                    // Off Wi-Fi with Download over Wi-Fi only on, the rest of
                    // the catalogue isn't read either.
                    guard networkAllows() else { return nil }
                    fetched += try await episodes(rule.seriesId, regular[index].seasonNumber)
                    guard await isCurrent() else { return nil }
                    index += 1
                }
                return DeviceMonitoring.window(keep: keep, episodes: fetched, isWatched: isWatched, existing: existing)
            }
        }
    }
}

// MARK: - The manager's side

extension DownloadManager {
    /// The loaded scope is an Emby or Jellyfin account, whose series
    /// monitoring runs on this device.
    var monitorsOnDevice: Bool {
        guard let scope = currentScope else { return false }
        return DownloadEngine.DeviceMonitoring.applies(to: MediaServerProvider.forServerID(scope.serverId))
    }

    // MARK: Playback holds

    /// A player opened this download. Monitoring won't delete it until the
    /// player lets go.
    func holdForPlayback(downloadId: String, owner: ObjectIdentifier) {
        let previous = playbackHolds.updateValue(downloadId, forKey: owner)
        // Moving on to another download lets go of the one before, as a
        // release does; a retry of the same download keeps it held.
        guard let previous, previous != downloadId else { return }
        runDeferredRetention()
    }

    /// The player moved on or closed. A watched download kept for it is
    /// judged again.
    func releasePlaybackHold(owner: ObjectIdentifier) {
        guard playbackHolds.removeValue(forKey: owner) != nil else { return }
        runDeferredRetention()
        if owesProgressAfterPlayback { connectionReturned() }
    }

    /// Judges again what a player held back. Still held by another player, it
    /// waits for that one. After a server or profile switch nothing is
    /// deleted here; that scope's next sync judges it instead.
    private func runDeferredRetention() {
        guard deviceRetentionDeferred else { return }
        deviceRetentionDeferred = false
        if monitorsOnDevice {
            noteWatchedStateChanged()
        } else if DownloadEngine.ScopeCheck.allowsDeferredDeletion(loaded: loadedScope, active: DownloadScope.activeNow()) {
            enforceRetention()
        }
    }

    // MARK: Rules

    // Saved to the scope that asked, even after a switch, as Silo's are.

    func startDeviceMonitoring(seriesId: String, seriesTitle: String?, keepUnwatched: Int, deleteWatched: Bool,
                               maxStorageBytes: Int64, quality: String?) async throws {
        guard let scope = currentScope, monitorsOnDevice else { throw HTTPError.requestIdentityChanged }
        let rule = DownloadEngine.DeviceMonitoring.makeRule(
            seriesId: seriesId, seriesTitle: seriesTitle, keepUnwatched: keepUnwatched,
            deleteWatched: deleteWatched, maxStorageBytes: maxStorageBytes, quality: quality
        )
        #if os(iOS)
        // Monitoring announces the episodes it queues.
        Task { await LocalNotificationAuthorization.requestIfNeeded() }
        #endif
        await changeState(of: scope) { state in
            // One rule per series.
            state.subscriptions.removeAll { $0.seriesId == seriesId }
            state.subscriptions.append(rule)
        }
        // Reads the watched state first, so an episode finished offline and
        // not yet sent moves the window.
        if currentScope == scope { scheduleDeviceMonitoring(after: .zero, refreshesState: true) }
    }

    /// A new quality is for the episodes it asks for from now on.
    func changeDeviceMonitoring(id: String, keepUnwatched: Int?, deleteWatched: Bool?, maxStorageBytes: Int64?,
                                active: Bool?, quality: String?) async throws {
        guard let scope = currentScope, monitorsOnDevice else { throw HTTPError.requestIdentityChanged }
        guard file.subscriptions.contains(where: { $0.id == id }) else {
            throw HTTPError.http(statusCode: 404, body: nil)
        }
        #if os(iOS)
        if active == true { Task { await LocalNotificationAuthorization.requestIfNeeded() } }
        #endif
        await changeState(of: scope) { state in
            guard let index = state.subscriptions.firstIndex(where: { $0.id == id }) else { return }
            var rule = state.subscriptions[index]
            if let keepUnwatched { rule.keepUnwatched = max(1, keepUnwatched) }
            if let deleteWatched { rule.deleteWatched = deleteWatched }
            if let maxStorageBytes { rule.maxStorageBytes = max(0, maxStorageBytes) }
            if let active { rule.active = active }
            if let quality { rule.quality = DownloadEngine.DeviceMonitoring.savedQuality(quality) }
            state.subscriptions[index] = rule
        }
        guard currentScope == scope else { return }
        // A raised or removed storage limit can free a queued episode.
        runQueue()
        scheduleDeviceMonitoring(after: .zero, refreshesState: true)
    }

    /// Removes the rule. Downloads it asked for stay, as Silo's do, and one
    /// its storage limit held queued can start.
    func stopDeviceMonitoring(id: String) async -> Bool {
        guard let scope = currentScope else { return false }
        await changeState(of: scope) { state in state.subscriptions.removeAll { $0.id == id } }
        if currentScope == scope { runQueue() }
        return true
    }

    // MARK: Running

    /// Runs monitoring a moment after a watched change (an offline
    /// completion, a title marked watched, a player letting go), so a burst
    /// of changes runs it once.
    func noteWatchedStateChanged() {
        guard monitorsOnDevice, file.subscriptions.contains(where: DownloadEngine.DeviceMonitoring.isDeviceRule) else {
            return
        }
        // The pass's own progress sync marks items watched; that mustn't run
        // the whole pass again.
        guard !deviceMonitoringRefreshing else { return }
        // A pass already running runs once more instead.
        if deviceMonitoringRunning {
            deviceMonitoringAgain = true
            deviceMonitoringAgainRefreshes = true
            return
        }
        scheduleDeviceMonitoring(after: .seconds(3), refreshesState: true)
    }

    func scheduleDeviceMonitoring(after delay: Duration, refreshesState: Bool = false, announces: Bool = false) {
        deviceMonitoringSoon?.cancel()
        deviceMonitoringSoonRefreshes = refreshesState
        let generation = self.generation
        deviceMonitoringSoon = Task { @MainActor [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard let self, !Task.isCancelled, self.generation == generation else { return }
            self.deviceMonitoringSoon = nil
            self.deviceMonitoringSoonRefreshes = false
            await self.runDeviceMonitoring(refreshesState: refreshesState, announces: announces)
        }
    }

    /// One pass for the loaded Emby or Jellyfin scope: deletes watched
    /// episodes its rules ask to delete (any time, even offline), then, when
    /// the network allows, asks for each rule's missing episodes. A call
    /// while a pass runs asks for one more afterwards. `refreshesState` first
    /// sends queued offline progress and reads the server's watched state,
    /// which the foreground sync has already done. `announces` posts the new
    /// episodes notice, as Silo does from the sync only, so a pass after a
    /// watched change doesn't sound over a playing video.
    func runDeviceMonitoring(refreshesState: Bool, announces: Bool = false) async {
        // The scope's saved state must be the one in memory before anything
        // is deleted or asked for: just after a switch it may still be loading.
        guard await activateScopeIfNeeded() else { return }
        guard monitorsOnDevice, downloadsEnabled, !serverLostDownloads, let scope = currentScope else { return }
        guard !deviceMonitoringRunning else {
            deviceMonitoringAgain = true
            if refreshesState { deviceMonitoringAgainRefreshes = true }
            if announces { deviceMonitoringAgainAnnounces = true }
            return
        }
        deviceMonitoringRunning = true
        // A pass about to start covers one that was waiting to, including
        // its wish to read the watched state first.
        var refreshes = refreshesState || (deviceMonitoringSoon != nil && deviceMonitoringSoonRefreshes)
        deviceMonitoringSoon?.cancel()
        deviceMonitoringSoon = nil
        deviceMonitoringSoonRefreshes = false
        var announcing = announces
        var isFirstPass = true
        repeat {
            // Each further pass makes sure the scope's state is loaded, as the
            // first did: a switch away and back may have reloaded it.
            if !isFirstPass {
                guard await activateScopeIfNeeded(), currentScope == scope else { break }
            }
            isFirstPass = false
            deviceMonitoringAgain = false
            deviceMonitoringAgainRefreshes = false
            deviceMonitoringAgainAnnounces = false
            await deviceMonitoringPass(scope: scope, refreshesState: refreshes, announces: announcing)
            refreshes = deviceMonitoringAgainRefreshes
            announcing = deviceMonitoringAgainAnnounces
        } while deviceMonitoringAgain && currentScope == scope
        let askedByAnotherScope = deviceMonitoringAgain && currentScope != nil && currentScope != scope
        let anotherScopeAnnounces = deviceMonitoringAgainAnnounces || announcing
        deviceMonitoringRunning = false
        deviceMonitoringAgain = false
        deviceMonitoringAgainRefreshes = false
        deviceMonitoringAgainAnnounces = false
        // A switch happened while this ran, and the new scope's pass was
        // turned away: run it now, as it was asked for.
        if askedByAnotherScope {
            scheduleDeviceMonitoring(after: .zero, refreshesState: refreshes, announces: anotherScopeAnnounces)
        }
    }

    private var deviceMonitoringNetworkAllows: Bool {
        let connection = ConnectionMonitor.shared
        // Until the first network path arrives, Wi-Fi can't be told from
        // cellular, so nothing is asked for.
        guard connection.hasInitialPath else { return false }
        return DownloadEngine.DeviceMonitoring.networkAllowsDownloads(
            isOnline: connection.isServerReachable,
            isExpensive: connection.isOnExpensiveNetwork,
            wifiOnly: DownloadSettings.shared.wifiOnlyTransfers
        )
    }

    private func deviceMonitoringPass(scope: DownloadScope, refreshesState: Bool, announces: Bool) async {
        let generation = self.generation
        guard file.subscriptions.contains(where: DownloadEngine.DeviceMonitoring.isDeviceRule) else { return }
        if refreshesState, ConnectionMonitor.shared.isServerReachable {
            deviceMonitoringRefreshing = true
            // While a player has a download open its progress waits for the
            // player to close (which runs a pass of its own), so a completion
            // isn't marked watched twice on a server that counts each mark.
            if playbackHolds.isEmpty { await flushProgressQueue() }
            await pullProgress()
            deviceMonitoringRefreshing = false
        }
        guard generation == self.generation, currentScope == scope else { return }
        enforceDeviceRetention()

        let rules = DownloadEngine.DeviceMonitoring.activeRules(file.subscriptions)
        guard !rules.isEmpty else { return }
        // Just after launch the network path isn't known yet, and the
        // optimistic default would count cellular as Wi-Fi.
        await ConnectionMonitor.shared.waitForInitialPath()
        guard generation == self.generation, currentScope == scope, deviceMonitoringNetworkAllows else { return }
        // Every catalogue read is pinned to this scope's own sign-in and
        // profile, so a switch mid-pass can't send it to another account.
        guard let identity = await scopeIdentity(), generation == self.generation else { return }
        let pass = DownloadEngine.DeviceMonitoring.Pass(
            rules: rules,
            seasons: { seriesId in try await VividAPI.shared.seasons(seriesId: seriesId, expectedAuth: identity).seasons },
            episodes: { seriesId, season in
                try await VividAPI.shared.episodes(seriesId: seriesId, seasonNumber: season, expectedAuth: identity).episodes
            },
            isCurrent: { [weak self] in
                guard let self, self.generation == generation, self.currentScope == scope else { return false }
                return await DownloadScope.current() == scope
            },
            ruleIsActive: { [weak self] rule in
                self?.file.subscriptions.contains { $0 == rule && $0.active } ?? false
            },
            networkAllows: { [weak self] in self?.deviceMonitoringNetworkAllows ?? false },
            existing: { [weak self] episode in self?.deviceMonitoringExisting(episode) ?? .kept },
            isWatched: { [weak self] episode in
                guard let self else { return episode.userData?.played == true }
                let id = episode.contentId
                return DownloadEngine.DeviceMonitoring.isWatched(
                    playedOnServer: episode.userData?.played == true,
                    finishedHere: self.savedProgress(for: id)?.completed == true,
                    stillTracked: self.file.records.values.contains { $0.leafMediaItemId == id }
                        || self.file.progressQueue.contains { $0.mediaItemId == id }
                )
            },
            finishedHereInSeason: { [weak self] seriesId, season in
                guard let self else { return false }
                return self.file.records.values.contains { record in
                    DownloadEngine.DeviceMonitoring.belongs(record, toSeries: seriesId) && record.seasonNumber == season
                        && self.isFinishedWatching(record)
                }
            },
            request: { [weak self] rule, episodes in
                guard let self, let quality = self.deviceMonitoringQuality(of: rule) else { return 0 }
                let artwork = self.file.records.values.first {
                    DownloadEngine.DeviceMonitoring.belongs($0, toSeries: rule.seriesId) && $0.preferredPosterPath != nil
                }
                // A completion left from an earlier download of an episode
                // asked for again is no longer kept current (the server marks
                // it unwatched to watch again), so it's dropped here.
                let stale = episodes.map(\.contentId).filter { id in
                    self.file.localProgress[id]?.completed == true
                        && !self.file.records.values.contains { $0.leafMediaItemId == id }
                        && !self.file.progressQueue.contains { $0.mediaItemId == id }
                }
                if !stale.isEmpty {
                    var state = self.file
                    for id in stale { state.localProgress[id] = nil }
                    self.file = state
                    self.persist()
                }
                // Checked again before each episode: a rule stopped or edited,
                // or the network going, ends the batch after the registration
                // already under way.
                let result = await self.requestEpisodes(
                    episodes, seriesId: rule.seriesId, seriesTitle: rule.seriesTitle,
                    posterThumbhash: artwork?.posterThumbhash, posterPath: artwork?.preferredPosterPath,
                    quality: quality, version: nil, scope: scope, onlyAtQuality: rule.quality != nil,
                    stillWanted: { [weak self] in
                        guard let self else { return false }
                        return self.file.subscriptions.contains { $0 == rule && $0.active }
                            && self.deviceMonitoringNetworkAllows
                            && self.deviceMonitoringQuality(of: rule) != nil
                    }
                )
                return result.added
            }
        )
        let outcome = await pass.run()
        #if os(iOS)
        if announces, outcome.added > 0, self.generation == generation {
            DownloadEngine.Alerts.newEpisodes(count: outcome.added, seriesTitles: outcome.seriesTitles, owner: scope)
        }
        #else
        _ = outcome
        #endif
    }

    private func deviceMonitoringQuality(of rule: MonitoredSeries) -> String? {
        DownloadEngine.DeviceMonitoring.quality(of: rule, offered: capability?.qualityPresets ?? [])
    }

    /// What the scope already has of an episode, for the window.
    func deviceMonitoringExisting(_ episode: EpisodeListItem) -> DownloadEngine.DeviceMonitoring.Existing {
        DownloadEngine.DeviceMonitoring.existing(
            of: episode.contentId, in: Array(file.records.values),
            inFlight: registrationKeys[episode.contentId] != nil
        )
    }

    /// Deletes the watched downloads of series whose device rule asks for it,
    /// except one a player has open, which waits for that player to let go.
    func enforceDeviceRetention() {
        let result = DownloadEngine.DeviceMonitoring.retention(in: file, held: Set(playbackHolds.values))
        if result.deferred { deviceRetentionDeferred = true }
        guard !result.ids.isEmpty else { return }
        remove(recordIds: result.ids)
    }
}
