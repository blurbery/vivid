import SwiftUI

#if os(iOS)

#endif

/// The colours the approved Settings design uses.
enum SettingsStagePalette {
    static let ink = Color(red: 237 / 255, green: 237 / 255, blue: 237 / 255)
    static let secondary = ink.opacity(0.6)
    static let chevron = ink.opacity(0.5)
    static let panel = Color(red: 30 / 255, green: 30 / 255, blue: 32 / 255).opacity(0.82)
}

/// What the Settings miniature of Home draws: this profile's own Spotlight
/// slides, Home rows, captions and tab bar, read from what Home has already
/// saved. When nothing is saved, it joins Home's own request for its rows.
@MainActor
@Observable
final class SettingsMiniatureModel {
    /// One model for every stage in Settings, so the picture under the
    /// iPad sidebar and the one beside it always show the same slide.
    static let shared = SettingsMiniatureModel()

    private var clock: Task<Void, Never>?
    /// How many stages on screen use the slides. The clock runs only while
    /// at least one does, so it stops when Settings closes.
    private var owners = 0

    /// Loads what Home has saved and moves the Spotlight on every six
    /// seconds, as Home does. With Reduce Motion it stays on one slide.
    /// Each `start()` is matched by a `release()` when its stage goes.
    func start() {
        owners += 1
        load()
        refillIfEmpty()
        guard clock == nil, !UIAccessibility.isReduceMotionEnabled else { return }
        clock = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(6))
                guard !Task.isCancelled, let self else { return }
                withAnimation(.easeOut(duration: 0.9)) { self.advance() }
            }
        }
    }

    func release() {
        owners = max(0, owners - 1)
        if owners == 0 { stop() }
    }

    func stop() {
        clock?.cancel()
        clock = nil
    }

    /// Fetching Home's rows for an empty preview, at most one at a time.
    @ObservationIgnored private var refill: Task<Void, Never>?

    /// Home's rows in memory go whenever the profile or server changes or a
    /// watched change drops them, and come back only when Home loads again,
    /// which can be after Settings opens. This joins Home's own request, so
    /// the preview doesn't stay empty until Home next loads. It runs to the
    /// end even if the stage that started it goes, so the next stage (a
    /// film frame opened meanwhile, say) gets the rows. Home's snapshot on
    /// disk is left alone: filling from it would also restore title details
    /// other screens dropped on purpose.
    func refillIfEmpty() {
        guard saved.isEmpty, refill == nil else { return }
        refill = Task { [weak self] in
            // A watched change or profile switch can cut Home's request off
            // mid-way; ask once more, for whichever profile is current then.
            for _ in 0..<2 {
                do {
                    _ = try await StartupContentPrefetcher.fetchHomeSections()
                    break
                } catch is CancellationError {
                    continue
                } catch {
                    break
                }
            }
            guard let self else { return }
            refill = nil
            load()
        }
    }

    /// Home's saved rows, less any Home Cache cleared while they were shown.
    var sections: [ResolvedSection] { saved.filter { !cleared.contains($0.id) } }
    private var saved: [ResolvedSection] = []
    /// Home Cache entries cleared since `saved` was read. They stay out of
    /// the preview until Home saves rows again.
    private var cleared: Set<String> = []
    private var clearedFrom: [ResolvedSection]?
    /// Which Spotlight slide is on show. Moves on every six seconds.
    private(set) var slideIndex = 0

    func load() {
        // The cache is cleared when the profile or server changes, so a miss
        // means this profile has no saved Home yet: show nothing rather than
        // the previous profile's rows.
        let fresh = ResponseCache.shared.get(CacheKey.homeSections, as: SectionsResponse.self)?.sections ?? []
        if fresh != clearedFrom {
            cleared = []
            clearedFrom = nil
        }
        saved = fresh
    }

    /// Home Cache cleared one entry: the Spotlight or one row. The preview
    /// drops it at once rather than showing what was just cleared.
    func forgetCached(_ id: String) {
        if clearedFrom == nil { clearedFrom = saved }
        cleared.insert(id)
    }

    /// The Spotlight's slides, or none when the Spotlight is hidden.
    var slides: [TVHomeSpotlightSlide] {
        guard !cleared.contains(TVHomeMetadataCache.spotlightID) else { return [] }
        return TVHomeSpotlightPreferences.shared.slides(from: sections.filter { !$0.items.isEmpty })
    }

    var slide: TVHomeSpotlightSlide? {
        let slides = slides
        return slides.isEmpty ? nil : slides[slideIndex % slides.count]
    }

    /// Home's rows in Home's order, without the ones that have nothing in them.
    var rows: [ResolvedSection] {
        HomeSectionPreferences.shared.feedSections(sections).filter { !$0.items.isEmpty }
    }

    /// The studio and network names pinned under the Spotlight.
    var brands: [String] {
        let store = StudiosNetworksStore.shared
        guard store.showsRow else { return [] }
        return store.picks.compactMap { store.brand($0)?.name }
    }

    func advance() {
        let count = slides.count
        guard count > 1 else { return }
        slideIndex = (slideIndex + 1) % count
    }
}

#if os(iOS)
/// A rows-only Home preview. Section IDs survive renames and duplicate titles.
enum SettingsHomeRowTarget {
    case first, studios, continueWatching, collections
    case section(String)
}

/// A miniature iPhone running Vivid's Home, drawn at 200 by 432 points and
/// scaled by whoever places it.
struct SettingsHomeMiniature: View {
    /// Which device the miniature is, with the approved design's sizes.
    struct Kind: Equatable {
        let size: CGSize
        /// The width of the iPhone Duo's side strip, or 0.
        let strip: CGFloat
        let radius: CGFloat
        let spotlightHeight: CGFloat
        let titleSize: CGFloat
        /// The real screen's width, for the tab bar's scale.
        let screenWidth: CGFloat
        let hasIsland: Bool

        static let phone = Kind(size: CGSize(width: 200, height: 432), strip: 0, radius: 26, spotlightHeight: 216,
                                titleSize: 13, screenWidth: 393, hasIsland: true)
        static let pad = Kind(size: CGSize(width: 480, height: 360), strip: 0, radius: 14, spotlightHeight: 196,
                              titleSize: 18, screenWidth: 1366, hasIsland: false)
        static let duoCover = Kind(size: CGSize(width: 233, height: 339), strip: 42, radius: 18, spotlightHeight: 160,
                                   titleSize: 12, screenWidth: 466, hasIsland: false)
        static let duoInner = Kind(size: CGSize(width: 334, height: 475), strip: 0, radius: 16, spotlightHeight: 236,
                                   titleSize: 17, screenWidth: 669, hasIsland: false)
        static let duoLandscape = Kind(size: CGSize(width: 475, height: 334), strip: 42, radius: 16, spotlightHeight: 160,
                                       titleSize: 16, screenWidth: 951, hasIsland: false)

        /// The device with its bezel.
        var deviceSize: CGSize { CGSize(width: size.width + 8, height: size.height + 8) }
    }

    let model: SettingsMiniatureModel
    var kind: Kind = .phone
    /// The Duo's strip on the leading side.
    var stripLeads = false
    /// The destinations of the open tab bar, in order, or nil to draw the
    /// bar at rest with only Search and the selected tab.
    var openTabs: [MainTabDestination]?
    var rowsAt: SettingsHomeRowTarget?

    private var size: CGSize { kind.size }
    private var spotlightHeight: CGFloat { kind.spotlightHeight }
    private var contentWidth: CGFloat { kind.size.width - kind.strip }
    private var tabScale: CGFloat { kind.size.width / kind.screenWidth }
    private static let poster: CGFloat = 52

    @State private var cards = TVHomeCardPreferences.shared
    @AppStorage private var swapsUtilities: Bool

    init(model: SettingsMiniatureModel, kind: Kind = .phone, stripLeads: Bool = false,
         openTabs: [MainTabDestination]? = nil, rowsAt: SettingsHomeRowTarget? = nil) {
        self.model = model
        self.kind = kind
        self.stripLeads = stripLeads
        self.openTabs = openTabs
        self.rowsAt = rowsAt
        _swapsUtilities = AppStorage(wrappedValue: false, MobileProfilePreferenceKeys.key("vivid.mobile.swapMenuUtilities"))
    }

    var body: some View {
        let slide = rowsAt == nil ? model.slide : nil
        // Overlays, so rows longer than the screen run off its bottom edge
        // and never move what is above them.
        Color.black
            .frame(width: size.width, height: size.height)
            .overlay(alignment: .top) {
                if let slide {
                    spotlight(slide)
                        .id(slide.id)
                        .transition(.opacity)
                }
            }
            .overlay(alignment: .topLeading) {
                rows
                    .fixedSize()
                    .padding(.leading, 9)
                    .padding(.top, slide == nil ? (kind.hasIsland ? 36 : 18) : spotlightHeight + 8)
            }
            .overlay(alignment: kind.strip > 0 && stripLeads ? .bottomLeading : .bottomTrailing) {
                if kind.strip > 0 {
                    // Beside the Duo's strip the tab bar stands in it.
                    tabBar(vertical: true)
                        .scaleEffect(tabScale, anchor: stripLeads ? .bottomLeading : .bottomTrailing)
                        .padding(.horizontal, (kind.strip - 50 * tabScale) / 2)
                        .padding(.bottom, 20 * tabScale)
                } else {
                    tabBar(vertical: false)
                        .scaleEffect(tabScale, anchor: .bottomTrailing)
                        .padding(.trailing, 20 * tabScale)
                        .padding(.bottom, 23 * tabScale)
                }
            }
            .overlay(alignment: kind.strip > 0 ? (stripLeads ? .topLeading : .topTrailing) : .top) {
                if kind.hasIsland {
                    Capsule().fill(.black)
                        .frame(width: 44, height: 13)
                        .padding(.top, 6)
                } else if kind.strip > 0 {
                    Circle().fill(Color(white: 0.16))
                        .frame(width: 7, height: 7)
                        .padding(.horizontal, (kind.strip - 7) / 2)
                        .padding(.top, 9)
                }
            }
        .clipShape(RoundedRectangle(cornerRadius: kind.radius, style: .continuous))
        .foregroundStyle(Color(red: 237 / 255, green: 237 / 255, blue: 237 / 255))
        .environment(\.colorScheme, .dark)
        .accessibilityHidden(true)
    }

    // MARK: Spotlight

    private func spotlight(_ slide: TVHomeSpotlightSlide) -> some View {
        let item = slide.item
        return ZStack(alignment: .bottom) {
            artwork(item.backdropUrl ?? item.seriesBackdropUrl ?? item.posterUrl,
                    thumbhash: item.backdropThumbhash ?? item.posterThumbhash,
                    size: CGSize(width: size.width, height: spotlightHeight))
            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.92)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: spotlightHeight * 0.62)
            VStack(spacing: 0) {
                Text(verbatim: item.seriesTitle ?? item.title)
                    .font(.system(size: kind.titleSize, weight: .heavy))
                    .tracking(kind.titleSize * 0.14)
                    .textCase(.uppercase)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                    .padding(.horizontal, 12)
                HStack(spacing: 3) {
                    if let year = item.year { pill(String(year)) }
                    if let genre = item.genres?.first { pill(genre) }
                }
                .padding(.top, 5)
                .padding(.bottom, 6)
                SettingsMiniaturePageDots(count: model.slides.count, index: model.slideIndex)
            }
            .padding(.bottom, 6)
            // The slide and its shade fill the Duo. Only the words and
            // dots sit beside the strip, on whichever side it occupies.
            .frame(width: contentWidth)
            .clipped()
            .frame(width: size.width, alignment: stripLeads ? .trailing : .leading)
        }
        .frame(width: size.width, height: spotlightHeight)
        .clipped()
    }

    private func pill(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: 5.76, weight: .medium))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(.white.opacity(0.14), in: Capsule())
    }

    // MARK: Rows

    /// Let the rail continue behind the Duo controls. Constrain only the
    /// labels on cards that cross the strip, leaving the artwork in place.
    private func labelInsets(at index: Int, wide: Bool = false) -> EdgeInsets {
        guard kind.strip > 0 else { return EdgeInsets() }
        let width = Self.poster * (wide ? 1.7 : 1)
        let x = 9 + CGFloat(index) * (width + Self.poster * 0.12)
        let leading = stripLeads ? max(0, kind.strip - x) : 0
        let trailing = stripLeads ? 0 : min(width, max(0, x + width - contentWidth))
        return EdgeInsets(top: 0, leading: leading, bottom: 0, trailing: trailing)
    }

    private var rows: some View {
        let brands = model.brands
        let sections = model.rows
        let store = HomeCollectionsStore.shared
        let collections = rowsAt != nil && store.isEnabled ? store.rowCollections : []
        // Keep one preceding row for context, counting Studios as the
        // first row when present. A hidden or empty target starts at the top.
        let target: Int?
        switch rowsAt {
        case .section(let id): target = sections.firstIndex { $0.id == id }
        case .continueWatching: target = sections.firstIndex(where: \.isContinueWatchingSection)
        case .collections: target = collections.isEmpty ? nil : sections.count
        case .first, .studios, nil: target = nil
        }
        let start = max(0, (target ?? 0) - 1)
        let showsBrands = !brands.isEmpty && (target ?? 0) == 0
        let limit = rowsAt != nil && showsBrands ? 6 : 7
        let posterCount = kind == .duoLandscape ? 9 : 7
        let wideCount = kind == .duoLandscape ? 6 : 4
        return VStack(alignment: .leading, spacing: 10) {
            if showsBrands {
                row(String(localized: "Studios & Networks")) {
                    ForEach(Array(brands.prefix(posterCount).enumerated()), id: \.element) { index, name in
                        Text(verbatim: name)
                            .font(.system(size: 6.88, weight: .bold))
                            .tracking(0.4)
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                            .foregroundStyle(.white.opacity(0.8))
                            .padding(.horizontal, 3)
                            .padding(labelInsets(at: index))
                            .frame(width: Self.poster, height: Self.poster * 0.5)
                            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: Self.poster * 0.12))
                            .overlay(RoundedRectangle(cornerRadius: Self.poster * 0.12).strokeBorder(.white.opacity(0.07), lineWidth: 1))
                    }
                }
            }
            ForEach(sections.dropFirst(start).prefix(limit)) { section in
                row(section.title) {
                    let wide = section.isContinueWatchingSection || section.sectionType == "next_up"
                    let items = section.items.prefix(section.isContinueWatchingSection || (wide && kind.strip > 0) ? wideCount : posterCount)
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        if wide {
                            wideCard(item, at: index, showsProgress: section.isContinueWatchingSection)
                        } else {
                            posterCard(item, at: index)
                        }
                    }
                }
            }
            if !collections.isEmpty, sections.count - start < limit {
                row(String(localized: "Collections")) {
                    ForEach(Array(collections.prefix(wideCount).enumerated()), id: \.element.id) { index, item in
                        let collection = item.collection
                        artwork(collection.posterUrl, thumbhash: collection.posterThumbhash,
                                size: CGSize(width: Self.poster * 1.7, height: Self.poster * 0.96))
                            .overlay(Color.black.opacity(0.45))
                            .overlay {
                                Text(verbatim: collection.name)
                                    .font(.system(size: 8, weight: .bold))
                                    .tracking(0.16)
                                    .multilineTextAlignment(.center)
                                    .lineLimit(2)
                                    .padding(labelInsets(at: index, wide: true))
                            }
                            .clipShape(RoundedRectangle(cornerRadius: Self.poster * 0.1))
                    }
                }
            }
        }
    }

    private func row(_ title: String, @ViewBuilder cards: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: title)
                .font(.system(size: 8.48, weight: .bold))
                .opacity(0.92)
                .lineLimit(1)
                .frame(width: kind.strip > 0 ? contentWidth - 9 : nil, alignment: .leading)
                .padding(.leading, stripLeads ? kind.strip : 0)
            HStack(alignment: .top, spacing: Self.poster * 0.12) { cards() }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func wideCard(_ item: SectionItem, at index: Int, showsProgress: Bool) -> some View {
        let size = CGSize(width: Self.poster * 1.7, height: Self.poster * 0.96)
        return VStack(alignment: .leading, spacing: 3) {
            artwork(item.backdropUrl ?? item.seriesBackdropUrl ?? item.posterUrl,
                    thumbhash: item.backdropThumbhash ?? item.posterThumbhash, size: size)
                .overlay(alignment: .bottomLeading) {
                    if showsProgress, let position = item.positionSeconds, let duration = item.durationSeconds, duration > 0 {
                        ZStack(alignment: .leading) {
                            Rectangle().fill(.white.opacity(0.3))
                            Rectangle().fill(.white).frame(width: size.width * min(1, max(0, position / duration)))
                        }
                        .frame(height: 2)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: Self.poster * 0.1))
            Text(verbatim: item.seriesTitle ?? item.title)
                .font(.system(size: 6.72, weight: .semibold))
                .lineLimit(1)
                .padding(labelInsets(at: index, wide: true))
        }
        .frame(width: size.width, alignment: .leading)
    }

    private func posterCard(_ item: SectionItem, at index: Int) -> some View {
        let size = CGSize(width: Self.poster, height: Self.poster * 1.5)
        let caption = cards.presentation.caption
        return VStack(alignment: .leading, spacing: 0) {
            artwork(item.posterUrl, thumbhash: item.posterThumbhash, size: size)
                .clipShape(RoundedRectangle(cornerRadius: Self.poster * 0.1))
            if caption != .artwork {
                Text(verbatim: item.title)
                    .font(.system(size: 6.72, weight: .semibold))
                    .lineLimit(1)
                    .padding(.top, 3)
                    .padding(labelInsets(at: index))
                if caption == .titleMetadata, let year = item.year {
                    Text(verbatim: String(year))
                        .font(.system(size: 6.24))
                        .opacity(0.6)
                        .padding(labelInsets(at: index))
                }
            }
        }
        .frame(width: size.width, alignment: .leading)
    }

    @ViewBuilder
    private func artwork(_ url: String?, thumbhash: String?, size: CGSize) -> some View {
        if let url, !url.isEmpty {
            AsyncImageView(url: url, thumbhash: thumbhash, targetSize: size, contentMode: .fill)
                .frame(width: size.width, height: size.height)
                .clipped()
        } else {
            Color.white.opacity(0.08).frame(width: size.width, height: size.height)
        }
    }

    // MARK: Tab bar

    /// The app's compact tab bar at rest, at its own sizes: Search, a
    /// divider and the selected tab, with the ends swapped when the profile
    /// has swapped them.
    @ViewBuilder
    private func profile(_ account: TVSavedAccount?) -> some View {
        if let account {
            SavedAccountAvatar(account: account, size: 32).frame(width: 44, height: 44)
        } else {
            Image(systemName: "person.crop.circle").font(.system(size: 19)).foregroundStyle(.white).frame(width: 44, height: 44)
        }
    }

    private func tabBar(vertical: Bool) -> some View {
        let search = Image(systemName: "magnifyingglass")
            .font(.system(size: 19, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 44, height: 44)
        let divider = Rectangle().fill(.white.opacity(0.2))
            .frame(width: vertical ? 24 : 1, height: vertical ? 1 : 24)
        let home = Image(systemName: "house.fill")
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(.black)
            .frame(width: 35, height: 35)
            .background(.white, in: Circle())
            .frame(width: 44, height: 44)
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 4))
        let account = TVSavedAccountStore.shared.activeAccount
        return layout {
            if let openTabs {
                // The miniature stays on Home even when Library comes first.
                if swapsUtilities { profile(account) } else { search }
                divider
                ForEach(openTabs) { tab in
                    if tab.id == .app(.home) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.black)
                            .frame(width: 35, height: 35)
                            .background(.white, in: Circle())
                            .frame(width: 44, height: 44)
                    } else {
                        Image(systemName: tab.icon)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.7))
                            .frame(width: 44, height: 44)
                    }
                }
                divider
                if swapsUtilities { search } else { profile(account) }
            } else if swapsUtilities {
                home
                divider
                search
            } else {
                search
                divider
                home
            }
        }
        .padding(.horizontal, vertical ? 0 : 7)
        .padding(.vertical, vertical ? 7 : 0)
        .frame(width: vertical ? 50 : nil, height: vertical ? nil : 50)
        .background(Color(red: 30 / 255, green: 30 / 255, blue: 32 / 255).opacity(0.74), in: Capsule())
        .shadow(color: .black.opacity(0.3), radius: 9, y: 4)
    }
}

/// The Spotlight's page dots: the current one is a short bar that fills
/// over the six seconds its slide shows.
private struct SettingsMiniaturePageDots: View {
    let count: Int
    let index: Int
    @State private var filled = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if count > 1 {
            HStack(spacing: 3) {
                ForEach(0..<count, id: \.self) { dot in
                    if dot == index % count {
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.3))
                            Capsule().fill(.white).frame(width: filled || reduceMotion ? 12 : 0)
                        }
                        .frame(width: 12, height: 3)
                        .clipShape(Capsule())
                    } else {
                        Capsule().fill(.white.opacity(0.4)).frame(width: 3, height: 3)
                    }
                }
            }
            .onAppear {
                filled = false
                withAnimation(.linear(duration: 6)) { filled = true }
            }
        }
    }
}

/// The miniature in its bezel, as the approved design draws a device.
struct SettingsMiniatureDevice: View {
    let model: SettingsMiniatureModel
    var kind: SettingsHomeMiniature.Kind = .phone
    var stripLeads = false
    var openTabs: [MainTabDestination]?
    var rowsAt: SettingsHomeRowTarget?
    /// Set to draw the device's Live page in place of Home.
    var live: SettingsLiveScene?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: kind.radius + 4, style: .continuous)
        Group {
            if let live {
                SettingsLiveMiniature(model: model, shape: .touch(size: kind.size, width: kind.screenWidth,
                                                                   isPhone: kind == .phone || kind == .duoCover, hasIsland: kind.hasIsland),
                                      scene: live)
                    .clipShape(RoundedRectangle(cornerRadius: kind.radius, style: .continuous))
            } else {
                SettingsHomeMiniature(model: model, kind: kind, stripLeads: stripLeads, openTabs: openTabs, rowsAt: rowsAt)
            }
        }
            .padding(4)
            .background(Color(red: 11 / 255, green: 11 / 255, blue: 12 / 255), in: shape)
            .overlay(shape.strokeBorder(Color(red: 44 / 255, green: 44 / 255, blue: 46 / 255), lineWidth: 1))
            .shadow(color: .black.opacity(0.75), radius: 22, y: 22)
    }
}

#endif

/// The artwork glow behind a stage: the Spotlight slide on show, blurred
/// and faded out towards the list.
struct SettingsStageGlow: View {
    let model: SettingsMiniatureModel

    var body: some View {
        if let item = model.slide?.item, let url = item.backdropUrl ?? item.seriesBackdropUrl ?? item.posterUrl, !url.isEmpty {
            AsyncImageView(url: url, thumbhash: item.backdropThumbhash ?? item.posterThumbhash,
                           targetSize: CGSize(width: 200, height: 216), contentMode: .fill)
                .id(item.contentId)
                .transition(.opacity)
                .padding(.horizontal, -70)
                .padding(.top, -70)
                .saturation(1.15)
                .blur(radius: 46)
                .opacity(0.42)
                .mask(LinearGradient(stops: [.init(color: .black, location: 0.3), .init(color: .clear, location: 0.96)],
                                     startPoint: .top, endPoint: .bottom))
        }
    }
}

#if os(iOS)
/// Extend the picture from the detail column to the physical edge. A
/// navigation stack can already have consumed the Duo's horizontal safe
/// area, so use the strip measured by the shell for the background alone.
struct SettingsStageBackground: ViewModifier {
    var ignoresSafeArea = true
    @Environment(\.duoSideStrip) private var strip

    func body(content: Content) -> some View {
        if let strip {
            content
                .padding(strip.edge == .leading ? .leading : .trailing, -strip.width)
                .ignoresSafeArea(edges: ignoresSafeArea ? .top : [])
        } else if ignoresSafeArea {
            content.ignoresSafeArea(edges: [.top, .horizontal])
        } else {
            content
        }
    }
}

/// The stage pinned at the top of a page that changes how Home looks: the
/// miniature on the Spotlight's colour. It shrinks point for point as the
/// list scrolls and stays in view beside the last row.
struct SettingsPageStage: ViewModifier {
    struct Metrics {
        let kind: SettingsHomeMiniature.Kind
        let maxHeight: CGFloat
        let minHeight: CGFloat
        /// Where the miniature's clip starts, from the top of the stage.
        let top: CGFloat

        var stripLeads = false

        static let phone = Metrics(kind: .phone, maxHeight: 334, minHeight: 224, top: 60)
        static let pad = Metrics(kind: .pad, maxHeight: 380, minHeight: 214, top: 30)
        static let duoInner = Metrics(kind: .duoInner, maxHeight: 344, minHeight: 224, top: 26)
        static func duoCover(stripLeads: Bool) -> Metrics {
            Metrics(kind: .duoCover, maxHeight: 240, minHeight: 164, top: 16, stripLeads: stripLeads)
        }

        /// The stage for this device and, on the iPhone Duo, this posture.
        @MainActor static func current(strip: PhoneDuo.SideStrip?) -> Metrics {
            if UIDevice.current.userInterfaceIdiom == .pad { return .pad }
            guard PhoneDuo.isDuo else { return .phone }
            if let strip {
                if strip.isInnerScreen {
                    return Metrics(kind: .duoLandscape, maxHeight: 262, minHeight: 164, top: 18, stripLeads: strip.edge != .trailing)
                }
                return .duoCover(stripLeads: strip.edge != .trailing)
            }
            return .duoInner
        }
    }

    /// How far the miniature is zoomed in, from its bottom edge.
    var zoom: CGFloat = 1
    /// The open tab bar's destinations, for Customise Tab Bar.
    var openTabs: [MainTabDestination]?
    var rowsAt: SettingsHomeRowTarget?
    /// Set to show the device's Live page, on black as Live always is.
    var live: SettingsLiveScene?

    private var model: SettingsMiniatureModel { .shared }
    @State private var scroll: CGFloat = 0
    @State private var safeTop: CGFloat = 0
    @Environment(\.settingsSidebarInset) private var sidebarInset
    @Environment(\.settingsContentInset) private var contentInset
    @Environment(\.duoSideStrip) private var duoSideStrip

    func body(content: Content) -> some View {
        let metrics = Metrics.current(strip: duoSideStrip)
        let collapseDistance = metrics.maxHeight - metrics.minHeight
        let height = max(metrics.minHeight, metrics.maxHeight - scroll)
        content
            // The first row starts 22 points under the stage at its tallest.
            .safeAreaPadding(.top, max(0, metrics.maxHeight + 22 - safeTop))
            .onScrollGeometryChange(for: CGFloat.self) {
                min(collapseDistance, max(0, $0.contentOffset.y + $0.contentInsets.top))
            } action: { _, offset in
                scroll = offset
            }
            .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: {
                safeTop = SettingsStageInset.settled(safeTop, reading: $0)
            }
            // The colour runs to every edge, under a sidebar too. The
            // miniature stays centred over the list.
            .overlay(alignment: .top) {
                Color.black
                    .frame(height: height)
                    .overlay(alignment: .top) {
                        if live == nil { SettingsStageGlow(model: model).frame(height: height) }
                    }
                    .clipped()
                    .overlay(alignment: .bottom) {
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                            .frame(height: 20)
                            .offset(y: 20)
                    }
                    .padding(.leading, -sidebarInset)
                    .modifier(SettingsStageBackground())
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .overlay(alignment: .top) {
                Color.clear
                    .frame(height: height - metrics.top)
                    .overlay(alignment: .bottom) {
                        SettingsMiniatureDevice(model: model, kind: metrics.kind, stripLeads: metrics.stripLeads,
                                                openTabs: openTabs, rowsAt: rowsAt, live: live)
                            .scaleEffect(zoom * (height - metrics.top - 18) / metrics.kind.deviceSize.height, anchor: .bottom)
                            .fixedSize()
                            .padding(.bottom, 18)
                    }
                    .clipped()
                    // Zoomed in, the miniature fades out towards the top.
                    .mask {
                        if zoom > 1 {
                            LinearGradient(stops: [.init(color: .clear, location: 0.04), .init(color: .black, location: 0.4)],
                                           startPoint: .top, endPoint: .bottom)
                        } else {
                            Color.black
                        }
                    }
                    .padding(.top, metrics.top)
                    .padding(.leading, contentInset)
                    .overlay(alignment: .bottom) {
                        LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                            .frame(height: 40)
                            .modifier(SettingsStageBackground(ignoresSafeArea: false))
                    }
                    .ignoresSafeArea(edges: .top)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .onAppear {
                model.start()
                if live == nil { SettingsStageHost.shared.show(.glow, height: height) }
            }
            .onChange(of: height) { _, new in SettingsStageHost.shared.height = new }
            .onDisappear {
                model.release()
                SettingsStageHost.shared.hide(.glow)
            }
    }
}

extension View {
    /// Pins the Home miniature above a settings list.
    func settingsHomeStage(zoom: CGFloat = 1, openTabs: [MainTabDestination]? = nil,
                           rowsAt: SettingsHomeRowTarget? = nil) -> some View {
        modifier(SettingsPageStage(zoom: zoom, openTabs: openTabs, rowsAt: rowsAt))
    }

    /// Pins the device's own Live page above a settings list, in the place
    /// Home's miniature has on Home's pages.
    func settingsLiveStage(_ scene: SettingsLiveScene) -> some View {
        modifier(SettingsPageStage(live: scene))
    }
}

/// Three of this profile's own posters at their real size, with the
/// caption style on show: Title & Year, Title Only or Artwork Only.
struct SettingsPosterPreview: View {
    @State private var model = SettingsMiniatureModel()
    @State private var cards = TVHomeCardPreferences.shared
    @State private var width: CGFloat = 0

    /// As many posters as fit across the panel at about their real size.
    private var count: Int { max(3, Int((width + 14) / 124)) }

    private var items: [SectionItem] {
        var seen = Set<String>()
        return Array(model.rows.filter { !$0.isContinueWatchingSection && $0.sectionType != "next_up" }
            .flatMap(\.items)
            .filter { ($0.posterUrl ?? "").isEmpty == false && seen.insert($0.contentId).inserted }
            .prefix(count))
    }

    var body: some View {
        let caption = cards.presentation.caption
        // As wide as the rows under it: each poster takes an equal share.
        HStack(alignment: .top, spacing: 14) {
            ForEach(items) { item in
                VStack(alignment: .leading, spacing: 0) {
                    Color.clear
                        .aspectRatio(2 / 3, contentMode: .fit)
                        .overlay {
                            AsyncImageView(url: item.posterUrl ?? "", thumbhash: item.posterThumbhash,
                                           targetSize: CGSize(width: 120, height: 180), contentMode: .fill)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    if caption != .artwork {
                        Text(verbatim: item.title)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(SettingsStagePalette.ink)
                            .lineLimit(1)
                            .padding(.top, 8)
                        if caption == .titleMetadata, let year = item.year {
                            Text(verbatim: String(year))
                                .font(.system(size: 12))
                                .foregroundStyle(SettingsStagePalette.secondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .animation(.easeInOut(duration: 0.2), value: caption)
        .accessibilityHidden(true)
        .onAppear {
            model.load()
            model.refillIfEmpty()
        }
    }
}

extension EnvironmentValues {
    /// How far the iPad sidebar covers the page's leading edge, so a
    /// stage's colour can run under it.
    @Entry var settingsSidebarInset: CGFloat = 0
    /// How much of a full-width page's leading edge a sidebar floats over,
    /// on the iPhone Duo's inner landscape. Rows and the stage's miniature
    /// keep clear of it; the stage's colour runs under it.
    @Entry var settingsContentInset: CGFloat = 0
}

#endif

/// What the film frame shows.
enum SettingsFilmContent: Equatable {
    /// The sample subtitle line in the style that would play, on a plain
    /// canvas, with a short note in the corner when there's something to
    /// say about it.
    case subtitles(SubtitleAppearance, note: String?)
    /// The chosen quality, what it means, and how much of the picture's
    /// detail it keeps: 1 for uncapped.
    case quality(label: String, detail: String?, share: Double, softness: Double)
    /// Voices, and music and effects, as the audio switches change them.
    case audio(boostPercent: Int?, dialogue: Bool, night: Bool)
    /// Theme music at its volume, or nil when it is off.
    case themeMusic(percent: Int?)
    /// The Next Up card arriving this many seconds before the end.
    case nextUp(seconds: Int, label: String, autoPlays: Bool)
    case skip(intro: Bool, credits: Bool, looksUp: Bool)
    case spoilers(scope: EpisodeSpoilerScope, hiding: EpisodeSpoilerContent, titles: Bool)

    /// Subtitles are judged on a plain canvas; everything else on a still.
    var usesStill: Bool {
        if case .subtitles = self { return false }
        return true
    }

    var isSpoilers: Bool {
        if case .spoilers = self { return true }
        return false
    }
}

/// The top safe area a stage takes off its page's padding.
enum SettingsStageInset {
    /// Keeps the last reading unless the new one is different enough to see.
    ///
    /// The padding is part of the layout the reading comes from, so rounding
    /// alone can bring it back a hair different: 78.33333333333333, then
    /// 78.33333333333327, then the first again. Each one written back laid
    /// the page out once more and never settled, which froze Vivid as
    /// Settings slid away for a tapped link.
    static func settled(_ last: CGFloat, reading: CGFloat) -> CGFloat {
        abs(reading - last) < 0.01 ? last : reading
    }
}

#if os(iOS)
/// The film frame pinned at the top of Playback and Subtitles: a still from
/// this profile's own library, full width like the top of a detail page.
struct SettingsFilmStage: ViewModifier {
    let content: SettingsFilmContent

    private var model: SettingsMiniatureModel { .shared }
    @State private var scroll: CGFloat = 0
    @State private var safeTop: CGFloat = 0
    @Environment(\.settingsSidebarInset) private var sidebarInset
    @Environment(\.settingsContentInset) private var contentInset

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    private var maxHeight: CGFloat { isPad ? 384 : 300 }
    private var minHeight: CGFloat { isPad ? 230 : 190 }
    /// The design's type scale for words over the frame.
    private var scale: CGFloat { isPad ? 1.5 : 1 }

    func body(content page: Content) -> some View {
        let collapseDistance = maxHeight - minHeight
        let height = max(minHeight, maxHeight - scroll)
        page
            .safeAreaPadding(.top, max(0, maxHeight + 22 - safeTop))
            .onScrollGeometryChange(for: CGFloat.self) {
                min(collapseDistance, max(0, $0.contentOffset.y + $0.contentInsets.top))
            } action: { _, offset in
                scroll = offset
            }
            .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: {
                safeTop = SettingsStageInset.settled(safeTop, reading: $0)
            }
            .overlay(alignment: .top) {
                Color.black
                    .frame(height: height)
                    .overlay { still.frame(height: height).clipped() }
                    .overlay(alignment: .bottom) {
                        LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 96)
                    }
                    .clipped()
                    .overlay(alignment: .bottom) {
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                            .frame(height: 20)
                            .offset(y: 20)
                    }
                    .padding(.leading, -sidebarInset)
                    .modifier(SettingsStageBackground())
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .overlay(alignment: .top) {
                words(height: height)
                    .padding(.leading, contentInset)
                    .frame(height: height)
                    .ignoresSafeArea(edges: .top)
                    .allowsHitTesting(false)
            }
            .onAppear {
                model.load()
                // Subtitles draws its own scene and never uses Home's rows.
                if content.usesStill { model.refillIfEmpty() }
                SettingsStageHost.shared.show(content.usesStill ? .still : .canvas, height: height)
            }
            .onChange(of: height) { _, new in SettingsStageHost.shared.height = new }
            .onDisappear { SettingsStageHost.shared.hide(content.usesStill ? .still : .canvas) }
    }

    @ViewBuilder
    private var still: some View {
        if content.usesStill {
            SettingsFilmStill(model: model).blur(radius: softness * scale)
        } else {
            SettingsFilmCanvas()
        }
    }

    private var softness: CGFloat {
        if case .quality(_, _, _, let softness) = content { return softness }
        return 0
    }

    @ViewBuilder
    private func words(height: CGFloat) -> some View {
        switch content {
        case .subtitles(let appearance, let note):
            Color.clear.frame(height: height)
                .overlay {
                    if let line = subtitleLine {
                        SubtitleAppearancePreview(appearance: appearance, height: height, overFilm: true, line: line)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if let note { chip(note).padding(.trailing, 15.4 * scale).padding(.bottom, 70.4 * scale) }
                }
        default:
            SettingsFilmReadout(content: content, scale: scale, model: model)
                .background {
                    if !content.isSpoilers {
                        LinearGradient(stops: [.init(color: .clear, location: 0.38), .init(color: .black.opacity(0.66), location: 1)],
                                       startPoint: .top, endPoint: .bottom)
                            .padding(.leading, -sidebarInset - contentInset)
                            .modifier(SettingsStageBackground(ignoresSafeArea: false))
                    }
                }
                .accessibilityHidden(true)
        }
    }

    /// Only the cue changes language. The note stays in Vivid's language.
    private var subtitleLine: String? {
        let settings = PlayerSettings.shared
        let preference: String?
        if settings.subtitleMatchesSystemAppearance {
            let system = settings.subtitleSystemSelectionPreferences
            preference = system.displayMode == .automatic
                ? system.deviceLanguages.first ?? system.preferredLanguages.first
                : system.preferredLanguages.first
        } else {
            guard settings.preferredSubtitleMode != SubtitleMode.off.rawValue else { return nil }
            preference = settings.preferredSubtitleLanguage
        }

        guard let preference, let language = VividAppLanguage.allCases.first(where: {
            $0 != .system && SubtitleAutoResolver.languagesMatch($0.rawValue, preference)
        }) else { return SubtitleAppearancePreview.sampleLine }

        // The source language need not have its own .lproj in the bundle.
        let key = "A little dialogue, a lot of story."
        guard language != .english else { return key }
        guard let url = Bundle.main.url(forResource: language.rawValue, withExtension: "lproj"),
              let bundle = Bundle(url: url) else { return SubtitleAppearancePreview.sampleLine }
        return bundle.localizedString(forKey: key, value: nil, table: nil)
    }

    private func chip(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: 11 * scale, weight: .semibold))
            .foregroundStyle(SettingsStagePalette.ink)
            .padding(.horizontal, 8.8 * scale)
            .padding(.vertical, 3.85 * scale)
            .background(Color(red: 28 / 255, green: 28 / 255, blue: 30 / 255).opacity(0.72), in: Capsule())
    }
}

#endif

/// The words and marks over the film still, for each Playback control.
struct SettingsFilmReadout: View {
    let content: SettingsFilmContent
    /// 1 on iPhone, 1.5 on iPad: every size below is the design's 10-point em.
    let scale: CGFloat
    let model: SettingsMiniatureModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var em: CGFloat { 10 * scale }
    private static let ink = SettingsStagePalette.ink
    private static let glass = Color(red: 28 / 255, green: 28 / 255, blue: 30 / 255).opacity(0.72)

    var body: some View {
        Color.clear.overlay(alignment: .bottom) {
            Group {
                switch content {
                case .quality(let label, let detail, let share, _): quality(label, detail, share)
                case .audio(let boost, let dialogue, let night): audio(boost, dialogue, night)
                case .themeMusic(let percent): themeMusic(percent)
                case .nextUp(let seconds, let label, let autoPlays): nextUp(seconds, label, autoPlays)
                case .skip(let intro, let credits, let looksUp): skip(intro, credits, looksUp)
                case .spoilers(let scope, let hiding, let titles): spoilers(scope, hiding: hiding, titles: titles)
                case .subtitles: EmptyView()
                }
            }
            .foregroundStyle(Self.ink)
            .padding(.horizontal, 1.6 * em)
            .padding(.bottom, 1.4 * em)
        }
    }

    // MARK: Quality

    private func quality(_ label: String, _ detail: String?, _ share: Double) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 0.8 * em) {
                Text(verbatim: label).font(.system(size: 2.3 * em, weight: .bold))
                if let detail { Text(verbatim: detail).font(.system(size: 1.2 * em)).opacity(0.82) }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            bar(fill: share).padding(.top, 0.7 * em)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func bar(fill: Double) -> some View {
        Capsule().fill(.white.opacity(0.28))
            .frame(height: 0.4 * em)
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule().fill(.white).frame(width: proxy.size.width * min(1, max(0, fill)))
                }
            }
            .clipShape(Capsule())
    }

    // MARK: Audio

    private func audio(_ boost: Int?, _ dialogue: Bool, _ night: Bool) -> some View {
        let gain = Double(boost ?? 100) / 100
        var labels: [String] = []
        if let boost { labels.append(String(localized: "Boost \((Double(boost) / 100).formatted(.percent))", comment: "Audio preview heading: Volume Boost at this level, such as Boost 150%")) }
        if dialogue { labels.append(String(localized: "Enhanced Dialogue")) }
        if night { labels.append(String(localized: "Night Mode")) }
        let heading = labels.isEmpty ? String(localized: "Original mix", comment: "Audio preview heading: no audio processing is on") : labels.formatted(.list(type: .and, width: .narrow))
        return VStack(alignment: .leading, spacing: 0.5 * em) {
            Text(verbatim: heading).font(.system(size: 1.3 * em, weight: .bold)).lineLimit(1).minimumScaleFactor(0.7)
            track(Text("Voices", comment: "Audio preview: the level of speech"), gain: gain, night: night, shift: 0, opacity: 1)
            track(Text("Music and effects", comment: "Audio preview: the level of everything that isn't speech"),
                  gain: gain * (dialogue ? 0.42 : 1), night: night, shift: 7, opacity: 0.55)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func themeMusic(_ percent: Int?) -> some View {
        VStack(alignment: .leading, spacing: 0.5 * em) {
            Group {
                if let percent {
                    Text("Theme music at \((Double(percent) / 100).formatted(.percent))", comment: "Theme music preview heading, such as Theme music at 30%")
                } else {
                    Text("Theme music off", comment: "Theme music preview heading")
                }
            }
            .font(.system(size: 1.3 * em, weight: .bold))
            track(Text("On a title’s page", comment: "Theme music preview: where theme music plays"),
                  gain: Double(percent ?? 0) / 50, night: false, shift: 3, opacity: 0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static let bars: [Double] = [0.5, 0.72, 0.3, 0.64, 0.82, 0.4, 0.7, 0.55, 0.9, 0.35, 0.6, 0.78, 0.45, 0.66, 0.5, 0.85, 0.38, 0.7,
                                         0.58, 0.8, 0.42, 0.62, 0.74, 0.5, 0.68, 0.36, 0.88, 0.52, 0.6, 0.44, 0.76, 0.56, 0.34, 0.7, 0.48, 0.82]

    /// A labelled level track: 36 bars whose heights follow the gain, and
    /// are squeezed towards the middle by Night Mode.
    private func track(_ label: Text, gain: Double, night: Bool, shift: Int, opacity: Double) -> some View {
        HStack(spacing: 0.8 * em) {
            label.font(.system(size: 1.1 * em, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(width: 9.6 * em, alignment: .leading)
            Canvas { context, size in
                let unit = size.width / 216, vertical = size.height / 28
                for index in Self.bars.indices {
                    var level = Self.bars[(index + shift) % Self.bars.count]
                    if night { level = level > 0.55 ? 0.55 + (level - 0.55) * 0.2 : max(level, 0.42) }
                    let half = max(0.6, min(13.5, level * gain * 6.75))
                    let rect = CGRect(x: CGFloat(index) * 6 * unit, y: (14 - half) * vertical, width: 3.4 * unit, height: half * 2 * vertical)
                    context.fill(Path(roundedRect: rect, cornerRadius: 1.2 * unit), with: .color(.white.opacity(opacity)))
                }
            }
            .frame(height: 2.9 * em)
            .animation(.easeOut(duration: 0.2), value: gain)
        }
    }

    // MARK: Episodes

    private func timeline(ranges: [(start: Double, end: Double, hollow: Bool)], playhead: Double) -> some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.28))
                ForEach(Array(ranges.enumerated()), id: \.offset) { _, range in
                    let width = max(0, (range.end - range.start) * proxy.size.width)
                    Group {
                        if range.hollow {
                            Capsule().strokeBorder(.white.opacity(0.85), lineWidth: 1)
                        } else {
                            Capsule().fill(.white)
                        }
                    }
                    .frame(width: width)
                    .offset(x: range.start * proxy.size.width)
                }
                Circle().fill(.white)
                    .frame(width: 1.1 * em, height: 1.1 * em)
                    .shadow(color: .black.opacity(0.5), radius: 2, y: 1)
                    .offset(x: playhead * proxy.size.width - 0.55 * em)
            }
        }
        .frame(height: 0.4 * em)
        .padding(.top, em)
        .padding(.bottom, 0.6 * em)
    }

    private func caption(_ parts: [Text]) -> some View {
        HStack(spacing: 1.05 * em) {
            ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                if index > 0 { Spacer(minLength: 0) }
                part.lineLimit(1).minimumScaleFactor(0.6)
            }
        }
        .font(.system(size: 1.05 * em))
        .foregroundStyle(Self.ink.opacity(0.72))
    }

    private func nextUp(_ seconds: Int, _ label: String, _ autoPlays: Bool) -> some View {
        // The last two and a half minutes: the card arrives this far in.
        let start = 1 - min(1, Double(seconds) / 150)
        let item = model.slides.dropFirst().first?.item ?? model.slides.first?.item
        return VStack(alignment: .trailing, spacing: 0) {
            HStack(spacing: 0.8 * em) {
                thumbnail(item, width: 6.6 * em, height: 3.7 * em, radius: 0.6 * em)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Next Up").font(.system(size: 0.9 * em, weight: .bold)).tracking(0.72).textCase(.uppercase).opacity(0.7)
                    Text(verbatim: item.map { $0.seriesTitle ?? $0.title } ?? "").font(.system(size: 1.2 * em, weight: .semibold)).lineLimit(1)
                    Group {
                        if autoPlays {
                            Text("Plays automatically", comment: "Next Up preview: the next episode starts without asking")
                        } else {
                            Text("Waits for you", comment: "Next Up preview: the next episode waits to be chosen")
                        }
                    }
                    .font(.system(size: 1.05 * em))
                    .opacity(0.72)
                }
            }
            .padding(0.6 * em)
            .padding(.trailing, 0.3 * em)
            .background(Self.glass, in: RoundedRectangle(cornerRadius: 1.2 * em, style: .continuous))
            .frame(maxWidth: 22 * em, alignment: .trailing)
            timeline(ranges: [(start, 1, false)], playhead: min(0.98, start + 0.06))
            caption([Text("Last 2½ minutes", comment: "Next Up preview: what the timeline covers"), Text(verbatim: label)])
        }
    }

    private func skip(_ intro: Bool, _ credits: Bool, _ looksUp: Bool) -> some View {
        VStack(alignment: .trailing, spacing: 0) {
            if intro {
                Text("Intro skipped", comment: "Skip preview: the intro was skipped automatically")
                    .font(.system(size: 1.25 * em, weight: .medium))
                    .opacity(0.8)
            } else {
                Text("Skip Intro")
                    .font(.system(size: 1.25 * em, weight: .semibold))
                    .padding(.horizontal, 1.1 * 1.25 * em)
                    .padding(.vertical, 0.55 * 1.25 * em)
                    .background(Self.glass, in: Capsule())
            }
            timeline(ranges: [(0.05, 0.18, intro), (0.89, 1, credits)], playhead: 0.09)
            caption([Text("Intro", comment: "Skip preview: the intro's place on the timeline"),
                     looksUp ? Text("Times from TheIntroDB and IntroDB", comment: "Skip preview: where skip times come from")
                             : Text("Times from your server", comment: "Skip preview: where skip times come from"),
                     Text("Credits", comment: "Skip preview: the credits' place on the timeline")])
        }
    }

    private func spoilers(_ scope: EpisodeSpoilerScope, hiding: EpisodeSpoilerContent, titles: Bool) -> some View {
        let episodes = model.sections.flatMap(\.items).filter { $0.type.lowercased() == "episode" }
        let rows = Array(episodes.prefix(2))
        return VStack(alignment: .leading, spacing: em) {
            ForEach(Array(rows.enumerated()), id: \.element.contentId) { index, item in
                // The first is the one being watched, the second comes after it.
                let hide = scope == .allUnwatched || (scope == .later && index == 1)
                // As on the cards, the number moves down to the title's place.
                let hidesTitle = hide && titles
                HStack(spacing: em) {
                    thumbnail(item, width: 10.6 * em, height: 6 * em, radius: 0.8 * em)
                        .blur(radius: hide && hiding.hidesImages ? 9 : 0)
                        .clipShape(RoundedRectangle(cornerRadius: 0.8 * em, style: .continuous))
                    VStack(alignment: .leading, spacing: 0.135 * em) {
                        if !hidesTitle {
                            Text(verbatim: episodeLabel(item, watching: index == 0))
                                .font(.system(size: 0.9 * em, weight: .bold)).tracking(0.72).opacity(0.62)
                        }
                        Text(verbatim: hidesTitle ? episodeNumber(item) : item.title).font(.system(size: 1.35 * em, weight: .semibold)).lineLimit(1)
                        if let overview = item.overview, !overview.isEmpty {
                            Text(verbatim: hide && hiding.hidesDescriptions ? Self.scrambled(overview) : overview)
                                .font(.system(size: 1.1 * em)).opacity(0.72).lineLimit(2)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 1.6 * em)
        .background(Color.black.opacity(0.74).padding(-200))
    }

    private func episodeNumber(_ item: SectionItem) -> String {
        item.episodeNumber.map { String(localized: "Episode \(String($0))", comment: "Spoiler preview: an episode's number") } ?? ""
    }

    private func episodeLabel(_ item: SectionItem, watching: Bool) -> String {
        let number = episodeNumber(item).uppercased()
        return watching ? number + " · " + String(localized: "Watching", comment: "Spoiler preview: the episode being watched").uppercased() : number
    }

    /// The letters of each word in order, as the app scrambles a hidden description.
    private static func scrambled(_ text: String) -> String {
        text.split(separator: " ").map { String($0.sorted()) }.joined(separator: " ")
    }

    @ViewBuilder
    private func thumbnail(_ item: SectionItem?, width: CGFloat, height: CGFloat, radius: CGFloat) -> some View {
        if let item, let url = item.backdropUrl ?? item.seriesBackdropUrl ?? item.posterUrl, !url.isEmpty {
            AsyncImageView(url: url, thumbhash: item.backdropThumbhash ?? item.posterThumbhash,
                           targetSize: CGSize(width: width * 2, height: height * 2), contentMode: .fill)
                .frame(width: width, height: height)
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: radius, style: .continuous).fill(.white.opacity(0.1)).frame(width: width, height: height)
        }
    }
}

#if os(iOS)
extension View {
    /// Pins the film frame above a settings list.
    func settingsFilmStage(_ content: SettingsFilmContent) -> some View { modifier(SettingsFilmStage(content: content)) }
}

#endif

/// The scene a subtitle line is judged on: the approved design's own
/// illustration, a misty landscape with one tall dark shape, drawn here so
/// it is sharp at any size and never depends on anyone's library.
struct SettingsFilmCanvas: View {
    var body: some View {
        Canvas { context, size in
            // A 160 by 90 drawing, scaled to fill and centred.
            let scale = max(size.width / 160, size.height / 90)
            context.translateBy(x: (size.width - 160 * scale) / 2, y: (size.height - 90 * scale) / 2)
            context.scaleBy(x: scale, y: scale)
            func colour(_ hex: UInt32) -> GraphicsContext.Shading {
                .color(Color(red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255))
            }
            context.fill(Path(CGRect(x: 0, y: 0, width: 160, height: 90)), with: colour(0x9AA7AD))
            context.opacity = 0.75
            context.fill(Path(CGRect(x: 0, y: 36, width: 160, height: 18)), with: colour(0xB9C3C7))
            context.opacity = 1
            var hills = Path()
            hills.move(to: CGPoint(x: 0, y: 60))
            for point in [(30, 50), (58, 57), (92, 48), (126, 56), (160, 50), (160, 90), (0, 90)] {
                hills.addLine(to: CGPoint(x: point.0, y: point.1))
            }
            hills.closeSubpath()
            context.fill(hills, with: colour(0x5D6B72))
            context.fill(Path(ellipseIn: CGRect(x: 72, y: 10, width: 16, height: 50)), with: colour(0x1D2226))
            var ground = Path()
            ground.move(to: CGPoint(x: 0, y: 74))
            ground.addCurve(to: CGPoint(x: 160, y: 70), control1: CGPoint(x: 40, y: 68), control2: CGPoint(x: 80, y: 76))
            ground.addLine(to: CGPoint(x: 160, y: 90))
            ground.addLine(to: CGPoint(x: 0, y: 90))
            ground.closeSubpath()
            context.fill(ground, with: colour(0x2F3A3F))
        }
    }
}

/// The film frame's picture: a still from the first Spotlight slide.
struct SettingsFilmStill: View {
    let model: SettingsMiniatureModel

    var body: some View {
        if let item = model.slides.first?.item, let url = item.backdropUrl ?? item.seriesBackdropUrl ?? item.posterUrl, !url.isEmpty {
            AsyncImageView(url: url, thumbhash: item.backdropThumbhash ?? item.posterThumbhash,
                           targetSize: CGSize(width: 800, height: 450), contentMode: .fill)
        } else {
            LinearGradient(colors: [Color(white: 0.32), Color(white: 0.06)], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }
}

#if os(iOS)
/// Which stage the page on show has, and how tall it is now, so the iPad
/// layout can continue its picture under the sidebar.
@MainActor
@Observable
final class SettingsStageHost {
    enum Kind { case glow, still, canvas }

    static let shared = SettingsStageHost()

    private(set) var kind: Kind?
    var height: CGFloat = 0

    func show(_ kind: Kind, height: CGFloat) {
        self.kind = kind
        self.height = height
    }

    func hide(_ kind: Kind) {
        if self.kind == kind { self.kind = nil }
    }
}

/// The part of the page's stage that lies under the iPad sidebar. A page
/// beside the sidebar can't draw there itself, so this draws the same
/// picture in the same place, and the glass has something to show.
struct SettingsSidebarUnderlay: View {
    let inset: CGFloat

    private var host: SettingsStageHost { .shared }
    private var model: SettingsMiniatureModel { .shared }

    var body: some View {
        if let kind = host.kind {
            Color.black
                .frame(height: host.height)
                .overlay(alignment: .top) {
                    switch kind {
                    case .glow: SettingsStageGlow(model: model).frame(height: host.height)
                    case .still: SettingsFilmStill(model: model).frame(height: host.height).clipped()
                    case .canvas: SettingsFilmCanvas().frame(height: host.height)
                    }
                }
                .overlay(alignment: .bottom) {
                    if kind != .glow {
                        LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 96)
                    }
                }
                .clipped()
                .overlay(alignment: .bottom) {
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: 20)
                        .offset(y: 20)
                }
                .mask(alignment: .leading) { Rectangle().frame(width: inset).padding(.bottom, -20) }
                .frame(maxHeight: .infinity, alignment: .top)
                .ignoresSafeArea(edges: [.top, .horizontal])
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}
#endif
