import Foundation

/// What an external guide has for a playlist. It holds no address.
struct LiveExternalGuideSummary: Codable, Hashable, Sendable {
    /// Channels of the playlist with programmes from now on in it.
    var matched: Int
    /// Channels in the playlist, for "120 of 900".
    var channelCount: Int
    /// The furthest any of those channels' programmes go.
    var until: Date?
    /// The file was cut short or damaged, and this is what could be read.
    var isPartial = false
}

/// What reading a guide took, for finding out how it does on real ones. It
/// holds no address.
struct LiveGuideReceipt: Codable, Hashable, Sendable {
    /// As they came over the network, which is less than the guide's size when
    /// it was sent compressed.
    var bytes: Int64
    var programmes: Int
    /// From asking to having it all kept, and how much of that was spent
    /// waiting for the service to begin and then for the rest of it.
    var seconds: Double
    var waited: Double
}

/// What a service gives to ask later whether a guide has changed.
struct XMLTVValidators: Codable, Hashable, Sendable {
    var etag: String?
    var lastModified: String?
}

/// Why an external guide can't be used, or couldn't be read again.
enum LiveExternalGuideProblem: String, Codable, Error, Sendable {
    /// Not a web address, or one for a playlist rather than a guide.
    case notAnAddress
    /// The address didn't answer, or has nothing there.
    case unreachable
    /// It answered on https with a certificate this device doesn't trust, so
    /// it isn't asked again over plain http: the address can hold a login.
    case untrusted
    /// It answered, but wants a login or refused this one.
    case refused
    /// Something is there, but it isn't an XMLTV guide.
    case notAGuide
    /// Packed in a way Vivid can't read. Plain, .gz and .xz all work.
    case unsupported
    case tooLarge
    /// A guide, with none of the playlist's channels in it.
    case noMatches
    /// It has the playlist's channels, but everything in it is over.
    case outOfDate
    /// No room to keep it, or the Keychain wouldn't keep its address.
    case notSaved
}

/// Which addresses may be read for a guide.
enum XMLTVAddress {
    static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: CharacterSet(charactersIn: "\"'<>").union(.whitespacesAndNewlines))
    }

    static func url(_ text: String) -> URL? {
        var text = trimmed(text)
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text), isAllowed(url) else { return nil }
        return url
    }

    /// A playlist's own pages are never read this way: `get.php` and the rest
    /// list films and series too, and so does a playlist kept as a file.
    static func isAllowed(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", let host = url.host(), !host.isEmpty else { return false }
        guard !["m3u", "m3u8"].contains(url.pathExtension.lowercased()) else { return false }
        let parts = Set(url.pathComponents.map { $0.lowercased() })
        return parts.isDisjoint(with: ["get.php", "player_api.php", "panel_api.php", "movie", "series"])
    }
}

/// Turns a guide into what one playlist needs from it.
enum LiveGuideReader {
    /// What's kept, from now.
    static let hoursBack = 6
    static let hoursAhead = 72

    /// Reads a guide into `result` as it arrives, a piece at a time. One that
    /// stops early still counts, with what `old` knew for the channels it
    /// didn't get to. `old` is what the same address had before. Blocks its
    /// thread while it waits, and ends when the guide is given up on.
    static func read(_ guide: XMLTVIncoming, into result: URL, matcher: LiveGuideMatcher, old: LiveGuideFile? = nil, now: Date,
                     languages: [String] = Locale.preferredLanguages) throws -> LiveGuideFile {
        let seconds = Int(now.timeIntervalSince1970), from = seconds - hoursBack * 3600, to = seconds + hoursAhead * 3600
        /// The guide's channels, by their IDs as they're written.
        var known: [String: (id: UInt64, isWanted: Bool)] = [:]
        var skipped = Set<String>(), missed = false, isKnown = false
        /// A wanted channel has programmes from after what's kept.
        var hasMore = false
        /// When the latest programme began on the channels where it has no
        /// end, which only the next one's start gives it.
        var openEnded: [String: Int] = [:]
        /// The earliest start from after what's kept that can end it. A guide
        /// needn't list them in order.
        var closing: [String: Int] = [:]

        func pass() throws -> (writer: LiveGuideFile.Writer, isWhole: Bool) {
            openEnded = [:]
            closing = [:]
            let writer = try LiveGuideFile.Writer(result)
            var scanner = XMLTVScanner(languages: languages, channel: { raw, names in
                let id = LiveGuideKey.id(raw), keys = names.compactMap(LiveGuideKey.name)
                let isWanted = matcher.wants(id: id) || matcher.wants(names: keys)
                writer.note(id, names: keys, isWanted: isWanted)
                // Its programmes came before its name did.
                if isWanted, known[raw]?.isWanted != true, skipped.contains(raw) { missed = true }
                known[raw] = (id, isWanted || known[raw]?.isWanted == true)
            }, wants: { raw, start, end in
                let channel: (id: UInt64, isWanted: Bool)
                if let found = known[raw] { channel = found } else {
                    let id = LiveGuideKey.id(raw)
                    channel = (id, matcher.wants(id: id))
                    known[raw] = channel
                    writer.note(id, names: [], isWanted: channel.isWanted)
                }
                guard channel.isWanted else {
                    skipped.insert(raw)
                    return false
                }
                isKnown = true
                guard start < to else {
                    hasMore = true
                    // The first from after what's kept ends the last that is,
                    // where it follows soon enough to.
                    guard let began = openEnded[raw], start > began, start < closing[raw] ?? .max else { return false }
                    return start - began <= LivePlaylistTimeline.longestOpen && (end ?? start) - start <= 48 * 3600
                }
                // One with no end may have begun a while ago.
                guard (end ?? start + 6 * 3600) > from, (end ?? start) - start <= 48 * 3600 else { return false }
                openEnded[raw] = end == nil ? start : nil
                return true
            }, programme: { raw, programme in
                var programme = programme
                if programme.start >= to {
                    closing[raw] = programme.start
                    // Only its start is wanted. With no length it isn't kept.
                    programme = .init(start: programme.start, end: programme.start, title: programme.title, overview: nil)
                }
                try writer.add(programme, to: known[raw]?.id ?? LiveGuideKey.id(raw))
            })
            guide.rewind()
            var isWhole = true
            do {
                isWhole = try XMLTVFile.read(piece: guide.next) { bytes in
                    try scanner.take(bytes)
                    if scanner.isHopeless { throw LiveExternalGuideProblem.notAGuide }
                }
            } catch XMLTVFile.Failure.unsupported { throw LiveExternalGuideProblem.unsupported } catch XMLTVFile.Failure.tooLarge {
                throw LiveExternalGuideProblem.tooLarge
            }
            try scanner.finish()
            guard scanner.isGuide else { throw LiveExternalGuideProblem.notAGuide }
            return (writer, isWhole && !scanner.isOpen)
        }

        do {
            var (writer, isWhole) = try pass()
            if missed {
                skipped = []
                (writer, isWhole) = try pass()
            }
            if !isWhole, let old { try writer.keep(what: old) }
            // Its channels are in the guide, but nothing near today is.
            guard writer.programmes > 0 else { throw isKnown ? LiveExternalGuideProblem.outOfDate : .noMatches }
            try writer.finish(isPartial: !isWhole, hasMore: hasMore, now: seconds, check: guide.check)
            guard let file = LiveGuideFile(result) else { throw LiveExternalGuideProblem.notSaved }
            // Damaged part-way, the rest of it is no use.
            if !isWhole { guide.leave() }
            return file
        } catch {
            // Nothing more of it is wanted, and it may be far from all here.
            guide.leave()
            try? FileManager.default.removeItem(at: result)
            if error is CancellationError || error is LiveExternalGuideProblem { throw error }
            // The disk, as everything else has said what it is.
            throw LiveExternalGuideProblem.notSaved
        }
    }

    /// What a guide has for a playlist, or why it's no use to it.
    static func summary(of file: LiveGuideFile, _ map: LiveGuideMap, channelCount: Int, now: Date) throws -> LiveExternalGuideSummary {
        let ends = map.slots.values.map(file.until), seconds = Int(now.timeIntervalSince1970)
        guard !ends.isEmpty else { throw LiveExternalGuideProblem.noMatches }
        let current = ends.filter { $0 > seconds }
        guard let until = current.max() else { throw LiveExternalGuideProblem.outOfDate }
        return LiveExternalGuideSummary(matched: current.count, channelCount: channelCount, until: Date(timeIntervalSince1970: TimeInterval(until)),
                                        isPartial: file.isPartial)
    }
}
