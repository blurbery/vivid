#if os(iOS)
import Foundation

/// Decides what a widget shows and when that changes. Widgets sit on the Home
/// Screen and Lock Screen where anyone can see them, so they follow the Apple
/// TV Top Shelf's rules (`TopShelfAccess`): rows appear only for the viewer
/// Vivid would open as right now, never one behind a PIN, signed out, or
/// behind a launch or time-away profile choice.
///
/// The app checks the rules in full, including the PINs kept in the Keychain,
/// before it saves a snapshot, and clears it when they stop holding. The
/// extension has no Keychain access, so it checks again everything the App
/// Group defaults say, and ends the rows when the time-away lock would ask
/// who's watching.
enum HomeWidgetTimeline {
    /// Why a widget shows its placeholder.
    enum Hidden: Equatable, Sendable {
        /// No snapshot, or one for an older format.
        case noSnapshot
        /// The snapshot belongs to another server, saved profile or profile.
        case viewerChanged
        /// A Top Shelf rule refuses the viewer.
        case refused(TopShelfAccess.Refusal)
    }

    enum Content: Equatable, Sendable {
        case titles([HomeWidgetSnapshot.Title])
        case airings([HomeWidgetSnapshot.Airing])
        case hidden(Hidden)
    }

    struct Entry: Equatable, Sendable {
        let date: Date
        let content: Content
    }

    struct Plan: Equatable, Sendable {
        let entries: [Entry]
        /// When WidgetKit should ask again. The app also reloads the widgets
        /// whenever the viewer or the rows change.
        let refreshAt: Date
    }

    /// How long a timeline lasts without the app asking for a reload.
    static let refreshInterval: TimeInterval = 6 * 60 * 60

    /// The cards a widget pages through at most.
    static let maxCards = 6

    /// The rule the snapshot fails right now, or nil when it may be shown.
    /// `viewer` is what the App Group defaults say, read in one go.
    static func hiddenReason(
        snapshot: HomeWidgetSnapshot?,
        viewer: TopShelfAccess.Snapshot,
        now: Date
    ) -> Hidden? {
        guard let snapshot else { return .noSnapshot }
        let owner = snapshot.owner
        guard owner.matches(serverID: viewer.serverID, savedAccountID: viewer.activeSavedAccountID,
                            profileID: viewer.activeProfileID),
              let serverID = viewer.serverID
        else { return .viewerChanged }
        var checked = viewer
        // The Keychain's sign-in marker isn't readable here; the remembered
        // profile must still carry the one the rows were read under.
        let remembered = viewer.launchState.rememberedByServerID[serverID]?.accountEpoch
        guard owner.matches(accountEpoch: remembered) else { return .refused(.accountChanged) }
        checked.accountEpoch = remembered
        // PINs in the Keychain were checked by the app before it saved the
        // rows; the saved profile's own flag is checked again here.
        if let refusal = TopShelfAccess.refusal(for: checked, hasStoredPIN: { _ in false }, now: now) {
            return .refused(refusal)
        }
        return nil
    }

    /// When the time-away lock would next ask who's watching, or nil when it
    /// won't while Vivid stays in the background.
    static func awayLockDeadline(_ state: ProfileLaunchState) -> Date? {
        guard let backgroundedAt = state.backgroundedAt, let timeout = state.behavior.awayTimeout else { return nil }
        return backgroundedAt.addingTimeInterval(timeout)
    }

    /// The timeline for one widget kind.
    static func plan(
        kind: HomeWidgetKind,
        snapshot: HomeWidgetSnapshot?,
        viewer: TopShelfAccess.Snapshot,
        now: Date,
        calendar: Calendar = .current
    ) -> Plan {
        let defaultRefresh = now.addingTimeInterval(refreshInterval)
        if let reason = hiddenReason(snapshot: snapshot, viewer: viewer, now: now) {
            return Plan(entries: [Entry(date: now, content: .hidden(reason))], refreshAt: defaultRefresh)
        }
        // hiddenReason only passes with a snapshot.
        guard let snapshot else {
            return Plan(entries: [Entry(date: now, content: .hidden(.noSnapshot))], refreshAt: defaultRefresh)
        }

        var entries: [Entry]
        var refreshAt = defaultRefresh
        switch kind {
        case .continueWatching:
            entries = [Entry(date: now, content: .titles(Array(snapshot.continueWatching.prefix(maxCards))))]
        case .upcoming:
            // Until Upcoming has loaded once, an empty list would claim
            // nothing is coming, so the placeholder shows instead.
            guard snapshot.upcomingKnown else {
                return Plan(entries: [Entry(date: now, content: .hidden(.noSnapshot))], refreshAt: defaultRefresh)
            }
            // Today's episodes stay until the day ends; each midnight drops
            // the day just gone.
            entries = []
            var day = now
            for _ in 0..<2 {
                entries.append(Entry(date: day, content: .airings(airings(snapshot.upcoming, onOrAfter: day, calendar: calendar))))
                guard let next = calendar.nextDate(after: day, matching: DateComponents(hour: 0, minute: 0),
                                                   matchingPolicy: .nextTime) else { break }
                day = next
            }
            if let last = entries.last?.date, last > now { refreshAt = min(refreshAt, last) }
        }

        // With a time-away lock but Vivid still on screen, there's no stamp
        // yet. Vivid asks for a reload as it leaves, and in case that reload
        // is refused, the timeline asks again within one lock period.
        if viewer.launchState.backgroundedAt == nil, let timeout = viewer.launchState.behavior.awayTimeout {
            refreshAt = min(refreshAt, now.addingTimeInterval(timeout))
        }
        // The rows end where the time-away lock would ask who's watching.
        if let deadline = awayLockDeadline(viewer.launchState) {
            if deadline <= now {
                return Plan(entries: [Entry(date: now, content: .hidden(.refused(.awayLock)))], refreshAt: defaultRefresh)
            }
            entries = entries.filter { $0.date < deadline }
            entries.append(Entry(date: deadline, content: .hidden(.refused(.awayLock))))
        }
        return Plan(entries: entries, refreshAt: refreshAt)
    }

    /// Where a Home Screen widget is in its cards, and the cards its left
    /// and right sides page to.
    struct Page: Equatable, Sendable {
        let index: Int
        let count: Int
        /// Nil when there's only one card. Paging wraps around at both ends.
        let previousID: String?
        let nextID: String?
    }

    /// The page showing the card `selected` names, or the first card when
    /// it's nil or no longer in the list. Nil when there are no cards.
    static func page(of ids: [String], selected: String?) -> Page? {
        guard !ids.isEmpty else { return nil }
        let index = selected.flatMap { ids.firstIndex(of: $0) } ?? 0
        guard ids.count > 1 else { return Page(index: index, count: 1, previousID: nil, nextID: nil) }
        return Page(index: index, count: ids.count,
                    previousID: ids[(index - 1 + ids.count) % ids.count],
                    nextID: ids[(index + 1) % ids.count])
    }

    /// The episodes airing on the day of `date` or later, soonest first.
    static func airings(
        _ airings: [HomeWidgetSnapshot.Airing],
        onOrAfter date: Date,
        calendar: Calendar = .current
    ) -> [HomeWidgetSnapshot.Airing] {
        let start = calendar.startOfDay(for: date)
        return Array(airings
            .filter { $0.day >= start }
            .sorted { ($0.airsAt ?? $0.day, $0.seriesName) < ($1.airsAt ?? $1.day, $1.seriesName) }
            .prefix(maxCards))
    }
}

extension TopShelfAccess.Snapshot {
    /// What the App Group defaults say about the viewer, without the
    /// Keychain's sign-in marker, which the caller supplies when it can.
    static func fromSharedDefaults(_ defaults: SharedDefaults, accountEpoch: String? = nil) -> Self {
        let serverID = defaults.string(forKey: SharedStorage.activeServerIdKey).flatMap { $0.isEmpty ? nil : $0 }
        return Self(
            serverID: serverID,
            activeProfileID: defaults.string(forKey: SharedStorage.profileIdKey),
            activeSavedAccountID: defaults.string(forKey: SharedStorage.activeSavedAccountKey),
            accountEpoch: accountEpoch,
            savedAccountsData: defaults.data(forKey: SharedStorage.savedAccountsKey),
            viewingProfilesData: defaults.data(forKey: SharedStorage.topShelfViewingProfilesKey),
            launchState: ProfileLaunchState.load(from: defaults)
        )
    }
}
#endif
