// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import AVFoundation
import Combine
import Foundation

/// Vivid's name for its engine. Upstream package and licence identities stay as they are.
enum LucidCore {
    static let name = "Lucid"
    static let path = "Lucid/mpv"
}

enum VividPlaybackEngineIdentity {
    static let name = LucidCore.name
}

// MARK: - Playback state

enum PlaybackState: Equatable {
    case idle, loading, playing, paused, seeking, ended, error(String)
}

enum PlaybackPhase: Equatable {
    case idle, loading, playing, paused, seeking, rebuffering, stalled(reconnecting: Bool), ended, error(String)
}

/// How the picture reaches the screen. Lucid uses `sampleBuffer`, or
/// `audio` for an audio-only load.
enum VideoRoute: String {
    case none, remoteBypass, loopback, sampleBuffer, audio

    var usesNativeVideoSession: Bool { self == .remoteBypass || self == .loopback }

    func isReceiverFetchable(hasCommittedLoad: Bool, hasCustomHeaders: Bool) -> Bool {
        guard hasCommittedLoad else { return false }
        switch self {
        case .loopback: return true
        case .remoteBypass: return !hasCustomHeaders
        case .none, .sampleBuffer, .audio: return false
        }
    }
}

enum VividNativeFrameReadiness {
    /// The current item's first frame, once, and never the outgoing item's.
    static func accepts(item: AnyObject, current: AnyObject?, outgoing: AnyObject?, alreadyPresented: Bool) -> Bool {
        !alreadyPresented && item === current && item !== outgoing
    }
}

/// A native caption renderer needs a new selection only after the item,
/// selected track or presentation destination changes.
struct VividNativeSubtitleHandoff {
    private struct Selection: Equatable {
        let item: ObjectIdentifier
        let track: Int?
        let active: Bool
    }

    private var applied: Selection?

    mutating func needsUpdate(item: AnyObject, track: Int?, active: Bool) -> Bool {
        let next = Selection(item: ObjectIdentifier(item), track: track, active: active)
        guard next != applied else { return false }
        applied = next
        return true
    }

    mutating func reset() {
        applied = nil
    }
}

enum VideoFormat {
    case sdr, hdr10, hdr10Plus, dolbyVision, hlg
}

// MARK: - Errors

struct PlaybackErrorInfo: Error, Equatable, LocalizedError {
    enum Kind: String {
        case sourceRefused, vodSourceFailed, nativeItemFailed, noPlayableTrackWithinBudget
        case masterPlaylistRejected, softwarePipelineFailed, audioBridgeProducedNoOutput
        case dolbyVisionRequiresHardware, demuxedAudioLiveUnsupported, audioTrackSwitchFailed, sourceRateLimited
        /// The shared audio session refused activation. It says nothing about
        /// the stream, so recovery must never step down to another route.
        case audioSessionUnavailable
    }

    let kind: Kind
    /// English, because recovery, diagnostics and the server read it.
    /// `PlaybackFailureText` shows it in the app's language.
    let message: String
    var underlyingDomain: String? = nil
    var underlyingCode: Int? = nil

    var errorDescription: String? { message }

    /// The URL error code of a refused source that a reload may recover from.
    var transientSourceCode: Int? {
        guard kind == .sourceRefused, underlyingDomain == NSURLErrorDomain,
              let code = underlyingCode, VividTransientRecoveryBudget.recognises(code) else { return nil }
        return code
    }

    /// Whether the error, or one it wraps (up to eight deep), is an HTTP
    /// authentication refusal.
    static func isHTTPAuthenticationFailure(_ error: Error, depth: Int = 0) -> Bool {
        guard depth < 8 else { return false }
        if let typed = error as? PlaybackErrorInfo {
            let refused401 = typed.kind == .sourceRefused
                && (typed.underlyingDomain == nil || typed.underlyingDomain == NSURLErrorDomain)
                && typed.underlyingCode == 401
            let nativeAuthentication = typed.kind == .nativeItemFailed
                && typed.underlyingDomain == NSURLErrorDomain
                && typed.underlyingCode == NSURLErrorUserAuthenticationRequired
            return refused401 || nativeAuthentication
        }
        let native = error as NSError
        if native.domain == NSURLErrorDomain && native.code == NSURLErrorUserAuthenticationRequired {
            return true
        }
        guard let underlying = native.userInfo[NSUnderlyingErrorKey] as? Error else { return false }
        return isHTTPAuthenticationFailure(underlying, depth: depth + 1)
    }
}

typealias PlaybackErrorKind = PlaybackErrorInfo.Kind

// MARK: - Failure messages

/// Vivid's own playback failure messages, as people see them.
///
/// Failure messages stay English while recovery handles them: their words
/// pick the replan classification and the diagnostics failure token, and
/// they are sent to the server and logged. The failure panel and notices
/// show them through here, in the app's language. Vivid's technical failures
/// (engine, protocol and route details) are shown in plain words that say
/// what the person can do, and the original message stays in logs and
/// diagnostics. Any other message, such as the server's own, shows as it is.
/// An error that isn't one of Vivid's playback failures goes through
/// `describe` first, so the system's text is never shown.
enum PlaybackFailureText {
    /// A failed load or replan in two forms: `message`, which recovery and
    /// the diagnostics token read, and `shown`, what the viewer sees instead.
    /// `shown` is nil for Vivid's own playback failures, whose message goes
    /// through `localized` where it's shown.
    static func describe(_ error: Error) -> (message: String, shown: String?) {
        if case PlayerViewModel.BeginFreshLoadError.startSessionTimeout = error {
            return ("The server didn't respond in time.", nil)
        }
        let described = (error as? LocalizedError)?.errorDescription ?? ""
        let message = described.isEmpty ? String(describing: error) : described
        // A request that got no reply. Its own text can name the server, so
        // `message` keeps only what the diagnostics token needs.
        var unanswered = error as? URLError
        if case HTTPError.network(let underlying) = error { unanswered = underlying as? URLError ?? URLError(.unknown) }
        if let unanswered {
            let reason = switch unanswered.code {
            case .timedOut: "The network request timed out."
            case .cancelled: "The network request was cancelled."
            default: "The network request failed (\(unanswered.errorCode))."
            }
            return (reason, ErrorState(error).message)
        }
        switch error {
        case HTTPError.http(let status, _):
            // Silo says why it refused, a stream limit for one.
            if status != 401, let reason = (error as? HTTPError)?.serverMessage, !namesAnAddress(reason) {
                return (message, reason)
            }
            return (message, ErrorState(error).message)
        case is HTTPError, APIError.httpError:
            return (message, ErrorState(error).message)
        case is APIError:
            return (message, couldNotPlay)
        case let refusal as PlaybackV3TerminalFailure:
            return (message, namesAnAddress(refusal.message) ? serverCouldNotPrepare : nil)
        default:
            return (message, described.isEmpty ? couldNotPlay : nil)
        }
    }

    // MARK: Logs

    /// Why a load or replan failed, for a public log line: a status, a reason
    /// code or an error's domain and code. Never the system's or the server's
    /// own text, which can name an address.
    @MainActor
    static func logReason(_ error: Error) -> String {
        switch error {
        case HTTPError.network(let underlying):
            return HTTPDiagnosticsErrorCode.classify(transport: underlying)
        case is URLError:
            return HTTPDiagnosticsErrorCode.classify(transport: error)
        case let http as HTTPError:
            return http.description
        case APIError.httpError(let status):
            return HTTPDiagnosticsErrorCode.http(status: status)
        case let refusal as PlaybackV3TerminalFailure:
            return "refused " + PlayerViewModel.playbackFailureToken(message: "", terminalReason: refusal.reason)
        case let load as VividPlaybackController.LoadFailure:
            return logReason(load.failure)
        case let failure as PlaybackErrorInfo:
            let code = failure.underlyingCode.map { " \(failure.underlyingDomain ?? "status") \($0)" } ?? ""
            return "\(failure.kind.rawValue)\(code): \(logText(failure.message))"
        default:
            let system = error as NSError
            return "\(system.domain) \(system.code)"
        }
    }

    /// A failure message for a public log line, left out when it names an
    /// address.
    static func logText(_ message: String) -> String {
        namesAnAddress(message) ? "[message with an address]" : MediaLogRedactor.sanitize(message)
    }

    // MARK: Addresses

    /// Whether text that may be the server's own names an address: a URL, an
    /// IP address or a host. File names, versions, times and codec names
    /// don't count, so a host whose name ends like a file isn't recognised.
    /// Anything else that could be either counts. A one-word host name
    /// is only recognised beside a port or in a network error's wording.
    /// Text longer than any message worth showing counts too, unread: it can
    /// be a whole error page.
    static func namesAnAddress(_ text: String) -> Bool {
        if text.utf8.count > 600 { return true }
        if text.range(of: networkWording, options: .regularExpression) != nil { return true }
        return hasHostWithPort(text) || hasDottedAddress(text) || hasIPv6Address(text)
    }

    /// A URL's scheme, or what Go's network errors say around a host.
    private static let networkWording =
        #"(?i)\b[a-z][a-z0-9+.-]*://|\blocalhost\b|\bno such host\b|\bdial (?:tcp|udp)"#

    /// The last part of a dotted word that makes it a file rather than a host.
    private static let fileExtensions: Set<String> = [
        "aac", "alac", "ass", "avi", "dll", "eac", "exe", "flac", "go", "idx", "iso", "jpeg", "jpg", "js", "json",
        "log", "mka", "mkv", "mov", "mpd", "mpeg", "mpg", "mts", "nfo", "ogg", "opus", "pgs", "png", "so", "srt",
        "ssa", "strm", "sub", "sup", "ts", "txt", "vob", "vtt", "wav", "webm", "webp", "wmv", "xml", "yaml", "yml",
    ]

    private static func matches(_ pattern: String, in text: String) -> [Range<String.Index>] {
        var found: [Range<String.Index>] = []
        var rest = text.startIndex..<text.endIndex
        while let match = text.range(of: pattern, options: .regularExpression, range: rest) {
            found.append(match)
            rest = match.upperBound..<text.endIndex
        }
        return found
    }

    /// Beside this, a low port is a port too, as in "connect to nas:445".
    private static let connectionWording =
        #"(?i)\bconnect(?:ing|ion)?\s+(?:to|refused|reset|timed out)\b|\bi/o timeout\b"#

    /// `nas:8096`, but not `status:503`.
    private static func hasHostWithPort(_ text: String) -> Bool {
        matches(#"[\p{L}][\p{L}\p{N}_-]*:\d{2,5}(?!\d)"#, in: text).contains { match in
            guard let port = text[match].split(separator: ":").last.flatMap({ Int($0) }) else { return false }
            return port == 80 || port == 443 || (1_024...65_535).contains(port)
                || (port > 0 && text.range(of: connectionWording, options: .regularExpression) != nil)
        }
    }

    private static func hasDottedAddress(_ text: String) -> Bool {
        matches(#"[\p{L}\p{N}_-]+(?:\.[\p{L}\p{N}_-]+)+"#, in: text).contains { match in
            let parts = text[match].split(separator: ".")
            guard let last = parts.last?.lowercased() else { return false }
            if parts.count == 4, parts.allSatisfy({ UInt8($0) != nil }) {
                // "version 4.10.2.0" reads like an IPv4 address.
                return text[..<match.lowerBound]
                    .range(of: #"(?i)\b(?:version|build|release)\s+$"#, options: .regularExpression) == nil
            }
            if last.hasPrefix("xn--") { return true }
            return last.count >= 2 && last.allSatisfy(\.isLetter) && !fileExtensions.contains(last)
        }
    }

    private static func hasIPv6Address(_ text: String) -> Bool {
        matches(#"[\p{L}\p{N}:.]*:[\p{L}\p{N}:.]*"#, in: text).contains { match in
            let word = String(text[match])
            let trimmed = word.trimmingCharacters(in: CharacterSet(charactersIn: ".:"))
            // Trimming a sentence's full stop or colon also takes an
            // address's own leading or trailing "::", so try both.
            return [word, trimmed, String(word.dropLast())].contains { candidate in
                var address = in6_addr()
                return candidate.contains(where: \.isHexDigit) && inet_pton(AF_INET6, candidate, &address) == 1
            }
        }
    }

    // MARK: Wording

    static func localized(_ message: String) -> String {
        if let exact = exact(message) { return exact }
        for template in templates where template.matches(message) {
            return template.shown(template.value(in: message))
        }
        return message
    }

    // Each case is the exact English message where it's made.
    private static func exact(_ message: String) -> String? {
        switch message {
        case "Audio output isn't available right now. Try again in a moment.":
            return String(localized: "Audio output isn't available right now. Try again in a moment.")
        case "The media stream ended before playback started.":
            return String(localized: "The media stream ended before playback started.")
        case "Playback could not be set up with the selected audio track.":
            return String(localized: "Playback could not be set up with the selected audio track.")
        case "Playback did not resume after reconnecting the media source.":
            return String(localized: "Playback did not resume after reconnecting the media source.")
        case "Playback did not resume after renewing authentication.":
            return String(localized: "Playback did not resume after renewing authentication.")
        case "The media stream ended before playback completion could be confirmed.":
            return String(localized: "The media stream ended before playback completion could be confirmed.")
        case "The server didn't respond in time.":
            return String(localized: "The server didn't respond in time.")
        case "Select a profile before starting playback.":
            return String(localized: "Select a profile before starting playback.")
        case "Playback stopped because it was paused for too long.":
            return String(localized: "Playback stopped because it was paused for too long.")
        case "The server ended this playback session.":
            return String(localized: "The server ended this playback session.")
        case "The playback surface is unavailable.",
             "Lucid could not initialise.",
             "Lucid is not available for this request.",
             "Lucid closed before the request finished.":
            return playerUnavailable
        case "Lucid did not open the source within 60 seconds.":
            return startTimedOut
        case "Lucid could not change playback speed.":
            return String(localized: "Couldn't change the playback speed. Try again.", comment: "Playback failure message")
        case "The Lucid seek did not complete.",
             "Reanchor the active stream at the requested source position.",
             "The server changed the route or playback intent during a V3 seek re-anchor.":
            return String(localized: "Playback couldn't move to that position. Try again.")
        case "The Apple audio output route changed.":
            return String(localized: "Playback couldn't continue after the audio output changed. Try again.", comment: "Playback failure message")
        case "The server could not be reached while renewing playback.":
            return String(localized: "Can't reach the server. Check your connection and try again.")
        case "The selected embedded subtitle is unavailable in the opened media.":
            return subtitlesUnavailable
        // `server_upgrade_required`: the Silo server lacks what this version
        // of Vivid needs, so updating the server is the fix.
        case "Your Silo server hasn't been updated to support the latest version of this app. Please update your server, or use an earlier compatible version of Vivid until the server has been updated.",
             "This server did not honor authenticated media transport for the playback plan.",
             "The server did not preserve authenticated media transport during replanning.":
            return serverNeedsUpdate
        case "Playback recovery exhausted the protocol V3 route ladder.",
             "The server returned a protocol V3 plan that already failed on this output route.":
            return couldNotPlay
        case "The server returned an incompatible protocol V3 playback plan.",
             "The server returned an incompatible protocol V3 replacement plan.",
             "The server could not produce a playable Apple route.",
             "The server selected a media version that is not present in the item response.",
             "The replacement plan selected an unavailable media version.":
            return serverCouldNotPrepare
        default:
            return nil
        }
    }

    /// Recovery tried every way it had to play the title.
    private static var couldNotPlay: String {
        String(localized: "Vivid couldn't play this. Try again, or go back and choose another version or quality.", comment: "Playback failure message")
    }

    /// The server's plan for this title isn't one this device can play.
    private static var serverCouldNotPrepare: String {
        String(localized: "The server couldn't prepare this to play on this device. Try again, or go back and choose another version or quality.", comment: "Playback failure message")
    }

    private static var serverNeedsUpdate: String {
        String(localized: "This Silo server needs an update before Vivid can play from it. Update Silo, or ask your server administrator to update it.", comment: "Playback failure message; Silo is the name of a media server")
    }

    private static var playerUnavailable: String {
        String(localized: "Vivid couldn't start the player. Try again.", comment: "Playback failure message")
    }

    private static var startTimedOut: String {
        String(localized: "The video took too long to start. Check your connection and try again.", comment: "Playback failure message")
    }

    private static var subtitlesUnavailable: String {
        String(localized: "Couldn't load the selected subtitles. Try again, or go back and choose other subtitles or turn them off.", comment: "Playback failure message")
    }

    /// An English message with one inserted value, such as an error code.
    /// The value is a technical detail for diagnostics, so what's shown
    /// leaves it out, though it can pick which message is shown.
    private struct Template: Sendable {
        let prefix: String
        let suffix: String
        let shown: @Sendable (String) -> String

        func matches(_ message: String) -> Bool {
            message.count > prefix.count + suffix.count
                && message.hasPrefix(prefix) && message.hasSuffix(suffix)
        }

        func value(in message: String) -> String {
            String(message.dropFirst(prefix.count).dropLast(suffix.count))
        }
    }

    /// What a status the server returned while renewing playback means for
    /// the person: sign in again, wait, or try again or choose another way.
    private static func renewalFailure(status: String) -> String {
        switch Int(status) {
        case 401, 403:
            return String(localized: "This server signed you out, or your sign-in timed out. Sign in again to continue.")
        case 429:
            return String(localized: "Too many requests. Please wait a moment and try again.")
        case .some(500...599):
            return String(localized: "The server ran into a problem. Try again in a moment.")
        default:
            return couldNotPlay
        }
    }

    private static let templates: [Template] = [
        Template(prefix: "Lucid playback failed (", suffix: ").") { _ in couldNotPlay },
        Template(prefix: "The server returned HTTP ", suffix: " while renewing playback.") { status in
            renewalFailure(status: status)
        },
        Template(prefix: "The server selected an unsupported V3 delivery: ", suffix: ".") { _ in serverCouldNotPrepare },
        Template(prefix: "The V3 playback transport is invalid: ", suffix: ".") { _ in serverCouldNotPrepare },
        Template(prefix: "The V3 plan requires an unsupported client transformation: ", suffix: ".") { _ in serverCouldNotPrepare },
        Template(prefix: "The V3 client transformation cannot be executed as planned: ", suffix: ".") { _ in serverCouldNotPrepare },
        Template(prefix: "The embedded subtitle selection is invalid: ", suffix: ".") { _ in subtitlesUnavailable },
        Template(prefix: "The V3 plan requires an unsupported runtime correction: ", suffix: ".") { _ in serverCouldNotPrepare },
        // Replan reasons, shown when a track or quality change can't start.
        Template(prefix: "User selected audio track ", suffix: ".") { _ in
            String(localized: "The audio track couldn't be switched. Try again.")
        },
        Template(prefix: "User selected playback quality ", suffix: ".") { _ in
            String(localized: "Couldn't change quality right now. Try again.")
        },
    ]
}

// MARK: - Tracks and load options

struct TrackInfo: Identifiable, Equatable {
    let id: Int
    var name: String = ""
    var codec: String = ""
    var language: String? = nil
    var channels: Int = 0
    var bitrate: Int64 = 0
    var isDefault = false
    var isForced = false
    var isHearingImpaired = false
    var isAtmos = false
    var isExternal = false
    var isNativelyRenderedSubtitle = false
    var sourceStreamIndex: Int? = nil
    /// `ExternalSubtitleTrack.embeddedTitle`.
    var embeddedTitle: String? = nil

    init(id: Int, name: String = "", codec: String = "", language: String? = nil, channels: Int = 0,
         bitrate: Int64 = 0, isDefault: Bool = false, isForced: Bool = false, isHearingImpaired: Bool = false,
         isAtmos: Bool = false, isExternal: Bool = false, isNativelyRenderedSubtitle: Bool = false,
         sourceStreamIndex: Int? = nil, embeddedTitle: String? = nil) {
        self.id = id
        self.name = name
        self.codec = codec
        self.language = language
        self.channels = channels
        self.bitrate = bitrate
        self.isDefault = isDefault
        self.isForced = isForced
        self.isHearingImpaired = isHearingImpaired
        self.isAtmos = isAtmos
        self.isExternal = isExternal
        self.isNativelyRenderedSubtitle = isNativelyRenderedSubtitle
        self.sourceStreamIndex = sourceStreamIndex
        self.embeddedTitle = embeddedTitle
    }
}

/// A subtitle file outside the media, downloaded or read by Vivid.
struct ExternalSubtitleTrack: Equatable, Sendable {
    let url: URL
    var name: String? = nil
    var language: String? = nil
    var isForced = false
    var isHearingImpaired = false
    var isDefault = false
    var httpHeaders: [String: String]? = nil
    var formatHint: String? = nil
    var sourceStreamIndex: Int32? = nil
    /// How far the file's timeline is known to run ahead of the media's.
    var nativeTimelineOffsetSeconds: Double = 0
    /// The media file's own title for the track, when `name` is a server's.
    var embeddedTitle: String? = nil
}

struct LoadOptions: Equatable, Sendable {
    var httpHeaders: [String: String] = [:]
    var matchContentEnabled = true
    var panelIsInHDRMode = false
    var audioOnly = false
    var nativeRemoteHLS = false
    var preserveASSMarkup = false
    var prepareNativeSubtitles = true
    var eagerNativeSubtitleReaders = false
    var nativeSubtitlePreferredLanguages: [String] = []
    var preferredAudioLanguages: [String] = []
    var preferredSubtitleLanguages: [String] = []
    var externalSubtitles: [ExternalSubtitleTrack] = []
    var forwardBufferSegments: Int? = nil
    var autoplay = true
    var audioTrackOrdinal: Int? = nil
    /// The source is one ranged file that Vivid may read for Lucid, in
    /// parallel ranges and with refreshed credentials reaching the live
    /// stream: Silo's `original_http` (its direct path included) and Emby or
    /// Jellyfin direct play. The reader takes it only over HTTPS or the
    /// device's loopback (`VividManagedStreamSource.isEligible`).
    var managedHTTPReader = false
    /// Provider direct play permits credential-free media redirects and has no Silo refresh hook.
    var isEmbyOrJellyfinFile = false
    /// Adds `VividMPVNetwork`'s reconnect, which brings server HLS in line
    /// with the reconnect mpv already gives files. Off for Silo's direct
    /// path, whose server HLS reconnects as before, so a lost path still
    /// goes straight to a replan. Only the reconnect is withheld there: a
    /// stored file on the direct path still gets the shorter timeout.
    var reconnectsDroppedConnections = true
    /// Off where the headers hold a key for one server only, as they'd go
    /// wherever it sends the player.
    var followsRedirects = true
    /// The source is a file exactly as the server stores it, read over the
    /// network, so a stall can be called sooner (`VividMPVNetwork`).
    var readsStoredFile = false
    /// A real channel from a playlist: an endless stream, which opens with
    /// `LiveBroadcastEngine`'s options as well. False for everything else.
    var isLiveBroadcast = false
    /// That channel's HLS playlist, nil when it's one endless stream.
    var broadcastPlaylist: LiveBroadcastPlaylist?
    /// It's a small picture beside another, and holds less of the channel.
    var isSmallBroadcast = false
}

/// Volume Boost, Enhanced Dialogue and Night Mode, as the player applies them.
struct VividAudioEnhancement: Equatable, Sendable {
    /// The boost levels Settings offers, as a percentage of the standard level.
    static let boostLevels = [125, 150, 175, 200]
    static let defaultBoostLevel = 150
    static let off = VividAudioEnhancement()

    /// Output level as a percentage of the standard level; 100 is no boost.
    var boostPercent = 100
    /// Lowers everything except dialogue, so voices stand out.
    var enhancedDialogue = false
    /// Night Mode: turns loud sounds down and quiet ones up. Only an engine
    /// with a compressor can apply it (``LucidAudioCapabilities``).
    var nightMode = false

    /// They all work on decoded audio, so any one turns passthrough off.
    var isActive: Bool { boostPercent > 100 || enhancedDialogue || nightMode }

    /// What an engine with these filters can apply. Night Mode without a
    /// compressor would only turn passthrough off, so it's dropped.
    func supported(by capabilities: LucidAudioCapabilities) -> VividAudioEnhancement {
        var supported = self
        if !capabilities.compressor { supported.nightMode = false }
        return supported
    }

    /// The boost as a signal gain: 200% doubles the level, which is +6.02 dB.
    var boostDecibels: Double {
        boostPercent > 100 ? 20 * log10(Double(boostPercent) / 100) : 0
    }

    /// The offered level nearest to a stored one, so a value written by
    /// another build still reads back as one of the choices.
    static func boostLevel(_ percent: Int) -> Int {
        // Bounded first, so a corrupt stored value can't overflow the distance.
        let percent = min(max(percent, 0), 1_000)
        return boostLevels.min { abs($0 - percent) < abs($1 - percent) } ?? defaultBoostLevel
    }
}

/// Audio Delay: how much later (or, below zero, earlier) the sound plays than
/// the picture, for speakers and headphones that add their own delay.
enum VividAudioDelay {
    static let rangeMs = -2_000...2_000
    static let stepMs = 50

    /// A delay as the player shows it, signed when it is later. Subtitle
    /// Delay shows its value the same way.
    static func label(_ milliseconds: Int) -> String {
        if milliseconds > 0 {
            return String(localized: "+\(milliseconds) ms", comment: "Audio or subtitle delay in milliseconds, later")
        }
        return String(localized: "\(milliseconds) ms", comment: "Audio or subtitle delay in milliseconds")
    }

    /// A stored or requested delay as one of the offered steps.
    static func snapped(_ milliseconds: Int) -> Int {
        let bounded = min(max(milliseconds, rangeMs.lowerBound), rangeMs.upperBound)
        return Int((Double(bounded) / Double(stepMs)).rounded()) * stepMs
    }
}

struct MediaChapter: Identifiable {
    let id: Int
    let name: String
    let startSeconds: Double
}

struct SystemCaptionRequest {
    let language: String?
}

struct StartupProgress {
    let checkpoint: String
}

@MainActor
final class PlaybackClock: ObservableObject {
    @Published var currentTime: Double = 0
}

// MARK: - Subtitle cues

struct SubtitleColor: Equatable {
    let r: UInt8
    let g: UInt8
    let b: UInt8
}

struct SubtitleTextRun {
    let text: String
    var color: SubtitleColor? = nil
    var isBold = false
    var isItalic = false
    var isUnderlined = false
    var isStruckThrough = false
    var fontName: String? = nil
    var fontSize: Double? = nil

    /// Every attribute but the text matches.
    func sameStyle(as other: SubtitleTextRun) -> Bool {
        color == other.color && isBold == other.isBold && isItalic == other.isItalic
            && isUnderlined == other.isUnderlined && isStruckThrough == other.isStruckThrough
            && fontName == other.fontName && fontSize == other.fontSize
    }
}

struct SubtitleTextPlacement {
    /// An ASS `\an` alignment, 1 to 9.
    var alignment: Int? = nil
    var position: CGPoint? = nil
}

struct SubtitleImage {
    let cgImage: CGImage
    let position: CGRect
    let canvasSize: CGSize
}

struct SubtitleCue: Identifiable {
    enum Body {
        case text(String)
        case richText([SubtitleTextRun])
        case image(SubtitleImage)
    }

    let id: Int
    let startTime: Double
    let endTime: Double
    let body: Body
    var placement: SubtitleTextPlacement? = nil
}

// MARK: - Statistics and Picture in Picture

struct LiveTelemetry: Equatable {
    var forwardBufferSeconds: Double? = nil
    var displayCushionSeconds: Double? = nil
    var readerWindowAheadBytes: Int? = nil
    var observedFps: Double? = nil
    var droppedFrameCount: Int? = nil
    var accumulatedFrameDelaySeconds: Double? = nil
    var avSyncGapMs: Double? = nil
    var instantBitrateMbps: Double? = nil
    var averageBitrateMbps: Double? = nil
    var audioBridgeBitrateMbps: Double? = nil
    var networkThroughputMbps: Double? = nil
    var networkTransferredBytes: Int64? = nil
    var cachedBytes: Int64? = nil
    var demuxerBytesFetched: Int64 = 0
    var producerRestartCount: Int = 0
    var rssMb: Int = 0
}

@MainActor
final class VividDiagnostics: ObservableObject {
    @Published var liveTelemetry: LiveTelemetry?
}

/// What Picture in Picture needs from the engine for the core's layer.
@MainActor
final class SampleBufferPiPSource {
    let layer: AVSampleBufferDisplayLayer
    private weak var engine: VividEngine?

    init(layer: AVSampleBufferDisplayLayer, engine: VividEngine) {
        self.layer = layer
        self.engine = engine
    }

    var isPaused: Bool { engine?.state != .playing }

    /// The window's Play and Pause are the viewer's own, so the engine's
    /// owner carries them out like the player's buttons.
    func setPlaying(_ value: Bool) {
        engine?.windowTransportRequested(playing: value)
    }

    /// Where a programme from a live TV channel's past lies in its stream,
    /// whose own length says nothing. Only live TV's player sets it.
    var programmeRange: (() -> CMTimeRange?)?

    /// The whole duration once it's known, otherwise an open range.
    func timeRange() -> CMTimeRange {
        if let range = programmeRange?() { return range }
        guard let engine, engine.duration > 0 else {
            return CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
        }
        return CMTimeRange(start: .zero, duration: CMTime(seconds: engine.duration, preferredTimescale: 600))
    }

    /// Only the player knows the source timeline and any pending seek.
    var onSkip: ((Double) -> Void)?

    func skip(by seconds: Double) {
        guard seconds.isFinite, engine?.softwarePiPSource === self else { return }
        onSkip?(seconds)
    }
}
