import SwiftUI

#if !os(tvOS)
/// Where a detail page's people and titles lead.
struct MobileDetailNavigation {
    let openPerson: (String) -> Void
    let openItem: (String) -> Void
}

/// An iPhone or iPad detail page: loads the item, shows the page for its
/// type under the close or back control, and handles playing, reloading
/// after playback, and the offline and unreachable-server prompts.
struct MobileDetailPage: View {
    let contentId: String
    let onClose: (() -> Void)?
    let resumeContext: AppRouter.ItemDetailResumeContext?

    @State private var session = MobileDetailSession()
    @State private var scrollState = PhoneDetailScrollState()
    @State private var reveals = EpisodeReveals()
    /// False while another page covers this one, which loads again when it's
    /// back.
    @State private var isShowing = false
    @State private var returnRefresh: Task<Void, Never>?
    @AppStorage(TVDetailExtrasStyle.storageKey) private var extrasStyle = TVDetailExtrasStyle.defaultValue
    @Environment(AppRouter.self) private var router
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        let model = session.model
        pageContent
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .environment(\.openSubtitleDetailContext, subtitleContext)
            .environment(\.seasonWatchedAction, { seasonId, played in
                await model.setSeasonWatched(contentId: seasonId, played: played)
            })
            .environment(\.mobileEpisodeWatchedAction, { episodeId, played in
                await model.setEpisodeWatched(contentId: episodeId, played: played)
            })
            .environment(session)
            .environment(reveals)
            .mobileQueueSheet { entry, pickedAt in
                PlaybackQueue.shared.present(entry, router: router, viewerStart: pickedAt)
                if router.presentedPlayer?.contentId == entry.contentId {
                    session.refreshesWhenPlayerCloses = true
                }
            }
            .background(Color.vividBackground.ignoresSafeArea())
            .tint(.white)
            .vividNavigationTitleDisplayMode(.inline)
            .vividNavigationBarBackgroundHidden()
            .toolbar(.hidden, for: .navigationBar)
            .overlay(alignment: .top) {
                topChrome
            }
            .measuresDetailList(isEnabled: showsList, joinsTitleBar: isScrollGlassEnabled && !PhoneDuo.isDuo)
            .modifier(WhereToWatchPresenter(contentID: contentId, session: session))
            .task(id: contentId) {
                await session.load(contentId: contentId, resumeContext: resumeContext, scrollState: scrollState)
            }
            .loadsUpcomingEpisodes(model)
            .themeMusicClaim(session.model.detail.map { ThemeMusicItem($0) })
            .onChange(of: router.presentedPlayer?.id) { previous, current in
                guard previous != nil, current == nil, session.refreshesWhenPlayerCloses else { return }
                session.refreshesWhenPlayerCloses = false
                Task {
                    await session.reload(contentId: contentId)
                    session.movieAudioIndex = nil
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .playbackProgressDidCommit)) { notification in
                guard let event = notification.object as? PlaybackProgressCommittedEvent,
                      event.contentIds.contains(contentId) else { return }
                Task { await session.playbackDidCommit(event, contentId: contentId) }
            }
            .alert(
                "Downloaded on This Device",
                isPresented: Binding(
                    get: { session.pendingOffline != nil },
                    set: { if !$0 { session.pendingOffline = nil } }
                ),
                presenting: session.pendingOffline
            ) { choice in
                Button(choice.label) { session.playOffline(choice, router: router) }
                Button("Stream from Server") { session.stream(choice.request, router: router) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Play the copy saved on this device, or stream from the server.")
            }
            .alert(
                "Can't Reach Server",
                isPresented: Binding(
                    get: { session.pendingUnreachable != nil },
                    set: { if !$0 { session.pendingUnreachable = nil } }
                ),
                presenting: session.pendingUnreachable
            ) { request in
                Button("Try Anyway") {
                    Task { _ = await ConnectionMonitor.shared.probeServer() }
                    session.stream(request, router: router)
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                if ConnectionMonitor.shared.isDeviceOnline {
                    Text("Streaming needs a connection to your server, which isn't responding right now. Downloaded titles can still be played.")
                } else {
                    Text("You're offline. Connect to a network to stream, or play a downloaded title.")
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .titlePagesShouldRefresh)) { notification in
                // An Undo names its title, which can be an episode of this
                // one. An answer already on its way can still have the mark.
                if notification.object != nil { session.refreshesOnceLoaded = true }
                refreshAfterReturn()
            }
            .onAppear { isShowing = true }
            .onDisappear {
                isShowing = false
                returnRefresh?.cancel()
                model.stopEpisodePagePrefetch()
            }
    }

    /// The title can have been watched on another device while Vivid was in
    /// the background, so Resume needs its new position.
    private func refreshAfterReturn() {
        session.model.currentSeasonPages.removeAll()
        guard isShowing else { return }
        guard router.presentedPlayer == nil else {
            session.refreshesWhenPlayerCloses = true
            return
        }
        returnRefresh?.cancel()
        returnRefresh = Task { await session.refreshAfterReturn(contentId: contentId) }
    }

    @ViewBuilder
    private var pageContent: some View {
        if let detail = session.model.detail {
            switch detail.type {
            case "season":
                MobileSeasonPage(contentId: contentId, detail: detail, session: session, navigation: navigation)
            case "series":
                MobileSeriesPage(
                    contentId: contentId,
                    detail: detail,
                    session: session,
                    scrollState: scrollState,
                    navigation: navigation
                )
            default:
                MobileMoviePage(
                    contentId: contentId,
                    detail: detail,
                    session: session,
                    scrollState: scrollState,
                    navigation: navigation
                )
            }
        } else if let error = session.model.error {
            ErrorView(state: error) {
                Task { await session.model.loadDetail(contentId: contentId) }
            }
            .offeringDownload(downloadedCopyAction)
        } else {
            MobilePageLoadingDots()
        }
    }

    /// Plays the copy of the title that couldn't load, if there is one.
    private var downloadedCopyAction: (() -> Void)? {
        guard let copy = session.copyForFailedPage(contentId: contentId, resumeContext: resumeContext) else { return nil }
        let session = session
        let router = router
        return { session.playCopy(copy, router: router) }
    }

    private var navigation: MobileDetailNavigation {
        let router = router
        return MobileDetailNavigation(
            openPerson: { personId in
                guard let id = Int(personId) else { return }
                router.navigate(to: .personDetail(personId: id))
            },
            openItem: { itemId in
                router.navigate(to: .itemDetail(contentId: itemId))
            }
        )
    }

    // MARK: Top controls

    private var topChrome: some View {
        let control = leadingControl
        return PhoneDetailTopChrome(
            title: session.model.detail?.title ?? "",
            isScrollGlassEnabled: isScrollGlassEnabled,
            pageDrawsGlass: showsList,
            scrollState: scrollState,
            leadingSystemName: control?.systemName,
            leadingAccessibilityLabel: control?.label,
            onLeadingTap: control?.action ?? {}
        ) {
            // Only once the page has its details. The close or back control
            // keeps its place either way.
            if let detail = session.model.detail, MobileDetailDownloadControl.offers(type: detail.type) {
                MobileDetailTopControl(detail: detail, session: session)
                    // The page's tint, which the download sheets take from
                    // the control that opens them.
                    .tint(.white)
            }
        }
    }

    /// Close on the cover's first page, Back on pages pushed inside it.
    private var leadingControl: (systemName: String, label: String, action: () -> Void)? {
        if let onClose {
            return ("xmark", String(localized: "Close details"), onClose)
        }
        if !router.itemDetailPath.isEmpty {
            let router = router
            return ("chevron.left", String(localized: "Back"), {
                if !router.itemDetailPath.isEmpty {
                    router.itemDetailPath.removeLast()
                }
            })
        }
        return nil
    }

    /// The glass title bar is for iPhone movie and series pages.
    private var isScrollGlassEnabled: Bool {
        guard UIDevice.current.userInterfaceIdiom == .phone,
              PhoneDuo.usesPhoneDetailLayout(horizontalSizeClass),
              let type = session.model.detail?.type else { return false }
        return VividMediaType.isMovieLibrary(type) || VividMediaType.isSeries(type)
    }

    /// Movie and series pages follow Episodes & Extras. Season and episode
    /// pages keep their own layout.
    private var showsList: Bool {
        guard extrasStyle == .list, let type = session.model.detail?.type else { return false }
        return type == "movie" || type == "series"
    }

    // MARK: Subtitles

    /// What the subtitle sheet searches for: the next episode on series and
    /// season pages, otherwise the movie or episode itself.
    private var subtitleContext: OpenSubtitlePlaybackContext? {
        if let next = session.nextUpDetail, !session.isLoadingNextUp {
            return OpenSubtitlePlaybackContext(
                contentID: next.contentId,
                generation: 0,
                query: OpenSubtitleQuery(
                    title: next.seriesTitle ?? next.title,
                    type: next.type,
                    season: next.seasonNumber,
                    episode: next.episodeNumber
                )
            )
        }
        guard let detail = session.model.detail, detail.type == "movie" || detail.type == "episode" else { return nil }
        let title = detail.type == "episode" ? (detail.seriesTitle ?? detail.title) : detail.title
        return OpenSubtitlePlaybackContext(
            contentID: detail.contentId,
            generation: 0,
            query: OpenSubtitleQuery(
                title: title,
                type: detail.type,
                season: detail.seasonNumber,
                episode: detail.episodeNumber
            )
        )
    }
}

/// The controls, menus and buttons the three page types share.
enum MobileDetailControls {
    /// "S1 E2" under a resuming Play button.
    static func episodeCode(season: Int, episode: Int) -> String {
        String(
            localized: "S\(String(season)) E\(String(episode))",
            comment: "Spaced episode code with zero-padded season and episode numbers, e.g. S01 E02"
        )
    }

    static func resumeProgress(for episode: EpisodeListItem?, position: Double?) -> ResumePresentation? {
        guard let episode else { return nil }
        return ResumePresentation(
            position: position,
            duration: episode.userData?.durationSeconds,
            episodeLabel: episodeCode(season: episode.seasonNumber, episode: episode.episodeNumber)
        )
    }
}

/// The Favourite button used in every page's More menu.
struct MobileFavoriteMenuButton: View {
    let isFavorite: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            if isFavorite {
                Label("Remove from Favourites", systemImage: "heart.fill")
            } else {
                Label("Add to Favourites", systemImage: "heart")
            }
        }
    }
}

/// "Mark Season 2 as Watched" for the season that's showing.
struct MobileSeasonWatchedButton: View {
    let season: Season
    let toggle: () -> Void

    var body: some View {
        let name = season.downloadDisplayName
        if season.userData?.played == true {
            Button("Mark \(name) as Unwatched", action: toggle)
        } else {
            Button("Mark \(name) as Watched", action: toggle)
        }
    }
}
#endif
