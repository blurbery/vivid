import Foundation

// Silo's Playback Protocol V3 wire model. Every request and plan type here
// is a JSON contract: property order, names and optionality are part of it.

/// Protocol V3's version, feature names and string enums.
enum PlaybackProtocolV3 {
    static let version = 3
    static let planFeature = "playback_plan_v3"
    /// The server-only marker for the neutral V3 contract. Unlike
    /// `playback_plan_v3`, it guarantees opaque server-minted attempt keys and
    /// separate intent replan operations.
    static let neutralContractFeature = "neutral_playback_v3_contract_v1"
    static let clientTransformFeature = "client_video_transformations_v1"
    static let routeDiagnosticsFeature = "playback_route_diagnostics"
    static let deviceQuirksFeature = "device_quirks_v1"
    static let seekReanchorFeature = "seek_reanchor_v1"
    /// The `output_change` intent replan exists. An intent operation keeps
    /// the previous route eligible, where `failure_recovery` would exclude the
    /// current plan key and force a route the device never rejected.
    static let outputChangeFeature = "output_change_v1"
    static let directStreamResumeFeature = "direct_stream_resume_v1"
    /// API-local media URLs carry no signed credential. The client adds its
    /// current Authorization header to the source and every media or subtitle
    /// request derived from it.
    static let headerAuthenticatedMediaFeature = "header_authenticated_media_v1"
    /// An opt-in that only means something with
    /// `header_authenticated_media_v1`: the plan may return absolute,
    /// credential-free media URLs on a server-designated proxy origin, and the
    /// client sends the same bearer there as to the API. A server that doesn't
    /// advertise it keeps every byte API-local.
    static let authorizedMediaOriginsFeature = "authorized_media_origins_v1"
    /// The server may validate bounded `hardware: false` decode entries for
    /// original delivery. Older servers ignore it and stay hardware-only.
    static let softwareVideoDecodeFeature = "software_video_decode_v1"
    /// A session Silo ends after it stayed paused past the administrator's
    /// timeout answers `410 playback_session_paused_timeout` instead of the
    /// generic `playback_session_ended`, so the player can say why. Silo
    /// keeps it for the whole attempt, so a replan repeats it.
    static let pausedTimeoutFeature = "paused_timeout_v1"
    static let planSourceDurationFeature = "plan_source_duration_v1"
    /// For `original_http` only: Lucid accepts the source's declared dynamic
    /// range and works out HDR and Dolby Vision presentation against the live
    /// output. It doesn't promise packaged server streams can do the same.
    static let clientManagedDynamicRangeClaim = "client_managed_dynamic_range_v1"
    static let embeddedSubtitlesFeature = "embedded_subtitles_v1"
    /// For `original_http` only: after probing the whole source, Lucid maps
    /// the plan's selected audio ordinal to its stream id.
    static let clientSelectedAudioTrackClaim = "client_selected_audio_track_v1"

    /// `media_transport` values. Regular is always sent as an absent field,
    /// which is what Silo reads a missing field as, so a request that doesn't
    /// ask for the direct path is byte-for-byte what it was before the field
    /// existed. Only `direct` is ever written.
    enum MediaTransport {
        static let direct = "direct"
        static let regular = "regular"
    }

    /// `progress_persistence` values: `client` for a player that leaves no
    /// trace. The server's own policy is always sent as an absent field.
    enum ProgressPersistence {
        static let client = "client"
    }

    /// Delivery classes are the unit a client negotiates in
    /// `client_playback_context.deliveries`. They are deliberately coarser than
    /// the four plan-level `delivery` outcomes the server reports back: the
    /// server folds `server_remux_hls` and `server_transcode_hls` onto `hls`,
    /// and `server_remux_progressive` onto `progressive`.
    enum DeliveryClass {
        static let originalHTTP = "original_http"
        static let progressive = "progressive"
        static let hls = "hls"
    }

    enum PlanDelivery {
        static let originalHTTP = "original_http"
        static let remuxProgressive = "server_remux_progressive"
        static let remuxHLS = "server_remux_hls"
        static let transcodeHLS = "server_transcode_hls"

        static let supported: Set<String> = [
            originalHTTP, remuxProgressive, remuxHLS, transcodeHLS
        ]
    }

    /// What the plan asks the client to do with the selected subtitle.
    enum SubtitleMode {
        static let off = "off"
        static let render = "render"
        /// Server-transcoded cues the client still renders itself. Only the
        /// artifact's format differs from `render`.
        static let convert = "convert"
        static let burnIn = "burn_in"

        /// Modes whose artifact the client mounts and renders locally. Every
        /// gate that arms a local subtitle selection must accept all of them:
        /// a gate that only knows `render` turns a mounted artifact into an
        /// explicit Off while the picker still shows the row selected.
        static let locallyRendered: Set<String> = [render, convert]
    }

    /// How much the client actually knows about its own decoders. The server
    /// gates direct/copy routes on this: `exact` and `platformAttested` are
    /// matched against `video_decode` entries, `declared` only against the flat
    /// codec list.
    enum Evidence {
        static let exact = "exact"
        static let platformAttested = "platform_attested"
        static let declared = "declared"
    }

    /// Why the client is asking for a new plan. `failureRecovery` is the
    /// server's default when the field is absent; the three intent operations
    /// carry no `failure`.
    enum ReplanOperation {
        static let failureRecovery = "failure_recovery"
        static let seekReanchor = "seek_reanchor"
        static let trackChange = "track_change"
        static let qualityChange = "quality_change"
        /// The display or output capabilities changed. Nothing failed, so the
        /// previous route stays eligible: neither the attempted-key history
        /// nor the failed-plan exclusion applies. The server rejects this
        /// operation if it carries a `failure`.
        static let outputChange = "output_change"
    }
}

struct PlaybackV3HDRCapabilities: Codable, Equatable {
    let hdr10: Bool
    let hdr10Plus: Bool
    let hlg: Bool
    let dolbyVisionProfiles: [Int]

    /// The coarse `capabilities.hdr` flag the protocol also carries. Derived
    /// rather than declared so the two can never disagree.
    var claimsAnyHDR: Bool {
        hdr10 || hdr10Plus || hlg || !dolbyVisionProfiles.isEmpty
    }
}

struct PlaybackV3AudioPassthroughEntry: Codable, Equatable {
    let codec: String
    let channelCounts: [Int]
    let layouts: [String]
}

struct PlaybackV3AudioPassthrough: Codable, Equatable {
    let passthroughCodecs: [String]
    let spatializerEnabled: Bool
    let maxChannels: Int
    let entries: [PlaybackV3AudioPassthroughEntry]
}

struct PlaybackV3VideoDecodeCapability: Codable, Equatable, Sendable {
    let codec: String
    let decoderName: String?
    let profiles: [String]
    let levels: [Int]
    let bitDepths: [Int]
    let maxWidth: Int
    let maxHeight: Int
    let maxFrameRate: Double
    let maxBitrateKbps: Int
    let hardware: Bool
}

extension AppleDecodeCapabilities {
    /// The neutral decoder facts above adapted once into the Protocol V3 wire
    /// model. Keeping this adapter beside the model lets shared capability code
    /// compile in extensions that do not carry the playback protocol.
    static func playbackV3VideoDecodeAttestation() -> [PlaybackV3VideoDecodeCapability] {
        playbackV3VideoDecode(videoDecodeAttestation())
    }

    static func playbackV3VideoDecode(_ entries: [AppleVideoDecodeCapability]) -> [PlaybackV3VideoDecodeCapability] {
        entries.map { capability in
            PlaybackV3VideoDecodeCapability(
                codec: capability.codec,
                decoderName: capability.decoderName,
                profiles: capability.profiles,
                levels: capability.levels,
                bitDepths: capability.bitDepths,
                maxWidth: capability.maxWidth,
                maxHeight: capability.maxHeight,
                maxFrameRate: capability.maxFrameRate,
                maxBitrateKbps: capability.maxBitrateKbps,
                hardware: capability.hardware
            )
        }
    }
}

struct PlaybackV3CodecCapabilities: Codable, Equatable {
    /// How this client knows what it can decode. Online Apple TV 4K playback
    /// uses `declared` for the pinned Vivid/FFmpeg manifest and lets Vivid
    /// probe the exact stream at load time; its `videoDecode` names only the
    /// codecs the device decodes in software alone. Persistent downloads and the
    /// conservative Apple surfaces retain bounded `platform_attested` entries.
    let videoEvidence: String
    let audioEvidence: String
    let codecsVideo: [String]
    let codecsVideoHardware: [String]
    let codecsAudio: [String]
    let containers: [String]
    let maxResolution: String?
    let hdr: Bool
    let hdrDetails: PlaybackV3HDRCapabilities?
    let audioPassthrough: PlaybackV3AudioPassthrough?
    let videoDecode: [PlaybackV3VideoDecodeCapability]
}

struct PlaybackV3DeviceContext: Codable, Equatable {
    let platform: String
    let osVersion: String?
    let manufacturer: String?
    let model: String?
    /// Free-form platform-specific detail. Bounded by the server at 16 entries
    /// with keys and values of at most 128 characters each.
    let platformDetails: [String: String]
}

struct PlaybackV3OutputContext: Codable, Equatable {
    let hdrDetails: PlaybackV3HDRCapabilities?
    let audioPassthrough: PlaybackV3AudioPassthrough?
    let currentSink: String?
    let sinkType: String?
    /// Opaque token identifying the current output route. The server only ever
    /// compares it for equality, so any stable platform-native identity works.
    let outputContextId: String?
}

struct PlaybackV3NativeEmbeddedSubtitleCapability: Codable, Equatable {
    let container: String
    let codecs: [String]
    let trackIdentity: String
    let assStyling: Bool
    let fontAttachments: Bool
}

struct PlaybackV3DeliverySubtitleCapabilities: Codable, Equatable {
    var nativeEmbedded: [PlaybackV3NativeEmbeddedSubtitleCapability]? = nil
    let embeddedText: Bool
    let sidecarText: Bool
    let assStyling: Bool
    let embeddedBitmap: Bool
    let sidecarBitmap: Bool
    let fontAttachments: Bool
}

struct PlaybackV3Transformation: Codable, Equatable {
    let name: String
    let executor: String
    let recipeVersion: String
    let validatedClaims: [String]
}

struct PlaybackV3DeliveryCapability: Codable, Equatable {
    let enabled: Bool
    let supportedOnDevice: Bool
    let failureReason: String?
    let containers: [String]
    let videoCodecs: [String]
    let audioDecodeCodecs: [String]
    let audioPassthroughCodecs: [String]
    let maxChannels: Int?
    let hdrDetails: PlaybackV3HDRCapabilities?
    let subtitles: PlaybackV3DeliverySubtitleCapabilities
    let features: [String]
    let authHeaderRefresh: Bool
    let validatedClaims: [String]
    let transformations: [PlaybackV3Transformation]
}

struct PlaybackV3ClientContext: Codable, Equatable {
    let protocolVersion: Int
    let formFactor: String
    let appVersion: String
    /// `CFBundleVersion`. Optional so older/foreign contexts still decode.
    let appBuild: String?
    /// `dev` / `sideload` / `release`.
    let appChannel: String?
    let device: PlaybackV3DeviceContext
    let output: PlaybackV3OutputContext
    /// Keyed by delivery class, never by an engine name.
    let deliveries: [String: PlaybackV3DeliveryCapability]
}

struct PlaybackV3StartRequest: Codable, Equatable {
    let protocolVersion: Int
    let clientFeatures: [String]
    let fileId: Int
    let profileId: String
    let playbackAttemptId: String
    let qualityPreference: String
    let subtitleFidelityPreference: String
    /// `client` keeps session-local progress reporting active while leaving
    /// durable resume/history ownership to the client.
    /// Omission is the normal server-owned policy.
    let progressPersistence: String?
    let startPosition: Double?
    let audioTrackId: String?
    let audioTrackIndex: Int?
    let subtitleTrackId: String?
    let subtitleTrackIndex: Int?
    let metered: Bool
    let bandwidthEstimateKbps: Int?
    let bandwidthCapKbps: Int?
    let clientCapabilities: PlaybackV3CodecCapabilities
    let clientPlaybackContext: PlaybackV3ClientContext
    /// `direct` when the start asks for Silo's direct path, otherwise nil,
    /// which leaves the key out (see `PlaybackProtocolV3.MediaTransport`).
    var mediaTransport: String? = nil
    /// False only for a title another device started here, which plays that
    /// file or none. Nil leaves the key out.
    var allowAlternateVersions: Bool? = nil
}

struct PlaybackV3TrackIdentity: Codable, Equatable {
    let id: String
    let index: Int?
}

struct PlaybackV3SelectedTracks: Codable, Equatable {
    let audio: PlaybackV3TrackIdentity?
    let subtitle: PlaybackV3TrackIdentity?
}

struct PlaybackV3Failure: Codable, Equatable {
    let classification: String
    let message: String?
    let decoderName: String?
}

struct PlaybackV3ReplanRequest: Codable, Equatable {
    let protocolVersion: Int
    let clientFeatures: [String]
    let operation: String
    let playbackAttemptId: String
    let replanRequestId: String
    let failedPlanId: String
    let planAttemptId: String
    /// The key the server minted for the plan being replaced, echoed verbatim.
    /// Clients never compute one.
    let planAttemptKey: String
    let attemptedPlanKeys: [String]
    let attemptCount: Int
    let qualityPreference: String
    let positionSeconds: Double
    let metered: Bool
    let bandwidthEstimateKbps: Int?
    let bandwidthCapKbps: Int?
    let selectedTracks: PlaybackV3SelectedTracks
    /// Absent for intent operations (`track_change`, `quality_change`) and
    /// `seek_reanchor`, which describe desired state rather than a failure.
    let failure: PlaybackV3Failure?
    /// Client-side state the server should fold into the next attempt key, so
    /// a locally-mutated route does not collide with the plan it replaced.
    let localMutations: [String]
    let clientCapabilities: PlaybackV3CodecCapabilities
    let clientPlaybackContext: PlaybackV3ClientContext
    /// As on the start request. A replan names its own transport: Silo reads
    /// a missing field as regular, not as the transport the attempt started
    /// with.
    var mediaTransport: String? = nil
}

struct PlaybackV3RouteEvent: Codable, Equatable {
    let protocolVersion: Int
    let playbackAttemptId: String
    let sessionId: String?
    let planId: String?
    let planAttemptId: String?
    let planAttemptKey: String?
    let event: String
    let failureClassification: String?
    let fallbackReason: String?
    let appliedQuirkIds: [String]
    let quirkRegistryRevision: String?
    let outputContextId: String?
    let diagnostics: [String: String]
}

struct PlaybackV3Stream: Codable, Equatable {
    let url: String
    let `protocol`: String
    let container: String?
    let mimeType: String?
    let headers: [String: String]
    let headerRefresh: String
    let headerRefreshUrl: String?
}

struct PlaybackV3Timeline: Codable, Equatable {
    let sourceStartSeconds: Double
    let streamOriginSeconds: Double
    let playerStartSeconds: Double
    let timelineOffsetSeconds: Double
    let seekWindowStartSeconds: Double?
    let seekWindowEndSeconds: Double?
    let canSeekAnywhere: Bool
    let seekRestoration: String
}

struct PlaybackV3EffectiveRecipe: Codable, Equatable {
    let videoCodec: String?
    let audioCodec: String?
    let width: Int?
    let height: Int?
    let frameRate: Double?
    let bitrateKbps: Int?
    let dynamicRange: String?
    let audioChannels: Int?
    let audioLayout: String?
}

struct PlaybackV3SourceDescriptor: Codable, Equatable {
    let mediaFileId: Int
    /// Full runtime of the source, or nil when the server does not know it.
    ///
    /// Optional so a server predating the field still decodes: every
    /// non-Optional property here is a required key, and a `keyNotFound`
    /// would fail the whole plan.
    ///
    /// This is the whole file, never `total - sourceStartSeconds` and never
    /// adjusted by `timelineOffsetSeconds`. Do not substitute the player's
    /// reported duration: on an HLS copy remux that is the window produced so
    /// far, not the runtime.
    let durationSeconds: Double?
    let container: String?
    let videoCodec: String?
    let videoProfile: String?
    let videoLevel: Int?
    let bitDepth: Int?
    let colorRange: String?
    let width: Int?
    let height: Int?
    let frameRate: Double?
    let bitrateKbps: Int?
    let dynamicRange: String?
    let hdr10Plus: Bool
    let dolbyVisionProfile: Int?
    let dvBlCompatId: Int?
    let dvEnhancementLayer: String
    let audioCodec: String?
    let audioChannels: Int?
    let audioLayout: String?
    let videoCopyUnsafe: Bool?
}

struct PlaybackV3VideoClaims: Codable, Equatable {
    let hdr10: Bool
    let hdr10Plus: Bool
    let hlg: Bool
    let dolbyVision: Bool
    let dolbyVisionReason: String?
}

struct PlaybackV3AudioClaims: Codable, Equatable {
    let codec: String?
    let passthrough: Bool
    let atmosPreserved: Bool
    let dtsVariant: String?
    let reason: String?
}

struct PlaybackV3SubtitleClaims: Codable, Equatable {
    let assStylingPreserved: Bool
    let bitmapOverlay: Bool
    let bitmapSidecar: Bool
    let reason: String?
}

struct PlaybackV3ValidationClaims: Codable, Equatable {
    let video: PlaybackV3VideoClaims
    let audio: PlaybackV3AudioClaims
    let subtitles: PlaybackV3SubtitleClaims
}

struct PlaybackV3SubtitleArtifact: Codable, Equatable {
    let url: String
    let mimeType: String
    let format: String
    let timingOriginSeconds: Double
}

/// One selectable subtitle track, as the server sees it.
///
/// `combinedIndex` is a dense server-assigned ordinal over embedded, external
/// and downloaded tracks together. It is not an index into any client-side
/// array.
struct PlaybackV3SubtitleInventoryItem: Codable, Equatable {
    let trackId: String
    let combinedIndex: Int
    let source: String
    let codec: String?
    let language: String?
    let label: String?
    let forced: Bool
    let `default`: Bool
    let hearingImpaired: Bool
    let delivery: String
    let url: String?
    let fontBundleUrl: String?
    /// Embedded tracks only: the track's FFmpeg stream index in the media
    /// file, the namespace of `subtitle.embedded.stream_index` and of the
    /// sidecar URL's `embedded_stream_index`. Absent from older servers.
    var streamIndex: Int? = nil
}

struct PlaybackV3EmbeddedSubtitle: Codable, Equatable {
    let streamIndex: Int
    var containerTrackId: String? = nil
}

struct PlaybackV3SubtitleDecision: Codable, Equatable {
    let mode: String
    let trackId: String?
    let artifact: PlaybackV3SubtitleArtifact?
    var embedded: PlaybackV3EmbeddedSubtitle? = nil
    /// Every subtitle track for this plan. Select a track by echoing an
    /// entry's `trackId` or `combinedIndex`, never by counting tracks, adding
    /// up arrays or taking max(index) + 1.
    let inventory: [PlaybackV3SubtitleInventoryItem]
}

struct PlaybackV3AppliedQuirk: Codable, Equatable {
    let id: String
    let registryRevision: String
    let action: String
    let reason: String?
}

struct PlaybackV3DegradationWarning: Codable, Equatable {
    let code: String
    let message: String
}

struct PlaybackV3AvailableQuality: Codable, Equatable {
    let label: String
    /// Optional server-owned presentation label for compound quality rungs.
    let displayName: String?
    /// Audio-only quality rungs have no meaningful video height.
    let height: Int?
    /// Nil when the server doesn't know it: Silo leaves a zero out, as for a
    /// lower version it hasn't read a bitrate from. A required key here would
    /// fail the whole plan.
    let bitrateKbps: Int?
    let preservesSource: Bool
}

struct PlaybackV3Plan: Codable, Equatable {
    var nativeApiMajor: Int? = nil
    /// The path Silo says carries this plan's media: `direct` or `regular`.
    /// Nil from a server older than the field. Vivid plays a plan through
    /// the direct path only when it also asked for it.
    var mediaTransport: String? = nil
    let protocolVersion: Int
    let planId: String
    let sessionId: String?
    let expiresAt: String?
    let delivery: String
    /// Server-minted identity for this attempt. Echo it on replan and route
    /// events; the client never computes one.
    let planAttemptKey: String
    let stream: PlaybackV3Stream
    let timeline: PlaybackV3Timeline
    let selectedTracks: PlaybackV3SelectedTracks
    let effectiveRecipe: PlaybackV3EffectiveRecipe
    let claims: PlaybackV3ValidationClaims
    let subtitle: PlaybackV3SubtitleDecision
    let transformations: [PlaybackV3Transformation]
    let appliedQuirks: [PlaybackV3AppliedQuirk]
    let runtimeCorrections: [String]
    let degradationWarnings: [PlaybackV3DegradationWarning]
    let decisionReason: String
    let requestedMediaFileId: Int
    let effectiveMediaFileId: Int
    let source: PlaybackV3SourceDescriptor
    let subtitleFidelityPolicy: String
    /// Quality rungs the server will honour for a `quality_change` replan.
    let availableQualities: [PlaybackV3AvailableQuality]
}

extension PlaybackV3Plan {
    /// The one inventory row this plan's subtitle decision names.
    ///
    /// Everything that needs the selected row resolves it here, so the
    /// picker, the load spec, the renewal intent and the session projection
    /// can't disagree. The order matches the Android resolver
    /// (`resolvedSelectedSubtitleIndex`): `selected_tracks.subtitle.index`
    /// first, then its stable `id`. The last match, on `subtitle.track_id`, is
    /// Apple-only: an older shape this client still accepts, which never
    /// outranks the neutral identity.
    ///
    /// `subtitle.mode` isn't consulted. The picker, which has to tell Off
    /// from selected but not drawn locally, checks that itself.
    var selectedSubtitleInventoryItem: PlaybackV3SubtitleInventoryItem? {
        if let index = selectedTracks.subtitle?.index,
           let byIndex = subtitle.inventory.first(where: { $0.combinedIndex == index }) {
            return byIndex
        }
        if let id = selectedTracks.subtitle?.id,
           let byIdentity = subtitle.inventory.first(where: { $0.trackId == id }) {
            return byIdentity
        }
        if let trackId = subtitle.trackId {
            return subtitle.inventory.first { $0.trackId == trackId }
        }
        return nil
    }

    /// The selected combined ordinal, falling back to the wire index when the
    /// inventory names no row for it (a transitional plan can still be
    /// executable without publishing the row).
    var selectedSubtitleCombinedIndex: Int? {
        selectedSubtitleInventoryItem?.combinedIndex ?? selectedTracks.subtitle?.index
    }
}

struct PlaybackV3Terminal: Codable, Equatable {
    let reason: String
    let message: String
    let retryable: Bool
}

struct PlaybackV3DecisionResponse: Codable, Equatable {
    var nativeApiMajor: Int? = nil
    let protocolVersion: Int?
    let serverFeatures: [String]
    let outcome: String?
    let sessionId: String?
    let playbackPlan: PlaybackV3Plan?
    let terminal: PlaybackV3Terminal?
}

struct PlaybackV3CapabilityResponse: Codable, Equatable {
    var nativeApiMajor: Int? = nil
    let enabled: Bool
    let protocolVersions: [Int]
    let features: [String]
    let deliveries: [String]
    let transformations: [PlaybackV3Transformation]
    let reason: String?
}

enum PlaybackV3DecisionValidation: Equatable {
    case playable(plan: PlaybackV3Plan, sessionId: String)
    case terminal(PlaybackV3Terminal)
    case incompatible(allocatedSessionId: String?)
}

extension PlaybackV3DecisionResponse {
    /// A playable plan needs protocol 3 with `playback_plan_v3`, a `playable`
    /// outcome, a session, plan id and stream URL, a known header refresh and
    /// a supported delivery. `adaptation_unavailable` is terminal; anything
    /// else is incompatible.
    func validatedForApple() -> PlaybackV3DecisionValidation {
        guard protocolVersion == PlaybackProtocolV3.version,
              serverFeatures.contains(PlaybackProtocolV3.planFeature) else {
            return .incompatible(allocatedSessionId: sessionId)
        }
        if outcome == "adaptation_unavailable" {
            return .terminal(terminal ?? PlaybackV3Terminal(
                reason: "invalid_terminal_response",
                message: "The server could not produce a playable Apple route.",
                retryable: false
            ))
        }
        guard outcome == "playable",
              let plan = playbackPlan,
              plan.protocolVersion == PlaybackProtocolV3.version,
              let sessionId = plan.sessionId ?? sessionId,
              !sessionId.isEmpty,
              !plan.planId.isEmpty,
              !plan.stream.url.isEmpty,
              ["none", "session"].contains(plan.stream.headerRefresh) else {
            return .incompatible(allocatedSessionId: sessionId)
        }
        guard PlaybackProtocolV3.PlanDelivery.supported.contains(plan.delivery) else {
            return .incompatible(allocatedSessionId: sessionId)
        }
        return .playable(plan: plan, sessionId: sessionId)
    }
}
