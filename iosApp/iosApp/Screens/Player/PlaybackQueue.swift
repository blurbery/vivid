import Combine
import Foundation
import Observation
import SwiftUI

/// Resolve the stored pick against the file the refreshed page actually
/// displays. Track indexes from a removed file cannot follow its replacement.
struct QueueEditionSelection {
    let fileID: Int?
    let audio: Int?
    let subtitle: Int?

    init(selected: Int?, displayed: Int?, audio: Int?, subtitle: Int? = nil) {
        let stale = displayed == nil || (selected != nil && selected != displayed)
        self.audio = stale ? nil : audio
        self.subtitle = stale ? nil : subtitle
        fileID = selected != nil || audio != nil || subtitle != nil ? displayed : nil
    }
}

/// An entry the viewer picked in the queue sheet, and when they picked it.
/// It plays once the sheet has closed, and a playback hold that began in
/// between is judged against the pick, not the sheet's closing.
struct PlaybackQueueSelection: Equatable {
    let entry: PlaybackQueueEntry
    let pickedAt: ViewerStartStamp

    /// Picked now.
    @MainActor
    init(_ entry: PlaybackQueueEntry) {
        self.entry = entry
        pickedAt = VividPlaybackHold.shared.waitingStart()
    }
}

/// Two selections of the same title are independent, even with identical editions.
struct PlaybackQueueEntry: Identifiable, Equatable, Sendable {
    fileprivate(set) var id = UUID()
    let contentId: String
    let title: String
    var seriesId: String? = nil
    var seriesTitle: String? = nil
    var seasonNumber: Int? = nil
    var episodeNumber: Int? = nil
    var preferredFileId: Int? = nil
    var audioTrackIndex: Int? = nil
    var subtitleTrackIndex: Int? = nil
    var subtitleChoice: LucidSubtitleInventory.Choice? = nil
    var downloadedSubtitle: QueuedOpenSubtitle? = nil
    var editionName: String? = nil
    /// The cut the page showed, for a title with more than one, so the entry
    /// keeps it when no file is pinned.
    var edition: String? = nil
    /// Queued from a card whose title was hidden. `title` is then the
    /// episode's number, which the queue already shows.
    var hidesTitle = false

    var displayTitle: String {
        guard let seasonNumber, let episodeNumber else { return title }
        let number = String(localized: "S\(String(seasonNumber)):E\(String(episodeNumber))")
        return [seriesTitle, number, hidesTitle ? nil : title].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// In memory only. The session invalidates the queue on lock, and every access
/// checks identity too, including during a server switch before SwiftUI updates.
@MainActor @Observable
final class PlaybackQueue {
    struct Scope: Equatable {
        let server: String
        let profile: String
        let account: String?
    }

    // A newly saved profile gets a local UUID after sign-in. The live
    // server user and viewing profile already identify the viewer before
    // that save, including when the saved-account list is full.
    static let shared = PlaybackQueue(
        canStart: { !PrismCenter.shared.isActive && !PrismCenter.shared.isBusy },
        scope: {
            let accounts = TVSavedAccountStore.shared
            guard !accounts.showsSelector, !accounts.busy, !TVLoginPreparation.shared.isPresented,
                  let identity = VividCacheScope.currentIdentity,
                  identity.serverID == ServerRegistry.shared.activeServerId else { return nil }
            return Scope(server: identity.serverID, profile: identity.profileID, account: identity.accountID)
        }
    )

    private let canStart: () -> Bool
    var canPresent: Bool { canStart() && reservedID == nil && currentScope() != nil }

    private let currentScope: () -> Scope?
    private var owner: Scope?
    private var items: [PlaybackQueueEntry] = []
    private(set) var scopeID = UUID()
    private(set) var reservedID: UUID?
    private var presentationID: UUID?
    private weak var presenter: AppRouter?
    let changes = PassthroughSubject<Void, Never>()

    init(canStart: @escaping () -> Bool = { true }, scope: @escaping () -> Scope?) {
        self.canStart = canStart
        currentScope = scope
        owner = scope()
    }

    var entries: [PlaybackQueueEntry] {
        guard let owner, owner == currentScope() else { return [] }
        return items
    }

    func displayTitle(for entry: PlaybackQueueEntry) -> String {
        let title = [entry.displayTitle, entry.editionName].compactMap { $0 }
            .filter { !$0.isEmpty }.joined(separator: " · ")
        let matches = entries.filter { $0.contentId == entry.contentId }
        guard matches.count > 1, let index = matches.firstIndex(where: { $0.id == entry.id }) else {
            return title
        }
        return String(localized: "\(title) · \(index + 1) of \(matches.count)")
    }

    func sessionChanged(locked: Bool = false) {
        let scope = locked ? nil : currentScope()
        guard locked || owner != scope else { return }
        owner = scope
        scopeID = UUID()
        reservedID = nil
        presentationID = nil
        presenter = nil
        items.removeAll()
        changes.send()
    }

    func add(_ entry: PlaybackQueueEntry, next: Bool) {
        sessionChanged()
        guard owner != nil, !entry.contentId.isEmpty else { return }
        var selection = entry
        // A menu can stay open between selections. Always give a repeat its own identity.
        if items.contains(where: { $0.id == entry.id }) {
            selection.id = UUID()
        }
        items.insert(selection, at: next ? 0 : items.count)
        changes.send()
    }

    func remove(_ id: UUID) {
        guard reservedID != id, let index = entries.firstIndex(where: { $0.id == id }) else { return }
        items.remove(at: index)
        changes.send()
    }

    func move(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        guard !offsets.isEmpty, offsets.allSatisfy(entries.indices.contains),
              (0...items.count).contains(destination) else { return }
        items.move(fromOffsets: offsets, toOffset: destination)
        changes.send()
    }

    /// The list stays intact until the engine confirms the selected start.
    func reserve(_ id: UUID) -> Bool {
        guard reservedID == nil, entries.contains(where: { $0.id == id }) else { return false }
        reservedID = id
        return true
    }

    func finish(_ id: UUID, started: Bool) {
        guard reservedID == id else { return }
        reservedID = nil
        presentationID = nil
        presenter = nil
        if started { remove(id) }
    }

    /// Opens the player on an entry the viewer picked from the queue.
    /// `viewerStart` is when they picked it. Without one the pick is stamped
    /// here, which suits a tap that calls straight in; a caller that
    /// presents later (once its queue sheet has closed) passes the stamp it
    /// took at the pick, so a playback hold that began in between still
    /// keeps the title paused.
    func present(_ entry: PlaybackQueueEntry, router: AppRouter, viewerStart: ViewerStartStamp? = nil) {
        presentationChanged()
        let root = router.appRouter ?? router
        guard canPresent, root.authState == .authenticated,
              root.presentedPlayer == nil, router.presentedPlayer == nil,
              reserve(entry.id) else { return }
        router.presentPlayer(contentId: entry.contentId, queueEntryID: entry.id, fileId: entry.preferredFileId,
                             audioTrackIndex: entry.audioTrackIndex, subtitleTrackIndex: entry.subtitleTrackIndex,
                             edition: entry.edition,
                             viewerStart: viewerStart ?? VividPlaybackHold.shared.viewerStamp())
        presenter = router
        presentationID = router.presentedPlayer?.id
    }

    func presentationChanged() {
        if let presentationID, presenter?.presentedPlayer?.id != presentationID, let reservedID {
            finish(reservedID, started: false)
        }
    }

    func takePresented(for contentId: String, presentationID caller: UUID?) -> UUID? {
        presentationChanged()
        guard let caller, presentationID == caller, let reservedID else { return nil }
        guard canStart(), entries.contains(where: { $0.id == reservedID && $0.contentId == contentId }) else {
            finish(reservedID, started: false)
            return nil
        }
        presentationID = nil
        presenter = nil
        return reservedID
    }
}
