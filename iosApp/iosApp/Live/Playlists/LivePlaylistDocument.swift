import Foundation

/// What one server and profile has on this device: its playlists and
/// favourites, and when each was last changed, for the person's other devices.
/// The passwords and guide addresses are in the Keychain and never here.
struct LivePlaylistDocument: Codable, Equatable {
    struct Entry: Codable, Equatable {
        var playlist: LivePlaylist
        var formats: [String] = []
        var expires: Date?
        /// `expires` is nil because nobody has said, not because it never
        /// ends. Nil once they have, and for playlists saved before this.
        var isEndUnknown: Bool?
        var maxConnections: Int?
        /// Nil for the playlist's own order.
        var sort: LiveGroupSort?
        /// Set once the viewer adds an external guide.
        var guide: LiveExternalGuideRecord?
        /// Nil for every 24 hours, as playlists saved before this are.
        var interval: LiveRefreshInterval?
        /// What's known of the playlist's own whole guide.
        var whole: LiveExternalGuideRecord?
        /// When the channels and the guide were last read.
        var channelsReadAt: Date?
        var guideReadAt: Date?
        /// What the person's devices call it between them. Set when it's first
        /// needed, and kept if it's signed in to somewhere else.
        var sharedID: String?
        /// Whether the other devices have been told of it, so what they have
        /// under that name is this one. Nil until then.
        var isShared: Bool?
        /// When each part was last changed.
        var edits: [String: Int64]?
        /// The categories are in the viewer's own order, which `sidebar` has.
        /// Not another `sort`, which an earlier version couldn't open.
        var isCustomOrder: Bool?
        /// Its categories are put away in the sidebar, on this device. Nil
        /// while they show.
        var isClosed: Bool?
        /// What's hidden, and that order. Nil until something is.
        var sidebar: LiveSidebarChoices?
        /// Signed in to another account whose categories haven't been seen,
        /// so what was chosen for the last one's hasn't been checked.
        var isUnchecked: Bool?
        /// The service's own clock, which its past programmes are asked for
        /// by. Nil until the account has been read by a version that keeps it.
        var clock: XtreamClock?
        /// It's a Dispatcharr server, as of the last time its account was
        /// read. Nil when it isn't, or nobody has looked.
        var isDispatcharr: Bool?
        /// The viewer connected it to record. The key is in the Keychain.
        var recording: LiveRecordingLink?

        /// What the other devices call the viewer's own order as a sort.
        /// Earlier versions keep the word and show the playlist's order.
        static let customSort = "custom"

        mutating func set(_ order: LiveSidebarSort) {
            // One without an order yet stays in the A to Z it's in until its
            // list is here to take one from.
            sort = order == .name || order == .custom && sort == .name && sidebar?.hasOrder != true ? .name : nil
            isCustomOrder = order == .custom ? true : nil
        }

        mutating func take(_ account: XtreamAccount) {
            formats = account.formats
            expires = account.expires
            isEndUnknown = account.isEndUnknown ? true : nil
            maxConnections = account.maxConnections
            clock = account.clock ?? XtreamClock()
            isDispatcharr = account.isDispatcharr ? true : nil
        }

        /// Signed in to another account, whose channels haven't been read here
        /// yet. What's kept is still the old account's.
        var isAwaitingList: Bool { channelsReadAt == .distantPast }

        /// Another account's channels, guide and limits are its own.
        mutating func forgetAccount() {
            formats = []
            expires = nil
            isEndUnknown = true
            maxConnections = nil
            clock = nil
            isDispatcharr = nil
            recording = nil
            edits?[Part.recording.rawValue] = nil
            whole = nil
            channelsReadAt = .distantPast
            guideReadAt = nil
        }

        fileprivate func editedAt(_ part: Part) -> Int64? { edits?[part.rawValue] }
        fileprivate mutating func setEdited(_ part: Part, _ at: Int64) { edits = (edits ?? [:]).merging([part.rawValue: at]) { _, new in new } }
    }

    /// What can be changed on a playlist, each dated by itself.
    enum Part: String, CaseIterable { case login, name, sort, interval, guide, recording }

    struct Favourite: Codable, Equatable {
        let id: String
        /// A playlist's channel as last seen, so it's still here when one
        /// reading of the list leaves it out.
        var broadcast: LiveBroadcast?
        /// Nil for one saved before this was kept, which counts as the
        /// oldest.
        var addedAt: Date?
        /// When it was marked, for the other devices.
        var editedAt: Int64?
    }

    /// What has to be remembered besides what's here.
    struct Shared: Codable, Equatable {
        /// By shared ID, and by a favourite's shared ID.
        var removed: [String: Int64] = [:]
        var removedFavourites: [String: Int64] = [:]
        var joined: [String: SyncedPlaylists.Joined] = [:]
        var orderEditedAt: Int64?
        var sortEditedAt: Int64?
        var resetAt: Int64?
        /// When a playlist was last moved among the others.
        var playlistOrderEditedAt: Int64?
        /// Groups that were deleted, and when one was last moved. Nil in what
        /// was saved before there were any.
        var removedGroups: [String: Int64]?
        var groupOrderEditedAt: Int64?
    }

    var entries: [Entry] = []
    /// In the viewer's own order, whichever one is shown.
    var favourites: [Favourite] = []
    /// Nil for the viewer's own order.
    var favouriteSort: LiveFavouriteSort?
    /// The viewer's own groups: see `channelGroups`. Nil without any.
    var groups: [Group]?
    var shared: Shared?

    // MARK: Changes made here

    /// Later than anything it has to beat, so a change made on a device whose
    /// clock is behind still counts.
    func stamp(after times: Int64?..., now: Date) -> Int64 {
        let previous = (times + [shared?.resetAt]).compactMap { $0 }.max() ?? 0
        return max(SyncedPlaylists.milliseconds(now), previous + 1)
    }

    private func place(of playlistID: String) -> Int? { entries.firstIndex { $0.playlist.id == playlistID } }

    /// Settled before its address can change, so it stays the same playlist to
    /// the other devices.
    @discardableResult
    mutating func sharedID(at place: Int) -> String {
        if let id = entries[place].sharedID { return id }
        let playlist = entries[place].playlist
        var id = SyncedPlaylists.sharedID(server: playlist.server, username: playlist.username)
        // One that has since moved to another account may still be called that.
        if entries.contains(where: { $0.sharedID == id }) || shared?.joined[id] != nil { id = UUID().uuidString.lowercased() }
        entries[place].sharedID = id
        return id
    }

    /// Call before the change when it can alter the address.
    mutating func willSignIn(_ playlistID: String) {
        if let place = place(of: playlistID) { sharedID(at: place) }
    }

    mutating func edited(_ playlistID: String, _ parts: Part..., now: Date) {
        guard let place = place(of: playlistID) else { return }
        let id = sharedID(at: place)
        for part in parts { entries[place].setEdited(part, stamp(after: entries[place].editedAt(part), shared?.removed[id], now: now)) }
    }

    /// The playlist goes, with its favourites, and stays gone everywhere.
    mutating func remove(_ playlistID: String, now: Date) {
        guard let place = place(of: playlistID) else { return }
        let id = sharedID(at: place)
        let times = Part.allCases.compactMap { entries[place].editedAt($0) }
            + (favourites + channelGroups.flatMap(\.channels)).filter { LiveBroadcast.parts(of: $0.id)?.playlistID == playlistID }.compactMap(\.editedAt)
            + [entries[place].sidebar?.latest].compactMap { $0 }
        var shared = shared ?? Shared()
        shared.removed[id] = stamp(after: times.max(), shared.removed[id], now: now)
        self.shared = shared
        drop(playlistID)
    }

    private mutating func drop(_ playlistID: String) {
        entries.removeAll { $0.playlist.id == playlistID }
        func isGone(_ channel: Favourite) -> Bool { LiveBroadcast.parts(of: channel.id)?.playlistID == playlistID }
        favourites.removeAll(where: isGone)
        for place in channelGroups.indices { channelGroups[place].channels.removeAll(where: isGone) }
    }

    mutating func addFavourite(_ id: String, _ broadcast: LiveBroadcast?, now: Date) {
        var shared = shared ?? Shared()
        let name = sharedFavourite(id) ?? id
        let playlist = LiveBroadcast.parts(of: name)?.playlistID
        favourites.append(.init(id: id, broadcast: broadcast, addedAt: now,
                                editedAt: stamp(after: shared.removedFavourites[name], playlist.flatMap { shared.removed[$0] }, now: now)))
        shared.removedFavourites[name] = nil
        self.shared = shared
        orderEdited(now: now)
    }

    mutating func removeFavourite(_ id: String, now: Date) {
        guard let old = favourites.first(where: { $0.id == id }) else { return }
        var shared = shared ?? Shared()
        let name = sharedFavourite(id) ?? id
        shared.removedFavourites[name] = stamp(after: old.editedAt, now: now)
        self.shared = shared
        favourites.removeAll { $0.id == id }
    }

    mutating func orderEdited(now: Date) {
        var shared = shared ?? Shared()
        shared.orderEditedAt = stamp(after: shared.orderEditedAt, now: now)
        self.shared = shared
    }

    mutating func sortEdited(now: Date) {
        var shared = shared ?? Shared()
        shared.sortEditedAt = stamp(after: shared.sortEditedAt, now: now)
        self.shared = shared
    }

    /// Something hidden, shown or moved. `change` is given a time later than
    /// anything chosen before it. False, with nothing changed, when there's no
    /// room for it: making some would take back what was chosen elsewhere.
    @discardableResult
    mutating func editSidebar(_ playlistID: String, now: Date, _ change: (inout LiveSidebarChoices, Int64) -> Void) -> Bool {
        guard let place = place(of: playlistID) else { return false }
        let id = sharedID(at: place)
        var sidebar = entries[place].sidebar ?? LiveSidebarChoices()
        change(&sidebar, stamp(after: sidebar.latest, shared?.removed[id], now: now))
        guard sidebar != entries[place].sidebar ?? LiveSidebarChoices() else { return true }
        var sidebars = Dictionary(entries.compactMap { entry in entry.sidebar.map { (entry.playlist.id, $0) } }) { first, _ in first }
        sidebars[playlistID] = sidebar.isEmpty ? nil : sidebar
        guard !LiveSidebarChoices.isTooMuch(sidebars) else { return false }
        LiveSidebarChoices.trim(&sidebars)
        for place in entries.indices { entries[place].sidebar = sidebars[entries[place].playlist.id] }
        return true
    }

    mutating func playlistOrderEdited(now: Date) {
        var shared = shared ?? Shared()
        shared.playlistOrderEditedAt = stamp(after: shared.playlistOrderEditedAt, now: now)
        self.shared = shared
    }

    /// A favourite's ID with its playlist's shared ID in it.
    mutating func sharedFavourite(_ id: String) -> String? {
        guard let (playlistID, stream) = LiveBroadcast.parts(of: id) else { return id }
        guard let place = place(of: playlistID) else { return nil }
        return LiveBroadcast.prefix + sharedID(at: place) + "." + String(stream)
    }

    // MARK: For the other devices

    /// One added here can be called what the others already call a playlist
    /// that has since moved to another account. They're two, so this one gets
    /// a name of its own before anything is put together. So does any whose
    /// name only another iCloud account's record has.
    private mutating func nameApart(from record: SyncedPlaylists?, isAnotherAccount: Bool) {
        guard let record else { return }
        for place in entries.indices where entries[place].isShared != true || isAnotherAccount {
            let playlist = entries[place].playlist
            guard let theirs = record.playlists[record.home(of: sharedID(at: place))]?.login?.value,
                  theirs.server != playlist.server.absoluteString || theirs.username != playlist.username else { continue }
            entries[place].sharedID = UUID().uuidString.lowercased()
        }
    }

    /// The other devices can see these now.
    mutating func noteShared(_ synced: SyncedPlaylists) {
        for place in entries.indices where entries[place].isShared != true {
            if let id = entries[place].sharedID, synced.playlists[id]?.isHere == true { entries[place].isShared = true }
        }
    }

    /// Everything here as the other devices see it. `record` is what they have
    /// now: a favourite of the same time is the same favourite, whatever its
    /// channel happens to be called here today. A password the Keychain can't
    /// give just now is left out, which is never taken for a removal.
    ///
    /// `keepsEverything` on meeting another iCloud account: what's on the
    /// device stays, even if someone removed it there.
    mutating func synced(with record: SyncedPlaylists?, keepsEverything: Bool, password: (String) throws -> String?) -> SyncedPlaylists {
        if keepsEverything { outlive(record) }
        nameApart(from: record, isAnotherAccount: keepsEverything)
        var synced = SyncedPlaylists(joined: shared?.joined ?? [:], resetAt: nil)
        for place in entries.indices {
            let id = sharedID(at: place), entry = entries[place], theirs = record?.playlists[record?.home(of: id) ?? id]
            /// `read` is what this version makes of a value, as a later one's
            /// can be new to it. Two devices can change a part at the same
            /// moment, so the time alone doesn't make it the same.
            func dated<Value>(_ part: Part, _ value: Value?, _ known: SyncedPlaylists.Dated<Value>?,
                              read: (Value) -> Value = { $0 }) -> SyncedPlaylists.Dated<Value>? {
                let at = entry.editedAt(part)
                if let at, let known, known.at == at, known.value.map(read) == value { return known }
                // Never chosen here, so there's nothing to say.
                guard at != nil || value != nil else { return nil }
                return .init(value: value, at: at ?? SyncedPlaylists.undated)
            }
            var playlist = SyncedPlaylists.Playlist()
            if let secret = try? password(entry.playlist.id), !secret.isEmpty {
                playlist.login = dated(.login, .init(server: entry.playlist.server.absoluteString, username: entry.playlist.username, password: secret),
                                       theirs?.login)
            }
            playlist.name = dated(.name, entry.playlist.name, theirs?.name)
            let custom = Entry.customSort, sort = entry.isCustomOrder == true ? custom : entry.sort?.rawValue
                ?? (entry.editedAt(.sort) == nil ? nil : LiveGroupSort.playlist.rawValue)
            // An earlier version on this device reads the viewer's own order
            // as the playlist's, and `update` puts that right.
            playlist.sort = dated(.sort, sort, theirs?.sort, read: { word in
                word == custom && sort == custom ? custom : (LiveGroupSort(rawValue: word) ?? .playlist).rawValue
            })
            playlist.interval = dated(.interval, entry.interval?.rawValue ?? (entry.editedAt(.interval) == nil ? nil : LiveRefreshInterval.day.rawValue),
                                      theirs?.interval, read: { (LiveRefreshInterval(rawValue: $0) ?? .day).rawValue })
            if entry.guide == nil {
                playlist.guide = dated(.guide, nil, theirs?.guide)
            } else if let address = try? password(LivePlaylistEnvironment.guideSecret(entry.playlist.id)), !address.isEmpty {
                playlist.guide = dated(.guide, address, theirs?.guide)
            }
            let account = SyncedPlaylists.account(server: entry.playlist.server.absoluteString, username: entry.playlist.username)
            if entry.recording == nil {
                // Never connected here, there's nothing to say.
                if entry.editedAt(.recording) != nil {
                    playlist.recordings[account] = dated(.recording, .init(account: account, login: nil), theirs?.recordings[account])
                }
            } else if let link = entry.recording, let key = try? password(LivePlaylistEnvironment.recordingSecret(entry.playlist.id)), !key.isEmpty {
                let login = SyncedRecordings.Connection.Login(server: link.server.absoluteString, user: link.user, access: link.access, isAdmin: link.isAdmin, key: key)
                playlist.recordings[account] = dated(.recording, .init(account: account, login: login), theirs?.recordings[account])
            }
            playlist.removedAt = shared?.removed[id]
            // Signed in to another account elsewhere, and not here yet: what's
            // chosen here is for the old one's channels, whose numbers can
            // mean others there. Nor is it for theirs when this one's is the
            // newer, and its password can't be read to say so.
            let isAnother = theirs?.login?.value.map { $0.server != entry.playlist.server.absoluteString || $0.username != entry.playlist.username } == true
            let hasMovedOn = isAnother && (playlist.login == nil || theirs?.login?.at ?? 0 > entry.editedAt(.login) ?? SyncedPlaylists.undated)
            playlist.sidebar = hasMovedOn ? theirs?.sidebar : entry.sidebar
            // Nothing to give until its password can be read.
            if playlist.login != nil || theirs?.isHere == true {
                // Two waiting to be joined can already be called the same.
                synced.playlists[id] = synced.playlists[id].map { SyncedPlaylists.merged($0, playlist) } ?? playlist
            }
        }
        for (id, at) in shared?.removed ?? [:] where synced.playlists[id] == nil && !entries.contains(where: { $0.sharedID == id }) {
            synced.playlists[id] = .init(removedAt: at)
        }
        for (id, at) in shared?.removedFavourites ?? [:] { synced.favourites[id] = .init(value: nil, at: at) }
        var order: [String] = []
        for favourite in favourites {
            guard let id = sharedFavourite(favourite.id) else { continue }
            order.append(id)
            let at = favourite.editedAt ?? SyncedPlaylists.undated
            if let known = record?.favourites[record?.home(ofFavourite: id) ?? id], known.at == at, known.value != nil {
                synced.favourites[id] = known
            } else {
                synced.favourites[id] = .init(value: .init(name: favourite.broadcast?.name, addedAt: favourite.addedAt.map(SyncedPlaylists.milliseconds)), at: at)
            }
        }
        if let record, let known = record.order, known.at == shared?.orderEditedAt, Self.isSame(known.value ?? [], order.map(record.home(ofFavourite:))) {
            synced.order = known
        } else if !order.isEmpty || shared?.orderEditedAt != nil {
            synced.order = .init(value: order, at: shared?.orderEditedAt ?? SyncedPlaylists.undated)
        }
        if let at = shared?.playlistOrderEditedAt, !entries.isEmpty {
            let order = entries.indices.map { sharedID(at: $0) }
            if let record, let known = record.playlistOrder, known.at == at, Self.isSame(known.value ?? [], order.map(record.home(of:))) {
                synced.playlistOrder = known
            } else {
                synced.playlistOrder = .init(value: order, at: at)
            }
        }
        if let sort = favouriteSort?.rawValue ?? (shared?.sortEditedAt == nil ? nil : LiveFavouriteSort.custom.rawValue) {
            synced.favouriteSort = .init(value: sort, at: shared?.sortEditedAt ?? SyncedPlaylists.undated)
        }
        (synced.groups, synced.groupOrder) = syncedGroups(with: record)
        return synced
    }

    /// Whether two orders agree on what's in both. Either can have some the
    /// other doesn't: a playlist that isn't here yet, or one just joined.
    static func isSame(_ one: [String], _ other: [String]) -> Bool {
        let first = Set(one), second = Set(other)
        return one.filter(second.contains) == other.filter(first.contains)
    }

    /// Dates what's here after anything that would take it away, and forgets
    /// removals that were another account's.
    private mutating func outlive(_ record: SyncedPlaylists?) {
        shared?.removed = [:]
        shared?.removedFavourites = [:]
        shared?.joined = [:]
        shared?.resetAt = nil
        outliveGroups(record)
        guard let record else { return }
        if let at = shared?.playlistOrderEditedAt, let reset = record.resetAt, at <= reset { shared?.playlistOrderEditedAt = reset + 1 }
        for place in entries.indices {
            let removed = max(record.playlists[record.home(of: sharedID(at: place))]?.removedAt ?? 0, record.resetAt ?? 0)
            guard removed > 0 else { continue }
            for part in Part.allCases where part == .login || part == .name || entries[place].editedAt(part) != nil || part == .guide && entries[place].guide != nil {
                if entries[place].editedAt(part) ?? SyncedPlaylists.undated <= removed { entries[place].setEdited(part, removed + 1) }
            }
            entries[place].sidebar?.outlive(removed)
        }
        for place in favourites.indices {
            guard let id = sharedFavourite(favourites[place].id) else { continue }
            let entry = record.favourites[record.home(ofFavourite: id)]
            let removed = max(entry?.value == nil ? entry?.at ?? 0 : 0, record.resetAt ?? 0,
                              LiveBroadcast.parts(of: id).flatMap { record.playlists[record.home(of: $0.playlistID)]?.removedAt } ?? 0)
            if removed > 0, favourites[place].editedAt ?? SyncedPlaylists.undated <= removed { favourites[place].editedAt = removed + 1 }
        }
    }

    /// What taking the other devices' changes did here, for the store.
    struct Arrival: Equatable {
        var added: [String] = []
        var removed: [String] = []
        /// Signed in again elsewhere.
        var signedIn: [String] = []
        /// The ones of those that are for another account now.
        var accounts: [String] = []
        var sorted: [String] = []
        /// Another external guide's address, or none.
        var guides: [String] = []
        /// Something was hidden, shown or moved elsewhere.
        var arranged: [String] = []
        /// Connected to record elsewhere, or disconnected.
        var recordings: [String] = []
        /// The Keychain refused something, or a playlist that went or is for
        /// another account now is still playing: it's
        /// tried again, and says nothing to the other devices.
        var isOwed = false
    }

    /// Takes what the person's devices have between them. `mine` is what this
    /// one had a moment ago.
    mutating func take(_ synced: SyncedPlaylists, mine: SyncedPlaylists, isPlaying: (String) -> Bool, password: (String) throws -> String?,
                       savePassword: (String, String) -> Bool) -> Arrival {
        var arrival = Arrival(), local: [String: String] = [:], had: [String: SyncedPlaylists.Playlist] = [:]
        /// When what was chosen for each before was taken away.
        var gone: [String: Int64] = [:]
        /// What each was called before.
        var called: [String: String] = [:]
        /// Added again, which nobody could be told of yet.
        var waiting = Set<String>()
        func isUnread(_ playlistID: String) -> Bool {
            do { _ = try password(playlistID) } catch { return true }
            return false
        }
        // Playlists that turned out to be one another become the first here.
        // One that's playing goes first, so it's the one that stays.
        for entry in entries.filter({ isPlaying($0.playlist.id) }) + entries.filter({ !isPlaying($0.playlist.id) }) {
            guard let was = entry.sharedID else { continue }
            let id = synced.home(of: was)
            if let kept = local[id] {
                // Signed in to since, or given another guide, with a secret
                // that can't be read just now and that nobody else has. It's
                // joined once it can be.
                let own = mine.playlists[was], theirs = synced.playlists[id]
                if (own?.login == nil && entry.editedAt(.login) ?? SyncedPlaylists.undated > theirs?.login?.at ?? 0 && isUnread(entry.playlist.id))
                    || (entry.guide != nil && own?.guide == nil && entry.editedAt(.guide) ?? SyncedPlaylists.undated > theirs?.guide?.at ?? 0
                        && isUnread(LivePlaylistEnvironment.guideSecret(entry.playlist.id)))
                    || (entry.recording != nil && own?.recordings.isEmpty != false && isUnread(LivePlaylistEnvironment.recordingSecret(entry.playlist.id))) {
                    arrival.isOwed = true
                    continue
                }
                // After waiting, both are called the same, and what this one
                // had says nothing of the one that's kept.
                if called[id] == was { had[id] = nil }
                adoptFavourites(of: entry.playlist.id, into: kept)
                entries.removeAll { $0.playlist.id == entry.playlist.id }
                arrival.removed.append(entry.playlist.id)
            } else if entry.editedAt(.login) ?? SyncedPlaylists.undated <= synced.resetAt ?? 0, synced.playlists[id] == nil {
                // The profile it was for was removed.
                drop(entry.playlist.id)
                arrival.removed.append(entry.playlist.id)
            } else {
                local[id] = entry.playlist.id
                had[id] = mine.playlists[was]
                called[id] = was
                gone[id] = max(synced.resetAt ?? 0, synced.joined[was]?.removedAt ?? 0)
                if let place = place(of: entry.playlist.id) { entries[place].sharedID = id }
            }
        }
        let arriving = synced.playlists.sorted { ($0.value.login?.at ?? 0, $0.key) < ($1.value.login?.at ?? 0, $1.key) }
        for (id, playlist) in arriving {
            if let playlistID = local[id], let place = place(of: playlistID) {
                guard playlist.isHere else {
                    // Without a removal it's only that nobody could read its
                    // password just now.
                    guard let removedAt = playlist.removedAt else { continue }
                    if entries[place].editedAt(.login) ?? SyncedPlaylists.undated > removedAt {
                        // Added again since it was removed, with a password
                        // that couldn't be read just now to say so.
                        arrival.isOwed = true
                        waiting.insert(id)
                    } else if isPlaying(playlistID) {
                        arrival.isOwed = true
                    } else {
                        drop(playlistID)
                        arrival.removed.append(playlistID)
                        local[id] = nil
                    }
                    continue
                }
                update(place, playlist, had[id], gone: max(gone[id] ?? 0, playlist.removedAt ?? 0), isPlaying: isPlaying(playlistID), &arrival, password,
                       savePassword)
            } else if let login = playlist.login, let value = login.value, let server = URL(string: value.server) {
                let playlistID = UUID().uuidString.lowercased()
                guard savePassword(value.password, playlistID) else {
                    arrival.isOwed = true
                    continue
                }
                var entry = Entry(playlist: LivePlaylist(id: playlistID, name: playlist.name?.value ?? String(localized: "Playlist"), server: server, username: value.username))
                entry.sharedID = id
                entry.isShared = true
                entry.setEdited(.login, login.at)
                entries.append(entry)
                local[id] = playlistID
                arrival.added.append(playlistID)
                update(entries.count - 1, playlist, nil, gone: 0, isPlaying: false, &arrival, password, savePassword)
            }
        }
        // The favourites of one that's waiting went from the record with its
        // removal, and stay here until it's back in it.
        var kept = synced
        for (name, favourite) in mine.favourites {
            let name = synced.home(ofFavourite: name)
            if favourite.value != nil, let id = LiveBroadcast.parts(of: name)?.playlistID, waiting.contains(id) { kept.favourites[name] = favourite }
        }
        for (id, group) in mine.groups {
            for (name, channel) in group.channels where channel.value != nil {
                let name = synced.home(ofFavourite: name)
                if let playlist = LiveBroadcast.parts(of: name)?.playlistID, waiting.contains(playlist) { kept.groups[id]?.channels[name] = channel }
            }
        }
        takeFavourites(kept, local)
        takeGroups(kept, local)
        if let order = synced.playlistOrder?.value {
            // Those that aren't in it follow, as they were.
            let places = Dictionary(order.enumerated().map { ($0.element, $0.offset) }) { first, _ in first }
            func place(_ entry: Entry) -> Int { entry.sharedID.flatMap { places[$0] } ?? .max }
            entries = entries.enumerated().sorted { (place($0.element), $0.offset) < (place($1.element), $1.offset) }.map(\.element)
        }
        var shared = Shared()
        shared.removed = synced.playlists.compactMapValues(\.removedAt)
        shared.removedFavourites = synced.favourites.filter { $0.value.value == nil }.mapValues(\.at)
        shared.joined = synced.joined
        shared.orderEditedAt = synced.order?.at
        shared.sortEditedAt = synced.favouriteSort?.at
        shared.resetAt = synced.resetAt
        shared.playlistOrderEditedAt = synced.playlistOrder?.at
        let removedGroups = synced.groups.compactMapValues { $0.name?.value == nil ? $0.name?.at : nil }
        shared.removedGroups = removedGroups.isEmpty ? nil : removedGroups
        shared.groupOrderEditedAt = synced.groupOrder?.at
        favouriteSort = synced.favouriteSort?.value.flatMap(LiveFavouriteSort.init).flatMap { $0 == .custom ? nil : $0 }
        self.shared = shared == Shared() ? nil : shared
        return arrival
    }

    private mutating func update(_ place: Int, _ theirs: SyncedPlaylists.Playlist, _ mine: SyncedPlaylists.Playlist?, gone: Int64,
                                 isPlaying: Bool, _ arrival: inout Arrival, _ password: (String) throws -> String?,
                                 _ savePassword: (String, String) -> Bool) {
        let playlistID = entries[place].playlist.id
        /// What's here can't be read just now, so it can't be compared, and it
        /// may be the newer one.
        func isUnread(_ account: String) -> Bool {
            do { _ = try password(account) } catch { return true }
            return false
        }
        // Chosen before it was removed, and not again since it came back.
        let edits = entries[place].edits
        func isGone(_ part: Part) -> Bool { edits?[part.rawValue] ?? SyncedPlaylists.undated <= gone }
        if theirs.sort == nil, isGone(.sort) {
            if entries[place].sort != nil || entries[place].isCustomOrder != nil { arrival.sorted.append(playlistID) }
            entries[place].sort = nil
            entries[place].isCustomOrder = nil
            entries[place].edits?[Part.sort.rawValue] = nil
        }
        if theirs.interval == nil, isGone(.interval) {
            entries[place].interval = nil
            entries[place].edits?[Part.interval.rawValue] = nil
        }
        if theirs.guide == nil, isGone(.guide) {
            if entries[place].guide != nil { arrival.guides.append(playlistID) }
            entries[place].guide = nil
            entries[place].edits?[Part.guide.rawValue] = nil
        }
        // Until this device has moved to another account, what's hidden on
        // that one says nothing about the channels here.
        let isMoving = theirs.login?.value.map { $0.server != entries[place].playlist.server.absoluteString || $0.username != entries[place].playlist.username } == true
        if theirs.login != nil, mine != nil, mine?.login == nil, isUnread(playlistID) {
            arrival.isOwed = true
        } else if let login = theirs.login, let value = login.value, let server = URL(string: value.server), login != mine?.login,
           !arrival.added.contains(playlistID) {
            let playlist = entries[place].playlist, isAnother = playlist.server != server || playlist.username != value.username
            if isAnother, isPlaying {
                // The channel that's on is the old account's, and its number
                // can be another channel's in the new one.
                arrival.isOwed = true
            } else if savePassword(value.password, playlistID) {
                if isAnother {
                    entries[place].forgetAccount()
                    arrival.accounts.append(playlistID)
                }
                entries[place].playlist.server = server
                entries[place].playlist.username = value.username
                entries[place].setEdited(.login, login.at)
                arrival.signedIn.append(playlistID)
            } else {
                arrival.isOwed = true
            }
        }
        if let name = theirs.name, let value = name.value, name != mine?.name {
            entries[place].playlist.name = value
            entries[place].setEdited(.name, name.at)
        }
        let hasMoved = theirs.login?.value.map { $0.server == entries[place].playlist.server.absoluteString && $0.username == entries[place].playlist.username } == true
        if theirs.sidebar != entries[place].sidebar, !isMoving || hasMoved {
            entries[place].sidebar = theirs.sidebar
            arrival.arranged.append(playlistID)
        }
        if let sort = theirs.sort, sort != mine?.sort || (sort.value == Entry.customSort) != (entries[place].isCustomOrder == true) {
            if sort.value == Entry.customSort {
                // With no order of its own it stays in the A to Z it's in, as
                // it does where the change was made.
                entries[place].set(.custom)
            } else {
                entries[place].isCustomOrder = nil
                entries[place].sort = sort.value.flatMap(LiveGroupSort.init).flatMap { $0 == .playlist ? nil : $0 }
            }
            entries[place].setEdited(.sort, sort.at)
            arrival.sorted.append(playlistID)
        }
        takeRecording(place, theirs, mine, isGone: isGone(.recording), &arrival, password, savePassword)
        if let interval = theirs.interval, interval != mine?.interval {
            entries[place].interval = interval.value.flatMap(LiveRefreshInterval.init).flatMap { $0 == .day ? nil : $0 }
            entries[place].setEdited(.interval, interval.at)
        }
        if theirs.guide != nil, mine?.guide == nil, entries[place].guide != nil, isUnread(LivePlaylistEnvironment.guideSecret(playlistID)) {
            arrival.isOwed = true
        } else if let guide = theirs.guide, guide != mine?.guide {
            if let address = guide.value {
                guard savePassword(address, LivePlaylistEnvironment.guideSecret(playlistID)) else {
                    arrival.isOwed = true
                    return
                }
                entries[place].guide = .awaited
            } else {
                entries[place].guide = nil
            }
            entries[place].setEdited(.guide, guide.at)
            arrival.guides.append(playlistID)
        }
    }

    /// The one for the account it's on here now: one that's waiting to move to
    /// another gets that one's with it.
    private mutating func takeRecording(_ place: Int, _ theirs: SyncedPlaylists.Playlist, _ mine: SyncedPlaylists.Playlist?, isGone: Bool,
                                        _ arrival: inout Arrival, _ password: (String) throws -> String?, _ savePassword: (String, String) -> Bool) {
        let playlist = entries[place].playlist, secret = LivePlaylistEnvironment.recordingSecret(playlist.id)
        let account = SyncedPlaylists.account(server: playlist.server.absoluteString, username: playlist.username)
        guard let connection = theirs.recordings[account], let value = connection.value else {
            if isGone, entries[place].recording != nil {
                entries[place].recording = nil
                entries[place].edits?[Part.recording.rawValue] = nil
                arrival.recordings.append(playlist.id)
            }
            return
        }
        guard connection != mine?.recordings[account] else { return }
        if mine?.recordings[account] == nil, entries[place].recording != nil {
            // The key that's here can't be read to compare the two.
            do { _ = try password(secret) } catch {
                arrival.isOwed = true
                return
            }
        }
        if let login = value.login, let server = URL(string: login.server) {
            guard savePassword(login.key, secret) else {
                arrival.isOwed = true
                return
            }
            entries[place].recording = LiveRecordingLink(server: server, user: login.user, access: login.access, isAdmin: login.isAdmin)
        } else {
            entries[place].recording = nil
        }
        entries[place].setEdited(.recording, connection.at)
        arrival.recordings.append(playlist.id)
    }

    /// The favourites among a playlist's channels, as its list has them now.
    mutating func describeFavourites(of playlistID: String, _ channel: (Int) -> LiveBroadcast?) {
        func describe(_ channels: inout [Favourite]) {
            for place in channels.indices {
                guard let (owner, streamID) = LiveBroadcast.parts(of: channels[place].id), owner == playlistID, let known = channel(streamID),
                      channels[place].broadcast != known else { continue }
                channels[place].broadcast = known
            }
        }
        describe(&favourites)
        for place in channelGroups.indices { describe(&channelGroups[place].channels) }
    }

    private mutating func adoptFavourites(of other: String, into kept: String) {
        func adopt(_ channels: inout [Favourite]) {
            for place in channels.indices {
                guard let (playlistID, stream) = LiveBroadcast.parts(of: channels[place].id), playlistID == other else { continue }
                let old = channels[place], broadcast = old.broadcast.map {
                    LiveBroadcast(playlistID: kept, streamID: stream, name: $0.name, groupID: $0.groupID, logoURL: $0.logoURL, catchUpDays: $0.catchUpDays)
                }
                channels[place] = Favourite(id: LiveBroadcast.prefix + kept + "." + String(stream), broadcast: broadcast, addedAt: old.addedAt,
                                            editedAt: old.editedAt)
            }
        }
        adopt(&favourites)
        for place in channelGroups.indices { adopt(&channelGroups[place].channels) }
    }

    private mutating func takeFavourites(_ synced: SyncedPlaylists, _ local: [String: String]) {
        let known = Dictionary(favourites.map { ($0.id, $0) }) { first, _ in first }
        favourites = synced.orderedFavourites.compactMap { taken($0.id, $0.favourite, at: $0.at, known, local) }
    }

    /// One favourite, or one channel of a group, as this device calls it.
    func taken(_ name: String, _ favourite: SyncedPlaylists.Favourite, at: Int64, _ known: [String: Favourite], _ local: [String: String]) -> Favourite? {
        var id = name, broadcast: LiveBroadcast?
        if let (sharedID, stream) = LiveBroadcast.parts(of: name) {
            // Its playlist isn't here yet. It's still the others'.
            guard let playlistID = local[sharedID] else { return nil }
            let made = LiveBroadcast(playlistID: playlistID, streamID: stream, name: favourite.name ?? "")
            id = made.id
            broadcast = known[id]?.broadcast ?? made
        }
        // Taken away and added again since, it was added when they say.
        let here = known[id], theirs = favourite.addedAt.map { Date(timeIntervalSince1970: TimeInterval($0) / 1000) }
        let isSame = (here?.editedAt ?? SyncedPlaylists.undated) == at
        return Favourite(id: id, broadcast: broadcast, addedAt: isSame ? here?.addedAt ?? theirs : theirs ?? here?.addedAt, editedAt: at)
    }
}

extension LiveExternalGuideRecord {
    /// An address that came from another device, before it's been read here.
    static let awaited = LiveExternalGuideRecord(summary: .init(matched: 0, channelCount: 0), readAt: .distantPast)
}
