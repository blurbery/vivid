import Foundation

extension PlaybackSessionBridge {
    // MARK: - Silo direct path

    /// The replan classification sent when a re-anchor of a direct plan finds
    /// its gateway gone.
    static let directPathUnavailableClassification = "direct_path_unavailable"

    /// The gateway a start may ask for the direct path with, or nil. It
    /// never waits: with no engine ready this returns after reading two
    /// flags, and the start goes out exactly as it always has.
    func readyDirectGateway(profileId: String) async -> SiloDirectGateway? {
        guard directConnection.hasReadyGateway,
              let auth = await TokenStore.shared.captureOrdinaryRequestAuth(), auth.accessToken != nil,
              auth.profileId == profileId else { return nil }
        return directConnection.readyGateway(
            for: SiloDirectContext(identity: auth.account, profileId: profileId, route: auth.account.serverURL))
    }

    /// Whether a start may ask for the direct path at all: only the player's
    /// own bridge, only on Silo, and never for an AirPlay receiver, which
    /// fetches its stream itself and can't reach this device's gateway.
    static func mayAskForDirectPath(bridgeAllows: Bool, isAirPlayReceiver: Bool, provider: MediaServerProvider) -> Bool {
        bridgeAllows && !isAirPlayReceiver && provider == .silo
    }

    /// `direct` or nothing. Regular is never written, so a request that
    /// doesn't ask for the direct path has no `media_transport` key at all.
    static func requestedMediaTransport(direct: Bool) -> String? {
        direct ? PlaybackProtocolV3.MediaTransport.direct : nil
    }

    /// Whether a plan is played through the gateway: only when this request
    /// asked for the direct path, Silo's plan says `direct`, and its stream
    /// is an API-relative native v2 URL, the one shape the gateway carries. A
    /// server that answered `direct` unasked is played as regular.
    static func directUse(asked gateway: SiloDirectGateway?, plan: PlaybackV3Plan, current: DirectUse) -> DirectUse {
        if let gateway, plan.mediaTransport == PlaybackProtocolV3.MediaTransport.direct,
           plan.nativeApiMajor == 2, !isAbsoluteHTTPStreamURL(plan.stream.url) {
            return .playing(gateway)
        }
        // Asked and declined, or on the direct path until now: either way
        // this title stays on the regular path from here.
        if gateway != nil || current != .notAsked { return .left }
        return .notAsked
    }

    /// The files that stay on the regular path in this player. A title that
    /// is leaving the direct path, or already left it (its requested or
    /// playing file is listed), adds the file it asked for, the one playing
    /// and the one a replan chose next, so a renewal of any of them stays
    /// regular. Any other title leaves the set as it is.
    static func regularOnlyFiles(
        _ files: Set<Int>,
        leaving: Bool,
        requested: Int?,
        playing: Int,
        next: Int? = nil
    ) -> Set<Int> {
        let titleIsRegular = leaving || files.contains(playing) || requested.map(files.contains) == true
        guard titleIsRegular else { return files }
        var files = files
        if let requested { files.insert(requested) }
        files.insert(playing)
        if let next { files.insert(next) }
        return files
    }

    /// What a failure on a direct plan is a failure of, as far as its
    /// classification and message can say.
    enum DirectFailureClass: Equatable {
        /// The media or the device: a decoder, a subtitle, the audio route,
        /// the sign-in. Another path wouldn't change it.
        case media
        /// The transport: the source refused or dropped the connection, the
        /// stream ended early, or the direct path stalled.
        case transport
        /// Lucid reports most failures as one generic kind, which could be
        /// either. The engine's own view of its path decides.
        case unknown
    }

    /// Classifications that name a transport failure outright.
    static let directTransportFailureClassifications: Set<String> = [
        directStallClassification,
        directPathUnavailableClassification,
        PlaybackErrorKind.sourceRefused.rawValue,
        PlaybackErrorKind.vodSourceFailed.rawValue,
        "network_degraded",
        "source_unavailable",
    ]

    /// Messages that name one: the stream ending before it should.
    static let directTransportFailureMessages: Set<String> = [
        "The media stream ended before playback completion could be confirmed.",
        "The media stream ended before playback started.",
    ]

    static func directFailureClass(classification: String, message: String) -> DirectFailureClass {
        if proxyIndependentFailureClassifications.contains(classification) { return .media }
        if directTransportFailureClassifications.contains(classification)
            || directTransportFailureMessages.contains(message) { return .transport }
        return .unknown
    }

    /// Whether a replan reports a failure, rather than an intent or a seek.
    static func isFailureReplan(operation: String, classification: String) -> Bool {
        operation == PlaybackProtocolV3.ReplanOperation.failureRecovery && classification != "output_route_changed"
    }

    enum DirectReplanDecision: Equatable {
        /// The plan isn't on the direct path: send no transport.
        case regular
        /// An intent or a seek: send `direct` again.
        case keep
        /// A failure that isn't the path's: send `direct` again and take the
        /// ordinary ladder (the failed plan is excluded and an attempt is
        /// spent), exactly as on the regular path.
        case keepAfterFailure
        /// Send no transport, as a same-plan retry: Silo keeps the plan that
        /// was playing eligible whenever a replan leaves the direct path.
        /// `countsAgainstPath` says whether the path itself failed, which
        /// stops the engine and counts towards its pause.
        case leave(countsAgainstPath: Bool)
        /// A seek re-anchor with no usable gateway, sent as a failure at the
        /// same position instead.
        case leaveInsteadOfReanchor
        /// An intent with no usable gateway: send no transport and let the
        /// intent's own plan come back regular.
        case dropForIntent

        var asksForDirect: Bool { self == .keep || self == .keepAfterFailure }

        var leavesDirect: Bool {
            if case .leave = self { return true }
            return self == .leaveInsteadOfReanchor
        }
    }

    /// What a replan of the current plan does about the direct path.
    ///
    /// The rule for a failure follows from how Silo plans a replan
    /// (`media_transport` is read from each replan, and a replan that leaves
    /// the direct path is a path recovery that keeps the failed plan
    /// eligible):
    ///
    /// - A media or device failure repeats `direct`. Silo then treats it as
    ///   the recipe failure it is and moves down the ladder, so the title
    ///   never loops on the plan that just failed, and the engine is neither
    ///   stopped nor counted against. Sending it regular instead would get
    ///   the same failing plan back once more. Only if the gateway can't be
    ///   used does it leave, without counting.
    /// - A transport failure leaves the path and counts against it.
    /// - A failure Lucid couldn't classify goes by the engine: no path, or a
    ///   new engine error, leaves and counts. With a healthy path it is
    ///   taken as a media failure once; a second in a row with no first
    ///   frame between leaves, so a path that looks healthy and isn't can't
    ///   burn the ladder, but it doesn't count while the engine still
    ///   reports the path healthy.
    static func directReplanDecision(
        currentPlanIsDirect: Bool,
        operation: String,
        classification: String,
        gatewayIsUsable: Bool,
        failureClass: DirectFailureClass = .unknown,
        evidence: SiloDirectPathEvidence? = nil,
        unprovenFailures: Int = 0
    ) -> DirectReplanDecision {
        guard currentPlanIsDirect else { return .regular }
        if operation == PlaybackProtocolV3.ReplanOperation.seekReanchor {
            return gatewayIsUsable ? .keep : .leaveInsteadOfReanchor
        }
        guard isFailureReplan(operation: operation, classification: classification) else {
            return gatewayIsUsable ? .keep : .dropForIntent
        }
        switch failureClass {
        case .media:
            return gatewayIsUsable ? .keepAfterFailure : .leave(countsAgainstPath: false)
        case .transport:
            return .leave(countsAgainstPath: true)
        case .unknown:
            switch evidence {
            case .healthy? where gatewayIsUsable && unprovenFailures == 0:
                return .keepAfterFailure
            case .gone?:
                // The engine has already stopped: there is nothing to count.
                return .leave(countsAgainstPath: false)
            case .healthy?:
                // A second failure in a row, or a gateway that can't be asked
                // for again, with a path the engine still calls healthy. The
                // title leaves so it can't burn the ladder, but nothing says
                // the path failed, so the engine keeps running and nothing
                // is counted.
                return .leave(countsAgainstPath: false)
            default:
                return .leave(countsAgainstPath: true)
            }
        }
    }

    /// The reason recorded when a failure takes a title off the direct path.
    static func directFailureReason(classification: String) -> SiloDirectReason {
        switch classification {
        case directPathUnavailableClassification: .engineStopped
        case directStallClassification: .stalled
        default: .playbackFailed
        }
    }

    /// Sent by the player when a direct plan buffers for too long.
    static let directStallClassification = "direct_path_stalled"

    // MARK: - Diagnostics

    /// What the replan breadcrumb says about a plan on the direct path: the
    /// decision taken, and for a failure what it was classed as and what the
    /// engine said about its path (`none` when the engine wasn't asked).
    /// Empty for a plan on the regular path, so its breadcrumb is unchanged.
    /// Every value is a fixed token.
    static func directReplanDiagnostics(
        decision: DirectReplanDecision,
        failureClass: DirectFailureClass?,
        evidence: SiloDirectPathEvidence?
    ) -> [String: String] {
        guard decision != .regular else { return [:] }
        var attrs = ["direct_decision": decision.diagnosticsToken]
        if let failureClass {
            attrs["direct_failure_class"] = failureClass.diagnosticsToken
            attrs["direct_evidence"] = evidence?.diagnosticsToken ?? "none"
        }
        return attrs
    }

    /// The engine's own failure code, read only from a message that is
    /// exactly the adapter's `Lucid playback failed (<code>).`. Any other
    /// message gives nil, so no free text or address can reach diagnostics.
    static func engineFailureCode(fromMessage message: String) -> Int? {
        let prefix = "Lucid playback failed ("
        let suffix = ")."
        guard message.hasPrefix(prefix), message.hasSuffix(suffix),
              message.utf8.count > prefix.utf8.count + suffix.utf8.count else { return nil }
        let digits = message.dropFirst(prefix.count).dropLast(suffix.count)
        let magnitude = digits.first == "-" ? digits.dropFirst() : digits
        // ASCII digits only: `Int` alone would also take a leading plus.
        guard !magnitude.isEmpty, magnitude.count <= 9,
              magnitude.utf8.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }) else { return nil }
        return Int(digits)
    }
}

extension PlaybackSessionBridge.DirectFailureClass {
    var diagnosticsToken: String {
        switch self {
        case .media: "media"
        case .transport: "transport"
        case .unknown: "unknown"
        }
    }
}

extension PlaybackSessionBridge.DirectReplanDecision {
    /// A stable name for diagnostics. It doesn't follow the case names, so
    /// renaming a case can't change what a report says.
    var diagnosticsToken: String {
        switch self {
        case .regular: "regular"
        case .keep: "keep"
        case .keepAfterFailure: "keep_after_failure"
        case .leave(countsAgainstPath: true): "leave_counted"
        case .leave(countsAgainstPath: false): "leave_uncounted"
        case .leaveInsteadOfReanchor: "leave_instead_of_reanchor"
        case .dropForIntent: "drop_for_intent"
        }
    }
}

extension SiloDirectPathEvidence {
    var diagnosticsToken: String {
        switch self {
        case .gone: "gone"
        case .pathDown: "path_down"
        case .transportFailed: "transport_failed"
        case .healthy: "healthy"
        }
    }
}
