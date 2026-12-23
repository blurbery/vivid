import Foundation

/// The version a start is for, with the title's versions, so a downloaded
/// copy of another edition never plays in its place.
struct WantedVersion {
    let fileId: Int
    let versions: [FileVersion]

    /// The file itself, or another file of the same edition. A file that
    /// can't be placed in an edition doesn't count, unless the title has only
    /// one edition.
    func allows(downloadedFileId: Int) -> Bool {
        if downloadedFileId == fileId { return true }
        guard let edition = PlaybackEditions.edition(owning: fileId, in: versions) else { return false }
        return edition.versions.contains { $0.fileId == downloadedFileId }
            || PlaybackEditions.editions(from: versions).count == 1
    }
}

/// Lets a start from Home or a play link use the downloaded copy when the
/// server can't be reached. `scope` is the server and profile that asked, so
/// a start that fails after a switch never plays the next profile's copy.
struct DownloadStandIn: Equatable, Sendable {
    let scope: DownloadScope
    /// When the progress on the Home card was saved, if the server said.
    var cardSavedAt: Date? = nil

    /// The time on a Home card's progress, as the servers write it.
    static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }
}

/// Which downloaded copy can play when the server can't be reached. The one
/// place this is decided: for a detail page's Play and its error panel, for
/// Home and play links, and for a start the server never answered. The
/// closures are the app's own state; tests pass theirs.
struct DownloadedCopies: Sendable {
    /// What the app already knows. Reading it asks nothing of the server.
    var isServerReachable: @MainActor @Sendable () -> Bool
    /// Asks the server once more after a start it never answered, unless it
    /// is already known to be away.
    var isServerStillAway: @MainActor @Sendable () async -> Bool
    /// The server and profile in use at this moment.
    var activeScope: @MainActor @Sendable () -> DownloadScope?
    /// The server and profile whose downloads are in memory.
    var loadedScope: @MainActor @Sendable () -> DownloadScope?
    /// Reads the active profile's saved downloads from the device.
    var load: @MainActor @Sendable () async -> Void
    /// Who's watching is due, so nothing new may start.
    var isLocked: @MainActor @Sendable () -> Bool
    var records: @MainActor @Sendable () -> [DownloadRecord]
    var hasFiles: @MainActor @Sendable (DownloadRecord) -> Bool
    var savedProgress: @MainActor @Sendable (_ contentId: String) -> SavedProgress?
    /// The version a part-watched title was last played on, when the app has
    /// read its details.
    var lastWatchedVersion: @MainActor @Sendable (_ contentId: String) -> WantedVersion?

    /// The playable copy of exactly this movie or episode, belonging to the
    /// server and profile in use, with its files still on the device. A
    /// series ID finds nothing, and neither does a copy of another edition
    /// than `wanted`. The file asked for comes first, then the newest.
    @MainActor
    func copy(of contentId: String, wanted: WantedVersion? = nil) -> DownloadRecord? {
        guard let scope = loadedScope(), scope == activeScope() else { return nil }
        let copies = records().filter { record in
            record.isPlayableOffline && record.leafMediaItemId == contentId
                && wanted?.allows(downloadedFileId: record.mediaFileId) != false
        }
        let newestFirst = DownloadEngine.Shelf.newestFirst(copies)
        let ordered = newestFirst.filter { $0.mediaFileId == wanted?.fileId }
            + newestFirst.filter { $0.mediaFileId != wanted?.fileId }
        return ordered.first { hasFiles($0) }
    }

    /// The copy for a start that names no version, from Home or a play link.
    @MainActor
    func copyForStart(of contentId: String) -> DownloadRecord? {
        copy(of: contentId, wanted: lastWatchedVersion(contentId))
    }

    /// Where a copy started from a Home card resumes. Nil leaves it to the
    /// position saved with the download, which includes offline viewings the
    /// server hasn't heard of. The card's position counts only when nothing
    /// is saved or its progress is newer.
    @MainActor
    func resumePosition(of contentId: String, card: Double?, cardSavedAt: Date?) -> Double? {
        guard let card, card.isFinite, card > 0 else { return nil }
        guard let saved = savedProgress(contentId) else { return card }
        guard let cardSavedAt, cardSavedAt > saved.updatedAt else { return nil }
        return card
    }

    static let live = DownloadedCopies(
        isServerReachable: { ConnectionMonitor.shared.isServerReachable },
        isServerStillAway: {
            let monitor = ConnectionMonitor.shared
            guard monitor.isServerReachable else { return true }
            // Any reply in the meantime, an error status included, moves the
            // epoch on: the server is up.
            let epoch = monitor.failureEpoch
            let answered = await monitor.probeServer()
            return !answered && monitor.failureEpoch == epoch
        },
        activeScope: { DownloadScope.activeNow() },
        loadedScope: { DownloadManager.shared.loadedScope },
        load: { await DownloadManager.shared.activateScopeIfNeeded() },
        isLocked: {
            let awayTimeRanOut = ProfileLaunchPreferences.shared.requiresSelectionAfterBackground()
            #if os(iOS)
            return awayTimeRanOut || OpenPlayer.shared.linksWait
            #else
            return awayTimeRanOut
            #endif
        },
        records: { Array(DownloadManager.shared.file.records.values) },
        hasFiles: { DownloadManager.shared.hasPlayableFiles($0) },
        savedProgress: { DownloadManager.shared.savedProgress(for: $0) },
        lastWatchedVersion: { contentId in
            // The copy itself was watched last, and the server doesn't know yet.
            if DownloadManager.shared.file.progressQueue.contains(where: { $0.mediaItemId == contentId }) { return nil }
            let cache = ResponseCache.shared
            if let detail = cache.get(CacheKey.itemWatchDetail(contentId), as: WatchDetail.self),
               let fileId = detail.userData?.resumeFileId {
                return WantedVersion(fileId: fileId, versions: detail.versions)
            }
            if let detail = cache.get(CacheKey.itemDetail(contentId), as: ItemDetail.self),
               let fileId = detail.userData?.resumeFileId {
                return WantedVersion(fileId: fileId, versions: detail.versions ?? [])
            }
            return nil
        }
    )
}

#if os(iOS)
extension AppRouter {
    /// Plays a title the viewer started from Home or a play link. It streams,
    /// unless the server is known to be away and this profile has a playable
    /// copy of the same title on the device. Nothing is asked of the server
    /// first: when the app still believes a server that has gone, the player
    /// moves to the copy once the start gets no answer.
    @MainActor
    func presentPlayerOrDownload(
        contentId: String,
        cardPosition: Double? = nil,
        cardSavedAt: Date? = nil,
        prefersLastUsedVersion: Bool = false,
        posterURL: String? = nil,
        backdropURL: String? = nil,
        viewerStart: ViewerStartStamp?,
        copies: DownloadedCopies = .live,
        hasLoadedCopies: Bool = false
    ) {
        let scope = copies.activeScope()
        if let scope, !copies.isServerReachable() {
            if copies.loadedScope() != scope, !hasLoadedCopies {
                // Just opened or switched, with this profile's downloads still
                // being read from the device. A switch, a lock or another
                // player meanwhile ends this start.
                let playerBefore = presentedPlayer?.id
                Task {
                    await copies.load()
                    guard (appRouter ?? self).authState == .authenticated, copies.activeScope() == scope,
                          !copies.isLocked(), presentedPlayer?.id == playerBefore else { return }
                    presentPlayerOrDownload(
                        contentId: contentId, cardPosition: cardPosition, cardSavedAt: cardSavedAt,
                        prefersLastUsedVersion: prefersLastUsedVersion, posterURL: posterURL, backdropURL: backdropURL,
                        viewerStart: viewerStart, copies: copies, hasLoadedCopies: true
                    )
                }
                return
            }
            if let copy = copies.copyForStart(of: contentId) {
                presentOfflinePlayer(
                    downloadId: copy.id,
                    contentId: contentId,
                    resumePosition: copies.resumePosition(of: contentId, card: cardPosition, cardSavedAt: cardSavedAt),
                    viewerStart: viewerStart
                )
                return
            }
        }
        presentPlayer(
            contentId: contentId,
            cardPosition: cardPosition,
            prefersLastUsedVersion: prefersLastUsedVersion,
            posterURL: posterURL,
            backdropURL: backdropURL,
            viewerStart: viewerStart,
            downloadStandIn: scope.map { DownloadStandIn(scope: $0, cardSavedAt: cardSavedAt) }
        )
    }
}
#endif

extension PlayerViewModel {
    /// The copy that takes over a start from Home or a play link the server
    /// never answered. The app can still believe a server that has just gone,
    /// or not know yet, as when a widget opens it. Nil for any reply from the
    /// server, a refusal included, once the title has played, and after the
    /// server or profile that asked was left.
    func downloadedCopy(for request: LoadRequest, after error: Error) async -> DownloadRecord? {
        guard let standIn = request.downloadStandIn, request.offlineDownloadId == nil, !hasStartedPlayback,
              ErrorState(error).gotNoReply, downloadedCopies.activeScope() == standIn.scope,
              await downloadedCopies.isServerStillAway() else { return nil }
        if downloadedCopies.loadedScope() != standIn.scope { await downloadedCopies.load() }
        guard downloadedCopies.activeScope() == standIn.scope else { return nil }
        return downloadedCopies.copyForStart(of: request.contentId)
    }

    /// Plays `copy` in place of the start that failed, as if it had been
    /// asked for: same title, same `startOrigin`, and Retry stays on the copy.
    func playDownloadedCopy(_ copy: DownloadRecord, insteadOf request: LoadRequest, startOrigin: PlaybackStartOrigin) {
        Self.logger.info("The server didn't answer; playing the downloaded copy")
        attachPlaybackQueue(to: request.contentId, offline: true)
        beginFreshLoad(
            request: LoadRequest(
                contentId: request.contentId, preferredFileId: nil, preferredAudioTrackIndex: nil,
                preferredSubtitleTrackIndex: nil, preferredSidecarSubtitleTrackId: nil,
                startFromBeginning: request.startFromBeginning, offlineDownloadId: copy.id
            ),
            progressPosition: nil,
            resumePositionOverride: downloadedCopies.resumePosition(
                of: request.contentId, card: request.cardPosition, cardSavedAt: request.downloadStandIn?.cardSavedAt
            ),
            startOrigin: startOrigin
        )
    }
}
