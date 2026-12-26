import Foundation
import Observation
import SwiftUI

/// Which episodes Hide Episode Spoilers covers.
enum EpisodeSpoilerScope: Int, CaseIterable {
    case off, later, allUnwatched

    var label: String {
        switch self {
        case .off: String(localized: "Off")
        case .later: String(localized: "Later Episodes", comment: "Hide Episode Spoilers choice: only the episodes after the one the viewer is up to")
        case .allUnwatched: String(localized: "All Unwatched", comment: "Hide Episode Spoilers choice: every episode not watched yet")
        }
    }

    /// The line under the setting, for the choice that is on.
    var explanation: LocalizedStringResource {
        switch self {
        case .off: "Cover the images and descriptions of episodes you haven’t watched."
        case .later: "Covers episodes after the one you’re up to."
        case .allUnwatched: "Covers every episode you haven’t finished, including the one you’re up to."
        }
    }
}

/// What Hide Episode Spoilers takes from a covered episode. The raw values
/// are saved.
enum EpisodeSpoilerContent: String, CaseIterable {
    case imagesAndDescriptions, images, descriptions

    var hidesImages: Bool { self != .descriptions }
    var hidesDescriptions: Bool { self != .images }

    var label: String {
        switch self {
        case .imagesAndDescriptions: String(localized: "Images and Descriptions", comment: "What to Hide choice")
        case .images: String(localized: "Images Only", comment: "What to Hide choice")
        case .descriptions: String(localized: "Descriptions Only", comment: "What to Hide choice")
        }
    }
}

/// Hides what the viewer hasn't reached yet when Hide Episode Spoilers is on.
///
/// With All Unwatched, an episode is covered until it is watched, part-watched
/// ones and Specials included. With Later Episodes, one is covered when it is neither watched nor in progress and comes
/// after the viewer's position: the first episode in progress, otherwise the
/// first unwatched episode of the season they're up to, judged from the
/// seasons' watched counts. Specials sort before every numbered season, so
/// they are never covered. Silo, Emby and Jellyfin share the rule, since it
/// only reads the shared episode and season user data.
enum EpisodeSpoilerPolicy {
    /// A covered still is decoded this small and blurred once by the image
    /// pipeline (`VividImageRequest.softening`, a fraction of the decoded
    /// width), then cached like any other decode. Nothing blurs per frame and
    /// the full-size decode is skipped.
    static let coveredStillDecodeSize = CGSize(width: 64, height: 36)
    static let coveredStillSoftening: Float = 0.08

    struct Position: Hashable, Comparable {
        let season: Int
        let episode: Int

        static func < (lhs: Position, rhs: Position) -> Bool {
            (lhs.season, lhs.episode) < (rhs.season, rhs.episode)
        }

        /// Stands for All Unwatched, where the viewer's place doesn't matter.
        static let everyUnwatched = Position(season: .min, episode: .min)
    }

    /// Where covering starts for the chosen scope, or nil to cover nothing.
    static func position(
        for scope: EpisodeSpoilerScope, seasons: [Season], pages: [Int: [EpisodeListItem]],
        upcoming: [Int: [EpisodeListItem]] = [:]
    ) -> Position? {
        switch scope {
        case .off: nil
        case .later: currentPosition(seasons: seasons, pages: pages, upcoming: upcoming)
        case .allUnwatched: .everyUnwatched
        }
    }

    /// Where the viewer is up to, or nil when nothing is left to watch.
    /// `pages` holds the loaded episode lists by season number.
    static func currentPosition(seasons: [Season], pages: [Int: [EpisodeListItem]]) -> Position? {
        // Specials neither anchor the position nor get covered.
        let loaded = inOrder(pages.keys.sorted().flatMap { pages[$0] ?? [] }.filter { $0.seasonNumber > 0 })
        if let inProgress = loaded.first(where: isInProgress) {
            return Position(inProgress)
        }

        for season in seasons.sortedForDisplay() where !isSpecials(season) {
            if let page = pages[season.seasonNumber] {
                if let unwatched = inOrder(page).first(where: { !isPlayed($0) }) {
                    return Position(unwatched)
                }
                continue
            }
            // An unloaded season the viewer hasn't finished is where they're
            // up to, so everything from its first episode counts as not yet
            // reached. A season without user data (Emby sends no season
            // counts) is skipped rather than guessed at, so a loaded later
            // season decides from its own episodes.
            if isWatched(season) == false {
                return Position(season: season.seasonNumber, episode: 0)
            }
        }

        if seasons.isEmpty, let unwatched = loaded.first(where: { !isPlayed($0) }) {
            return Position(unwatched)
        }
        return nil
    }

    /// The same, or for a viewer who has watched everything a library has,
    /// the first upcoming episode, so the ones after it are covered.
    static func currentPosition(
        seasons: [Season], pages: [Int: [EpisodeListItem]], upcoming: [Int: [EpisodeListItem]]
    ) -> Position? {
        if let position = currentPosition(seasons: seasons, pages: pages) { return position }
        guard !upcoming.isEmpty else { return nil }
        return currentPosition(seasons: seasons, pages: UpcomingEpisodes.joined(pages, with: upcoming))
    }

    static func isFuture(_ episode: EpisodeListItem, after position: Position?) -> Bool {
        guard let position, !isPlayed(episode) else { return false }
        if position == .everyUnwatched { return true }
        guard episode.seasonNumber > 0, !isInProgress(episode) else { return false }
        return Position(episode) > position
    }

    /// The seasons, by content ID, whose synopsis is still ahead of the
    /// viewer: the numbered ones after the season they're up to. With nothing
    /// left to watch, that is the last season they started or the next
    /// upcoming episode's, whichever is later. A later season nothing is known
    /// about yet stays held back until its episodes load.
    static func futureSeasonIDs(
        seasons: [Season], pages: [Int: [EpisodeListItem]], upcoming: [Int: [EpisodeListItem]]
    ) -> Set<String> {
        let numbered = seasons.filter { !isSpecials($0) }
        guard let first = numbered.map(\.seasonNumber).min() else { return [] }
        let started = numbered.filter { hasStarted($0, page: pages[$0.seasonNumber]) }.map(\.seasonNumber)
        let last: Int
        if let position = currentPosition(seasons: seasons, pages: pages) {
            // Emby sends no counts for a season that may turn out to be empty,
            // so it isn't where the viewer is up to until its episodes load.
            let isUnknown = numbered.contains {
                $0.seasonNumber == position.season && pages[$0.seasonNumber] == nil && $0.episodeCount == 0
                    && $0.userData?.watchedCount == nil && $0.userData?.unplayedCount == nil
            }
            last = isUnknown ? started.filter { $0 < position.season }.max() ?? first : position.season
        } else {
            let next = currentPosition(seasons: seasons, pages: pages, upcoming: upcoming)?.season
            last = max(started.max() ?? first, next ?? first)
        }
        return Set(numbered.filter { $0.seasonNumber > last }.map(\.contentId))
    }

    /// Copies of `episodes` with the future ones covered: the overview is
    /// scrambled and the card blurs the still. The title stays readable
    /// unless `hidingTitles`, for Hide Episode Titles Too, and `hiding` can
    /// leave the still or the overview alone. The episodes in `revealed`, by
    /// content ID, are left as they are.
    static func cover(
        _ episodes: [EpisodeListItem], after position: Position?, hiding: EpisodeSpoilerContent = .imagesAndDescriptions,
        hidingTitles: Bool = false, revealed: Set<String> = []
    ) -> [EpisodeListItem] {
        guard position != nil else { return episodes }
        return episodes.map {
            isFuture($0, after: position) && !revealed.contains($0.contentId)
                ? $0.coveringSpoilers(hiding, hidingTitle: hidingTitles) : $0
        }
    }

    static func cover(
        _ pages: [Int: [EpisodeListItem]], after position: Position?, hiding: EpisodeSpoilerContent = .imagesAndDescriptions,
        hidingTitles: Bool = false, revealed: Set<String> = []
    ) -> [Int: [EpisodeListItem]] {
        guard position != nil else { return pages }
        return pages.mapValues {
            cover($0, after: position, hiding: hiding, hidingTitles: hidingTitles, revealed: revealed)
        }
    }

    private static func inOrder(_ episodes: [EpisodeListItem]) -> [EpisodeListItem] {
        episodes.sorted { Position($0) < Position($1) }
    }

    private static func isPlayed(_ episode: EpisodeListItem) -> Bool {
        episode.userData?.played ?? false
    }

    private static func isInProgress(_ episode: EpisodeListItem) -> Bool {
        episode.userData?.isInProgress == true && !isPlayed(episode)
    }

    private static func isSpecials(_ season: Season) -> Bool {
        season.isSpecials == true || season.seasonNumber == 0
    }

    /// Whether the viewer is known to have watched or started anything in a
    /// season, by its loaded episodes, else by what the server says about it.
    private static func hasStarted(_ season: Season, page: [EpisodeListItem]?) -> Bool {
        if let page, !page.isEmpty { return page.contains { isPlayed($0) || isInProgress($0) } }
        guard let userData = season.userData else { return false }
        if (userData.watchedCount ?? 0) > 0 || (userData.inProgressCount ?? 0) > 0 { return true }
        // A server can call a season with no episodes played.
        return userData.played && season.episodeCount > 0
    }

    /// Nil when the server sent no user data for the season. No unplayed
    /// episodes means finished, including an empty season, so it never puts
    /// the position at its start.
    private static func isWatched(_ season: Season) -> Bool? {
        guard let userData = season.userData else { return nil }
        if userData.played { return true }
        return userData.unplayedCount.map { $0 == 0 } ?? false
    }
}

private extension EpisodeSpoilerPolicy.Position {
    init(_ episode: EpisodeListItem) {
        self.init(season: episode.seasonNumber, episode: episode.episodeNumber)
    }
}

extension EpisodeListItem {
    /// The same episode with its overview swapped for random letters of the
    /// same shape, and `hidesStill` set so cards blur the still, or only one
    /// of the two when `content` says so. The
    /// identifiers, numbering, dates and user data are unchanged, and so is
    /// the title unless `hidingTitle`. Without one, cards and VoiceOver fall
    /// back to "Episode 5", as they do for an untitled episode.
    func coveringSpoilers(_ content: EpisodeSpoilerContent = .imagesAndDescriptions, hidingTitle: Bool = false) -> EpisodeListItem {
        EpisodeListItem(
            contentId: contentId,
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber,
            title: hidingTitle ? nil : title,
            overview: content.hidesDescriptions ? overview.map { SpoilerText.scramble($0, seed: contentId) } : overview,
            airDate: airDate,
            runtime: runtime,
            imdbId: imdbId,
            tmdbId: tmdbId,
            tvdbId: tvdbId,
            stillUrl: stillUrl,
            stillThumbhash: stillThumbhash,
            userData: userData,
            files: files,
            hidesStill: content.hidesImages,
            hidesOverview: content.hidesDescriptions,
            hidesTitle: hidingTitle,
            hidesOwnTitle: hidingTitle && EpisodeCardCaption.ownTitle(title) != nil,
            hasEveryFile: hasEveryFile,
            isUpcoming: isUpcoming
        )
    }
}

/// The hidden episodes the viewer chose Reveal for. A detail page makes one
/// and hands it to its cards, so it lasts for that visit and isn't saved.
@MainActor @Observable
final class EpisodeReveals {
    private(set) var episodeIds: Set<String> = []

    func reveal(_ episode: EpisodeListItem) {
        episodeIds.insert(episode.contentId)
    }
}

extension ItemDetailViewModel {
    /// The loaded episode pages, with the selected season's current list in
    /// its slot. An empty list with no page kept is a season that failed to
    /// load.
    var loadedEpisodePages: [Int: [EpisodeListItem]] {
        var pages = episodesBySeason
        if !isLoadingEpisodes, !episodes.isEmpty, let selectedSeason {
            pages[selectedSeason.seasonNumber] = episodes
        }
        return pages
    }

    /// `episode` without its title whenever its card hides it, for the other
    /// places a page names it: the queue, from Play and More, and iPhone and
    /// iPad's Media Information.
    func titleHiddenIfNeeded(
        _ episode: EpisodeListItem, reveals: EpisodeReveals?,
        hidesTitles: Bool = PlayerSettings.shared.hidesEpisodeTitles,
        scope: EpisodeSpoilerScope = PlayerSettings.shared.episodeSpoilerScope
    ) -> EpisodeListItem {
        guard hidesTitles else { return episode }
        // `hidesTitles` already says the setting is on.
        let position = EpisodeSpoilerPolicy.position(
            for: scope == .allUnwatched ? .allUnwatched : .later,
            seasons: seasons, pages: loadedEpisodePages, upcoming: shownUpcoming
        )
        return EpisodeSpoilerPolicy.cover(
            [episode], after: position, hidingTitles: true, revealed: reveals?.episodeIds ?? []
        ).first ?? episode
    }
}

/// The Reveal row of an episode's menu, while Hide Episode Titles Too hides
/// that episode.
struct EpisodeRevealButton: View {
    let episode: EpisodeListItem
    let reveals: EpisodeReveals?

    var body: some View {
        if episode.hidesTitle, let reveals {
            Button { reveals.reveal(episode) } label: {
                Label {
                    Text("Reveal", comment: "Episode menu: shows the title, preview and description hidden as spoilers")
                } icon: {
                    Image(systemName: "eye")
                }
            }
        }
    }
}

/// Swaps letters and digits for random ones, keeping case, spacing and
/// punctuation, so the result still reads as text of the same length. A given
/// seed always gives the same result, so a card doesn't change between draws.
enum SpoilerText {
    private static let lowercase = Array("abcdefghijklmnopqrstuvwxyz".utf8)
    private static let uppercase = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ".utf8)
    private static let digits = Array("0123456789".utf8)

    /// What a character turns into.
    private enum Kind {
        case kept, digit, uppercase, lowercase

        init(_ character: Character) {
            if character.isNumber {
                self = .digit
            } else if character.isLetter {
                self = character.isUppercase ? .uppercase : .lowercase
            } else {
                self = .kept
            }
        }
    }

    /// The kind of each ASCII character, asked of `Character` once. A page
    /// scrambles every covered synopsis again each time it is drawn, and
    /// asking for every letter of each was most of that work.
    private static let asciiKinds = (UInt8.min..<0x80).map { Kind(Character(Unicode.Scalar($0))) }

    static func scramble(_ text: String, seed: String) -> String {
        var generator = SeededGenerator(seed: seed + "\u{1F}" + text)
        let asciiKinds = Self.asciiKinds
        let utf8 = text.utf8
        var scrambled: [UInt8] = []
        scrambled.reserveCapacity(utf8.count)
        var index = text.startIndex
        let end = text.endIndex
        while index < end {
            // The string says where each character ends, so a letter with
            // an accent, a keycap or CR LF is still one character.
            let next = text.index(after: index)
            let byte = utf8[index]
            if byte < 0x80, utf8.index(after: index) == next {
                scrambled.append(replacement(for: asciiKinds[Int(byte)], using: &generator) ?? byte)
            } else {
                // Anything else is asked each time, as it always was.
                let character = text[index]
                if let letter = replacement(for: Kind(character), using: &generator) {
                    scrambled.append(letter)
                } else {
                    scrambled.append(contentsOf: character.utf8)
                }
            }
            index = next
        }
        return String(decoding: scrambled, as: UTF8.self)
    }

    /// A random letter or digit for `kind`, or nil for a character that is
    /// kept. Only a replaced character takes a draw from the generator.
    private static func replacement(for kind: Kind, using generator: inout SeededGenerator) -> UInt8? {
        switch kind {
        case .kept: nil
        case .digit: digits.randomElement(using: &generator)!
        case .uppercase: uppercase.randomElement(using: &generator)!
        case .lowercase: lowercase.randomElement(using: &generator)!
        }
    }

    /// SplitMix64, seeded with the FNV-1a hash of the seed text.
    private struct SeededGenerator: RandomNumberGenerator {
        private var state: UInt64

        init(seed: String) {
            state = seed.utf8.reduce(0xcbf2_9ce4_8422_2325) { hash, byte in
                (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
            }
        }

        mutating func next() -> UInt64 {
            state &+= 0x9e37_79b9_7f4a_7c15
            var mixed = state
            mixed = (mixed ^ (mixed >> 30)) &* 0xbf58_476d_1ce4_e5b9
            mixed = (mixed ^ (mixed >> 27)) &* 0x94d0_49bb_1331_11eb
            return mixed ^ (mixed >> 31)
        }
    }
}

extension View {
    /// Dims a covered still and marks it with an eye-slash when `active`, and
    /// leaves it untouched otherwise. A card with its own control in the
    /// middle turns the symbol off. The softening itself comes from the
    /// pipeline, through `coveredStillDecodeSize` and `coveredStillSoftening`.
    @ViewBuilder
    func spoilerCovered(_ active: Bool, symbolSize: CGFloat = 22, showsSymbol: Bool = true) -> some View {
        if active {
            self
                .overlay(Color.black.opacity(0.25))
                .overlay {
                    if showsSymbol {
                        Image(systemName: "eye.slash")
                            .font(.system(size: symbolSize, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                }
                .accessibilityHidden(true)
        } else {
            self
        }
    }
}
