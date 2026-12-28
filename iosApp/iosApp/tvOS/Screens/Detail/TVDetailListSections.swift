#if os(tvOS)
import SwiftUI

/// Trailers in the list page: their names in a list, with the picture and
/// title of the one in focus beside it.
struct TVDetailListTrailers: View {
    let entries: [TrailerRailEntry]
    let focus: TVDetailListFocus
    @Binding var currentId: String?
    let onSelect: (TrailerRailEntry) -> Void

    @FocusState private var focusedId: String?

    private var currentIndex: Int { entries.firstIndex { $0.id == currentId } ?? 0 }

    var body: some View {
        let index = currentIndex
        ZStack(alignment: .topLeading) {
            TVDetailListRows(count: entries.count, currentIndex: index) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { offset, entry in
                    Button { onSelect(entry) } label: {
                        HStack(spacing: 18) {
                            Image(systemName: "play.fill").font(.system(size: 22, weight: .semibold))
                            Text(verbatim: entry.title).font(.system(size: 29, weight: .semibold)).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 28)
                        .frame(height: TVDetailListLayout.rowHeight)
                    }
                    .buttonStyle(TVDetailListItemStyle(isCurrent: offset == index))
                    .focused($focusedId, equals: entry.id)
                    .disabled(!focus.canFocus(isCurrent: offset == index))
                }
            }
            if entries.indices.contains(index) {
                panel(entries[index])
            }
        }
        .onChange(of: focusedId) { _, id in
            guard let id else { return }
            currentId = id
            focus.onFocus()
        }
        .onChange(of: focus.entries) { _, _ in
            focusedId = entries.indices.contains(currentIndex) ? entries[currentIndex].id : nil
        }
    }

    private func panel(_ entry: TrailerRailEntry) -> some View {
        TVDetailListPanel {
            TVDetailListPicture {
                TVTrailerArtwork(entry: entry, size: TVDetailListLayout.stillSize)
                    .id(entry.id)
                    .transition(.opacity)
                Circle()
                    .fill(.black.opacity(0.55))
                    .frame(width: 72, height: 72)
                    .overlay { Image(systemName: "play.fill").font(.system(size: 28, weight: .bold)).foregroundStyle(.white) }
            }
            .animation(.linear(duration: 0.2), value: entry.id)
            TVDetailListHeading(facts: entry.cardNote ?? "", title: Text(verbatim: entry.title))
                .padding(.top, 18)
        }
        .accessibilityHidden(true)
    }
}

/// Cast & Crew in the list page: directors, writers and cast in three columns.
struct TVDetailListPeople: View {
    let cast: [CastMember]
    let crew: [CrewMember]
    let focus: TVDetailListFocus
    @Binding var currentId: String?
    let onSelect: (String) -> Void

    @FocusState private var focusedId: String?

    private static let photoSize = CGSize(width: 76, height: 104)
    private static let rowHeight: CGFloat = 130

    var body: some View {
        let people = CastCrewGrouping.groups(cast: cast, crew: crew).flatMap(\.people)
        let current = people.first { $0.id == currentId }?.id ?? people.first?.id
        TVDetailListScroll(count: (people.count + 2) / 3, current: (people.firstIndex { $0.id == current } ?? 0) / 3,
                           step: Self.rowHeight + 8, lead: 2) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 20), count: 3), spacing: 8) {
                ForEach(people) { person in
                    Button {
                        if let id = person.personId { onSelect(id) }
                    } label: {
                        cell(person)
                    }
                    .buttonStyle(TVDetailListItemStyle(isCurrent: false, cornerRadius: 24))
                    .focused($focusedId, equals: person.id)
                    .disabled(!focus.canFocus(isCurrent: person.id == current))
                    .addToLiveMenu({ .person(person) }) {
                        if let id = person.personId { onSelect(id) }
                    }
                    .accessibilityLabel(Text(verbatim: [person.name, person.role].compactMap { $0 }.joined(separator: ", ")))
                }
            }
            .padding(.horizontal, TVDetailHeroLayout.horizontalInset - 16)
        }
        .padding(.top, -TVDetailListEdges.lead)
        .padding(.bottom, TVDetailListLayout.bottomMargin)
        .onChange(of: focusedId) { _, id in
            guard let id else { return }
            currentId = id
            focus.onFocus()
        }
        .onChange(of: focus.entries) { _, _ in focusedId = current }
    }

    private func cell(_ person: CastCrewPerson) -> some View {
        HStack(spacing: 22) {
            ZStack {
                Color.vividSurfaceElevated
                if let url = person.photoUrl, !url.isEmpty {
                    CachedAsyncImage(url: url, targetSize: Self.photoSize, thumbhash: person.photoThumbhash, contentMode: .fill)
                } else {
                    Image(systemName: "person.fill").font(.system(size: 32)).foregroundStyle(Color.vividSecondaryText)
                }
            }
            .frame(width: Self.photoSize.width, height: Self.photoSize.height)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: person.name).font(.system(size: 29, weight: .semibold))
                if let role = person.role, !role.isEmpty {
                    Text(verbatim: role).font(.system(size: 25)).foregroundStyle(Color.vividSecondaryText)
                }
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.leading, 16)
        .padding(.trailing, 24)
        .frame(height: Self.rowHeight)
    }
}

/// Details in the list page: what the title is on the left, and the file Play
/// would use on the right.
struct TVDetailListDetails: View {
    let detail: ItemDetail
    let version: FileVersion?
    let isLoadingVersion: Bool
    let runtime: Int?
    let tmdbScore: Double?
    let focus: TVDetailListFocus
    /// The group last focused, which the tabs lead back to.
    @Binding var currentGroup: Int

    @FocusState private var focusedGroup: Int?

    var body: some View {
        HStack(alignment: .top, spacing: 102) {
            about
                .frame(width: 820, alignment: .leading)
            file
        }
        .padding(.leading, TVDetailHeroLayout.horizontalInset)
        .onChange(of: focusedGroup) { _, group in
            guard let group else { return }
            currentGroup = group
            focus.onFocus()
        }
        .onChange(of: focus.entries) { _, _ in focusedGroup = version.map { shownGroup(of: DetailMediaFacts.listGroups($0).count) } }
    }

    // MARK: The title

    private var about: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let tagline = Self.trimmed(detail.tagline) {
                Text(verbatim: tagline)
                    .font(.system(size: 42, weight: .bold))
                    .foregroundStyle(Color.white)
                    .lineLimit(2)
                    .padding(.bottom, 14)
            }
            if let overview = Self.trimmed(detail.overview) {
                Text(verbatim: overview)
                    .font(.system(size: 28))
                    .foregroundStyle(Color.vividTextBody)
                    .lineLimit(7)
                    .padding(.bottom, 22)
            }
            ForEach(facts, id: \.label) { TVDetailListPair(label: $0.label, value: $0.value) }
        }
        .accessibilityElement(children: .combine)
    }

    private var facts: [(label: String, value: String)] {
        var facts: [(label: String, value: String)] = []
        func add(_ label: String, _ value: String?) {
            if let value = Self.trimmed(value) { facts.append((label, value)) }
        }
        let isMovie = detail.type == "movie"
        let job = isMovie ? "director" : "creator"
        let names = (detail.crew ?? []).filter { ($0.job ?? "").lowercased() == job }.map(\.name)
        add(isMovie ? String(localized: "Director") : String(localized: "Creator"), names.prefix(3).joined(separator: ", "))
        add(String(localized: "Genres"), (detail.genres ?? []).joined(separator: ", "))
        if isMovie {
            add(String(localized: "Released"), DetailDateFormatting.abbreviatedDate(detail.releaseDate) ?? detail.year.map { String($0) })
            add(String(localized: "Runtime"), runtime.flatMap { $0 > 0 ? TVHeroMetadata.shortRuntime($0) : nil })
        } else {
            add(String(localized: "First Aired"), DetailDateFormatting.abbreviatedDate(detail.firstAirDate) ?? detail.year.map { String($0) })
            add(String(localized: "Seasons", comment: "Details: how many seasons a series has"),
                detail.seasonCount.flatMap { $0 > 0 ? String($0) : nil })
        }
        add(String(localized: "Content Rating"), TVHeroMetadata.contentRating(detail))
        add(String(localized: "TMDb"), tmdbScore.map { TMDbRatingBadge.label(for: $0) })
        return facts
    }

    private static func trimmed(_ text: String?) -> String? {
        let text = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text
    }

    // MARK: The file

    /// The group last focused, or the first when the file has changed to one
    /// with fewer.
    private func shownGroup(of count: Int) -> Int { currentGroup < count ? currentGroup : 0 }

    /// One group for the video and one for each audio track. Each takes focus,
    /// so a file with many tracks can be scrolled to its end.
    @ViewBuilder
    private var file: some View {
        if let version {
            let groups = DetailMediaFacts.listGroups(version)
            let current = shownGroup(of: groups.count)
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
                        VStack(alignment: .leading, spacing: 0) {
                            Text(verbatim: group.title)
                                .font(.system(size: 28, weight: .semibold))
                                .foregroundStyle(Color.white)
                                .lineLimit(1)
                                .padding(.bottom, 8)
                            ForEach(group.fields) { TVDetailListPair(label: $0.label, value: $0.value) }
                        }
                        .padding(.horizontal, 28)
                        .padding(.vertical, 20)
                        .overlay {
                            RoundedRectangle(cornerRadius: 24, style: .continuous)
                                .strokeBorder(TVDetailGlassRim.gradient, lineWidth: 2.5)
                                .opacity(focusedGroup == index ? 1 : 0)
                        }
                        // Part of the last group, so scrolling to it shows
                        // the end clear of the fade.
                        .padding(.bottom, index == groups.count - 1 ? TVDetailListEdges.tail : 0)
                        .contentShape(Rectangle())
                        .focusable(focus.canFocus(isCurrent: index == current))
                        .focusEffectDisabled()
                        .focused($focusedGroup, equals: index)
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.top, TVDetailListEdges.lead)
            }
            .scrollIndicators(.hidden)
            .modifier(TVDetailListEdges())
            .focusSection()
            .padding(.top, -20 - TVDetailListEdges.lead)
            .padding(.bottom, TVDetailListLayout.bottomMargin)
            .padding(.trailing, TVDetailHeroLayout.horizontalInset - 28)
        } else if isLoadingVersion {
            ProgressView()
        } else {
            DetailMediaSection(version: nil)
        }
    }
}

/// A name and its value on one line, under a hairline.
private struct TVDetailListPair: View {
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 30) {
            Text(verbatim: label)
                .foregroundStyle(Color.vividSecondaryText)
                .fixedSize()
            Spacer(minLength: 0)
            Text(verbatim: value)
                .foregroundStyle(Color.vividTextStrong)
                .multilineTextAlignment(.trailing)
        }
        .font(.system(size: 25))
        .lineLimit(1)
        .padding(.vertical, 7)
        .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.15)).frame(height: 1) }
    }
}
#endif
