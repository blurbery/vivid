import Foundation

/// The sport an event is, as far as its name says. Nothing says when an event
/// ends, so this is what its length is guessed by.
enum LiveEventSport: Equatable, Sendable {
    case football
    case basketball
    case iceHockey
    case other

    @MainActor init(of name: String) {
        // Cricket has a Premier League too, and so do the darts.
        if name.firstMatch(of: Self.cricketOrDartsNames) != nil {
            self = .other
        } else if name.firstMatch(of: Self.basketballNames) != nil {
            self = .basketball
        } else if name.firstMatch(of: Self.iceHockeyNames) != nil {
            self = .iceHockey
        } else {
            // Last, as other sports have a Champions League and clubs called
            // FC.
            self = name.firstMatch(of: Self.footballNames) == nil ? .other : .football
        }
    }

    /// How long one is taken to run, with its breaks.
    var length: TimeInterval {
        switch self {
        case .football: 2.25 * 3600
        case .basketball, .iceHockey: 3 * 3600
        case .other: 4 * 3600
        }
    }

    // A league's name can have its channel's number straight after it.
    @MainActor private static let footballNames =
        #/(?i)soccer|\b(?:f\.?c\.?|epl|efl|fa cup|uefa|fifa|premier league|premiership|la ?liga|bundesliga|serie a|ligue 1|eredivisie|mls|nwsl|spfl|a-league|champions league|europa league|conference league|scottish cup|carabao cup)\d*\b/#
    @MainActor private static let cricketOrDartsNames = #/(?i)cricket|\b(?:t20|ipl|darts)\b/#
    @MainActor private static let basketballNames = #/(?i)basketball|\b(?:w?nba|ncaa[bw])\d*\b/#
    @MainActor private static let iceHockeyNames = #/(?i)hockey|\b(?:nhl|ahl|echl|khl|pwhl)\d*\b/#
}
