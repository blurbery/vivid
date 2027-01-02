import Foundation
import Observation
import SwiftUI

/// The words Settings > Live uses on every device.
///
/// None of them carries an address, a username or a password. An external
/// guide is named by its host only.
@MainActor
enum LiveSettingsCopy {
    static var title: String { AppTab.live.title }
    static let symbol = AppTab.live.icon

    /// What the switch turns on: Vivid's own Live. The shipped line.
    static var liveSwitch: String {
        String(localized: "Live plays your collections, series, studios and people as channels that are always on. Turning it off keeps your channels.")
    }

    /// What a playlist is: an optional extra on top of Vivid's own Live.
    static var playlists: String {
        String(localized: "Optional. Adds the live TV channels from an Xtream playlist alongside your own. Its films and series aren’t added.")
    }

    /// Said before signing in, and again beside what was found.
    static var onlyLive: String {
        String(localized: "Only live channels are added. The playlist’s films and series aren’t.")
    }

    /// Under a playlist's refresh rows. Nothing refreshes while Vivid is
    /// closed, so it says so, and an EPG that couldn't be read is tried again
    /// without the channels.
    static var autoRefresh: String {
        let schedule = String(localized: "Automatic refreshes update the channels and then the EPG, and only happen while Vivid is open. An EPG that fails is tried again by itself.")
        #if os(tvOS)
        return schedule
        #else
        // An Apple TV has no Low Data Mode to wait in.
        return schedule + " " + String(localized: "In Low Data Mode, automatic EPG downloads wait.")
        #endif
    }

    /// Asked before a playlist is removed. It goes from every device the
    /// profile's playlists sync to, and its favourites don't come back with
    /// it.
    static func removal(of name: String) -> String {
        String(localized: "\(name), its channels and its favourites will be removed from all your Vivid devices through iCloud.",
               comment: "Settings > Live: asked before a playlist is removed. The playlist's name comes first")
    }

    /// Under Reset Sidebar, which is about this one playlist.
    static var reset: String {
        String(localized: "Reset Sidebar shows every category and channel again, with the playlist’s own names, and goes back to Playlist Order.",
               comment: "Settings > Live > a playlist: what Reset Sidebar does")
    }

    static func resetQuestion(of name: String) -> String {
        String(localized: "Every hidden category and channel in \(name) shows again. Its pins, your names for categories and channels, and your own order are removed. Sort goes back to Playlist Order for your other playlists too, unless one has an order of its own.",
               comment: "Settings > Live: asked before Reset Sidebar. The placeholder is the playlist's name")
    }

    /// Under the hidden channels: where they've gone from, and where they
    /// haven't.
    static func hiddenChannels(of name: String) -> String {
        String(localized: "Hidden channels stay out of \(name) and its categories. One in Favourites still shows there.",
               comment: "Settings > Live: under the hidden channels. The placeholder is the playlist's name")
    }

    /// On Hidden Channels: how one gets there.
    static var howToHide: String {
        String(localized: "To hide a channel, press and hold it in its category in Live, then choose Hide Channel.",
               comment: "Settings > Live > a playlist > Hidden Channels: said when none is hidden. Hide Channel is in the channel's menu, but not in Favourites or a group")
    }

    /// A hidden category isn't among them, and comes back somewhere else.
    static var hiddenCategories: String {
        String(localized: "Hidden categories aren’t listed here. Show them again with Edit Sidebar, at the end of Live’s sidebar.",
               comment: "Settings > Live > a playlist > Hidden Channels: where hidden categories are shown again. Edit Sidebar is a row in Live's sidebar")
    }

    /// Why no hidden channel is listed, when there are some. Nil once the
    /// playlist has been read.
    @MainActor
    static func hiddenWaits(_ status: LivePlaylistStore.Status) -> String? {
        switch status {
        case .ready: nil
        case .loading: String(localized: "Loading…")
        case .failed(let problem): refreshFailure(problem)
        }
    }

    static var refreshingNow: String { String(localized: "Refreshing…") }

    static func title(_ interval: LiveRefreshInterval) -> String {
        switch interval {
        case .sixHours: String(localized: "Every 6 Hours")
        case .twelveHours: String(localized: "Every 12 Hours")
        case .day: String(localized: "Every 24 Hours")
        }
    }

    /// A row's value when its last refresh didn't work. Why is said under
    /// the rows.
    static var refreshFailed: String { String(localized: "Couldn’t refresh") }

    static var externalGuideRow: String {
        String(localized: "An XMLTV address you add to this playlist. It fills in channels and times the playlist’s own guide leaves out.")
    }

    static func externalGuide(for playlist: String) -> String {
        String(localized: "An XMLTV guide for \(playlist). It adds to the playlist’s own guide, for channels and times that has none. Vivid never adds one by itself.")
    }

    static func channels(_ count: Int) -> String {
        // Its own key: "%lld channels" counts audio channels, another word in
        // some languages.
        String(localized: "live.playlist.channels", defaultValue: "\(count) channels",
               comment: "Settings > Live: how many live TV channels a playlist has, such as 3,874 channels")
    }

    static func contents(_ summary: LivePlaylistSummary) -> String {
        String(localized: "\(summary.channelCount) live channels in \(summary.groupCount) categories.",
               comment: "Settings > Live on Apple TV: what a playlist holds, such as 3,874 live channels in 60 categories.")
    }

    /// "Today, 6:02 am", or the date once it's older than yesterday.
    static func when(_ date: Date) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        return String(localized: "\(relativeDay.string(from: date)), \(time)",
                      comment: "Settings > Live: when a playlist was last refreshed. A day, then a time: Today, 6:02 am")
    }

    /// Today, Yesterday, or the date.
    private static let relativeDay: DateFormatter = {
        let day = DateFormatter()
        day.dateStyle = .medium
        day.timeStyle = .none
        day.doesRelativeDateFormatting = true
        return day
    }()

    static func day(_ date: Date) -> String { date.formatted(date: .long, time: .omitted) }

    /// What the Account Ends row says: the date in the device's own format,
    /// Never, or that it has ended.
    static func accountEnds(_ end: LiveAccountEnd) -> String {
        switch end {
        case .never:
            String(localized: "Never", comment: "Settings > Live: when a playlist's account ends, for one that doesn't")
        case .on(let date):
            day(date)
        case .expired(let date?):
            String(localized: "Expired · \(day(date))", comment: "Settings > Live: a playlist's account has ended, with the date it ended on")
        case .expired(nil):
            String(localized: "Expired", comment: "Settings > Live: a playlist's account has ended, or was turned off by its provider")
        }
    }

    // MARK: When it doesn't work

    /// Why a login can't be added. Not approved wording yet.
    static func failure(_ problem: LivePlaylistError) -> String {
        switch problem {
        case .notALogin:
            String(localized: "Enter the server’s address, your username and your password, or paste the playlist’s link.")
        case .wrongLogin:
            String(localized: "The username or password isn’t right. Check them and try again.")
        case .expired:
            String(localized: "This account has expired. Renew it with your provider, then sign in again.")
        case .unreachable:
            String(localized: "Couldn’t reach the playlist. Check the address, or try again in a minute.")
        case .noLiveChannels:
            String(localized: "This playlist has no live channels, so there’s nothing to add.")
        }
    }

    /// Whatever went wrong while signing in or adding.
    static func loginFailure(_ error: Error) -> String {
        if let problem = error as? LivePlaylistError { return failure(problem) }
        if error is LivePlaylistStore.NotSaved { return notSaved }
        return failure(LivePlaylistError.unreachable)
    }

    static var notSaved: String {
        String(localized: "Couldn’t save the password on this device. Try again.")
    }

    static var slowLogin: String {
        String(localized: "Still waiting for the playlist to answer. Go back to stop.")
    }

    /// Under the boxes on Add Playlist and Sign In Again.
    static var m3uLink: String {
        String(localized: "Have an M3U link? Paste it into Server and Vivid will fill in your login. The link needs a username and password in it.")
    }

    static var listWithoutLogin: String {
        String(localized: "This link doesn’t have a login in it. Vivid needs an Xtream username and password.")
    }

    static var notALink: String {
        String(localized: "The clipboard doesn’t hold a playlist link.")
    }

    /// Why the list couldn't be read again. The one from before is kept.
    static func refreshFailure(_ problem: LivePlaylistError) -> String {
        switch problem {
        case .notALogin, .wrongLogin:
            String(localized: "Couldn’t refresh: the password no longer works. Sign in again.")
        case .expired:
            String(localized: "Couldn’t refresh: the account has expired. Renew it with your provider.")
        case .unreachable:
            String(localized: "Couldn’t refresh: the playlist didn’t answer. Try again later.")
        case .noLiveChannels:
            String(localized: "Couldn’t refresh: the playlist came back empty. The channels from before are kept.")
        }
    }

    /// Why the EPG couldn't be read again. What it had before is kept.
    /// `hasExternal` is false for an external guide that has never been read
    /// here, such as one from another device: there's none from before then.
    static func guideRefreshFailure(_ problem: LivePlaylistRefresh.GuideProblem, hasExternal: Bool = true) -> String {
        switch problem {
        case .playlist(.notALogin), .playlist(.wrongLogin):
            String(localized: "Couldn’t refresh the EPG: the password no longer works. Sign in again.")
        case .playlist(.expired):
            String(localized: "Couldn’t refresh the EPG: the account has expired. Renew it with your provider.")
        case .playlist(.unreachable), .playlist(.noLiveChannels):
            String(localized: "Couldn’t refresh the EPG: the playlist didn’t answer. Try again later.")
        case .notSaved: failure(.notSaved)
        case .external(let problem):
            hasExternal ? String(localized: "Couldn’t refresh the external EPG, so the one from before is used.") + " " + failure(problem) : failure(problem)
        }
    }

    /// Why an external guide can't be used. Not approved wording yet.
    static func failure(_ problem: LiveExternalGuideProblem) -> String {
        switch problem {
        case .notAnAddress:
            String(localized: "That isn’t a guide’s web address. Check it and try again.")
        case .unreachable, .untrusted:
            String(localized: "Couldn’t reach that address. Check it, or try again later.")
        case .refused:
            String(localized: "That address asked for a login or turned Vivid away. Use the full address your provider gave you.")
        case .notAGuide:
            String(localized: "That address isn’t an XMLTV guide. Ask your provider for its XMLTV address.")
        case .unsupported:
            String(localized: "Vivid can’t open that file. Use a plain, .gz or .xz guide.")
        case .tooLarge:
            String(localized: "That guide is too large. Use a smaller one, such as one for your country.")
        case .noMatches:
            String(localized: "That guide has none of this playlist’s channels. Try one made for this playlist.")
        case .outOfDate:
            String(localized: "Everything in that guide is over. Try again once it’s been updated.")
        case .notSaved:
            String(localized: "Couldn’t keep the guide on this device. Free some space and try again.")
        }
    }

    /// What a playlist's external guide holds, when it was read, and anything
    /// wrong with the last reading.
    static func status(of guide: LiveExternalGuide) -> String {
        // One added on another device, which hasn't been read here yet. It
        // may not be being read either: Low Data Mode puts that off.
        guard guide.readAt != .distantPast else {
            if guide.isRefreshing { return refreshingNow }
            return guide.problem.map(failure) ?? String(localized: "It hasn’t been read on this device yet.")
        }
        let summary = guide.summary
        var sentences: [String] = []
        if let until = summary.until {
            sentences.append(String(localized: "It has programmes for \(summary.matched) of \(summary.channelCount) channels, up to \(day(until))."))
        } else {
            sentences.append(String(localized: "It has programmes for \(summary.matched) of \(summary.channelCount) channels."))
        }
        if summary.isPartial {
            sentences.append(String(localized: "The file was cut short, so some may be missing."))
        }
        if guide.isRefreshing {
            sentences.append(String(localized: "Reading it again…"))
        } else {
            sentences.append(String(localized: "Last read: \(when(guide.readAt))."))
        }
        if let problem = guide.problem, !guide.isRefreshing {
            sentences.append(String(localized: "The last reading didn’t work, so the guide from before is used."))
            sentences.append(failure(problem))
        }
        return sentences.joined(separator: " ")
    }
}

/// The channels Hidden Channels lists. One that's shown again stays, so a press
/// by mistake is put right by another.
enum LiveHiddenRows {
    /// `listed` and whatever has been hidden since, as the playlist has them
    /// now. One that isn't hidden goes once its number means another channel,
    /// as it can when the playlist is signed in to another account.
    static func current(_ listed: [LiveBroadcast], hidden: [LiveBroadcast], in channel: (String) -> LiveBroadcast?) -> [LiveBroadcast] {
        let isHidden = Set(hidden.map(\.id)), known = Set(listed.map(\.id))
        let kept = listed.compactMap { old in
            channel(old.id).flatMap { isHidden.contains(old.id) || $0.name == old.name ? $0 : nil }
        }
        return kept + hidden.filter { !known.contains($0.id) }
    }
}

/// When a playlist's account ends, as its own page shows it.
enum LiveAccountEnd: Equatable {
    /// The service says there's no end.
    case never
    case on(Date)
    /// Ended, or turned off by its provider. The date is there once it has
    /// passed.
    case expired(Date?)

    /// Nil when there's no telling, and then there's no row for it.
    init?(expires: Date?, isUnknown: Bool = false, problem: LivePlaylistError? = nil, now: Date = Date()) {
        if let expires, expires <= now {
            self = .expired(expires)
        } else if problem == .expired {
            self = .expired(nil)
        } else if let expires {
            self = .on(expires)
        } else if isUnknown {
            return nil
        } else {
            self = .never
        }
    }

    var isExpired: Bool {
        if case .expired = self { return true }
        return false
    }
}

// MARK: - Adding a playlist

/// Add Playlist and Sign In Again: what's typed, the sign-in being checked,
/// and what was found.
///
/// It belongs to the profile it was opened for. A check that comes back after
/// the page has gone, or after another profile has taken over, changes
/// nothing, and what was typed is dropped.
@MainActor
@Observable
final class LiveAddPlaylistModel {
    enum Purpose: Equatable {
        case add
        /// Another password, or address, for a playlist that's already here.
        case signIn(playlistID: String)
    }

    enum Phase: Equatable {
        case entering
        case checking
        case found(LivePlaylistSummary)
        case adding
        case done
    }

    let purpose: Purpose
    var form = LivePlaylistForm()
    /// What the viewer calls the playlist. Left blank, it takes the server's
    /// host.
    var name = ""
    private(set) var phase = Phase.entering
    private(set) var failure: String?
    /// The service is taking its time to answer.
    private(set) var isSlow = false
    private(set) var added: LivePlaylist?

    /// How long a check runs before the page says it's slow.
    static let patience = Duration.seconds(8)

    @ObservationIgnored private let store: LivePlaylistStore
    @ObservationIgnored private let scope: @MainActor () -> LiveScope?
    @ObservationIgnored private let owner: LiveScope?
    @ObservationIgnored private let patience: Duration
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var slow: Task<Void, Never>?
    /// Moves on with every check, so one that was left can't report back.
    @ObservationIgnored private var run = 0
    /// What Server says once a link's own login has been taken out of it.
    @ObservationIgnored private var cleaned: String?

    init(purpose: Purpose = .add, store: LivePlaylistStore = .shared, scope: @escaping @MainActor () -> LiveScope? = { LiveScope.current },
         patience: Duration = LiveAddPlaylistModel.patience) {
        self.purpose = purpose
        self.store = store
        self.scope = scope
        self.patience = patience
        owner = scope()
        // Looked at first, so the store is on this profile before anything
        // is checked: it forgets a check made before it had looked.
        let playlists = store.playlists
        if case .signIn(let id) = purpose, let playlist = playlists.first(where: { $0.id == id }) {
            form.address = playlist.server.absoluteString
            form.username = playlist.username
        }
    }

    /// Whether another profile or server has taken over since the page opened.
    var isOrphaned: Bool { scope() != owner }

    var isBusy: Bool { phase == .checking || phase == .adding }

    /// There's an address, a username and a password, typed or in a link.
    var canSignIn: Bool {
        phase == .entering && (try? XtreamLogin.logins(from: form)) != nil
    }

    var summary: LivePlaylistSummary? {
        if case .found(let summary) = phase { return summary }
        return nil
    }

    /// The server's host, which names the playlist until the viewer does.
    var suggestedName: String {
        (try? XtreamLogin.logins(from: form))?.first?.server.host() ?? ""
    }

    // MARK: Typing

    /// A whole link pasted or typed into Server fills all three fields, so
    /// the login never stays on show in the address.
    @discardableResult
    func takeLink(_ text: String) -> Bool {
        guard let fields = XtreamLogin.fields(in: text) else { return false }
        form = fields
        failure = nil
        return true
    }

    /// Only a change of more than one character is read as a link: a paste,
    /// or the whole field at once from Apple TV's keyboard. A link typed a
    /// letter at a time is left alone until it's submitted.
    func addressChanged(from old: String, to new: String) {
        // The address left by a link with part of a login, which has its say.
        if new == cleaned { return }
        cleaned = nil
        if failure == LiveSettingsCopy.listWithoutLogin { failure = nil }
        guard !Self.isOneLetter(from: old, to: new), !takeLink(new) else { return }
        takePartOfALogin(new)
        refuseListWithoutLogin(new)
    }

    func addressSubmitted() {
        let address = form.address
        guard !takeLink(address) else { return }
        takePartOfALogin(address)
        refuseListWithoutLogin(address)
    }

    /// A link that names a login and has only part of one says all there is:
    /// what was typed before may be another service's, and never goes to this
    /// one's server.
    private func takePartOfALogin(_ text: String) {
        guard let partial = XtreamLogin.partialFields(in: text) else { return }
        cleaned = partial.address
        form = partial
    }

    /// Whether a letter was typed or taken out, and nothing more.
    private static func isOneLetter(from old: String, to new: String) -> Bool {
        let short = old.count < new.count ? old : new, long = old.count < new.count ? new : old
        guard long.count - short.count <= 1 else { return false }
        let start = zip(short, long).prefix { $0 == $1 }.count, end = zip(short.reversed(), long.reversed()).prefix { $0 == $1 }.count
        return start + end >= long.count - 1
    }

    /// Says why a list with no login in its link can't be added, unless the
    /// login has been typed.
    private func refuseListWithoutLogin(_ text: String) {
        if !canSignIn, XtreamLogin.isListWithoutLogin(text) { failure = LiveSettingsCopy.listWithoutLogin }
    }

    /// For Paste Link, which has nothing useful on the clipboard.
    func refuseLink(_ text: String) {
        takePartOfALogin(text)
        failure = XtreamLogin.isListWithoutLogin(text) ? LiveSettingsCopy.listWithoutLogin : LiveSettingsCopy.notALink
    }

    // MARK: Signing in

    /// Signs in and counts the live channels, saving nothing. Sign In Again
    /// saves the new login as soon as it works.
    func signIn() {
        guard phase == .entering, !isOrphaned else { return }
        if !takeLink(form.address) { takePartOfALogin(form.address) }
        let form = form
        guard (try? XtreamLogin.logins(from: form)) != nil else {
            failure = LiveSettingsCopy.failure(LivePlaylistError.notALogin)
            return
        }
        failure = nil
        phase = .checking
        let run = begin()
        work = Task { [weak self, store, purpose] in
            do {
                switch purpose {
                case .add:
                    let summary = try await store.check(form)
                    guard let self, stillOwns(run) else { return }
                    finish(.found(summary))
                case .signIn(let playlistID):
                    try await store.signIn(playlistID, form)
                    guard let self, stillOwns(run) else { return }
                    self.form = LivePlaylistForm()
                    finish(.done)
                }
            } catch {
                guard let self, stillOwns(run) else { return }
                fail(error, backTo: .entering)
            }
        }
    }

    /// Adds what was found, under the name typed or the server's host.
    func add() {
        guard case .found(let summary) = phase, !isOrphaned else { return }
        let form = form, typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = typed.isEmpty ? suggestedName : typed
        failure = nil
        phase = .adding
        let run = begin()
        work = Task { [weak self, store] in
            do {
                let playlist = try await store.add(form, name: name)
                guard let self, stillOwns(run) else { return }
                added = playlist
                self.form = LivePlaylistForm()
                finish(.done)
            } catch {
                guard let self, stillOwns(run) else { return }
                fail(error, backTo: .found(summary))
            }
        }
    }

    private func begin() -> Int {
        run += 1
        isSlow = false
        slow?.cancel()
        let run = run, patience = patience
        slow = Task { [weak self] in
            try? await Task.sleep(for: patience)
            guard let self, !Task.isCancelled, self.run == run, isBusy else { return }
            isSlow = true
        }
        return run
    }

    /// Whether a check that has come back is still wanted. One that comes
    /// back to another profile takes what was typed with it.
    private func stillOwns(_ run: Int) -> Bool {
        guard run == self.run, !Task.isCancelled else { return false }
        guard !isOrphaned else {
            scopeChanged()
            return false
        }
        return true
    }

    private func finish(_ phase: Phase) {
        slow?.cancel()
        isSlow = false
        work = nil
        self.phase = phase
    }

    private func fail(_ error: Error, backTo phase: Phase) {
        // Cancelled means the page went or the profile changed: nothing to say.
        if error is CancellationError {
            finish(.entering)
        } else {
            failure = LiveSettingsCopy.loginFailure(error)
            finish(phase)
        }
    }

    // MARK: Leaving

    /// The form went off screen. Under what was found it stays as it is;
    /// otherwise a check under way stops, and nothing it read is kept.
    func formDisappeared() {
        switch phase {
        case .found, .adding, .done: return
        case .entering, .checking: stop()
        }
    }

    /// What was found went off screen without being added: back to the form.
    func foundDisappeared() {
        guard phase != .done else { return }
        stop()
    }

    /// Another profile or server took over: what was typed isn't theirs.
    func scopeChanged() {
        guard isOrphaned else { return }
        stop()
        form = LivePlaylistForm()
        name = ""
    }

    private func stop() {
        run += 1
        work?.cancel()
        work = nil
        slow?.cancel()
        isSlow = false
        failure = nil
        phase = .entering
        store.forgetCheck()
    }
}

// MARK: - A playlist's external guide

/// External EPG for one playlist: the address being typed and the reading
/// it starts, which can take minutes.
@MainActor
@Observable
final class LiveExternalGuideModel {
    let playlistID: String
    /// Never shown again once it's saved: it can hold a login of its own.
    var address = ""
    private(set) var isReading = false
    private(set) var failure: String?
    private(set) var isSaved = false

    @ObservationIgnored private let store: LivePlaylistStore
    @ObservationIgnored private let scope: @MainActor () -> LiveScope?
    @ObservationIgnored private let owner: LiveScope?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var run = 0

    init(playlistID: String, store: LivePlaylistStore = .shared, scope: @escaping @MainActor () -> LiveScope? = { LiveScope.current }) {
        self.playlistID = playlistID
        self.store = store
        self.scope = scope
        owner = scope()
    }

    var canSave: Bool { !isReading && !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Reads the guide at the address and, if it has any of the playlist's
    /// channels, keeps it for this playlist.
    func save() {
        guard canSave, scope() == owner else { return }
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines), playlistID = playlistID
        failure = nil
        isReading = true
        run += 1
        let run = run
        work = Task { [weak self, store] in
            do {
                try await store.addExternalGuide(address, to: playlistID)
                guard let self, isCurrent(run) else { return }
                LiveExternalGuideHosts.remember(address, for: playlistID)
                self.address = ""
                isReading = false
                isSaved = true
            } catch {
                guard let self, isCurrent(run) else { return }
                isReading = false
                if let problem = error as? LiveExternalGuideProblem {
                    failure = LiveSettingsCopy.failure(problem)
                } else if !(error is CancellationError) {
                    failure = LiveSettingsCopy.failure(LiveExternalGuideProblem.unreachable)
                }
            }
        }
    }

    func remove() {
        guard scope() == owner else { return }
        leave()
        store.removeExternalGuide(from: playlistID)
        LiveExternalGuideHosts.forget(playlistID)
        address = ""
    }

    /// The page went: a reading under way stops and nothing it read is kept.
    func leave() {
        run += 1
        work?.cancel()
        work = nil
        isReading = false
        failure = nil
        if scope() == owner { store.forgetExternalGuideCheck() }
    }

    private func isCurrent(_ run: Int) -> Bool { run == self.run && !Task.isCancelled && scope() == owner }
}

/// The host of each playlist's external guide, which is all of its address
/// Settings ever shows.
///
/// The store keeps the address in the Keychain and offers no way to ask for
/// its host yet, so this reads it the way the store does. It should become a
/// function on `LivePlaylistStore`.
@MainActor
enum LiveExternalGuideHosts {
    /// What was last read or added here, for when the Keychain can't be asked.
    private static var known: [String: String] = [:]

    /// Asked for again each time: another device can change the guide, or
    /// take it away, and the Keychain is the only place that says so.
    static func host(of playlistID: String) -> String? {
        #if DEBUG
        // The fixture keeps nothing in the Keychain, and must not read the
        // signed-in profile's.
        if LiveFixture.shared != nil { return known[playlistID] }
        #endif
        do {
            let address = try LivePlaylistEnvironment.live.password(LivePlaylistEnvironment.guideSecret(playlistID))
            known[playlistID] = address.flatMap { XMLTVAddress.url($0)?.host() }
        } catch {
            // Locked, most likely: what was known still stands.
        }
        return known[playlistID]
    }

    static func remember(_ address: String, for playlistID: String) {
        known[playlistID] = XMLTVAddress.url(address)?.host()
    }

    static func forget(_ playlistID: String) { known[playlistID] = nil }
}

// MARK: - Recording

/// Connects a playlist to the server it comes from, to record there.
///
/// The password is for the server's own web page. It's used once, to ask for
/// the key that user has, and is gone with the page whether or not that works.
@MainActor
@Observable
final class LiveRecordingModel {
    let playlistID: String
    var username: String
    var password = ""
    var key = ""
    /// A key is typed in place of a username and password.
    var usesKey = false {
        didSet { failure = nil }
    }
    private(set) var isConnecting = false
    private(set) var failure: String?

    @ObservationIgnored private let store: LivePlaylistStore
    @ObservationIgnored private let client: DispatcharrClient
    @ObservationIgnored private let recordings: LiveRecordings
    @ObservationIgnored private let scope: @MainActor () -> LiveScope?
    @ObservationIgnored private let owner: LiveScope?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var run = 0
    /// Whose details the page is for. Another device can sign the playlist in
    /// to another server or as somebody else while it's open.
    private struct Account: Equatable { let server: URL, username: String }
    @ObservationIgnored private var opened: Account?

    init(playlistID: String, store: LivePlaylistStore = .shared, client: DispatcharrClient = .live, recordings: LiveRecordings = .shared,
         scope: @escaping @MainActor () -> LiveScope? = { LiveScope.current }) {
        self.playlistID = playlistID
        self.store = store
        self.client = client
        self.recordings = recordings
        self.scope = scope
        owner = scope()
        username = store.playlist(playlistID)?.username ?? ""
        opened = account
    }

    private var account: Account? { store.playlist(playlistID).map { Account(server: $0.server, username: $0.username) } }

    /// The playlist changed. For another account nothing that was typed for
    /// the last one is used or kept.
    func follow() {
        guard account != opened else { return }
        opened = account
        leave()
        usesKey = false
        username = opened?.username ?? ""
    }

    private static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var canConnect: Bool {
        guard !isConnecting else { return false }
        return usesKey ? !Self.trimmed(key).isEmpty : !Self.trimmed(username).isEmpty && !password.isEmpty
    }

    func connect() {
        follow()
        guard canConnect, scope() == owner, let opened, let server = DispatcharrClient.root(opened.server) else { return }
        let linked = store.recordingLink(of: playlistID)
        let username = Self.trimmed(username), password = password, typed = usesKey ? Self.trimmed(key) : nil
        failure = nil
        isConnecting = true
        run += 1
        let run = run
        work = Task { [weak self, client, playlistID] in
            do {
                _ = try await client.version(server)
                try self?.check(run)
                let key: String = if let typed { typed } else { try await client.key(server, username: username, password: password) }
                try self?.check(run)
                let user = try await client.user(LiveRecordingLogin(server: server, key: key))
                guard let self else { return }
                try check(run)
                // Connected by another device meanwhile, which is what shows.
                if let now = store.recordingLink(of: playlistID), !now.isSame(as: linked) { return finish() }
                guard user.access != .none else { throw LiveRecordingError.notAllowed }
                try store.connectRecording(LiveRecordingLink(server: server, user: user.name, access: user.access, isAdmin: user.isAdmin), key: key, to: playlistID)
                recordings.forget(playlistID)
                finish()
                Task { [recordings] in await recordings.read(playlistID) }
            } catch {
                guard let self, isCurrent(run) else { return }
                isConnecting = false
                failure = LiveSettingsCopy.recordingFailure(error, usesKey: typed != nil)
            }
        }
    }

    /// The page is open on a connection: an admin may have changed what this
    /// user can do since.
    func look() async {
        guard scope() == owner, let link = store.recordingLink(of: playlistID), let login = store.recordingLogin(of: playlistID),
              let user = try? await client.user(login), scope() == owner, login == store.recordingLogin(of: playlistID) else { return }
        store.recordingAccessChanged(playlistID, to: LiveRecordingLink(server: link.server, user: user.name, access: user.access, isAdmin: user.isAdmin))
    }

    /// The address is http, so what's typed can be read on the way.
    var isPlain: Bool { store.playlist(playlistID)?.server.scheme?.lowercased() == "http" }

    func disconnect() {
        guard scope() == owner else { return }
        // One that's still connecting would put it back.
        leave()
        store.disconnectRecording(playlistID)
        recordings.forget(playlistID)
    }

    /// The page went, and nothing typed on it is kept.
    func leave() {
        run += 1
        work?.cancel()
        finish()
        failure = nil
    }

    private func finish() {
        work = nil
        isConnecting = false
        password = ""
        key = ""
    }

    /// Between two steps: nothing more is sent once the playlist is for
    /// another account, or the page has gone.
    private func check(_ run: Int) throws {
        follow()
        guard isCurrent(run) else { throw CancellationError() }
    }

    private func isCurrent(_ run: Int) -> Bool { run == self.run && !Task.isCancelled && scope() == owner }
}

extension LiveSettingsCopy {
    static var recordingRow: String {
        String(localized: "Record programmes on your own Dispatcharr server, and watch them in Live.", comment: "Settings > Live > a playlist: what Recording is for")
    }

    static func recordingValue(_ link: LiveRecordingLink?) -> String {
        guard let link else { return String(localized: "Off") }
        if link.needsSignIn { return String(localized: "Needs sign-in") }
        return switch link.access {
        case .record: String(localized: "On")
        case .watch: watchOnly
        case .none: String(localized: "Off")
        }
    }

    static var watchOnly: String { String(localized: "Watch Only", comment: "Settings > Live > a playlist > Recording: this user can watch recordings and not make them") }
    static var recordAndWatch: String { String(localized: "Record and Watch", comment: "Settings > Live > a playlist > Recording: what this user can do") }

    private static var serverKeeps: String {
        String(localized: "Your server makes and keeps the recordings, and nothing is recorded on this device.", comment: "Settings > Live > a playlist > Recording")
    }

    /// Under Connect, before anything is typed.
    static func recordingHelp(usesKey: Bool, isPlain: Bool = false) -> String {
        let how = usesKey
            ? String(localized: "The key is in Dispatcharr, under API & XC on your user.", comment: "Settings > Live > a playlist > Recording: where to find an API key. API & XC is Dispatcharr's own name for a tab")
            : String(localized: "Use your password for Dispatcharr’s web page, not your XC Password. Vivid doesn’t keep it.", comment: "Settings > Live > a playlist > Recording: XC Password is Dispatcharr's own name for the other one")
        let plain = String(localized: "This server’s address is http, so your sign-in isn’t encrypted on the way.", comment: "Settings > Live > a playlist > Recording: under the sign-in form, for an address without https")
        return ([serverKeeps, how] + (isPlain ? [plain] : [])).joined(separator: " ")
    }

    /// An admin took it away since, or never gave it.
    static var noAccess: String {
        String(localized: "This user can’t use recordings. An admin can change DVR Access to Manage.", comment: "Settings > Live > a playlist > Recording: DVR Access and Manage are Dispatcharr's own words")
    }

    /// On the page once it's connected.
    static func recordingNotes(_ link: LiveRecordingLink) -> String {
        var notes = [serverKeeps]
        if link.access == .none {
            notes.append(noAccess)
        } else if link.access == .record {
            notes.append(String(localized: "A recording uses one of your provider’s streams while it runs.", comment: "Settings > Live > a playlist > Recording"))
        } else {
            notes.append(String(localized: "An admin can change DVR Access to Manage to let this user record.", comment: "Settings > Live > a playlist > Recording: DVR Access and Manage are Dispatcharr's own words"))
        }
        if link.isAdmin {
            notes.append(String(localized: "This is an admin. A standard user with DVR Access set to Manage is safer.", comment: "Settings > Live > a playlist > Recording: an admin's key can change the whole server"))
        }
        return notes.joined(separator: " ")
    }

    static var recordingStays: String { String(localized: "Recordings stay on your server.", comment: "Settings > Live > a playlist > Recording: under Disconnect") }

    static func recordingFailure(_ error: Error, usesKey: Bool) -> String {
        if error is LivePlaylistStore.NotSaved { return String(localized: "Couldn’t save the key on this device. Try again.", comment: "Settings > Live > a playlist > Recording: the Keychain refused it") }
        switch error as? LiveRecordingError {
        case .wrongLogin where usesKey:
            return String(localized: "That key isn’t right. Check it and try again.", comment: "Settings > Live > a playlist > Recording")
        case .wrongLogin:
            return String(localized: "The username or password isn’t right. Use the ones for Dispatcharr’s web page.", comment: "Settings > Live > a playlist > Recording")
        case .notAllowed:
            return noAccess
        case let problem?: return LiveRecordingText.failure(problem)
        case nil: return LiveRecordingText.failure(.unreachable)
        }
    }
}

// MARK: - Whose playlists

extension LiveExternalGuide {
    /// Changes whenever where it's read from may have: each time it's read,
    /// and when another device gives the playlist another one.
    var source: [Double] { [readAt.timeIntervalSinceReferenceDate, Double(addressVersion)] }
}

extension View {
    /// Tells a page of one profile's playlists that another profile or
    /// server has taken over, so it can close. A page about one playlist
    /// names it, and is told when that playlist goes too, as it does when
    /// another device removes it.
    func liveSettingsOwner(of playlistID: String? = nil, changed: @escaping () -> Void) -> some View {
        modifier(LiveSettingsOwner(playlistID: playlistID, changed: changed))
    }
}

private struct LiveSettingsOwner: ViewModifier {
    let playlistID: String?
    let changed: () -> Void
    @State private var owner = LiveScope.current

    func body(content: Content) -> some View {
        // Read so the page looks again when any of them changes. What counts
        // is whether the server and profile are still the ones it opened on.
        let signs = [ServerRegistry.shared.activeServerId, TVSavedAccountStore.shared.activeAccount?.id,
                     CurrentProfileStore.shared.profile?.id]
        let isGone = playlistID.map { LivePlaylistStore.shared.playlist($0) == nil } ?? false
        content.onChange(of: signs) {
            if LiveScope.current != owner { changed() }
        }
        .onChange(of: isGone) { _, isGone in
            if isGone { changed() }
        }
    }
}
