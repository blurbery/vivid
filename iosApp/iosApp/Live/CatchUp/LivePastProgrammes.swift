import Foundation
import Observation

/// Past Programmes for one channel, as its list shows them. Make one as the
/// list opens, `open` it, and `close` it as the list goes.
///
/// Nothing is asked for before `open`, and what's being read stops with
/// `close`. The same channel opened again within a few minutes is listed from
/// memory.
@MainActor
@Observable
final class LivePastProgrammes {
    enum State: Equatable {
        /// `days` is empty, or has what there was before `tryAgain`.
        case loading
        /// `days` has something in it.
        case listed
        /// The channel keeps no past, or isn't the viewer's any more.
        case empty
        /// The service couldn't be asked. `days` has what's known without it,
        /// which is often only hours and can be nothing. `tryAgain` asks again.
        case failed(LivePlaylistError)
    }

    /// The newest day first, and in each the newest programme first. An hour
    /// nothing is known about has no title.
    private(set) var days: [LivePastDay] = []
    private(set) var state = State.loading
    let channel: LiveBroadcast
    @ObservationIgnored private let store: LivePlaylistStore
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private var reading: Task<Void, Never>?
    /// Until what's on now is over, and joins the list.
    @ObservationIgnored private var following: Task<Void, Never>?

    init(_ channel: LiveBroadcast, store: LivePlaylistStore = .shared, calendar: Calendar = .autoupdatingCurrent) {
        self.channel = channel
        self.store = store
        self.calendar = calendar
    }

    /// Does nothing while it's already being read.
    func open() { read(quietly: false) }

    /// `quietly` for a list that's being looked at, which stays as it is until
    /// there's more of it.
    private func read(quietly: Bool) {
        guard reading == nil else { return }
        following?.cancel()
        if !quietly { state = .loading }
        reading = Task { [weak self, store, channel, calendar] in
            let result: Result<LivePlaylistStore.Past, Error>
            do { result = .success(try await store.past(of: channel)) } catch { result = .failure(error) }
            let days = await Self.days((try? result.get())?.programmes ?? [], calendar)
            guard let self, !Task.isCancelled else { return }
            reading = nil
            defer { follow() }
            if quietly, (try? result.get())?.problem != nil { return }
            self.days = days
            switch result {
            case .success(let past): state = past.problem.map(State.failed) ?? (days.isEmpty ? .empty : .listed)
            // Another profile's turn, or the playlist has gone.
            case .failure: state = .empty
            }
        }
    }

    private func follow() {
        guard state == .listed, let end = store.guide.programme(channel.id, at: .now)?.end, end > .now else { return }
        following = Task { [weak self] in
            try? await Task.sleep(for: .seconds(end.timeIntervalSinceNow + 1))
            if !Task.isCancelled { self?.read(quietly: true) }
        }
    }

    /// The same, once it has failed.
    func tryAgain() { open() }

    /// The viewer's days begin at other moments now.
    func regroup() { days = LivePast.days(days.flatMap(\.programmes), calendar: calendar) }

    func close() {
        reading?.cancel()
        reading = nil
        following?.cancel()
    }

    /// Off the main actor.
    private nonisolated static func days(_ programmes: [LivePastProgramme], _ calendar: Calendar) async -> [LivePastDay] {
        LivePast.days(programmes, calendar: calendar)
    }
}
