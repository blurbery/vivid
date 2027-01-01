import SwiftUI

/// What Settings' small picture of the Live page shows.
enum SettingsLiveScene: Equatable {
    /// Vivid's own channels: Live as it is with no playlist.
    case channels
    /// The sidebar open over a playlist's guide. Nil before there is one.
    case playlist(id: String?)
}

/// The words the small Live page is drawn from. Nothing here is asked of a
/// server: the titles and artwork are Home's saved rows, the channels are the
/// ones the profile has, and a playlist's names are the ones already read.
/// A name that isn't known is drawn as a plain bar, never made up.
@MainActor
struct SettingsLiveSketch {
    struct Row: Identifiable {
        let id: Int
        var name: String?
        var title: String?
        /// What its tile shows on one of Vivid's own channels.
        var item: SectionItem?
        /// Minutes from now to each later title, and what it is.
        var later: [(minutes: Double, title: String?)]
    }

    struct Sidebar {
        var playlist: String?
        var categories: [String?]
        /// The order they're in, as Live's own Sort names it.
        var sort = LiveSidebarSort.playlist
    }

    var rows: [Row]
    /// What's on the first channel, for the poster and the words on top.
    var lead: SectionItem?
    var sidebar: Sidebar?

    /// A title's own backdrop: a series' own for an episode, never the
    /// episode's still.
    static func backdrop(of item: SectionItem) -> (url: String, thumbhash: String?)? {
        if let url = item.seriesBackdropUrl, !url.isEmpty { return (url, item.seriesBackdropThumbhash) }
        let isEpisode = item.seriesTitle != nil || item.backdropIsEpisodeStill == true
        guard !isEpisode, let url = item.backdropUrl, !url.isEmpty else { return nil }
        return (url, item.backdropThumbhash)
    }

    /// When each row's later titles start. A picture's evening, not a timetable.
    private static let evenings: [[Double]] = [[123], [9, 78, 139], [62, 108], [97, 147], [86, 171], [40, 133], [71, 150], [28, 119]]

    init(scene: SettingsLiveScene, isOn: Bool, model: SettingsMiniatureModel, rowCount: Int) {
        var seen = Set<String>()
        var titles = model.rows.flatMap(\.items).filter { seen.insert($0.seriesTitle ?? $0.title).inserted }
        // The first channel plays something with a picture to show.
        if let pictured = titles.firstIndex(where: { Self.backdrop(of: $0) != nil && !($0.posterUrl ?? "").isEmpty }), pictured > 0 {
            titles.insert(titles.remove(at: pictured), at: 0)
        }
        var next = rowCount
        func later(_ row: Int, known: Bool) -> [(minutes: Double, title: String?)] {
            Self.evenings[row % Self.evenings.count].map { minutes in
                defer { next += 1 }
                return (minutes, known && next < titles.count ? titles[next].seriesTitle ?? titles[next].title : nil)
            }
        }
        switch scene {
        case .channels:
            // Turned off, nothing of Live is read.
            let names = isOn ? LiveStore.shared.channels.map(\.name) : []
            let count = names.isEmpty ? rowCount : min(names.count, rowCount)
            lead = titles.first
            rows = (0..<count).map { row in
                let title = row < titles.count ? titles[row].seriesTitle ?? titles[row].title : nil
                return Row(id: row, name: row < names.count ? names[row] : nil, title: title, item: row < titles.count ? titles[row] : nil,
                           later: later(row, known: true))
            }
        case .playlist(let id):
            var names: [String] = [], categories: [String?] = Array(repeating: nil, count: 12), playlist: String?
            var sort = LiveSidebarSort.playlist
            if let id {
                let store = LivePlaylistStore.shared
                playlist = store.playlist(id)?.name
                names = store.broadcasts(in: .playlist(id: id)).lazy.filter { !$0.isHeading }.prefix(rowCount).map(store.name(of:))
                let pinned = store.pins.filter { $0.playlistID == id }.map { store.name(of: $0.group, in: id) }
                let read = Array((pinned + store.groups(in: id).lazy.prefix(14).map { store.name(of: $0, in: id) }).prefix(14))
                if !read.isEmpty { categories = read }
                sort = store.sort(of: id)
            }
            lead = nil
            rows = (0..<rowCount).map { row in
                Row(id: row, name: row < names.count ? names[row] : nil, title: nil, later: later(row, known: false))
            }
            sidebar = Sidebar(playlist: playlist, categories: categories, sort: sort)
        }
    }
}

/// A small Live page for Settings' previews, drawn at the page's own sizes
/// and scaled down, on black as Live always is. It follows the Live switch:
/// off, the page is dimmed. Nothing plays in it.
struct SettingsLiveMiniature: View {
    /// Which device's page it is a picture of.
    struct Shape: Equatable {
        /// The picture, and the page it shows.
        let size: CGSize
        let page: CGSize
        /// The iPhone's page: the preview on top and the guide under it.
        var isPhone = false
        var isTelevision = false
        var hasIsland = false

        var scale: CGFloat { size.width / page.width }

        /// Apple TV: 600 by 338, every size the page's own divided by 3.2.
        static let television = Shape(size: CGSize(width: 600, height: 338), page: CGSize(width: 1920, height: 1081.6), isTelevision: true)

        /// A touch device's screen `width` points wide, drawn at `size`.
        static func touch(size: CGSize, width: CGFloat, isPhone: Bool, hasIsland: Bool) -> Shape {
            Shape(size: size, page: CGSize(width: width, height: size.height * width / size.width), isPhone: isPhone, hasIsland: hasIsland)
        }
    }

    let model: SettingsMiniatureModel
    let shape: Shape
    let scene: SettingsLiveScene
    @AppStorage private var showsLive: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(model: SettingsMiniatureModel, shape: Shape, scene: SettingsLiveScene) {
        self.model = model
        self.shape = shape
        self.scene = scene
        _showsLive = AppStorage(wrappedValue: false, MobileProfilePreferenceKeys.key("vivid.mobile.showLiveTab"))
    }

    private static let ink = SettingsStagePalette.ink
    private static let barFill = Color.white.opacity(0.16)

    var body: some View {
        let sketch = SettingsLiveSketch(scene: scene, isOn: showsLive, model: model, rowCount: shape.isPhone ? 7 : 5)
        Color.black
            .overlay(alignment: .topLeading) {
                Group {
                    if shape.isPhone { phonePage(sketch) } else { widePage(sketch) }
                }
                .frame(width: shape.page.width, height: shape.page.height, alignment: .topLeading)
                .scaleEffect(shape.scale, anchor: .topLeading)
                .frame(width: shape.size.width, height: shape.size.height, alignment: .topLeading)
                .opacity(showsLive ? 1 : 0.3)
            }
            .overlay(alignment: .top) {
                if shape.isTelevision {
                    notch.opacity(showsLive ? 1 : 0.3)
                } else if shape.hasIsland {
                    Capsule().fill(.black).frame(width: 44, height: 13).padding(.top, 6)
                }
            }
            .frame(width: shape.size.width, height: shape.size.height)
            .clipped()
            .foregroundStyle(Self.ink)
            .environment(\.colorScheme, .dark)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: showsLive)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: scene)
            .accessibilityHidden(true)
    }

    // MARK: Pieces

    /// A plain bar where words aren't known.
    private func bar(_ width: CGFloat, _ height: CGFloat) -> some View {
        Capsule().fill(Self.barFill).frame(width: width, height: height)
    }

    /// A name, or a bar as long as a name.
    @ViewBuilder
    private func words(_ text: String?, size: CGFloat, weight: Font.Weight, opacity: Double = 1, bar width: CGFloat) -> some View {
        if let text {
            Text(verbatim: text).font(.system(size: size, weight: weight)).opacity(opacity).lineLimit(1)
        } else {
            bar(width, size * 0.5).frame(height: size * 1.2)
        }
    }

    /// A channel's tile. On one of Vivid's own it has the logo of what's on,
    /// or its picture. On a playlist's it has a plain shape, never a real logo.
    private func tile(_ row: SettingsLiveSketch.Row, isPlaylist: Bool, isPlaying: Bool, size: CGSize, room: CGSize) -> some View {
        let shape = RoundedRectangle(cornerRadius: LivePlaylistGuideCell.Tile.radius(height: size.height), style: .continuous)
        return ZStack {
            if isPlaylist {
                stand(row.id, in: room)
            } else if let logo = row.item?.logoUrl, !logo.isEmpty {
                AsyncImageView(url: logo, targetSize: CGSize(width: room.width * self.shape.scale * 2, height: room.height * self.shape.scale * 2), contentMode: .fit)
                    .frame(width: room.width, height: room.height)
            } else if let item = row.item, let backdrop = SettingsLiveSketch.backdrop(of: item) {
                artwork(backdrop.url, thumbhash: backdrop.thumbhash, size: size)
            } else {
                Image(systemName: AppTab.live.icon).font(.system(size: size.height * 0.3)).opacity(0.35)
            }
        }
        .frame(width: size.width, height: size.height)
        .background(isPlaying ? Color.black.opacity(0.4) : Color.white.opacity(0.085))
        .clipShape(shape)
    }

    /// Add Channel's: a plus on a fainter tile.
    private func addTile(size: CGSize) -> some View {
        RoundedRectangle(cornerRadius: LivePlaylistGuideCell.Tile.radius(height: size.height), style: .continuous)
            .fill(.white.opacity(0.05))
            .frame(width: size.width, height: size.height)
            .overlay { Image(systemName: "plus").font(.system(size: size.height * 0.32, weight: .medium)).opacity(0.6) }
    }

    /// The small bars after the name of the channel that's playing.
    private func bars(beside type: CGFloat) -> some View {
        Image(uiImage: LivePlaylistGuideCell.Tile.bars)
            .resizable()
            .frame(width: type * 12.5 / 13, height: type * 10 / 13)
    }

    /// A plain shape where a channel's logo goes.
    private func stand(_ row: Int, in size: CGSize) -> some View {
        let side = min(size.height, size.width) * 0.78
        return Group {
            switch row % 3 {
            case 0: Circle().frame(width: side, height: side)
            case 1: RoundedRectangle(cornerRadius: side * 0.22, style: .continuous).frame(width: side, height: side)
            default: Capsule().frame(width: min(size.width, side * 1.7), height: side * 0.62)
            }
        }
        .foregroundStyle(.white.opacity(0.2))
        .frame(width: size.width, height: size.height)
    }

    @ViewBuilder
    private func artwork(_ url: String?, thumbhash: String?, size: CGSize) -> some View {
        if let url, !url.isEmpty {
            AsyncImageView(url: url, thumbhash: thumbhash, targetSize: CGSize(width: size.width * shape.scale * 2, height: size.height * shape.scale * 2),
                           contentMode: .fill)
                .frame(width: size.width, height: size.height)
                .clipped()
        } else {
            Color.white.opacity(0.08).frame(width: size.width, height: size.height)
        }
    }

    /// The preview as if the channel were playing: the title's own backdrop,
    /// never an episode's still. A playlist's channel has no artwork, so its
    /// preview stays plain. Nothing plays here.
    @ViewBuilder
    private func playing(_ lead: SectionItem?, size: CGSize) -> some View {
        if let lead, let backdrop = SettingsLiveSketch.backdrop(of: lead) {
            artwork(backdrop.url, thumbhash: backdrop.thumbhash, size: size)
        } else {
            Color.black.frame(width: size.width, height: size.height)
        }
    }

    private func clock(_ now: Date, size: CGFloat) -> some View {
        Text(verbatim: LiveGuideText.time(now)).font(.system(size: size, weight: .bold)).lineLimit(1).fixedSize()
    }

    /// The whole hours after now, and how far along the evening each is.
    private func hours(after now: Date, count: Int) -> [(minutes: Double, date: Date)] {
        let calendar = Calendar.current
        guard let first = calendar.nextDate(after: now, matching: DateComponents(minute: 0), matchingPolicy: .nextTime) else { return [] }
        return (0..<count).map { step in
            let date = first.addingTimeInterval(Double(step) * 3600)
            return (date.timeIntervalSince(now) / 60, date)
        }
    }

    /// Apple TV's tab bar as it rests over Live.
    private var notch: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass")
            Image(systemName: AppTab.live.icon)
                .foregroundStyle(Self.ink)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(.white.opacity(0.14), in: Capsule())
            Circle().fill(Color(red: 91 / 255, green: 91 / 255, blue: 96 / 255)).frame(width: 13, height: 13)
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(Self.ink.opacity(0.75))
        .padding(.top, 4)
        .padding(.horizontal, 12)
        .padding(.bottom, 5)
        .background(Color(red: 24 / 255, green: 24 / 255, blue: 26 / 255).opacity(0.8),
                    in: UnevenRoundedRectangle(bottomLeadingRadius: 12, bottomTrailingRadius: 12))
    }

    // MARK: Apple TV, iPad and the open iPhone Duo

    /// Where the wide page's parts go, at the page's own sizes.
    private struct WidePlan {
        var poster: CGRect
        var words: CGRect
        var preview: CGRect
        var previewRadius: CGFloat
        var guide: CGPoint
        var metrics: LivePlaylistGuideMetrics
        var panel: CGRect
        var panelRadius: CGFloat
        var panelRow: CGFloat
        var panelType: CGFloat
        var panelSymbol: CGFloat
        var sortHeight: CGFloat
        var sortType: CGFloat
        var isTelevision: Bool

        init(_ shape: Shape) {
            let page = shape.page
            isTelevision = shape.isTelevision
            if shape.isTelevision {
                poster = CGRect(x: 90, y: 80, width: 270, height: 405)
                words = CGRect(x: 410, y: 80, width: 660, height: 405)
                preview = CGRect(x: 1110, y: 80, width: 720, height: 405)
                previewRadius = 21.75
                guide = CGPoint(x: 60, y: 498)
                metrics = .television
                panel = CGRect(x: 40, y: 40, width: 480, height: 1000)
                panelRadius = 44
                panelRow = 68
                panelType = 28
                panelSymbol = 30
                sortHeight = 56
                sortType = 25
            } else {
                let isCompact = page.width < 1000
                let top: CGFloat = isCompact ? 40 : 46
                let previewWidth = (page.width * (isCompact ? 0.41 : 0.36)).rounded()
                let previewHeight = (previewWidth * 9 / 16).rounded()
                preview = CGRect(x: page.width - 32 - previewWidth, y: top, width: previewWidth, height: previewHeight)
                poster = CGRect(x: 32, y: top, width: (previewHeight * 2 / 3).rounded(), height: previewHeight)
                let gap: CGFloat = isCompact ? 22 : 32
                words = CGRect(x: poster.maxX + gap, y: top, width: max(0, preview.minX - gap - poster.maxX - gap), height: previewHeight)
                previewRadius = 18
                guide = CGPoint(x: 8, y: preview.maxY + 12)
                metrics = isCompact ? .duo(width: page.width) : .pad(width: page.width)
                panel = CGRect(x: 8, y: 8, width: isCompact ? 300 : 320, height: page.height - 16)
                panelRadius = 30
                panelRow = 44
                panelType = 17
                panelSymbol = 20
                sortHeight = 34
                sortType = 15
            }
        }
    }

    private func widePage(_ sketch: SettingsLiveSketch) -> some View {
        let plan = WidePlan(shape)
        let places = plan.metrics
        let m = places.guide
        let isPlaylist = sketch.sidebar != nil
        let now = Date()
        let nowX = plan.guide.x + m.pinnedWidth
        let wordsX = plan.guide.x + places.wordsX
        let centre = { (row: Int) in plan.guide.y + m.rowTop(row) + m.lineY }
        return ZStack(alignment: .topLeading) {
            // The poster, the words and the preview.
            Group {
                if let lead = sketch.lead {
                    artwork(lead.posterUrl, thumbhash: lead.posterThumbhash, size: plan.poster.size)
                } else {
                    Color.white.opacity(0.06)
                }
            }
            .frame(width: plan.poster.width, height: plan.poster.height)
            .clipShape(RoundedRectangle(cornerRadius: plan.previewRadius * 0.6, style: .continuous))
            .offset(x: plan.poster.minX, y: plan.poster.minY)
            top(sketch, plan: plan)
                .frame(width: plan.words.width, height: plan.words.height, alignment: .leading)
                .offset(x: plan.words.minX, y: plan.words.minY)
            playing(sketch.lead, size: plan.preview.size)
                .clipShape(RoundedRectangle(cornerRadius: plan.previewRadius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: plan.previewRadius, style: .continuous)
                        .strokeBorder(.white.opacity(0.1), lineWidth: 1 / shape.scale)
                }
                .offset(x: plan.preview.minX, y: plan.preview.minY)

            // The clock, the hours and the now line.
            let header = plan.guide.y + m.headerHeight * 0.58
            clock(now, size: m.clockSize)
                .frame(height: 0)
                .offset(x: wordsX, y: header)
            ForEach(hours(after: now, count: 4), id: \.minutes) { hour in
                Text(verbatim: LiveGuideText.time(hour.date))
                    .font(.system(size: m.markSize, weight: .medium))
                    .opacity(0.55)
                    .fixedSize()
                    .frame(height: 0)
                    .offset(x: nowX + hour.minutes * m.pointsPerMinute, y: header)
            }
            Rectangle().fill(.white.opacity(0.3))
                .frame(width: m.spineWidth, height: m.rowTop(sketch.rows.count) - m.headerHeight + 8)
                .offset(x: nowX, y: plan.guide.y + m.headerHeight)

            // The first channel is the one playing, on its lighter shape. On
            // Apple TV it has focus too.
            if !isPlaylist {
                let box = places.playingFrame
                let shape = RoundedRectangle(cornerRadius: places.playingRadius, style: .continuous)
                shape.fill(.white.opacity(0.13))
                    .overlay { if plan.isTelevision { shape.strokeBorder(Self.ink, lineWidth: m.rimWidth) } }
                    .frame(width: box.width, height: box.height)
                    .offset(x: plan.guide.x + box.minX, y: centre(0) - m.lineY + box.minY)
            }
            ForEach(sketch.rows) { row in
                let top = centre(row.id) - m.lineY
                let isPlaying = !isPlaylist && row.id == 0
                evening(row, from: nowX, metrics: m, isTelevision: plan.isTelevision)
                    .frame(height: 0)
                    .offset(x: nowX, y: centre(row.id))
                if let frame = places.tileFrame {
                    tile(row, isPlaylist: isPlaylist, isPlaying: isPlaying, size: frame.size, room: places.logoRoom)
                        .offset(x: plan.guide.x + frame.minX, y: top + frame.minY)
                }
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: m.nameSize * 0.45) {
                        words(row.name, size: m.nameSize, weight: .medium, opacity: 0.6, bar: 150 + CGFloat(row.id % 3) * 40)
                        if isPlaying { bars(beside: m.nameSize) }
                    }
                    words(isPlaylist ? nil : row.title, size: m.titleSize, weight: .semibold, bar: 110 + CGFloat((row.id * 7) % 4) * 34)
                }
                .frame(width: places.wordsWidth, height: places.channelBox.height, alignment: .leading)
                .offset(x: wordsX, y: top + places.channelBox.minY)
            }
            if !isPlaylist, let frame = places.tileFrame {
                let top = centre(sketch.rows.count) - m.lineY
                addTile(size: frame.size)
                    .offset(x: plan.guide.x + frame.minX, y: top + frame.minY)
                Text("Add Channel")
                    .font(.system(size: m.titleSize, weight: .medium))
                    .opacity(0.6)
                    .frame(height: places.channelBox.height)
                    .offset(x: wordsX, y: top + places.channelBox.minY)
            }
            if let sidebar = sketch.sidebar {
                panel(sidebar, size: plan.panel.size, row: plan.panelRow, type: plan.panelType, symbol: plan.panelSymbol,
                      sortHeight: plan.sortHeight, sortType: plan.sortType, radius: plan.panelRadius, top: plan.isTelevision ? 30 : 22,
                      isTelevision: plan.isTelevision)
                    .offset(x: plan.panel.minX, y: plan.panel.minY)
            }
        }
    }

    /// The words on top: the channel, what's on, and lines for the rest.
    private func top(_ sketch: SettingsLiveSketch, plan: WidePlan) -> some View {
        let m = plan.metrics.guide
        let lead = sketch.lead
        return VStack(alignment: .leading, spacing: m.titleSize * 0.45) {
            // Under the sidebar there's only the shape of the words.
            words(sketch.sidebar == nil ? sketch.rows.first?.name : nil, size: m.nameSize, weight: .semibold, opacity: 0.6, bar: 150)
            if let lead {
                Text(verbatim: lead.seriesTitle ?? lead.title)
                    .font(.system(size: m.titleSize * 2.1, weight: .heavy))
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                let facts = [lead.year.map { String($0) }, lead.genres?.prefix(2).joined(separator: ", ")].compactMap { $0 }
                if !facts.isEmpty {
                    Text(verbatim: facts.joined(separator: " · ")).font(.system(size: m.titleSize, weight: .semibold)).lineLimit(1)
                }
            } else {
                bar(plan.words.width * 0.6, m.titleSize * 1.5)
                bar(plan.words.width * 0.5, m.titleSize * 0.5)
            }
            bar(plan.words.width * 0.42, m.smallSize * 0.5)
            VStack(alignment: .leading, spacing: m.smallSize * 0.6) {
                bar(plan.words.width * 0.82, m.smallSize * 0.5)
                bar(plan.words.width * 0.76, m.smallSize * 0.5)
                bar(plan.words.width * 0.5, m.smallSize * 0.5)
            }
            .opacity(0.7)
        }
    }

    /// One channel's evening, from the now line: the bright wait, then each
    /// later title on its dimmer line.
    private func evening(_ row: SettingsLiveSketch.Row, from nowX: CGFloat, metrics m: LiveGuideMetrics, isTelevision: Bool) -> some View {
        let reach = shape.page.width - nowX
        let first = CGFloat(row.later.first?.minutes ?? 600) * m.pointsPerMinute
        return ZStack(alignment: .leading) {
            Rectangle().fill(.white.opacity(0.17)).frame(width: reach, height: m.lineThickness)
            Rectangle().fill(.white.opacity(0.85)).frame(width: max(0, min(first, reach) - m.gap), height: m.waitThickness)
            ForEach(Array(row.later.enumerated()), id: \.offset) { place, later in
                // A title has until the next one starts, and is cut short there.
                let end = place + 1 < row.later.count ? row.later[place + 1].minutes : later.minutes + 240
                VStack(alignment: .leading, spacing: 0) {
                    if isTelevision {
                        Text(verbatim: LiveGuideText.time(Date().addingTimeInterval(later.minutes * 60)))
                            .font(.system(size: m.smallSize)).opacity(0.6)
                    }
                    words(later.title, size: isTelevision ? m.titleSize - 2 : m.titleSize - 3, weight: .medium, opacity: 0.85, bar: 130)
                }
                .lineLimit(1)
                .frame(maxWidth: max(0, CGFloat(end - later.minutes) * m.pointsPerMinute - m.gap * 2), alignment: .leading)
                .fixedSize()
                .padding(.trailing, m.gap)
                .background(.black)
                .offset(x: CGFloat(later.minutes) * m.pointsPerMinute)
            }
        }
        .frame(width: reach, alignment: .leading)
        .clipped()
    }

    // MARK: The sidebar

    /// Live's sidebar, open on the playlist: Sort, Vivid's own channels,
    /// Favourites, then the playlist and its categories as it names them.
    private func panel(_ sidebar: SettingsLiveSketch.Sidebar, size: CGSize, row: CGFloat, type: CGFloat, symbol: CGFloat, sortHeight: CGFloat,
                       sortType: CGFloat, radius: CGFloat, top: CGFloat, isTelevision: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let inset = row * 0.25
        func entry(_ icon: String?, _ name: String?, isCurrent: Bool = false, width: CGFloat = 0.5) -> some View {
            HStack(spacing: row * 0.2) {
                if let icon {
                    Image(systemName: icon).font(.system(size: symbol * 0.8, weight: .medium)).frame(width: symbol * 1.2)
                }
                if let name {
                    Text(verbatim: name).font(.system(size: type, weight: isTelevision ? .medium : .regular)).lineLimit(1)
                } else {
                    Capsule().fill(isCurrent && isTelevision ? Color.black.opacity(0.3) : Self.barFill).frame(width: row * 5.6 * width, height: type * 0.5)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, inset)
            .frame(height: row)
            .foregroundStyle(isCurrent && isTelevision ? Color.black : Self.ink)
            .background {
                if isCurrent {
                    RoundedRectangle(cornerRadius: row * 0.3, style: .continuous)
                        .fill(isTelevision ? Color(red: 236 / 255, green: 236 / 255, blue: 236 / 255) : Color.white.opacity(0.13))
                }
            }
        }
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: sortType * 0.4) {
                Image(systemName: "arrow.up.arrow.down").font(.system(size: sortType * 0.8, weight: .semibold))
                Text("Sort").font(.system(size: sortType, weight: .semibold))
                Text(verbatim: sidebar.sort.title).font(.system(size: sortType)).opacity(0.6)
            }
            .lineLimit(1)
            .padding(.horizontal, sortHeight * 0.4)
            .frame(height: sortHeight)
            .background(.white.opacity(0.08), in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.09), lineWidth: 1))
            .padding(.leading, inset * 0.5)
            .padding(.bottom, row * 0.25)
            entry(AppTab.live.icon, String(localized: "My Channels"))
            entry("heart", String(localized: "Favourites"))
            entry("tv", sidebar.playlist, isCurrent: true, width: 0.5)
                .padding(.top, row * 0.24)
            ForEach(Array(sidebar.categories.enumerated()), id: \.offset) { index, name in
                entry(nil, name, width: 0.45 + CGFloat((index * 5) % 4) * 0.13)
            }
        }
        .padding(.horizontal, inset)
        .padding(.top, top)
        // The list runs off the panel's end, as a long one does.
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .mask(LinearGradient(stops: [.init(color: .black, location: 0.9), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
        .background {
            shape.fill(.ultraThinMaterial)
            shape.fill(Color(white: 0.1).opacity(0.55))
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.14), lineWidth: 1 / self.shape.scale))
        .shadow(color: .black.opacity(0.55), radius: 70, y: 24)
    }

    // MARK: iPhone

    private func phonePage(_ sketch: SettingsLiveSketch) -> some View {
        let page = shape.page
        let now = Date()
        let isPlaylist = sketch.sidebar != nil
        let preview = CGRect(x: 0, y: 59, width: page.width, height: (page.width * 9 / 16).rounded())
        let rowsTop = preview.maxY + 68
        let rowHeight: CGFloat = 78
        let tileSize = CGSize(width: 88, height: 62)
        let textStart: CGFloat = 18 + tileSize.width + 14
        return ZStack(alignment: .topLeading) {
            // The preview, edge to edge as it plays there.
            playing(sketch.lead, size: preview.size)
                .overlay {
                    VStack(spacing: 0) {
                        Rectangle().fill(.white.opacity(0.12)).frame(height: 1)
                        Spacer(minLength: 0)
                        Rectangle().fill(.white.opacity(0.12)).frame(height: 1)
                    }
                }
                .offset(y: preview.minY)
            timeBar(after: now)
                .frame(width: page.width - 32, height: 42, alignment: .leading)
                .background(.white.opacity(0.09))
                .clipShape(Capsule())
                .offset(x: 16, y: preview.maxY + 12)
            if !isPlaylist {
                RoundedRectangle(cornerRadius: 20, style: .continuous).fill(.white.opacity(0.13))
                    .frame(width: page.width - 20, height: rowHeight)
                    .offset(x: 10, y: rowsTop)
            }
            ForEach(sketch.rows) { row in
                let top = rowsTop + CGFloat(row.id) * rowHeight
                let isPlaying = !isPlaylist && row.id == 0
                tile(row, isPlaylist: isPlaylist, isPlaying: isPlaying, size: tileSize, room: CGSize(width: 62, height: 44))
                    .offset(x: 18, y: top + 8)
                VStack(alignment: .leading, spacing: 2.5) {
                    HStack(spacing: 6) {
                        words(row.name, size: 12.5, weight: .medium, opacity: 0.55, bar: 80 + CGFloat(row.id % 3) * 22)
                        if isPlaying { bars(beside: 12.5) }
                    }
                    words(isPlaylist ? nil : row.title, size: 16.5, weight: .semibold, bar: 130 + CGFloat((row.id * 5) % 3) * 28)
                    HStack(spacing: 7) {
                        if let next = row.later.first {
                            Text(verbatim: LiveGuideText.time(now.addingTimeInterval(next.minutes * 60)))
                                .font(.system(size: 13.5, weight: .semibold)).opacity(0.42).fixedSize()
                            words(next.title, size: 13.5, weight: .medium, opacity: 0.62, bar: 96 + CGFloat((row.id * 3) % 4) * 18)
                        }
                    }
                }
                .frame(width: page.width - 20 - textStart, height: rowHeight, alignment: .leading)
                .offset(x: textStart, y: top)
            }
            if !isPlaylist {
                let top = rowsTop + CGFloat(sketch.rows.count) * rowHeight
                addTile(size: tileSize).offset(x: 18, y: top + 8)
                Text("Add Channel")
                    .font(.system(size: 16.5, weight: .medium))
                    .opacity(0.6)
                    .frame(height: rowHeight)
                    .offset(x: textStart, y: top)
            }
            tabBar
                .offset(x: page.width - 20 - 108, y: page.height - 23 - 50)
            if let sidebar = sketch.sidebar {
                panel(sidebar, size: CGSize(width: 312, height: page.height - 12), row: 44, type: 17, symbol: 20, sortHeight: 34,
                      sortType: 15, radius: 49, top: 64, isTelevision: false)
                    .offset(x: 6, y: 6)
            }
        }
    }

    /// Now, then the half hours after it.
    private func timeBar(after now: Date) -> some View {
        let half: TimeInterval = 1800
        let first = (now.timeIntervalSinceReferenceDate / half).rounded(.down) * half + half
        return HStack(spacing: 2) {
            Text("Now", comment: "Brings the Live guide's clock back to the time it is")
                .foregroundStyle(.black)
                .padding(.horizontal, 15)
                .frame(height: 34)
                .background(Self.ink, in: Capsule())
            ForEach(0..<6, id: \.self) { step in
                Text(verbatim: LiveGuideText.bareTime(Date(timeIntervalSinceReferenceDate: first + Double(step) * half)))
                    .opacity(0.62)
                    .padding(.horizontal, 15)
            }
        }
        .font(.system(size: 15, weight: .semibold))
        .monospacedDigit()
        .fixedSize()
        .padding(.leading, 4)
    }

    /// The app's tab bar at rest on Live: Search, and Live chosen.
    private var tabBar: some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
            Rectangle().fill(.white.opacity(0.2)).frame(width: 1, height: 24)
            Image(systemName: AppTab.live.icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.black)
                .frame(width: 35, height: 35)
                .background(.white, in: Circle())
                .frame(width: 44, height: 44)
        }
        .padding(.horizontal, 7)
        .frame(height: 50)
        .background(Color(red: 30 / 255, green: 30 / 255, blue: 32 / 255).opacity(0.74), in: Capsule())
        .shadow(color: .black.opacity(0.3), radius: 9, y: 4)
    }
}
