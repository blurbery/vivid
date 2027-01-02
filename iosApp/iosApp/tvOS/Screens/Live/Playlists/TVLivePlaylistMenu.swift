#if os(tvOS)
import SwiftUI

/// What pressing and holding a channel shows in a playlist or in
/// Favourites: the channel menu's own dark panel, with Add to Favourites or
/// Remove from Favourites, then Add to Group and Rename Channel, then Hide Channel in a playlist,
/// and in Favourites the two ways to order it. Over those, a channel whose service keeps its past
/// has Start Over, Past Programmes and Back to Live. Add to Multiview is over all
/// of it, while another channel is playing that it can go beside.
/// Ordinary buttons, with the guide disabled while it's open.
struct TVLivePlaylistMenu: View {
    enum Action: Hashable, Identifiable {
        case addToMultiview
        case startOver, pastProgrammes, backToLive
        case addToFavourites, removeFromFavourites, rename, hideChannel, editOrder, sortBy
        /// Opens the groups in the menu's place.
        case addToGroup
        case removeFromGroup
        /// One of those, which takes the channel out when it's ticked.
        case group(LiveChannelGroup, isIn: Bool)
        case newGroup
        /// Record on Server or its opposite, for one programme, and how long
        /// for where nothing says what's on.
        case recording(LiveRecordingOffer)

        var id: Self { self }

        var title: String {
            switch self {
            case .addToMultiview: LiveMultiviewText.add
            case .startOver: LiveChannelMenu.Action.startOver.title
            case .pastProgrammes: TVLivePastText.title
            case .backToLive: LiveChannelMenu.Action.backToLive.title
            case .addToFavourites: LiveFavouriteMark.addTitle
            case .removeFromFavourites: LiveFavouriteMark.removeTitle
            case .rename: LiveRename.channel
            case .hideChannel: String(localized: "Hide Channel", comment: "Live: leaves a channel out of its playlist's lists")
            case .editOrder: String(localized: "Edit Order", comment: "Live: lets the viewer put their favourite channels in their own order")
            case .sortBy: String(localized: "Sort By")
            case .addToGroup: LiveGroups.addTitle
            case .removeFromGroup: LiveGroups.removeTitle
            case .group(let group, _): group.name
            case .newGroup: LiveGroups.newTitle
            case .recording(let offer): offer.title
            }
        }

        /// A second line: which programme it's about.
        var subject: String? { if case .recording(let offer) = self { offer.subject() } else { nil } }

        /// A group by itself doesn't say what a press does.
        var spoken: String {
            switch self {
            case .group(_, let isIn): "\(isIn ? LiveGroups.removeTitle : LiveGroups.addTitle), \(title)"
            case .newGroup: "\(LiveGroups.addTitle), \(title)"
            case .recording(.length): "\(LiveRecordingText.record), \(title)"
            case .recording: subject.map { "\(title), \($0)" } ?? title
            default: title
            }
        }

        var isTicked: Bool { if case .group(_, true) = self { true } else { false } }

        /// An SF Symbol. Sort By shows the order it's in instead.
        var symbol: String? {
            switch self {
            case .addToMultiview: "rectangle.grid.2x2"
            case .startOver: LiveChannelMenu.Action.startOver.symbol
            case .pastProgrammes: TVLivePastText.symbol
            case .backToLive: LiveChannelMenu.Action.backToLive.symbol
            case .addToFavourites: "heart"
            case .removeFromFavourites: "heart.slash"
            case .rename: LiveRename.symbol
            case .hideChannel: "eye.slash"
            case .editOrder: "arrow.up.arrow.down"
            case .sortBy: nil
            case .addToGroup: LiveGroups.addSymbol
            case .removeFromGroup: LiveGroups.removeSymbol
            case .group(_, let isIn): isIn ? "checkmark" : nil
            case .newGroup: LiveGroups.newSymbol
            case .recording(let offer): offer.symbol
            }
        }
    }

    /// A channel's rows, a section at a time. Hiding is for a playlist's own
    /// lists: a channel in Favourites was marked, and taking the mark off is
    /// the way out. It's left out once as many are hidden as there can be.
    /// The channel's past comes first, on a channel that has one.
    @MainActor
    static func actions(for item: LivePlaylistGuideItem, in section: LiveSection, held: LiveProgramme? = nil, store: LivePlaylistStore,
                        playback: LiveBroadcastPlayback = .shared, recordings: LiveRecordings = .shared) -> [[Action]] {
        // Recording is about the title that was held, which has no past of its
        // own to offer beside it.
        let recording = item.kind == .broadcast ? LiveRecordingOffer.offer(for: item.id, held, store: store, recordings: recordings).map { [Action.recording($0)] } ?? [] : []
        let earlier = (held == nil || recording.isEmpty ? pastActions(for: item, store: store, playback: playback).first ?? [] : []) + recording
        let past = (canAddToMultiview(item, store: store, playback: playback) ? [[.addToMultiview]] : []) + (earlier.isEmpty ? [] : [earlier])
        let mark: Action = store.isFavourite(item.id) ? .removeFromFavourites : .addToFavourites
        if section == .favourites { return past + [item.kind == .broadcast ? [mark, .addToGroup, .rename] : [mark, .addToGroup], [.editOrder, .sortBy]] }
        if case .channelGroup = section { return past + [[mark, .addToGroup, .removeFromGroup] + (item.kind == .broadcast ? [.rename] : [])] }
        // One of Vivid's own has its Name in Edit Channel.
        guard item.kind == .broadcast else { return past + [[mark, .addToGroup]] }
        return past + [store.canHideChannels ? [mark, .addToGroup, .rename, .hideChannel] : [mark, .addToGroup, .rename]]
    }

    /// Another playlist's channel is playing, the device can show two, and so
    /// can the account when it's the same one for both.
    @MainActor
    static func canAddToMultiview(_ item: LivePlaylistGuideItem, store: LivePlaylistStore, playback: LiveBroadcastPlayback) -> Bool {
        guard item.kind == .broadcast, playback.offersMultiview, let playing = playback.channel, playing.id != item.id, playback.player?.failure == nil,
              let channel = store.broadcast(item.id), !channel.isHeading else { return false }
        let account = { (channel: LiveBroadcast) in store.playlist(channel.playlistID).map { [$0.server.absoluteString, $0.username] } }
        guard account(channel) == account(playing), let most = store.maxConnections(of: channel.playlistID), most > 0 else { return true }
        return most > 1
    }

    /// Nothing for a channel with no past. Start Over is there when a press on
    /// it would do something, and Back to Live when the channel is behind.
    @MainActor
    private static func pastActions(for item: LivePlaylistGuideItem, store: LivePlaylistStore, playback: LiveBroadcastPlayback) -> [[Action]] {
        guard item.kind == .broadcast, let channel = store.broadcast(item.id), store.reach(of: channel) != nil else { return [] }
        var actions: [Action] = playback.canStartOver(channel) ? [.startOver, .pastProgrammes] : [.pastProgrammes]
        if playback.channelID == item.id, let player = playback.player, TVLivePastText.Place(player, showing: playback.programme)?.isBehind == true {
            actions.append(.backToLive)
        }
        return [actions]
    }

    /// The row one of Vivid's own channels has in its menu in My Channels,
    /// while there's a playlist.
    @MainActor
    static func mark(for channelID: String) -> Action {
        LivePlaylistStore.shared.isFavourite(channelID) ? .removeFromFavourites : .addToFavourites
    }

    /// Marks a channel of either kind or takes the mark off, and says so in
    /// the short note Add to Live shows.
    @MainActor
    static func setFavourite(_ item: LivePlaylistGuideItem, _ isFavourite: Bool, store: LivePlaylistStore) {
        setFavourite(id: item.id, name: item.name, isFavourite, store: store)
    }

    /// `LiveFavouriteMark` does it, as on every device. A test's own store
    /// is marked without the note.
    @MainActor
    static func setFavourite(id: String, name: String, _ isFavourite: Bool, store: LivePlaylistStore) {
        if store === LivePlaylistStore.shared {
            LiveFavouriteMark.set(id, name: name, isFavourite)
        } else {
            store.setFavourite(id, isFavourite)
        }
    }

    let side: TVLivePlaylists
    let menu: TVLivePlaylists.Menu
    var focus: FocusState<TVLivePage.Target?>.Binding

    @State private var store = LivePlaylistStore.shared

    static let width: CGFloat = 440
    /// Where it stands: a little inside the box's words.
    static let leading: CGFloat = TVLiveModel.canvasFrame.minX + LivePlaylistGuideMetrics.television.wordsX + 4

    /// As the menu opened, so no row goes from under the remote.
    private var groups: [[Action]] { menu.actions }

    var height: CGFloat {
        let groups = groups
        return TVLiveChannelMenu.height(rows: groups.reduce(0) { $0 + $1.count }, groups: groups.count)
            + CGFloat(groups.joined().count { $0.subject != nil }) * (Self.tallRow - 68)
    }

    /// A row with a second line.
    static let tallRow: CGFloat = 94

    var body: some View {
        let groups = groups
        VStack(spacing: 0) {
            ForEach(groups.indices, id: \.self) { index in
                if index > 0 { Line() }
                ForEach(groups[index]) { action in
                    Button { side.perform(action, on: menu.item) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: action.title)
                                if let subject = action.subject { Subject(text: subject) }
                            }
                            Spacer(minLength: 12)
                            if let symbol = action.symbol {
                                Symbol(name: symbol)
                            } else if action == .sortBy {
                                Value(text: store.favouriteSort.title)
                            }
                        }
                    }
                    .buttonStyle(RowStyle(height: action.subject == nil ? 68 : Self.tallRow))
                    .focused(focus, equals: .playlists(.menu(action)))
                    .accessibilityValue(Text(verbatim: action == .sortBy ? store.favouriteSort.title : ""))
                }
            }
        }
        .modifier(Panel { side.closeMenu() })
    }

    // MARK: Shared with the sidebar's own menu

    /// The dark panel around the rows. It arrives from its leading side, and
    /// Left closes it as Back does.
    struct Panel: ViewModifier {
        let close: () -> Void

        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.layoutDirection) private var direction
        @State private var hasArrived = false

        func body(content: Content) -> some View {
            content
                .padding(12)
                .frame(width: TVLivePlaylistMenu.width)
                .background {
                    // Frosted, so the guide's words don't show through the tint.
                    RoundedRectangle(cornerRadius: 30, style: .continuous)
                        .fill(.ultraThinMaterial)
                        .shadow(color: .black.opacity(0.6), radius: 40, y: 30)
                    RoundedRectangle(cornerRadius: 30, style: .continuous)
                        .fill(Color(red: 24 / 255, green: 24 / 255, blue: 26 / 255).opacity(0.94))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 30, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                }
                .focusSection()
                .onMoveCommand { move in
                    if move == (direction == .rightToLeft ? .right : .left) { close() }
                }
                .onExitCommand(perform: close)
                .opacity(hasArrived ? 1 : 0)
                .offset(x: hasArrived ? 0 : (direction == .rightToLeft ? 14 : -14))
                .onAppear {
                    withAnimation(reduceMotion ? nil : .timingCurve(0.22, 0.8, 0.24, 1, duration: 0.24)) { hasArrived = true }
                }
                .accessibilityAddTraits(.isModal)
        }
    }

    /// The line between two sections.
    struct Line: View {
        var body: some View {
            Rectangle()
                .fill(Color.white.opacity(0.12))
                .frame(height: 1)
                .padding(.horizontal, 24)
                .padding(.vertical, 8)
        }
    }

    /// A row's symbol is a shade quieter than its words until focused.
    struct Symbol: View {
        let name: String
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            Image(systemName: name)
                .font(.system(size: 26, weight: .medium))
                .opacity(isFocused ? 1 : 0.72)
                .accessibilityHidden(true)
        }
    }

    /// The order Favourites is in, at the end of Sort By.
    private struct Value: View {
        let text: String
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            Text(verbatim: text)
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(isFocused ? Color.black.opacity(0.6) : Color.white.opacity(0.6))
                .accessibilityHidden(true)
        }
    }

    /// Which programme a row is about, under its words.
    private struct Subject: View {
        let text: String
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            Text(verbatim: text)
                .font(.system(size: 22, weight: .regular))
                .foregroundStyle(isFocused ? Color.black.opacity(0.6) : Color.white.opacity(0.6))
        }
    }

    struct RowStyle: ButtonStyle {
        var height: CGFloat = 68

        func makeBody(configuration: Configuration) -> some View {
            Label(label: configuration.label, height: height)
        }

        private struct Label<Content: View>: View {
            let label: Content
            let height: CGFloat
            @Environment(\.isFocused) private var isFocused

            var body: some View {
                label
                    .font(.system(size: 28, weight: .medium))
                    .symbolRenderingMode(.monochrome)
                    .foregroundStyle(isFocused ? Color.black : Color.vividTextPrimary)
                    .lineLimit(1)
                    .padding(.horizontal, 24)
                    .frame(height: height)
                    .frame(maxWidth: .infinity)
                    .background {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(Color(white: 236 / 255).opacity(isFocused ? 1 : 0))
                    }
            }
        }
    }
}
#endif
