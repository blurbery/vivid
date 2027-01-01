#if os(tvOS)
import SwiftUI

/// The picture beside the words while a playlist or Favourites shows: the
/// channel's own logo in full colour, standing where a title's poster does.
/// One of Vivid's own channels among the favourites keeps its title's
/// poster, as it has in My Channels.
struct TVLivePlaylistPoster: View {
    let side: TVLivePlaylists

    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The title or logo the box has rested on for a moment, so passing over
    /// channels loads nothing.
    @State private var settled = ""

    /// The logo's room: about three quarters of the frame's width.
    private static let logoRoom = CGSize(width: 200, height: 200)

    var body: some View {
        let subject = side.subject
        let key = Self.key(subject)
        ZStack {
            Color.black
            content(subject)
        }
        .frame(width: TVLivePoster.size.width, height: TVLivePoster.size.height)
        .clipShape(RoundedRectangle(cornerRadius: TVLivePage.previewRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: TVLivePage.previewRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.17), lineWidth: 1.5)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: key)
        .task(id: key) {
            try? await Task.sleep(for: TVAdaptiveAmbience.settle)
            if !Task.isCancelled { settled = key }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private static func key(_ subject: TVLivePlaylists.Subject) -> String {
        switch subject {
        case .none: ""
        case .programme(let item, let programme): item.kind == .own ? "t." + programme.title.id : "c." + item.id
        case .channel(let item, _), .event(let item, _), .past(let item, _): "c." + item.id
        case .message(let title, _): "m." + title
        case .editOrder: "edit"
        }
    }

    @ViewBuilder
    private func content(_ subject: TVLivePlaylists.Subject) -> some View {
        switch subject {
        case .none:
            EmptyView()
        case .programme(let item, let programme) where item.kind == .own:
            poster(programme.title)
        case .programme(let item, _), .channel(let item, _), .event(let item, _), .past(let item, _):
            if item.kind == .own {
                symbol(LiveSidebarModel.librarySymbol, size: 60)
            } else {
                TVLiveChannelLogo(address: item.logoURL, logos: side.feed.canvas.logos, room: Self.logoRoom,
                                  isLoadingEnabled: settled == "c." + item.id)
                    .id(item.id)
                    .transition(.opacity)
            }
        case .message:
            symbol(side.section == .favourites ? "heart" : LiveSidebarModel.librarySymbol, size: 54)
        case .editOrder:
            symbol("arrow.up.arrow.down", size: 54)
        }
    }

    private func symbol(_ name: String, size: CGFloat) -> some View {
        Image(systemName: name)
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(Color.vividTextBody)
            .transition(.opacity)
    }

    @ViewBuilder
    private func poster(_ title: LiveTitle) -> some View {
        if let request = TVLivePoster.request(for: title, scale: displayScale) {
            VividLazyImage(request: request, transaction: Transaction(animation: reduceMotion ? nil : .easeOut(duration: 0.2)),
                           isLoadingEnabled: settled == "t." + title.id) { state in
                // Never empty: a loader with nothing in it never starts.
                ZStack {
                    Color.black
                    if let image = state.image {
                        image
                            .resizable()
                            .interpolation(.high)
                            .scaledToFill()
                            .frame(width: TVLivePoster.size.width, height: TVLivePoster.size.height)
                            .id(title.id)
                            .transition(.opacity)
                    }
                }
            }
        }
    }
}

/// One channel's logo at the size the top of the page shows it. With none,
/// or one that can't be read, Live's own symbol stands in, as it does in the
/// rows.
struct TVLiveChannelLogo: View {
    let address: String?
    let logos: LiveChannelLogos
    let room: CGSize
    let isLoadingEnabled: Bool

    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var image: UIImage?
    @State private var isMissing = false
    /// The address `image` and `isMissing` are for. A channel that's read
    /// again can have another logo while it stays the same channel.
    @State private var shown: String?

    private struct Load: Equatable {
        let address: String?
        let isEnabled: Bool
    }

    var body: some View {
        // Never the logo of an address the channel no longer has.
        let picture = shown == address ? image : nil
        ZStack {
            if let picture {
                Image(uiImage: picture)
                    .transition(.opacity)
            } else if (shown == address && isMissing) || address == nil {
                Image(systemName: LiveSidebarModel.librarySymbol)
                    .font(.system(size: 60, weight: .medium))
                    .foregroundStyle(Color.vividTextBody)
            }
        }
        .frame(width: room.width, height: room.height)
        .onAppear {
            // One that's ready shows at once, as a poster in memory does.
            shown = address
            if let address, case .ready(let ready) = logos.look(address, room: room, scale: displayScale) { image = ready }
        }
        .task(id: Load(address: address, isEnabled: isLoadingEnabled)) {
            if shown != address {
                // Another logo for the same channel: the old one and what was
                // learnt of it go, and the new one is read.
                shown = address
                isMissing = false
                if let address, case .ready(let ready) = logos.look(address, room: room, scale: displayScale) {
                    image = ready
                } else {
                    image = nil
                }
            }
            guard isLoadingEnabled, image == nil, let address else { return }
            let found = await logos.image(address, room: room, scale: displayScale)
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                image = found
                isMissing = found == nil
            }
        }
    }
}

/// The words between the picture and the preview while a playlist or
/// Favourites shows: the channel's name as the playlist has it, then what's
/// on in words, its times and what it's about.
struct TVLivePlaylistInfo: View {
    let side: TVLivePlaylists

    @State private var playback = LivePlayback.shared
    @State private var library = LiveStore.shared
    @State private var playlists = LivePlaylistStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let subject = side.subject
        VStack(alignment: .leading, spacing: 0) {
            content(subject)
        }
        .frame(width: TVLiveInfoPanel.size.width, height: TVLiveInfoPanel.size.height, alignment: .leading)
        // New words arrive dimmed and come up, as the page's own do.
        .keyframeAnimator(initialValue: 1.0, trigger: reduceMotion ? "" : key(subject)) { view, opacity in
            view.opacity(opacity)
        } keyframes: { _ in
            KeyframeTrack {
                MoveKeyframe(0.25)
                CubicKeyframe(1.0, duration: 0.26)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func key(_ subject: TVLivePlaylists.Subject) -> String {
        switch subject {
        case .none: "none"
        case .programme(_, let programme): "p." + programme.id
        case .channel(let item, let words): "c.\(item.id).\(words)"
        case .event(let item, let event): "e.\(item.id).\(event.title ?? "").\(event.when ?? "")"
        case .past(let item, .programme(let programme)): "p.\(item.id).\(programme.start)"
        case .past(let item, .words(let words)): "c.\(item.id).\(words)"
        case .message(let title, let words): "m.\(title).\(words)"
        case .editOrder: "edit"
        }
    }

    @ViewBuilder
    private func content(_ subject: TVLivePlaylists.Subject) -> some View {
        switch subject {
        case .none:
            EmptyView()
        case .programme(let item, let programme):
            if item.kind == .own {
                ownWords(programme)
            } else if programme.isOn(at: Date()), let place = place(on: item) {
                // An hour nothing is known about is called by the channel.
                let isFiller = place.programme?.isFiller == true
                broadcastWords(isFiller ? nil : item.name, place.programme ?? programme, titled: isFiller ? item.name : nil, when: place.words)
            } else {
                broadcastWords(item.name, programme, when: when(programme))
            }
        case .channel(let item, let words):
            big(item.name)
            if let place = place(on: item) {
                line(place.words, topGap: 10)
            } else if !words.isEmpty {
                paragraph(words, topGap: 14)
            }
        case .past(let item, let subject):
            past(subject, on: item)
        case .event(let item, let event):
            // Its short name, the event, then when it is. A channel kept for
            // events that has none says so.
            let _ = side.minute
            let now = Date()
            if let place = place(on: item), let past = place.programme, past.eventChannel == nil {
                // Something else that has been on is playing there.
                broadcastWords(past.isFiller ? nil : event.channel, past, titled: past.isFiller ? event.channel : nil, when: place.words)
            } else if let title = event.title {
                eyebrow(event.channel, lines: 2, isLive: event.stage(at: now) == .live)
                big(title)
                if let when = place(on: item)?.words ?? LiveEventText.line(event, at: now, isWhole: true) { line(when, topGap: 10) }
                if let overview = event.overview, !overview.isEmpty { paragraph(overview, topGap: 10) }
            } else {
                big(event.channel)
                paragraph(LiveEventText.none, topGap: 14)
            }
        case .message(let title, let words):
            big(title)
            paragraph(words, topGap: 14)
        case .editOrder:
            eyebrow(String(localized: "Favourites"), lines: 1)
            big(String(localized: "Edit Order", comment: "Live: lets the viewer put their favourite channels in their own order"))
            paragraph(String(localized: "Press a channel to pick it up. Move it, then press again to put it down.",
                             comment: "Live on Apple TV: how to change the order of the favourite channels with the remote"),
                      topGap: 14)
        }
    }

    // MARK: A playlist's channel

    @ViewBuilder
    private func broadcastWords(_ name: String?, _ programme: LiveProgramme, titled title: String? = nil, when: String) -> some View {
        if let name { eyebrow(name, lines: 2) }
        big(title ?? programme.title.title)
        line(when, topGap: 10)
        if let overview = programme.title.overview, !overview.isEmpty {
            paragraph(overview, topGap: 10)
        }
    }

    /// Where the viewer is on the channel that's playing, once they've paused
    /// it or gone back on it, and what's on there when that has ended. Nil for
    /// every other channel, and at live.
    private func place(on item: LivePlaylistGuideItem) -> (programme: LiveProgramme?, words: String)? {
        let broadcasts = side.broadcasts
        guard item.kind == .broadcast, broadcasts.channelID == item.id, let player = broadcasts.player,
              let place = TVLivePastText.Place(player, showing: broadcasts.programme), !place.standing.isLive else { return nil }
        let shown = broadcasts.programme, paused = place.isPaused ? String(localized: "Paused") : nil
        if place.isPast, let shown, shown.eventChannel == nil {
            return (shown, [paused, TVLivePastText.when(start: shown.start, end: shown.end, now: place.standing.now)].compactMap { $0 }.joined(separator: " · "))
        }
        let words = place.words
        guard paused != nil || words != nil else { return nil }
        let range = shown.flatMap { $0.isFiller || $0.eventChannel != nil ? nil : LiveGuideText.range($0) }
        return (shown, [paused ?? range, words].compactMap { $0 }.joined(separator: " · "))
    }

    /// Something that has been on, or why nothing is listed.
    @ViewBuilder
    private func past(_ subject: TVLivePastList.Subject, on item: LivePlaylistGuideItem) -> some View {
        let name = playlists.guide.event(item.id)?.channel ?? item.name
        switch subject {
        case .programme(let programme):
            let _ = side.minute
            if let title = programme.title {
                eyebrow(name, lines: 2)
                big(title)
            } else {
                big(name)
            }
            line(isPaused(programme, on: item) ? String(localized: "Paused")
                 : TVLivePastText.when(start: programme.start, end: programme.end, isKept: programme.isKept, now: Date()), topGap: 10)
            if let overview = programme.overview, !overview.isEmpty { paragraph(overview, topGap: 10) }
        case .words(let words):
            big(name)
            if !words.isEmpty { paragraph(words, topGap: 14) }
        }
    }

    private func isPaused(_ programme: LivePastProgramme, on item: LivePlaylistGuideItem) -> Bool {
        let broadcasts = side.broadcasts
        guard broadcasts.channelID == item.id, let player = broadcasts.player, player.isPaused, let moment = player.standing?.moment else { return false }
        return programme.start <= moment && moment < programme.end
    }

    /// "6:45 pm to 8:45 pm · 1h 3m left", or its length for a later title.
    private func when(_ programme: LiveProgramme) -> String {
        _ = side.minute
        let now = Date()
        let range = LiveGuideText.range(programme)
        let tail = programme.isOn(at: now)
            ? LiveGuideText.left(minutes: LiveGuideText.minutesLeft(programme, at: now))
            : LiveGuideText.length(seconds: programme.seconds)
        if let day = LiveGuideText.dayIfAnother(programme.start, than: now) {
            return "\(day), \(range) · \(tail)"
        }
        return "\(range) · \(tail)"
    }

    // MARK: One of Vivid's own channels, among the favourites

    /// As `TVLiveInfoPanel` has a title in My Channels: the channel's name
    /// over the title's logo, its episode or year, its times and its overview.
    @ViewBuilder
    private func ownWords(_ programme: LiveProgramme) -> some View {
        if let who = ownChannelName(for: programme) {
            eyebrow(who, lines: 1)
        }
        ownLogo(programme.title)
        Text(verbatim: TVLiveWords.detail(programme))
            .font(.system(size: 30, weight: .semibold))
            .foregroundStyle(Color.vividTextPrimary)
            .lineLimit(1)
            .frame(height: 40)
            .padding(.top, 22)
        line(ownWhen(programme), topGap: 0)
        if let overview = LiveSpoilers.overview(of: programme), !overview.isEmpty {
            paragraph(overview, topGap: 10, width: 640)
        }
    }

    private func ownChannelName(for programme: LiveProgramme) -> String? {
        guard let channel = library.channel(programme.channelID) else { return nil }
        if LiveGuideText.isOwnSeries(programme), channel.name == programme.title.title { return nil }
        return channel.name
    }

    private func ownWhen(_ programme: LiveProgramme) -> String {
        if playback.programme?.id == programme.id, !playback.isWithTimetable {
            _ = side.minute
            if playback.isPaused { return String(localized: "Paused") }
            return LiveGuideText.left(minutes: playback.minutesLeft)
        }
        return when(programme)
    }

    @ViewBuilder
    private func ownLogo(_ title: LiveTitle) -> some View {
        let url = title.logoURL.flatMap { raw -> URL? in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : URL(string: trimmed)
        }
        if let url {
            VividLazyImage(request: VividImageRequest(url: url), transaction: Transaction(animation: nil)) { state in
                if let image = state.image, let pixels = state.pixelSize, pixels.width > 0, pixels.height > 0 {
                    let size = TVLiveInfoPanel.logoSize(aspect: pixels.width / pixels.height)
                    image
                        .resizable()
                        .interpolation(.high)
                        .frame(width: size.width, height: size.height)
                        .accessibilityLabel(Text(verbatim: title.title))
                } else {
                    big(title.title)
                }
            }
        } else {
            big(title.title)
        }
    }

    // MARK: Pieces

    private func eyebrow(_ text: String, lines: Int, isLive: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(verbatim: text)
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(Color.vividTextBody)
                .lineLimit(lines)
                .multilineTextAlignment(.leading)
            if isLive {
                Text(verbatim: LiveEventText.live)
                    .font(.system(size: 22, weight: .bold))
                    .tracking(0.9)
                    .foregroundStyle(Color(uiColor: LiveEventText.tone))
                    .fixedSize()
            }
        }
        .frame(minHeight: 32)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.bottom, 18)
    }

    /// A long title steps down a size, so two lines of it still fit.
    private func big(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: text.count > 30 ? 48 : 60, weight: .bold))
            .foregroundStyle(Color.vividTextPrimary)
            .lineLimit(2)
            .minimumScaleFactor(0.7)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func line(_ text: String, topGap: CGFloat) -> some View {
        Text(verbatim: text)
            .font(.system(size: 26, weight: .medium).monospacedDigit())
            .foregroundStyle(Color.vividTextBody)
            .lineLimit(1)
            .frame(height: 36)
            .padding(.top, topGap)
    }

    private func paragraph(_ text: String, topGap: CGFloat, width: CGFloat = 590) -> some View {
        Text(verbatim: text)
            .font(.system(size: 26))
            .lineSpacing(4)
            .foregroundStyle(Color.vividTextBody)
            .lineLimit(3)
            .multilineTextAlignment(.leading)
            .frame(width: width, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, topGap)
    }
}
#endif
