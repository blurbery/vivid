import Foundation

/// What the engine says about the pictures it's decoding now, as it says it.
/// Nil is not known yet.
struct LiveBroadcastReading: Equatable, Sendable {
    var width = 0
    var height = 0
    /// The rate the stream claims. Services often get it wrong or leave it out.
    var claimedRate: Double?
    /// The rate the pictures really come at, once doubled.
    var measuredRate: Double?
    /// Two fields to a picture, and each being shown as one of its own.
    var isDoubled = false
    var isInterlaced = false
    var transfer: String?
    var primaries: String?
    var matrix: String?
    var peak: Double?
    var dolbyVisionProfile: Int64 = 0
    var dolbyVisionLevel: Int64 = 0

    /// The rate, by one of the names a TV has modes for, nil when it's none of
    /// them. What's measured decides: the claim only says which of two close
    /// ones it is, such as 59.94 and 60.
    var rate: Double? {
        guard let measuredRate, let seen = Self.named(measuredRate, within: 0.02) else { return nil }
        let claimed = claimedRate.flatMap { Self.named(isDoubled ? $0 * 2 : $0, within: 0.01) }
        if let claimed, abs(claimed - seen) / seen < 0.02 { return claimed }
        return seen
    }

    private static func named(_ rate: Double, within share: Double) -> Double? {
        guard rate.isFinite, rate > 0 else { return nil }
        let nearest = VividPlayerDisplayCriteria.nominalRates.min { abs($0 - rate) < abs($1 - rate) }
        return nearest.flatMap { abs($0 - rate) / $0 <= share ? $0 : nil }
    }

    var range: VividPlayerDisplayCriteria.DynamicRange {
        if dolbyVisionProfile > 0 { return .dolbyVision }
        return VividPlayerDisplayCriteria.baseRange(transfer: transfer, primaries: primaries, matrix: matrix,
                                                    signalPeak: peak ?? 0, compatibility: nil)
    }
}

/// The channel's picture and sound in a few short words, for the pills. Nil
/// until it's known.
struct LiveBroadcastFormat: Equatable {
    /// 4K, 1080p, 576i.
    var picture: String?
    /// 50 FPS.
    var rate: String?
    /// Stereo, 5.1, Atmos.
    var sound: String?
    /// HLG. Nil for SDR.
    var range: String?
    /// The picture has been up long enough that what's missing won't come.
    var isSettled = false

    /// In their one order. A later one waits for those before it, so none of
    /// them moves when another appears.
    var words: [String] {
        guard !isSettled else { return [picture, rate, sound, range].compactMap { $0 } }
        guard let picture else { return [] }
        guard let rate else { return [picture] }
        guard let sound else { return [picture, rate] }
        return [picture, rate, sound] + (range.map { [$0] } ?? [])
    }

    /// The picture's lines by its own size. A wide film with its black bars
    /// cut off is still 1080p, and 1440 by 1080 is as well.
    static func picture(width: Int, height: Int, isInterlaced: Bool) -> String? {
        guard width > 0, height > 0 else { return nil }
        let lines = max(height, Int((Double(width) * 9 / 16).rounded()))
        let known = [4320, 2160, 1440, 1080, 720, 576, 540, 480, 360, 240]
        let named = known.first { abs(Double($0 - lines)) <= Double($0) * 0.03 } ?? lines
        switch named {
        case 4320: return "8K"
        case 2160: return "4K"
        default: return "\(named)\(isInterlaced ? "i" : "p")"
        }
    }

    static func rate(_ reading: LiveBroadcastReading) -> String? {
        guard let rate = reading.rate ?? reading.measuredRate, rate.isFinite, rate >= 1, rate <= 121 else { return nil }
        return String(localized: "\(String(Int(rate.rounded()))) fps").uppercased()
    }

    /// `layout` is the engine's name for the speakers, such as `5.1(side)`, or
    /// a list of them when they have none. How many there are doesn't say where
    /// they stand: three can be 3.0 or 2.1. So without a name it's a count,
    /// but for the ones everybody means by theirs.
    static func sound(layout: String?, channels: Int, isAtmos: Bool) -> String? {
        if isAtmos { return "Atmos" }
        switch layout {
        case "mono": return String(localized: "Mono", comment: "Audio channel layout")
        case "stereo", "downmix": return String(localized: "Stereo", comment: "Audio channel layout")
        case "quad", "quad(side)": return "4.0"
        case let layout?:
            if let name = layout.range(of: #"^[0-9]+\.[0-9]"#, options: .regularExpression) { return String(layout[name]) }
        case nil: break
        }
        switch channels {
        case ..<1: return nil
        case 1: return String(localized: "Mono", comment: "Audio channel layout")
        case 2: return String(localized: "Stereo", comment: "Audio channel layout")
        case 6 where layout == nil: return "5.1"
        case 8 where layout == nil: return "7.1"
        default: return String(localized: "\(channels) ch")
        }
    }
}

/// A value that has to stay the same for a moment before it's believed. A
/// stream's first pictures, and those either side of a splice, measure wrong.
struct LiveBroadcastSteady<Value: Equatable> {
    private(set) var value: Value?
    private var next: Value?
    private var since: TimeInterval = 0

    /// Nil says nothing, and leaves the last one.
    mutating func take(_ new: Value?, at time: TimeInterval, for moment: TimeInterval) {
        guard let new, new != value else { return next = nil }
        if next != new {
            next = new
            since = time
        }
        guard time - since >= moment else { return }
        value = new
        next = nil
    }
}

/// When live TV asks the TV for another mode, and which.
///
/// Films ask as they open and whenever they change. A live channel's stream
/// can claim a rate it doesn't have, and changes format for adverts and back,
/// and every change of mode blacks the screen out for a second or two. So the
/// TV is asked once, for what has been measured, and again only when the
/// channel has kept to something else for longer than a break lasts.
struct LiveBroadcastDisplayPlan {
    struct Mode: Equatable {
        var rate: Double
        var range: VividPlayerDisplayCriteria.DynamicRange
    }

    /// Longer than any break. A break joined at its start is put right once,
    /// some minutes into the programme.
    static let holds: TimeInterval = 300
    /// The same twice over, and the pictures aren't the stream's first.
    static let settles: TimeInterval = 1
    /// An HDR channel whose rate can't be told is matched for its range.
    static let givesUp: TimeInterval = 6

    /// What the TV was asked for, nil while it's at rest.
    private(set) var asked: Mode?
    private var next: Mode?
    private var since: TimeInterval = 0
    /// Not before this, after the TV wouldn't be asked.
    private var asksAgain: TimeInterval = 0
    static let tryAgain: TimeInterval = 5
    /// What the TV was asked for by the channel before, whose mode it's still
    /// in. Nil once it's in this one's, or at rest.
    private var inherited: Mode?
    private var unmatchedSince: TimeInterval?

    init() {}

    /// For another channel, on a TV that stays in the mode it's in until the
    /// new one is known.
    init(after old: Self) { inherited = old.asked ?? old.inherited }

    /// Takes in what the channel is now, and answers with the mode to ask for,
    /// if any. `isOpen` once the picture fills the screen and stands still.
    /// Whoever asks says how it went with `answered`.
    mutating func consider(_ reading: LiveBroadcastReading, at time: TimeInterval, isOpen: Bool) -> Mode? {
        let rate = reading.rate
        guard reading.width > 0, reading.height > 0, rate != nil || reading.range != .sdr else {
            // Nothing worth asking for, and no reason to change what is.
            next = nil
            return leavesInherited(reading, at: time, isOpen: isOpen)
        }
        unmatchedSince = nil
        let mode = Mode(rate: rate ?? 60, range: reading.range)
        guard mode != asked else {
            next = nil
            return nil
        }
        if next != mode {
            next = mode
            since = time
        }
        let wait = asked != nil ? Self.holds : rate == nil ? Self.givesUp : Self.settles
        guard isOpen, time - since >= wait, time >= asksAgain else { return nil }
        return mode
    }

    /// A channel that can't be matched doesn't stay in a film's rate or an HDR
    /// range that another left behind. Not before there has been time to tell.
    private mutating func leavesInherited(_ reading: LiveBroadcastReading, at time: TimeInterval, isOpen: Bool) -> Mode? {
        guard let inherited, inherited.rate < 48 || inherited.range != .sdr, isOpen, reading.width > 0, reading.height > 0 else {
            unmatchedSince = nil
            return nil
        }
        let since = unmatchedSince ?? time
        unmatchedSince = since
        return time - since >= Self.givesUp && time >= asksAgain ? Mode(rate: 60, range: .sdr) : nil
    }

    /// The TV was asked for `mode`, or it wasn't: matching is off in its
    /// settings, or its window was gone for a moment. Then it's in no mode of
    /// the channel's, and is tried again a little later.
    mutating func answered(_ mode: Mode, wasAsked: Bool, at time: TimeInterval) {
        if wasAsked {
            // Leaving another channel's mode is rest, and not this one's own.
            asked = next == mode ? mode : nil
            next = nil
            inherited = nil
        } else {
            asked = nil
            asksAgain = time + Self.tryAgain
        }
    }

    /// The TV has gone back to the rate the page runs at.
    mutating func rested() {
        asksAgain = 0
        inherited = nil
        guard let asked else { return }
        self.asked = nil
        // Still what the channel is, as far as anyone knows.
        next = next ?? asked
    }
}
