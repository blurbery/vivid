import Foundation
#if canImport(UIKit)
import UIKit
#endif

extension DownloadManager {
    // MARK: Matching

    /// A tagged event matches only its own record in the current scope, and
    /// only while that record still runs this task. An untagged one (an
    /// older build's transfer) matches the first record running the task.
    private func recordId(forTask task: Int, tag: DownloadTaskTag?) -> String? {
        if let tag {
            guard let scope = currentScope, tag.isScope(serverId: scope.serverId, profileId: scope.profileId),
                  file.records[tag.recordId]?.taskIdentifier == task else { return nil }
            return tag.recordId
        }
        return file.records.values.first { $0.taskIdentifier == task }?.id
    }

    private func belongsToAnotherScope(_ tag: DownloadTaskTag?) -> DownloadScope? {
        guard let tag else { return nil }
        if let scope = currentScope, tag.isScope(serverId: scope.serverId, profileId: scope.profileId) { return nil }
        return DownloadScope(serverId: tag.serverId, profileId: tag.profileId)
    }

    // MARK: Progress

    func transferProgressed(task: Int, written: Int64, expected: Int64, tag: DownloadTaskTag?) {
        guard let id = recordId(forTask: task, tag: tag) else { return }
        sampleRate(id, bytes: written)
        let now = Date()
        // At most once a second; the total is cumulative, so nothing is lost.
        if let last = progressPublishedAt[id], now.timeIntervalSince(last) < 1 { return }
        progressPublishedAt[id] = now
        guard var record = file.records[id] else { return }
        record.bytesDownloaded = written
        if expected > 0 { record.fileSize = expected }
        file.records[id] = record
        hasUnsavedProgress = true
        if now.timeIntervalSince(lastSaveAt) >= 30 { persist() }
    }

    private func sampleRate(_ id: String, bytes: Int64) {
        let now = Date()
        guard let sample = rateSamples[id] else {
            rateSamples[id] = DownloadEngine.RateSample(bytes: bytes, at: now)
            return
        }
        let elapsed = now.timeIntervalSince(sample.at)
        guard elapsed >= 0.5 else { return }
        guard bytes >= sample.bytes else {
            // A restart from resume data.
            rateSamples[id] = DownloadEngine.RateSample(bytes: bytes, at: now)
            transferRates[id] = nil
            return
        }
        let instant = Double(bytes - sample.bytes) / elapsed
        transferRates[id] = transferRates[id].map { $0 + 0.3 * (instant - $0) } ?? instant
        rateSamples[id] = DownloadEngine.RateSample(bytes: bytes, at: now)
        watchForStall(id)
    }

    /// Drops the rate of a transfer that stops moving. The system holds one
    /// that has lost its network without a word, so its last speed and time
    /// left would stay on screen. Looks are counted rather than timed, so the
    /// time Vivid spends suspended counts as one, and in the background the
    /// Live Activity keeps its estimate.
    private func watchForStall(_ id: String) {
        guard rateWatches[id] == nil else { return }
        rateWatches[id] = DownloadEngine.Running { [weak self] running in
            var last = self?.rateSamples[id]?.at
            var quiet = 0
            while quiet < 10 {
                guard let interval = self?.rateWatchInterval else { return }
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self, self.rateWatches[id]?.id == running else { return }
                let latest = self.rateSamples[id]?.at
                quiet = latest == last && !Self.isInBackground ? quiet + 1 : 0
                last = latest
            }
            guard let self else { return }
            self.rateWatches[id] = nil
            // The next bytes start a new measurement.
            self.rateSamples[id] = nil
            self.transferRates[id] = nil
            #if os(iOS)
            if self.file.records[id] != nil { self.syncLiveActivity() }
            #endif
        }
    }

    private static var isInBackground: Bool {
        #if canImport(UIKit)
        UIApplication.shared.applicationState == .background
        #else
        false
        #endif
    }

    /// Forgets a record's rate, and its last progress time so the next
    /// progress shows at once.
    func clearRate(_ id: String) {
        rateWatches[id]?.task.cancel()
        rateWatches[id] = nil
        rateSamples[id] = nil
        transferRates[id] = nil
        progressPublishedAt[id] = nil
    }

    // MARK: Finished

    func transferFinished(task: Int, staged: URL, status: Int, tag: DownloadTaskTag?) {
        intentionalCancels.remove(task)
        guard let id = recordId(forTask: task, tag: tag), var record = file.records[id] else {
            if let other = belongsToAnotherScope(tag), let tag {
                otherScopeFinished(task: task, staged: staged, status: status, tag: tag, scope: other)
            } else {
                DownloadEngine.Disk.remove(staged)
            }
            return
        }
        clearRate(id)
        let name = DownloadEngine.Disk.mediaFileName(container: record.container)
        guard let destination = fileURL(named: name, forRecord: id) else {
            DownloadEngine.Disk.remove(staged)
            return
        }
        do {
            try DownloadEngine.Disk.move(staged, to: destination)
        } catch {
            // The staged file stays in staging; no failure notice is posted.
            DownloadEngine.log.error("Couldn't move a finished download into place: \(error.localizedDescription, privacy: .private)")
            record.localStatus = .failed
            record.lastError = "move_failed"
            record.taskIdentifier = nil
            file.records[id] = record
            persist()
            report(record, stage: .saving, status: nil, urlErrorCode: nil, error: "move_failed")
            runQueue()
            return
        }
        let finishedAt = Date()
        record.localStatus = .completed
        record.forgetNetworkChoice()
        record.mediaFilename = name
        record.downloadedAt = finishedAt
        record.taskIdentifier = nil
        record.lastError = nil
        let onDisk = DownloadEngine.Disk.fileSize(at: destination)
        if onDisk > 0 { record.fileSize = onDisk }
        record.bytesDownloaded = record.fileSize
        file.records[id] = record
        persist()
        #if os(iOS)
        DownloadEngine.Alerts.completed(record, owner: currentScope)
        #endif
        // Not pinned; reconcile reports it again if this one is lost.
        let revision = record.revision
        Task {
            try? await VividAPI.shared.patchDownloadStatus(id: id, status: "completed", revision: revision, updatedAt: finishedAt)
        }
        runQueue()
        refreshStorageUsage()
        Task { if monitorsOnDevice { enforceDeviceRetention() } else { enforceRetention() } }
    }

    // MARK: Failed

    func transferFailed(task: Int, status: Int?, resumeData: Data?, message: String, urlErrorCode: Int?,
                        tag: DownloadTaskTag?) {
        // A pause, delete, sign-out or replaced file.
        if intentionalCancels.remove(task) != nil { return }
        guard let id = recordId(forTask: task, tag: tag), var record = file.records[id] else {
            if let other = belongsToAnotherScope(tag), let tag {
                otherScopeFailed(task: task, status: status, resumeData: resumeData, message: message,
                                 urlErrorCode: urlErrorCode, tag: tag, scope: other)
            }
            return
        }
        record.taskIdentifier = nil
        let moved = progressPublishedAt[id] != nil
        clearRate(id)
        switch status {
        case 409?:
            file.records[id] = record
            resolveConflict(id, stage: .transfer)
        case let refused? where refused == 404 || refused == 403:
            record.localStatus = .failed
            record.lastError = refused == 404 ? "not_found" : "forbidden"
            file.records[id] = record
            persist()
            notifyFailure(of: record)
            report(record, stage: .transfer, status: refused, urlErrorCode: nil, error: "http")
            runQueue()
        case 401?:
            if record.retryCount < 4 {
                record.retryCount += 1
                file.records[id] = record
                scheduleRetry(id, resumeData: nil, refreshesSignIn: true)
                return
            }
            record.localStatus = .failed
            record.lastError = "unauthorized"
            file.records[id] = record
            persist()
            notifyFailure(of: record)
            report(record, stage: .transfer, status: 401, urlErrorCode: nil, error: "http")
            runQueue()
        default:
            // Saved for a relaunch before the retry, and for the person's own
            // Retry once these run out.
            if let resumeData, Self.keepsResumeData(urlErrorCode: urlErrorCode, moved: moved),
               let url = fileURL(named: DownloadEngine.Disk.resumeFileName, forRecord: id),
               (try? resumeData.write(to: url, options: .atomic)) != nil {
                record.resumeDataFilename = DownloadEngine.Disk.resumeFileName
            }
            if record.retryCount < 4 {
                record.retryCount += 1
                file.records[id] = record
                persist()
                scheduleRetry(id, resumeData: resumeData, refreshesSignIn: false)
                return
            }
            record.localStatus = .failed
            record.lastError = message
            file.records[id] = record
            persist()
            notifyFailure(of: record)
            let failedStatus = status.flatMap { (200...299).contains($0) ? nil : $0 }
            let token: String
            if failedStatus != nil {
                token = "http"
            } else if urlErrorCode != nil {
                token = "network"
            } else {
                token = message == "stage_failed" ? "stage_failed" : "other"
            }
            report(record, stage: .transfer, status: failedStatus, urlErrorCode: urlErrorCode, error: token)
            runQueue()
        }
    }

    /// Whether an interrupted transfer's resume data is saved. It continues at
    /// the address the transfer began with, so after a failure that can mean
    /// the address stopped answering, the download starts again at the one in
    /// use. Any other failure keeps it only when this transfer had received
    /// something (`moved`), so data that can't be used isn't tried for ever.
    static func keepsResumeData(urlErrorCode: Int?, moved: Bool) -> Bool {
        guard let urlErrorCode else { return moved }
        switch URLError.Code(rawValue: urlErrorCode) {
        case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed:
            return false
        case .cancelled, .networkConnectionLost, .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff,
             .callIsActive, .backgroundSessionWasDisconnected:
            // Cut short. Progress made while Vivid was closed isn't seen here.
            return true
        default:
            return moved
        }
    }

    // MARK: Another scope's transfers

    /// A transfer that finished after a server or profile switch is saved
    /// into its own scope's file instead of being thrown away. While that
    /// file can't be read, the finished video stays in staging.
    private func otherScopeFinished(task: Int, staged: URL, status: Int, tag: DownloadTaskTag, scope: DownloadScope) {
        enqueueStoreChange { [self] in
            guard var state = await store.loadForActivation(scope) else {
                holdUntilReadable(.finished(task: task, staged: staged, status: status, tag: tag))
                return
            }
            if currentScope == scope {
                redeliver(.finished(task: task, staged: staged, status: status, tag: tag))
                return
            }
            guard var record = state.records[tag.recordId], record.taskIdentifier == task else {
                DownloadEngine.Disk.remove(staged)
                return
            }
            let name = DownloadEngine.Disk.mediaFileName(container: record.container)
            let destination = DownloadEngine.Disk.file(name, scope: scope, downloadId: record.id)
            record.taskIdentifier = nil
            do {
                try DownloadEngine.Disk.move(staged, to: destination)
                record.localStatus = .completed
                record.forgetNetworkChoice()
                record.mediaFilename = name
                record.downloadedAt = Date()
                record.lastError = nil
                let onDisk = DownloadEngine.Disk.fileSize(at: destination)
                if onDisk > 0 { record.fileSize = onDisk }
                record.bytesDownloaded = record.fileSize
            } catch {
                DownloadEngine.Disk.remove(staged)
                record.localStatus = .queued
            }
            state.records[record.id] = record
            await store.save(state, to: scope)
            adoptIfBack(record, task: task, scope: scope)
        }
    }

    private func otherScopeFailed(task: Int, status: Int?, resumeData: Data?, message: String, urlErrorCode: Int?,
                                  tag: DownloadTaskTag, scope: DownloadScope) {
        enqueueStoreChange { [self] in
            guard var state = await store.loadForActivation(scope) else {
                holdUntilReadable(.failed(task: task, status: status, resumeData: resumeData, message: message,
                                          urlErrorCode: urlErrorCode, tag: tag))
                return
            }
            // Back in that scope already: the next reconcile queues it again.
            guard currentScope != scope, var record = state.records[tag.recordId], record.taskIdentifier == task else { return }
            record.taskIdentifier = nil
            record.transferLost()
            if let resumeData {
                let url = DownloadEngine.Disk.file(DownloadEngine.Disk.resumeFileName, scope: scope, downloadId: record.id)
                if (try? resumeData.write(to: url, options: .atomic)) != nil {
                    record.resumeDataFilename = DownloadEngine.Disk.resumeFileName
                }
            }
            state.records[record.id] = record
            await store.save(state, to: scope)
            adoptIfBack(record, task: task, scope: scope)
        }
    }

    /// When the app has switched back to that scope meanwhile, takes the
    /// saved record into the loaded state.
    private func adoptIfBack(_ record: DownloadRecord, task: Int, scope: DownloadScope) {
        guard currentScope == scope, file.records[record.id]?.taskIdentifier == task else { return }
        file.records[record.id] = record
        persist()
        runQueue()
    }

    // MARK: Pause, resume and retry

    func pauseTransfer(recordId id: String) {
        guard var record = file.records[id], record.localStatus == .downloading else { return }
        guard let task = record.taskIdentifier else {
            // Waiting out a retry delay.
            retryTimers[id]?.task.cancel()
            retryTimers[id] = nil
            record.localStatus = .paused
            file.records[id] = record
            clearRate(id)
            persist()
            runQueue()
            return
        }
        intentionalCancels.insert(task)
        pausePending.insert(id)
        // The task identifier stays until the pause finishes, so a transfer
        // that completes meanwhile still completes the record.
        record.localStatus = .paused
        file.records[id] = record
        clearRate(id)
        persist()
        Task { @MainActor in
            let data = await transfers.pause(task)
            finishPause(id, resumeData: data)
        }
        runQueue()
    }

    private func finishPause(_ id: String, resumeData: Data?) {
        pausePending.remove(id)
        let resumes = resumeRequested.remove(id) != nil
        guard var record = file.records[id], record.localStatus == .paused else { return }
        record.taskIdentifier = nil
        if let resumeData, let url = fileURL(named: DownloadEngine.Disk.resumeFileName, forRecord: id) {
            try? resumeData.write(to: url, options: .atomic)
            record.resumeDataFilename = DownloadEngine.Disk.resumeFileName
        }
        if resumes { record.localStatus = .queued }
        file.records[id] = record
        persist()
        if resumes { runQueue() }
    }

    func resumeTransfer(recordId id: String) {
        guard var record = file.records[id], record.localStatus == .paused else { return }
        if pausePending.contains(id) {
            // The resume data being captured is used.
            resumeRequested.insert(id)
            return
        }
        record.localStatus = .queued
        record.lastError = nil
        file.records[id] = record
        persist()
        runQueue()
    }

    func retryFailed(recordId id: String) {
        guard file.retryFailed(recordId: id) else { return }
        persist()
        runQueue()
    }

    // MARK: Waiting for Wi-Fi

    /// Download over Wi-Fi Only is what holds this download: it's with the
    /// system, and the device is on mobile data.
    func isWaitingForWiFi(_ record: DownloadRecord) -> Bool {
        record.waitsForWiFi(isOnMobileData: isOnMobileData(), isOnCellular: isOnCellular(),
                            isMoving: transferRates[record.id] != nil, wifiOnly: DownloadSettings.shared.wifiOnlyTransfers)
    }

    /// What Use Mobile Data would throw away, and the transfer and file it
    /// was asked about. A yes counts for that one alone.
    struct MobileDataQuestion: Codable, Hashable, Sendable {
        let bytes: Int64
        let task: Int?
        let revision: Int?
        let mediaFileId: Int
        let quality: String

        init(bytes: Int64, record: DownloadRecord) {
            self.bytes = bytes
            task = record.taskIdentifier
            revision = record.revision
            mediaFileId = record.mediaFileId
            quality = record.format
        }

        func isAbout(_ record: DownloadRecord) -> Bool { self == Self(bytes: bytes, record: record) }
    }

    /// Lets one waiting download use mobile data until it finishes. What has
    /// arrived can't continue under the new rule, so when there is any, or
    /// more than `answered` agreed to, nothing changes and the answer is what
    /// to ask. Nil when there's nothing to ask, which includes Wi-Fi coming
    /// back, or the server replacing the file, while they were choosing.
    @discardableResult
    func useMobileData(recordId id: String, answered: MobileDataQuestion? = nil) async -> MobileDataQuestion? {
        guard let record = file.records[id], isWaitingForWiFi(record), answered?.isAbout(record) != false else { return nil }
        let generation = self.generation
        let live = await liveTransfer(self, record)
        guard generation == self.generation, let now = file.records[id], isWaitingForWiFi(now),
              MobileDataQuestion(bytes: 0, record: record).isAbout(now) else { return nil }
        // The record can be behind: progress made while Vivid was away or
        // another profile was in use isn't noted.
        let received = max(now.bytesDownloaded, live?.bytes ?? 0)
        let question = MobileDataQuestion(bytes: received, record: now)
        guard received <= answered?.bytes ?? 0 else { return question }
        file.records[id]?.usesMobileData = true
        // One that can't be found has finished or gone, and its number may be
        // another download's by now. The choice is kept for the next
        // reconcile, which settles it.
        guard live != nil else {
            persist()
            return nil
        }
        guard downloadsEnabled, !serverLostDownloads else {
            file.records[id]?.mobileDataWhenBack = question
            // An earlier version didn't note the rule, and without it the
            // choice alone would say this isn't waiting any more.
            if let rule = live?.rule { file.records[id]?.take(rule) }
            persist()
            return nil
        }
        handOverAgain(id)
        return nil
    }

    /// The server has just said it offers downloads. Use Mobile Data chosen
    /// while it didn't was put off till now.
    func useMobileDataChosenEarlier() {
        guard downloadsEnabled else { return }
        let chosen = file.records.compactMapValues(\.mobileDataWhenBack)
        guard !chosen.isEmpty else { return }
        Task { for (id, question) in chosen { await useMobileData(recordId: id, answered: question) } }
    }

    /// With Download over Wi-Fi Only off, hands over again the transfers still
    /// waiting for Wi-Fi: the system keeps each to the rule it was handed over
    /// with. One that has part of its file keeps it and goes on waiting,
    /// unless the person picks Use Mobile Data for it. Runs when the setting
    /// is turned off, and when mobile data, the server or the profile's list
    /// arrives. One change of network can bring several of those at once, so
    /// calls made before a look begins share it, and any made during one are
    /// answered by a single look after it.
    func followWiFiOnlyTurnedOff() {
        guard wifiOnlyIsOff(self) else { return }
        wantsWiFiOnlyLook = true
        guard wifiOnlyLook == nil else { return }
        wifiOnlyLook = Task {
            while wantsWiFiOnlyLook {
                wantsWiFiOnlyLook = false
                // The setting or the profile can have changed since.
                if wifiOnlyIsOff(self) { await startAgainWhatWaitsForWiFi() }
            }
            wifiOnlyLook = nil
        }
    }

    func startAgainWhatWaitsForWiFi() async {
        func waits(_ record: DownloadRecord) -> Bool {
            record.waitsForWiFi(isOnMobileData: isOnMobileData(), isOnCellular: isOnCellular(),
                                isMoving: transferRates[record.id] != nil, wifiOnly: true)
        }
        let generation = self.generation
        for record in file.records.values where waits(record)
            && (record.bytesDownloaded <= 0 || record.isWiFiOnlyTransfer == nil) {
            // A transfer that can't be found is left to the next reconcile.
            guard let live = await liveTransfer(self, record), generation == self.generation,
                  let now = file.records[record.id], now.taskIdentifier == record.taskIdentifier else { continue }
            // An earlier version didn't note the rule, and the setting no
            // longer tells.
            if now.isWiFiOnlyTransfer == nil {
                file.records[record.id]?.take(live.rule)
                persist()
            }
            guard live.rule != .any, live.bytes <= 0, now.bytesDownloaded <= 0, waits(now), downloadsEnabled,
                  !serverLostDownloads, isServerReachable() else { continue }
            handOverAgain(record.id)
        }
    }

    /// Starts a transfer again from the beginning. What it had can only
    /// continue under the rule it was first handed over with. The caller has
    /// just found the transfer, as stopping it goes by its number alone.
    private func handOverAgain(_ id: String) {
        guard var record = file.records[id] else { return }
        stopWork(on: record)
        if let name = record.resumeDataFilename, let saved = fileURL(named: name, forRecord: id) {
            DownloadEngine.Disk.remove(saved)
        }
        record.resumeDataFilename = nil
        record.taskIdentifier = nil
        record.bytesDownloaded = 0
        record.localStatus = .queued
        // Its place under the series' storage limit was its already. Queued
        // like the rest, it could lose that to another and never start.
        record.keepsPlace = true
        file.records[id] = record
        clearRate(id)
        persist()
        runQueue()
    }

    // MARK: Deleting

    func remove(recordId id: String) {
        guard let record = file.records[id] else { return }
        stopWork(on: record)
        file.records[id] = nil
        clearRate(id)
        persist()
        deleteFolder(ofRecord: id)
        deleteServerRows([id])
        runQueue()
        refreshStorageUsage()
        nudgeWaitingDownloads()
    }

    func deleteDownload(forContentId contentId: String) {
        guard let record = record(forContentId: contentId) else { return }
        remove(recordId: record.id)
    }

    func remove(recordIds ids: [String]) {
        var state = file
        var removedAny = false
        for id in ids {
            guard let record = state.records[id] else { continue }
            stopWork(on: record)
            state.records[id] = nil
            clearRate(id)
            deleteFolder(ofRecord: id)
            removedAny = true
        }
        guard removedAny else { return }
        file = state
        persist()
        deleteServerRows(ids)
        runQueue()
        refreshStorageUsage()
        nudgeWaitingDownloads()
    }

    /// Cancels the series' waiting episodes and unfinished downloads.
    /// Finished episodes stay.
    func cancelUnfinished(inSeries seriesId: String) {
        cancelWaiting(seriesId: seriesId)
        remove(recordIds: unfinishedRecords(inSeries: seriesId).map(\.id))
    }

    /// Cancels every waiting episode and unfinished download. Finished
    /// downloads stay.
    func cancelEveryUnfinished() {
        cancelAllWaiting()
        remove(recordIds: unfinishedRecords.map(\.id))
    }

    /// Cancels the record's preparation, transfer and retry timer.
    private func stopWork(on record: DownloadRecord) {
        preparations[record.id]?.task.cancel()
        preparations[record.id] = nil
        if let task = record.taskIdentifier {
            intentionalCancels.insert(task)
            Task { await transfers.cancel(task) }
        }
        retryTimers[record.id]?.task.cancel()
        retryTimers[record.id] = nil
    }

    // MARK: Server rows

    /// Deletes the rows on the server with this scope's own sign-in. Ids
    /// wait in the scope file until the server has them gone.
    private func deleteServerRows(_ ids: [String]) {
        guard currentScope != nil, !ids.isEmpty else { return }
        deletedSinceDeactivation.formUnion(ids)
        var pending = Set(file.pendingServerDeletes ?? [])
        pending.formUnion(ids)
        file.pendingServerDeletes = Array(pending)
        persist()
        flushServerDeletes()
    }

    /// A repeated delete gets 404, which counts as deleted, unless the server
    /// is answering everything that way.
    func flushServerDeletes() {
        guard !serverLostDownloads else { return }
        Task { @MainActor in
            guard let scope = currentScope, let identity = await scopeIdentity() else { return }
            var deleted: Set<String> = []
            for id in file.pendingServerDeletes ?? [] {
                do {
                    try await VividAPI.shared.deleteDownloadRow(id: id, auth: identity)
                    deleted.insert(id)
                } catch let error as HTTPError where error.statusCode == 404 {
                    deleted.insert(id)
                } catch {}
            }
            guard !deleted.isEmpty, currentScope == scope else { return }
            let remaining = (file.pendingServerDeletes ?? []).filter { !deleted.contains($0) }
            file.pendingServerDeletes = remaining.isEmpty ? nil : remaining
            persist()
        }
    }
}
