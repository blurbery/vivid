import Foundation

/// Silo's live subtitle translation, as the player uses it.
///
/// The viewer picks a text subtitle track and a language. The player asks
/// Silo to translate it (`POST /api/v2/subtitles/ai/translate`) with the
/// playback session's ID and the playhead, so Silo sends the translated
/// lines over that session's realtime channel as it makes them, starting
/// near the playhead. When the job finishes Silo stores the result and names
/// it in the completed event, and the player moves from the live track to
/// that stored subtitle, which is an ordinary subtitle file from then on.
///
/// This file holds the parts with no player behind them: what can be
/// translated, the request and its answers, the realtime payloads and the
/// state of one translation. `PlayerViewModel+SiloTranslation` drives them.
enum SiloSubtitleTranslation {
    /// The live track's picker row. It sits above the server sidecar ID
    /// space and the engine's own IDs, and below OpenSubtitles files.
    static let liveTrackID: Int64 = 8_000_000_000

    // MARK: - Sources

    /// Formats Silo reads from a subtitle file beside the media or one it
    /// stores. The file's own streams are read out by Silo, so any text
    /// stream will do.
    private static let fileCodecs: Set<String> = ["srt", "subrip", "vtt", "webvtt"]

    /// Whether Silo can translate an inventory item: one of the file's own
    /// text streams, or a SubRip or WebVTT file. Silo refuses anything else
    /// only after the job has started, so it isn't offered.
    static func isTranslatable(_ item: PlaybackV3SubtitleInventoryItem) -> Bool {
        guard item.combinedIndex >= 0 else { return false }
        let codec = item.codec?.lowercased() ?? ""
        switch item.source {
        case "embedded": return !SubtitleCodecClassifier.isBitmap(item.codec)
        case "external", "downloaded": return fileCodecs.contains(codec)
        default: return false
        }
    }

    /// A subtitle track Silo can translate. `combinedIndex` is the plan's
    /// index for it, which the request sends back as it is.
    struct Source: Identifiable, Equatable {
        let combinedIndex: Int
        let language: String?
        /// The track as a picker row, for its labels.
        let row: PlayerTrack
        var id: Int { combinedIndex }
    }

    /// The translatable tracks of a plan's inventory, in its order.
    static func sources(in inventory: [PlaybackV3SubtitleInventoryItem]) -> [Source] {
        inventory.filter(isTranslatable).map { item in
            Source(
                combinedIndex: item.combinedIndex,
                language: item.language,
                row: PlayerTrack(
                    trackId: SubtitleTrackIdSpace.makeSidecarTrackId(urlIndex: item.combinedIndex), kind: .sub,
                    title: item.label, lang: item.language, codec: item.codec, audioChannelCount: nil, bitrate: nil,
                    isDefault: item.default, isForced: item.forced, isHearingImpaired: item.hearingImpaired,
                    isExternal: item.source != "embedded", isSelected: false, ffIndex: item.streamIndex,
                    srcId: item.combinedIndex
                )
            )
        }
    }

    /// The language a translation starts on: the Subtitles language setting
    /// (the device's caption language when Vivid follows the device), or
    /// Vivid's own language when that names none.
    static func defaultTargetLanguage(
        followsSystemCaptions: Bool,
        systemLanguages: [String],
        preferredSubtitleLanguage: String,
        appLanguage: String
    ) -> String {
        let preference = followsSystemCaptions ? systemLanguages.first : preferredSubtitleLanguage
        if let preference = preference?.trimmingCharacters(in: .whitespacesAndNewlines), !preference.isEmpty,
           preference != PlaybackPrefSentinel.none, preference != PlaybackPrefSentinel.inherit,
           preference != PlaybackPrefSentinel.originalLanguage {
            return preference
        }
        return appLanguage.isEmpty ? "en" : appLanguage
    }

    // MARK: - Requests

    /// The body of a translate request. Silo's IDs are strings on the wire.
    struct StartRequest: Encodable, Equatable {
        let mediaFileId: String
        var kind = "translate"
        let sourceIndex: Int
        let sourceLanguage: String
        let targetLanguage: String
        let sessionId: String
        let startPosition: Double

        init(fileID: Int, source: Source, targetLanguage: String, sessionID: String, position: Double) {
            mediaFileId = String(fileID)
            sourceIndex = source.combinedIndex
            sourceLanguage = source.language?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            self.targetLanguage = targetLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
            sessionId = sessionID
            startPosition = position.isFinite ? max(0, position) : 0
        }
    }

    /// Whether subtitle translation is on for this server, account and
    /// profile (`GET /api/v2/subtitles/ai/status`).
    struct Status: Decodable, Equatable {
        let enabled: Bool
    }

    /// A translation job as Silo reports it.
    struct Job: Decodable, Equatable {
        let id: String
        let status: String
        var progress: Double?
        var resultSubtitleId: String?
        var errorMessage: String?

        var jobID: Int64? { Int64(id) }
        var storedSubtitleID: Int? { resultSubtitleId.flatMap(Int.init) }
        var isCompleted: Bool { status == "completed" }
        var isFailed: Bool { status == "failed" || status == "cancelled" }
    }

    struct StartResponse: Decodable, Equatable {
        let job: Job
        /// False when Silo joined this request onto a job already running,
        /// which sends its lines to whoever started it.
        var liveDeliveryAttached: Bool?
    }

    struct JobResponse: Decodable, Equatable {
        let job: Job
    }

    /// Why Silo didn't take a translate request.
    enum StartFailure: Equatable {
        /// The account's translation limit is used up for now (429).
        case limitReached
        /// Translation is off or not set up (501 or 503), or the server
        /// has no v2 API.
        case unavailable
        /// Anything else, including a 404, which here is a playback session
        /// Silo no longer has.
        case other

        init(_ error: Error) {
            guard case HTTPError.http(let statusCode, _) = error else {
                self = .other
                return
            }
            switch statusCode {
            case 429: self = .limitReached
            case 501, 503: self = .unavailable
            default: self = .other
            }
        }
    }

    /// What a failed status check says about translation: off when the
    /// server has no such route or refuses this profile (403, 404), and
    /// unknown (nil) for anything that may pass, such as an expired token
    /// (401) or a dropped connection, so the next load asks again.
    static func enabledAfterStatusFailure(_ error: Error) -> Bool? {
        guard case HTTPError.http(let statusCode, _) = error, [403, 404].contains(statusCode) else { return nil }
        return false
    }

    // MARK: - Realtime events

    /// One translated line, in seconds on the movie's timeline.
    struct Line: Equatable {
        let start: Double
        let end: Double
        let text: String
    }

    /// A translation event for the playing file, read from its payload.
    enum Event: Equatable {
        case started(jobID: Int64, total: Int, language: String?, label: String?)
        case lines(jobID: Int64, lines: [Line], done: Int, total: Int)
        case completed(jobID: Int64, storedSubtitleID: Int?, track: PlaybackV3SubtitleInventoryItem?)
        case failed(jobID: Int64, message: String?)

        var jobID: Int64 {
            switch self {
            case .started(let jobID, _, _, _), .lines(let jobID, _, _, _),
                 .completed(let jobID, _, _), .failed(let jobID, _):
                return jobID
            }
        }
    }

    /// The event a realtime envelope carries, or nil when it isn't a
    /// translation event, names another file or has no job.
    static func event(_ name: PlaybackRealtimeEventName, payload: PlaybackRealtimePayload, fileID: Int) -> Event? {
        guard payload.int(forKeys: "file_id") == fileID,
              let jobID = payload.int(forKeys: "job_id").map(Int64.init) else { return nil }
        switch name {
        case .subtitleTranslationStarted:
            return .started(jobID: jobID, total: max(0, payload.int(forKeys: "total_cues") ?? 0),
                            language: payload.string(forKeys: "language"), label: payload.string(forKeys: "label"))
        case .subtitleTranslationCues:
            return .lines(jobID: jobID, lines: lines(payload["cues"]),
                          done: max(0, payload.int(forKeys: "done") ?? 0), total: max(0, payload.int(forKeys: "total") ?? 0))
        case .subtitleTranslationCompleted:
            return .completed(jobID: jobID, storedSubtitleID: payload.int(forKeys: "subtitle_id"),
                              track: storedTrack(payload["track"]))
        case .subtitleTranslationFailed:
            return .failed(jobID: jobID, message: payload.string(forKeys: "message"))
        default:
            return nil
        }
    }

    private static func lines(_ value: PlaybackRealtimeValue?) -> [Line] {
        guard case .array(let items) = value else { return [] }
        return items.compactMap { item in
            guard case .object(let fields) = item, let start = fields.number(forKeys: "start"),
                  let end = fields.number(forKeys: "end"), let text = fields.string(forKeys: "text"),
                  start.isFinite, end.isFinite, start >= 0, end > start else { return nil }
            return Line(start: start, end: end, text: text)
        }
    }

    /// The stored subtitle a completed event names, as the plan would list
    /// it. An older Silo sends none.
    private static func storedTrack(_ value: PlaybackRealtimeValue?) -> PlaybackV3SubtitleInventoryItem? {
        guard let value, case .object = value, let data = try? JSONEncoder().encode(value) else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try? decoder.decode(PlaybackV3SubtitleInventoryItem.self, from: data)
    }

    // MARK: - One translation

    /// A translation the player asked for, from the request until its
    /// stored subtitle takes over or it fails.
    struct Session {
        /// What an event or a job report changed, for the player to act on.
        enum Change: Equatable {
            case none
            /// The progress the row shows changed.
            case progress
            /// New lines arrived; the live track's cues changed too.
            case lines
            /// Silo finished and stored the subtitle.
            case completed(storedSubtitleID: Int?, track: PlaybackV3SubtitleInventoryItem?)
            case failed(message: String?)
        }

        /// A live track never holds more lines than this.
        static let maximumLines = 100_000

        let fileID: Int
        let targetLanguage: String
        /// The subtitle showing before the translation took over, put back
        /// if it fails.
        let previousSubtitleID: Int64?
        /// What that subtitle is when its row can move: the stored subtitle
        /// it names, or the stream in the file it stands for. A reload can
        /// list either at another row ID.
        let previousStoredSubtitleID: Int?
        let previousStreamIndex: Int?
        /// Nil until Silo answers the request.
        private(set) var jobID: Int64?
        /// The translated lines so far, in arrival order, as the cues the
        /// subtitle overlay draws. SubRip styling is read as it is for a
        /// subtitle file.
        private(set) var cues: [SubtitleCue] = []
        private(set) var done = 0
        private(set) var total = 0
        /// The job's own progress (0 to 1), used until an event counts lines.
        private(set) var reportedProgress: Double?
        /// Whether Silo has finished and only its stored subtitle's row is
        /// still to come.
        private(set) var isFinishing = false
        /// The stored subtitle Silo finished with, when it named one.
        private(set) var storedSubtitleID: Int?
        /// Whether the viewer still has the live track on. Another pick, or
        /// Off, leaves the translation running without showing it.
        var showsLiveTrack = true
        /// Events that arrived before Silo answered the request.
        private var early: [Event] = []

        init(fileID: Int, targetLanguage: String, previousSubtitleID: Int64?,
             previousStoredSubtitleID: Int? = nil, previousStreamIndex: Int? = nil) {
            self.fileID = fileID
            self.targetLanguage = targetLanguage
            self.previousSubtitleID = previousSubtitleID
            self.previousStoredSubtitleID = previousStoredSubtitleID
            self.previousStreamIndex = previousStreamIndex
        }

        /// Progress as a whole percentage, or nil while it isn't known.
        /// Short of 100 until the stored subtitle is in.
        var percent: Int? {
            let fraction: Double
            if total > 0 {
                fraction = Double(done) / Double(total)
            } else if let reportedProgress {
                fraction = reportedProgress
            } else {
                return nil
            }
            let bounded = min(1, max(0, fraction))
            return min(99, Int((bounded * 100).rounded(.down)))
        }

        /// Takes Silo's answer to the request, then replays the events that
        /// arrived ahead of it. Returns their changes in order.
        mutating func begin(_ job: Job) -> [Change] {
            guard jobID == nil, let id = job.jobID else { return [] }
            jobID = id
            let held = early
            early = []
            return [apply(job)] + held.map { apply($0) }
        }

        /// Applies a realtime event. Events for another job are ignored, and
        /// events ahead of the request's answer are held for `begin`.
        mutating func apply(_ event: Event) -> Change {
            guard let jobID else {
                if early.count < 64 { early.append(event) }
                return .none
            }
            guard event.jobID == jobID else { return .none }
            if isFinishing {
                // The job's own state can say it finished before the event
                // does, and only the event names the stored subtitle's row.
                guard case .completed(_, let storedSubtitleID, let track) = event, track != nil else { return .none }
                if self.storedSubtitleID == nil { self.storedSubtitleID = storedSubtitleID }
                return .completed(storedSubtitleID: self.storedSubtitleID, track: track)
            }
            switch event {
            case .started(_, let total, _, _):
                self.total = total
                return .progress
            case .lines(_, let new, let done, let total):
                for line in new.prefix(max(0, Self.maximumLines - cues.count)) {
                    let (body, placement) = VividSubtitleLoader.textCue(line.text)
                    cues.append(SubtitleCue(id: cues.count, startTime: line.start, endTime: line.end,
                                            body: body, placement: placement))
                }
                self.done = done
                if total > 0 { self.total = total }
                return new.isEmpty ? .progress : .lines
            case .completed(_, let storedSubtitleID, let track):
                isFinishing = true
                self.storedSubtitleID = storedSubtitleID
                return .completed(storedSubtitleID: storedSubtitleID, track: track)
            case .failed(_, let message):
                return .failed(message: message)
            }
        }

        /// Silo no longer has the job, so nothing more will arrive: the row
        /// stops saying it's translating and keeps the lines it has.
        mutating func jobLost() {
            isFinishing = true
        }

        /// Applies the job as Silo reports it when asked: its progress, and
        /// how it ended when no event said.
        mutating func apply(_ job: Job) -> Change {
            guard job.jobID == jobID, !isFinishing else { return .none }
            if job.isFailed { return .failed(message: job.errorMessage) }
            if job.isCompleted {
                isFinishing = true
                storedSubtitleID = job.storedSubtitleID
                return .completed(storedSubtitleID: job.storedSubtitleID, track: nil)
            }
            guard let progress = job.progress, progress.isFinite, progress != reportedProgress else { return .none }
            reportedProgress = min(1, max(0, progress))
            return total > 0 ? .none : .progress
        }

    }

    /// What the live track's row says under its name: "Translating… 42%",
    /// or "Translating…" while Silo hasn't said how far it is.
    static func progressLabel(percent: Int?) -> String {
        guard let percent else { return String(localized: "Translating…") }
        return String(localized: "Translating… \(percent)%", comment: "Subtitle translation progress as a percentage")
    }
}
