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
    #endif

    private enum Action { case another, save, restart, play, retry }

    private struct Criteria: Equatable {
        let source: MovieChoiceSource
        let minutes: Int?
        let genre: String?
    }

    private var criteria: Criteria {
        Criteria(source: model.source, minutes: model.minutes, genre: model.genre)
    }

    var body: some View {
        ZStack {
            if let detail = model.detail {
                result(detail)
                    .overlay {
                        if model.isLoading { ProgressView().allowsHitTesting(false) }
                    }
            } else if !started || model.isLoading {
                ProgressView()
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
        .task(id: criteria) {
            action = nil
            started = true
            await model.start()
        }
        .task(id: action) {
            guard let action else { return }
            switch action {
            case .another: await model.another()
            case .save: await model.save()
            case .retry: await model.retry()
            case .restart: await model.restart()
            case .play: await model.play(router: router)
            }
            if !Task.isCancelled { self.action = nil }
        }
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

    private var filterMenu: some View {
        @Bindable var model = model
        return Menu {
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
            if !model.genres.isEmpty || model.genre != nil {
                Picker("Genre", selection: $model.genre) {
                    Text("Any").tag(nil as String?)
                    ForEach(model.genres, id: \.self) { genre in
                        Text(verbatim: genre).tag(Optional(genre))
                    }
                }
                .pickerStyle(.menu)
            }
            Button("Clear filters") {
                model.minutes = nil
                model.genre = nil
                model.source = .library
            }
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

    private var criteriaLabel: String {
        var parts = [model.source.label]
        if let minutes = model.minutes { parts.append(String(localized: "Up to \(minutes) minutes")) }
        if let genre = model.genre { parts.append(genre) }
        return parts.joined(separator: " · ")
    }

    private func play() {
        guard !model.isLoading, action == nil else { return }
        action = .play
    }

    private func another() {
        guard !model.isLoading, action == nil else { return }
        action = .another
    }

    private func save() {
        guard !model.isLoading, !model.isSaved, action == nil else { return }
        action = .save
    }

    #if os(tvOS)
    private func result(_ detail: ItemDetail) -> some View {
        TVDetailStandardSurface(backdropUrl: detail.backdropUrl) {
            TVDetailHeroPanel(
                layout: .standard(clipsToHeight: false, metadataRows: 1),
                backdropUrl: detail.backdropUrl ?? detail.posterUrl,
                backdropThumbhash: detail.backdropUrl == nil ? detail.posterThumbhash : detail.backdropThumbhash,
                creditLine: nil
            ) {
                TVDetailStandardPrimary(
                    treatment: .logo(url: detail.logoUrl, title: detail.title),
                    metadata: TVDetailMetadataSlots(
                        separatesSourceRow: false,
                        sourceTokens: TVHeroMetadata.genreTokens(detail),
                        facts: TVHeroMetadata.releaseFacts(year: detail.year, runtime: model.runtimeMinutes),
                        contentRating: TVHeroMetadata.contentRating(detail)
                    ),
                    overview: detail.overview,
                    synopsisEnabled: true,
                    focus: $focus
                )
            } summary: {
                if model.saveFailed { Text("Couldn't save. Try again") }
            } actions: {
                HStack(spacing: 18) {
                    Button(action: play) { Label("Play", systemImage: "play.fill") }
                        .buttonStyle(TVPillButtonStyle(kind: .primary))
                        .focused($focus, equals: .play)
                    Button(action: another) { Label("Another", systemImage: "die.face.5") }
                        .buttonStyle(TVPillButtonStyle(kind: .secondary))
                    Button(action: save) {
                        if model.isSaving {
                            ProgressView().accessibilityLabel(Text("Save for Later"))
                        } else if model.isSaved {
                            Label("Saved", systemImage: "checkmark")
                        } else {
                            Label("Save for Later", systemImage: "plus")
                        }
                    }
                    .buttonStyle(TVPillButtonStyle(kind: .secondary))
                    filterMenu
                }
                .font(.system(size: 28, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            }
        }
        .defaultFocus($focus, .play, priority: .userInitiated)
        .onPlayPauseCommand(perform: play)
    }
    #else
    private func result(_ detail: ItemDetail) -> some View {
        MobileDetailSurface(
            backdropUrl: detail.backdropUrl,
            backdropThumbhash: detail.backdropThumbhash,
            isArtworkGlassEnabled: true
        ) {
            GeometryReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    MobileDetailHero(content: hero(detail)) {
                        VStack(spacing: 14) {
                            PhoneDetailPrimaryActions {
                                PhonePrimaryPillButton(
                                    icon: "play.fill", title: String(localized: "Play"), action: play, fullWidth: true
                                )
                            } actions: {
                                PhoneLabeledActionRow {
                                    MobileNamedAction(icon: "die.face.5", caption: "Another", announcesState: false, action: another)
                                    MobileNamedAction(
                                        icon: model.isSaved ? "checkmark" : "plus",
                                        isActive: model.isSaved,
                                        caption: model.isSaved ? "Saved" : "Save for Later",
                                        announcesState: false,
                                        action: save
                                    )
                                    .disabled(model.isSaved || model.isSaving)
                                    .opacity(model.isSaving ? 0 : 1)
                                    .overlay {
                                        if model.isSaving { ProgressView().accessibilityLabel(Text("Save for Later")) }
                                    }
                                }
                            }
                            if model.saveFailed { Text("Couldn't save. Try again") }
                            filterMenu
                        }
                    } underOverview: {
                        EmptyView()
                    }
                    .padding(.bottom, 40)
                }
                .coordinateSpace(.named("phone-detail-scroll"))
                .id(detail.contentId)
                .environment(\.detailViewportSize, CGSize(
                    width: proxy.size.width + proxy.safeAreaInsets.leading + proxy.safeAreaInsets.trailing,
                    height: proxy.size.height + proxy.safeAreaInsets.top + proxy.safeAreaInsets.bottom
                ))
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
        content.releaseFacts = MobileHeroRules.releaseFacts(year: detail.year, runtime: model.runtimeMinutes)
        content.factsTokens = content.releaseFacts
        content.headingTokens = [String(localized: "Movie")]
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
