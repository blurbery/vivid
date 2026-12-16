#if os(iOS)
import AppIntents
import WidgetKit

/// Pages a Home Screen widget to another card: the action behind the left
/// and right sides of Continue Watching and Upcoming. The button already
/// knows which card comes next, so this only saves its ID. WidgetKit then
/// reloads every widget of that kind, in both sizes, which draw that card;
/// asking for a reload here as well only doubles the work. It runs in the
/// extension and never opens Vivid.
struct HomeWidgetPageIntent: AppIntent {
    static let title: LocalizedStringResource = "Show Another Card"
    static let isDiscoverable = false

    @Parameter(title: "Widget")
    var kind: String

    @Parameter(title: "Card")
    var cardID: String

    /// The card that led the list when the side was tapped.
    @Parameter(title: "First Card")
    var firstID: String

    init() {}

    init(kind: HomeWidgetKind, cardID: String, firstID: String) {
        self.kind = kind.rawValue
        self.cardID = cardID
        self.firstID = firstID
    }

    func perform() async throws -> some IntentResult {
        if let kind = HomeWidgetKind(rawValue: kind) {
            HomeWidgetStore.shared.saveSelection(.init(id: cardID, first: firstID), for: kind)
        }
        return .result()
    }
}
#endif
