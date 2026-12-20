#if os(tvOS)
import SwiftUI

/// The colour of the room in Settings. With Theme Mode on Adaptive the room
/// takes the colour of the picture in the pane, as Home takes the colour of
/// what has focus: the small television's Spotlight slide or first poster,
/// a film frame's still, the sample scene's own colour, or the first of the
/// three posters. Any other Theme Mode, a symbol or a page with no pane
/// leaves the room black. It is Settings' own layer and never touches the
/// colour Home and the browsing pages keep.
@MainActor
@Observable
final class TVSettingsRoomModel {
    static let shared = TVSettingsRoomModel()

    /// The artwork the colour comes from.
    enum Source: Equatable {
        case spotlight(String)
        case card(String)
        /// The illustrated scene behind the subtitle sample.
        case scene
    }

    /// A picture in the pane that colours the room.
    enum Picture: Equatable {
        case television, film, scene, posters
    }

    struct Layer: Identifiable, Equatable {
        let id: Int
        let shades: [Color]
    }

    /// The washes on show, the newest last. A new colour fades in over the old.
    private(set) var layers: [Layer] = []
    /// The colour on show, which the small television takes too.
    private(set) var tint: Color?
    /// The picture in the pane on show, if it is one that colours the room.
    private(set) var picture: Picture?

    @ObservationIgnored private var pictures: [(pane: UUID, picture: Picture)] = []
    @ObservationIgnored private var requested: Source?
    /// False once the lookup for `requested` was cancelled, so asking for the
    /// same picture again looks it up again rather than keeping the old room.
    @ObservationIgnored private var requestIsLive = false
    @ObservationIgnored private var layerCount = 0

    private static let duration = 0.9
    /// The sample scene's misty blue-grey.
    private static let sceneColour = Color(red: 0x5F / 255, green: 0x7A / 255, blue: 0x87 / 255)

    /// A pane's picture changed, or the pane left the screen. The pane that
    /// reported last decides, so a pushed page takes over from the one under it.
    func show(_ picture: Picture?, in pane: UUID) {
        pictures.removeAll { $0.pane == pane }
        if let picture { pictures.append((pane, picture)) }
        let current = pictures.last?.picture
        if current != self.picture { self.picture = current }
    }

    /// The artwork the room's colour comes from now, or nil for black.
    func source(for mode: TVThemeMode) -> Source? {
        guard let picture, mode == .adaptive else { return nil }
        let miniature = SettingsMiniatureModel.shared
        switch picture {
        case .scene:
            return .scene
        case .film:
            // The film frame's still is the first Spotlight slide.
            guard let content = miniature.slides.first?.content,
                  let artwork = content.backdropUrl ?? content.fallbackArtworkUrl, !artwork.isEmpty else { return nil }
            return .spotlight(artwork)
        case .posters:
            guard let artwork = miniature.posterSamples.first?.posterUrl, !artwork.isEmpty else { return nil }
            return .card(artwork)
        case .television:
            break
        }
        if let slide = miniature.slide {
            let content = slide.content
            guard let artwork = content.backdropUrl ?? content.fallbackArtworkUrl, !artwork.isEmpty else { return nil }
            return .spotlight(artwork)
        }
        guard let section = miniature.rows.first, let item = section.items.first else { return nil }
        let wide = section.isContinueWatchingSection || section.sectionType == "next_up"
        let artwork = wide ? item.backdropUrl ?? item.seriesBackdropUrl ?? item.posterUrl : item.posterUrl
        guard let artwork, !artwork.isEmpty else { return nil }
        return .card(artwork)
    }

    func show(_ source: Source?, animated: Bool) async {
        guard source != requested || !requestIsLive else { return }
        requested = source
        requestIsLive = true
        var colour: Color?
        switch source {
        case .spotlight(let raw):
            if let url = URL(string: raw) { colour = await TVHomeMetadataCache.shared.preparedSpotlightTint(for: url) }
        case .card(let raw):
            if let url = URL(string: raw) { colour = await HeroBackdropPalette.adaptiveTintColor(for: url) }
        case .scene:
            colour = Self.sceneColour
        case nil:
            break
        }
        // A cancelled lookup applies nothing, and the next request for the
        // same picture starts a fresh one.
        if Task.isCancelled {
            if requested == source { requestIsLive = false }
            return
        }
        guard requested == source, colour != tint else { return }
        withAnimation(animated ? .easeInOut(duration: Self.duration) : nil) {
            tint = colour
            if let colour {
                layerCount += 1
                layers = Array((layers + [Layer(id: layerCount, shades: TVThemeWash.shades(colour))]).suffix(2))
            } else {
                layers = []
            }
        }
    }
}

/// The room's colour, behind every Settings page.
struct TVSettingsRoom: View {
    @AppStorage(TVThemeMode.storageKey) private var themeMode = TVThemeMode.defaultValue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var room: TVSettingsRoomModel { .shared }

    var body: some View {
        let source = room.source(for: themeMode)
        ZStack {
            ForEach(room.layers) { layer in
                TVThemeWash.gradient(shades: layer.shades).transition(.opacity)
            }
            if !room.layers.isEmpty {
                Image(uiImage: TVThemeWash.grainTile)
                    .resizable(resizingMode: .tile)
                    .interpolation(.none)
                    .opacity(0.04)
                    .transition(.opacity)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: source) { await room.show(source, animated: !reduceMotion) }
    }
}
#endif

#if os(tvOS)
extension SettingsMiniatureModel {
    /// Three of this profile's posters, for the caption sample.
    var posterSamples: [SectionItem] {
        var seen = Set<String>()
        return Array(rows.filter { !$0.isContinueWatchingSection && $0.sectionType != "next_up" }
            .flatMap(\.items)
            .filter { ($0.posterUrl ?? "").isEmpty == false && seen.insert($0.contentId).inserted }
            .prefix(3))
    }
}
#endif
