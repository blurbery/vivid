import Foundation

/// What a playlist's channel sets on top of every load's engine options. The
/// engine reads these only for `LoadOptions.isLiveBroadcast`.
enum LiveBroadcastEngine {
    typealias Option = (name: String, value: String)

    /// `playlist` is nil for a stream that never ends (`.ts`).
    static func options(for playlist: LiveBroadcastPlaylist?) -> [Option] {
        always + (playlist.map(segments) ?? endless)
    }

    /// The most it holds ahead of the picture: half a minute of a 1080p
    /// channel at 25 Mbps fits, and most use a tenth of it. There's nothing to
    /// skip back to, so nothing is held behind.
    static let memory = VividDemuxerCacheBudget(forwardBytes: 96 * VividDemuxerCacheBudget.mebibyte, backBytes: 0)

    private static let always: [Option] = [
        ("demuxer-max-bytes", String(memory.forwardBytes)),
        ("demuxer-max-back-bytes", String(memory.backBytes)),
        ("demuxer-donate-buffer", "no"),
        // Holds the first picture until a second of the channel has arrived.
        // Most servers send that much at once.
        ("cache-pause-initial", "yes"),
        // Channels often list teletext or subtitles that have nothing to say
        // yet, and FFmpeg would wait five seconds for them before the picture.
        ("demuxer-lavf-analyzeduration", "2"),
    ]

    /// It arrives only as fast as it plays, so silence means trouble soon.
    private static let endless: [Option] = [("network-timeout", "12")]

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

/// The shape of a channel's HLS playlist, which its service decides.
struct LiveBroadcastPlaylist: Equatable, Sendable {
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
