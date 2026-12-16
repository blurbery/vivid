import Foundation

/// Prism's interface text shared by iPhone, iPad and Apple TV.
enum PrismText {
    /// The chip over the player: "Prism · 3 watching".
    static func watchingLabel(_ count: Int) -> String {
        let people = max(1, count)
        return String(localized: "Prism · \(people) watching", comment: "Prism: the chip shown during a SharePlay session; the number is how many people are watching")
    }

    /// A version in the Version list: its name and running time.
    static func versionLabel(_ version: PrismVersion) -> String {
        // A running time a server got wrong (days long, say) shows no time.
        guard let seconds = version.durationSeconds, seconds > 0, seconds < 86_400 else { return version.name }
        let runtime = Duration.seconds(seconds.rounded())
            .formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
        return String(localized: "\(version.name) · \(runtime)", comment: "Prism: a version's name and running time, for example Extended · 2 hr 58 min")
    }
}
