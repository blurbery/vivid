import SwiftUI

/// A requestable title with a button to request it, opened from Search.
struct RequestDetailView: View {
    @State private var model: RequestDetailModel

    init(mediaType: RequestMediaType, tmdbId: Int) {
        _model = State(initialValue: RequestDetailModel(mediaType: mediaType, tmdbId: tmdbId))
    }

    var body: some View {
        ZStack {
            if let detail = model.detail {
                RequestDetailContent(model: model, detail: detail)
                    .task(id: model.mayBeInLibrary) { await model.findLibraryTitle() }
            } else if let error = model.error {
                ErrorView(state: error, onRetry: { model.retry() })
                    .vividPageBackground()
            } else {
                #if os(tvOS)
                LoadingView(usesPageBackground: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .vividPageBackground()
                #else
                // Just the loading dots, in the middle of the whole screen,
                // over the black the page's surface starts from.
                MobilePageLoadingDots()
                    .background(Color.black)
                    .ignoresSafeArea()
                #endif
            }
        }
        #if !os(tvOS)
        // The title is in the page's hero, and the artwork runs up under
        // the bar.
        .navigationTitle("")
        .vividNavigationTitleDisplayMode(.inline)
        .vividToolbarColorSchemeDark()
        .vividNavigationBarBackgroundHidden()
        .modifier(MobileTopScrollEdgeModifier())
        #endif
        .task { await model.load() }
        .onChange(of: RequestsEventBus.shared.latest) { _, record in
            guard let record else { return }
            model.handleBroadcast(record)
        }
    }
}

private struct RequestDetailContent: View {
    let model: RequestDetailModel
    let detail: RequestMediaDetail

    private var overview: String? {
        guard let overview = detail.overview, !overview.isEmpty else { return nil }
        return overview
    }

    #if os(tvOS)
    @FocusState private var heroFocus: TVDetailHeroFocus?
    @FocusState private var focusedSeason: Int?
    @Namespace private var scope
    @State private var buttonHadFocus = false
    @State private var claimedFocus = false
    /// The seasons have shown on this page.
    @State private var hadSeasonRow = false
    #endif

    var body: some View {
        #if os(tvOS)
        // The native page a library movie or series has: the pinned title,
        // poster, heading, synopsis, credit line and technical row, with
        // the request button where Play goes and Cast & Crew underneath.
        TVDetailNativeShell(
            backdropUrl: RequestArtworkURL.backdrop(detail.backdropPath),
            backdropThumbhash: nil,
            logoUrl: model.logoURL?.absoluteString,
            title: detail.title,
            pinsLogo: true
        ) { showcase in
            TVDetailHeroPanel(
                layout: .showcase(height: showcase - seasonRoom),
                poster: TVDetailHeroPoster(url: RequestArtworkURL.poster(detail.posterPath), thumbhash: nil),
                // The shell pins the title over the page.
                logo: nil,
                creditLine: credit
            ) {
                TVDetailCompactPrimary(
                    headingTokens: headingTokens,
                    genres: Array((detail.genres ?? []).prefix(2)),
                    contentRating: TVHeroMetadata.contentRating(detail.contentRating),
                    overview: overview,
                    // The synopsis can't take focus before the button has.
                    synopsisEnabled: buttonHadFocus,
                    focus: $heroFocus
                )
            } summary: {
                TVDetailTechnicalRow(
                    releaseFacts: TVHeroMetadata.releaseFacts(
                        year: detail.year, runtime: detail.mediaType == .series ? nil : detail.runtime),
                    badges: [],
                    tmdbScore: detail.voteAverage.flatMap { $0 > 0 ? $0 : nil }
                )
            } actions: {
                actionRow
            }
            .padding(.bottom, seasonRoom)
            .overlay(alignment: .bottom) { seasonRow }
        } shelves: {
            if showsCastAndCrew {
                TVDetailSection(title: "Cast & Crew") {
                    // Request sources don't say who a person is in the
                    // library, so a card opens nothing.
                    TVCastAndCrewRail(cast: cast, crew: railCrew, onSelectPerson: { _ in }, opensPeople: false)
                }
            }
        }
        .focusScope(scope)
        .defaultFocus($heroFocus, .play, priority: .userInitiated)
        .onChange(of: heroFocus) { _, focus in
            if focus == .play { buttonHadFocus = true }
        }
        .onChange(of: offersSeasons, initial: true) { _, offers in
            if offers {
                hadSeasonRow = true
            } else if focusedSeason != nil {
                // The seasons are going, as when another screen's request
                // covered them. Focus on one moves to the button first.
                heroFocus = .play
            }
        }
        .onAppear {
            // The page opens on the button, once, even if the system would
            // pick a cast card.
            guard !claimedFocus else { return }
            claimedFocus = true
            if heroFocus != .play { heroFocus = .play }
        }
        #else
        // The same page a library movie or series has: its artwork hero,
        // pills, rating row, synopsis, credit line and Cast & Crew rail,
        // with the request button where Play goes.
        MobileDetailSurface(backdropUrl: backdropUrl, backdropThumbhash: nil, isArtworkGlassEnabled: true) {
            GeometryReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: PhoneDuo.usesPhoneDetailLayout(horizontalSizeClass) ? 32 : 16) {
                        MobileDetailHero(content: heroContent) {
                            actions
                        } underOverview: {
                            EmptyView()
                        }
                        if showsCastAndCrew {
                            // Request sources don't say who a person is in
                            // the library, so the cards aren't buttons.
                            MobileCastCrewSection(cast: cast, crew: railCrew, onSelectPerson: { _ in }, opensPeople: false)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(.bottom, 40)
                }
                .ignoresSafeArea(edges: .top)
                .coordinateSpace(.named("phone-detail-scroll"))
                .environment(\.detailViewportSize, CGSize(
                    width: proxy.size.width + proxy.safeAreaInsets.leading + proxy.safeAreaInsets.trailing,
                    height: proxy.size.height + proxy.safeAreaInsets.top + proxy.safeAreaInsets.bottom
                ))
            }
        }
        #endif
    }

    #if os(tvOS)
    /// The kind of title, then a series' seasons.
    private var headingTokens: [String] {
        var tokens = [detail.mediaType.displayName]
        if detail.mediaType == .series, let seasons = detail.numberOfSeasons, seasons > 0 {
            tokens.append(String(localized: "\(seasons) Seasons"))
        }
        return tokens
    }

    private var actionRow: some View {
        HStack(spacing: 24) {
            RequestPrimaryButton(model: model, focus: $heroFocus, scope: scope)
            if let message = model.actionMessage {
                Text(message)
                    .font(.vividCaption)
                    .foregroundStyle(Color.vividSecondaryText)
            } else if model.primaryAction == .request {
                Text("Reviewed by your server admin")
                    .font(.vividSmall)
                    .foregroundStyle(Color.vividSecondaryText.opacity(0.7))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
        // Up at the top of the page must never act as Back.
        .onMoveCommand { _ in }
    }

    /// Whether the seasons show under the button, to choose from.
    private var offersSeasons: Bool {
        model.primaryAction == .request && !model.seasons.isEmpty
    }

    private static let seasonRowHeight: CGFloat = 52
    private static let seasonRowMargins = EdgeInsets(
        top: 0,
        leading: TVDetailHeroLayout.horizontalInset + TVDetailHeroLayout.posterInset,
        bottom: 0,
        trailing: TVDetailHeroLayout.horizontalInset
    )

    /// Kept clear at the bottom of the hero for the seasons. It stays while
    /// a request is sent and after, so the page doesn't move when they go.
    private var seasonRoom: CGFloat {
        offersSeasons || hadSeasonRow ? Self.seasonRowHeight + 8 : 0
    }

    /// A series' seasons under the request button, in the season page's
    /// chips. As on iPhone they all start chosen.
    @ViewBuilder
    private var seasonRow: some View {
        // A chip with focus stays until the button has it.
        if offersSeasons || focusedSeason != nil {
            ScrollView(.horizontal) {
                HStack(spacing: 14) {
                    ForEach(model.seasons) { season in
                        seasonChip(season)
                    }
                }
                .frame(height: Self.seasonRowHeight)
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            // The first season lines up with the button.
            .contentMargins(.horizontal, Self.seasonRowMargins, for: .scrollContent)
            .focusSection()
        }
    }

    /// A season that can't be chosen stays focusable, dimmed, and ignores
    /// Select: a disabled one couldn't be read, and would drop focus if it
    /// was taken while focused.
    private func seasonChip(_ season: RequestMediaSeason) -> some View {
        let isChosen = model.selectedSeasons.contains(season.seasonNumber)
        let mark = seasonMark(season, isChosen: isChosen)
        return Button {
            model.toggleSeason(season.seasonNumber)
        } label: {
            // As wide as it is when chosen, so a press never moves the rest.
            seasonLabel(season, mark: mark ?? "plus", isChosen: true)
                .hidden()
                .overlay { seasonLabel(season, mark: mark, isChosen: isChosen) }
        }
        .buttonStyle(TVRequestSeasonChipStyle(isChosen: isChosen, isAvailable: season.isRequestable))
        .focused($focusedSeason, equals: season.seasonNumber)
        .accessibilityLabel(Text("Season \(String(season.seasonNumber))"))
        // Says why a season can't be chosen, which nothing else does here:
        // the button isn't disabled.
        .accessibilityValue(Text(verbatim: unavailableState(season)))
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    private func unavailableState(_ season: RequestMediaSeason) -> String {
        let state = seasonState(season)
        return state.isEmpty && !season.isRequestable ? String(localized: "Unavailable") : state
    }

    private func seasonLabel(_ season: RequestMediaSeason, mark: String?, isChosen: Bool) -> some View {
        HStack(spacing: 8) {
            Text("Season \(String(season.seasonNumber))")
                .font(.system(size: 20, weight: isChosen ? .semibold : .medium))
            if let mark {
                Image(systemName: mark)
                    .font(.system(size: 16, weight: .bold))
            }
        }
        .fixedSize()
    }
    #else
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var backdropUrl: String? {
        RequestArtworkURL.backdrop(detail.backdropPath)
    }

    private var heroContent: MobileHeroContent {
        var content = MobileHeroContent(title: detail.title)
        content.logoUrl = model.logoURL?.absoluteString
        content.posterUrl = RequestArtworkURL.poster(detail.posterPath)
        content.backdropUrl = backdropUrl
        content.sourceTokens = [(detail.genres ?? []).prefix(3).joined(separator: ", ")].filter { !$0.isEmpty }
        if let rating = detail.contentRating, !rating.isEmpty {
            content.ageRating = rating
        }
        content.overview = overview
        content.credit = credit
        content.factsTokens = facts
        content.parallax = true
        if let score = detail.voteAverage, score > 0 {
            content.tmdbScore = score
        }
        // iPad's hero shows these in place of the pills.
        content.headingTokens = [detail.mediaType.displayName]
        if detail.mediaType == .series, let seasons = detail.numberOfSeasons, seasons > 0 {
            content.headingTokens.append(String(localized: "\(seasons) Seasons"))
        }
        content.releaseFacts = MobileHeroRules.releaseFacts(
            year: detail.year, runtime: detail.mediaType == .series ? nil : detail.runtime)
        return content
    }

    /// The year, then a series' seasons or a movie's running time.
    private var facts: [String] {
        var tokens: [String] = []
        if let year = detail.year, year > 0 {
            tokens.append(String(year))
        }
        if detail.mediaType == .series {
            if let seasons = detail.numberOfSeasons, seasons > 0 {
                tokens.append(String(localized: "\(seasons) Seasons"))
            }
        } else if let runtime = detail.runtime, runtime > 0 {
            tokens.append(runtime >= 60
                ? String(localized: "\(runtime / 60)h \(runtime % 60)m")
                : String(localized: "\(runtime) min"))
        }
        return tokens
    }

    /// A series' seasons under the request button, to choose which to ask
    /// for. They all start chosen. A season the library already has, or one
    /// already requested, shows as that and can't be chosen.
    private var seasonChips: some View {
        // Every season shows, however many: they wrap onto centred lines.
        FlowLayout(spacing: 8, centresLines: !usesLeadingHero) {
            ForEach(model.seasons) { season in
                seasonChip(season)
            }
        }
        .frame(maxWidth: .infinity, alignment: usesLeadingHero ? .leading : .center)
        .padding(.top, 4)
    }
    #endif

    /// Why a season can't be chosen, in the request badges' words.
    private func seasonState(_ season: RequestMediaSeason) -> String {
        if season.requested {
            return (season.requestApproved == true ? RequestBadge.onTheWay : RequestBadge.pending).label
        }
        return season.availability == .available ? RequestBadge.inLibrary.label : ""
    }

    private func seasonMark(_ season: RequestMediaSeason, isChosen: Bool) -> String? {
        if season.requested { return "clock" }
        // A season the library has only part of, which Seerr won't take a
        // request for, is unmarked and can't be chosen.
        if !season.isRequestable { return season.availability == .available ? "checkmark" : nil }
        return isChosen ? "plus" : nil
    }

    #if !os(tvOS)
    private func seasonChip(_ season: RequestMediaSeason) -> some View {
        let isChosen = model.selectedSeasons.contains(season.seasonNumber)
        let number = String(season.seasonNumber)
        return Button {
            model.toggleSeason(season.seasonNumber)
        } label: {
            HStack(spacing: 5) {
                Text(verbatim: "S" + number)
                    .vividFont(size: 14, weight: .semibold)
                // A plus on a season the request will ask for, a tick on
                // one the library has, a clock on one already asked for.
                if let mark = seasonMark(season, isChosen: isChosen) {
                    Image(systemName: mark)
                        .vividFont(size: 11, weight: .bold)
                }
            }
            .foregroundStyle(isChosen ? Color.black : Color.white.opacity(season.isRequestable ? 1 : 0.5))
            .padding(.horizontal, 14)
            .frame(height: 38)
            // The app's glass, with the white fill a chosen tab has.
            .background { if isChosen { Capsule().fill(Color.white) } }
            .vividGlass(in: Capsule(), interactive: true)
            .contentShape(Capsule())
        }
        .plainOrDuoPressButtonStyle()
        .disabled(!season.isRequestable)
        .accessibilityLabel(Text("Season \(number)"))
        // Says why a season can't be chosen.
        .accessibilityValue(Text(verbatim: seasonState(season)))
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    /// iPad's hero lines everything up on its leading edge, so the button
    /// and the seasons under it do too. Elsewhere they're centred.
    private var usesLeadingHero: Bool {
        UIDevice.current.userInterfaceIdiom == .pad && horizontalSizeClass == .regular
    }

    private var actions: some View {
        VStack(alignment: usesLeadingHero ? .leading : .center, spacing: 12) {
            RequestPrimaryButton(model: model)
            if model.primaryAction == .request, !model.seasons.isEmpty {
                seasonChips
            }
            if let message = model.actionMessage {
                Text(message)
                    .vividFont(.caption)
                    .foregroundStyle(Color.vividSecondaryText)
                    .multilineTextAlignment(.center)
            }
        }
    }
    #endif

    /// A movie names its director and a series its leading cast, as their
    /// library pages do.
    private var credit: String? {
        if detail.mediaType != .series, let director = detail.director, !director.isEmpty {
            return String(localized: "Directed by \(director)")
        }
        let names = cast.prefix(3).map(\.name)
        guard detail.mediaType == .series, !names.isEmpty else { return nil }
        return String(localized: "Starring \(names.joined(separator: ", "))")
    }

    /// The crew worth a card: those with a photo. Request sources send the
    /// director, writers and creators as names only so far, and a row of
    /// grey placeholders says less than the credit line does.
    private var railCrew: [CrewMember] {
        crew.filter { $0.photoUrl?.isEmpty == false }
    }

    /// The rail shows when someone in it has a face: a long-running series
    /// whose source sends no cast, only its creators' names, has none.
    private var showsCastAndCrew: Bool {
        !railCrew.isEmpty || cast.contains { $0.photoUrl?.isEmpty == false }
    }

    private var cast: [CastMember] {
        (detail.cast ?? []).map { member in
            CastMember(
                name: member.name, character: member.character, order: member.order, personId: nil,
                tmdbId: nil, tvdbId: nil, imdbId: nil,
                photoUrl: RequestArtworkURL.profile(member.profilePath), photoThumbhash: nil)
        }
    }

    /// The director, then the writers, then a series' creators, for the
    /// Cast & Crew rail's first groups.
    private var crew: [CrewMember] {
        func member(_ name: String, job: String) -> CrewMember {
            CrewMember(
                name: name, job: job, personId: nil, tmdbId: nil, tvdbId: nil, imdbId: nil,
                photoUrl: nil, photoThumbhash: nil)
        }
        var crew: [CrewMember] = []
        if let director = detail.director, !director.isEmpty {
            crew.append(member(director, job: "Director"))
        }
        crew += (detail.writers ?? []).map { member($0, job: "Writer") }
        crew += (detail.creators ?? []).map { member($0, job: "Creator") }
        return crew
    }
}

#if os(tvOS)
/// The season page's chip (`TVSeasonChipRow`), dimmed and still under a
/// press when its season can't be chosen.
private struct TVRequestSeasonChipStyle: ButtonStyle {
    let isChosen: Bool
    let isAvailable: Bool

    func makeBody(configuration: Configuration) -> some View {
        TVRequestSeasonChipBody(configuration: configuration, isChosen: isChosen, isAvailable: isAvailable)
    }
}

private struct TVRequestSeasonChipBody: View {
    let configuration: ButtonStyleConfiguration
    let isChosen: Bool
    let isAvailable: Bool

    @Environment(\.isFocused) private var isFocused

    private var isPressed: Bool { configuration.isPressed && isAvailable }

    var body: some View {
        configuration.label
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .foregroundStyle((isFocused ? Color.black : Color.white).opacity(isAvailable ? 1 : 0.5))
            .background {
                // Separate capsules, so a focus change cross-fades them
                // rather than tweening one colour.
                if isFocused {
                    Capsule().fill(Color.white)
                } else {
                    Capsule().fill(Color.white.opacity(isChosen ? 0.20 : 0.05))
                }
            }
            .scaleEffect((isFocused ? 1.04 : 1) * (isPressed ? 0.97 : 1))
            .focusEffectDisabled()
            .animation(.easeOut(duration: VividTheme.fastDuration), value: isFocused)
            .animation(.easeOut(duration: VividTheme.fastDuration), value: isPressed)
    }
}
#endif

/// The request page's main button. It stays one button while it moves from
/// request to requesting to the resulting state, so focus never jumps.
private struct RequestPrimaryButton: View {
    let model: RequestDetailModel

    #if os(tvOS)
    var focus: FocusState<TVDetailHeroFocus?>.Binding
    let scope: Namespace.ID
    @State private var isPressed = false
    #else
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    @Environment(AppRouter.self) private var router

    private func activate() {
        if let id = model.libraryID {
            router.presentItemDetail(contentId: id)
        } else {
            model.requestTapped()
        }
    }

    private var action: RequestPrimaryAction { model.primaryAction }
    private var isInteractive: Bool { model.libraryID != nil || (action == .request && model.hasSeasonsToRequest) }

    private var title: String {
        switch action {
        case .loading, .request:
            model.mediaType == .series ? String(localized: "Request Series") : String(localized: "Request Movie")
        case .submitting:
            String(localized: "Requesting…")
        case .status(let badge):
            model.libraryID == nil ? Self.title(for: badge) : String(localized: "Open in Library")
        }
    }

    private static func title(for badge: RequestBadge) -> String {
        switch badge {
        case .pending:
            String(localized: "Requested · Pending")
        case .onTheWay:
            String(localized: "On the way")
        case .inLibrary:
            String(localized: "In your library")
        case .needsAttention(let reason):
            if let copy = RequestReasonText.text(for: reason) {
                String(localized: "Declined · \(copy)")
            } else {
                String(localized: "Needs attention")
            }
        case .unavailable(let reason):
            RequestReasonText.text(for: reason) ?? String(localized: "Unavailable")
        }
    }

    private var symbol: String {
        switch action {
        case .loading, .request: "plus"
        case .submitting: "arrow.up.circle"
        case .status where model.libraryID != nil: "checkmark.circle.fill"
        case .status(let badge):
            switch badge {
            case .pending: "clock"
            case .onTheWay: "arrow.down.circle"
            case .inLibrary: "checkmark.circle.fill"
            case .needsAttention: "exclamationmark.triangle"
            case .unavailable: "xmark.circle"
            }
        }
    }

    #if os(tvOS)
    /// The detail page's Play button, kept wide and made as wide as its
    /// title needs. It stays focusable in every state (a disabled control
    /// can't hold focus).
    var body: some View {
        TVDetailExpandingButton(
            systemImage: symbol,
            isExpanded: true,
            isFocused: focus.wrappedValue == .play,
            isPressed: isPressed,
            // Dimmed too when the source rules every season out, since
            // Select would then send nothing.
            isEnabled: action != .loading && action != .submitting
                && (action != .request || model.hasSeasonsToRequest),
            expandedWidth: width
        ) {
            Text(verbatim: title)
        } control: {
            Button {
                activate()
            } label: {
                TVDetailCircleHitArea()
            }
            .buttonStyle(TVDetailInvisibleControlStyle { isPressed = isInteractive && $0 })
            .focusEffectDisabled()
            .focused(focus, equals: .play)
            .prefersDefaultFocus(true, in: scope)
            .accessibilityLabel(title)
        }
    }

    /// Play's width, or more when the title is longer than Play's label.
    private var width: CGFloat {
        typealias Layout = TVDetailActionRowLayout
        let font = UIFont.systemFont(ofSize: 29, weight: .semibold)
        let text = (title as NSString).size(withAttributes: [.font: font]).width.rounded(.up)
        let chrome = Layout.expandedWidth - Layout.labelWidth
        return min(max(Layout.expandedWidth, text + chrome + 8), 760)
    }
    #else
    /// The detail page's glass Play button on every iPhone and iPad,
    /// including in iPad's hero. It fills the width on a narrow page and is
    /// as wide as its title on a wide one, where Play shares its row.
    var body: some View {
        PhonePrimaryPillButton(
            icon: symbol,
            title: title,
            action: activate,
            fullWidth: horizontalSizeClass != .regular
        )
        .environment(\.phoneDetailUsesTVStyle, false)
        .disabled(!isInteractive)
        .animation(.easeOut(duration: 0.15), value: isInteractive)
    }
    #endif
}
