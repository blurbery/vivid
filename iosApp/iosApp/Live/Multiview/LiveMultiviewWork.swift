import Foundation

/// What the screens ask of multiview. Each of these says whether it did
/// anything, where that isn't plain.
///
/// What moves does so through `LiveBroadcastPlayback.arrange`, all at once and
/// on one curve, and a later press carries on from where the pictures are. What
/// a picture costs, and who may pause it, changes only once they stand still.
extension LiveMultiview {
    /// Why nothing at all can be added now: four, or as many as the device
    /// shows. Nil while there's room.
    var limit: Limit? {
        let device = Self.deviceLimit ?? 1, most = min(device, memory.managed ?? device)
        if tiles.count >= Self.most { return .four }
        if tiles.count >= most { return .device(most) }
        if tiles.contains(where: \.is4K), tiles.count >= LiveMultiviewGuard.mostWithFourK(deviceShows: device) { return .fourK }
        // Until it has cooled down.
        if care.isHot { return .device(tiles.count) }
        return nil
    }

    /// Why this channel can't be added now. Nil when it can, and for one
    /// that's already on. It goes by the channel's account, so a full
    /// playlist says nothing of another's channels.
    func limit(adding channel: LiveBroadcast) -> Limit? {
        guard !isOn(channel.id) else { return nil }
        if let limit { return limit }
        if LiveMultiviewGuard.saysFourK(channel.name),
           tiles.count >= LiveMultiviewGuard.mostWithFourK(deviceShows: Self.deviceLimit ?? 1) { return .fourK }
        guard let feed = playback?.feed else { return nil }
        let account = Self.account(of: channel, in: feed), said = feed.allowance(channel)
        if let allowed = memory.ledger.allowed(account, saying: said), !memory.ledger.hasRoom(for: channel.id, on: account, saying: said) {
            return .playlist(allowed)
        }
        return tiles.contains { $0.account == account && $0.state == .closed(.refused) } ? .inUse : nil
    }

    func isOn(_ channelID: String) -> Bool { tile(channelID) != nil }

    /// Opens it in the next small place. False at a limit, which changes
    /// nothing that's on.
    @discardableResult
    func add(_ channel: LiveBroadcast) -> Bool {
        guard let playback, canAct, !isOn(channel.id), limit(adding: channel) == nil else { return false }
        startAgain()
        let tile = LiveMultiviewTile(channel: channel, player: nil, login: playback.feed.account(channel))
        added.append(channel.id)
        playback.arrange { tiles.append(tile) }
        open(tile, .viewer(VividPlaybackHold.shared.viewerStamp()))
        return true
    }

    /// The place after it takes its own. Removing the large one makes the
    /// first small one that's on large, with the sound. The last one stays.
    func remove(_ channelID: String) {
        guard let playback, canAct, tiles.count > 1, let place = tiles.firstIndex(where: { $0.id == channelID }) else { return }
        let tile = tiles[place]
        let next = place == 0 ? tiles.dropFirst().first { !$0.isClosed } ?? tiles[1] : tiles[0]
        let isLast = tiles.count == 2 && stage != .choosing
        letGo(of: tile)
        // The page reads the large one's player, so there has to be one. None of
        // the others is open here, so its account has room for it.
        if place == 0 { reopen(next) }
        added.removeAll { $0 == channelID }
        playback.arrange {
            tiles.remove(at: place)
            if place == 0, let from = tiles.firstIndex(where: { $0 === next }), from > 0 { tiles.insert(tiles.remove(at: from), at: 0) }
            if place == 0 || heardID == channelID { heardID = next.id }
            playback.largeChanged()
            // One on its own is the ordinary player.
            if isLast { playback.endMultiview(comesBack: false) }
        }
        applySound()
        if let player = tile.player { memory.see(off: player, on: tile.account) }
        // The Lock Screen is the new one's from here.
        if place == 0, !isLast { settle() }
    }

    /// It and the large one change places, and it's heard. Nothing is opened
    /// again.
    func makeLarge(_ channelID: String) {
        guard let playback, canAct, let place = tiles.firstIndex(where: { $0.id == channelID }), place > 0 else { return }
        guard !isStoppedFromOutside else { return startAgain() }
        guard !tiles[place].isClosed, tiles[place].player != nil else { return tryAgain(channelID) }
        playback.arrange { swap(place) }
        playback.largeChanged()
        applySound()
    }

    /// Hears a small one where it is, until the next swap or full screen.
    func hear(_ channelID: String) {
        guard canAct, tile(channelID)?.player != nil else { return }
        heardID = channelID
        applySound()
    }

    /// One that gave up or was closed, once more.
    func tryAgain(_ channelID: String) {
        guard let playback, canAct, let tile = tile(channelID), tile.isClosed else { return }
        guard !isStoppedFromOutside else { return startAgain() }
        guard memory.ledger.hasRoom(for: tile.id, on: tile.account, saying: playback.feed.allowance(tile.channel)),
              hasRoomOnDevice(for: tile) else { return }
        reopen(tile)
    }

    /// Play, after something outside Vivid stopped them: all at live.
    func startAgain() {
        guard isStoppedFromOutside else { return }
        isStoppedFromOutside = false
        large?.player?.joinLive()
        startTheRest()
    }

    /// The channels come in under the pictures.
    func showChannels() { show(.choosing) }

    /// The channels go, and the pictures take the screen. With only one on
    /// that's the ordinary full screen, and multiview is over.
    func putChannelsAway() {
        guard let playback, canAct, stage != .fullScreen else { return }
        guard tiles.count > 1 else {
            return playback.arrange { playback.endMultiview(comesBack: false) }
        }
        show(.watching)
    }

    /// The ordinary full screen for one of them, which becomes the large one.
    /// Back from there is `returnToPictures`.
    func openFullScreen(_ channelID: String) {
        guard let playback, canAct, stage != .fullScreen, let place = tiles.firstIndex(where: { $0.id == channelID }) else { return }
        guard !isStoppedFromOutside else { return startAgain() }
        guard place == 0 || (!tiles[place].isClosed && tiles[place].player != nil) else { return tryAgain(channelID) }
        playback.arrange {
            swap(place)
            stage = .fullScreen
        }
        playback.largeChanged()
        applySound()
    }

    func returnToPictures() {
        guard stage == .fullScreen else { return }
        show(.watching)
    }

    // MARK: How

    /// Nothing changes while the large one goes back to the page, or once
    /// multiview is over.
    private var canAct: Bool {
        guard let playback, playback.multiview === self else { return false }
        return playback.phase != .returning && playback.phase != .idle
    }

    private func show(_ new: Stage) {
        guard let playback, canAct, stage != new else { return }
        if stage == .fullScreen, let player = large?.player {
            // It could be paused there, or be in the channel's past.
            player.take(.large(canPause: false))
            if !isStoppedFromOutside { player.joinLive() }
            return playback.restThenArrange { [weak self] in self?.stage = new }
        }
        playback.arrange { stage = new }
    }

    private func swap(_ place: Int) {
        tiles.swapAt(0, place)
        heardID = tiles[0].id
    }
}
