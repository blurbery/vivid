import Combine
import SwiftUI

/// The choice lives for this push, including the time the player covers it.
struct MovieChoicePage: View {
    @Environment(AppRouter.self) private var router
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var model = MovieChoiceModel()
    @State private var action: Action?
    @State private var started = false
    #if os(tvOS)
    @FocusState private var focus: TVDetailHeroFocus?
    @Namespace private var scope
    @State private var playHadFocus = false
    @State private var pressed: TVDetailHeroFocus?
    #else
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.duoControlCorner) private var duoControlCorner
    @State private var scrollState = PhoneDetailScrollState()
    #endif

    /// `play` carries when Play was pressed: the action runs in a task of
    /// its own, a moment after the press.
    private enum Action: Equatable {
        case another, save, restart, play(ViewerStartStamp), retry, hide, resetHidden
    }

    private struct Criteria: Equatable {
        let source: MovieChoiceSource
        let minutes: Int?
        let genre: String?
        let language: String?
        let mediaType: BrowseMediaType
        let studio: String?
        let network: String?
        let libraryId: Int?
        let contentRating: String?
    }

    private var criteria: Criteria {
        Criteria(source: model.source, minutes: model.minutes, genre: model.genre, language: model.languageCode,
                 mediaType: model.mediaType, studio: model.studio, network: model.network,
                 libraryId: model.libraryId, contentRating: model.contentRating)
    }

    var body: some View {
        ZStack {
            if let detail = model.detail {
                result(detail)
                    .overlay {
                        if model.isLoading { loadingIndicator.allowsHitTesting(false) }
                    }
            } else if !started || model.isLoading {
                loadingIndicator
            } else {
                empty
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .vividPageBackground()
        #if os(iOS)
        .navigationTitle("Choose for me")
        .vividNavigationTitleDisplayMode(.inline)
        .vividToolbarColorSchemeDark()
        .vividNavigationBarBackgroundHidden()
        .modifier(MobileTopScrollEdgeModifier())
        .onChange(of: model.detail?.contentId) { scrollState.update(0) }
        .toolbar(model.detail == nil ? .visible : .hidden, for: .navigationBar)
        .overlay(alignment: .top) {
            if let detail = model.detail {
                if UIDevice.current.userInterfaceIdiom == .pad {
                    VividSwipeBackEnabler().frame(width: 0, height: 0)
                }
                PhoneDetailTopChrome(
                    title: detail.title,
                    isScrollGlassEnabled: UIDevice.current.userInterfaceIdiom == .phone &&
                        PhoneDuo.usesPhoneDetailLayout(horizontalSizeClass),
                    scrollState: scrollState,
                    // The navigation shell supplies Back in the Duo side strip.
                    leadingSystemName: duoControlCorner == nil ? "chevron.left" : nil,
                    leadingAccessibilityLabel: String(localized: "Back"),
                    onLeadingTap: { dismiss() }
                )
            }
        }
        #endif
        .onReceive(NotificationCenter.default.publisher(for: TokenStore.profileIdentityChanged).receive(on: RunLoop.main)) { _ in
            Task { await model.validateViewer() }
        }
        .onChange(of: model.expired) { _, expired in
            if expired { dismiss() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await model.validateViewer() } }
        }
        .onDisappear { model.cancelFacets() }
        .task(id: criteria) {
            action = nil
            started = true
            await model.start()
        }
        .task(id: action) {
            guard let action else { return }
            switch action {
            case .hide: await model.hide()
            case .resetHidden: await model.resetHidden()
            case .another: await model.another()
            case .save: await model.save()
            case .retry: await model.retry()
            case .restart: await model.restart()
            case .play(let pressedAt): await model.play(router: router, viewerStart: pressedAt)
            }
            if !Task.isCancelled { self.action = nil }
        }
    }

    private var loadingIndicator: some View {
        #if os(tvOS)
        VividLoadingDots()
        #else
        MobilePageLoadingDots()
        #endif
    }

    private var empty: some View {
        VStack(spacing: 24) {
            if model.failed {
                Text("Library unavailable")
                Button("Try Again") { action = .retry }
            } else if model.hasMore {
                Button("Keep looking") { action = .another }
            } else if model.exhausted {
                Text("No more matches")
                Button("Start Over") { action = .restart }
            } else {
                Text("No titles match these filters")
            }
            filterMenu
        }
        .multilineTextAlignment(.center)
        .padding()
    }

    @ViewBuilder private var filterItems: some View {
        @Bindable var model = model
        Picker("Type", selection: $model.mediaType) {
            Text("Both").tag(BrowseMediaType.mixed)
            Text("Movies").tag(BrowseMediaType.movie)
            Text("Series").tag(BrowseMediaType.series)
        }
        .pickerStyle(.menu)
        Picker("Duration", selection: $model.minutes) {
            Text("Any").tag(nil as Int?)
            ForEach([30, 60, 90, 120], id: \.self) { minutes in
                Text("Up to \(minutes) minutes").tag(Optional(minutes))
            }
        }
        .pickerStyle(.menu)
        Picker("Source", selection: $model.source) {
            ForEach(MovieChoiceSource.allCases, id: \.self) { source in
                Text(verbatim: source.label).tag(source)
            }
        }
        .pickerStyle(.menu)
        if model.libraries.count > 1 {
            Picker("Library", selection: $model.libraryId) {
                Text("Any").tag(nil as Int?)
                ForEach(model.libraries) { library in
                    Text(verbatim: library.name).tag(Optional(library.id))
                }
            }
            .pickerStyle(.menu)
        }
        if !model.contentRatings.isEmpty {
            Picker("Content Rating", selection: $model.contentRating) {
                Text("Any").tag(nil as String?)
                ForEach(model.contentRatings, id: \.self) { rating in
                    Text(verbatim: rating).tag(Optional(rating))
                }
            }
            .pickerStyle(.menu)
        }
        if !model.genres.isEmpty || model.genre != nil {
            Picker("Genre", selection: $model.genre) {
                Text("Any").tag(nil as String?)
                ForEach(model.genres, id: \.self) { genre in
                    Text(verbatim: genre).tag(Optional(genre))
                }
            }
            .pickerStyle(.menu)
        }
        if !model.studios.isEmpty {
            Picker("Studio", selection: $model.studio) {
                Text("Any").tag(nil as String?)
                ForEach(model.studios, id: \.self) { Text(verbatim: $0).tag(Optional($0)) }
            }
            .pickerStyle(.menu)
        }
        if !model.networks.isEmpty {
            Picker("Network", selection: $model.network) {
                Text("Any").tag(nil as String?)
                ForEach(model.networks, id: \.self) { Text(verbatim: $0).tag(Optional($0)) }
            }
            .pickerStyle(.menu)
        }
        Picker(selection: $model.languageCode) {
            Text("Any").tag(nil as String?)
            ForEach(model.languageOptions) { option in
                Text(verbatim: option.label).tag(Optional(option.code))
            }
        } label: {
            if model.usesAudioLanguage { Text("Audio Language") } else { Text("Original Language") }
        }
        .pickerStyle(.menu)
        Button("Clear filters") {
            model.mediaType = .mixed
            model.studio = nil
            model.network = nil
            model.languageCode = nil
            model.minutes = nil
            model.genre = nil
            model.libraryId = nil
            model.contentRating = nil
            model.source = .library
        }
        if model.canResetHidden {
            Button("Reset hidden titles") { action = .resetHidden }
        }
    }

    private var filterMenu: some View {
        Menu {
            filterItems
        } label: {
            Label {
                Text(verbatim: criteriaLabel)
            } icon: {
                Image(systemName: "line.3.horizontal.decrease")
            }
            #if os(iOS)
            .vividFont(size: 15, weight: .semibold)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .vividGlass(in: Capsule())
            #endif
        }
        #if os(tvOS)
        .menuStyle(.button)
        .buttonStyle(TVBrowseControlPillStyle())
        .focusEffectDisabled()
        #endif
        .disabled(model.isSaving || model.isLoading)
        .accessibilityLabel(Text("Filter"))
        .accessibilityValue(Text(verbatim: criteriaLabel))
    }

    private var reason: String {
        switch model.reason {
        case .saved: String(localized: "From your Watchlist")
        case .favourite: String(localized: "One of your favourites")
        case .genre(let genre): String(localized: "Based on your saved titles · \(genre)")
        case .watched(let genre): String(localized: "Based on what you watched · \(genre)")
        case .brand(let name): String(localized: "More from \(name)")
        case .rated: String(localized: "Highly rated")
        case .unwatched: String(localized: "Unwatched")
        case .library: String(localized: "From your library")
        }
    }

    private var isFiltered: Bool {
        if model.source != .library || model.mediaType != .mixed { return true }
        if model.libraryId != nil || model.contentRating != nil { return true }
        if model.minutes != nil || model.genre != nil || model.languageCode != nil { return true }
        return model.studio != nil || model.network != nil
    }

    private var criteriaLabel: String {
        // A chosen library's name says more than "Library".
        var parts = [model.source.label]
        if let name = model.libraryName {
            if model.source == .library { parts = [name] } else { parts.append(name) }
        }
        if model.mediaType == .movie { parts.append(String(localized: "Movies")) }
        if model.mediaType == .series { parts.append(String(localized: "Series")) }
        if let studio = model.studio { parts.append(studio) }
        if let network = model.network { parts.append(network) }
        if let minutes = model.minutes { parts.append(String(localized: "Up to \(minutes) minutes")) }
        if let rating = model.contentRating { parts.append(rating) }
        if let genre = model.genre { parts.append(genre) }
        if let code = model.languageCode { parts.append(PlaybackLanguageOption.label(forCode: code)) }
        return parts.joined(separator: " · ")
    }

    private func play() {
        guard !model.isLoading, action == nil else { return }
        action = .play(VividPlaybackHold.shared.viewerStamp())
    }

    private func another() {
        guard !model.isLoading, action == nil else { return }
        action = .another
    }

    private func hide() {
        guard !model.isLoading, !model.isSaving, action == nil else { return }
        action = .hide
    }

    private var recommendation: String {
        guard let season = model.episode?.seasonNumber, let number = model.episode?.episodeNumber else { return reason }
        let episode = String(localized: "S\(String(season)) E\(String(number))")
        return episode + " · " + reason
    }

    private func save() {
        guard !model.isLoading, !model.isSaved, action == nil else { return }
        action = .save
    }

    #if os(tvOS)
    private func result(_ detail: ItemDetail) -> some View {
        let filtered = isFiltered
        let type = model.episode == nil ? String(localized: "Movie") :
            String(localized: "series.typeLabel", defaultValue: "Series", comment: "Media type label for a single series")
        return TVDetailNativeShell(
            backdropUrl: detail.backdropUrl ?? detail.posterUrl,
            backdropThumbhash: detail.backdropUrl == nil ? detail.posterThumbhash : detail.backdropThumbhash,
            logoUrl: detail.logoUrl, title: detail.title, pinsLogo: true, hasShelves: false
        ) { showcase in
            TVDetailHeroPanel(
                layout: .showcase(height: showcase),
                poster: TVDetailHeroPoster(url: detail.posterUrl, thumbhash: detail.posterThumbhash),
                eyebrow: filtered ? criteriaLabel : nil,
                creditLine: recommendation
            ) {
                TVDetailCompactPrimary(
                    headingTokens: [type],
                    genres: TVHeroMetadata.genreTokens(detail),
                    contentRating: TVHeroMetadata.contentRating(detail),
                    overview: detail.overview,
                    synopsisEnabled: playHadFocus,
                    focus: $focus
                )
            } summary: {
                if model.saveFailed {
                    Text("Couldn't save. Try again")
                } else {
                    TVDetailTechnicalRow(
                        releaseFacts: TVHeroMetadata.releaseFacts(year: detail.year, runtime: model.runtimeMinutes),
                        badges: TVHeroMetadata.sourceBadges(model.version),
                        tmdbScore: nil
                    )
                }
            } actions: {
                choiceActions
            }
        } shelves: {
            EmptyView()
        }
        .focusScope(scope)
        .defaultFocus($focus, .play, priority: .userInitiated)
        .onChange(of: focus) { _, target in
            if target == .play { playHadFocus = true }
        }
        .onPlayPauseCommand(perform: play)
    }

    private var choiceActions: some View {
        TVDetailActionStrip(
            play: TVDetailPlayAction(title: String(localized: "Play"), offersStartOver: false,
                                     play: play, startOver: play),
            focus: $focus, scope: scope,
            // Another replaces the pick in place, without reclaiming Play.
            claimKey: TVDetailFocusClaimKey(pageKey: "picker")
        ) { expanded in
            choiceButton(.another, "Another", "die.face.5", expanded, action: another)
            choiceButton(.watchlist, model.isSaved ? "Saved" : "Save for Later",
                         model.isSaved ? "checkmark" : "plus", expanded, action: save)
            if model.canHide {
                choiceButton(.notInterested, "Not interested", "hand.thumbsdown", expanded, action: hide)
            }
            TVDetailCircleButton(
                title: "Filter", systemImage: "line.3.horizontal.decrease",
                isExpanded: expanded == .filter, isFocused: focus == .filter, isPressed: false
            ) {
                Menu {
                    filterItems
                        .disabled(model.isSaving || model.isLoading)
                } label: {
                    TVDetailCircleHitArea()
                }
                .menuStyle(.button)
                .buttonStyle(TVDetailInvisibleControlStyle())
                .focusEffectDisabled()
                .focused($focus, equals: .filter)
                .accessibilityLabel(Text("Filter"))
                .accessibilityValue(Text(verbatim: criteriaLabel))
            }
        }
    }

    private func choiceButton(_ target: TVDetailHeroFocus, _ title: LocalizedStringKey,
                              _ icon: String, _ expanded: TVDetailHeroFocus,
                              action: @escaping () -> Void) -> some View {
        TVDetailCircleButton(
            title: title, systemImage: icon,
            isExpanded: expanded == target, isFocused: focus == target, isPressed: pressed == target
        ) {
            Button(action: action) { TVDetailCircleHitArea() }
                .buttonStyle(TVDetailInvisibleControlStyle { pressed = $0 ? target : nil })
                .focusEffectDisabled()
                .focused($focus, equals: target)
                .accessibilityLabel(Text(title))
        }
        .opacity(target == .watchlist && model.isSaving ? 0.55 : 1)
    }
    #else
    // The hidden navigation bar can disable UIKit's interactive pop.
    // A vertical scroll starting near the edge must stay on this suggestion.
    private func backSwipe(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onEnded { value in
                let rtl = layoutDirection == .rightToLeft
                let start = rtl ? width - value.startLocation.x : value.startLocation.x
                let travel = rtl ? -value.translation.width : value.translation.width
                guard start <= 24, travel >= 64, travel > 2 * abs(value.translation.height) else { return }
                dismiss()
            }
    }

    // Centre the actions between the two possible positions of the fixed
    // Duo Back button so neither orientation lets Play scroll under it.
    private func actionWidth(in width: CGFloat) -> CGFloat {
        guard let corner = duoControlCorner else { return .infinity }
        let clearance = corner.inset + PhoneDuo.stripControlWidth / 2 + PhoneDuo.ControlCorner.buttonSpacing
        return max(0, width - 2 * clearance)
    }

    private func result(_ detail: ItemDetail) -> some View {
        MobileDetailSurface(
            backdropUrl: detail.backdropUrl,
            backdropThumbhash: detail.backdropThumbhash,
            isArtworkGlassEnabled: true
        ) {
            GeometryReader { proxy in
                let viewport = CGSize(
                    width: proxy.size.width + proxy.safeAreaInsets.leading + proxy.safeAreaInsets.trailing,
                    height: proxy.size.height + proxy.safeAreaInsets.top + proxy.safeAreaInsets.bottom
                )
                let tabletHero = UIDevice.current.userInterfaceIdiom == .pad && horizontalSizeClass == .regular
                ScrollView(.vertical, showsIndicators: false) {
                    MobileDetailHero(content: hero(detail)) {
                        VStack(spacing: 14) {
                            Text(verbatim: recommendation)
                                .vividFont(size: 15, weight: .medium)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                            PhoneDetailPrimaryActions {
                                PhonePrimaryPillButton(
                                    icon: "play.fill", title: String(localized: "Play"), action: play, fullWidth: true
                                )
                            } actions: {
                                ChoiceActionRow {
                                    MobileNamedAction(icon: "die.face.5", caption: "Another", announcesState: false, action: another)
                                    MobileNamedAction(
                                        icon: model.isSaved ? "checkmark" : "plus",
                                        isActive: model.isSaved,
                                        caption: model.isSaved ? "Saved" : "Save for Later",
                                        stackedCaption: model.isSaved ? nil : stackedCaption(String(localized: "Save for Later")),
                                        announcesState: false,
                                        action: save
                                    )
                                    .disabled(model.isSaved || model.isSaving)
                                    .opacity(model.isSaving ? 0 : 1)
                                    .overlay {
                                        if model.isSaving { ProgressView().accessibilityLabel(Text("Save for Later")) }
                                    }
                                    if model.canHide {
                                        MobileNamedAction(icon: "hand.thumbsdown", caption: "Not interested",
                                                          stackedCaption: stackedCaption(String(localized: "Not interested")),
                                                          announcesState: false, action: hide)
                                            .disabled(model.isSaving)
                                    }
                                }
                            }
                            .frame(maxWidth: actionWidth(in: proxy.size.width))
                            if model.saveFailed { Text("Couldn't save. Try again") }
                            filterMenu
                        }
                    } underOverview: {
                        EmptyView()
                    }
                    // A single pick has no shelves to scroll through. Let the
                    // iPad blur rise halfway, or the compact title bar finish fading in.
                    .padding(.bottom, tabletHero ? viewport.height / 2 : 40)
                    .frame(minHeight: tabletHero ? nil : viewport.height + MobileScrollChromeMetrics.maximumOffset,
                           alignment: .top)
                }
                .ignoresSafeArea(edges: .top)
                .coordinateSpace(.named("phone-detail-scroll"))
                .reportsDetailScroll(to: scrollState)
                .simultaneousGesture(
                    backSwipe(width: proxy.size.width),
                    isEnabled: UIDevice.current.userInterfaceIdiom == .phone && duoControlCorner == nil
                )
                .id(detail.contentId)
                .environment(\.detailViewportSize, viewport)
            }
        }
    }

    private func stackedCaption(_ label: String) -> String {
        guard let space = label.firstIndex(of: " ") else { return label }
        return label.replacingCharacters(in: space...space, with: "\n")
    }

    // Equal columns keep the buttons still as Save for Later becomes Saved.
    // Larger captions wrap inside their column without moving the icons.
    private struct ChoiceActionRow<Content: View>: View {
        @Environment(\.phoneDetailUsesTVStyle) private var usesTVStyle
        @Environment(\.phoneDetailActionsShareRow) private var sharesRow
        @ViewBuilder let content: () -> Content

        var body: some View {
            if usesTVStyle || sharesRow {
                PhoneLabeledActionRow { content() }
            } else {
                VStack(spacing: 14) {
                    Group(subviews: content()) { buttons in
                        let column = GridItem(.flexible(minimum: 0), spacing: 4, alignment: .top)
                        LazyVGrid(columns: Array(repeating: column, count: buttons.count)) {
                            ForEach(buttons) { button in
                                button.fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .frame(maxWidth: 308)
                    MobileActionRule()
                }
            }
        }
    }

    private func hero(_ detail: ItemDetail) -> MobileHeroContent {
        var content = MobileHeroContent(title: detail.title)
        content.logoUrl = detail.logoUrl
        content.posterUrl = detail.posterUrl
        content.posterThumbhash = detail.posterThumbhash
        content.backdropUrl = detail.backdropUrl
        content.backdropThumbhash = detail.backdropThumbhash
        content.sourceTokens = MobileHeroRules.movieSourceTokens(detail)
        content.ageRating = MobileHeroRules.ageRating(detail)
        content.overview = detail.overview
        content.parallax = true
        content.releaseFacts = MobileHeroRules.releaseFacts(year: detail.year, runtime: model.runtimeMinutes)
        content.factsTokens = content.releaseFacts
        content.headingTokens = [detail.type == "series" ? String(localized: "series.typeLabel", defaultValue: "Series") : String(localized: "Movie")]
        return content
    }
    #endif
}

private extension MovieChoiceSource {
    var label: String {
        switch self {
        case .library: String(localized: "Library")
        case .unwatched: String(localized: "Unwatched")
        case .watchlist: String(localized: "Watchlist")
        case .favourites: String(localized: "Favourites")
        }
    }
}
