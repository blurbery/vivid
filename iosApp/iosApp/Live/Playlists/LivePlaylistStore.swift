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

    static let live = LivePlaylistEnvironment(
        scope: { LiveScope.current }, isOn: LiveEnvironment.live.isOn, client: .live, disk: .shared,
        load: { UserDefaults.standard.data(forKey: key($0)) },
        save: { UserDefaults.standard.set($0, forKey: key($1)) },
        password: { try SharedKeychain(audience: .currentUser).getChecked(keychainAccount($0)) },
        savePassword: { SharedKeychain(audience: .currentUser).set($0, for: keychainAccount($1)) },
        // One the Keychain won't delete is remembered and tried again.
        removePassword: { PendingCredentialDeletions().delete(keychainAccount($0)) },
        library: { LiveStore.shared.channels },
        playing: { LiveBroadcastPlayback.shared.channelID.flatMap(LiveBroadcast.parts)?.playlistID },
        edited: { LivePlaylistCloudSync.shared.playlistsChanged() }
    )

    /// Not among the names `VividCloudPreferences` syncs, and not shared with
    /// the widgets.
    static func key(_ scope: LiveScope) -> String { "vivid.livePlaylists.v1.\(scope.server).\(scope.profile)" }
    static func keychainAccount(_ playlistID: String) -> String { "vivid.livePlaylist.\(playlistID).password" }

    /// An external guide's address is kept exactly as a password is, under
    /// this name in place of the playlist's.
    static func guideSecret(_ playlistID: String) -> String { playlistID + ".guide" }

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
        var groups: [LivePlaylistGroup] = []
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
    /// What the guide lists. It isn't saved: Live always opens on Vivid's own
    /// channels, and goes back to them on another profile or server.
    private var chosen: LiveSection = .library
    /// Whose turn it was last, and what they had chosen.
    @ObservationIgnored private var before: (scope: LiveScope, section: LiveSection)?
    /// The channel Apple TV's box was on as the viewer left Live, for when
    /// they're back. Only while the app is open, like the section.
    @ObservationIgnored var leftOn: (section: LiveSection, channelID: String)?
    private var everything = LiveRefreshEverything.idle
    @ObservationIgnored private let environment: LivePlaylistEnvironment
    @ObservationIgnored private var scope: LiveScope?
    @ObservationIgnored private var shelves: [String: Shelf] = [:]
    @ObservationIgnored private var found: Found?
    /// Whose playlists the last login was looked at for, and which that was.
    @ObservationIgnored private var checked: (form: Int, scope: LiveScope?)?
    @ObservationIgnored private var guideStore: LivePlaylistGuide?
    @ObservationIgnored private var libraryStore: LiveGuideLibrary?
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
        if chosen != section { chosen = section }
        if let id = section.playlistID { open(id) }
        if section == .favourites {
            for id in Set(document.favourites.compactMap { $0.broadcast?.playlistID }) { open(id) }
        }
    }

    private func isKnown(_ section: LiveSection) -> Bool {
        guard let id = section.playlistID else { return true }
        return document.entries.contains { $0.playlist.id == id }
    }

    /// The sidebar is about to show every playlist's categories.
    func sidebarOpened() {
        for playlist in playlists { open(playlist.id) }
    }

    /// Every category as the playlist names it, in the order chosen for this
    /// playlist. Headings and empty ones are there too, with a count of 0.
    func groups(in playlistID: String) -> [LivePlaylistGroup] { shelf(playlistID)?.groups ?? [] }

    func sort(of playlistID: String) -> LiveGroupSort { entry(playlistID)?.sort ?? .playlist }

    /// Remembered for the playlist on this device. The playlist's own order
    /// is never changed, so going back to it is exact.
    func setSort(_ sort: LiveGroupSort, of playlistID: String) {
        guard self.sort(of: playlistID) != sort else { return }
        edit(playlistID, .sort) { $0.sort = sort == .playlist ? nil : sort }
        if let shelf = shelf(playlistID), let contents = shelf.contents { shelf.groups = contents.groups(by: sort) }
    }

    /// The playlist channels in a section, in the playlist's order. Empty for
    /// Vivid's own, which `LiveStore` has. Favourites has only the ones from
    /// playlists here: `favourites` has both kinds.
    func broadcasts(in section: LiveSection) -> [LiveBroadcast] {
        switch section {
        case .library: []
        case .favourites: favourites.compactMap { if case .broadcast(let broadcast) = $0 { broadcast } else { nil } }
        case .playlist(let id): shelf(id)?.contents?.channels ?? []
        case .group(let id, let group): shelf(id)?.contents?.byGroup[group] ?? []
        }
    }

    func broadcast(_ id: String) -> LiveBroadcast? {
        guard let (playlistID, streamID) = LiveBroadcast.parts(of: id), let shelf = shelf(playlistID) else { return nil }
        return shelf.contents?.channel(streamID) ?? document.favourites.first { $0.id == id }?.broadcast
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

    /// Changes when the list shown is another one, which a refresh that finds
    /// the same channels isn't.
    func listVersion(of playlistID: String) -> Int { shelf(playlistID)?.version ?? 0 }

    /// Where a section's channels are, without looking through them.
    func places(in section: LiveSection) -> LivePlaylistPlaces? {
        guard let id = section.playlistID, let contents = shelf(id)?.contents else { return nil }
        if case .group(_, let group) = section { return LivePlaylistPlaces(playlistID: id, contents: contents, groupID: group) }
        return LivePlaylistPlaces(playlistID: id, contents: contents, groupID: nil)
    }

    /// What's known of the account. Nil until its list has been read.
    func summary(of playlistID: String) -> LivePlaylistSummary? {
        guard let entry = entry(playlistID), let contents = shelf(playlistID)?.contents else { return nil }
        return LivePlaylistSummary(channelCount: contents.count, groupCount: contents.groups.count, expires: entry.expires,
                                   maxConnections: entry.maxConnections)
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
        if isAnother, let scope { forgetAccount(playlistID, scope) }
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
            if chosen.playlistID == playlistID { chosen = .library }
        }
        environment.removePassword(playlistID)
        environment.removePassword(LivePlaylistEnvironment.guideSecret(playlistID))
        environment.disk.remove(playlistID, scope)
    }

    /// A playlist is for another account now. That one's numbers for channels
    /// and categories are its own, so nothing kept of the one before is used
    /// with it.
    private func forgetAccount(_ playlistID: String, _ scope: LiveScope) {
        if scope == self.scope {
            if let shelf = shelves[playlistID] {
                shelf.cancel()
                shelf.contents = nil
                shelf.groups = []
                shelf.version += 1
                shelf.names = nil
                shelf.takesOne = false
                shelf.failedGuides = []
            }
            libraryStore?.accountChanged(playlistID)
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
                            maxConnections: found.account.maxConnections)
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
            let lists = try await client.lists(login, takesOne: shelf.takesOne, needsGroups: known?.groups.isEmpty == false)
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
    /// someone with no playlist.
    func pageAppeared() {
        pages += 1
        refreshDue()
        guard minder == nil else { return }
        minder = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { return }
                self?.refreshDue()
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

    private func show(_ contents: LivePlaylistContents, _ playlistID: String, _ shelf: Shelf) {
        let old = shelf.contents
        shelf.contents = contents
        shelf.version += 1
        shelf.names = nil
        let groups = contents.groups(by: sort(of: playlistID))
        if shelf.groups != groups { shelf.groups = groups }
        // The category has gone from the list, but the playlist hasn't.
        if case .group(playlistID, let group) = chosen, contents.byGroup[group] == nil, !contents.groups.contains(where: { $0.id == group }) {
            chosen = .playlist(id: playlistID)
        }
        guideStore?.channelsChanged()
        // Letting go of 50,000 channels takes a moment, which isn't spent here.
        if let old { Task.detached(priority: .utility) { withExtendedLifetime(old) {} } }
    }

    // MARK: Favourites

    /// Both kinds, in the order chosen. One of Vivid's own channels that was
    /// removed isn't listed, and is again if it's added back.
    var favourites: [LiveFavourite] {
        followScope()
        guard !document.favourites.isEmpty else { return [] }
        let hasOwn = document.favourites.contains { LiveBroadcast.parts(of: $0.id) == nil }
        let own = hasOwn ? Dictionary(environment.library().map { ($0.id, $0) }) { first, _ in first } : [:]
        let listed = document.favourites.compactMap { favourite -> (item: LiveFavourite, addedAt: Date)? in
            let item = favourite.broadcast.map(LiveFavourite.broadcast) ?? own[favourite.id].map(LiveFavourite.channel)
            return item.map { ($0, favourite.addedAt ?? .distantPast) }
        }
        // Two that are level stay in the viewer's own order.
        let isBefore: ((item: LiveFavourite, addedAt: Date), (item: LiveFavourite, addedAt: Date)) -> Bool
        switch document.favouriteSort ?? .custom {
        case .custom: return listed.map(\.item)
        case .name: isBefore = { $0.item.name.localizedStandardCompare($1.item.name) == .orderedAscending }
        case .added: isBefore = { $0.addedAt > $1.addedAt }
        }
        return listed.enumerated().sorted { lhs, rhs in
            isBefore(lhs.element, rhs.element) || (!isBefore(rhs.element, lhs.element) && lhs.offset < rhs.offset)
        }.map(\.element.item)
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
            isOpening: { [weak self] in self?.shelves[$0.playlistID]?.isOpening ?? false }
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

    /// How many streams the account may have open at once. Nil when it
    /// doesn't say.
    func maxConnections(of playlistID: String) -> Int? { entry(playlistID)?.maxConnections }

    /// Channels with every word typed in their name, best first. In one
    /// playlist, or in all that have been opened.
    func search(_ text: String, in playlistID: String? = nil, limit: Int = 200) async -> [LiveBroadcast] {
        var lists: [(LivePlaylistContents, LiveNameIndex)] = []
        for playlist in playlists where playlistID == nil || playlist.id == playlistID {
            guard let shelf = shelf(playlist.id), let contents = shelf.contents else { continue }
            let version = shelf.version
            let names: LiveNameIndex
            if let known = shelf.names { names = known } else { names = await Self.names(contents) }
            if shelf.version == version { shelf.names = names }
            lists.append((contents, names))
        }
        return await Self.search(text, lists, limit)
    }

    private nonisolated static func names(_ contents: LivePlaylistContents) async -> LiveNameIndex { contents.makeNames() }

    private nonisolated static func search(_ text: String, _ lists: [(LivePlaylistContents, LiveNameIndex)], _ limit: Int) async -> [LiveBroadcast] {
        var found: [LiveBroadcast] = []
        for (list, names) in lists where found.count < limit {
            found += names.matches(text, limit: limit).lazy.map { list.channels[$0] }.filter { !$0.isHeading }.prefix(limit - found.count)
        }
        return Task.isCancelled ? [] : found
    }

    // MARK: Following the account

    /// Picks up a server or profile switch. Another profile's playlists are
    /// never shown.
    private func followScope() {
        let current = environment.scope()
        guard current != scope else { return }
        if let scope { before = (scope, chosen) }
        scope = current
        reload()
        // Nobody was signed in for a moment, and it's the same viewer again:
        // they're still where they were. After another profile's turn they
        // start from Vivid's own channels.
        if let before, before.scope == current, isKnown(before.section) { chosen = before.section }
    }

    private func reload() {
        for shelf in shelves.values { shelf.cancel() }
        shelves = [:]
        found = nil
        chosen = .library
        everything = .idle
        guideStore?.reset()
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
        }
        save(document, scope)
        for playlistID in arrival.removed { forget(playlistID, scope) }
        for playlistID in arrival.guides {
            if !isShown { environment.disk.removeGuide(playlistID, scope, .external) }
            if document.entries.first(where: { $0.playlist.id == playlistID })?.guide == nil {
                environment.removePassword(LivePlaylistEnvironment.guideSecret(playlistID))
            }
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
        for playlistID in arrival.sorted {
            if let shelf = shelf(playlistID), let contents = shelf.contents { shelf.groups = contents.groups(by: sort(of: playlistID)) }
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
        }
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

    func place(of id: String) -> Int? {
        guard let (owner, streamID) = LiveBroadcast.parts(of: id), owner == playlistID else { return nil }
        return contents.place(of: streamID, in: groupID)
    }
}

extension LiveSection {
    var playlistID: String? {
        switch self {
        case .library, .favourites: nil
        case .playlist(let id), .group(let id, _): id
        }
    }
}

extension LiveBroadcast {
    /// The playlist and stream an ID stands for. Nil for one of Vivid's own.
    static func parts(of id: String) -> (playlistID: String, streamID: Int)? {
        guard id.hasPrefix(prefix), let dot = id.lastIndex(of: "."), let streamID = Int(id[id.index(after: dot)...]) else { return nil }
        let start = id.index(id.startIndex, offsetBy: prefix.count)
        return start < dot ? (String(id[start..<dot]), streamID) : nil
    }
}
