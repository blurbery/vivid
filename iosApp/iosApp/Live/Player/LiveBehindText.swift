import Foundation

extension LiveStanding {
    /// Far enough behind for it to be worth saying, and for Back to Live. A
    /// channel played again sooner than this after a pause is still at live.
    var isBehind: Bool { !isLive && behind >= 2 }
}

/// What's said beside a channel's name of a viewer who isn't at live: how far
/// behind they are, when what they're watching was on, or how much is held of
/// a channel that can't be asked for it again.
enum LiveBehindText {
    /// Nil at live.
    @MainActor
    static func words(_ player: LiveBroadcastPlayer, isSpoken: Bool = false) -> String? {
        player.standing.flatMap {
            words($0, programme: player.programme, isPaused: player.isPaused,
                  hasRunOut: player.hasRunOut || player.room?.hasRunOut == true, isLost: player.isStale, isSpoken: isSpoken)
        }
    }

    /// - Parameters:
    ///   - hasRunOut: there's no room for more of it, or no more is coming.
    ///   - isLost: what was held has gone, so Play goes back to live.
    static func words(_ standing: LiveStanding, programme: LiveProgramme?, isPaused: Bool, hasRunOut: Bool, isLost: Bool = false,
                      isSpoken: Bool = false) -> String? {
        guard !standing.isLive else { return nil }
        let hasPast = standing.reach != nil
        if hasPast, let programme, programme.end <= standing.now { return started(programme.start, now: standing.now) }
        if !hasPast {
            if isLost { return nil }
            if hasRunOut {
                guard standing.held >= 1 else { return nil }
                let held = length(standing.held, isSpoken: isSpoken)
                return isPaused
                    ? String(localized: "\(held) held, then live", comment: "Live TV, paused for so long that there's no room for more: what Play shows before it joins the channel live, for example 12m held, then live")
                    : String(localized: "\(held) left, then live", comment: "Live TV, after a long pause: how much is left to watch before it joins the channel live, for example 12m left, then live")
            }
        }
        guard standing.isBehind else { return nil }
        let behind = length(standing.behind, isSpoken: isSpoken)
        return hasPast || !isPaused
            ? String(localized: "\(behind) behind live", comment: "Live TV: how far behind the live broadcast the viewer is, for example 6m behind live")
            : String(localized: "\(behind) held", comment: "Live TV, paused: how much of the channel is being held for Play, for example 6m held")
    }

    /// "7:30 pm", or "Yesterday, 7:30 pm".
    private static func started(_ start: Date, now: Date) -> String {
        #if os(iOS)
        let day = LiveTouchPastText.day(start, now: now)
        #else
        let day = LiveGuideText.dayIfAnother(start, than: now)
        #endif
        return [day, LiveGuideText.time(start)].compactMap { $0 }.joined(separator: ", ")
    }

    /// "45s", "6m" or "1h 5m", and "6 minutes" for VoiceOver.
    static func length(_ seconds: TimeInterval, isSpoken: Bool = false) -> String {
        let whole = Int(max(1, seconds).rounded(.down))
        if isSpoken {
            let units: Set<Duration.UnitsFormatStyle.Unit> = whole < 60 ? [.seconds] : [.hours, .minutes]
            return Duration.seconds(whole < 60 ? whole : whole / 60 * 60).formatted(.units(allowed: units, width: .wide))
        }
        guard whole >= 60 else { return Duration.seconds(whole).formatted(.units(allowed: [.seconds], width: .narrow)) }
        return LiveGuideText.length(minutes: whole / 60)
    }
}
