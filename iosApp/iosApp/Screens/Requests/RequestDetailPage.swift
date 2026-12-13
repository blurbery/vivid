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
            } else if let error = model.error {
                ErrorView(state: error, onRetry: { model.retry() })
                    .vividPageBackground()
            } else {
                LoadingView(usesPageBackground: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .vividPageBackground()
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

    private var metaLine: String { RequestMetaLine.text(for: detail) }

    private var overview: String? {
        guard let overview = detail.overview, !overview.isEmpty else { return nil }
        return overview
    }

    var body: some View {
        #if os(tvOS)
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 40) {
                Spacer(minLength: 240)
                VStack(alignment: .leading, spacing: 18) {
                    Text(eyebrow)
                        .font(.system(size: 24, weight: .bold, design: .monospaced))
                        .tracking(3)
                        .foregroundStyle(Color.vividSecondaryText)
                    Text(detail.title)
                        .font(.system(size: 68, weight: .heavy))
                        .foregroundStyle(Color.vividOnSurface)
                        .lineLimit(2)
                    Text(metaLine)
                        .font(.vividCaption)
                        .foregroundStyle(Color.vividSecondaryText)
                        .lineLimit(1)
                    if let overview {
                        Text(overview)
                            .font(.vividBody)
                            .foregroundStyle(Color.vividSecondaryText)
                            .lineLimit(3)
                            .frame(maxWidth: 980, alignment: .leading)
                    }
                }
                HStack(spacing: 24) {
                    RequestPrimaryButton(model: model)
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
                .focusSection()
            }
            .padding(.horizontal, 80)
        }
        .vividPageBackground()
        .background(alignment: .top) {
            backdrop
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
                        if CastCrewGrouping.hasPeople(cast: cast, crew: crew) {
                            // Request sources don't say who a person is in
                            // the library, so a card opens nothing.
                            MobileCastCrewSection(cast: cast, crew: crew, onSelectPerson: { _ in })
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
    private var eyebrow: String {
        var parts = [
            String(localized: "REQUEST", comment: "Eyebrow above a requestable title on Apple TV"),
            detail.mediaType.displayName.uppercased(),
        ]
        if detail.availability != .available {
            parts.append(String(localized: "NOT IN YOUR LIBRARY", comment: "Eyebrow above a requestable title on Apple TV"))
        }
        return parts.joined(separator: " · ")
    }

    private var backdrop: some View {
        ZStack {
            if let url = RequestArtworkURL.backdrop(detail.backdropPath) {
                AsyncImageView(url: url, contentMode: .fill)
            } else {
                Color.vividSurface
            }
            LinearGradient(
                colors: [Color.black.opacity(0.35), Color.black.opacity(0.72), Color.vividBackground],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
    }
    #else
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var backdropUrl: String? {
        RequestArtworkURL.backdrop(detail.backdropPath)
    }

    private var heroContent: MobileHeroContent {
        var content = MobileHeroContent(title: detail.title)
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
        content.headingTokens = [detail.mediaType.displayName]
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

    private var actions: some View {
        VStack(spacing: 12) {
            RequestPrimaryButton(model: model)
            if let message = model.actionMessage {
                Text(message)
                    .font(.vividCaption)
                    .foregroundStyle(Color.vividSecondaryText)
                    .multilineTextAlignment(.center)
            }
        }
    }
    #endif
}

/// The request page's main button. It stays one button while it moves from
/// request to requesting to the resulting state, so focus never jumps.
private struct RequestPrimaryButton: View {
    let model: RequestDetailModel

    #if os(tvOS)
    private let spacing: CGFloat = 16
    private let dotSize: CGFloat = 14
    private let font: Font = .system(size: 30, weight: .semibold)
    private let horizontalPadding: CGFloat = 44
    private let verticalPadding: CGFloat = 22
    #else
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    private var action: RequestPrimaryAction { model.primaryAction }
    private var isInteractive: Bool { action == .request }

    private var title: String {
        switch action {
        case .loading, .request:
            model.mediaType == .series ? String(localized: "Request Series") : String(localized: "Request Movie")
        case .submitting:
            String(localized: "Requesting…")
        case .status(let badge):
            Self.title(for: badge)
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

    #if os(tvOS)
    var body: some View {
        Button {
            model.requestTapped()
        } label: {
            label
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .animation(.easeOut(duration: 0.15), value: isInteractive)
    }
    #else
    /// The detail page's Play button, so it has the same glass, and the
    /// white capsule in iPad's hero. It fills the width on a narrow page
    /// and is as wide as its title on a wide one, where Play shares its row.
    var body: some View {
        PhonePrimaryPillButton(
            icon: symbol,
            title: title,
            action: { model.requestTapped() },
            fullWidth: horizontalSizeClass != .regular
        )
        .disabled(!isInteractive)
        .animation(.easeOut(duration: 0.15), value: isInteractive)
    }

    private var symbol: String {
        switch action {
        case .loading, .request: "plus"
        case .submitting: "arrow.up.circle"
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
    #endif

    #if os(tvOS)
    private var label: some View {
        HStack(spacing: spacing) {
            icon
            Text(title)
                .fontWeight(.bold)
                .lineLimit(1)
        }
        .font(font)
        .foregroundStyle(isInteractive ? Color.vividBackground : Color.vividOnSurface)
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, verticalPadding)
        .background(Capsule().fill(isInteractive ? Color.vividOnSurface : Color.vividChromeRestingFill))
        .overlay(Capsule().stroke(isInteractive ? Color.clear : Color.vividChromeRestingBorder, lineWidth: 1))
    }
    #endif

    #if os(tvOS)
    @ViewBuilder
    private var icon: some View {
        switch action {
        case .loading, .request:
            Image(systemName: "plus")
        case .submitting:
            ProgressView()
                .controlSize(.small)
                .tint(Color.vividSecondaryText)
        case .status(let badge):
            Circle()
                .fill(badge.tint)
                .frame(width: dotSize, height: dotSize)
        }
    }
    #endif
}
