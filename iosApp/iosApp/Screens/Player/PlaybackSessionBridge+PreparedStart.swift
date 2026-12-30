import Foundation
import OSLog

/// Preparing the next episode's start while Next Up shows, and handing it
/// to the start that follows. `PlaybackStartPreparation` says what may be
/// prepared and when it still applies.
extension PlaybackSessionBridge {
    // MARK: - Types

    /// Everything a session start is asked for.
    struct StartRequest: Equatable, Sendable {
        var contentId: String
        var preferredFileId: Int?
        /// The cut to choose the file from when `preferredFileId` names none.
        var edition: String? = nil
        /// What this device keeps about the title's cuts, and each series'.
        var rememberedEdition: EditionState.Remembered? = nil
        var seriesEditions: [String: String] = [:]
        var preferredAudioTrackIndex: Int?
        /// The file the track indexes were read from, when it isn't simply
        /// `preferredFileId`. Not used on Silo.
        var trackSourceFileId: Int? = nil
        var viewingAudioLanguage: String?
        /// The series or title that language was picked on.
        var viewingAudioSource: String? = nil
        var seriesAudio: [String: String] = [:]
        var preferredSubtitleTrackIndex: Int?
        var preferredProtocolV3SubtitleIndex: Int?
        var initialSubtitlePreferences: InitialProtocolV3SubtitlePreferences?
        var startFromBeginning: Bool
        /// A shuffled episode, which begins at 0 whatever cut is played.
        var isShuffled = false
        var resumePosition: Double?
        /// A Home card's position, used only when the item carries no progress.
        var cardPosition: Double? = nil
        var allowNearEndResume = false
        /// The viewer's own Play or Resume, which starts a little before the
        /// saved place (`ResumeStepBack`).
        var stepsBack = false
        var prefersLastUsedVersion = false
        var movieLimit: MoviePlaybackLimit? = nil
        var preferredQualityOverride: String?
        var carriedBandwidthCap: CarriedBandwidthCap?
        /// Stands in for the saved quality and cap. Nil uses those.
        var mobileDataQuality: SavedQuality? = nil
        var serverBurnInSubtitleIndex: Int?
        var handoff: DeviceHandoffSnapshot? = nil
        /// Set for a player that leaves no trace (`PlayerViewModel.leavesNoTrace`).
        var leavesNoTrace = false
    }

    /// The item a start is for, as each server describes it.
    enum StartMetadata: Sendable {
        case silo(WatchDetail)
        case emby(EmbyPlayback.Metadata)
        case jellyfin(JellyfinPlayback.Metadata)

        var detail: WatchDetail {
            switch self {
            case .silo(let detail): detail
            case .emby(let metadata): metadata.detail
            case .jellyfin(let metadata): metadata.detail
            }
        }

        /// Whether the server said where this viewer is, a position of zero
        /// included. Silo leaves the block out without progress. Emby and
        /// Jellyfin details always have one, so theirs is read from the item.
        var carriesProgress: Bool {
            switch self {
            case .silo(let detail): detail.userData != nil
            case .emby(let metadata): metadata.raw["UserData"] is [String: Any]
            case .jellyfin(let metadata): metadata.raw["UserData"] is [String: Any]
            }
        }
    }

    /// An Emby or Jellyfin PlaybackInfo answer and the choices it was
    /// negotiated for. Nothing has opened its stream or reported it.
    struct NegotiatedStart: Sendable {
        enum Playback: Sendable {
            case emby(EmbyPlayback)
            case jellyfin(JellyfinPlayback)
        }

        let key: PlaybackStartPreparation.DecisionKey
        let prepared: PreparedPlayback
        let playback: Playback
    }

    /// What Silo's start request is sent. The request itself allocates the
    /// server's session, so it only ever goes out from `startSession`.
    struct SiloStartPlan: Sendable {
        let detail: WatchDetail
        let version: FileVersion
        let profileId: String
        let quality: String?
        let bitrateKbps: Int?
        let startPosition: Double?
        let audioOrdinal: Int?
        let subtitleIndex: Int?
        let subtitleCombinedIndex: Int?
    }

    /// How much of a start came from one prepared ahead.
    enum PreparedStartUse: Equatable, Sendable {
        case none
        /// The item's metadata. `decisionChange` names the choice that kept
        /// a prepared PlaybackInfo answer from being used too, when there
        /// was one.
        case metadata(decisionChange: String?)
        /// The metadata and the PlaybackInfo answer.
        case decision

        var token: String {
            switch self {
            case .none: "none"
            case .metadata: "metadata"
            case .decision: "decision"
            }
        }
    }

    struct ResolvedStart: Sendable {
        enum Route: Sendable {
            case server(StartMetadata, NegotiatedStart)
            case silo(SiloStartPlan)
        }

        let route: Route
        let preparedUse: PreparedStartUse
        var stepBack: ResumeStepBack? = nil
    }

    /// A start prepared ahead, with where and when it was prepared.
    struct PreparedStart: Sendable {
        let request: StartRequest
        let stamp: PlaybackStartPreparation.Stamp
        let preparedAt: TimeInterval
        let metadata: StartMetadata
        /// Nil for Silo, whose plan is only asked for by the start itself.
        let negotiated: NegotiatedStart?
    }

    struct StartPreparationTask {
        let id: UUID
        let request: StartRequest
        let task: Task<Void, Never>
    }

    // MARK: - Preparing

    /// Works out the start `request` asks for and keeps it for the next
    /// `startSession`. Nothing here touches the session that's playing, and
    /// nothing is started on the server (see `PlaybackStartPreparation`).
    /// Asking again for the same request while it's being prepared, or
    /// while its answer is still fresh, does nothing.
    func prepareStart(_ request: StartRequest) {
        if let running = startPreparation, running.request == request { return }
        if let kept = preparedStart, kept.request == request,
           ProcessInfo.processInfo.systemUptime - kept.preparedAt <= PlaybackStartPreparation.maximumAge {
            return
        }
        startPreparation?.task.cancel()
        preparedStart = nil
        let id = UUID()
        let task = Task { await self.runStartPreparation(request, id: id) }
        startPreparation = StartPreparationTask(id: id, request: request, task: task)
    }

    /// Drops whatever was prepared or is being prepared.
    func discardPreparedStart() {
        startPreparation?.task.cancel()
        startPreparation = nil
        preparedStart = nil
    }

    private func runStartPreparation(_ request: StartRequest, id: UUID) async {
        defer {
            if startPreparation?.id == id { startPreparation = nil }
        }
        // Read before the requests go out, so a network change while they
        // run already counts against the answer.
        let stamp = await Self.currentStamp(contentId: request.contentId)
        do {
            let resolved = try await resolveStart(request, prepared: nil, attempt: nil)
            guard !Task.isCancelled, startPreparation?.id == id else { return }
            let metadata: StartMetadata
            let negotiated: NegotiatedStart?
            switch resolved.route {
            case .server(let serverMetadata, let answer):
                metadata = serverMetadata
                negotiated = answer
            case .silo(let plan):
                metadata = .silo(plan.detail)
                negotiated = nil
            }
            preparedStart = PreparedStart(
                request: request, stamp: stamp, preparedAt: ProcessInfo.processInfo.systemUptime,
                metadata: metadata, negotiated: negotiated
            )
            // No identifier: the viewer may never play this episode.
            logger.info("Prepared the next start")
            Self.tracePreparedStart("next start prepared", attrs: [
                "prepared": .string(negotiated == nil ? "metadata" : "decision"),
            ])
        } catch {
            guard !Task.isCancelled else { return }
            // The start asks again by itself and reports its own failure.
            logger.info("Couldn't prepare the next start: \(MediaLogRedactor.sanitize(error), privacy: .public)")
        }
    }

    // MARK: - Using

    /// What was prepared for `contentId`, if it still applies. A
    /// preparation of the same episode that's still running is waited for,
    /// which is quicker than asking again from the start; cancelling the
    /// start cancels it too. Whatever is left is dropped either way.
    func takePreparedStart(for contentId: String) async -> PreparedStart? {
        if let running = startPreparation {
            if running.request.contentId == contentId {
                let task = running.task
                await withTaskCancellationHandler {
                    await task.value
                } onCancel: {
                    task.cancel()
                }
            } else {
                running.task.cancel()
                if startPreparation?.id == running.id { startPreparation = nil }
            }
        }
        guard let kept = preparedStart else { return nil }
        preparedStart = nil
        let wanted = await Self.currentStamp(contentId: contentId)
        var verdict = PlaybackStartPreparation.verdict(
            prepared: kept.stamp, preparedAt: kept.preparedAt, wanted: wanted,
            now: ProcessInfo.processInfo.systemUptime
        )
        if verdict == .use, await !Self.signInStillApplies(kept.metadata) {
            verdict = .discard("server")
        }
        if case .discard(let reason) = verdict {
            logger.info("Dropped the prepared start: \(reason, privacy: .public)")
            Self.tracePreparedStart("prepared start dropped", attrs: ["reason": .string(reason)])
            return nil
        }
        return kept
    }

    /// Keeps how the start was resolved for the load's trace, and records a
    /// prepared one in diagnostics.
    func notePreparedStartUse(_ use: PreparedStartUse, since began: TimeInterval) {
        lastPreparedStartUse = use
        guard use != .none else { return }
        var attrs: [String: DiagLogAttributeValue] = [
            "prepared": .string(use.token),
            "resolve_ms": .int(Int(max(0, ProcessInfo.processInfo.systemUptime - began) * 1000)),
        ]
        if case .metadata(let change?) = use { attrs["decision_change"] = .string(change) }
        Self.tracePreparedStart("prepared start used", attrs: attrs)
    }

    // MARK: - Helpers

    /// The episode, server, profile and network a start is for right now.
    private static func currentStamp(contentId: String) async -> PlaybackStartPreparation.Stamp {
        let profileId = await TokenStore.shared.getProfileId()
        return await MainActor.run {
            PlaybackStartPreparation.Stamp(
                contentId: contentId,
                provider: MediaServerProvider.active,
                profileId: profileId,
                serverAddress: ServerRegistry.shared.activeServerRoutingAddress,
                networkGeneration: ConnectionMonitor.shared.pathGeneration
            )
        }
    }

    /// Whether the sign-in the metadata was loaded with is still the active
    /// one. Silo's start request carries its own.
    private static func signInStillApplies(_ metadata: StartMetadata) async -> Bool {
        do {
            switch metadata {
            case .silo: break
            case .emby(let metadata): try await metadata.connection.validate()
            case .jellyfin(let metadata): try await metadata.connection.validate()
            }
            return true
        } catch {
            return false
        }
    }

    private static func tracePreparedStart(_ message: String, attrs: [String: DiagLogAttributeValue]) {
        #if os(iOS) || os(tvOS)
        DiagTrace.breadcrumb(.essential, category: .playback, tag: "PlaybackSession", message: message, attrs: attrs)
        #endif
    }
}
