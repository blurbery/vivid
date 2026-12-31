#if os(tvOS)
import SwiftUI

/// Which picture the pane shows for the focused row.
enum TVSettingsPanePictureKind: Equatable {
    /// The small television showing this profile's Home.
    case home
    /// The same television showing a detail page in the layout chosen.
    case detailPage(TVDetailPageStyle)
    /// The same page scrolled down to its episodes, in the style chosen.
    case detailExtras(TVDetailExtrasStyle, TVDetailPageStyle)
    /// The film frame with a readout for a Playback control.
    case film(SettingsFilmContent)
    /// Three of this profile's posters with the caption style on show.
    case posters
    /// The page's symbol.
    case symbol
    /// The signed-in profile's picture.
    case account
    /// The Vivid mark, which assembles as it comes on show.
    case mark
    /// The same television showing Live: the profile's own channels, or the
    /// sidebar open over a playlist.
    case live(SettingsLiveScene)

    /// What tells one picture from another. A film frame keeps its
    /// identity while its readout changes, so a switch doesn't replay the pull.
    func identity(symbol: String?) -> String {
        switch self {
        case .home: "home"
        case .detailPage: "detailPage"
        case .detailExtras: "detailExtras"
        case .posters: "posters"
        case .account: "account"
        case .mark: "mark"
        case .symbol: "symbol." + (symbol ?? "")
        case .film(let content): "film." + String(String(describing: content).prefix { $0 != "(" })
        case .live(.channels): "live.channels"
        case .live(.playlist): "live.playlist"
        }
    }

    /// How this picture colours the room, if it does.
    var roomPicture: TVSettingsRoomModel.Picture? {
        switch self {
        case .home, .detailPage, .detailExtras: .television
        case .film(let content): content.usesStill ? .film : .scene
        case .posters: .posters
        // Live is always on black.
        case .symbol, .account, .mark, .live: nil
        }
    }

    /// What a playlist's row on Settings > Live is called, before its ID.
    static let playlistKey = "live.playlist."

    /// The picture for a row, from the page it is on and its title.
    @MainActor
    static func forRow(_ key: String, page: String?) -> TVSettingsPanePictureKind {
        let player = PlayerSettings.shared
        switch key {
        case TVSettingsProfileSection.accountPaneKey:
            return .account
        // Settings > Live's rows for playlists show one in the picture.
        case "Add Playlist" where page == "live":
            return .live(.playlist(id: nil))
        case let key where key.hasPrefix(TVSettingsPanePictureKind.playlistKey):
            return .live(.playlist(id: String(key.dropFirst(TVSettingsPanePictureKind.playlistKey.count))))
        case let key where key.hasPrefix("Detail Pages"):
            return .detailPage(.current)
        case let key where key.hasPrefix("Episodes & Extras"):
            return .detailExtras(.current, .current)
        case "Poster Titles", "Use Profile Default":
            return .posters
        case "Language" where page == "general", "Direct Connections", "Home Cache":
            return .symbol
        case "Volume Boost", "Boost Level", "Enhanced Dialogue", "Night Mode":
            return .film(.audio(boostPercent: player.volumeBoostEnabled ? player.volumeBoostPercent : nil,
                                dialogue: player.enhancedDialogueEnabled,
                                night: player.nightModeAvailable && player.nightModeEnabled))
        case "Play Theme Music", "Volume":
            return .film(.themeMusic(percent: player.themeMusicEnabled ? player.themeMusicVolumePercent : nil))
        case "Auto-Play Next Episode", "Still Watching", "Show Next Up":
            let seconds = player.nextUpPromptSeconds
            let label = seconds == 0 ? String(localized: "At end") : String(localized: "\(seconds) seconds before end")
            return .film(.nextUp(seconds: seconds, label: label, autoPlays: player.autoPlayNextEpisode))
        case "Auto-Skip Intros", "Auto-Skip Recaps", "Auto-Skip Credits", "Intro & Credit Skipper":
            return .film(.skip(intro: player.autoSkipIntro, credits: player.autoSkipCredits, looksUp: player.introDBEnabled))
        case let key where key.hasPrefix("Hide Episode Spoilers")
            || ["What to Hide", "Hide Episode Titles Too", "Hide on Home Too"].contains(key):
            return .film(.spoilers(scope: player.episodeSpoilerScope, hiding: player.episodeSpoilerContent,
                                   titles: player.hidesEpisodeTitles))
        default:
            break
        }
        switch page {
        case "about":
            return .mark
        case "live":
            return .live(.channels)
        case "account":
            return .account
        case "general", "home", "metadata":
            return .home
        case "playback":
            let preset = player.currentQualityPreset
            let cap = preset?.bitrateKbps.map { Double($0) } ?? 0
            let share = cap > 0 ? min(1, cap / 62_000) : 1
            return .film(.quality(label: preset?.label ?? player.preferredQualityLabel, detail: preset?.description,
                                  share: share, softness: share >= 1 ? 0 : share > 0.1 ? 0.45 : 1))
        case "subtitles":
            let note: String? = player.subtitleMatchesSystemAppearance ? String(localized: "Device settings")
                : player.preferredSubtitleMode == "off" ? String(localized: "Subtitles off") : nil
            return .film(.subtitles(player.effectiveSubtitleAppearance, note: note))
        default:
            return .symbol
        }
    }
}

/// The pane's picture: a 600 by 338 window, as the approved design draws it.
struct TVSettingsPanePicture: View {
    let kind: TVSettingsPanePictureKind
    let symbol: String?
    let asset: String?

    private var model: SettingsMiniatureModel { .shared }
    private static let size = CGSize(width: 600, height: 338)

    var body: some View {
        switch kind {
        case .symbol:
            Group {
                if let asset {
                    Image(asset).renderingMode(.template).resizable().scaledToFit().frame(width: 160, height: 160)
                } else if let symbol {
                    Image(systemName: symbol).font(.system(size: 160, weight: .ultraLight))
                }
            }
            .foregroundStyle(.white.opacity(0.85))
            .frame(height: Self.size.height)
        case .mark:
            AboutMark(width: 190).frame(height: Self.size.height)
        case .account:
            let store = TVSavedAccountStore.shared
            Group {
                if let account = store.accounts.first(where: store.isCurrent) {
                    SavedAccountAvatar(account: account, size: 190)
                }
            }
            .frame(height: Self.size.height)
        case .posters:
            TVSettingsPanePosters(model: model)
        case .home:
            window { TVSettingsTelevision(model: model) }
        case .detailPage(let style):
            window { TVSettingsDetailPagePicture(model: model, style: style) }
        case .detailExtras(let extras, let style):
            window { TVSettingsDetailPagePicture(model: model, style: style, extras: extras) }
        case .film(let content):
            window { film(content) }
        case .live(let scene):
            window { SettingsLiveMiniature(model: model, shape: .television, scene: scene) }
        }
    }

    private func window(@ViewBuilder _ content: () -> some View) -> some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return content()
            .frame(width: Self.size.width, height: Self.size.height)
            .clipShape(shape)
            .overlay(shape.strokeBorder(.white.opacity(0.14), lineWidth: 1))
            .shadow(color: .black.opacity(0.7), radius: 30, y: 30)
    }

    @ViewBuilder
    private func film(_ content: SettingsFilmContent) -> some View {
        ZStack {
            if content.usesStill {
                SettingsFilmStill(model: model)
            } else {
                SettingsFilmCanvas()
            }
            switch content {
            case .subtitles(let appearance, let note):
                SubtitleAppearancePreview(appearance: appearance, height: Self.size.height, overFilm: true)
                    .overlay(alignment: .topTrailing) {
                        if let note {
                            Text(verbatim: note)
                                .font(.system(size: 17.05, weight: .semibold))
                                .foregroundStyle(SettingsStagePalette.ink)
                                .padding(.horizontal, 13.6)
                                .padding(.vertical, 6)
                                .background(Color(red: 28 / 255, green: 28 / 255, blue: 30 / 255).opacity(0.72), in: Capsule())
                                .padding(24)
                        }
                    }
            default:
                if !content.isSpoilers {
                    LinearGradient(stops: [.init(color: .clear, location: 0.38), .init(color: .black.opacity(0.66), location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                }
                SettingsFilmReadout(content: content, scale: 1.55, model: model)
            }
        }
    }
}

/// The small television: the notch, the Spotlight and the first Home row.
struct TVSettingsTelevision: View {
    let model: SettingsMiniatureModel
    @AppStorage(TVSpotlightStyle.storageKey) private var spotlightStyle = TVSpotlightStyle.defaultValue

    var body: some View {
        let slide = model.slide
        let room = TVSettingsRoomModel.shared
        let tint = room.picture == .television ? room.tint : nil
        Color.black
            // The television takes the room's colour, as Home does.
            .overlay { if let tint { TVThemeWash.gradient(tint).transition(.opacity) } }
            .overlay(alignment: .topLeading) {
                if let slide {
                    spotlight(slide.item)
                        .id(slide.id)
                        .transition(.opacity)
                        .padding(.leading, 36)
                        .padding(.top, 40)
                }
            }
            .overlay(alignment: .topLeading) {
                rows
                    .fixedSize()
                    .padding(.leading, 36)
                    .padding(.top, slide == nil ? 58 : 296)
            }
            .overlay(alignment: .top) { notch }
            .foregroundStyle(SettingsStagePalette.ink)
    }

    /// The tab bar as it rests at the top of the screen.
    private var notch: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass")
            Rectangle().fill(.white.opacity(0.2)).frame(width: 1, height: 10)
            Image(systemName: "house.fill")
            Image(systemName: "square.stack")
            Image(systemName: "calendar")
            Rectangle().fill(.white.opacity(0.2)).frame(width: 1, height: 10)
            Circle().fill(Color(red: 91 / 255, green: 91 / 255, blue: 96 / 255)).frame(width: 13, height: 13)
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(SettingsStagePalette.ink.opacity(0.75))
        .padding(.top, 5)
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
        .background(Color(red: 24 / 255, green: 24 / 255, blue: 26 / 255).opacity(0.8),
                    in: UnevenRoundedRectangle(bottomLeadingRadius: 12, bottomTrailingRadius: 12))
    }

    private func spotlight(_ item: SectionItem) -> some View {
        // Where the Spotlight Layout setting puts the title.
        let isCentred = spotlightStyle == .centreStage
        return ZStack(alignment: isCentred ? .bottom : .bottomLeading) {
            artwork(item.backdropUrl ?? item.seriesBackdropUrl ?? item.posterUrl,
                    thumbhash: item.backdropThumbhash ?? item.posterThumbhash, size: CGSize(width: 528, height: 232))
            LinearGradient(stops: [.init(color: .black.opacity(0.6), location: 0), .init(color: .clear, location: 0.55)],
                           startPoint: isCentred ? .bottom : .bottomLeading, endPoint: isCentred ? .top : .topTrailing)
            VStack(alignment: isCentred ? .center : .leading, spacing: 6) {
                Text(verbatim: item.seriesTitle ?? item.title)
                    .font(.system(size: 22, weight: .heavy))
                    .tracking(3.08)
                    .textCase(.uppercase)
                    .lineLimit(2)
                    .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                    .multilineTextAlignment(isCentred ? .center : .leading)
                    .frame(maxWidth: 320, alignment: isCentred ? .center : .leading)
                HStack(spacing: 3) {
                    if let year = item.year { pill(String(year)) }
                    if let genre = item.genres?.first { pill(genre) }
                }
            }
            .padding(.leading, isCentred ? 0 : 22)
            .padding(.bottom, 12)
        }
        .frame(width: 528, height: 232)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func pill(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: 7.92, weight: .medium))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(.white.opacity(0.14), in: Capsule())
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(model.rows.prefix(model.slide == nil ? 3 : 1)) { section in
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: section.title).font(.system(size: 11.66, weight: .bold)).opacity(0.92)
                    HStack(alignment: .top, spacing: 8.88) {
                        ForEach(section.items.prefix(section.isContinueWatchingSection ? 4 : 7)) { item in
                            if section.isContinueWatchingSection || section.sectionType == "next_up" {
                                card(item, size: CGSize(width: 125.8, height: 71.04), wide: true)
                            } else {
                                card(item, size: CGSize(width: 74, height: 111), wide: false)
                            }
                        }
                    }
                }
            }
        }
    }

    private func card(_ item: SectionItem, size: CGSize, wide: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            artwork(wide ? item.backdropUrl ?? item.seriesBackdropUrl ?? item.posterUrl : item.posterUrl,
                    thumbhash: wide ? item.backdropThumbhash ?? item.posterThumbhash : item.posterThumbhash, size: size)
                .clipShape(RoundedRectangle(cornerRadius: 7.4, style: .continuous))
            Text(verbatim: item.seriesTitle ?? item.title).font(.system(size: 9.24, weight: .semibold)).lineLimit(1)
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
}

/// Three of this profile's posters with the caption style on show.
struct TVSettingsPanePosters: View {
    let model: SettingsMiniatureModel
    @State private var cards = TVHomeCardPreferences.shared

    private var items: [SectionItem] { model.posterSamples }

    var body: some View {
        let caption = cards.presentation.caption
        HStack(alignment: .top, spacing: 40) {
            ForEach(items) { item in
                VStack(alignment: .leading, spacing: 0) {
                    AsyncImageView(url: item.posterUrl ?? "", thumbhash: item.posterThumbhash,
                                   targetSize: CGSize(width: 170, height: 255), contentMode: .fill)
                        .frame(width: 170, height: 255)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    if caption != .artwork {
                        Text(verbatim: item.title)
                            .font(.system(size: 24, weight: .medium))
                            .foregroundStyle(SettingsStagePalette.ink)
                            .lineLimit(1)
                            .padding(.top, 12)
                        if caption == .titleMetadata, let year = item.year {
                            Text(verbatim: String(year)).font(.system(size: 20)).foregroundStyle(SettingsStagePalette.secondary)
                        }
                    }
                }
                .frame(width: 170, alignment: .leading)
            }
        }
        .frame(width: 590, height: 338, alignment: .top)
    }
}
#endif
