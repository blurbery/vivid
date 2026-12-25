import Foundation
import MediaPlayer

/// The subtitle tracks a system remote is offered, such as the Apple TV
/// Remote on iPhone, with the one showing and the one "On" brings back.
struct RemoteSubtitleList: Equatable {
    struct Row: Equatable {
        let identifier: String
        let trackID: Int64
        let name: String
        let languageTag: String
        let isHearingImpaired: Bool
    }

    let rows: [Row]
    /// Nil while subtitles are off.
    let currentIdentifier: String?
    /// The row to turn on when a remote asks for subtitles without naming one.
    let turnOnIdentifier: String?
}

/// Gives each offered track an identifier of its own, and finds the track
/// again when a remote sends one back.
///
/// Track ids repeat from one episode to the next, so an identifier is made up
/// for each row and forgotten once the row leaves the list or another title
/// opens. One sent back late then names nothing, rather than whichever track
/// has the same number now.
struct RemoteSubtitleCatalogue {
    /// What makes a row the same row, leaving out whether it's selected.
    struct Identity: Hashable {
        let trackID: Int64
        let title: String?
        let language: String?
        let codec: String?
        let isForced: Bool
        let isHearingImpaired: Bool
        let isExternal: Bool

        init(_ track: PlayerTrack) {
            trackID = track.trackId
            title = track.title
            language = track.lang
            codec = track.codec
            isForced = track.isForced
            isHearingImpaired = track.isHearingImpaired
            isExternal = track.isExternal
        }
    }

    private var contentID: String?
    private var identifiers: [Identity: String] = [:]

    /// The list for `tracks`, in their order. Nil when there are none. A row
    /// that was offered before keeps its identifier.
    mutating func list(
        _ tracks: [PlayerTrack], contentID: String?, selectedID: Int64?, turnOnID: Int64?
    ) -> RemoteSubtitleList? {
        let known = contentID == self.contentID ? identifiers : [:]
        self.contentID = contentID
        identifiers = [:]
        for identity in tracks.map(Identity.init) where identifiers[identity] == nil {
            identifiers[identity] = known[identity] ?? UUID().uuidString
        }
        guard !tracks.isEmpty else { return nil }
        let labels = Dictionary(grouping: tracks, by: \.primaryLabel).mapValues(\.count)
        let rows = tracks.compactMap { track -> RemoteSubtitleList.Row? in
            guard let identifier = identifiers[Identity(track)] else { return nil }
            return RemoteSubtitleList.Row(
                identifier: identifier,
                trackID: track.trackId,
                name: Self.name(of: track, isShared: (labels[track.primaryLabel] ?? 0) > 1),
                languageTag: Self.languageTag(track.normalizedLanguageCode),
                isHearingImpaired: track.isHearingImpaired
            )
        }
        func identifier(for trackID: Int64?) -> String? {
            trackID.flatMap { id in rows.first { $0.trackID == id }?.identifier }
        }
        return RemoteSubtitleList(
            rows: rows, currentIdentifier: identifier(for: selectedID), turnOnIdentifier: identifier(for: turnOnID)
        )
    }

    /// The track among `tracks` that `identifier` was given to, or nil when
    /// it was for a row or title that's gone.
    func track(for identifier: String, in tracks: [PlayerTrack], contentID: String?) -> PlayerTrack? {
        guard contentID == self.contentID else { return nil }
        return tracks.first { identifiers[Identity($0)] == identifier }
    }

    /// The name Vivid's own menu shows. That menu has a second line for the
    /// format and flags; here they join the name only where it isn't enough:
    /// two tracks share it, or the track is forced.
    private static func name(of track: PlayerTrack, isShared: Bool) -> String {
        guard isShared || track.isForced, let attributes = track.attributesLabel else { return track.primaryLabel }
        return "\(track.primaryLabel) · \(attributes)"
    }

    /// The BCP 47 tag the system asks for: "eng" becomes "en" and "pt_BR"
    /// "pt-BR".
    static func languageTag(_ code: String?) -> String {
        guard let code else { return "und" }
        return Locale.canonicalLanguageIdentifier(from: code)
    }
}

/// A `RemoteSubtitleList` as Now Playing publishes it.
struct RemoteSubtitleOptions {
    let group: MPNowPlayingInfoLanguageOptionGroup
    let current: MPNowPlayingInfoLanguageOption?

    init(_ list: RemoteSubtitleList) {
        let options = list.rows.map { row in
            MPNowPlayingInfoLanguageOption(
                type: .legible,
                languageTag: row.languageTag,
                // A forced track isn't marked as one: it's in Vivid's menu,
                // and a system menu may leave forced-only tracks out. Its
                // name says so instead.
                characteristics: row.isHearingImpaired
                    ? [MPLanguageOptionCharacteristicTranscribesSpokenDialog,
                       MPLanguageOptionCharacteristicDescribesMusicAndSound]
                    : nil,
                displayName: row.name,
                identifier: row.identifier
            )
        }
        func option(_ identifier: String?) -> MPNowPlayingInfoLanguageOption? {
            identifier.flatMap { wanted in options.first { $0.identifier == wanted } }
        }
        group = MPNowPlayingInfoLanguageOptionGroup(
            languageOptions: options,
            defaultLanguageOption: option(list.turnOnIdentifier),
            allowEmptySelection: true
        )
        current = option(list.currentIdentifier)
    }
}
