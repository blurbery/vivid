import Foundation
import Observation
import UIKit

/// Where the playlists get everything outside themselves.
struct LivePlaylistEnvironment: Sendable {
    var scope: @MainActor @Sendable () -> LiveScope?
    /// Whether the Live tab is on.
    var isOn: @MainActor @Sendable () -> Bool = { true }
    var now: @MainActor @Sendable () -> Date = { Date() }
    var client: XtreamClient
    var disk: LivePlaylistDiskCache
    /// The playlists and favourites, on this device only.
    var load: @MainActor @Sendable (LiveScope) -> Data?
    var save: @MainActor @Sendable (Data?, LiveScope) -> Void
    /// Nil when there's no password. Throws when it can't be read just now.
    var password: @MainActor @Sendable (_ playlistID: String) throws -> String?
    var savePassword: @MainActor @Sendable (String, _ playlistID: String) -> Bool
    var removePassword: @MainActor @Sendable (_ playlistID: String) -> Void
    /// Vivid's own channels, for the favourites among them.
    var library: @MainActor @Sendable () -> [LiveChannel] = { [] }
    var guides: XMLTVDownloader = .live
    /// How long a guide waits before it's refreshed by itself, so the page has
    /// settled first.
    var guidePatience = Duration.seconds(10)
    /// The playlist whose channel is playing.
    var playing: @MainActor @Sendable () -> String? = { nil }
    /// Something the person's other devices should have was changed here.
    var edited: @MainActor @Sendable () -> Void = {}
    /// Live is on screen, and may have changes from another device to take.
    var watched: @MainActor @Sendable () -> Void = {}
    /// How often it's told so.
    var watchedEvery = Duration.seconds(60)

    static let live = LivePlaylistEnvironment(
        scope: { LiveScope.current }, isOn: LiveEnvironment.live.isOn, client: .live, disk: .shared,
        load: { UserDefaults.standard.data(forKey: key($0)) },
        save: { UserDefaults.standard.set($0, forKey: key($1)) },
        password: { try SharedKeychain(audience: .currentUser).getChecked(keychainAccount($0)) },
        // One that was to be deleted, and couldn't be, isn't any more.
        savePassword: { PendingCredentialDeletions().save($0, for: keychainAccount($1)) },
        // One the Keychain won't delete is remembered and tried again.
        removePassword: { PendingCredentialDeletions().delete(keychainAccount($0)) },
        library: { LiveStore.shared.channels },
        playing: { LiveBroadcastPlayback.shared.channelID.flatMap(LiveBroadcast.parts)?.playlistID },
        edited: { LivePlaylistCloudSync.shared.playlistsChanged() }, watched: {
            LivePlaylistCloudSync.shared.look()
            LiveRecordings.shared.look()
        }
    )

    /// Not among the names `VividCloudPreferences` syncs, and not shared with
    /// the widgets.
    static func key(_ scope: LiveScope) -> String { "vivid.livePlaylists.v1.\(scope.server).\(scope.profile)" }
    static func keychainAccount(_ playlistID: String) -> String { "vivid.livePlaylist.\(playlistID).password" }

    /// An external guide's address is kept exactly as a password is, under
    /// this name in place of the playlist's.
    static func guideSecret(_ playlistID: String) -> String { playlistID + ".guide" }
    /// And so is the key a server records with.
    static func recordingSecret(_ playlistID: String) -> String { playlistID + ".recording" }

    #if DEBUG
    /// Beside Live's fixture library: nothing is kept once the app closes.
    /// `VIVID_LIVE_PLAYLIST` holds a link to add at once.
    @MainActor
    static func fixture() -> LivePlaylistEnvironment {
        final class Saved {
            var data: Data?
            var passwords: [String: String] = [:]
        }
        let saved = Saved()
        return LivePlaylistEnvironment(
            scope: { LiveScope(server: "fixture", profile: "fixture") }, client: .live, disk: LivePlaylistDiskCache(folder: nil),
            load: { _ in saved.data }, save: { data, _ in saved.data = data },
            password: { saved.passwords[$0] },
            savePassword: { password, id in
                saved.passwords[id] = password
                return true
            },
            removePassword: { saved.passwords[$0] = nil }, library: { LiveStore.shared.channels }
        )
    }
    #endif
}

/// The order Favourites is listed in.
enum LiveFavouriteSort: String, Codable, CaseIterable, Sendable {
    /// The viewer's own.
    case custom
    /// A to Z by the device's own language.
    case name
    /// The newest first.
    case added
}

/// A favourite as the sidebar's Favourites lists it.
enum LiveFavourite: Identifiable, Hashable, Sendable {
    /// One of Vivid's own channels.
    case channel(LiveChannel)
    case broadcast(LiveBroadcast)

    var id: String {
        switch self {
        case .channel(let channel): channel.id
        case .broadcast(let broadcast): broadcast.id
        }
    }

    var name: String {
        switch self {
        case .channel(let channel): channel.name
        case .broadcast(let broadcast): broadcast.name
        }
    }
}

/// How often a playlist is refreshed by itself: its channels, then its guide.
/// It happens while Vivid is open, never in the background.
enum LiveRefreshInterval: Int, Codable, CaseIterable, Sendable {
    case sixHours = 6
    case twelveHours = 12
    case day = 24

    var hours: Int { rawValue }
    var seconds: TimeInterval { TimeInterval(rawValue) * 3600 }
}

/// Where a playlist's refreshes stand, for Settings' two rows.
struct LivePlaylistRefresh: Equatable, Sendable {
    enum Step: Sendable {
        /// The categories and channels, which come first.
        case channels
        case guide
    }

    enum GuideProblem: Equatable, Sendable {
        /// The playlist's own guide didn't answer.
        case playlist(LivePlaylistError)
        /// The playlist's own guide came, and couldn't be kept here.
        case notSaved
        /// The external guide couldn't be read. What it had is still used.
        case external(LiveExternalGuideProblem)
    }

    /// The one running now. Refreshing the guide runs the channels first.
    var running: Step?
    /// When each was last read, or nil when that isn't known yet.
    var channelsReadAt: Date?
    var guideReadAt: Date?
    /// What went wrong the last time each was tried. What was there before is
    /// still shown.
    var channelsProblem: LivePlaylistError?
    var guideProblem: GuideProblem?
}

/// Refreshing every playlist at once, for the sidebar's button and the words
/// beside it.
enum LiveRefreshEverything: Equatable, Sendable {
    /// Nothing has been asked for, or it was a while ago.
    case idle
    case running
    /// All of it worked. Goes back to idle by itself after a few seconds.
    case done
    /// Some or all of it didn't. The first playlist that failed, the one on
    /// screen before the others, and why. What was there is still shown.
    case failed(playlistID: String, LiveRefreshProblem)
}

enum LiveRefreshProblem: Equatable, Sendable {
    case channels(LivePlaylistError)
    case guide(LivePlaylistRefresh.GuideProblem)
}

extension LivePlaylistContents {
    /// A to Z by what each is shown as.
    fileprivate func groupsByName(_ choices: LiveSidebarChoices?) -> [LivePlaylistGroup] {
        groups(by: .name) { choices?.name(ofCategory: $0.id) ?? $0.name }
    }
}

/// A category or channel that was just hidden, for a note that can take it
/// back.
struct LiveSidebarUndo: Equatable, Sendable {
    fileprivate enum Hidden: Equatable, Sendable {
        case category(playlistID: String, groupID: String)
        case channel(id: String)
    }

    /// What it's called, to say which.
    let name: String
    fileprivate let hidden: Hidden
    fileprivate let scope: LiveScope
    /// Whose numbers they are. Another account's can mean anything.
    fileprivate let account: String
    /// It was the category that was open, and this was shown in its place.
    fileprivate var shownInstead: LiveSection?
}

/// A category as Edit Sidebar lists it, hidden or not.
struct LiveSidebarCategory: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    var isHidden: Bool
    /// How many channels are in it, when another has the same name.
    var count: Int?
    var isPinned = false
    /// Its playlist's name, when another that's pinned has the same name.
    var playlist: String?
}

/// A category that's pinned under Favourites.
struct LiveSidebarPin: Hashable, Sendable {
    let playlistID: String
    let group: LivePlaylistGroup
}

/// The viewer's playlists on this device, for the signed-in server and
/// profile: what's on them, their favourites, and what's on now.
///
/// It's kept apart from `LiveStore`, which plays the viewer's own library, and
/// from everything that syncs. Nothing is read until Live's sidebar or a
/// playlist is opened, and nothing at all for someone who has none. A list is
/// read from Caches first, then from the service once it's a day old, and one
/// that can't be read again stays as it was.
///
/// The address, user name and password are the viewer's own. Nothing here is
/// logged, and no error carries them.
@MainActor
@Observable
final class LivePlaylistStore {
    static let shared: LivePlaylistStore = {
        isInUse = true
        #if DEBUG
        if LiveFixture.shared != nil {
            let store = LivePlaylistStore(environment: .fixture())
            if let link = ProcessInfo.processInfo.environment["VIVID_LIVE_PLAYLIST"] {
                Task { _ = try? await store.add(LivePlaylistForm(address: link)) }
            }
            return store
        }
        #endif
        return LivePlaylistStore()
    }()
    @ObservationIgnored private static var isInUse = false

    enum Status: Equatable {
        case loading
        case ready
        /// Nothing to show. `refresh` tries again.
        case failed(LivePlaylistError)
    }

    /// The Keychain wouldn't keep the password, so nothing was added.
    struct NotSaved: Error {}

    /// How long a list that couldn't be read is left before it's tried again
    /// without being asked.
    static let retryAfter: TimeInterval = 10 * 60
    /// The same for a guide, which can be large.
    static let guideRetryAfter: TimeInterval = 3600

    private typealias Document = LivePlaylistDocument

    /// One playlist's list, observed by itself.
    @MainActor
    @Observable
    fileprivate final class Shelf {
        var contents: LivePlaylistContents?
        /// As the sidebar lists them.
        var groups: [LivePlaylistGroup] = []
        /// What the lists leave out, or nil when that's nothing.
        var filter: LiveSidebarFilter?
        /// Every category in the order chosen, hidden or not.
        @ObservationIgnored var ordered: [LivePlaylistGroup] = []
        /// Why the last reading failed. The list from before it stays.
        var problem: LivePlaylistError?
        var guideProblem: LivePlaylistRefresh.GuideProblem?
        /// Goes up when the list shown is another one.
        var version = 0
        var isRefreshing = false
        var isReadingGuide = false
        /// Guides kept from before are being opened.
        @ObservationIgnored var isOpening = false
        @ObservationIgnored var opening: Task<Void, Never>?
        @ObservationIgnored var refreshing: Task<Bool, Never>?
        @ObservationIgnored var guiding: Task<Void, Never>?
        /// Asks when the account ends, behind a refresh.
        @ObservationIgnored var account: Task<Void, Never>?
        /// Waits for the channels, which come before the guide.
        @ObservationIgnored var guideNext: Task<Void, Never>?
        /// The list that's kept was looked for, whether or not it was there.
        @ObservationIgnored var isOpened = false
        /// The rows on screen are being asked for: whether any answered.
        @ObservationIgnored var asking: Task<Bool?, Never>?
        /// A refresh nobody asked for, waiting for the page to settle.
        @ObservationIgnored var patience: Task<Void, Never>?
        @ObservationIgnored var isAsked = false
        /// Refresh was pressed, which Low Data Mode doesn't stop.
        @ObservationIgnored var isByHand = false
        @ObservationIgnored var retryAt = Date.distantPast
        @ObservationIgnored var guideRetryAt = Date.distantPast
        /// The guides that couldn't be read, which are all that's tried again
        /// before the next refresh.
        @ObservationIgnored var failedGuides: Set<LiveGuideKind> = []
        /// Goes up when another external guide is chosen, or none.
        @ObservationIgnored var guideChoices = 0
        /// The service answers one request at a time.
        @ObservationIgnored var takesOne = false
        @ObservationIgnored var names: LiveNameIndex?

        func cancel() {
            opening?.cancel()
            refreshing?.cancel()
            account?.cancel()
            guideNext?.cancel()
            guiding?.cancel()
            asking?.cancel()
            asking = nil
            patience?.cancel()
            opening = nil
            refreshing = nil
            account = nil
            guideNext = nil
            guiding = nil
            isOpening = false
            isAsked = false
            isByHand = false
            isRefreshing = false
            isReadingGuide = false
        }
    }

    /// A login that was looked at, so adding it doesn't ask for it all again.
    private struct Found {
        let form: LivePlaylistForm
        let login: LivePlaylistLogin
        let account: XtreamAccount
        let groups: [XtreamGroup]
        let channels: [XtreamChannel]
        let takesOne: Bool
        let at: Date
    }

    private var document = Document()
    /// What the guide lists. It isn't saved: Live opens on Vivid's own
    /// channels, or on the first playlist while there are none
    /// (`openOnPlaylist`), and starts again on another profile or server.
    private var chosen: LiveSection = .library
    /// A section has been chosen since the app opened, so `openOnPlaylist`
    /// leaves it alone: My Channels stays chosen even with nothing in it.
    @ObservationIgnored private var hasChosen = false
    /// Whose turn it was last, and what they had chosen.
    @ObservationIgnored private var before: (scope: LiveScope, section: LiveSection, hasChosen: Bool)?
    /// The channel Apple TV's box was on as the viewer left Live, for when
    /// they're back. Only while the app is open, like the section.
    @ObservationIgnored var leftOn: (section: LiveSection, channelID: String)?
    /// The one chosen in Search, which comes before that and before the one
    /// that's playing. Taken once.
    @ObservationIgnored var wantedChannel: (section: LiveSection, channelID: String)?
    private var everything = LiveRefreshEverything.idle
    @ObservationIgnored private let environment: LivePlaylistEnvironment
    @ObservationIgnored private var scope: LiveScope?
    @ObservationIgnored private var shelves: [String: Shelf] = [:]
    @ObservationIgnored private var found: Found?
    /// Whose playlists the last login was looked at for, and which that was.
    @ObservationIgnored private var checked: (form: Int, scope: LiveScope?)?
    @ObservationIgnored private var guideStore: LivePlaylistGuide?
    @ObservationIgnored private var libraryStore: LiveGuideLibrary?
    @ObservationIgnored private let pastTables = LivePastTables()
    @ObservationIgnored private var everythingTask: Task<Void, Never>?
    /// Pages showing Live, which look once a minute for what's due.
    @ObservationIgnored private var pages = 0
    @ObservationIgnored private var minder: Task<Void, Never>?
    @ObservationIgnored private var frontWatch: NSObjectProtocol?

    init(environment: LivePlaylistEnvironment = .live) {
        self.environment = environment
    }

    // MARK: Playlists

    var playlists: [LivePlaylist] {
        followScope()
        return document.entries.map(\.playlist)
    }

    func playlist(_ id: String) -> LivePlaylist? { playlists.first { $0.id == id } }

    var section: LiveSection {
        followScope()
        return chosen
    }

    /// Chooses what the guide lists, and reads it if it has to.
    func choose(_ section: LiveSection) {
        followScope()
        guard isKnown(section) else { return }
        hasChosen = true
        show(landing(for: section))
    }

    private func show(_ section: LiveSection) {
        if chosen != section {
            let old = chosen
            chosen = section
            // One that another device hid while it was open can go now.
            if case .group(let id, let group) = old, let shelf = shelves[id], shelf.filter?.hides(group) == true { arrange(id, shelf) }
        }
        if let id = section.playlistID { open(id) }
        for id in Set(members(of: section).compactMap { $0.broadcast?.playlistID }) { open(id) }
    }

    /// Live is opening. A viewer with a playlist and no channels of Vivid's
    /// own would land on an empty page, so the first playlist shows instead.
    func openOnPlaylist() {
        guard !hasChosen, section == .library, let first = playlists.first, environment.library().isEmpty else { return }
        choose(.playlist(id: first.id))
    }

    /// The last playlist has gone, and what was chosen with it.
    func forgetChoice() {
        followScope()
        hasChosen = false
        if chosen != .library { chosen = .library }
    }

    /// A playlist lists its categories and never all its channels, so one
    /// that's chosen by itself shows its first category with something to
    /// play, as the sidebar has them. It stays as it is while its list isn't
    /// here yet or everything in it is hidden, which the page then says.
    private func landing(for section: LiveSection, besides hidden: String? = nil) -> LiveSection {
        guard case .playlist(let id) = section, let shelf = shelf(id) else { return section }
        let groups = shelf.groups.filter { $0.id != hidden }
        let pinned = pins.filter { $0.playlistID == id }.map(\.group)
        guard let group = groups.first(where: { $0.count > 0 }) ?? pinned.first(where: { $0.count > 0 }) else { return section }
        return .group(playlistID: id, groupID: group.id)
    }

    /// What takes an open category's place as it's hidden: the one after it,
    /// or before it at the end, which is where the sidebar's focus goes too.
    private func successor(of groupID: String, in playlistID: String) -> LiveSection {
        let groups = groups(in: playlistID), place = groups.firstIndex { $0.id == groupID }
        let next = place.flatMap { place in (groups[(place + 1)...] + groups[..<place].reversed()).first { $0.count > 0 } }
        return next.map { .group(playlistID: playlistID, groupID: $0.id) } ?? landing(for: .playlist(id: playlistID), besides: groupID)
    }

    /// Nothing was listed for a playlist until now. Its list has arrived, or
    /// something in it shows again.
    private func landIfWaiting(_ playlistID: String) {
        guard chosen == .playlist(id: playlistID) else { return }
        let landing = landing(for: chosen)
        if chosen != landing { chosen = landing }
    }

    /// Whether a playlist's categories are put away in the sidebar.
    func isClosed(_ playlistID: String) -> Bool { entry(playlistID)?.isClosed == true }

    /// Puts them away, or brings them back. Only on this device, and the guide
    /// stays as it is.
    func setClosed(_ isClosed: Bool, _ playlistID: String) {
        guard self.isClosed(playlistID) != isClosed else { return }
        change(playlistID) { $0.isClosed = isClosed ? true : nil }
    }

    private func isKnown(_ section: LiveSection) -> Bool {
        if case .channelGroup(let id) = section { return document.channelGroups.contains { $0.id == id } }
        guard let id = section.playlistID else { return true }
        return document.entries.contains { $0.playlist.id == id }
    }

    /// The sidebar is about to show every playlist's categories.
    func sidebarOpened() {
        for playlist in playlists { open(playlist.id) }
    }

    /// The categories as the playlist names them, in the order chosen for
    /// this playlist, without the hidden ones. One that another device hid
    /// while it was open stays until something else is chosen. Headings and
    /// empty ones are there too, with a count of 0.
    func groups(in playlistID: String) -> [LivePlaylistGroup] { shelf(playlistID)?.groups ?? [] }

    func sort(of playlistID: String) -> LiveSidebarSort {
        guard let entry = entry(playlistID) else { return .playlist }
        return entry.isCustomOrder == true ? .custom : entry.sort == .name ? .name : .playlist
    }

    /// Remembered for the playlist on this device. The playlist's own order
    /// is never changed, so going back to it is exact. Nor is the viewer's.
    func setSort(_ sort: LiveSidebarSort, of playlistID: String) {
        guard self.sort(of: playlistID) != sort else { return }
        edit(playlistID, .sort) { $0.set(sort) }
        if let shelf = shelf(playlistID) { arrange(playlistID, shelf, sorts: true) }
    }

    /// The playlist channels in a section, in the playlist's order and without
    /// the hidden ones. A playlist leaves out hidden categories too. Empty for
    /// Vivid's own, which `LiveStore` has. Favourites has only the ones from
    /// playlists here: `favourites` has both kinds.
    func broadcasts(in section: LiveSection) -> [LiveBroadcast] {
        switch section {
        case .library: []
        case .favourites, .channelGroup: channels(in: section).compactMap { if case .broadcast(let broadcast) = $0 { broadcast } else { nil } }
        case .playlist(let id): shelf(id).flatMap { $0.filter?.shown(in: nil)?.channels ?? $0.contents?.channels } ?? []
        case .group(let id, let group): shelf(id).flatMap { $0.filter?.shown(in: group)?.channels ?? $0.contents?.byGroup[group] } ?? []
        }
    }

    func broadcast(_ id: String) -> LiveBroadcast? {
        guard let (playlistID, streamID) = LiveBroadcast.parts(of: id), let shelf = shelf(playlistID) else { return nil }
        return shelf.contents?.channel(streamID) ?? (document.favourites + document.channelGroups.flatMap(\.channels)).first { $0.id == id }?.broadcast
    }

    /// Only from its playlist's list, and not a favourite that has left it.
    func listed(_ id: String) -> LiveBroadcast? {
        LiveBroadcast.parts(of: id).flatMap { shelf($0.playlistID)?.contents?.channel($0.streamID) }
    }

    func status(of playlistID: String) -> Status {
        guard let shelf = shelf(playlistID) else { return .failed(.unreachable) }
        if shelf.contents != nil { return .ready }
        if let problem = shelf.problem, !shelf.isRefreshing { return .failed(problem) }
        return .loading
    }

    /// Why the list couldn't be read again, when the one shown is older.
    func problem(with playlistID: String) -> LivePlaylistError? { shelf(playlistID)?.problem }

    func isRefreshing(_ playlistID: String) -> Bool { shelf(playlistID)?.isRefreshing ?? false }

    /// When the list shown was read.
    func readAt(_ playlistID: String) -> Date? {
        let readAt = entry(playlistID)?.channelsReadAt ?? shelf(playlistID)?.contents?.readAt
        // Signed in to another account elsewhere, it hasn't been here yet.
        return readAt == .distantPast ? nil : readAt
    }

    /// Changes when the list shown is another one, as it is once something in
    /// it is hidden. A refresh that finds the same channels isn't one.
    func listVersion(of playlistID: String) -> Int { shelf(playlistID)?.version ?? 0 }

    /// Where a section's channels are in what `broadcasts(in:)` gives, without
    /// looking through them.
    func places(in section: LiveSection) -> LivePlaylistPlaces? {
        guard let id = section.playlistID, let shelf = shelf(id), let contents = shelf.contents else { return nil }
        if case .group(_, let group) = section {
            return LivePlaylistPlaces(playlistID: id, contents: contents, groupID: group, shown: shelf.filter?.shown(in: group))
        }
        return LivePlaylistPlaces(playlistID: id, contents: contents, groupID: nil, shown: shelf.filter?.shown(in: nil))
    }

    /// What's known of the account. Nil until its list has been read.
    func summary(of playlistID: String) -> LivePlaylistSummary? {
        guard let entry = entry(playlistID), let contents = shelf(playlistID)?.contents else { return nil }
        return LivePlaylistSummary(channelCount: contents.count, groupCount: contents.ownGroupCount, expires: entry.expires,
                                   maxConnections: entry.maxConnections, isEndUnknown: entry.isEndUnknown == true)
    }

    // MARK: Hiding and moving

    /// Works out what the sidebar and the lists show, once, after the list, a
    /// choice or an order has changed. `sorts` when the order may have.
    private func arrange(_ playlistID: String, _ shelf: Shelf, sorts: Bool = false) {
        guard let contents = shelf.contents else { return }
        defer { landIfWaiting(playlistID) }
        let entry = entry(playlistID), choices = entry?.sidebar
        if sorts {
            shelf.ordered = switch sort(of: playlistID) {
            case .playlist: contents.groups
            case .name: contents.groupsByName(choices)
            case .custom: entry?.sort == .name && choices?.hasOrder != true ? contents.groupsByName(choices) : contents.groups(in: choices?.order?.value?.ids ?? [])
            }
        }
        let filter = choices.flatMap { LiveSidebarFilter(contents, $0) }
        var groups = shelf.ordered
        if let choices, choices.hasPins { groups.removeAll { choices.isPinned($0.id) } }
        if let filter {
            groups = groups.filter { !filter.hides($0.id) || chosen == .group(playlistID: playlistID, groupID: $0.id) }.map(filter.counted)
        }
        if shelf.groups != groups { shelf.groups = groups }
        guard filter != nil || shelf.filter != nil, filter?.isSame(as: shelf.filter) != true else { return }
        shelf.filter = filter
        shelf.version += 1
    }

    /// Saves something hidden, shown or moved, and shows it.
    /// False when there's no room for it.
    @discardableResult
    private func editSidebar(_ playlistID: String, sorts: Bool = false, _ change: (inout LiveSidebarChoices, Int64) -> Void) -> Bool {
        followScope()
        guard document.editSidebar(playlistID, now: environment.now(), change) else { return false }
        saveEdit()
        if let shelf = shelf(playlistID) { arrange(playlistID, shelf, sorts: sorts) }
        guideStore?.namesChanged()
        return true
    }

    private func group(_ groupID: String, _ playlistID: String) -> LivePlaylistGroup? {
        shelf(playlistID)?.contents?.groups.first { $0.id == groupID }
    }

    /// Hides a category. If it's open, the one after it is shown instead. Nil
    /// for one that isn't in the playlist, or one too many.
    @discardableResult
    func hideCategory(_ groupID: String, in playlistID: String) -> LiveSidebarUndo? {
        guard let group = group(groupID, playlistID), let scope, !isPinned(groupID, in: playlistID) else { return nil }
        let old = chosen
        guard setCategory(groupID, in: playlistID, isHidden: true) else { return nil }
        return LiveSidebarUndo(name: name(of: group, in: playlistID), hidden: .category(playlistID: playlistID, groupID: groupID), scope: scope,
                               account: account(of: playlistID), shownInstead: chosen == old ? nil : chosen)
    }

    /// Edit Sidebar's eye. False when there's no room for another choice:
    /// Hide All or Show All takes none.
    @discardableResult
    func setCategory(_ groupID: String, in playlistID: String, isHidden: Bool) -> Bool {
        guard let group = group(groupID, playlistID) else { return false }
        let successor = successor(of: groupID, in: playlistID)
        if entry(playlistID)?.sidebar?.isHidden(category: groupID) ?? false != isHidden {
            guard editSidebar(playlistID, { $0.set(category: groupID, group.lastingName, isHidden: isHidden, at: $1) }) else { return false }
        }
        if isHidden, !isPinned(groupID, in: playlistID), chosen == .group(playlistID: playlistID, groupID: groupID) { show(successor) }
        return true
    }

    /// Hides or shows every category at once. Ones the service adds later
    /// follow: after Hide All they stay hidden.
    func setAllCategories(in playlistID: String, areHidden: Bool) {
        guard let entry = entry(playlistID) else { return }
        // A pinned one still shows, and otherwise there's nothing to.
        if areHidden, case .group(playlistID, let open) = chosen, !isPinned(open, in: playlistID) {
            chosen = pins.first { $0.playlistID == playlistID }.map { .group(playlistID: playlistID, groupID: $0.group.id) } ?? .playlist(id: playlistID)
        }
        // Shown already, there's nothing to say.
        guard areHidden || entry.sidebar.map({ $0.hidesNew || $0.categories.values.contains { $0.value?.isHidden == true } }) == true else { return }
        editSidebar(playlistID) { $0.setAll(isHidden: areHidden, at: $1) }
    }

    // MARK: Names

    // The playlist's own names stay in `LiveBroadcast` and `LivePlaylistGroup`,
    // as hiding, guides, events and another sign-in all go by them. The
    // viewer's are only looked up here to be shown.

    /// Nil when it goes by the playlist's.
    func viewerName(ofCategory groupID: String, in playlistID: String) -> String? { entry(playlistID)?.sidebar?.name(ofCategory: groupID) }

    /// The same for a playlist's channel, by its ID.
    func viewerName(ofChannel id: String) -> String? {
        LiveBroadcast.parts(of: id).flatMap { entry($0.playlistID)?.sidebar?.name(ofChannel: $0.streamID) }
    }

    /// What a category is shown as.
    func name(of group: LivePlaylistGroup, in playlistID: String) -> String { viewerName(ofCategory: group.id, in: playlistID) ?? group.name }

    /// What a channel is shown as, with any event in the playlist's name.
    func name(of channel: LiveBroadcast) -> String { viewerName(ofChannel: channel.id) ?? channel.name }

    /// What a short note calls a channel of either kind: the viewer's name for
    /// it, or the playlist's without the event in it.
    func noteName(ofChannel id: String, or name: String) -> String {
        broadcast(id).map { viewerName(ofChannel: id) ?? ownName(of: $0) } ?? name
    }

    /// What the playlist calls a channel, without the event in its name.
    func ownName(of channel: LiveBroadcast) -> String { Self.ownName(channel, environment.now()) }

    private static func ownName(_ channel: LiveBroadcast, _ now: Date) -> String {
        LiveEventReader(now: now).read(channel.name)?.channel ?? channel.name
    }

    /// The viewer's names for the channels a section can list, by ID.
    func channelNames(in section: LiveSection) -> [String: String] {
        followScope()
        var names: [String: String] = [:]
        for entry in document.entries where section.isPicked || section.playlistID == entry.playlist.id {
            for (stream, name) in entry.sidebar?.channelNames ?? [:] {
                if let text = name.value?.text { names["\(LiveBroadcast.prefix)\(entry.playlist.id).\(stream)"] = text }
            }
        }
        return names
    }

    /// What's needed to rename a category or a channel. Nil for a section or
    /// a row that has no name to change, and for one that has gone.
    func renaming(_ section: LiveSection) -> LiveRenaming? {
        guard case .group(let playlistID, let groupID) = section, let group = group(groupID, playlistID), let playlist = entry(playlistID)?.playlist else { return nil }
        return LiveRenaming(subject: .category(playlistID: playlistID, groupID: groupID), name: name(of: group, in: playlistID), ownName: group.name,
                            playlist: playlist.name, scope: scope, account: account(of: playlistID))
    }

    func renaming(channel id: String) -> LiveRenaming? {
        guard let channel = broadcast(id), !channel.isHeading, let playlist = entry(channel.playlistID)?.playlist else { return nil }
        let own = ownName(of: channel)
        return LiveRenaming(subject: .channel(id: id), name: viewerName(ofChannel: id) ?? own, ownName: own, playlist: playlist.name, scope: scope,
                            account: account(of: channel.playlistID))
    }

    /// Whether there's room for another name of its kind. One that has the
    /// viewer's name already can always be changed.
    func hasRoom(for renaming: LiveRenaming) -> Bool {
        followScope()
        let isNamed = switch renaming.subject {
        case .category(let playlistID, let groupID): viewerName(ofCategory: groupID, in: playlistID) != nil
        case .channel(let id): viewerName(ofChannel: id) != nil
        }
        return isNamed || LiveSidebarChoices.canName(document.entries.compactMap(\.sidebar), isChannel: !renaming.isCategory)
    }

    /// Saves what was typed. Empty, or the same as the playlist's, goes back to
    /// the playlist's. False when there's no room for it. One that has gone
    /// meanwhile, or is another account's now, is left alone.
    @discardableResult
    func rename(_ renaming: LiveRenaming, to typed: String) -> Bool {
        followScope()
        guard renaming.scope == scope else { return true }
        let text = LiveSidebarChoices.Name.tidied(typed)
        func name(_ own: String..., lasting: String? = nil) -> LiveSidebarChoices.Name? {
            text.isEmpty || own.contains { LiveSidebarChoices.Name.tidied($0) == text } ? nil : .init(text: text, own: LiveSidebarChoices.hash(of: lasting ?? own[0]))
        }
        switch renaming.subject {
        case .category(let playlistID, let groupID):
            guard let group = group(groupID, playlistID), account(of: playlistID) == renaming.account else { return true }
            let name = name(group.name, lasting: group.lastingName)
            guard name?.text != viewerName(ofCategory: groupID, in: playlistID) else { return true }
            return editSidebar(playlistID, sorts: true) { $0.rename(category: groupID, name, at: $1) }
        case .channel(let id):
            guard let channel = broadcast(id), account(of: channel.playlistID) == renaming.account else { return true }
            let name = name(ownName(of: channel), channel.name)
            guard name?.text != viewerName(ofChannel: id) else { return true }
            return editSidebar(channel.playlistID) { $0.rename(channel: channel.streamID, name, at: $1) }
        }
    }

    // MARK: Hide All

    /// Whether categories the service adds later stay hidden, which is what
    /// Hide All does.
    func hidesNewCategories(in playlistID: String) -> Bool { entry(playlistID)?.sidebar?.hidesNew ?? false }

    // MARK: Pinning

    func isPinned(_ groupID: String, in playlistID: String) -> Bool { entry(playlistID)?.sidebar?.isPinned(groupID) ?? false }

    /// The pinned categories of every playlist, in the viewer's order. One the
    /// service has dropped isn't here, and is where it was once it's back.
    var pins: [LiveSidebarPin] {
        allPins.compactMap { pin in
            guard let shelf = shelf(pin.playlistID), let group = shelf.contents?.groups.first(where: { $0.id == pin.groupID }) else { return nil }
            return LiveSidebarPin(playlistID: pin.playlistID, group: shelf.filter?.counted(group) ?? group)
        }
    }

    private var allPins: [(playlistID: String, groupID: String, place: Int)] {
        followScope()
        var pins: [(playlistID: String, groupID: String, place: Int, at: Int64)] = []
        for entry in document.entries {
            guard let sidebar = entry.sidebar else { continue }
            for (id, pin) in sidebar.pins where pin.value != nil {
                pins.append((entry.playlist.id, id, sidebar.pinPlaces[id]?.value ?? LiveSidebarChoices.lastPlace, pin.at))
            }
        }
        return pins.sorted { ($0.place, $0.at, $0.groupID) < ($1.place, $1.at, $1.groupID) }.map { ($0.playlistID, $0.groupID, $0.place) }
    }

    /// Whether there's room for another.
    var canPin: Bool { allPins.count < LiveSidebarChoices.pinLimit }

    /// Puts a category under Favourites, after the ones that are there. False
    /// when it isn't in the playlist, or is one too many.
    @discardableResult
    func pinCategory(_ groupID: String, in playlistID: String) -> Bool {
        guard let group = group(groupID, playlistID), !isPinned(groupID, in: playlistID) else { return false }
        let place = min((allPins.last?.place ?? 0) + 1, LiveSidebarChoices.lastPlace)
        return editSidebar(playlistID) { $0.pin(groupID, group.lastingName, place: place, at: $1) }
    }

    /// Puts it back in its playlist's list.
    @discardableResult
    func unpinCategory(_ groupID: String, in playlistID: String) -> Bool {
        guard isPinned(groupID, in: playlistID) else { return false }
        return editSidebar(playlistID) { $0.unpin(groupID, at: $1) } || editSidebar(playlistID) { $0.unpin(groupID, saysShown: false, at: $1) }
    }

    /// Puts a pinned category at another place in `pins`, counted without it.
    @discardableResult
    func placePin(_ groupID: String, in playlistID: String, at place: Int) -> Bool {
        let shown = pins.filter { !($0.group.id == groupID && $0.playlistID == playlistID) }
        var all = allPins
        guard let old = all.firstIndex(where: { $0.groupID == groupID && $0.playlistID == playlistID }) else { return false }
        let pin = all.remove(at: old)
        // Ones that aren't there now stay behind the one they followed.
        let index = { (next: LiveSidebarPin) in all.firstIndex { $0.groupID == next.group.id && $0.playlistID == next.playlistID } }
        let new = place < shown.count ? index(shown[max(0, place)]) : shown.last.flatMap(index).map { $0 + 1 }
        all.insert(pin, at: new ?? all.count)
        let now = environment.now()
        var document = document
        for (place, pin) in all.enumerated() where pin.place != place + 1 {
            guard document.editSidebar(pin.playlistID, now: now, { $0.pinPlaces[pin.groupID] = .init(value: place + 1, at: $1) }) else { return false }
        }
        guard document != self.document else { return true }
        self.document = document
        saveEdit()
        return true
    }

    /// The same by a step, for VoiceOver.
    func movePin(_ groupID: String, in playlistID: String, by offset: Int) {
        let pins = pins
        guard let old = pins.firstIndex(where: { $0.group.id == groupID && $0.playlistID == playlistID }), pins.indices.contains(old + offset) else { return }
        placePin(groupID, in: playlistID, at: old + offset)
    }

    /// Every category, hidden ones too, for Edit Sidebar. In the viewer's own
    /// order if there is one, whatever the sidebar is sorted by, and otherwise
    /// as the sidebar has them. The pinned ones are apart from these.
    func categories(in playlistID: String, withPinned: Bool = false) -> [LiveSidebarCategory] {
        let choices = entry(playlistID)?.sidebar, groups = editable(playlistID)
        func name(_ group: LivePlaylistGroup) -> String { choices?.name(ofCategory: group.id) ?? group.name }
        let names = Dictionary(groups.map { (name($0), 1) }, uniquingKeysWith: +)
        return groups.filter { withPinned || choices?.isPinned($0.id) != true }.map { group in
            let shown = name(group)
            return LiveSidebarCategory(id: group.id, name: shown, isHidden: choices?.isHidden(category: group.id) ?? false,
                                       count: names[shown] == 1 ? nil : group.count)
        }
    }

    private func editable(_ playlistID: String) -> [LivePlaylistGroup] {
        guard let shelf = shelf(playlistID), let contents = shelf.contents else { return [] }
        guard sort(of: playlistID) != .custom, let choices = entry(playlistID)?.sidebar, choices.hasOrder else { return shelf.ordered }
        return contents.groups(in: choices.order?.value?.ids ?? [])
    }

    /// Whether there's an order of the viewer's own to sort by.
    var hasCustomOrder: Bool {
        followScope()
        return document.entries.contains { $0.isCustomOrder == true || $0.sidebar?.hasOrder == true }
    }

    /// Puts a category first in what the sidebar shows, and the sidebar in the
    /// viewer's own order.
    func moveCategoryToTop(_ groupID: String, in playlistID: String) {
        guard let shelf = shelf(playlistID) else { return }
        place(groupID, playlistID, at: 0, in: shelf.ordered)
    }

    /// The same by a step past the ones on screen, for VoiceOver.
    func moveCategory(_ groupID: String, in playlistID: String, by offset: Int) {
        let shown = groups(in: playlistID)
        guard offset != 0, let shelf = shelf(playlistID), let old = shown.firstIndex(where: { $0.id == groupID }), shown.indices.contains(old + offset),
              let next = shelf.ordered.filter({ $0.id != groupID }).firstIndex(where: { $0.id == shown[old + offset].id }) else { return }
        place(groupID, playlistID, at: offset > 0 ? next + 1 : next, in: shelf.ordered)
    }

    /// Puts a category at another place in `categories(in:)`, counted without
    /// it, as a drag or a lifted row ends. False when there's no room for
    /// another order.
    @discardableResult
    func placeCategory(_ groupID: String, in playlistID: String, at place: Int) -> Bool {
        // Counted among the ones listed, where the pinned ones keep the place
        // they'll come back to.
        let choices = entry(playlistID)?.sidebar, others = editable(playlistID).filter { $0.id != groupID }
        let loose = others.indices.filter { choices?.isPinned(others[$0].id) != true }
        let place = place < loose.count ? loose[max(0, place)] : loose.last.map { $0 + 1 } ?? others.count
        return self.place(groupID, playlistID, at: place, in: editable(playlistID))
    }

    @discardableResult
    private func place(_ groupID: String, _ playlistID: String, at place: Int, in listed: [LivePlaylistGroup]) -> Bool {
        guard let old = listed.firstIndex(where: { $0.id == groupID }) else { return false }
        var groups = listed
        let group = groups.remove(at: old)
        groups.insert(group, at: min(max(0, place), groups.count))
        guard groups != listed else { return true }
        let now = environment.now()
        var document = document
        // The sort is one setting, so every playlist takes its own order, and
        // one without any keeps the A to Z it's in.
        for entry in document.entries where entry.isCustomOrder != true {
            let id = entry.playlist.id
            if id != playlistID, entry.sort == .name, entry.sidebar?.hasOrder != true, let ordered = shelves[id]?.ordered, !ordered.isEmpty {
                guard document.editSidebar(id, now: now, { $0.setOrder(ordered, at: $1) }), keeps(ordered, id, in: document) else { return false }
            }
            if let place = document.entries.firstIndex(where: { $0.playlist.id == id }) { document.entries[place].set(.custom) }
            document.edited(id, .sort, now: now)
        }
        guard document.editSidebar(playlistID, now: now, { $0.setOrder(groups, at: $1) }), keeps(groups, playlistID, in: document) else { return false }
        self.document = document
        saveEdit()
        for (id, shelf) in shelves { arrange(id, shelf, sorts: true) }
        return true
    }

    /// Whether an order comes back as it was given. There's a limit to how many
    /// categories one holds, and the rest follow as the playlist has them.
    private func keeps(_ groups: [LivePlaylistGroup], _ playlistID: String, in document: LivePlaylistDocument) -> Bool {
        guard let contents = shelves[playlistID]?.contents else { return true }
        let order = document.entries.first { $0.playlist.id == playlistID }?.sidebar?.order?.value?.ids ?? []
        return contents.groups(in: order).map(\.id) == groups.map(\.id)
    }

    /// Puts a playlist at another place among the playlists, counted without
    /// it.
    func placePlaylist(_ playlistID: String, at place: Int) {
        followScope()
        guard let old = document.entries.firstIndex(where: { $0.playlist.id == playlistID }) else { return }
        var entries = document.entries
        let entry = entries.remove(at: old)
        let place = min(max(0, place), entries.count)
        guard place != old else { return }
        entries.insert(entry, at: place)
        document.entries = entries
        document.playlistOrderEdited(now: environment.now())
        saveEdit()
    }

    /// The same by a step, for a menu or VoiceOver.
    func movePlaylist(_ playlistID: String, by offset: Int) {
        let ids = playlists.map(\.id)
        guard let place = ids.firstIndex(of: playlistID), ids.indices.contains(place + offset) else { return }
        placePlaylist(playlistID, at: place + offset)
    }

    /// Whether another channel can be hidden. Someone who has hidden this many
    /// one by one can hide their categories.
    var canHideChannels: Bool {
        followScope()
        return document.entries.reduce(0) { $0 + ($1.sidebar?.hiddenChannels.count ?? 0) } < LiveSidebarChoices.channelLimit
    }

    /// Leaves a playlist's channel out of its lists. It stays in Favourites,
    /// and plays on if it's playing. Nil when it can't be hidden: a heading,
    /// one that isn't in the list, or one too many. With a name, nor when the
    /// number is another channel's since.
    @discardableResult
    func hideChannel(_ id: String, named name: String? = nil) -> LiveSidebarUndo? {
        guard let (playlistID, stream) = LiveBroadcast.parts(of: id), let channel = shelf(playlistID)?.contents?.channel(stream), !channel.isHeading,
              name == nil || name == channel.name, let scope, isHidden(id) || canHideChannels else { return nil }
        guard isHidden(id) || editSidebar(playlistID, { $0.hide(channel: stream, channel.name, at: $1) }) else { return nil }
        return LiveSidebarUndo(name: self.name(of: channel), hidden: .channel(id: id), scope: scope, account: account(of: playlistID))
    }

    func showChannel(_ id: String) {
        guard isHidden(id), let (playlistID, stream) = LiveBroadcast.parts(of: id) else { return }
        editSidebar(playlistID) { $0.show(channel: stream, at: $1) }
    }

    /// Whether a channel was hidden by itself.
    func isHidden(_ id: String) -> Bool {
        guard let (playlistID, stream) = LiveBroadcast.parts(of: id) else { return false }
        return entry(playlistID)?.sidebar?.isHidden(channel: stream) ?? false
    }

    /// The channels hidden one by one, in the playlist's order. Empty until
    /// its list has been read: see `open`.
    func hiddenChannels(in playlistID: String) -> [LiveBroadcast] {
        guard let choices = entry(playlistID)?.sidebar, let contents = shelf(playlistID)?.contents else { return [] }
        return choices.hiddenChannels.compactMap { stream in contents.place(of: stream, in: nil) }.sorted().map { contents.channels[$0] }
    }

    /// How many there are, which is known before the list has been read.
    func hiddenChannelCount(in playlistID: String) -> Int {
        guard let hidden = entry(playlistID)?.sidebar?.hiddenChannels, !hidden.isEmpty else { return 0 }
        guard let contents = shelf(playlistID)?.contents else { return hidden.count }
        return hidden.count { contents.channel($0) != nil }
    }

    func showAllChannels(in playlistID: String) {
        guard entry(playlistID)?.sidebar?.hiddenChannels.isEmpty == false else { return }
        editSidebar(playlistID) { $0.showAllChannels(at: $1) }
    }

    /// Takes back one hide, and opens the category again if that's what was
    /// left. Does nothing once another profile or server has its turn, or the
    /// playlist is another account's.
    func undo(_ undo: LiveSidebarUndo) {
        followScope()
        guard undo.scope == scope else { return }
        switch undo.hidden {
        case .category(let playlistID, let groupID):
            guard account(of: playlistID) == undo.account else { return }
            setCategory(groupID, in: playlistID, isHidden: false)
            if let shown = undo.shownInstead, chosen == shown || chosen == landing(for: shown), group(groupID, playlistID) != nil {
                choose(.group(playlistID: playlistID, groupID: groupID))
            }
        case .channel(let id):
            guard let playlistID = LiveBroadcast.parts(of: id)?.playlistID, account(of: playlistID) == undo.account else { return }
            showChannel(id)
        }
    }

    /// Whether Reset Sidebar would change anything.
    func isSidebarChanged(_ playlistID: String) -> Bool {
        guard let entry = entry(playlistID) else { return false }
        if let choices = entry.sidebar, choices.hidesNew || choices.hasNames || choices.hasPins || choices.hasOrder || !choices.hiddenChannels.isEmpty
            || choices.categories.values.contains(where: { $0.value?.isHidden == true }) { return true }
        // It's in the A to Z it had before another took its own order.
        if entry.isCustomOrder == true, entry.sort == .name { return true }
        return sort(of: playlistID) == .name || (sort(of: playlistID) == .custom && !hasOrders)
    }

    /// Whether any playlist has an order of the viewer's own.
    private var hasOrders: Bool { document.entries.contains { $0.sidebar?.hasOrder == true } }

    /// Shows everything on a playlist again, under its own name and in the
    /// playlist's order. The sort
    /// is one setting, so it only stays with the viewer's own order when
    /// another playlist has one.
    func resetSidebar(_ playlistID: String) {
        guard isSidebarChanged(playlistID) else { return }
        if entry(playlistID)?.isCustomOrder == true { change(playlistID) { $0.sort = nil } }
        editSidebar(playlistID, sorts: true) { $0.reset(at: $1) }
        guard sort(of: playlistID) == .name || !hasOrders else { return }
        for playlist in playlists { setSort(.playlist, of: playlist.id) }
    }

    /// Whether a section has channels and every one of them is hidden, for the
    /// page to say so. A heading that's left still has a row, unless
    /// `headingsAside`.
    func isEverythingHidden(in section: LiveSection, headingsAside: Bool = false) -> Bool {
        func counts(_ channel: LiveBroadcast) -> Bool { !headingsAside || !channel.isHeading }
        guard let id = section.playlistID, let shelf = shelf(id), shelf.filter != nil, let contents = shelf.contents,
              !broadcasts(in: section).contains(where: counts) else { return false }
        if case .group(_, let group) = section { return contents.byGroup[group]?.contains(where: counts) == true }
        return contents.channels.contains(where: counts)
    }

    // MARK: Adding

    /// Signs in and counts the live channels, saving nothing. Throws a
    /// `LivePlaylistError`, or `CancellationError`.
    func check(_ form: LivePlaylistForm) async throws -> LivePlaylistSummary {
        followScope()
        checked = (form.hashValue, scope)
        return await Self.summary(try await find(form))
    }

    /// The add screen closed without adding.
    func forgetCheck() {
        found = nil
        checked = nil
    }

    /// Adds the account, or takes over the one already here with the same
    /// address and user name. Also throws `NotSaved`. One that was checked for
    /// another profile isn't added to this one.
    @discardableResult
    func add(_ form: LivePlaylistForm, name: String = "") async throws -> LivePlaylist {
        followScope()
        guard let owner = scope, checked.map({ $0.form != form.hashValue || $0.scope == owner }) ?? true else { throw CancellationError() }
        let found = try await find(form)
        func match() -> LivePlaylist? {
            document.entries.first { $0.playlist.server == found.login.server && $0.playlist.username == found.login.username }?.playlist
        }
        var known = match(), id = "", contents: LivePlaylistContents
        while true {
            id = known?.id ?? UUID().uuidString.lowercased()
            contents = await listed(found, id, known, owner)
            followScope()
            guard owner == scope else { throw CancellationError() }
            try Task.checkCancellation()
            // Another device can have signed that one in to another account
            // meanwhile, and this password isn't for that.
            let still = match()
            if still?.id == known?.id { break }
            known = still
        }
        guard environment.savePassword(found.login.password, id) else { throw NotSaved() }
        self.found = nil
        checked = nil
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        // Looked at again, as another add may have finished meanwhile.
        if !document.entries.contains(where: { $0.playlist.id == id }) {
            document.entries.append(.init(playlist: LivePlaylist(id: id, name: typed.isEmpty ? freeName() : typed, server: found.login.server,
                                                                 username: found.login.username)))
        }
        change(id) { entry in
            if !typed.isEmpty { entry.playlist.name = typed }
            entry.take(found.account)
        }
        document.edited(id, .login, now: environment.now())
        if known == nil || !typed.isEmpty { document.edited(id, .name, now: environment.now()) }
        saveEdit()
        shelf(id)?.cancel()
        shelf(id)?.takesOne = found.takesOne
        take(contents, id)
        // Its guide comes in behind it, for every channel.
        startGuide(id, byHand: false, waits: false)
        return document.entries.first { $0.playlist.id == id }?.playlist
            ?? LivePlaylist(id: id, name: typed, server: found.login.server, username: found.login.username)
    }

    /// Another password, or address, for a playlist that's already here. Its
    /// favourites stay.
    func signIn(_ playlistID: String, _ form: LivePlaylistForm) async throws {
        guard let playlist = entry(playlistID)?.playlist else { return }
        let owner = scope
        let found = try await find(form)
        let contents = await listed(found, playlistID, playlist, owner)
        followScope()
        guard owner == scope, entry(playlistID) != nil else { throw CancellationError() }
        try Task.checkCancellation()
        guard environment.savePassword(found.login.password, playlistID) else { throw NotSaved() }
        self.found = nil
        document.willSignIn(playlistID)
        let isAnother = entry(playlistID).map { $0.playlist.server != found.login.server || $0.playlist.username != found.login.username } ?? false
        edit(playlistID, .login) { entry in
            if isAnother { entry.forgetAccount() }
            entry.playlist.server = found.login.server
            entry.playlist.username = found.login.username
            entry.take(found.account)
        }
        shelf(playlistID)?.cancel()
        if isAnother, let scope {
            forgetAccount(playlistID, scope)
            // Said for this account too, so a device that was away can't bring
            // back what it had here before.
            document.edited(playlistID, .recording, now: environment.now())
            saveEdit()
            // The server it recorded on may be another one.
            environment.removePassword(LivePlaylistEnvironment.recordingSecret(playlistID))
            LiveRecordings.shared.forget(playlistID)
        }
        shelf(playlistID)?.takesOne = found.takesOne
        take(contents, playlistID)
        // The guide the viewer added is matched to the new channels at once.
        if isAnother { await matchGuides(playlistID, contents) }
        startGuide(playlistID, byHand: true, waits: false)
    }

    /// What a login found, as a playlist's list. A service can turn its
    /// categories away at any moment. The same account's from before stay,
    /// and the next refresh asks again. So do the days its events were named
    /// on.
    private func listed(_ found: Found, _ playlistID: String, _ playlist: LivePlaylist?, _ owner: LiveScope?) async -> LivePlaylistContents {
        var saved: LivePlaylistContents?
        if let playlist, playlist.server == found.login.server, playlist.username == found.login.username, let owner {
            saved = shelf(playlistID)?.contents
            if saved == nil { saved = await savedList(playlistID, owner) }
        }
        return await Self.contents(found, playlistID, after: saved)
    }

    func rename(_ playlistID: String, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        guard name != entry(playlistID)?.playlist.name else { return }
        edit(playlistID, .name) { $0.playlist.name = name }
    }

    // MARK: Recording

    /// Whether the playlist comes from a Dispatcharr server, which can record.
    func offersRecording(_ playlistID: String) -> Bool {
        entry(playlistID).map { $0.isDispatcharr == true || $0.recording != nil } ?? false
    }

    func recordingLink(of playlistID: String) -> LiveRecordingLink? { entry(playlistID)?.recording }

    /// Nil when it isn't connected, or the Keychain can't be read just now.
    func recordingLogin(of playlistID: String) -> LiveRecordingLogin? {
        guard let link = entry(playlistID)?.recording, let key = try? environment.password(LivePlaylistEnvironment.recordingSecret(playlistID)), !key.isEmpty else { return nil }
        return LiveRecordingLogin(server: link.server, key: key)
    }

    /// Keeps the key in the Keychain, and who it's for with the playlist.
    func connectRecording(_ link: LiveRecordingLink, key: String, to playlistID: String) throws {
        guard entry(playlistID) != nil else { throw CancellationError() }
        guard environment.savePassword(key, LivePlaylistEnvironment.recordingSecret(playlistID)) else { throw NotSaved() }
        edit(playlistID, .recording) { $0.recording = link }
    }

    /// On all the person's devices. Another app may be using the same key, so
    /// the server isn't told to throw it away.
    func disconnectRecording(_ playlistID: String) {
        guard entry(playlistID)?.recording != nil else { return }
        environment.removePassword(LivePlaylistEnvironment.recordingSecret(playlistID))
        edit(playlistID, .recording) { $0.recording = nil }
    }

    /// What the server lets this user do now, for all the person's devices.
    func recordingAccessChanged(_ playlistID: String, to link: LiveRecordingLink) {
        guard let now = entry(playlistID)?.recording, now.server == link.server, !now.isSame(as: link) else { return }
        edit(playlistID, .recording) { $0.recording = link }
    }

    func recordingNeedsSignIn(_ playlistID: String) {
        guard entry(playlistID)?.recording?.needsSignIn == false else { return }
        change(playlistID) { $0.recording?.needsSignIn = true }
    }

    /// The server took the key, whatever it said of it before.
    func recordingAnswered(_ playlistID: String) {
        guard entry(playlistID)?.recording?.needsSignIn == true else { return }
        change(playlistID) { $0.recording?.needsSignIn = false }
    }

    /// Takes its password, saved list and favourites with it.
    func remove(_ playlistID: String) {
        guard entry(playlistID) != nil, let scope else { return }
        libraryStore?.removeAll(playlistID)
        document.remove(playlistID, now: environment.now())
        saveEdit()
        forget(playlistID, scope)
        guideStore?.channelsChanged()
    }

    /// What a playlist leaves behind once it's off the list.
    private func forget(_ playlistID: String, _ scope: LiveScope) {
        if scope == self.scope {
            shelves.removeValue(forKey: playlistID)?.cancel()
            pastTables.forget(playlistID)
            if chosen.playlistID == playlistID { chosen = .library }
        }
        LiveRecordingPlaces.forget(playlistID, scope)
        environment.removePassword(playlistID)
        environment.removePassword(LivePlaylistEnvironment.guideSecret(playlistID))
        environment.removePassword(LivePlaylistEnvironment.recordingSecret(playlistID))
        environment.disk.remove(playlistID, scope)
    }

    /// A playlist is for another account now. That one's numbers for channels
    /// and categories are its own, so nothing kept of the one before is used
    /// with it.
    private func forgetAccount(_ playlistID: String, _ scope: LiveScope) {
        LiveRecordingPlaces.forget(playlistID, scope)
        if scope == self.scope {
            if let shelf = shelves[playlistID] {
                shelf.cancel()
                shelf.contents = nil
                shelf.groups = []
                shelf.ordered = []
                shelf.filter = nil
                shelf.version += 1
                shelf.names = nil
                shelf.takesOne = false
                shelf.failedGuides = []
            }
            libraryStore?.accountChanged(playlistID)
            pastTables.forget(playlistID)
            guideStore?.forget(playlistID)
            if case .group(playlistID, _) = chosen { chosen = .playlist(id: playlistID) }
        }
        environment.disk.removeGuide(playlistID, scope, .own)
        environment.disk.removeLists(playlistID, scope)
    }

    /// "Playlist", then "Playlist 2".
    private func freeName() -> String {
        let name = String(localized: "Playlist"), taken = Set(document.entries.map(\.playlist.name))
        var free = name, number = 2
        while taken.contains(free) {
            free = name + " " + String(number)
            number += 1
        }
        return free
    }

    /// Tries each address the form could mean. A clear answer from one ends
    /// it: only an address that doesn't answer is worth another.
    private func find(_ form: LivePlaylistForm) async throws -> Found {
        if let found, found.form == form, environment.now().timeIntervalSince(found.at) < 10 * 60 { return found }
        found = nil
        let logins = try XtreamLogin.logins(from: form), client = environment.client
        var problem = LivePlaylistError.unreachable
        for (place, login) in logins.enumerated() {
            var hasAnswered = false
            do {
                let account = try await client.account(login, isQuick: place < logins.count - 1)
                hasAnswered = true
                guard account.isActive else { throw LivePlaylistError.expired }
                let lists = try await client.lists(login, takesOne: false, needsGroups: false)
                let channels = await Self.unique(lists.channels)
                guard channels.contains(where: { !XtreamReply.isHeading($0.name) }) else { throw LivePlaylistError.noLiveChannels }
                let found = Found(form: form, login: login, account: account, groups: lists.groups, channels: channels, takesOne: lists.takesOne,
                                  at: environment.now())
                self.found = found
                return found
            } catch {
                problem = try Self.problem(error)
                // It took the login, so whatever went wrong after that is no
                // reason to send it anywhere else. Nor is a certificate that
                // isn't trusted: the login isn't sent again without any.
                if hasAnswered || problem != .unreachable || error as? XtreamClient.Failure == .untrusted { break }
            }
        }
        throw problem
    }

    private static func problem(_ error: Error) throws -> LivePlaylistError {
        if error is CancellationError { throw error }
        if let problem = error as? LivePlaylistError { return problem }
        return error as? XtreamClient.Failure == .wrongLogin ? .wrongLogin : .unreachable
    }

    /// The first under each number, as the list that's kept has them, so a
    /// login isn't said to have a channel that the list then leaves out.
    private nonisolated static func unique(_ channels: [XtreamChannel]) async -> [XtreamChannel] {
        var seen = Set<Int>()
        return channels.filter { seen.insert($0.id).inserted }
    }

    /// Off the main actor, as is the next: both go through every channel.
    private nonisolated static func summary(_ found: Found) async -> LivePlaylistSummary {
        LivePlaylistSummary(channelCount: Set(found.channels.lazy.filter { !XtreamReply.isHeading($0.name) }.map(\.id)).count,
                            groupCount: Set(found.groups.map(\.id)).count, expires: found.account.expires,
                            maxConnections: found.account.maxConnections, isEndUnknown: found.account.isEndUnknown)
    }

    private nonisolated static func contents(_ found: Found, _ id: String, after before: LivePlaylistContents? = nil) async -> LivePlaylistContents {
        LivePlaylistContents(groups: found.groups.isEmpty ? (before?.groups ?? []).map { XtreamGroup(id: $0.id, name: $0.name) } : found.groups, channels: found.channels, playlistID: id,
                             login: found.login, readAt: found.at, after: before)
    }

    // MARK: Lists

    /// Shows the saved list and its guides, then has whatever is old read
    /// again. Does nothing when there's nothing to do, so it can be called
    /// whenever a page shows.
    func open(_ playlistID: String) {
        guard let shelf = shelf(playlistID), let scope, shelf.opening == nil else { return }
        guard shelf.contents == nil else { return refreshIfDue(playlistID) }
        shelf.isOpening = true
        shelf.opening = Task {
            let saved = await savedList(playlistID, scope)
            guard isCurrent(shelf, playlistID), !Task.isCancelled else { return }
            shelf.isOpened = true
            // A reading that finished meanwhile is newer.
            if shelf.contents == nil, let saved {
                describeFavourites(playlistID, saved)
                show(saved, playlistID, shelf)
            }
            if let contents = shelf.contents { await library.open(playlistID, contents) }
            guard isCurrent(shelf, playlistID), !Task.isCancelled else { return }
            shelf.isOpening = false
            shelf.opening = nil
            guideStore?.guidesChanged()
            refreshIfDue(playlistID)
        }
    }

    /// The list that's kept. After a sign-in to another account it's the old
    /// one's until the new one's has been read.
    private func savedList(_ playlistID: String, _ scope: LiveScope) async -> LivePlaylistContents? {
        guard let entry = entry(playlistID), !entry.isAwaitingList else { return nil }
        return await environment.disk.read(playlistID, account: Self.account(of: entry.playlist), scope)
    }

    /// Tells the lists of the accounts a playlist has been for apart.
    private func account(of playlistID: String) -> String { entry(playlistID).map { Self.account(of: $0.playlist) } ?? "" }

    private static func account(of playlist: LivePlaylist) -> String { playlist.server.absoluteString + "\u{0}" + playlist.username }

    /// How often the playlist refreshes by itself, counted from the last time
    /// it worked. Remembered for the playlist on this device.
    func refreshInterval(of playlistID: String) -> LiveRefreshInterval { entry(playlistID)?.interval ?? .day }

    func setRefreshInterval(_ interval: LiveRefreshInterval, of playlistID: String) {
        guard refreshInterval(of: playlistID) != interval else { return }
        edit(playlistID, .interval) { $0.interval = interval == .day ? nil : interval }
    }

    /// What's running, when each was last done and what went wrong. Nil for a
    /// playlist that has gone.
    func refreshState(of playlistID: String) -> LivePlaylistRefresh? {
        guard let entry = entry(playlistID), let shelf = shelf(playlistID) else { return nil }
        return LivePlaylistRefresh(
            running: shelf.isRefreshing ? .channels : shelf.isReadingGuide ? .guide : nil, channelsReadAt: readAt(playlistID),
            guideReadAt: entry.guideReadAt, channelsProblem: shelf.problem, guideProblem: shelf.guideProblem)
    }

    /// What reading the playlist's own whole guide last took. Nil when it
    /// hasn't been, or the service has none.
    func guideReceipt(of playlistID: String) -> LiveGuideReceipt? { entry(playlistID)?.whole?.receipt }

    /// How refreshing every playlist is going.
    var refreshingEverything: LiveRefreshEverything {
        followScope()
        return everything
    }

    /// Refreshes every playlist and its guide: the one on screen first, then
    /// the others, each on its own, so a slow one holds up nothing else.
    /// Comes straight back, and does nothing while it's already running.
    func refreshEverything() {
        followScope()
        guard everything != .running, !document.entries.isEmpty, environment.isOn() else { return }
        everything = .running
        everythingTask?.cancel()
        var ids = document.entries.map(\.playlist.id)
        if let shown = chosen.playlistID, let place = ids.firstIndex(of: shown) { ids.insert(ids.remove(at: place), at: 0) }
        everythingTask = Task {
            let first = Task { await refreshGuide(ids[0]) }
            // The others start once its channels are in, or it's plainly slow.
            for _ in 0..<60 where shelf(ids[0])?.refreshing != nil || shelf(ids[0])?.isRefreshing == true {
                try? await Task.sleep(for: .milliseconds(25))
            }
            await withTaskGroup(of: Void.self) { group in
                for id in ids.dropFirst() { group.addTask { await self.refreshGuide(id) } }
            }
            await first.value
            guard !Task.isCancelled else { return }
            everything = failure(among: ids) ?? .done
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { everything = .idle }
        }
    }

    private func failure(among ids: [String]) -> LiveRefreshEverything? {
        for id in ids {
            guard let state = refreshState(of: id) else { continue }
            if let problem = state.channelsProblem { return .failed(playlistID: id, .channels(problem)) }
            if let problem = state.guideProblem { return .failed(playlistID: id, .guide(problem)) }
        }
        return nil
    }

    /// Reads the channels again and then the guide, the playlist's own and its
    /// external one, matched to the new channels. Comes back when both are
    /// done, whether or not they worked. Asking while a refresh is running
    /// waits for that one.
    func refreshGuide(_ playlistID: String) async {
        // The rows on screen are asked for along with the channels, as they're
        // what someone is waiting to see.
        if let shelf = shelf(playlistID), shelf.asking == nil, !shelf.takesOne, environment.isOn(), entry(playlistID)?.isAwaitingList == false {
            shelf.asking = Task { await guideStore?.refreshVisible(playlistID) ?? nil }
        }
        await refresh(playlistID)
        startGuide(playlistID, byHand: true, waits: false)
        await shelf(playlistID)?.guiding?.value
    }

    /// Reads the list again now, and shows it the moment it's here. Comes back
    /// when that's done, whether or not it worked: `problem(with:)` says.
    func refresh(_ playlistID: String) async {
        guard let shelf = shelf(playlistID) else { return }
        startChannels(playlistID, shelf)
        _ = await shelf.refreshing?.value
    }

    // MARK: Refreshing

    /// Has a playlist refreshed when it's time to: its channels and then its
    /// guide. One that failed waits a while, and then only what failed is
    /// tried again.
    private func refreshIfDue(_ playlistID: String) {
        guard let entry = entry(playlistID), let shelf = shelf(playlistID), environment.isOn(), shelf.opening == nil, shelf.refreshing == nil
        else { return }
        let now = environment.now(), interval = (entry.interval ?? .day).seconds
        func isOld(_ date: Date?) -> Bool { date.map { abs(now.timeIntervalSince($0)) >= interval } ?? true }
        let areChannelsOld = isOld(readAt(playlistID)), isGuideOld = isOld(entry.guideReadAt)
        // Caches can be cleared.
        let isListMissing = shelf.isOpened && shelf.contents == nil
        let isMissing = shelf.contents != nil && LiveGuideKind.allCases.contains { kind in
            (kind == .own ? entry.whole : entry.guide) != nil && libraryStore?.has(playlistID, kind) != true
        }
        // A guide that failed waits by itself, and has the channels left alone.
        let canReadGuide = now >= shelf.guideRetryAt, isRetry = shelf.guideRetryAt != .distantPast
        // A page can open again at any point of this, and mustn't start it over.
        guard shelf.guideNext == nil else { return }
        let isAllDue = areChannelsOld || (isGuideOld && entry.guideReadAt != nil && !isRetry && shelf.guiding == nil)
        if isAllDue || isListMissing {
            guard now >= shelf.retryAt else { return }
            startChannels(playlistID, shelf)
            guard canReadGuide, let refreshing = shelf.refreshing else { return }
            shelf.guideNext = Task {
                // Without the new channels there's nothing to match one to.
                let worked = await refreshing.value
                guard isCurrent(shelf, playlistID), !Task.isCancelled else { return }
                shelf.guideNext = nil
                guard worked else { return }
                // A list that had only gone from here may still have its guide.
                if isAllDue { startGuide(playlistID, byHand: false, waits: true) } else { refreshIfDue(playlistID) }
            }
        } else if isGuideOld || isMissing || !shelf.failedGuides.isEmpty {
            guard shelf.guiding == nil, canReadGuide else { return }
            startGuide(playlistID, byHand: false, waits: true, only: isGuideOld || isMissing ? nil : shelf.failedGuides)
        }
    }

    private func startChannels(_ playlistID: String, _ shelf: Shelf) {
        guard shelf.refreshing == nil, environment.isOn(), entry(playlistID) != nil else { return }
        shelf.isRefreshing = true
        shelf.refreshing = Task {
            let worked = await readChannels(playlistID, shelf)
            guard isCurrent(shelf, playlistID), !Task.isCancelled else { return false }
            shelf.refreshing = nil
            shelf.isRefreshing = false
            return worked
        }
    }

    private func readChannels(_ playlistID: String, _ shelf: Shelf) async -> Bool {
        guard let playlist = entry(playlistID)?.playlist, let scope else { return false }
        let client = environment.client, before = shelf.contents
        func isWanted() -> Bool { isCurrent(shelf, playlistID) && !Task.isCancelled }
        do {
            guard let login = try login(playlist) else { throw LivePlaylistError.wrongLogin }
            var known = before
            if before == nil, !shelf.isOpened {
                // Refreshed before anyone opened it. What's kept has categories
                // to lose all the same, and days its events were named on.
                known = await savedList(playlistID, scope)
                guard isWanted() else { return false }
            }
            let lists = try await client.lists(login, takesOne: shelf.takesOne, needsGroups: known.map { $0.ownGroupCount > 0 } == true)
            guard isWanted() else { return false }
            shelf.takesOne = lists.takesOne
            let (contents, isSame) = await Self.contents(lists, playlistID, login, environment.now(), known, isShown: before != nil)
            guard isWanted() else { return false }
            // An empty list where there was one is the service having a bad
            // day more often than a playlist with nothing on it. It can also
            // be how it says the account is over.
            guard contents.count > 0 else { throw LivePlaylistError.noLiveChannels }
            shelf.problem = nil
            shelf.retryAt = .distantPast
            if isSame {
                change(playlistID) { $0.channelsReadAt = contents.readAt }
                describeFavourites(playlistID, contents)
                guideStore?.listReadAgain()
            } else {
                take(contents, playlistID)
            }
            await matchGuides(playlistID, shelf.contents ?? contents)
            guard isWanted() else { return false }
            // When the account ends can have changed, which nothing waits for.
            shelf.account?.cancel()
            let account = Task {
                // Someone may have signed in to another one meanwhile.
                guard let account = try? await client.account(login), isWanted() else { return }
                change(playlistID) { $0.take(account) }
            }
            shelf.account = account
            if shelf.takesOne { await account.value }
            return isWanted()
        } catch {
            guard isWanted() else { return false }
            var problem = (try? Self.problem(error)) ?? .unreachable
            if problem != .wrongLogin, error as? XtreamClient.Failure != .unreachable, let login = try? login(playlist) {
                problem = await Self.reason(client, login) ?? problem
                guard isWanted() else { return false }
            }
            shelf.problem = problem
            shelf.retryAt = environment.now().addingTimeInterval(Self.retryAfter)
            return false
        }
    }

    /// Opens the guides that are kept, if they aren't yet, and matches them to
    /// a list.
    private func matchGuides(_ playlistID: String, _ contents: LivePlaylistContents) async {
        await library.open(playlistID, contents)
        await library.listChanged(playlistID, contents)
    }

    /// Whether the account is why its lists can't be read.
    private nonisolated static func reason(_ client: XtreamClient, _ login: LivePlaylistLogin) async -> LivePlaylistError? {
        do {
            return try await client.account(login).isActive ? nil : .expired
        } catch { return error as? XtreamClient.Failure == .wrongLogin ? .wrongLogin : nil }
    }

    /// Off the main actor, with the list compared to the one from before when
    /// that's the one that's shown.
    private nonisolated static func contents(_ lists: XtreamClient.Lists, _ id: String, _ login: LivePlaylistLogin, _ now: Date,
                                             _ before: LivePlaylistContents?, isShown: Bool) async -> (LivePlaylistContents, isSame: Bool) {
        let contents = LivePlaylistContents(groups: lists.groups, channels: lists.channels, playlistID: id, login: login, readAt: now, after: before)
        return (contents, isShown && before?.isSame(as: contents) == true)
    }

    /// Reads a playlist's guides again: the rows on screen straight away, one
    /// by one, and behind them the whole of its own and then the external one.
    /// `waits` for one nobody asked for, which lets the page settle first.
    private func startGuide(_ playlistID: String, byHand: Bool, waits: Bool, only: Set<LiveGuideKind>? = nil) {
        guard let shelf = shelf(playlistID), environment.isOn() else { return }
        if !waits {
            shelf.isAsked = true
            shelf.patience?.cancel()
        }
        // A press counts for a refresh that was already waiting to begin.
        if byHand { shelf.isByHand = true }
        guard shelf.guiding == nil else {
            // The whole of it is on its way already. The rows on screen are
            // still asked for now.
            if byHand, shelf.asking == nil { Task { await guideStore?.refreshVisible(playlistID) } }
            shelf.asking = nil
            return
        }
        shelf.isReadingGuide = true
        shelf.guiding = Task {
            await readGuide(playlistID, shelf, waits: waits, only: only)
            guard isCurrent(shelf, playlistID), !Task.isCancelled else { return }
            shelf.guiding = nil
            shelf.isAsked = false
            shelf.isByHand = false
            shelf.isReadingGuide = false
        }
    }

    private func readGuide(_ playlistID: String, _ shelf: Shelf, waits: Bool, only: Set<LiveGuideKind>?) async {
        let readings = library.readings(of: playlistID, .external), choices = shelf.guideChoices
        let visible = shelf.asking ?? Task { only == nil ? await guideStore?.refreshVisible(playlistID) ?? nil : nil }
        shelf.asking = nil
        if waits, !shelf.isAsked {
            let patience = environment.guidePatience, nap = Task { _ = try? await Task.sleep(for: patience) }
            shelf.patience = nap
            await withTaskCancellationHandler { await nap.value } onCancel: { nap.cancel() }
        }
        func isWanted() -> Bool { isCurrent(shelf, playlistID) && !Task.isCancelled }
        var outcomes: [LiveGuideKind: LiveGuideLibrary.Outcome] = [:]
        for kind in LiveGuideKind.allCases where only?.contains(kind) != false {
            guard isWanted() else { return }
            // One the viewer added since this began was read as it was added.
            if kind == .external, library.readings(of: playlistID, .external) != readings { continue }
            outcomes[kind] = await library.refresh(playlistID, kind, byHand: shelf.isByHand)
        }
        let answered = await visible.value
        guard isWanted() else { return }
        // The list may have been read again meanwhile.
        if let contents = shelf.contents { await matchGuides(playlistID, contents) }
        guard isWanted() else { return }
        // How the one before it did says nothing of the one chosen since.
        if shelf.guideChoices != choices { outcomes[.external] = nil }
        settle(playlistID, shelf, outcomes, answered)
    }

    private func settle(_ playlistID: String, _ shelf: Shelf, _ outcomes: [LiveGuideKind: LiveGuideLibrary.Outcome], _ answered: Bool?) {
        let now = environment.now()
        var problem: LivePlaylistRefresh.GuideProblem?, isDone = true
        let before = entry(playlistID)?.whole
        shelf.failedGuides = []
        if let own = outcomes[.own] {
            switch own {
            case .done, .unchanged: break
            case .later: isDone = false
            case .failed(let own) where [.unreachable, .untrusted, .notSaved].contains(own):
                // Asking channel by channel may still do.
                shelf.failedGuides.insert(.own)
                isDone = false
                if answered != true { problem = own == .notSaved ? .notSaved : .playlist(.unreachable) }
            case .unavailable(let reason):
                shelf.failedGuides.insert(.own)
                isDone = false
                problem = .playlist(reason)
            case .failed where before != nil && (answered != true || before?.summary.until ?? .distantPast > now):
                // There was one before, so this is a refresh that didn't work,
                // whatever a row or two on screen could say. Once that one is
                // over, a service that has given it up is like any without.
                shelf.failedGuides.insert(.own)
                isDone = false
                if answered != true { problem = .playlist(.unreachable) }
            case .failed, .none:
                // It has no whole guide, so channel by channel is all there is.
                if answered == false {
                    isDone = false
                    problem = .playlist(.unreachable)
                }
            }
        }
        switch outcomes[.external] {
        case .failed(let external):
            shelf.failedGuides.insert(.external)
            problem = problem ?? .external(external)
        case .unavailable:
            shelf.failedGuides.insert(.external)
            problem = problem ?? .external(.unreachable)
        // Not a problem, but it's still to be read.
        case .later: shelf.failedGuides.insert(.external)
        case .done, .unchanged, Optional.none, .some(.none): break
        }
        shelf.guideProblem = problem
        let isTriedAgain = !isDone || !shelf.failedGuides.isEmpty
        shelf.guideRetryAt = isTriedAgain ? now.addingTimeInterval(Self.guideRetryAfter) : .distantPast
        if isDone, outcomes[.own] != nil { change(playlistID) { $0.guideReadAt = now } }
    }

    // MARK: Pages

    /// Live is on screen. What's due is refreshed now, once a minute while it
    /// stays, and whenever Vivid comes back to the front. Nothing at all for
    /// someone with no playlist. What another device changed is looked for with
    /// it, but not on the way back, as every saved profile is synced then.
    func pageAppeared() {
        pages += 1
        refreshDue()
        environment.watched()
        guard minder == nil else { return }
        minder = Task { [weak self, every = environment.watchedEvery] in
            while !Task.isCancelled {
                try? await Task.sleep(for: every)
                guard !Task.isCancelled, let self else { return }
                refreshDue()
                environment.watched()
            }
        }
        guard frontWatch == nil else { return }
        frontWatch = NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                // Live may have been left since.
                if let self, self.pages > 0 { self.refreshDue() }
            }
        }
    }

    func pageDisappeared() {
        pages = max(0, pages - 1)
        guard pages == 0 else { return }
        minder?.cancel()
        minder = nil
    }

    private func refreshDue() {
        for playlist in playlists { refreshIfDue(playlist.id) }
    }

    private func login(_ playlist: LivePlaylist) throws -> LivePlaylistLogin? {
        guard let password = try environment.password(playlist.id), !password.isEmpty else { return nil }
        return LivePlaylistLogin(server: playlist.server, username: playlist.username, password: password)
    }

    /// Another list, just read from the service.
    private func take(_ contents: LivePlaylistContents, _ playlistID: String) {
        guard let entry = entry(playlistID), let shelf = shelf(playlistID), let scope else { return }
        shelf.problem = nil
        shelf.retryAt = .distantPast
        environment.disk.write(contents, playlistID, account: Self.account(of: entry.playlist), scope)
        let wasAwaited = entry.isAwaitingList
        change(playlistID) { $0.channelsReadAt = contents.readAt }
        describeFavourites(playlistID, contents)
        if wasAwaited || entry.isUnchecked == true { checkSidebar(playlistID, contents, channels: wasAwaited) }
        show(contents, playlistID, shelf)
        // Favourites were on screen before the new account's list was here.
        if wasAwaited { guideStore?.forget(playlistID) }
    }

    /// The favourites from a list are named as it has them now, which one from
    /// another device or a list read before this may not be.
    private func describeFavourites(_ playlistID: String, _ contents: LivePlaylistContents) {
        var described = document
        described.describeFavourites(of: playlistID, contents.channel)
        guard described != document else { return }
        document = described
        saveDocument()
    }

    /// What was hidden and pinned was on the account before this one. Its
    /// categories can come later than its channels do.
    private func checkSidebar(_ playlistID: String, _ contents: LivePlaylistContents, channels: Bool) {
        guard entry(playlistID)?.sidebar != nil else { return }
        let before = document
        document.editSidebar(playlistID, now: environment.now()) {
            if channels {
                let now = environment.now()
                $0.check(channels: contents.channel, at: $1)
                $0.check(channelNames: { contents.channel($0).map { Self.ownName($0, now) } }, at: $1)
            }
            // Until its categories come there's only Vivid's own, which says
            // nothing of them.
            if contents.ownGroupCount > 0 { $0.check(contents.groups, at: $1) }
        }
        change(playlistID) { $0.isUnchecked = contents.ownGroupCount == 0 ? true : nil }
        if document != before { saveEdit() }
    }

    private func show(_ contents: LivePlaylistContents, _ playlistID: String, _ shelf: Shelf) {
        let old = shelf.contents
        shelf.contents = contents
        shelf.version += 1
        shelf.names = nil
        keepOrder(playlistID, contents)
        arrange(playlistID, shelf, sorts: true)
        // The category has gone from the list, but the playlist hasn't.
        if case .group(playlistID, let group) = chosen, contents.byGroup[group] == nil, !contents.groups.contains(where: { $0.id == group }) {
            chosen = .playlist(id: playlistID)
        }
        landIfWaiting(playlistID)
        guideStore?.channelsChanged()
        // Letting go of 50,000 channels takes a moment, which isn't spent here.
        if let old { Task.detached(priority: .utility) { withExtendedLifetime(old) {} } }
    }

    /// Another playlist was put in the viewer's own order before this one was
    /// here: it keeps the A to Z it was in, as an order of its own.
    private func keepOrder(_ playlistID: String, _ contents: LivePlaylistContents) {
        guard let entry = entry(playlistID), entry.isCustomOrder == true, entry.sort == .name, entry.sidebar?.hasOrder != true, contents.ownGroupCount > 0 else { return }
        let groups = contents.groupsByName(entry.sidebar)
        var document = document
        // With more than an order can hold it stays in the A to Z it's in.
        guard document.editSidebar(playlistID, now: environment.now(), { $0.setOrder(groups, at: $1) }), keeps(groups, playlistID, in: document) else { return }
        self.document = document
        change(playlistID) { $0.sort = nil }
        saveEdit()
    }

    // MARK: Favourites

    /// Both kinds, in the order chosen. One of Vivid's own channels that was
    /// removed isn't listed, and is again if it's added back.
    var favourites: [LiveFavourite] {
        followScope()
        let listed = listed(document.favourites)
        // Two that are level stay in the viewer's own order.
        let isBefore: ((item: LiveFavourite, addedAt: Date), (item: LiveFavourite, addedAt: Date)) -> Bool
        switch document.favouriteSort ?? .custom {
        case .custom: return listed.map(\.item)
        case .name:
            let names = channelNames(in: .favourites)
            func name(_ favourite: LiveFavourite) -> String { names[favourite.id] ?? favourite.name }
            isBefore = { name($0.item).localizedStandardCompare(name($1.item)) == .orderedAscending }
        case .added: isBefore = { $0.addedAt > $1.addedAt }
        }
        return listed.enumerated().sorted { lhs, rhs in
            isBefore(lhs.element, rhs.element) || (!isBefore(rhs.element, lhs.element) && lhs.offset < rhs.offset)
        }.map(\.element.item)
    }

    private func listed(_ channels: [Document.Favourite]) -> [(item: LiveFavourite, addedAt: Date)] {
        guard !channels.isEmpty else { return [] }
        let hasOwn = channels.contains { LiveBroadcast.parts(of: $0.id) == nil }
        let own = hasOwn ? Dictionary(environment.library().map { ($0.id, $0) }) { first, _ in first } : [:]
        return channels.compactMap { channel in
            let item = channel.broadcast.map(LiveFavourite.broadcast) ?? own[channel.id].map(LiveFavourite.channel)
            return item.map { ($0, channel.addedAt ?? .distantPast) }
        }
    }

    /// Remembered for this server and profile on this device. The viewer's own
    /// order is kept whichever is chosen.
    var favouriteSort: LiveFavouriteSort {
        followScope()
        return document.favouriteSort ?? .custom
    }

    func setFavouriteSort(_ sort: LiveFavouriteSort) {
        guard favouriteSort != sort else { return }
        document.favouriteSort = sort == .custom ? nil : sort
        document.sortEdited(now: environment.now())
        saveEdit()
    }

    func isFavourite(_ id: String) -> Bool {
        followScope()
        return document.favourites.contains { $0.id == id }
    }

    /// Marks a channel of either kind, by its ID, or takes the mark off. A new
    /// one goes last in the viewer's own order.
    func setFavourite(_ id: String, _ isFavourite: Bool) {
        guard self.isFavourite(id) != isFavourite else { return }
        if isFavourite {
            let broadcast = broadcast(id)
            // One of a playlist's has to be in it.
            guard broadcast != nil || !id.hasPrefix(LiveBroadcast.prefix) else { return }
            document.addFavourite(id, broadcast, now: environment.now())
        } else {
            document.removeFavourite(id, now: environment.now())
        }
        saveEdit()
    }

    /// Puts a favourite at another place in the list, counted without it, as
    /// a drag or a lifted row ends. Only the viewer's own order can be
    /// changed, so it does nothing while another is shown.
    func moveFavourite(_ id: String, to place: Int) {
        let listed = favourites.map(\.id), others = listed.filter { $0 != id }
        guard favouriteSort == .custom, listed.contains(id), let old = document.favourites.firstIndex(where: { $0.id == id }) else { return }
        let place = min(max(0, place), others.count)
        var order = document.favourites
        let favourite = order.remove(at: old)
        // Beside its new neighbour, as some that aren't listed just now may
        // be in between.
        let new: Int? = if place > 0 {
            order.firstIndex { $0.id == others[place - 1] }.map { $0 + 1 }
        } else {
            others.first.flatMap { first in order.firstIndex { $0.id == first } }
        }
        order.insert(favourite, at: new ?? old)
        guard order != document.favourites else { return }
        document.favourites = order
        document.orderEdited(now: environment.now())
        saveEdit()
    }

    /// The same by a step, for a menu or VoiceOver.
    func moveFavourite(_ id: String, by offset: Int) {
        let listed = favourites.map(\.id)
        guard let place = listed.firstIndex(of: id), listed.indices.contains(place + offset) else { return }
        moveFavourite(id, to: place + offset)
    }

    // MARK: Groups

    /// The viewer's own, in their order.
    var channelGroups: [LiveChannelGroup] {
        followScope()
        return document.channelGroups.map { LiveChannelGroup(id: $0.id, name: $0.name) }
    }

    func channelGroup(_ id: String) -> LiveChannelGroup? { channelGroups.first { $0.id == id } }

    /// What Favourites or a group lists, channels of either kind. Empty for
    /// any other section.
    func channels(in section: LiveSection) -> [LiveFavourite] {
        section == .favourites ? favourites : listed(members(of: section)).map(\.item)
    }

    private func members(of section: LiveSection) -> [Document.Favourite] {
        followScope()
        switch section {
        case .favourites: return document.favourites
        case .channelGroup(let id): return document.channelGroups.first { $0.id == id }?.channels ?? []
        case .library, .playlist, .group: return []
        }
    }

    func isInGroup(_ groupID: String, _ id: String) -> Bool { members(of: .channelGroup(id: groupID)).contains { $0.id == id } }

    /// Makes one under the others, with its first channel in it.
    @discardableResult
    func addGroup(named typed: String, with id: String) -> LiveGroupResult {
        followScope()
        let name = LiveSidebarChoices.Name.tidied(typed)
        guard !name.isEmpty else { return .nothing }
        guard document.channelGroups.count < LiveChannelGroup.limit else { return .tooManyGroups }
        guard hasRoomInGroups else { return .tooMany }
        let broadcast = broadcast(id)
        guard broadcast != nil || isOwn(id) else { return .nothing }
        let groupID = UUID().uuidString.lowercased()
        document.addGroup(groupID, name: name, now: environment.now())
        document.add(id, broadcast, toGroup: groupID, now: environment.now())
        saveEdit()
        return .done
    }

    /// One of Vivid's own that's still here. Another device can have taken it
    /// away while its menu was open.
    private func isOwn(_ id: String) -> Bool { environment.library().contains { $0.id == id } }

    private var hasRoomInGroups: Bool { document.channelGroups.reduce(0) { $0 + $1.channels.count } < LiveChannelGroup.channelLimit }

    /// Puts a channel of either kind in a group, after the ones that are
    /// there, or takes it out.
    @discardableResult
    func setInGroup(_ groupID: String, _ id: String, _ isIn: Bool) -> LiveGroupResult {
        followScope()
        guard document.channelGroups.contains(where: { $0.id == groupID }), isInGroup(groupID, id) != isIn else { return .nothing }
        if isIn {
            guard hasRoomInGroups else { return .tooMany }
            let broadcast = broadcast(id)
            guard broadcast != nil || isOwn(id) else { return .nothing }
            document.add(id, broadcast, toGroup: groupID, now: environment.now())
        } else {
            document.remove(id, fromGroup: groupID, now: environment.now())
        }
        saveEdit()
        return .done
    }

    /// An empty name changes nothing.
    func renameGroup(_ id: String, to typed: String) {
        followScope()
        let name = LiveSidebarChoices.Name.tidied(typed)
        guard !name.isEmpty, channelGroup(id).map({ $0.name != name }) == true else { return }
        document.renameGroup(id, to: name, now: environment.now())
        saveEdit()
    }

    /// Its channels stay in their playlists and in Favourites. If it's open,
    /// Favourites is shown instead.
    func deleteGroup(_ id: String) {
        guard channelGroup(id) != nil else { return }
        document.removeGroup(id, now: environment.now())
        if chosen == .channelGroup(id: id) { chosen = .favourites }
        saveEdit()
    }

    func moveGroup(_ id: String, by offset: Int) {
        var groups = document.channelGroups
        guard channelGroup(id) != nil, let old = groups.firstIndex(where: { $0.id == id }), groups.indices.contains(old + offset) else { return }
        groups.insert(groups.remove(at: old), at: old + offset)
        document.channelGroups = groups
        document.groupOrderEdited(now: environment.now())
        saveEdit()
    }

    // MARK: Guide, player and search

    /// What's on the playlists' channels.
    var guide: LivePlaylistGuide {
        if let guideStore { return guideStore }
        let environment = environment
        let guide = LivePlaylistGuide(source: .init(
            channel: { [weak self] in self?.broadcast($0) },
            hasGuide: { [weak self] in self?.shelf($0.playlistID)?.contents?.guideless.contains($0.streamID) != true },
            guideID: { [weak self] in
                guard let contents = self?.shelf($0.playlistID)?.contents, let guideIDs = contents.guideIDs else { return nil }
                // One that has none isn't one the list says nothing about.
                return contents.guideless.contains($0.streamID) ? "\u{0}" : guideIDs[$0.streamID] ?? ""
            },
            listedAt: { [weak self] in
                guard let self, shelf($0.playlistID) != nil else { return nil }
                // A favourite that isn't in the list, or has another name in
                // it, has its name from some day nobody knows, and not today.
                guard let contents = shelf($0.playlistID)?.contents, contents.channel($0.streamID)?.name == $0.name else { return .distantPast ... .distantFuture }
                let named = contents.namedAt($0.streamID)
                return named...max(named, readAt($0.playlistID) ?? named)
            },
            read: { [weak self] channel in
                guard let self, let playlist = playlist(channel.playlistID), let login = try login(playlist) else {
                    throw XtreamClient.Failure.wrongLogin
                }
                // The number may be another channel's in the new list.
                guard entry(channel.playlistID)?.isAwaitingList == false else { throw XtreamClient.Failure.unreachable }
                return try await environment.client.guide(login, streamID: channel.streamID, limit: LivePlaylistGuide.programmesAsked)
            },
            isOn: environment.isOn, now: environment.now,
            version: { [weak self] in self?.libraryStore?.version($0, $1) ?? 0 },
            brief: { [weak self] in self?.libraryStore?.brief($0, $1, from: $2) ?? [] },
            listings: { [weak self] in await self?.libraryStore?.listings($0, $1) ?? [] },
            isOpening: { [weak self] in self?.shelves[$0.playlistID]?.isOpening ?? false },
            viewerName: { [weak self] in self?.viewerName(ofChannel: $0) }
        ))
        guideStore = guide
        return guide
    }

    /// The playlist's external guide, or nil when it has none.
    func externalGuide(of playlistID: String) -> LiveExternalGuide? { library.state(of: playlistID) }

    /// Reads an XMLTV address and says what it has for the playlist, saving
    /// nothing. It can take minutes, and stops when its task is cancelled.
    /// Throws a `LiveExternalGuideProblem`, or `CancellationError`.
    func checkExternalGuide(_ address: String, for playlistID: String) async throws -> LiveExternalGuideSummary {
        guard entry(playlistID) != nil else { throw CancellationError() }
        return try await library.check(address, for: playlistID)
    }

    /// Adds the guide at an address to the playlist, or changes the one it
    /// has. What a check just read is used as it is.
    @discardableResult
    func addExternalGuide(_ address: String, to playlistID: String) async throws -> LiveExternalGuideSummary {
        guard entry(playlistID) != nil else { throw CancellationError() }
        let summary = try await library.add(address, to: playlistID)
        externalGuideChanged(playlistID)
        document.edited(playlistID, .guide, now: environment.now())
        saveEdit()
        // It was matched to the channels there were when it was checked.
        if let contents = shelf(playlistID)?.contents { await library.listChanged(playlistID, contents) }
        return summary
    }

    func removeExternalGuide(from playlistID: String) {
        guard entry(playlistID)?.guide != nil else { return }
        library.remove(playlistID)
        externalGuideChanged(playlistID)
        document.edited(playlistID, .guide, now: environment.now())
        saveEdit()
    }

    /// Another was chosen, or none, so what went wrong with the one before is
    /// over. The playlist's own guide keeps its trouble and its next try.
    private func externalGuideChanged(_ playlistID: String) {
        guard let shelf = shelf(playlistID) else { return }
        shelf.guideChoices += 1
        let hadFailed = shelf.failedGuides.remove(.external) != nil
        if case .external = shelf.guideProblem { shelf.guideProblem = nil }
        if hadFailed, shelf.failedGuides.isEmpty, shelf.guideProblem == nil { shelf.guideRetryAt = .distantPast }
    }

    /// The screen that checked an address closed without adding it.
    func forgetExternalGuideCheck() { libraryStore?.forgetCheck() }

    private var library: LiveGuideLibrary {
        if let libraryStore { return libraryStore }
        let environment = environment
        let library = LiveGuideLibrary(source: .init(
            contents: { [weak self] in await self?.contentsForGuide($0) },
            list: { [weak self] in self?.shelf($0)?.contents?.id },
            record: { [weak self] id, kind in kind == .own ? self?.entry(id)?.whole : self?.entry(id)?.guide },
            setRecord: { [weak self] record, id, kind in
                self?.change(id) { if kind == .own { $0.whole = record } else { $0.guide = record } }
            },
            open: { [weak self] id, kind in try self?.opener(id, kind) },
            openAddress: { url in { try await environment.guides.open(XMLTVRequest(url: url)) } },
            saveAddress: { environment.savePassword($0, LivePlaylistEnvironment.guideSecret($1)) },
            removeAddress: { environment.removePassword(LivePlaylistEnvironment.guideSecret($0)) },
            file: { [weak self] id, kind in
                guard let self, entry(id) != nil, let scope else { return nil }
                return environment.disk.guideFile(id, scope, kind)
            },
            changed: { [weak self] in self?.guideStore?.guidesChanged() }, isOn: environment.isOn, now: environment.now
        ))
        libraryStore = library
        return library
    }

    /// What asks for one of a playlist's whole guides.
    private func opener(_ playlistID: String, _ kind: LiveGuideKind) throws
        -> (@Sendable (Bool, XMLTVValidators?) async throws -> XMLTVDelivery)? {
        guard let entry = entry(playlistID) else { return nil }
        switch kind {
        case .own:
            guard let login = try login(entry.playlist) else { throw LivePlaylistError.wrongLogin }
            return environment.client.wholeGuide(login)
        case .external:
            guard entry.guide != nil else { return nil }
            guard let address = try environment.password(LivePlaylistEnvironment.guideSecret(playlistID)), let url = XMLTVAddress.url(address) else {
                return { _, _ in throw LiveExternalGuideProblem.notAnAddress }
            }
            let guides = environment.guides
            return { isAutomatic, validators in try await guides.open(XMLTVRequest(url: url, isAutomatic: isAutomatic, validators: validators)) }
        }
    }

    /// The list a guide is matched to. One saved before guide IDs were kept is
    /// read again first.
    private func contentsForGuide(_ playlistID: String) async -> LivePlaylistContents? {
        guard let shelf = shelf(playlistID), let scope else { return nil }
        if let contents = shelf.contents, contents.guideIDs != nil { return contents }
        if shelf.contents == nil, let saved = await savedList(playlistID, scope), saved.guideIDs != nil { return saved }
        await refresh(playlistID)
        return self.shelf(playlistID)?.contents
    }

    /// Where a channel plays, in the order to try. Empty when its playlist
    /// has gone or has to be signed in to again.
    ///
    /// Every address has the login in it. It goes to the player and nowhere
    /// else: never into a log, an error, Now Playing or anything saved.
    func streams(for broadcast: LiveBroadcast) async -> [URL] {
        guard !broadcast.isHeading else { return [] }
        if entry(broadcast.playlistID)?.isAwaitingList == true {
            // A favourite from the account before. Its number can be another
            // channel's in the new list, so that's read first.
            await refresh(broadcast.playlistID)
            guard shelf(broadcast.playlistID)?.contents?.channel(broadcast.streamID)?.name == broadcast.name else { return [] }
        }
        guard let entry = entry(broadcast.playlistID), !entry.isAwaitingList, let login = try? login(entry.playlist) else { return [] }
        return XtreamClient.streams(login, streamID: broadcast.streamID, formats: entry.formats)
    }

    // MARK: Catch-up

    /// What has been on a channel, for `LivePastProgrammes`.
    struct Past: Sendable {
        /// The newest first.
        var programmes: [LivePastProgramme] = []
        /// Why the service couldn't be asked. What's here is then only what's
        /// known without it.
        var problem: LivePlaylistError?
        /// When what's on now is over.
        var nextEnd: Date?
    }

    /// How far back a channel's past can be played. Nil when the service keeps
    /// none of it, and until the list of a new account is here.
    func reach(of broadcast: LiveBroadcast) -> TimeInterval? {
        guard !broadcast.isHeading, let entry = entry(broadcast.playlistID), !entry.isAwaitingList else { return nil }
        // A favourite can have been saved before its channel kept any.
        let listed = shelves[broadcast.playlistID]?.contents?.channel(broadcast.streamID) ?? broadcast
        return LivePast.reach(days: listed.catchUpDays)
    }

    /// What's on a channel now, for Start Over. Nil when the guide doesn't
    /// know when it began, or that's further back than the channel keeps.
    func startOver(of broadcast: LiveBroadcast) -> LiveArchiveSpan? {
        let now = environment.now()
        guard let reach = reach(of: broadcast), let programme = guide.programme(broadcast.id, at: now), !programme.isFiller,
              programme.start < now, programme.start >= now.addingTimeInterval(-reach) else { return nil }
        return LiveArchiveSpan(start: programme.start, end: programme.end)
    }

    /// Where a stretch of a channel's past plays, in the order to try. Empty
    /// when there's none, or the service's clock can't be read. What an
    /// address holds is as `streams` says.
    func archive(for broadcast: LiveBroadcast, _ span: LiveArchiveSpan) async -> [URL] {
        guard span.start < environment.now(), reach(of: broadcast) != nil, let playlist = entry(broadcast.playlistID)?.playlist,
              let login = try? login(playlist) else { return [] }
        if entry(broadcast.playlistID)?.clock == nil {
            // Saved before the clock was kept, or come from another device.
            // Guessing would play some other programme.
            guard environment.isOn(), let account = try? await environment.client.account(login), !Task.isCancelled,
                  entry(broadcast.playlistID).map({ $0.playlist.server == playlist.server && $0.playlist.username == playlist.username }) == true
            else { return [] }
            change(broadcast.playlistID) { $0.take(account) }
        }
        guard let entry = entry(broadcast.playlistID), let clock = entry.clock, let (start, _) = XtreamArchive.stretch(span) else { return [] }
        // By the moment wanted: a programme can begin part-way through the
        // minute it's asked for from.
        let offset = clock.offset(at: span.from.map { Int($0.timeIntervalSince1970) } ?? start, in: pastTables.listings(broadcast.id))
        return XtreamArchive.addresses(login, streamID: broadcast.streamID, span, offset: offset, formats: entry.formats)
    }

    /// What has been on a channel, for someone who has opened its list. The
    /// service is asked for that one channel, and stops being asked when the
    /// caller's task is cancelled. Throws only `CancellationError`, when it's
    /// another profile's turn, another list was opened, or the playlist has
    /// gone or is for another account.
    func past(of broadcast: LiveBroadcast) async throws -> Past {
        guard let reach = reach(of: broadcast), let playlist = entry(broadcast.playlistID)?.playlist, let shelf = shelf(broadcast.playlistID)
        else { return Past() }
        func check() throws {
            let isSame = isCurrent(shelf, broadcast.playlistID) && entry(broadcast.playlistID).map {
                $0.playlist.server == playlist.server && $0.playlist.username == playlist.username && !$0.isAwaitingList
            } == true
            guard isSame, environment.isOn(), !Task.isCancelled else { throw CancellationError() }
        }
        try check()
        var table: [XtreamPastListing] = [], past = Past()
        do {
            guard let login = try login(playlist) else { throw LivePlaylistError.wrongLogin }
            let client = environment.client, stream = broadcast.streamID, asked = environment.now()
            // In whole days, the edge of the last one too.
            let days = Int((reach / 86_400).rounded(.up))
            table = try await pastTables.read(broadcast.id, now: asked) { try await client.table(login, streamID: stream, days: days, now: asked) }
        } catch XtreamClient.Failure.notXtream {
            // It has no such page, so the guide here is all there is.
        } catch {
            past.problem = try Self.problem(error)
        }
        try check()
        // Nothing of it can be played until they've signed in again.
        if past.problem == .wrongLogin { return past }
        await shelf.opening?.value
        let now = environment.now(), library = library
        let own = await library.listings(broadcast, .own), external = await library.listings(broadcast, .external)
        try check()
        // What the service said channel by channel, where it has no whole one.
        let rows = guide.programmes(broadcast.id, from: now.addingTimeInterval(-TimeInterval(LiveGuideReader.hoursBack) * 3600), to: now)
            .filter { !$0.isFiller && $0.eventChannel == nil }
            .map { XtreamListing(start: Int($0.start.timeIntervalSince1970), end: Int($0.end.timeIntervalSince1970), title: $0.title.title,
                                 overview: $0.title.overview) }
        (past.programmes, past.nextEnd) = await Self.past(table, own, external, rows, reach, now)
        try check()
        return past
    }

    /// Off the main actor.
    private nonisolated static func past(_ table: [XtreamPastListing], _ own: [XtreamListing], _ external: [XtreamListing], _ rows: [XtreamListing],
                                         _ reach: TimeInterval, _ now: Date) async -> ([LivePastProgramme], nextEnd: Date?) {
        let guide = LivePlaylistTimeline.filled(LivePlaylistTimeline.filled(own, with: external), with: rows)
        return (LivePast.programmes(table, guide: guide, reach: reach, now: now), LivePast.nextEnd(table, guide: guide, now: now))
    }

    /// How many streams the account may have open at once. Nil when it
    /// doesn't say.
    func maxConnections(of playlistID: String) -> Int? { entry(playlistID)?.maxConnections }

    /// What a search finds: the best of it, and how many there are in all.
    struct Finds: Equatable, Sendable {
        var channels: [LiveBroadcast] = []
        var channelCount = 0
        var onNow: [LiveShowing] = []
        var onNowCount = 0
        /// The soonest first.
        var upcoming: [LiveShowing] = []
        var upcomingCount = 0

        var isEmpty: Bool { channels.isEmpty && onNow.isEmpty && upcoming.isEmpty }
    }

    private struct Searched: Sendable {
        let contents: LivePlaylistContents
        let names: LiveNameIndex
        let shown: LivePlaylistShown?
        /// Rows the viewer has given a name, and those names. A channel is
        /// found by either of its two.
        let renamed: (rows: [Int], names: [String])
        var own: LiveGuideLibrary.Searchable?
        var external: LiveGuideLibrary.Searchable?
    }

    /// Channels with every word typed in their name, best first. In one
    /// playlist, or in all that have been opened. Hidden ones are left out.
    func search(_ text: String, in playlistID: String? = nil, limit: Int = 200) async -> [LiveBroadcast] {
        await find(text, in: playlistID, limit: limit, hasGuide: false).channels
    }

    /// The same with what's on and to come in the guides that are here, and
    /// the events in channels' names, which are among those and not the
    /// channels. Nobody is asked for anything.
    func find(_ text: String, in playlistID: String? = nil, limit: Int = 200, hasGuide: Bool = true) async -> Finds {
        var lists: [Searched] = []
        for playlist in playlists where playlistID == nil || playlist.id == playlistID {
            guard let shelf = shelf(playlist.id), let contents = shelf.contents else { continue }
            let version = shelf.version
            let names: LiveNameIndex
            if let known = shelf.names { names = known } else { names = await Self.names(contents) }
            if shelf.version == version { shelf.names = names }
            let renamed = (entry(playlist.id)?.sidebar?.channelNames ?? [:]).compactMap { stream, name in
                name.value.flatMap { name in contents.place(of: stream, in: nil).map { ($0, name.text) } }
            }
            lists.append(Searched(contents: contents, names: names, shown: shelf.contents?.id == contents.id ? shelf.filter?.shown(in: nil) : nil,
                                  renamed: (renamed.map(\.0), renamed.map(\.1))))
            // One letter is in everything.
            guard hasGuide, text.trimmingCharacters(in: .whitespacesAndNewlines).count > 1 else { continue }
            lists[lists.count - 1].own = await libraryStore?.searchable(playlist.id, .own)
            lists[lists.count - 1].external = await libraryStore?.searchable(playlist.id, .external)
            guard !Task.isCancelled else { return Finds() }
        }
        let now = environment.now(), found = await Self.find(text, lists, hasGuide: hasGuide, now: now)
        guard !Task.isCancelled else { return Finds() }
        guard hasGuide else { return Finds(channels: Array(found.channels.prefix(limit)), channelCount: found.channels.count) }
        return await sortedOut(text, found, lists, limit, now: now)
    }

    /// By the clock that searches go by.
    var now: Date { environment.now() }

    /// Search has closed.
    func searchEnded() { libraryStore?.forgetTitles() }

    /// A channel found by the event in its name goes with what's on or to
    /// come. Its guide, if it has one, says nothing better. Every one that was
    /// found is looked at before any heading is cut to its limit.
    private func sortedOut(_ text: String, _ found: Matches, _ lists: [Searched], _ limit: Int, now: Date) async -> Finds {
        var finds = Finds(), events: [LiveShowing] = [], clock = ContinuousClock.now
        // Reading a name is quick, and thousands still aren't read at once.
        func hasTurn() async -> Bool {
            guard ContinuousClock.now - clock > .milliseconds(6) else { return true }
            await Task.yield()
            clock = .now
            return !Task.isCancelled
        }
        for channel in found.channels {
            guard await hasTurn() else { return Finds() }
            guard LiveEventReader.saysATime(channel.name), let event = guide.named(channel), let title = event.title, let start = event.start, [.live, .upcoming].contains(event.stage(at: now)),
                  LiveNameIndex([title]).ranks(of: text).contains(where: { !$0.isEmpty }) else { continue }
            events.append(LiveShowing(channel: channel, title: title, start: start, guessedEnd: event.ends, isEvent: true, channelName: event.channel))
        }
        let moved = Set(events.map(\.channel.id))
        let channels = found.channels.filter { !moved.contains($0.id) }
        finds.channelCount = channels.count
        finds.channels = Array(channels.prefix(limit))
        // Live shows an event that has a time in place of its channel's guide,
        // whatever was searched for, so nothing in that guide is found either.
        var covered: [Listed.Place: Bool] = [:]
        for place in (found.onNow + found.upcoming).lazy.map(\.place) where covered[place] == nil {
            guard await hasTurn() else { return Finds() }
            let channel = lists[place.list].contents.channels[place.row]
            covered[place] = LiveEventReader.saysATime(channel.name) && guide.named(channel)?.start != nil
        }
        func rest(_ listed: [Listed]) -> (first: [LiveShowing], count: Int) {
            let shown = listed.filter { covered[$0.place] == false }
            return (shown.prefix(limit).compactMap { $0.showing(in: lists) }, shown.count)
        }
        let on = events.filter { $0.isOn(at: now) }, later = events.filter { !$0.isOn(at: now) }, onNow = rest(found.onNow), upcoming = rest(found.upcoming)
        finds.onNowCount = on.count + onNow.count
        finds.onNow = Array((on + onNow.first).prefix(limit))
        finds.upcomingCount = later.count + upcoming.count
        finds.upcoming = Array((later + upcoming.first).sorted { $0.start < $1.start }.prefix(limit))
        return finds
    }

    private nonisolated static func names(_ contents: LivePlaylistContents) async -> LiveNameIndex { contents.makeNames() }

    /// All there is, best first, before any heading is cut short.
    private struct Matches: Sendable {
        var channels: [LiveBroadcast] = []
        var onNow: [Listed] = [], upcoming: [Listed] = []
    }

    private nonisolated static func find(_ text: String, _ lists: [Searched], hasGuide: Bool, now: Date) async -> Matches {
        var ranked: [[LiveBroadcast]] = [[], [], []]
        for list in lists {
            let own = list.names.ranks(of: text)
            let given = LiveNameIndex(list.renamed.names).ranks(of: text).map { rows in rows.map { list.renamed.rows[$0] } }
            var seen = Set<Int>()
            for rank in ranked.indices {
                let rows = given[rank].isEmpty ? own[rank] : (own[rank] + given[rank]).sorted()
                for row in rows where seen.insert(row).inserted {
                    guard list.shown.map({ $0.place(ofRow: row) != nil }) ?? true else { continue }
                    let channel = list.contents.channels[row]
                    if !channel.isHeading { ranked[rank].append(channel) }
                }
            }
        }
        var matches = Matches(channels: Array(ranked.joined()))
        if hasGuide, !Task.isCancelled { addShowings(text, lists, now: now, to: &matches) }
        return matches
    }

    /// A programme in one of the guides, before its words are made.
    private struct Listed: Sendable {
        struct Place: Hashable {
            let list: Int, row: Int
        }

        let place: Place, isExternal: Bool
        /// When Live shows it, which can be a part of what an added guide says.
        let time: Range<Int>
        let found: LiveGuideFile.Found

        func showing(in lists: [Searched]) -> LiveShowing? {
            let list = lists[place.list]
            guard let guide = isExternal ? list.external : list.own else { return nil }
            return LiveShowing(channel: list.contents.channels[place.row], title: guide.file.title(of: found),
                               start: Date(timeIntervalSince1970: TimeInterval(time.lowerBound)), end: Date(timeIntervalSince1970: TimeInterval(time.upperBound)))
        }
    }

    private nonisolated static func addShowings(_ text: String, _ lists: [Searched], now: Date, to matches: inout Matches) {
        let moment = Int(now.timeIntervalSince1970)
        var onNow: [Listed] = [], upcoming: [Listed] = []
        for (place, list) in lists.enumerated() {
            // With two guides, one's programme runs on over a short gap to the
            // other's next, so one that has just ended can still be on.
            let hasBoth = list.own != nil && list.external != nil, from = hasBoth ? moment - LivePlaylistTimeline.shortGap : moment
            for (guide, other, isExternal) in [(list.own, list.external, false), (list.external, list.own, true)] {
                guard let guide, let marks = guide.file.marks(for: text, in: guide.titles) else { continue }
                for (row, channel) in list.contents.channels.enumerated() {
                    if row % 2048 == 0, Task.isCancelled { return }
                    guard let slot = guide.map.slots[channel.streamID], list.shown.map({ $0.place(ofRow: row) != nil }) ?? true, !channel.isHeading else { continue }
                    let others = other.flatMap { other in other.map.slots[channel.streamID].map { (other.file, $0) } }
                    guide.file.found(slot, marks, from: from) { found in
                        var time = found.start..<max(found.start, found.end)
                        // The playlist's own guide comes first where it says
                        // anything, by the rule Live fills its gaps with.
                        if isExternal, let (own, theirs) = others {
                            let taken = own.times(theirs, from: found.start, to: found.end)
                            guard let room = LivePlaylistTimeline.room(for: LiveGuideFile.Time(start: found.start, end: found.end), among: taken) else { return }
                            time = room
                        }
                        if let (file, theirs) = others {
                            let end = time.upperBound, next = file.times(theirs, from: end, to: end + LivePlaylistTimeline.shortGap).first { $0.start >= end }
                            if let next, guide.file.times(slot, from: end, to: next.start).isEmpty { time = time.lowerBound..<next.start }
                        }
                        guard time.upperBound > moment else { return }
                        let listed = Listed(place: .init(list: place, row: row), isExternal: isExternal, time: time, found: found)
                        if time.lowerBound <= moment { onNow.append(listed) } else { upcoming.append(listed) }
                    }
                }
            }
        }
        matches.onNow = onNow.sorted { ($0.found.rank, $0.place.list, $0.place.row) < ($1.found.rank, $1.place.list, $1.place.row) }
        matches.upcoming = upcoming.sorted {
            ($0.time.lowerBound, $0.found.rank, $0.place.list, $0.place.row) < ($1.time.lowerBound, $1.found.rank, $1.place.list, $1.place.row)
        }
    }

    /// The category a channel is in, by the name it goes by.
    func categoryName(of channel: LiveBroadcast) -> String? {
        channel.groupID.flatMap { group($0, channel.playlistID) }.map { name(of: $0, in: channel.playlistID) }
    }

    // MARK: Following the account

    /// Picks up a server or profile switch. Another profile's playlists are
    /// never shown.
    private func followScope() {
        let current = environment.scope()
        guard current != scope else { return }
        if let scope { before = (scope, chosen, hasChosen) }
        scope = current
        reload()
        // Nobody was signed in for a moment, and it's the same viewer again:
        // they're still where they were. After another profile's turn they
        // start as Live opens.
        if let before, before.scope == current, isKnown(before.section) {
            chosen = before.section
            hasChosen = before.hasChosen
        }
    }

    private func reload() {
        for shelf in shelves.values { shelf.cancel() }
        shelves = [:]
        found = nil
        chosen = .library
        hasChosen = false
        everything = .idle
        guideStore?.reset()
        pastTables.reset()
        everythingTask?.cancel()
        libraryStore?.reset()
        document = scope.map(document(in:)) ?? Document()
    }

    /// The Live tab was turned on or off. Turned off, whatever is being read
    /// is dropped at once. Does nothing until a playlist has been used.
    static func tabChanged() {
        // Turned on, it may have playlists waiting on the person's other
        // devices.
        if LivePlaylistEnvironment.live.isOn() { return LivePlaylistCloudSync.shared.playlistsChanged() }
        if isInUse, !shared.environment.isOn() { shared.rest() }
    }

    func rest() {
        for shelf in shelves.values { shelf.cancel() }
        guideStore?.stop()
        pastTables.reset()
        libraryStore?.rest()
        everythingTask?.cancel()
        everything = .idle
    }

    private func isCurrent(_ shelf: Shelf, _ playlistID: String) -> Bool {
        followScope()
        return shelves[playlistID] === shelf
    }

    private func entry(_ playlistID: String) -> Document.Entry? {
        followScope()
        return document.entries.first { $0.playlist.id == playlistID }
    }

    private func shelf(_ playlistID: String) -> Shelf? {
        guard entry(playlistID) != nil else { return nil }
        if let shelf = shelves[playlistID] { return shelf }
        let shelf = Shelf()
        shelves[playlistID] = shelf
        return shelf
    }

    private func change(_ playlistID: String, _ change: (inout Document.Entry) -> Void) {
        followScope()
        guard let place = document.entries.firstIndex(where: { $0.playlist.id == playlistID }) else { return }
        change(&document.entries[place])
        saveDocument()
    }

    /// The same for something the viewer chose, which the person's other
    /// devices get too.
    private func edit(_ playlistID: String, _ part: LivePlaylistDocument.Part, _ change: (inout Document.Entry) -> Void) {
        self.change(playlistID, change)
        document.edited(playlistID, part, now: environment.now())
        saveEdit()
    }

    private func saveEdit() {
        saveDocument()
        environment.edited()
    }

    private func saveDocument() {
        if let scope { save(document, scope) }
    }

    private func save(_ document: Document, _ scope: LiveScope) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = document == Document() ? nil : try? encoder.encode(document)
        if data != environment.load(scope) { environment.save(data, scope) }
    }

    private func document(in scope: LiveScope) -> Document {
        environment.load(scope).flatMap { try? JSONDecoder().decode(Document.self, from: $0) } ?? Document()
    }

    // MARK: The person's other devices

    /// Gives a server and profile's playlists what the person's other devices
    /// have, and returns the two together. Nothing waits in between, so a
    /// change made while the record was being read is part of it. Nil when
    /// there's nothing on either side. `isOwed` when some of it couldn't be
    /// done yet.
    ///
    /// `keepsEverything` on meeting another iCloud account, which never takes
    /// anything off the device.
    func exchange(_ record: SyncedPlaylists?, in scope: LiveScope, keepsEverything: Bool) -> (synced: SyncedPlaylists, isOwed: Bool)? {
        followScope()
        let isShown = scope == self.scope
        var document = isShown ? self.document : document(in: scope)
        guard record != nil || document != Document() else { return nil }
        let mine = document.synced(with: record, keepsEverything: keepsEverything, password: environment.password)
        let synced = SyncedPlaylists.merged(record ?? SyncedPlaylists(), mine, now: environment.now())
        // Whatever is off the list goes from its files first, by the list as
        // it was.
        let playing = isShown ? environment.playing() : nil
        let arrival = document.take(synced, mine: mine, isPlaying: { $0 == playing }, password: environment.password, savePassword: environment.savePassword)
        if isShown {
            for playlistID in arrival.removed { libraryStore?.removeAll(playlistID) }
            for playlistID in arrival.guides { libraryStore?.forget(playlistID, .external) }
            for (playlistID, shelf) in shelves where !arrival.accounts.contains(playlistID) {
                if let contents = shelf.contents { document.describeFavourites(of: playlistID, contents.channel) }
            }
            if self.document != document { self.document = document }
            // A group that was open was deleted elsewhere.
            if case .channelGroup = chosen, !isKnown(chosen) { chosen = .favourites }
        }
        save(document, scope)
        for playlistID in arrival.removed { forget(playlistID, scope) }
        for playlistID in arrival.guides {
            if !isShown { environment.disk.removeGuide(playlistID, scope, .external) }
            if document.entries.first(where: { $0.playlist.id == playlistID })?.guide == nil {
                environment.removePassword(LivePlaylistEnvironment.guideSecret(playlistID))
            }
        }
        for playlistID in Set(arrival.recordings + arrival.accounts) {
            if document.entries.first(where: { $0.playlist.id == playlistID })?.recording == nil {
                environment.removePassword(LivePlaylistEnvironment.recordingSecret(playlistID))
            }
            if isShown { LiveRecordings.shared.forget(playlistID) }
        }
        // Read again from here on if they had been, on any page.
        let opened = isShown ? arrival.accounts.filter { shelves[$0]?.contents != nil || shelves[$0]?.opening != nil } : []
        for playlistID in arrival.accounts { forgetAccount(playlistID, scope) }
        if isShown { show(arrival, opened) }
        return (synced, arrival.isOwed)
    }

    /// The person's other devices can see what's in the record now.
    func noteShared(_ synced: SyncedPlaylists, in scope: LiveScope) {
        followScope()
        var document = scope == self.scope ? self.document : document(in: scope)
        let before = document
        document.noteShared(synced)
        guard document != before else { return }
        if scope == self.scope { self.document = document }
        save(document, scope)
    }

    private func show(_ arrival: LivePlaylistDocument.Arrival, _ opened: [String]) {
        for playlistID in arrival.guides { externalGuideChanged(playlistID) }
        for playlistID in Set(arrival.sorted + arrival.arranged) {
            if let shelf = shelf(playlistID) { arrange(playlistID, shelf, sorts: true) }
        }
        for playlistID in arrival.signedIn {
            guard let shelf = shelf(playlistID) else { continue }
            shelf.refreshing?.cancel()
            shelf.refreshing = nil
            shelf.account?.cancel()
            shelf.account = nil
            shelf.guideNext?.cancel()
            shelf.guideNext = nil
            shelf.isRefreshing = false
            shelf.problem = nil
            shelf.guideProblem = nil
            shelf.retryAt = .distantPast
            shelf.guideRetryAt = .distantPast
        }
        guard arrival != .init() else { return }
        guideStore?.channelsChanged()
        guideStore?.guidesChanged()
        for playlistID in opened { open(playlistID) }
        // On screen, what came is read now. Anywhere else it waits until it's
        // opened, like any other.
        if pages > 0 { refreshDue() }
    }

    /// A saved card was removed. Its playlists stay while another card uses
    /// the same server and profile.
    static func removeAll(of account: TVSavedAccount, accounts: [TVSavedAccount], deleting: Set<String>, environment: LivePlaylistEnvironment = .live) {
        guard let profile = account.profile?.id, !profile.isEmpty,
              !VividCloudPreferences.stillUsesProfile(of: account, accounts: accounts, deleting: deleting) else { return }
        removeAll(server: account.serverID, profile: profile, environment: environment)
    }

    /// A saved profile was removed, so its playlists go with it. Reads one
    /// setting and stops for a profile that never had any.
    static func removeAll(server: String, profile: String, environment: LivePlaylistEnvironment = .live) {
        let scope = LiveScope(server: server, profile: profile)
        guard let data = environment.load(scope) else { return }
        let document = try? JSONDecoder().decode(Document.self, from: data)
        for entry in document?.entries ?? [] {
            environment.removePassword(entry.playlist.id)
            environment.removePassword(LivePlaylistEnvironment.guideSecret(entry.playlist.id))
            environment.removePassword(LivePlaylistEnvironment.recordingSecret(entry.playlist.id))
        }
        LiveRecordingPlaces.removeAll(scope)
        environment.disk.removeAll(scope)
        environment.save(nil, scope)
        if isInUse, shared.scope == scope { shared.reload() }
    }
}

/// Finds a channel's place in a section by its ID.
struct LivePlaylistPlaces: Sendable {
    let playlistID: String
    let contents: LivePlaylistContents
    let groupID: String?
    /// The list these are places in, when it isn't the whole of `contents`.
    var shown: LivePlaylistShown?

    func place(of id: String) -> Int? {
        guard let (owner, streamID) = LiveBroadcast.parts(of: id), owner == playlistID,
              let row = contents.place(of: streamID, in: groupID) else { return nil }
        return shown.map { $0.place(ofRow: row) } ?? row
    }
}

extension LiveSection {
    /// Channels the viewer has put there, from anywhere.
    var isPicked: Bool {
        switch self {
        case .favourites, .channelGroup: true
        case .library, .playlist, .group: false
        }
    }

    var playlistID: String? {
        switch self {
        case .library, .favourites, .channelGroup: nil
        case .playlist(let id), .group(let id, _): id
        }
    }
}

extension LiveBroadcast {
    /// What it's shown as: the viewer's name for it, or else `event`, the
    /// short name of a channel with an event on, or else the playlist's.
    @MainActor
    func shownName(_ event: String? = nil) -> String { LivePlaylistStore.shared.viewerName(ofChannel: id) ?? event ?? name }

    /// The playlist and stream an ID stands for. Nil for one of Vivid's own.
    static func parts(of id: String) -> (playlistID: String, streamID: Int)? {
        guard id.hasPrefix(prefix), let dot = id.lastIndex(of: "."), let streamID = Int(id[id.index(after: dot)...]) else { return nil }
        let start = id.index(id.startIndex, offsetBy: prefix.count)
        return start < dot ? (String(id[start..<dot]), streamID) : nil
    }
}
