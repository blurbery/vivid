import Foundation

/// What a playlist's channel sets on top of every load's engine options. The
/// engine reads these only for `LoadOptions.isLiveBroadcast`.
enum LiveBroadcastEngine {
    typealias Option = (name: String, value: String)

    /// `playlist` is nil for a stream that never ends (`.ts`). `isSmall` for a
    /// small picture beside another.
    static func options(for playlist: LiveBroadcastPlaylist?, isSmall: Bool = false) -> [Option] {
        if let playlist, let past = playlist.past { return opening + Self.past(past) }
        return (isSmall ? smallRoom : usualRoom) + opening + (playlist.map(segments) ?? endless)
    }

    /// The most it holds ahead of the picture: half a minute of a 1080p
    /// channel at 25 Mbps fits, and most use a tenth of it. Nothing is held
    /// behind, as most channels have nothing to skip back to.
    static let memory = VividDemuxerCacheBudget(forwardBytes: 96 * VividDemuxerCacheBudget.mebibyte, backBytes: 0)

    /// What every channel opens with, and goes back to after a pause.
    static let usualRoom: [Option] = [
        ("demuxer-max-bytes", String(memory.forwardBytes)),
        ("demuxer-max-back-bytes", String(memory.backBytes)),
        ("demuxer-donate-buffer", "no"),
    ]

    /// A small picture's in multiview: eleven seconds at 25 Mbps. A stream that
    /// never ends arrives only as fast as it plays, so it's seldom full.
    static let smallRoom = room(small: 32)
    /// After a memory warning.
    static let leastRoom = room(small: 16)

    private static func room(small mebibytes: Int) -> [Option] {
        [("demuxer-max-bytes", String(mebibytes * VividDemuxerCacheBudget.mebibyte)), ("demuxer-max-back-bytes", "0"),
         ("demuxer-donate-buffer", "no")]
    }

    /// The last minute or so of a channel whose past can be played, as its
    /// service hasn't got that yet. Less where a film would have less.
    static func roomBehind(_ film: VividDemuxerCacheBudget) -> Int {
        min(64 * VividDemuxerCacheBudget.mebibyte, film.backBytes)
    }

    /// Behind the picture while a paused channel is held. Every return from
    /// Control Centre seeks to where it is, which has to still be there.
    static let roomBehindAPause = VividDemuxerCacheBudget.floor.backBytes

    /// What a film may use on this device, measured now. A paused channel gets
    /// the same, and never less than it already had.
    static func film() -> VividDemuxerCacheBudget {
        .make(platform: .current, physicalMemory: ProcessInfo.processInfo.physicalMemory,
              availableMemory: VividDemuxerCacheBudget.availableMemory())
    }

    /// Set as a pause begins, while the engine is still reading: it takes up
    /// a change only as it reads. Apple TV also stops at a minute.
    static func room(ahead: Int, behind: Int) -> [Option] {
        [("demuxer-max-bytes", String(ahead)), ("demuxer-max-back-bytes", String(behind)), ("cache-secs", "3600000")]
    }

    /// The engine's own room for a film, less what a memory warning takes.
    static let shortOfMemory: [Option] = [("demuxer-max-bytes", String(memory.forwardBytes))]
        + VividDemuxerCacheBudget.memoryWarningOptions.map { ($0.name, $0.value) }

    private static let opening: [Option] = [
        // Holds the first picture until a second of the channel has arrived.
        // Most servers send that much at once.
        ("cache-pause-initial", "yes"),
        // Channels often list teletext or subtitles that have nothing to say
        // yet, and FFmpeg would wait five seconds for them before the picture.
        ("demuxer-lavf-analyzeduration", "2"),
    ]

    /// It arrives only as fast as it plays, so silence means trouble soon.
    private static let endless: [Option] = [("network-timeout", "12")]

    /// A stretch of a channel's past, in the room a film has. FFmpeg takes it
    /// for a pipe and never asks for part of it: some services answer that
    /// with other bytes than were asked for, which freezes the picture. A
    /// dropped one is Vivid's to ask for again, from the place reached.
    private static func past(_ kind: LiveBroadcastPlaylist.Past) -> [Option] {
        switch kind {
        case .stream: [("network-timeout", "20"), ("stream-lavf-o", "seekable=0,reconnect=0")]
        // One that's still being added to would otherwise start at its end.
        // The HLS reader opens the pieces by its own rule, not the stream's.
        case .pieces:
            [("network-timeout", "20"),
             ("stream-lavf-o", "seekable=0,reconnect=0,reconnect_delay_max=3,reconnect_on_network_error=1,reconnect_on_http_error=[408,425,5xx]"),
             ("demuxer-lavf-o", "live_start_index=0,seg_max_retry=1,http_seekable=0")]
        }
    }

    /// HLS comes in pieces, each its own request. FFmpeg gives up on a piece
    /// that is late or fails and leaves a hole in the channel, so it's told to
    /// ask again, for about as long as what's in hand lasts.
    private static func segments(_ playlist: LiveBroadcastPlaylist) -> [Option] {
        [
            // A server can hold a request until a piece is finished, and one
            // that times out part way loses the rest.
            ("network-timeout", "20"),
            // Asks again at once, then after 1 and 3 seconds, for the
            // playlist as well as its pieces.
            ("stream-lavf-o", "reconnect=1,reconnect_delay_max=3,reconnect_on_network_error=1,reconnect_on_http_error=[404,408,425,5xx]"),
            // FFmpeg asks for the next piece while one downloads, so a far
            // server's delay before each costs nothing.
            ("demuxer-lavf-o", "live_start_index=\(-playlist.piecesBehind),seg_max_retry=1"),
        ]
    }

    /// The status in FFmpeg's log line for an HTTP answer that refuses a
    /// stream. Only the number leaves here: the line can hold an address.
    static func refusedStatus(from line: [String: Any]?) -> Int? {
        guard let prefix = line?["prefix"] as? String, prefix.hasPrefix("ffmpeg"), let text = line?["text"] as? String,
              let found = text.range(of: #"HTTP error [45][0-9]{2}\b"#, options: .regularExpression) else { return nil }
        return Int(text[found].suffix(3))
    }
}

/// The refusals the channels have met, for the ones playing beside others.
///
/// FFmpeg has one log for the whole app, and mpv gives it to the engine that was
/// there first (`init_libav` in its `common/av_log.c`). So with several channels
/// on, the line that says why one was refused goes to another one's player. It's
/// noted here, and the channel whose load fails next takes it.
@MainActor
final class LiveBroadcastRefusals {
    static let shared = LiveBroadcastRefusals()

    /// Goes up with each.
    private(set) var last = 0
    private var noted: [(number: Int, status: Int, at: TimeInterval)] = []

    func note(_ status: Int) {
        last += 1
        // Two at once is already rare.
        noted = noted.suffix(7) + [(last, status, ProcessInfo.processInfo.systemUptime)]
    }

    /// The first since a load began that no other has taken. One from a while
    /// ago was for a piece of a channel that has played on.
    /// Nor one that says an address is wrong for good: it may have been
    /// another channel's, and this one is asked for again.
    func take(after number: Int) -> Int? {
        let recent = ProcessInfo.processInfo.systemUptime - 3
        guard let place = noted.firstIndex(where: { $0.number > number && $0.at > recent && ![400, 404, 410].contains($0.status) }) else { return nil }
        return noted.remove(at: place).status
    }

    /// One that the player it came to has used itself.
    func used(_ status: Int) {
        if let place = noted.lastIndex(where: { $0.status == status }) { noted.remove(at: place) }
    }
}

/// The shape of a channel's HLS playlist, which its service decides.
struct LiveBroadcastPlaylist: Equatable, Sendable {
    /// A stretch of the channel's past instead, as one stream or in pieces.
    enum Past: Equatable, Sendable { case stream, pieces }

    var past: Past?
    /// Seconds in each piece, and how many are listed. Zero when it isn't
    /// known, as when it lists other playlists.
    var piece: TimeInterval = 0
    var listed = 0

    /// What to hold ahead of the picture, at least.
    private static let inHand: TimeInterval = 12

    init(piece: TimeInterval = 0, listed: Int = 0) {
        self.piece = piece
        self.listed = listed
    }

    init(past: Past) { self.past = past }

    init(_ text: String) {
        let lengths = text.split(whereSeparator: \.isNewline).compactMap { line -> Double? in
            guard line.hasPrefix("#EXTINF:") else { return nil }
            return Double(line.dropFirst("#EXTINF:".count).prefix { $0 != "," }.trimmingCharacters(in: .whitespaces))
        }
        listed = lengths.count
        piece = lengths.isEmpty ? 0 : lengths.reduce(0, +) / Double(lengths.count)
    }

    /// How many pieces behind the newest to start. They're all there already
    /// and download at once, so they're what's in hand from then on. Three is
    /// what HLS asks for, and short pieces need more. The oldest one listed
    /// is about to go, so it's used only when there's too little without it.
    var piecesBehind: Int {
        guard piece > 0.1, listed > 0 else { return 3 }
        // One more than fits: the newest can be a whole piece old.
        let wanted = max(3, Int((Self.inHand / piece).rounded(.up)) + 1)
        guard wanted >= listed else { return wanted }
        return Double(listed - 1) * piece >= Self.inHand ? listed - 1 : listed
    }
}
