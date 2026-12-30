import Foundation

// MARK: - Scope and errors

/// The server and profile a set of downloads belongs to.
struct DownloadScope: Hashable, Sendable {
    let serverId: String
    let profileId: String

    /// The active server and the profile id as saved at this moment, read
    /// without suspending. Nil when either is missing.
    @MainActor static func activeNow(defaults: SharedDefaults = .shared) -> DownloadScope? {
        guard let serverId = ServerRegistry.shared.activeServerId, !serverId.isEmpty,
              let profileId = defaults.string(forKey: SharedStorage.profileIdKey), !profileId.isEmpty else { return nil }
        return DownloadScope(serverId: serverId, profileId: profileId)
    }

    /// The active server and the token store's profile, empty when absent.
    @MainActor static func current() async -> DownloadScope {
        let serverId = ServerRegistry.shared.activeServerId ?? ""
        let profileId = await TokenStore.shared.getProfileId() ?? ""
        return DownloadScope(serverId: serverId, profileId: profileId)
    }
}

enum DownloadError: LocalizedError {
    case unavailable
    case fileURLUnavailable
    case emptyRegistrationResponse
    case registrationAlreadyInFlight
    case scopeChangedDuringRegistration

    var errorDescription: String? {
        switch self {
        case .unavailable: String(localized: "Downloads aren't available for this profile.")
        case .fileURLUnavailable: String(localized: "Could not resolve the download URL.")
        case .emptyRegistrationResponse: String(localized: "The server didn't create a download.")
        case .registrationAlreadyInFlight: String(localized: "This download is already being prepared.")
        case .scopeChangedDuringRegistration: String(localized: "The active profile changed before the download could start.")
        }
    }

    /// Silo's refusal while the account already has as many downloads in
    /// progress as it may. Only this sends episodes to the waiting list.
    static func isAccountLimit(_ error: Error) -> Bool {
        guard case let .http(statusCode, body)? = error as? HTTPError, statusCode == 429, let body else { return false }
        let text = body.lowercased()
        return text.contains("download_limit_exceeded") || text.contains("concurrent download limit")
    }
}

// MARK: - Records

/// Where one download is on this device. The server's own status is kept
/// separately on the record.
enum LocalDownloadStatus: String, Codable, Sendable {
    case registering
    case preparing
    case queued
    case downloading
    case paused
    case fetchingAssets
    case completed
    case failed
    case revoked
    case waiting

    var isActive: Bool {
        switch self {
        case .registering, .preparing, .queued, .downloading, .paused, .fetchingAssets, .waiting: true
        case .completed, .failed, .revoked: false
        }
    }
}

/// One managed download. Every field is saved in `store.json`; file names are
/// relative to the download's folder, because the app container moves.
struct DownloadRecord: Codable, Identifiable, Hashable, Sendable {
    let id: String
    var contentId: String
    let episodeId: String?
    var batchId: String? = nil
    var mediaFileId: Int
    var format: String
    var effectiveQuality: String? = nil
    var deliveryFormat: String? = nil
    var targetBitrateKbps: Int? = nil
    var revision: Int? = nil
    var serverStatus: String
    var localStatus: LocalDownloadStatus
    var fileSize: Int64
    var bytesDownloaded: Int64
    var mediaFilename: String? = nil
    var manifestFilename: String? = nil
    var posterFilename: String? = nil
    var backdropFilename: String? = nil
    var logoFilename: String? = nil
    /// Subtitle fetch URL to saved file name.
    var subtitleFilenames: [String: String] = [:]
    var resumeDataFilename: String? = nil
    var subtitlesChecked: Bool? = nil
    var artworkChecked: Bool? = nil
    var title: String? = nil
    var subtitle: String? = nil
    var type: String? = nil
    var seriesId: String? = nil
    var seriesTitle: String? = nil
    var seasonNumber: Int? = nil
    var episodeNumber: Int? = nil
    var posterThumbhash: String? = nil
    var preferredPosterPath: String? = nil
    var preparation: DownloadPreparationStatus? = nil
    var container: String? = nil
    var stableIdentity: OfflineManifest.StableIdentity? = nil
    /// The edition the saved manifest names, as `PlaybackEditions` groups it,
    /// else the one the title's page listed when the download was asked for:
    /// Silo's manifests name none. Nil when neither did.
    var edition: String? = nil
    /// The name of the film's cut, such as "Extended", as its page listed it
    /// when the download was asked for. Nil for a film with one cut, an
    /// episode, a file replaced since, and downloads from before it was saved.
    var editionName: String? = nil
    /// The copy's own length in seconds, from the saved manifest, or 0 when
    /// that gives none. Nil until the manifest has been read for it.
    var duration: Double? = nil
    var registeredAt: Date
    /// When the server last replaced the file under this download. Nil when it
    /// never has, or did before this was saved.
    var replacedAt: Date? = nil
    var downloadedAt: Date? = nil
    /// A token, an `HTTP <status>` text or an error description. Never sent.
    var lastError: String? = nil
    var retryCount: Int = 0
    var taskIdentifier: Int? = nil
    /// The person chose Use Mobile Data for this download, whatever Download
    /// over Wi-Fi Only says. Cleared once it finishes.
    var usesMobileData: Bool? = nil
    /// Use Mobile Data was chosen while the server had stopped offering
    /// downloads, so it waits for them. Saved, as the profile can change or
    /// Vivid close first. Cleared once the download is handed over again.
    var mobileDataWhenBack: DownloadManager.MobileDataQuestion? = nil
    /// The transfer was handed over for Wi-Fi only. Nil before one is, and for
    /// one an earlier version started.
    var isWiFiOnlyTransfer: Bool? = nil
    /// Wi-Fi only as earlier versions meant it: a Personal Hotspot and Low
    /// Data Mode are allowed.
    var allowsHotspot: Bool? = nil
    /// Waits to be handed over again, and keeps the place it had under its
    /// series' storage limit. Cleared once it is.
    var keepsPlace: Bool? = nil

    /// The transfer is with the system, which holds it because it may only
    /// use Wi-Fi and the device is on mobile data. One from an earlier
    /// version is held on cellular alone.
    func waitsForWiFi(isOnMobileData: Bool, isOnCellular: Bool, isMoving: Bool, wifiOnly: Bool) -> Bool {
        guard isOnMobileData, !isMoving, localStatus == .downloading, taskIdentifier != nil else { return false }
        guard let isWiFiOnlyTransfer else { return wifiOnly && usesMobileData != true && isOnCellular }
        return isWiFiOnlyTransfer && (allowsHotspot != true || isOnCellular)
    }

    mutating func take(_ rule: DownloadEngine.Transfers.NetworkRule) {
        isWiFiOnlyTransfer = rule != .any
        allowsHotspot = rule == .notCellular ? true : nil
    }

    /// Counts towards its series' storage limit.
    var hasPlaceInSeries: Bool {
        switch localStatus {
        case .completed, .downloading, .fetchingAssets, .paused: true
        case .queued: keepsPlace == true
        default: false
        }
    }

    /// The transfer's network choices end with it.
    mutating func forgetNetworkChoice() {
        usesMobileData = nil
        mobileDataWhenBack = nil
        isWiFiOnlyTransfer = nil
        allowsHotspot = nil
        keepsPlace = nil
    }

    var isPlayableOffline: Bool {
        (localStatus == .completed || localStatus == .revoked) && mediaFilename != nil
    }

    /// The `lastError` of a download an earlier version marked revoked with
    /// no file. It waits for Retry.
    static let uncheckedConflict = "conflict_unchecked"

    /// Names the cut of the file the server chose, which with Auto is only
    /// known from its row. A page that lists no files says nothing new.
    mutating func nameEdition(from versions: [FileVersion]) {
        guard !versions.isEmpty else { return }
        let name = PlaybackEditions.name(ofFile: mediaFileId, in: versions)
        if name != nil { edition = PlaybackEditions.edition(owning: mediaFileId, in: versions)?.id }
        // Downloads names only a film's cut.
        editionName = type == "episode" ? nil : name
    }

    /// A film's year, then its cut when it has more than one.
    var filmDetail: String? {
        guard let editionName, !editionName.isEmpty else { return subtitle }
        guard let subtitle, !subtitle.isEmpty else { return editionName }
        return "\(subtitle) · \(editionName)"
    }

    /// The server revoked this download. A copy already on the device stays
    /// playable; without one there's nothing to keep, so it failed.
    mutating func markRevoked() {
        serverStatus = "revoked"
        if mediaFilename != nil {
            localStatus = .revoked
        } else {
            localStatus = .failed
            lastError = "revoked"
        }
    }

    /// Earlier versions took any conflict for a revocation, so an unfinished
    /// download showed as downloaded with nothing to play. One whose transfer
    /// was still running when it was marked goes back to it.
    mutating func reopenUncheckedConflict() {
        guard localStatus == .revoked, mediaFilename == nil else { return }
        localStatus = taskIdentifier == nil ? .failed : .downloading
        lastError = Self.uncheckedConflict
        retryCount = 0
    }

    /// The `lastError` of a finished download whose video is gone.
    static let missingMedia = "media_missing"

    /// The video is gone from the device, so the download failed and Retry
    /// fetches it again. The rest of the record and its other files stay.
    mutating func mediaWentMissing() {
        mediaFilename = nil
        subtitlesChecked = nil
        bytesDownloaded = 0
        localStatus = .failed
        lastError = Self.missingMedia
    }

    /// Follows the server's row. A reopened download
    /// never starts by itself: it shows what the server says, and waits for
    /// Retry once the file is ready.
    mutating func follow(serverStatus status: String) {
        let reopened = lastError == Self.uncheckedConflict
        switch status {
        case "ready", "downloading", "completed":
            if reopened {
                if localStatus == .preparing { localStatus = .failed }
            } else if status == "ready", localStatus == .preparing || localStatus == .registering {
                localStatus = .queued
            } else if localStatus == .registering, mediaFilename == nil {
                // The server has it as fetched, but this device has no video,
                // as after a restore from a backup.
                mediaWentMissing()
            }
        case "preparing":
            if reopened, localStatus == .failed { localStatus = .preparing }
        case "revoked":
            // A transfer still running either finishes, and its file is kept,
            // or is refused and the server is asked why. Failing it now would
            // offer Retry beside it.
            if localStatus == .completed || (taskIdentifier == nil && (localStatus.isActive || reopened)) { markRevoked() }
        case "failed":
            // One whose video is gone keeps that reason until Retry.
            guard localStatus != .completed, lastError != Self.missingMedia else { return }
            localStatus = .failed
            lastError = "server_failed"
        default:
            break
        }
    }

    /// The server has a newer revision. A reopened download, or one whose
    /// video is gone, still waits for Retry.
    mutating func startOver(as status: LocalDownloadStatus) {
        let waits = lastError == Self.uncheckedConflict || lastError == Self.missingMedia
        localStatus = waits ? .failed : status
        if !waits { lastError = nil }
    }

    /// The system no longer has this download's transfer.
    mutating func transferLost() {
        localStatus = lastError == Self.uncheckedConflict ? .failed : .queued
    }

    /// The id progress and badges use: the episode, else the item itself.
    var leafMediaItemId: String { episodeId ?? contentId }

    var progressFraction: Double {
        guard fileSize > 0 else { return 0 }
        return min(max(Double(bytesDownloaded) / Double(fileSize), 0), 1)
    }
}

/// An episode Silo turned away while the account was at its limit.
struct WaitingDownload: Codable, Hashable, Sendable, Identifiable {
    let id: String
    let seriesId: String
    let title: String?
    let subtitle: String?
    let seriesTitle: String?
    let seasonNumber: Int?
    let episodeNumber: Int?
    let posterThumbhash: String?
    let preferredPosterPath: String?
    let fileId: Int?
    let quality: String
    let queuedAt: Date

    /// The episode as a row of the in-progress list.
    var displayRecord: DownloadRecord {
        DownloadRecord(
            id: "waiting-\(id)", contentId: seriesId, episodeId: id, batchId: nil, mediaFileId: fileId ?? 0,
            format: quality, serverStatus: "waiting", localStatus: .waiting, fileSize: 0, bytesDownloaded: 0,
            title: title, subtitle: subtitle, type: "episode", seriesId: seriesId, seriesTitle: seriesTitle,
            seasonNumber: seasonNumber, episodeNumber: episodeNumber, posterThumbhash: posterThumbhash,
            preferredPosterPath: preferredPosterPath, registeredAt: queuedAt
        )
    }
}

// MARK: - Mirrors and progress

/// The saved copy of one series monitoring subscription: Silo's, mirrored
/// from the server, or an Emby or Jellyfin rule that only exists here.
struct MonitoredSeries: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let seriesId: String
    var seriesTitle: String?
    var mode: String
    var targetSeason: Int?
    var seasonNumbers: [Int]?
    var deleteWatched: Bool
    var maxStorageBytes: Int64
    var active: Bool
    /// How many unwatched episodes the device rule keeps downloaded. Nil on
    /// Silo's subscriptions.
    var keepUnwatched: Int? = nil
    /// The `DownloadFormat` a device rule downloads. Nil is Original, which is
    /// also what an earlier version takes a rule for.
    var quality: String? = nil

    /// The rule as the Downloads tab names it.
    var ruleTitle: String {
        if mode == MonitoringRule.nextUnwatched.rawValue, let keepUnwatched {
            return String(localized: "Next \(keepUnwatched) Unwatched Episodes",
                          comment: "A series monitoring rule, for example Next 3 Unwatched Episodes")
        }
        return MonitoringRule(rawValue: mode)?.title ?? mode
    }
}

/// The local watch progress of one media item.
struct SavedProgress: Codable, Sendable {
    var position: Double
    var duration: Double
    var completed: Bool
    var updatedAt: Date
}

extension DownloadEngine {
    /// Offline progress waiting to be sent. At most one per media item.
    struct QueuedProgress: Codable, Hashable, Sendable {
        var id: UUID
        var mediaItemId: String
        var position: Double
        var duration: Double
        var updatedAt: Date
        var attempts: Int
        /// Set when the position was accepted but marking the item watched failed.
        var positionSent: Bool?
        /// Older events use the saved completion state until replaced or sent.
        var needsWatchedWrite: Bool?
        /// Set when this event's own viewing finished the title, rather than
        /// carrying a watched write over from the entry it replaced. A sync of
        /// the older entry can't clear it.
        var finishedThisViewing: Bool?
        /// The event whose viewing earned the watched write, when this one
        /// only carries it over. Nil means the event itself.
        var watchedWriteOwner: UUID?
        /// When the title was really finished here, once `position` holds a
        /// newer place the server had, to put back after the watched mark.
        /// Saved, so a sync cut off in between still knows both.
        var earlierFinish: Date?

        /// A sync only settles the watched write of the viewing it sent.
        var watchedWriteID: UUID { watchedWriteOwner ?? id }
    }

    /// Silo's progress generation, kept as the server sends it.
    enum SnapshotGeneration: Codable, Hashable, Sendable {
        case number(Int64)
        case text(String)

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let number = try? container.decode(Int64.self) {
                self = .number(number)
            } else {
                self = .text(try container.decode(String.self))
            }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .number(let number): try container.encode(number)
            case .text(let text): try container.encode(text)
            }
        }
    }

    /// One page of Silo's full progress snapshot.
    struct SnapshotPage: Codable, Sendable {
        struct Paging: Codable, Sendable {
            let hasMore: Bool
            let nextCursor: String?
        }

        let snapshotId: String
        let installationId: String
        let accountId: String
        let profileId: String
        let generation: SnapshotGeneration
        let mode: String
        let capturedAt: Date
        let expiresAt: Date
        let itemCount: Int
        let items: [ProgressPullItem]
        let page: Paging
        let complete: Bool
        let completionToken: String?
    }

    /// A snapshot being gathered, saved so a retry reuses its request id.
    struct SnapshotStage: Codable, Sendable {
        let requestId: String
        let createdAt: Date
        let installationId: String
        let accountId: String
        let profileId: String
        let generation: SnapshotGeneration
        var page: SnapshotPage?
        var items: [String: ProgressPullItem]
    }
}

// MARK: - The scope file

/// One scope's saved state, `store.json`.
struct DownloadStoreFile: Codable, Sendable {
    var version: Int
    var records: [String: DownloadRecord]
    var subscriptions: [MonitoredSeries]
    var capability: DownloadCapability?
    var capabilityFetchedAt: Date?
    var progressQueue: [DownloadEngine.QueuedProgress]
    var progressCursor: String?
    var localProgress: [String: SavedProgress]
    var progressBootstrap: DownloadEngine.SnapshotStage?
    var pendingServerDeletes: [String]?
    var waitingDownloads: [WaitingDownload]? = nil
    /// The server took viewing sent after an outage, and what it has now
    /// hasn't been read back.
    var owesPlaces: Bool? = nil

    /// Keep the rows so reconciliation cannot rediscover them as new
    /// downloads. Only an explicit resume should start them again.
    mutating func stopForSignOut() -> Set<Int> {
        var tasks = Set<Int>()
        for (id, var record) in records where record.localStatus.isActive {
            if let task = record.taskIdentifier { tasks.insert(task) }
            record.taskIdentifier = nil
            record.localStatus = .paused
            records[id] = record
        }
        waitingDownloads = nil
        return tasks
    }

    /// The person asked for a failed download again. False when it isn't one.
    mutating func retryFailed(recordId id: String) -> Bool {
        guard var record = records[id], record.localStatus == .failed else { return false }
        record.localStatus = .queued
        record.retryCount = 0
        record.lastError = nil
        // Another episode can have had the room since it failed.
        record.keepsPlace = nil
        records[id] = record
        return true
    }

    /// Every finished download's video, by download id.
    var savedVideos: [String: String] {
        records.filter(\.value.isPlayableOffline).compactMapValues(\.mediaFilename)
    }

    /// The state with these videos' downloads failed, or nil when nothing
    /// changes. Each must still be the record's video and still be gone.
    func markingMissingMedia(_ videos: [String: String],
                             stillMissing: ([String: String]) -> [String: String]) -> DownloadStoreFile? {
        let saved = savedVideos
        let current = videos.filter { saved[$0.key] == $0.value }
        guard !current.isEmpty else { return nil }
        let gone = stillMissing(current)
        guard !gone.isEmpty else { return nil }
        var state = self
        for id in gone.keys {
            state.records[id]?.mediaWentMissing()
            // Retry fetches only the subtitle files without a saved name.
            let subtitles = records[id]?.subtitleFilenames ?? [:]
            state.records[id]?.subtitleFilenames = subtitles.filter { stillMissing([id: $0.value]).isEmpty }
        }
        return state
    }

    enum CodingKeys: String, CodingKey {
        case version, records, subscriptions, capability, capabilityFetchedAt, progressQueue, progressCursor
        case localProgress, progressBootstrap, pendingServerDeletes, waitingDownloads, owesPlaces
    }

    static let empty = DownloadStoreFile(
        version: 1, records: [:], subscriptions: [], capability: nil, capabilityFetchedAt: nil, progressQueue: [],
        progressCursor: nil, localProgress: [:], progressBootstrap: nil, pendingServerDeletes: nil
    )
}

extension DownloadStoreFile {
    /// Each record is read on its own: one that can't be read is skipped and
    /// logged, and the rest are kept, so the next save keeps them too.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        let entries = try container.nestedContainer(keyedBy: DownloadEngine.AnyKey.self, forKey: .records)
        var records: [String: DownloadRecord] = [:]
        for key in entries.allKeys {
            do {
                var record = try entries.decode(DownloadRecord.self, forKey: key)
                record.reopenUncheckedConflict()
                records[key.stringValue] = record
            } catch {
                DownloadEngine.log.error("Skipped a download record that couldn't be read: \(String(describing: error), privacy: .private)")
            }
        }
        self.records = records
        subscriptions = try container.decode([MonitoredSeries].self, forKey: .subscriptions)
        capability = try container.decodeIfPresent(DownloadCapability.self, forKey: .capability)
        capabilityFetchedAt = try container.decodeIfPresent(Date.self, forKey: .capabilityFetchedAt)
        progressQueue = try container.decode([DownloadEngine.QueuedProgress].self, forKey: .progressQueue)
        progressCursor = try container.decodeIfPresent(String.self, forKey: .progressCursor)
        localProgress = try container.decode([String: SavedProgress].self, forKey: .localProgress)
        progressBootstrap = try container.decodeIfPresent(DownloadEngine.SnapshotStage.self, forKey: .progressBootstrap)
        pendingServerDeletes = try container.decodeIfPresent([String].self, forKey: .pendingServerDeletes)
        waitingDownloads = try container.decodeIfPresent([WaitingDownload].self, forKey: .waitingDownloads)
        owesPlaces = try container.decodeIfPresent(Bool.self, forKey: .owesPlaces)
    }
}

extension DownloadEngine {
    /// A coding key for objects whose keys are data, such as record ids.
    struct AnyKey: CodingKey {
        let stringValue: String
        let intValue: Int?

        init(stringValue: String) {
            self.stringValue = stringValue
            intValue = nil
        }

        init?(intValue: Int) {
            stringValue = String(intValue)
            self.intValue = intValue
        }
    }
}
