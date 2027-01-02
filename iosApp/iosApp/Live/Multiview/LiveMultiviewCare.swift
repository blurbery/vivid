import SwiftUI
import UIKit

/// How multiview looks after its streams: opening them one account's worth at
/// a time, hearing one, and letting the newest small one go before the others
/// suffer. Nothing here ever closes the large one.
extension LiveMultiview {
    struct Care {
        var guarding = LiveMultiviewGuard()
        /// Simulators decode everything on the processor, and their drops say
        /// nothing.
        var readsDecoders = !AppleDecodeCapabilities.isSimulator
        var heat: @MainActor () -> ProcessInfo.ThermalState = { ProcessInfo.processInfo.thermalState }
        var looking: Task<Void, Never>?
        /// The last memory warning.
        var warnedAt: TimeInterval?
        /// The first warning closes one already: there may not be another.
        var closesAtFirstWarning = LiveMultiviewDevice.isTight
        /// Opens the small ones again, one after another.
        var opening: Task<Void, Never>?
        var observers: [NSObjectProtocol] = []
        /// Vivid is off the screen, and only the large one may play on.
        var isAway = false

        @MainActor var isHot: Bool { [.serious, .critical].contains(heat()) }
    }

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    // MARK: Beginning and ending

    /// Takes in the channel that's on, and keeps places for the ones that come
    /// back with it. Nothing opens yet.
    func seat(_ player: LiveBroadcastPlayer, on channel: LiveBroadcast, with others: [LiveBroadcast]) {
        guard let playback else { return }
        let large = LiveMultiviewTile(channel: channel, player: player, login: playback.feed.account(channel))
        tiles = [large]
        added = [channel.id]
        heardID = channel.id
        memory.ledger.opens(channel.id, on: large.account, isNew: false, at: now)
        lookAfter(player, in: large)
        for channel in others where limit(adding: channel) == nil {
            let tile = LiveMultiviewTile(channel: channel, player: nil, login: playback.feed.account(channel))
            tiles.append(tile)
            added.append(channel.id)
            memory.ledger.opens(channel.id, on: tile.account, isNew: false, at: now)
        }
        order = memory.order(of: tiles.map(\.id))
        describe()
    }

    func begin() {
        let centre = NotificationCenter.default
        care.observers = [
            centre.addObserver(forName: VividPlaybackHold.holdBeganNotification, object: nil, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.wasStopped() }
            },
            centre.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.memoryIsShort() }
            },
        ]
        isStoppedFromOutside = VividPlaybackHold.shared.isHeld
        care.looking = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(LiveMultiviewGuard.glance))
                guard !Task.isCancelled, let self else { return }
                look()
            }
        }
        if !isStoppedFromOutside { startTheRest() }
    }

    /// The small ones go, and the large one is a channel on its own again,
    /// unless it `stops` as well.
    func end(stops: Bool = false) {
        care.looking?.cancel()
        care.opening?.cancel()
        care.observers.forEach(NotificationCenter.default.removeObserver)
        care.observers = []
        for tile in tiles.dropFirst() {
            letGo(of: tile)
            if let player = tile.player { memory.see(off: player, on: tile.account) }
        }
        guard let large else { return }
        // One that plays on is no longer counted here, and hasn't gone.
        if stops { letGo(of: large) } else { memory.ledger.closed(large.id, wasHLS: false, at: now) }
        memory.ledger.forgetSuspicions()
        guard let player = large.player else { return }
        player.beHeard(true)
        player.waitsForRoom = nil
        player.controller.engine.audioOutputOpened = nil
        player.take(.alone)
    }

    /// Who may pause, who speaks to the Lock Screen and what each picture costs,
    /// once they've stopped moving.
    func settle() {
        for tile in tiles.dropFirst() { tile.player?.take(.beside) }
        large?.player?.take(.large(canPause: stage == .fullScreen))
        care.guarding.startAgain()
    }

    /// With Reduce Motion they've changed places already, and only come up.
    func fade() {
        isFading = true
        Task { [weak self] in withAnimation(.easeOut(duration: 0.2)) { self?.isFading = false } }
    }

    // MARK: Opening

    func open(_ tile: LiveMultiviewTile, _ origin: PlaybackStartOrigin) {
        guard let playback else { return }
        let player = playback.makePlayer()
        player.take(.beside)
        player.beHeard(tile.id == heardID)
        lookAfter(player, in: tile)
        tile.closed = nil
        tile.player = player
        memory.ledger.opens(tile.id, on: tile.account, isNew: true, at: now)
        player.tune(to: tile.channel, startOrigin: origin)
        describe()
    }

    /// One that gave up asks again. One that was closed has another player.
    func reopen(_ tile: LiveMultiviewTile) {
        guard tile.isClosed || tile.player == nil else { return }
        let origin = PlaybackStartOrigin.viewer(VividPlaybackHold.shared.viewerStamp())
        guard let player = tile.player else { return open(tile, origin) }
        memory.ledger.opens(tile.id, on: tile.account, isNew: true, at: now)
        player.retry()
    }

    private func lookAfter(_ player: LiveBroadcastPlayer, in tile: LiveMultiviewTile) {
        let id = tile.id, account = tile.account
        player.waitsForRoom = { [weak self, weak player] channel in
            guard let self, let player else { return false }
            // Full screen's own Retry comes only here, and has a stream again,
            // unless another channel has taken its place on the account.
            if !memory.ledger.isOpen(id), self.tile(id)?.player === player {
                guard memory.ledger.hasRoom(for: id, on: account, saying: playback?.feed.allowance(channel)) else { return false }
                memory.ledger.opens(id, on: account, isNew: true, at: now)
            }
            await waitForRoom(for: id, on: account, channel, player)
            memory.ledger.asks(id, at: now)
            return true
        }
        player.controller.engine.audioOutputOpened = { [weak self] in
            guard let self, let heardID else { return }
            self.tile(heardID)?.player?.controller.engine.askForItsSpeakers()
        }
    }

    /// Where the account has streams to spare there's nothing to wait for.
    /// Otherwise every stream that's closing on it has closed first, and the
    /// service has stopped counting any HLS viewer who has gone.
    private func waitForRoom(for id: String, on account: LiveStreamLedger.Account, _ channel: LiveBroadcast, _ player: LiveBroadcastPlayer) async {
        guard let playback else { return }
        let said = playback.feed.allowance(channel), patience = playback.patience
        // One that's on its way out still has its stream, and so does a viewer
        // the service is still counting.
        let going = memory.going(on: account) + memory.ledger.lingering(on: account, at: now)
        guard (memory.ledger.share(of: id, on: account, saying: said) ?? 1) - going < 2 else { return }
        let wereAny = await memory.streamsClosed(on: account, within: patience.closing)
        // And any other's that's opening again, whose old one still counts.
        await VividMPVPlayer.retiredStreamsClosed(within: patience.closing)
        if wereAny { try? await Task.sleep(for: .seconds(patience.settling)) }
        let wait = memory.ledger.wait(for: id, on: account, saying: said, at: now)
        if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
    }

    /// The large one is playing, or soon will be. The others follow, each once
    /// the one before has a picture or has taken too long about it.
    func startTheRest() {
        care.opening?.cancel()
        let ids = tiles.dropFirst().map(\.id)
        care.opening = Task { [weak self] in
            await self?.hasOpened(self?.large?.id)
            for id in ids {
                guard !Task.isCancelled, let self else { return }
                guard let tile = tile(id), tile !== large else { continue }
                if let player = tile.player {
                    player.joinLive()
                } else if tile.closed == nil {
                    guard memory.ledger.hasRoom(for: id, on: tile.account, saying: playback?.feed.allowance(tile.channel)) else {
                        tile.closed = .refused
                        letGo(of: tile)
                        continue
                    }
                    guard hasRoomOnDevice(for: tile) else {
                        tile.closed = .eased
                        letGo(of: tile)
                        continue
                    }
                    open(tile, .automatic)
                }
                await hasOpened(id)
            }
        }
    }

    private func hasOpened(_ id: String?) async {
        guard let id else { return }
        let limit = now + 3
        while !Task.isCancelled, now < limit, let state = tile(id)?.state, state == .opening || state == .reconnecting {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    // MARK: Sound

    func soundFollowsTheLargeOne() {
        heardID = large?.id
        applySound()
    }

    /// The one before is silent before the next is heard.
    func applySound() {
        for tile in tiles where tile.id != heardID { tile.player?.beHeard(false) }
        guard let heardID, let player = tile(heardID)?.player else { return }
        player.beHeard(true)
        player.controller.engine.askForItsSpeakers()
    }

    // MARK: What the players say

    func showedPicture(_ tile: LiveMultiviewTile) {
        if !memory.ledger.isOpen(tile.id) { memory.ledger.opens(tile.id, on: tile.account, isNew: false, at: now) }
        memory.ledger.showedPicture(tile.id, at: now)
    }

    /// Its place stays and says why. Nothing else is touched.
    func gaveUp(_ tile: LiveMultiviewTile) {
        letGo(of: tile)
        // Nobody would be heard. The large one keeps the sound where it fails
        // itself, as nothing takes its place.
        if heardID == tile.id, tile !== large { soundFollowsTheLargeOne() }
    }

    /// A service that ends one stream for another would go on doing so for as
    /// long as both asked. The newer one goes, and the older one comes back.
    func wasCutOff(_ tile: LiveMultiviewTile, at lastArrived: TimeInterval) {
        guard let newer = memory.ledger.lost(tile.id, at: lastArrived, isHLS: tile.player?.isHLS == true).flatMap(self.tile) else { return }
        LiveBroadcastPlayer.logger.warning("Multiview: a stream was cut off for another on its account")
        // Never the large one: the newest small one on its account goes instead.
        let going = [newer, tile].first { $0 !== large } ?? newest.compactMap(self.tile).first { $0.account == tile.account }
        if let going { close(going, because: .refused) }
    }

    func read(_ tile: LiveMultiviewTile) {
        let most = LiveMultiviewDevice.limitWithFourK
        // Once the 4K one has gone there's room for the rest.
        for id in newest where open.count > most && tiles.contains(where: \.is4K) { self.tile(id).map { close($0, because: .eased) } }
    }

    /// The channels' names and programmes, as the guide has them now.
    func describe() {
        guard let playback else { return }
        for tile in tiles {
            if tile === large, playback.channelID == tile.id {
                if let channel = playback.channel, channel != tile.channel { tile.channel = channel }
                if tile.programme != playback.programme { tile.programme = playback.programme }
                continue
            }
            let channel = playback.feed.current(tile.channel) ?? tile.channel
            if channel != tile.channel {
                tile.channel = channel
                tile.player?.isNow(channel)
            }
            let programme = playback.atLive(channel)
            if tile.programme != programme { tile.programme = programme }
            if tile.player?.programme != programme { tile.player?.programme = programme }
        }
    }

    // MARK: Leaving and being stopped

    /// Only the large one may play where nobody can see it.
    func leftApp() {
        care.isAway = true
        care.opening?.cancel()
        for tile in tiles.dropFirst() {
            guard let player = tile.player else { continue }
            if case .closed(let reason) = tile.state { tile.closed = reason }
            letGo(of: tile)
            tile.player = nil
            memory.close(player, on: tile.account)
        }
        soundFollowsTheLargeOne()
    }

    /// The small ones open again one at a time, unless a call stopped them all.
    /// Then it's for the viewer to start them.
    func cameBack() {
        guard care.isAway else { return }
        care.isAway = false
        care.guarding.startAgain()
        if !isStoppedFromOutside { startTheRest() }
    }

    private func wasStopped() {
        guard !isStoppedFromOutside else { return }
        isStoppedFromOutside = true
        care.opening?.cancel()
        // The players are paused just after this.
        Task { [weak self] in self?.large?.player?.publishNowPlaying() }
    }

    // MARK: Too much

    /// The small ones that are open, the last one added first.
    private var newest: [String] { added.reversed().filter { id in id != large?.id && open.contains { $0.id == id } } }
    private var open: [LiveMultiviewTile] { tiles.filter { $0.player != nil && !$0.isClosed } }

    /// Whether the device can take this one, which has a place and no stream.
    /// What it managed before says nothing against a viewer who asks again:
    /// it's looked after from the start, and closed again if it has to be.
    func hasRoomOnDevice(for tile: LiveMultiviewTile) -> Bool {
        let others = open.filter { $0 !== tile }, device = Self.deviceLimit ?? 1
        guard !care.isHot, others.count < device else { return false }
        let isFourK = LiveMultiviewGuard.saysFourK(tile.channel.name) || others.contains(where: \.is4K)
        return !isFourK || others.count < LiveMultiviewDevice.limitWithFourK
    }

    private func look() {
        guard !care.isAway, !isStoppedFromOutside else { return care.guarding.startAgain() }
        let pictures = open.map { tile in
            let engine = tile.player?.controller.engine, reading = tile.player?.reading
            return LiveMultiviewGuard.Picture(
                id: tile.id, rate: reading.flatMap { $0.rate ?? $0.measuredRate },
                dropped: care.readsDecoders ? engine?.liveTelemetry?.droppedFrameCount : nil,
                isPlaying: tile.state == .playing && tile.player?.isWaiting == false)
        }
        if let order = care.guarding.look(pictures, newest: newest, heat: care.heat(), at: now) { follow(order) }
        // No time for one at a time.
        if care.heat() == .critical { newest.compactMap(tile).forEach { close($0, because: .eased) } }
    }

    /// The first is answered by the players, which cut what they hold. One goes
    /// at another soon after, or at once on a device that's tight. So do any
    /// still waiting for their turn to open, which would take its room again.
    func memoryIsShort() {
        let isAnother = care.warnedAt.map { now - $0 < 30 } ?? false
        care.warnedAt = now
        guard !care.isAway, isAnother || care.closesAtFirstWarning else { return }
        for tile in tiles where tile !== large && tile.player == nil && tile.closed == nil {
            letGo(of: tile)
            tile.closed = .eased
        }
        guard let last = newest.first else { return }
        follow(.init(close: last, why: .memory))
    }

    private func follow(_ order: LiveMultiviewGuard.Order) {
        guard let tile = tile(order.close), tile !== large else { return }
        LiveBroadcastPlayer.logger.warning("Multiview: closed one of \(self.open.count, privacy: .public) why=\(String(describing: order.why), privacy: .public)")
        close(tile, because: .eased)
    }

    private func close(_ tile: LiveMultiviewTile, because reason: LiveMultiviewTile.Reason) {
        guard tile !== large, let player = tile.player else { return }
        letGo(of: tile)
        tile.closed = reason
        tile.player = nil
        if heardID == tile.id { heardID = large?.id }
        memory.close(player, on: tile.account)
        applySound()
    }

    /// Its account has room for another.
    func letGo(of tile: LiveMultiviewTile) {
        // A stream that was refused was never counted.
        let wasCounted = tile.player.map { $0.isHLS && $0.lastLoss?.isBusy != true } ?? false
        memory.ledger.closed(tile.id, wasHLS: wasCounted, at: now)
    }
}
