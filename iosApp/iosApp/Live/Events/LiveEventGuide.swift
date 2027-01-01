import Foundation

// An event beside the guide its channel has.
extension LiveEvent {
    /// The event as its channel's guide would have it. Nil for one that can't
    /// be placed.
    var listing: XtreamListing? {
        guard let title, let start, let ends else { return nil }
        return XtreamListing(start: Int(start.timeIntervalSince1970), end: Int(ends.timeIntervalSince1970), title: title, overview: overview)
    }

    /// What to show beside a guide with these titles for the next day, or nil
    /// when that's the guide. A name with a time that's placed, or that says
    /// there's no event, is believed over any guide. Another is where the
    /// guide has nothing, only says nothing is on, or has one title all day.
    func beside(_ titles: [String]) -> Self? {
        guard start == nil, title != nil || isBlank, let first = titles.first else { return self }
        // With no time in it there's no telling when it's on, and it's still
        // more than the guide says.
        if titles.allSatisfy(Self.saysNothing) { return self }
        guard title != nil, when != nil, titles.count > 2 else { return nil }
        return titles.allSatisfy { $0.compare(first, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame } ? self : nil
    }

    /// "No EVENT Today", "No Game Today", "Signing Off", and a guide that only
    /// counts down: "Live in 9 days: Reds @ Blues", "Next Event: Reds at Blues".
    static func saysNothing(_ title: String) -> Bool {
        title.wholeMatch(of: #/(?i)\W*(?:(?:no (?:live )?(?:scheduled )?(?:event|game|match|programme|program|broadcast)s?(?: (?:today|scheduled|available|now))?|sign(?:ing)? ?off|off ?air|check fixtures)\W*|(?:live in \d+ (?:day|hour|hr|minute|min)s?|next (?:live )?(?:event|game|match))\b.*)/#) != nil
    }

    /// The guide's own entry for this event: one that's on during it and has
    /// one of its teams or names.
    func entry(in listings: [XtreamListing]) -> XtreamListing? {
        guard let title, let start, let ends else { return nil }
        let from = Int(start.timeIntervalSince1970), to = Int(ends.timeIntervalSince1970), names = Self.names(in: title)
        return listings.first { $0.end > from && $0.start < to && !Self.saysNothing($0.title) && !names.isDisjoint(with: Self.names(in: $0.title)) }
    }

    /// The words that tell one event from another.
    private static func names(in title: String) -> Set<String> {
        Set(title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).split { !$0.isLetter }
            .map(String.init).filter { $0.count > 2 && !common.contains($0) })
    }

    private static let common: Set<String> = [
        "the", "and", "versus", "for", "from", "with", "live", "event", "game", "match", "race", "final", "finals", "round", "day", "part", "feed", "team",
        "league", "cup", "championship", "championships", "series", "tour", "open", "sport", "sports", "football", "soccer", "basketball", "hockey",
        "cricket", "baseball", "tennis", "golf", "boxing", "rugby", "racing", "wrestling", "premier", "national", "international", "world", "american",
        "champions", "europa", "conference", "uefa", "fifa", "liga", "laliga", "bundesliga", "serie", "ligue", "eredivisie", "playoff", "playoffs", "bowl", "big",
        "nba", "nfl", "nhl", "mlb", "mls", "epl", "efl", "ncaa", "ufc", "wwe", "city", "united", "town", "county", "athletic", "rovers",
        "high", "school", "college", "university", "state", "varsity", "junior", "boys", "girls", "men", "mens", "women", "womens", "new", "san", "los",
        "west", "east", "north", "south", "away", "home", "english", "broadcast"
    ]
}
