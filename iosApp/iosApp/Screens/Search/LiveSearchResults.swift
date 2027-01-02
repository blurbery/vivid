import SwiftUI

/// What Search's Live tab lists: the channels that match, then the programmes
/// and events that are on now, then those to come. A press opens Live with the
/// channel playing, or in sight for something to come.
struct LiveSearchResults: View {
    let query: String
    /// Given the channel, whether it's to be played, as what's still to come
    /// is only shown in the guide, and the words that found it.
    let onOpen: (LiveBroadcast, _ plays: Bool, _ found: String) -> Void

    @State private var model = LiveSearchModel()
    @State private var width: CGFloat = 0
    @State private var logos = LiveChannelLogos()
    /// A row by its section and ID: the same programme could be in two.
    @FocusState private var focused: String?

    /// From here on a row has room for what's next.
    private static let wideWidth: CGFloat = 640

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.found.isEmpty || model.finds.isEmpty {
                empty
            } else {
                // Times and time left follow the clock.
                TimelineView(.everyMinute) { _ in
                    // One stack, so only the rows on screen are made.
                    LazyVStack(alignment: .leading, spacing: 0) {
                        section(.channels, Text(verbatim: String(localized: "search.live.channels", defaultValue: "Channels", comment: "Search: over the live channels whose names match")),
                                model.finds.channels, of: model.finds.channelCount) { Array($0.prefix($1)) } row: { channel in
                            LiveSearchRow(channel: channel, isWide: isWide, logos: logos) { onOpen(channel, true, model.found) }
                                .onAppear { model.row(channel.id, isShown: true) }
                                .onDisappear { model.row(channel.id, isShown: false) }
                        }
                        section(.onNow, Text("On Now", comment: "Search: over the programmes and events that match and are on live channels now"),
                                model.finds.onNow, of: model.finds.onNowCount, best: LiveShowing.best) { showing in
                            LiveSearchRow(channel: showing.channel, showing: showing, isWide: isWide, logos: logos) { onOpen(showing.channel, true, model.found) }
                        }
                        section(.upcoming, Text(verbatim: String(localized: "search.live.upcoming", defaultValue: "Upcoming", comment: "Search: over the programmes and events that match and are still to come on live channels")),
                                model.finds.upcoming, of: model.finds.upcomingCount, best: LiveShowing.best) { showing in
                            LiveSearchRow(channel: showing.channel, showing: showing, isWide: isWide, logos: logos) {
                                // It can have started this second.
                                onOpen(showing.channel, showing.isOn(at: .now), model.found)
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onAppear {
            model.appeared()
            model.search(query)
        }
        .onDisappear { model.disappeared() }
        .onChange(of: query) { model.search(query) }
        .onChange(of: model.version) { model.search(query) }
    }

    private var isWide: Bool { width >= Self.wideWidth }

    /// A heading with how many there are, the first few, and a way to the rest.
    @ViewBuilder
    private func section<Item: Identifiable>(_ section: LiveSearchModel.Section, _ title: Text, _ items: [Item], of count: Int,
                                             best: ([Item], Int) -> [Item], @ViewBuilder row: @escaping (Item) -> some View) -> some View {
        if !items.isEmpty {
            let isOpen = model.isOpen(section), shown = isOpen ? items : best(items, LiveSearchModel.few)
            HStack(alignment: .firstTextBaseline, spacing: LiveSearchLook.gap / 2) {
                title.font(.system(size: LiveSearchLook.headingSize, weight: .bold)).foregroundStyle(Color.white)
                Text(verbatim: count.formatted()).font(.system(size: LiveSearchLook.titleSize, weight: .medium)).foregroundStyle(Color.white.opacity(0.5))
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .padding(.leading, LiveSearchLook.boxInset)
            .padding(.top, LiveSearchLook.overHeading)
            .padding(.bottom, LiveSearchLook.underHeading)
            ForEach(shown) { item in row(item).focused($focused, equals: Self.place(section, item.id)) }
            if shown.count < items.count {
                Button {
                    // Show All goes, and the first row it brought takes its place.
                    let before = Set(shown.map(\.id)), first = items.first { !before.contains($0.id) }
                    model.show(section)
                    #if os(tvOS)
                    Task { focused = first.map { Self.place(section, $0.id) } }
                    #endif
                } label: {
                    Text(verbatim: String(localized: "search.live.showAll", defaultValue: "Show All", comment: "Search: shows every live channel or programme that was found, in place of the first few"))
                        .font(.system(size: LiveSearchLook.showAllSize, weight: .semibold))
                        .padding(.horizontal, LiveSearchLook.gap)
                        .frame(height: LiveSearchLook.showAllHeight)
                }
                .buttonStyle(LiveSearchShowAllStyle())
                .padding(.leading, LiveSearchLook.boxInset)
                .padding(.top, LiveSearchLook.underHeading)
            }
        }
    }

    private static func place(_ section: LiveSearchModel.Section, _ id: some Hashable) -> String { "\(section) \(id)" }

    @ViewBuilder
    private var empty: some View {
        VStack {
            Spacer(minLength: LiveSearchLook.emptyTop)
            if model.found.isEmpty {
                EmptyStateView(icon: LiveSidebarModel.librarySymbol, title: "Search Live", subtitle: "Find channels and what’s on them")
            } else if model.isReading {
                ProgressView()
            } else if model.hasFailed {
                EmptyStateView(icon: LiveSidebarModel.librarySymbol, title: "Couldn’t Load", subtitle: "A playlist couldn’t be read, so its channels weren’t searched.")
            } else {
                EmptyStateView(icon: LiveSidebarModel.librarySymbol, title: "No results", subtitle: "Try a different search term")
            }
        }
        .frame(maxWidth: .infinity)
        // Nothing is said while the first letters are being looked for.
        .opacity(model.found.isEmpty && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0 : 1)
    }
}

/// The sizes of Live's own rows, on each device.
@MainActor
enum LiveSearchLook {
    #if os(tvOS)
    static let rowHeight: CGFloat = 108, tile = CGSize(width: 124, height: 68), tileRadius: CGFloat = 14, logo = CGSize(width: 96, height: 50)
    static let nameSize: CGFloat = 30, titleSize: CGFloat = 25, smallSize: CGFloat = 22, headingSize: CGFloat = 31, gap: CGFloat = 22
    /// Apple TV's box goes round the tile, the name and what's on, as the
    /// guide's does, and never the whole row.
    static let boxWidth: CGFloat = 636, boxHeight: CGFloat = 88, boxRadius: CGFloat = 30, boxInset: CGFloat = 10, rim: CGFloat = 4
    static let overHeading: CGFloat = 24, underHeading: CGFloat = 10, showAllSize: CGFloat = 25, showAllHeight: CGFloat = 60, emptyTop: CGFloat = 80
    #else
    static let rowHeight: CGFloat = 82, tile = CGSize(width: 88, height: 62), tileRadius: CGFloat = 13, logo = CGSize(width: 62, height: 42)
    static let nameSize: CGFloat = 16.5, titleSize: CGFloat = 13.5, smallSize: CGFloat = 12.5, headingSize: CGFloat = 20, gap: CGFloat = 14
    static let boxInset: CGFloat = 0, overHeading: CGFloat = 14, underHeading: CGFloat = 4, showAllSize: CGFloat = 15, showAllHeight: CGFloat = 36
    static var emptyTop: CGFloat { PhoneDuo.isDuo ? 24 : 80 }
    #endif
}

private struct LiveSearchRow: View {
    let channel: LiveBroadcast
    /// What was found on it, which then leads. Nil when the channel was.
    var showing: LiveShowing?
    let isWide: Bool
    let logos: LiveChannelLogos
    let open: () -> Void

    @State private var store = LivePlaylistStore.shared

    /// What a row says, read where it's drawn, so only this row is drawn again
    /// as its guide arrives.
    private struct Words {
        /// The channel, or what was found on it.
        var name: String
        var isLive = false
        var title: String?
        var left: String?
        /// In the middle, where there's room.
        var over: String?
        var under: String?
        /// The channel, where when it starts takes its line.
        var channel: String?
        /// When something more than a day off is on, which is only in the
        /// middle.
        var spokenTime: String?
    }

    private var words: Words {
        let now = Date()
        if let showing {
            let isOn = showing.isOn(at: now), range = showing.end.map { (showing.start..<max(showing.start, $0)).formatted(date: .omitted, time: .shortened) }
            let isToday = Calendar.current.isDate(showing.start, inSameDayAs: now), isSoon = showing.start.timeIntervalSince(now) < 24 * 3600
            let left: String? = if !isOn {
                // The times are in the middle where there's room.
                if !isWide || range == nil { LiveEventText.starts(showing.start, at: now) } else { isSoon ? LiveEventText.wait(until: showing.start, at: now) : nil }
            } else {
                showing.end.map { LiveGuideText.left(minutes: max(0, Int(($0.timeIntervalSince(now) / 60).rounded(.up)))) }
            }
            let channel = channel.shownName(showing.channelName), isBelow = !isOn && !isWide
            return Words(name: showing.title, isLive: showing.isEvent && isOn, title: isBelow ? nil : channel, left: left,
                         over: range == nil || isToday ? nil : LiveEventText.day(showing.start, at: now), under: range, channel: isBelow ? channel : nil,
                         spokenTime: isOn ? nil : LiveEventText.starts(showing.start, at: now))
        }
        _ = store.guide.revision(channel.id)
        // The event in the channel's name stands in for a guide.
        if let event = store.guide.event(channel.id) {
            return Words(name: channel.shownName(event.channel), isLive: event.stage(at: now) == .live, title: event.title ?? LiveEventText.none,
                         left: event.title == nil ? nil : LiveEventText.line(event, at: now))
        }
        let programmes = store.guide.programmes(channel.id, from: now, to: now.addingTimeInterval(12 * 3600)).filter { !$0.isFiller }
        let current = programmes.first { $0.start <= now && now < $0.end }, next = programmes.first { $0.start > now }
        return Words(name: channel.shownName(), title: current.map(LiveGuideText.title),
                     left: current.map { LiveGuideText.left(minutes: LiveGuideText.minutesLeft($0, at: now)) },
                     over: next.map { LiveGuideText.time($0.start) }, under: next.map(LiveGuideText.title))
    }

    var body: some View {
        let words = words, category = store.categoryName(of: channel) ?? "", playlist = store.playlist(channel.playlistID)?.name ?? ""
        Button(action: open) {
            HStack(spacing: LiveSearchLook.gap) {
                lead(words, place: isWide ? nil : [words.channel ?? playlist, category].filter { !$0.isEmpty }.joined(separator: " · "))
                if isWide {
                    VStack(alignment: .leading, spacing: 2) {
                        if let over = words.over { small(over).monospacedDigit() }
                        if let under = words.under { line(under) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .trailing, spacing: 2) {
                        line(category)
                        small(playlist)
                    }
                    .frame(maxWidth: 320, alignment: .trailing)
                    .fixedSize(horizontal: true, vertical: false)
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, minHeight: LiveSearchLook.rowHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(Text(verbatim: [words.name, words.isLive ? LiveEventText.live : nil, words.title ?? words.channel, words.left ?? words.spokenTime, category, playlist]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")))
        .buttonStyle(LiveSearchRowStyle())
        #if os(tvOS)
        .focusEffectDisabled()
        #else
        .hoverEffect(.highlight)
        #endif
        .contextMenu { menu }
    }

    /// The tile, the name and what's on, which Apple TV's box goes round.
    private func lead(_ words: Words, place: String?) -> some View {
        HStack(spacing: LiveSearchLook.gap) {
            LiveSearchLogo(address: channel.logoURL, logos: logos)
                .frame(width: LiveSearchLook.tile.width, height: LiveSearchLook.tile.height)
                .background(Color.white.opacity(0.085), in: RoundedRectangle(cornerRadius: LiveSearchLook.tileRadius, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: LiveSearchLook.gap / 2) {
                    Text(verbatim: words.name)
                        .font(.system(size: LiveSearchLook.nameSize, weight: .semibold))
                        .foregroundStyle(Color.white)
                    if words.isLive {
                        Text(AttributedString(LiveEventText.mark(beside: LiveSearchLook.titleSize))).layoutPriority(1)
                    }
                }
                HStack(alignment: .firstTextBaseline, spacing: LiveSearchLook.gap / 2) {
                    if let title = words.title { line(title) }
                    if let left = words.left {
                        Text(verbatim: left)
                            .font(.system(size: LiveSearchLook.titleSize, weight: .medium).monospacedDigit())
                            .foregroundStyle(Color.white.opacity(0.5))
                            .layoutPriority(words.title == nil ? 0 : 1)
                    }
                }
                if let place { small(place) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        #if os(tvOS)
        .padding(.leading, LiveSearchLook.boxInset)
        .padding(.trailing, 24)
        .frame(width: LiveSearchLook.boxWidth, height: LiveSearchLook.boxHeight)
        .background { LiveSearchBox() }
        #else
        .frame(maxWidth: isWide ? 400 : .infinity)
        #endif
    }

    private func line(_ text: String) -> some View {
        Text(verbatim: text).font(.system(size: LiveSearchLook.titleSize, weight: .medium)).foregroundStyle(Color.white.opacity(0.72))
    }

    private func small(_ text: String) -> Text {
        Text(verbatim: text).font(.system(size: LiveSearchLook.smallSize, weight: .medium)).foregroundStyle(Color.white.opacity(0.48))
    }

    /// What holding a channel offers in Live, without what belongs to the list
    /// it's held in there.
    @ViewBuilder
    private var menu: some View {
        let isFavourite = store.isFavourite(channel.id), name = channel.shownName()
        Button { LiveFavouriteMark.set(channel.id, name: name, !isFavourite) } label: {
            Label { Text(verbatim: isFavourite ? LiveFavouriteMark.removeTitle : LiveFavouriteMark.addTitle) } icon: {
                Image(systemName: isFavourite ? "heart.slash" : "heart")
            }
        }
        Menu {
            ForEach(store.channelGroups) { group in
                let isIn = store.isInGroup(group.id, channel.id)
                Button { LiveGroups.set(channel.id, name: name, in: group, !isIn) } label: {
                    if isIn {
                        Label { Text(verbatim: group.name) } icon: { Image(systemName: "checkmark") }
                    } else {
                        Text(verbatim: group.name)
                    }
                }
            }
            Divider()
            Button { LiveGroups.askForNew(with: channel.id, name: name) } label: {
                Label { Text(verbatim: LiveGroups.newTitle) } icon: { Image(systemName: LiveGroups.newSymbol) }
            }
        } label: {
            Label { Text(verbatim: LiveGroups.addTitle) } icon: { Image(systemName: LiveGroups.addSymbol) }
        }
    }
}

#if os(tvOS)
/// The guide's focus box: a grey fill and its rim.
private struct LiveSearchBox: View {
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: LiveSearchLook.boxRadius, style: .continuous)
        shape.fill(Color(red: 24 / 255, green: 24 / 255, blue: 26 / 255))
            .overlay { shape.strokeBorder(Color.white, lineWidth: LiveSearchLook.rim) }
            .opacity(isFocused ? 1 : 0)
            .animation(.easeOut(duration: 0.15), value: isFocused)
    }
}
#endif

/// Show All: quiet, and light with dark ink in focus, as Live's own rows are.
private struct LiveSearchShowAllStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Label(label: configuration.label, isPressed: configuration.isPressed) }

    private struct Label<Content: View>: View {
        let label: Content
        let isPressed: Bool
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            label
                .foregroundStyle(isFocused ? Color.black : Color.white.opacity(0.86))
                .background(isFocused ? Color(white: 236 / 255) : Color.white.opacity(0.1), in: Capsule())
                .opacity(isPressed ? 0.7 : 1)
        }
    }
}

/// The row never shrinks or dims on Apple TV, where the box says enough.
private struct LiveSearchRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        #if os(tvOS)
        configuration.label
        #else
        configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
        #endif
    }
}

/// A channel's logo on its tile, or Live's faint symbol when it has none. The
/// tile is empty while one is read.
private struct LiveSearchLogo: View {
    let address: String?
    let logos: LiveChannelLogos
    @State private var image: UIImage?
    @State private var isMissing = false
    @Environment(\.displayScale) private var scale

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
            } else if isMissing {
                Image(systemName: LiveSidebarModel.librarySymbol)
                    .font(.system(size: LiveSearchLook.titleSize + 5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.34))
            }
        }
        .task(id: address) {
            image = nil
            isMissing = false
            guard let address, !address.isEmpty else { return isMissing = true }
            let found = await logos.image(address, room: LiveSearchLook.logo, scale: scale)
            guard !Task.isCancelled else { return }
            image = found
            isMissing = found == nil
        }
    }
}
