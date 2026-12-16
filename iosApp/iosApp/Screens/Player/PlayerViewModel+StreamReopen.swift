// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import OSLog

/// Getting an Emby, Jellyfin or other stream that Vivid opens straight from
/// a URL playing again after its connection drops.
///
/// Lucid's HTTP reader first reconnects by itself (`VividMPVNetwork`). When
/// that gives up, the stream ends early, and this opens the same stream
/// again where playback was, with the same URL and headers, the same server
/// session and the viewer's tracks. There's no server route to adapt, so it
/// never asks the server for anything: a direct-play file resumes with a
/// ranged request, and a server transcode's HLS playlist is reached segment
/// by segment, as a seek does.
///
/// While the device has no network path at all it waits up to
/// `directStreamReopenNetworkWaitSeconds` for one first, so a brief Wi-Fi
/// drop or a hand-over to cellular resumes instead of failing at once. One
/// reopen runs at a time, and another becomes available after 30 seconds of
/// steady playback (`prematureEndRecoveryGate` for an early end,
/// `transientRecoveryBudget` for a typed connection error), so a stream that
/// fails again straight away ends at Retry rather than looping. A reopen
/// that doesn't play takes the failure path it would have taken without one
/// (`handlePlaybackError`). When the server is now reached at another
/// address, as after a move between networks with a server that has a home
/// and a remote address, a new session is started there instead
/// (`attemptStaleSessionRenewal`).
///
/// Silo plans reopen through `beginProtocolV3SameRouteReload` instead, and
/// downloads are never reopened.
extension PlayerViewModel {
    enum DirectStreamReopenReason: Equatable {
        /// The stream ended before its duration.
        case prematureEnd
        /// A typed connection error, by its `NSURLErrorDomain` code.
        case connectionError(Int)
    }

    /// What a network load outside Protocol V3 was opened with, kept so the
    /// same stream can be opened again.
    struct DirectStreamReopenSource {
        let epoch: VividPlaybackController.LoadEpoch
        let prepared: PreparedPlayback
        let streamRequest: StreamRequest
    }

    enum DirectStreamReopenError: Error {
        /// The server is now reached at another address than the kept stream.
        case serverAddressChanged
    }

    /// How long a reopen waits for the device to have a network path again.
    static let directStreamReopenNetworkWaitSeconds: Double = 30

    /// Opens the current Emby, Jellyfin or plain URL stream again at the
    /// playback position.
    ///
    /// False when it can't (a Silo plan, a download, a recovery already
    /// running, an AirPlay hand-off, no stream kept for this load, or the
    /// allowance for `reason` is spent), so the caller takes its next
    /// option. True once the reopen has taken charge of the outcome.
    @discardableResult
    func beginDirectStreamReopen(_ reason: DirectStreamReopenReason, failure: PlaybackErrorInfo? = nil) -> Bool {
        guard !isDisposed,
              protocolV3ReplanTask == nil,
              activePreparedProtocolV3 == nil,
              offlinePlaybackContext == nil,
              !vividPlaybackController.isAirPlayHandOffEngaged,
              let epoch = activeVividLoadEpoch,
              vividPlaybackController.activeLoadEpoch == epoch,
              let source = directStreamReopenSource,
              source.epoch == epoch,
              !source.streamRequest.url.isFileURL else {
            return false
        }
        switch reason {
        case .prematureEnd:
            guard prematureEndRecoveryGate.begin() else { return false }
        case .connectionError:
            guard transientRecoveryBudget.beginReload() else { return false }
        }
        let fallbackFailure = failure ?? PlaybackErrorInfo(
            kind: .softwarePipelineFailed,
            message: Self.prematureSourceEndMessage
        )
        let startPosition = currentTime.isFinite ? max(0, currentTime) : 0

        progressTask?.cancel()
        progressTask = nil
        showRecoveryLoading()
        let generation = streamLoadGeneration
        // Failures of the reopened load belong to this task, as with a Silo
        // same-route reload (`handleVividFailure` checks this).
        authenticationReloadGeneration = generation
        switch reason {
        case .prematureEnd:
            Self.logger.warning(
                "Stream recovery reason=premature_source_end route=direct position=\(startPosition, privacy: .public) outcome=same_stream_reopen"
            )
        case .connectionError(let code):
            Self.logger.warning(
                "Stream recovery domain=NSURLErrorDomain code=\(code, privacy: .public) route=direct outcome=same_stream_reopen"
            )
        }

        protocolV3ReplanTask = Task { @MainActor [weak self] in
            guard let self, !self.isDisposed else { return }
            // Where the reopen goes if it doesn't recover: nil means it did,
            // or was cancelled.
            var fallback: PlaybackErrorInfo? = fallbackFailure
            // The server now answers at another address, which only a new
            // session picks up.
            var renewsSession = false
            defer {
                defer { self.recoverPendingUnexpectedEnd() }
                if self.authenticationReloadGeneration == generation {
                    self.authenticationReloadGeneration = nil
                }
                // Once the generation has moved on, a newer load owns the
                // task handle.
                if !self.isDisposed, generation == self.streamLoadGeneration {
                    self.protocolV3ReplanTask = nil
                    if renewsSession,
                       self.attemptStaleSessionRenewal(reason: "server_address_changed",
                                                       observedPosition: self.currentTime) {
                        // The renewal's fresh load owns the outcome now.
                    } else if let fallback {
                        self.handlePlaybackError(fallback.message, failure: fallback)
                    }
                }
            }

            do {
                try await self.reopenDirectStream(source, startPosition: startPosition, generation: generation)
                fallback = nil
                Self.logger.info("Stream recovery route=direct outcome=recovered")
            } catch is CancellationError {
                fallback = nil
                Self.logger.info("Stream recovery route=direct outcome=cancelled")
            } catch DirectStreamReopenError.serverAddressChanged {
                renewsSession = true
                Self.logger.warning("Stream recovery route=direct outcome=session_renewal reason=server_address_changed")
            } catch {
                let failure = VividAuthenticationRecoveryPolicy.finalFailure(error)
                Self.logger.error(
                    "Stream recovery route=direct outcome=failed kind=\(failure.kind.rawValue, privacy: .public) code=\(failure.underlyingCode ?? 0, privacy: .public)"
                )
                // The route check can still be running when the device comes
                // back online, so the address is compared again: a server
                // that moved while the old address was failing gets a new
                // session there.
                if self.directStreamServerAddressMoved(from: source) {
                    renewsSession = true
                    Self.logger.warning("Stream recovery route=direct outcome=session_renewal reason=server_address_changed")
                }
                // The original failure is what the viewer sees, as the reopen
                // was only an attempt to get past it, unless the reopen
                // learned that the server session has gone, which
                // `handlePlaybackError` answers with a new session.
                fallback = self.isExpiredPlaybackSessionSource(failure) ? failure : fallbackFailure
            }
        }
        return true
    }

    /// The body of a direct stream reopen, run inside its task. Throws
    /// `CancellationError` once a newer load has made it pointless.
    private func reopenDirectStream(
        _ source: DirectStreamReopenSource,
        startPosition: Double,
        generation: UInt64
    ) async throws {
        try await waitForDirectStreamNetwork(generation: generation)
        // A move to another network can switch a server with several
        // addresses to another one (`ServerRouteCoordinator`). The kept
        // stream still names the old one, so a new session is started there
        // instead.
        if directStreamServerAddressMoved(from: source) {
            throw DirectStreamReopenError.serverAddressChanged
        }
        // A local seek can finish during the wait, so the position is read
        // again at the last moment, and the reopen never jumps back past it.
        let reopenAt = currentTime.isFinite ? max(0, currentTime) : startPosition
        #if DEBUG
        testRecorder?.record(.directStreamReopen(position: reopenAt))
        if let loader = debugDirectStreamReopenLoader {
            try await loader(reopenAt)
            try requireCurrentStreamLoad(generation)
            return
        }
        #endif
        let resumePlaying = vividPlaybackController.shouldPlayWhenReady
        // The tracks playing now come back, as a session renewal carries them.
        pendingAudioFfIndex = resolvedAudioTrackIndexForResume()
        pendingSubtitleFfIndex = resolvedSubtitleTrackIndexForResume()
        pendingSidecarSubtitleTrackId = resolvedSidecarSubtitleTrackIdForResume()
        try await loadVivid(
            prepared: source.prepared,
            streamRequest: source.streamRequest,
            expectedStreamLoadGeneration: generation,
            resumeSourcePosition: reopenAt,
            shouldPlayWhenReady: resumePlaying
        )
        try requireCurrentStreamLoad(generation)
        applySecondarySubtitleTrackSelection(selectedSecondarySubtitleId)
        try await waitForRecoveredPlayback(generation: generation, afterConnectionDrop: true)
    }

    /// Whether the active server is now reached at another address than the
    /// one the kept stream names.
    private func directStreamServerAddressMoved(from source: DirectStreamReopenSource) -> Bool {
        guard let routed = directStreamServerAddress() else { return false }
        return ServerRegistry.comparisonKey(for: routed) != ServerRegistry.comparisonKey(for: source.streamRequest.serverUrl)
    }

    /// Waits, up to `directStreamReopenNetworkWaitSeconds`, while the device
    /// has no network path. The reopen goes ahead either way: with no path
    /// it fails and takes the normal failure path.
    private func waitForDirectStreamNetwork(generation: UInt64) async throws {
        let giveUpAt = ProcessInfo.processInfo.systemUptime + Self.directStreamReopenNetworkWaitSeconds
        while !directStreamNetworkIsAvailable(), ProcessInfo.processInfo.systemUptime < giveUpAt {
            try requireCurrentStreamLoad(generation)
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        try requireCurrentStreamLoad(generation)
    }
}
