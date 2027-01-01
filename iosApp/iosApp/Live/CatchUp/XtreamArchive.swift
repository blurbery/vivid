import Foundation

/// Where a stretch of a channel's past is, on an Xtream service that keeps
/// one. Nothing here asks for anything.
///
/// Each address holds the login, as a live channel's does. Hand it to the
/// player and nothing else.
enum XtreamArchive {
    /// The longest stretch asked for, in minutes.
    static let longest = 12 * 60

    /// Best first: the kinds of stream the account allows, in the order a live
    /// channel has them, and then the page some services have in their place.
    /// `offset` is how far the service's clock is ahead of UTC at the start.
    /// Empty for a stretch with no length.
    static func addresses(_ login: LivePlaylistLogin, streamID: Int, _ span: LiveArchiveSpan, offset: Int, formats: [String]) -> [URL] {
        guard let (from, minutes) = stretch(span) else { return [] }
        let start = XtreamClock.text(from, offset: offset)
        return XtreamClient.extensions(formats).compactMap { stream(login, streamID: streamID, start: start, minutes: minutes, extension: $0) }
            + [page(login, streamID: streamID, start: start, minutes: minutes)].compactMap { $0 }
    }

    /// "/timeshift/ann/secret/60/2026-12-31:20-00/1001.ts"
    static func stream(_ login: LivePlaylistLogin, streamID: Int, start: String, minutes: Int, extension kind: String) -> URL? {
        URL(string: XtreamClient.place(login, "timeshift") + [String(minutes), start, String(streamID) + "." + kind].joined(separator: "/"))
    }

    /// "/streaming/timeshift.php?username=ann&password=secret&stream=1001&start=2026-12-31:20-00&duration=60"
    static func page(_ login: LivePlaylistLogin, streamID: Int, start: String, minutes: Int) -> URL? {
        let fields = [("username", XtreamClient.encoded(login.username)), ("password", XtreamClient.encoded(login.password)),
                      ("stream", String(streamID)), ("start", start), ("duration", String(minutes))]
        return URL(string: XtreamClient.base(login) + "/streaming/timeshift.php?" + fields.map { $0.0 + "=" + $0.1 }.joined(separator: "&"))
    }

    /// The minute a stretch starts in, and how many to ask for. The service's
    /// own pieces are a minute long at the least, so there's nothing finer.
    /// Whoever asks has already added to the end for a programme that runs over
    /// (`LiveArchiveSpan.stretch`).
    static func stretch(_ span: LiveArchiveSpan) -> (start: Int, minutes: Int)? {
        let start = Int((span.start.timeIntervalSince1970 / 60).rounded(.down)) * 60
        guard span.end > span.start else { return nil }
        let length = (span.end.timeIntervalSince1970 - TimeInterval(start)) / 60
        return (start, Int(min(length.rounded(.up), TimeInterval(longest))))
    }
}
