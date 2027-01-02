import Foundation

/// The words every device's multiview shares.
enum LiveMultiviewText {
    static var title: String { String(localized: "Multiview", comment: "Live TV: watching up to four channels at once. Also the button that opens it") }

    /// The first category in the row of channels.
    static var liveNow: String {
        String(localized: "Live Now", comment: "Multiview: the category with every match or other event that's on now, in any playlist")
    }

    static var add: String {
        String(localized: "Add to Multiview", comment: "Live: in a channel's menu. It plays beside the channel that's on")
    }

    static var hear: String {
        String(localized: "Hear This One", comment: "Multiview: in a small picture's menu. Its sound is heard while it stays small")
    }

    /// Under the pictures: brings the channels to choose from back.
    static var channels: String { String(localized: "multiview.channels", defaultValue: "Channels", comment: "Multiview: the button that shows the channels to choose from") }

    /// The two ways the pictures share the screen.
    static func style(_ style: LiveMultiviewLayout.Style) -> String {
        switch style {
        case .large: String(localized: "One Large Picture", comment: "Multiview with VoiceOver: the button for the layout with one large channel and the others small beside it")
        case .even: String(localized: "Pictures the Same Size", comment: "Multiview with VoiceOver: the button for the layout where every channel is the same size")
        }
    }

    /// What leaving the pictures offers. After the first the large one plays on
    /// in the preview and the same channels come back, and the second stops
    /// them all.
    static var backToGuide: String {
        String(localized: "Back to Guide", comment: "Multiview: goes back to Live's page. Multiview comes back with the same channels when it's opened again")
    }
    static var close: String {
        String(localized: "Close Multiview", comment: "Multiview: stops every channel and goes back to Live's page. Also the button that leaves multiview, with VoiceOver")
    }

    /// Beside the categories, when nothing more can be added.
    @MainActor
    static func line(_ limit: LiveMultiview.Limit) -> String {
        switch limit {
        case .four: String(localized: "Remove one to add another.", comment: "Multiview: four channels are on, which is the most there can be")
        case .playlist(1): String(localized: "This playlist allows one stream at a time.", comment: "Multiview: why a second channel can't be added")
        case .playlist(let most):
            String(localized: "This playlist allows \(most) streams at a time.", comment: "Multiview: why another channel can't be added. The number is 2 or more")
        case .inUse: String(localized: "It may be in use on another device.", comment: "Multiview: why a playlist refused another stream. It is the playlist")
        case .device(let most):
            String(localized: "This \(device) can show \(most) at a time.",
                   comment: "Multiview: why another channel can't be added. The first is Apple TV, iPhone or iPad, the second how many channels, 2 or more")
        case .fourK: String(localized: "A 4K channel leaves room for fewer.", comment: "Multiview: why another channel can't be added beside a 4K one")
        }
    }

    @MainActor
    private static var device: String {
        #if os(tvOS)
        "Apple TV"
        #else
        HomeSettingsCopy.device
        #endif
    }

    /// In the place of a picture that isn't there. `action` is what a press
    /// does.
    static func words(_ reason: LiveMultiviewTile.Reason) -> (why: String, action: String) {
        let why = switch reason {
        case .wontLoad: String(localized: "Couldn’t Load", comment: "A Live channel whose titles couldn't be loaded")
        case .refused: String(localized: "The playlist refused another stream", comment: "Multiview: in a small picture's place, over Try Again")
        case .eased: String(localized: "Closed to keep the others smooth", comment: "Multiview: in a small picture's place, over Try Again. The device couldn't play them all well")
        }
        return (why, String(localized: "Try Again"))
    }

    /// "8:30 pm", with its day when that's further off than tomorrow morning.
    static func start(_ start: Date, at now: Date) -> String {
        let wait = start.timeIntervalSince(now)
        if wait < 24 * 3600 { return LiveGuideText.time(start) }
        // A weekday alone could be this week's or next.
        let day: Date.FormatStyle = wait < 6 * 24 * 3600 ? .dateTime.weekday(.abbreviated) : .dateTime.day().month(.abbreviated)
        return start.formatted(day.hour().minute())
    }

    // MARK: What a picture is

    /// A picture's channel over what's on it, as a card has them.
    struct Words: Equatable {
        /// Nil when nothing is known, and the channel is the title.
        var name: String?
        var title: String
        /// An event that's on now.
        var isLive = false

        init(name: String?, title: String, isLive: Bool = false) {
            self.name = name
            self.title = title
            self.isLive = isLive
        }

        @MainActor
        init(_ channel: LiveBroadcast, _ programme: LiveProgramme?, at now: Date = .now) {
            guard let programme, !programme.isFiller else {
                self.init(name: nil, title: channel.shownName())
                return
            }
            self.init(name: channel.shownName(programme.eventChannel), title: programme.title.title,
                      isLive: programme.eventChannel != nil && programme.isOn(at: now))
        }

        /// "Breakwater 03, Ironbark v Saltmarsh, live".
        var spoken: String { [name, title, isLive ? LiveMultiviewText.live : nil].compactMap { $0 }.joined(separator: ", ") }
    }

    // MARK: VoiceOver

    static var live: String { String(localized: "multiview.live", defaultValue: "live", comment: "Multiview with VoiceOver: after an event that's on now, in the middle of a sentence") }

    /// After a picture's words: "Large picture, playing sound", or "Small
    /// picture 1 of 3". `place` is 0 for the large one. Where they're even
    /// it's only "Picture 2 of 4".
    static func place(_ place: Int, of count: Int, isHeard: Bool, isEven: Bool = false) -> String {
        if isEven {
            return isHeard
                ? String(localized: "Picture \(place + 1) of \(count), playing sound", comment: "Multiview with VoiceOver: one of the channels on screen, all the same size, and the one that's heard, for example Picture 2 of 4, playing sound")
                : String(localized: "Picture \(place + 1) of \(count)", comment: "Multiview with VoiceOver: one of the channels on screen, all the same size, for example Picture 2 of 4")
        }
        return switch (place == 0, isHeard) {
        case (true, false): String(localized: "Large picture", comment: "Multiview with VoiceOver: the large one of the channels on screen")
        case (true, true): String(localized: "Large picture, playing sound", comment: "Multiview with VoiceOver: the large one of the channels on screen, and the one that's heard")
        case (false, false): String(localized: "Small picture \(place) of \(count - 1)", comment: "Multiview with VoiceOver: one of the small channels beside the large one, for example Small picture 1 of 3")
        case (false, true): String(localized: "Small picture \(place) of \(count - 1), playing sound", comment: "Multiview with VoiceOver: one of the small channels beside the large one, and the one that's heard, for example Small picture 1 of 3, playing sound")
        }
    }

    static var makeLarge: String { String(localized: "Make Large", comment: "Multiview with VoiceOver: what a press on a small picture does") }

    /// After a card's words, while its channel is one of the pictures.
    static var onScreen: String { String(localized: "On screen", comment: "Multiview with VoiceOver: a channel that's one of the pictures now") }

    static func isNowLarge(_ name: String) -> String {
        String(localized: "\(name) is now large", comment: "Multiview with VoiceOver: a small picture changed places with the large one. The name is a channel's")
    }

    static func isNowHeard(_ name: String) -> String {
        String(localized: "\(name) is playing sound", comment: "Multiview with VoiceOver: the sound went to another of the channels on screen. The name is a channel's")
    }

    static func added(_ name: String, _ count: Int, of most: Int) -> String {
        String(localized: "\(name) added, \(count) of \(most)", comment: "Multiview with VoiceOver: a channel was added. Then how many are on and how many there can be")
    }

    static func removed(_ name: String) -> String {
        String(localized: "\(name) removed", comment: "Multiview with VoiceOver: a channel was taken off the screen")
    }

    /// Why a picture closed: "Pitwall 01. Couldn't Load".
    static func closed(_ name: String, _ reason: LiveMultiviewTile.Reason) -> String { "\(name). \(words(reason).why)" }
}
