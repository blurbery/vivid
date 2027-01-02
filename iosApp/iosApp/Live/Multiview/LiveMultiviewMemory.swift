import Foundation

/// What multiview keeps until Vivid closes. Nothing of it is saved or synced.
/// `LiveBroadcastPlayback` makes one the first time multiview opens.
@MainActor
final class LiveMultiviewMemory {
    /// The channels that were on, the large one first.
    private struct LastSet {
        let viewer: [String]
        var channels: [LiveBroadcast]
        let accounts: [LiveStreamLedger.Account]
        /// Where each was while they're even.
        let order: [String]
    }

    /// One that has left its place, and fades where it was.
    private struct Leaver {
        let account: LiveStreamLedger.Account
        let player: LiveBroadcastPlayer
    }

    var ledger = LiveStreamLedger()
    /// The layout chosen last, for the next ones as well.
    var style = LiveMultiviewLayout.Style.large
    private var last: LastSet?
    private var leavers: [Leaver] = []

    func remember(_ tiles: [LiveMultiviewTile], order: [String], viewer: [String]) {
        last = tiles.count > 1 ? LastSet(viewer: viewer, channels: tiles.map(\.channel), accounts: tiles.map(\.account), order: order) : nil
    }

    /// The spots these had, when they're the last set's.
    func order(of channelIDs: [String]) -> [String] {
        let known = (last?.order ?? []).filter(channelIDs.contains)
        return known + channelIDs.filter { !known.contains($0) }
    }

    /// Another channel was chosen.
    func forget(unlessItHas channelID: String) {
        if last?.channels.contains(where: { $0.id == channelID }) != true { last = nil }
    }

    func forget() { last = nil }

    /// The rest of the last set, in their places, while the channel that's on
    /// was one of them. One that isn't the large one it was changes places with
    /// that. Anything whose playlist has gone, or is signed in to another
    /// account, is left out.
    func others(beside channelID: String, feed: LiveBroadcastFeed) -> [LiveBroadcast] {
        guard let last, last.viewer == feed.viewer(), let place = last.channels.firstIndex(where: { $0.id == channelID }) else { return [] }
        var channels = Array(zip(last.channels, last.accounts))
        channels.swapAt(0, place)
        return channels.dropFirst().filter { channel, account in
            feed.isListed(channel) && LiveMultiview.account(of: channel, in: feed) == account
        }.map(\.0)
    }

    // MARK: Streams that are closing

    /// Its sound goes at once, and its picture once it has faded.
    func see(off player: LiveBroadcastPlayer, on account: LiveStreamLedger.Account) {
        player.beHeard(false)
        // It has nothing more to say to the Lock Screen.
        player.take(.beside)
        leavers.append(Leaver(account: account, player: player))
        Task { [weak self, weak player] in
            try? await Task.sleep(for: .seconds(0.7))
            guard let self, let player else { return }
            close { $0.player === player }
        }
    }

    /// Everything that's on its way out, for a channel that's about to open or
    /// for the end of live TV.
    func closeLeavers() { close { _ in true } }

    /// Returns once the account's have let go of their connections. Whether
    /// there were any.
    func streamsClosed(on account: LiveStreamLedger.Account, within limit: TimeInterval) async -> Bool {
        let going = leavers.filter { $0.account == account } + closing.filter { $0.account == account }
        close { $0.account == account }
        for leaver in going { await leaver.player.controller.engine.streamsClosed(within: limit) }
        return !going.isEmpty
    }

    /// How many of the account's still have their connection, though they've
    /// left their places.
    func going(on account: LiveStreamLedger.Account) -> Int {
        leavers.count { $0.account == account } + closing.count { $0.account == account }
    }

    /// Closed, and not yet known to have let go.
    private var closing: [Leaver] = []

    private func close(_ isOne: (Leaver) -> Bool) {
        for leaver in leavers.filter(isOne) { close(leaver.player, on: leaver.account) }
        leavers.removeAll(where: isOne)
    }

    /// Closes one at once, with the TV's mode left to those still on.
    func close(_ player: LiveBroadcastPlayer, on account: LiveStreamLedger.Account) {
        let leaver = Leaver(account: account, player: player)
        player.close(keepingDisplayMode: true)
        closing.append(leaver)
        Task { [weak self] in
            await player.controller.engine.streamsClosed(within: 10)
            self?.closing.removeAll { $0.player === player }
        }
    }
}
