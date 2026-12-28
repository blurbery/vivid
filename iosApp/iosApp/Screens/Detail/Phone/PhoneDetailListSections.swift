import SwiftUI

#if os(iOS)
/// The page's YouTube trailers, loaded for as long as the page is open so
/// their tab can join the bar when they arrive.
@Observable @MainActor
final class MobileTrailerList {
    private(set) var entries: [TrailerRailEntry] = []
    private(set) var didFail = false
    fileprivate var retryCount = 0

    fileprivate func load(contentId: String) async {
        let tmdb = TVTMDbStore.shared
        guard tmdb.isConfigured else {
            entries = []
            didFail = false
            return
        }
        do {
            let loaded = try await tmdb.videos(contentId: contentId)
            guard !Task.isCancelled else { return }
            entries = loaded.map { TrailerRailEntry.remote($0) }
            didFail = false
        } catch {
            guard !Task.isCancelled else { return }
            entries = []
            didFail = true
        }
    }
}

extension View {
    func loadsTrailers(_ trailers: MobileTrailerList, contentId: String, isEnabled: Bool = true) -> some View {
        modifier(MobileTrailerLoader(trailers: trailers, contentId: contentId, isEnabled: isEnabled))
    }
}

private struct MobileTrailerLoader: ViewModifier {
    let trailers: MobileTrailerList
    let contentId: String
    let isEnabled: Bool

    private struct Key: Equatable {
        let context: String
        let contentId: String
        let retry: Int
    }

    func body(content: Content) -> some View {
        content.task(id: Key(context: TVTMDbStore.shared.contextKey, contentId: contentId, retry: trailers.retryCount)) {
            if isEnabled { await trailers.load(contentId: contentId) }
        }
    }
}

/// How many columns each tab's grid has on each screen.
private extension MobileDetailListMetrics {
    var trailerColumns: Int {
        switch screen {
        case .phone, .duoCover: 2
        case .duoInner: stripEdge == nil ? 2 : 3
        case .pad: size.width >= 1100 ? 4 : 3
        }
    }

    var peopleColumns: Int {
        switch screen {
        case .phone, .duoCover: 2
        case .duoInner: stripEdge == nil ? 2 : 3
        case .pad: size.width >= 1000 ? 3 : 2
        }
    }

    var posterColumns: Int {
        switch screen {
        case .phone, .duoCover: 3
        case .duoInner: stripEdge == nil ? 4 : 6
        case .pad: size.width >= 1150 ? 6 : size.width >= 1000 ? 5 : 4
        }
    }

    func grid(_ columns: Int, spacing: CGFloat) -> [GridItem] {
        Array(repeating: GridItem(.flexible(minimum: 0), spacing: spacing, alignment: .topLeading), count: columns)
    }
}

/// Trailers in the list page, opened in YouTube as the shelves' are.
struct MobileDetailListTrailers: View {
    let trailers: MobileTrailerList

    @State private var pending: TrailerRailEntry?
    @Environment(\.mobileDetailListMetrics) private var metrics
    @Environment(\.openURL) private var openURL

    var body: some View {
        Group {
            if trailers.didFail {
                Button("Couldn’t load trailers. Try again") { trailers.retryCount += 1 }
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            } else {
                let isPad = metrics.screen == .pad
                LazyVGrid(columns: metrics.grid(metrics.trailerColumns, spacing: isPad ? 20 : metrics.isPhoneWidth ? 12 : 14),
                          alignment: .leading, spacing: isPad ? 28 : metrics.isPhoneWidth ? 18 : 22) {
                    ForEach(trailers.entries) { card($0) }
                }
            }
        }
        .alert(
            "Open in YouTube?",
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            presenting: pending
        ) { entry in
            Button("Open") { MobileTrailersSection.open(entry, with: openURL) }
            Button("Cancel", role: .cancel) {}
        } message: { entry in
            Text(verbatim: entry.title)
        }
    }

    private func card(_ entry: TrailerRailEntry) -> some View {
        let kind = ExtraKindLabels.label(for: entry.kind)
        let isPad = metrics.screen == .pad
        return Button { pending = entry } label: {
            VStack(alignment: .leading, spacing: 8) {
                Color.vividSurfaceElevated
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .overlay {
                        if let still = MobileTrailersSection.stillURL(entry) {
                            AsyncImageView(url: still.absoluteString, contentMode: .fill)
                        }
                    }
                    .overlay {
                        Image(systemName: "play.fill")
                            .font(.system(size: isPad ? 17 : 14, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: isPad ? 44 : 36, height: isPad ? 44 : 36)
                            .background(Circle().fill(Color.black.opacity(0.45)))
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: kind.uppercased())
                        .vividFont(size: isPad ? 12 : 11, weight: .bold)
                        .tracking(0.8)
                        .foregroundStyle(Color.vividSecondaryText)
                    Text(verbatim: entry.title)
                        .vividFont(size: isPad ? 15 : 14, weight: .semibold)
                        .foregroundStyle(Color.vividTextStrong)
                        .vividLineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("\(entry.title), \(kind)"))
    }
}

/// Cast & Crew in the list page: a photo, name and role each, in columns.
struct MobileDetailListPeople: View {
    let cast: [CastMember]
    let crew: [CrewMember]
    let onSelect: (String) -> Void

    @Environment(\.mobileDetailListMetrics) private var metrics
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let isPad = metrics.screen == .pad
        let columns = dynamicTypeSize.isAccessibilitySize ? 1 : metrics.peopleColumns
        LazyVGrid(columns: metrics.grid(columns, spacing: isPad ? 20 : 12), alignment: .leading, spacing: isPad ? 4 : 0) {
            ForEach(CastCrewGrouping.groups(cast: cast, crew: crew).flatMap(\.people)) { person in
                Button {
                    if let id = person.personId { onSelect(id) }
                } label: {
                    cell(person, photo: isPad ? CGSize(width: 52, height: 70) : CGSize(width: 44, height: 58))
                }
                .buttonStyle(.plain)
                .addToLiveMenu({ .person(person) }) {
                    if let id = person.personId { onSelect(id) }
                }
                .accessibilityLabel(Text(verbatim: [person.name, person.role].compactMap { $0 }.joined(separator: ", ")))
            }
        }
    }

    private func cell(_ person: CastCrewPerson, photo: CGSize) -> some View {
        let isPad = metrics.screen == .pad
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return HStack(spacing: isPad ? 16 : 12) {
            ZStack {
                Color.vividSurfaceElevated
                if let url = person.photoUrl, !url.isEmpty {
                    AsyncImageView(url: url, thumbhash: person.photoThumbhash, targetSize: photo, contentMode: .fill)
                } else {
                    Image(systemName: "person.fill")
                        .font(.system(size: photo.width * 0.4))
                        .foregroundStyle(Color.vividSecondaryText)
                }
            }
            .frame(width: photo.width, height: photo.height)
            .clipShape(shape)
            .overlay(shape.stroke(Color.white.opacity(0.10), lineWidth: 1))
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: person.name)
                    .vividFont(size: isPad ? 17 : 15, weight: .semibold)
                    .foregroundStyle(Color.vividTextStrong)
                    .vividLineLimit(metrics.isPhoneWidth ? 2 : 1)
                if let role = person.role, !role.isEmpty {
                    Text(verbatim: role)
                        .vividFont(size: isPad ? 15 : 13)
                        .foregroundStyle(Color.vividSecondaryText)
                        .vividLineLimit(1)
                }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .frame(minHeight: isPad ? 88 : 70)
        .contentShape(Rectangle())
    }
}

/// More Like This and a movie's collection in the list page, with the caption
/// choice the shelves' posters follow.
struct MobileDetailListPosters: View {
    let items: [SimilarPosterItem]
    /// A collection's own name, as its tab only says Collection.
    var title: String? = nil
    let onSelect: (SimilarPosterItem) -> Void

    @State private var homeCards = TVHomeCardPreferences.shared
    @Environment(\.mobileDetailListMetrics) private var metrics

    var body: some View {
        let isPad = metrics.screen == .pad
        VStack(alignment: .leading, spacing: 14) {
            if let title {
                MobileSectionHeader(title: Text(verbatim: title))
            }
            LazyVGrid(columns: metrics.grid(metrics.posterColumns, spacing: isPad ? 20 : 12), alignment: .leading,
                      spacing: isPad ? 28 : 18) {
                ForEach(items) { item in
                    Button { onSelect(item) } label: { card(item, isPad: isPad) }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(verbatim: item.spokenLabel))
                }
            }
        }
    }

    private func card(_ item: SimilarPosterItem, isPad: Bool) -> some View {
        let caption = homeCards.presentation.caption
        return VStack(alignment: .leading, spacing: 2) {
            Color.vividSurfaceElevated
                .aspectRatio(2 / 3, contentMode: .fit)
                .overlay {
                    if let url = item.posterUrl, !url.isEmpty {
                        AsyncImageView(url: url, thumbhash: item.posterThumbhash, contentMode: .fill)
                    } else {
                        Image(systemName: "film").foregroundStyle(Color.vividOnSurface.opacity(0.3))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: VividTheme.cornerRadius))
                .padding(.bottom, 6)
            if caption.showsTitle {
                Text(verbatim: item.title)
                    .vividFont(size: isPad ? 15 : metrics.isPhoneWidth ? 13 : 14, weight: .medium)
                    .foregroundStyle(Color.vividTextStrong)
                    .vividLineLimit(1)
                    .multilineTextAlignment(.leading)
            }
            if caption.showsMetadata, let year = item.year {
                Text(verbatim: String(year))
                    .vividFont(size: isPad ? 13 : 12)
                    .foregroundStyle(Color.vividSecondaryText)
            }
        }
        .contentShape(Rectangle())
    }
}

/// Details in the list page: what the title is, then the file Play would use.
struct MobileDetailListDetails: View {
    let detail: ItemDetail
    let version: FileVersion?
    let isLoadingVersion: Bool
    let runtime: Int?
    let tmdbScore: Double?

    @Environment(\.mobileDetailListMetrics) private var metrics
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if metrics.isSplit(dynamicTypeSize) {
            HStack(alignment: .top, spacing: max(metrics.gutter, 32)) {
                about.frame(maxWidth: .infinity, alignment: .topLeading)
                file.frame(maxWidth: .infinity, alignment: .topLeading)
            }
        } else {
            VStack(alignment: .leading, spacing: 26) {
                about
                file
            }
        }
    }

    // MARK: The title

    private var about: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let tagline = DetailMediaFacts.trimmed(detail.tagline) {
                Text(verbatim: tagline)
                    .vividFont(size: metrics.screen == .pad ? 22 : 20, weight: .bold)
                    .foregroundStyle(.white)
                    .padding(.bottom, 8)
            }
            if let overview = DetailMediaFacts.trimmed(detail.overview) {
                Text(verbatim: overview)
                    .vividFont(size: 15)
                    .lineSpacing(3)
                    .foregroundStyle(Color.vividTextBody)
                    .textSelection(.enabled)
                    .padding(.bottom, 16)
            }
            ForEach(facts, id: \.label) { MobileDetailListPair(label: $0.label, value: $0.value) }
        }
    }

    private var facts: [(label: String, value: String)] {
        var facts: [(label: String, value: String)] = []
        func add(_ label: String, _ value: String?) {
            if let value = DetailMediaFacts.trimmed(value) { facts.append((label, value)) }
        }
        let isMovie = detail.type == "movie"
        let job = isMovie ? "director" : "creator"
        let names = (detail.crew ?? []).filter { ($0.job ?? "").lowercased() == job }.map(\.name)
        add(isMovie ? String(localized: "Director") : String(localized: "Creator"), names.prefix(3).joined(separator: ", "))
        add(String(localized: "Genres"), (detail.genres ?? []).joined(separator: ", "))
        if isMovie {
            add(String(localized: "Released"), DetailDateFormatting.abbreviatedDate(detail.releaseDate) ?? detail.year.map { String($0) })
            if let runtime, runtime > 0 {
                add(String(localized: "Runtime"), runtime >= 60 ? String(localized: "\(runtime / 60)h \(runtime % 60)m")
                    : String(localized: "\(runtime)m"))
            }
        } else {
            add(String(localized: "First Aired"), DetailDateFormatting.abbreviatedDate(detail.firstAirDate) ?? detail.year.map { String($0) })
            add(String(localized: "Seasons", comment: "Details: how many seasons a series has"),
                detail.seasonCount.flatMap { $0 > 0 ? String($0) : nil })
        }
        add(String(localized: "Content Rating"), MobileHeroRules.ageRating(detail))
        add(String(localized: "TMDb"), tmdbScore.map { TMDbRatingBadge.label(for: $0) })
        return facts
    }

    // MARK: The file

    private var file: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Media Information")
                .vividFont(size: 17, weight: .semibold)
                .foregroundStyle(.white)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 2)
            if let version {
                if let name = DetailMediaFacts.trimmed(version.fileName) {
                    Text(verbatim: name)
                        .vividFont(size: 13)
                        .foregroundStyle(Color.vividTextTertiary)
                        .textSelection(.enabled)
                }
                ForEach(Array(DetailMediaFacts.listGroups(version).enumerated()), id: \.offset) { _, group in
                    Text(verbatim: group.title)
                        .vividFont(size: 13, weight: .semibold)
                        .foregroundStyle(Color.vividSecondaryText)
                        .padding(.top, 16)
                        .padding(.bottom, 6)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(group.fields) { MobileDetailListPair(label: $0.label, value: $0.value) }
                }
            } else if isLoadingVersion {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                DetailMediaSection(version: nil)
                    .padding(.top, 8)
            }
        }
    }
}

/// A name and its value on one line, under a hairline.
private struct MobileDetailListPair: View {
    let label: String
    let value: String

    @Environment(\.mobileDetailListMetrics) private var metrics

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 20) {
            Text(verbatim: label)
                .foregroundStyle(Color.vividSecondaryText)
            Text(verbatim: value)
                .foregroundStyle(Color.vividTextStrong)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .vividFont(size: metrics.screen == .duoInner ? 14 : 15)
        .padding(.vertical, 9)
        .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.14)).frame(height: 0.5) }
        .accessibilityElement(children: .combine)
    }
}
#endif
