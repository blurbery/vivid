#if os(iOS)
import SwiftUI
import UIKit

/// What the top of a touch Live page is about once there's a playlist: what
/// plays, or what's on the first channel listed while nothing does.
enum LiveTouchSubject: Equatable {
    /// One of Vivid's own titles, which today's poster and words show.
    case own(LiveProgramme)
    /// A playlist's channel. `programme` is nil when its guide says nothing
    /// about now.
    case broadcast(LiveBroadcast, programme: LiveProgramme?, isPlaying: Bool)
    case editOrder
    case nothing

    /// Reads what plays and what's listed, so a page that calls it is drawn
    /// again when either changes.
    @MainActor
    static func current(in section: LiveSection, isEditingOrder: Bool, at now: Date) -> LiveTouchSubject {
        if isEditingOrder { return .editOrder }
        let broadcasts = LiveBroadcastPlayback.shared
        if let playing = broadcasts.channel {
            // An event channel takes the event's name, and may have a new one.
            let channel = LivePlaylistStore.shared.broadcast(playing.id) ?? playing
            let programme = broadcasts.programme.flatMap { $0.isFiller ? nil : $0 }
            return .broadcast(channel, programme: programme, isPlaying: true)
        }
        if let programme = LivePlayback.shared.programme { return .own(programme) }
        let library = LiveStore.shared
        if section == .library {
            for channel in library.channels {
                // Read so a timetable that arrives or changes redraws the page.
                _ = library.revision(channel.id)
                guard library.status(channel.id) == .ready, let programme = library.programme(channel.id, at: now) else { continue }
                return .own(programme)
            }
            return .nothing
        }
        let store = LivePlaylistStore.shared
        let list = LivePlaylistGuideList(section, in: store)
        guard let first = list.playable(from: 0) else { return .nothing }
        let item = list[first]
        switch item.kind {
        case .heading:
            return .nothing
        case .own:
            _ = library.revision(item.id)
            return library.programme(item.id, at: now).map(LiveTouchSubject.own) ?? .nothing
        case .broadcast:
            guard let channel = store.broadcast(item.id) else { return .nothing }
            _ = store.guide.revision(item.id)
            let programme = store.guide.programme(item.id, at: now).flatMap { $0.isFiller ? nil : $0 }
            return .broadcast(channel, programme: programme, isPlaying: false)
        }
    }

    /// What a playlist's channel has on, for the words at the top: the event
    /// in its name stands in for a guide, until something else it has been
    /// showing is what plays.
    @MainActor
    static func event(of channel: LiveBroadcast, programme: LiveProgramme?, isPlaying: Bool) -> LiveEvent? {
        if isPlaying, LiveBroadcastPlayback.shared.player?.isInPast == true, programme?.eventChannel == nil { return nil }
        return LivePlaylistStore.shared.guide.event(channel.id)
    }

    @MainActor var hasEvent: Bool {
        if case .broadcast(let channel, let programme, let isPlaying) = self { Self.event(of: channel, programme: programme, isPlaying: isPlaying) != nil } else { false }
    }

    /// When its words next change: as a minute goes by on what's on, or soon,
    /// for a guide that may yet arrive.
    func nextChange(after date: Date) -> Date {
        switch self {
        case .own(let programme): LiveWideText.nextChange(for: programme, after: date)
        case .broadcast(_, let programme?, _): LiveWideText.nextChange(for: programme, after: date)
        // And as a minute begins, which is when an event can.
        case .broadcast, .nothing: date.addingTimeInterval(min(20, 60.05 - date.timeIntervalSince1970.truncatingRemainder(dividingBy: 60)))
        case .editOrder: .distantFuture
        }
    }
}

/// What a page's clock waits on: the subject, and the moment it was read.
struct LiveTouchSubjectKey: Equatable {
    let subject: LiveTouchSubject
    let now: Date
}

/// The words a playlist's channel has at the top of the page.
enum LiveTouchText {
    /// The first of the guide's times, and what VoiceOver says on coming
    /// back to it.
    static var now: String {
        String(localized: "Now", comment: "Brings the Live guide's clock back to the time it is")
    }

    /// What VoiceOver says of a channel's row when a later time is chosen.
    static func at(_ time: String, _ title: String) -> String {
        String(localized: "At \(time): \(title)", comment: "VoiceOver, Live guide: what's on a channel at a later time, for example At 6:00 PM: Racing Live")
    }

    /// What VoiceOver says of the programme after the one that's on.
    static func next(_ time: String, _ title: String) -> String {
        String(localized: "Next at \(time): \(title)", comment: "VoiceOver, Live guide: what follows on a channel and when it starts, for example Next at 5:00 PM: Halle Highlights")
    }

    static var noGuide: String {
        String(localized: "No guide for this channel.", comment: "Live: under a playlist channel's name when its guide doesn't say what's on")
    }

    static var dragToMove: String {
        String(localized: "Drag a channel to move it.", comment: "Live: under Edit Order, while the viewer reorders their favourite channels")
    }

    /// "7:15 pm to 7:45 pm · 3m left", or only the time left where room is
    /// short.
    static func when(_ programme: LiveProgramme, minutesLeft: Int?, at now: Date, isBrief: Bool = false) -> String {
        let left = LiveGuideText.left(minutes: minutesLeft ?? LiveGuideText.minutesLeft(programme, at: now))
        return isBrief ? left : "\(LiveGuideText.range(programme)) · \(left)"
    }
}

/// What a section says in the guide's place when it has nothing to list.
/// None of this has been drawn yet, so it's the page's existing words and
/// style, as plainly as possible.
struct LiveTouchSectionMessage: View {
    let section: LiveSection
    @State private var store = LivePlaylistStore.shared

    private enum Words {
        case none
        case noFavourites
        case emptyGroup
        case couldNotLoad(playlistID: String)
        case empty
    }

    private var words: Words {
        switch section {
        case .library:
            return .none
        case .favourites:
            return store.favourites.isEmpty ? .noFavourites : .none
        case .channelGroup:
            return store.channels(in: section).isEmpty ? .emptyGroup : .none
        case .playlist(let id), .group(let id, _):
            guard store.broadcasts(in: section).isEmpty, !store.isEverythingHidden(in: section) else { return .none }
            switch store.status(of: id) {
            case .loading: return .none
            case .failed: return .couldNotLoad(playlistID: id)
            case .ready: return .empty
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch words {
            case .none:
                EmptyView()
            case .noFavourites:
                line(String(localized: "No favourites yet", comment: "Live: the Favourites section with no channels in it"))
                detail(String(localized: "Press and hold a channel to add it to Favourites.", comment: "Live: under No favourites yet"))
            case .emptyGroup:
                line(LiveGroups.emptyTitle)
                detail(LiveGroups.emptyWords)
            case .couldNotLoad(let id):
                line(String(localized: "Couldn’t Load", comment: "A Live channel whose titles couldn't be loaded"))
                Button {
                    Task { await store.refresh(id) }
                } label: {
                    Text("Try Again")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.vividTextPrimary)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 36)
                        .vividGlass(in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(LivePhonePressStyle())
            case .empty:
                line(String(localized: "Nothing to Play", comment: "A Live channel with nothing in it that can play"))
            }
        }
        .frame(maxWidth: 420, alignment: .leading)
    }

    private func line(_ text: String) -> some View {
        Text(verbatim: text)
            .vividFont(size: 17, weight: .semibold)
            .foregroundStyle(Color.vividSecondaryText)
    }

    private func detail(_ text: String) -> some View {
        Text(verbatim: text)
            .vividFont(size: 15)
            .foregroundStyle(Color.vividTextTertiary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// What a playlist or a category says in the guide's place when everything in
/// it is hidden. It's nobody's mistake and there's nothing to try again, so
/// it stands quietly in the middle.
struct LiveTouchEverythingHidden: View {
    let section: LiveSection
    /// From the first row's place to the words.
    let room: CGFloat
    @State private var store = LivePlaylistStore.shared

    var body: some View {
        if store.isEverythingHidden(in: section) {
            Text(verbatim: LiveTouchSidebarWords.everythingHidden)
                .vividFont(size: 16, weight: .medium)
                .foregroundStyle(Color.vividSecondaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, room)
                .frame(maxWidth: .infinity)
        }
    }
}

/// A channel's own logo in full colour, as large as its room allows, or
/// Live's symbol, faint, for a channel without one.
struct LiveTouchChannelLogo: View {
    let address: String?
    let room: CGSize
    var symbolSize: CGFloat = 34

    @State private var image: UIImage?
    @State private var isRead = false
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .transition(.opacity)
            } else if isRead || address == nil {
                Image(systemName: LiveSidebarModel.librarySymbol)
                    .font(.system(size: symbolSize, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.34))
            }
        }
        .frame(width: room.width, height: room.height)
        .accessibilityHidden(true)
        .task(id: address) {
            image = nil
            isRead = false
            guard let address, !address.isEmpty else { return }
            let read = await LiveChannelLogos().image(address, room: room, scale: displayScale)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                image = read
                isRead = true
            }
        }
    }
}
#endif
