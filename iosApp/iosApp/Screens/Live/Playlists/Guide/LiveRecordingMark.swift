import UIKit

/// The one mark recording has in a guide: red while the viewer's server is
/// recording, and as quiet as the words beside it for what's set to be.
enum LiveRecordingMark: Equatable, Sendable {
    case scheduled, recording

    var spoken: String { self == .recording ? LiveRecordingText.isRecording : LiveRecordingText.isScheduled }

    /// Red as LIVE is, which is the only other thing in a guide that is.
    func colour(beside tone: UIColor) -> UIColor { self == .recording ? LiveEventText.tone : tone }

    static func image(_ size: CGFloat) -> UIImage? {
        UIImage(systemName: LiveRecordingText.symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .semibold))
    }

    /// In a line of words, standing on the middle of its capitals.
    func inline(font: UIFont, tone: UIColor) -> NSAttributedString {
        guard let image = Self.image(font.pointSize * 0.86)?.withTintColor(colour(beside: tone), renderingMode: .alwaysOriginal) else { return NSAttributedString() }
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = CGRect(x: 0, y: (font.capHeight - image.size.height) / 2, width: image.size.width, height: image.size.height)
        return NSAttributedString(attachment: attachment)
    }

    /// A programme's, on a playlist's channel. Each has its own, so one of
    /// several that are set can go by itself.
    @MainActor
    static func of(_ programme: LiveProgramme, store: LivePlaylistStore = .shared, recordings: LiveRecordings = .shared) -> LiveRecordingMark? {
        guard programme.channelID.hasPrefix(LiveBroadcast.prefix), recordings.isOffered, let channel = store.broadcast(programme.channelID) else { return nil }
        return recordings.recording(of: channel, from: programme.start, to: programme.end).map { $0.state == .recording ? .recording : .scheduled }
    }

    /// A channel's, for what's on or for a recording by the clock.
    @MainActor
    static func now(on channelID: String, store: LivePlaylistStore = .shared, recordings: LiveRecordings = .shared) -> LiveRecordingMark? {
        guard channelID.hasPrefix(LiveBroadcast.prefix), recordings.isOffered, let channel = store.broadcast(channelID) else { return nil }
        return recordings.recordingNow(on: channel) == nil ? nil : .recording
    }
}
