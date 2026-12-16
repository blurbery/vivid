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
    static let title = LocalizedStringResource("Show Another Card", comment: "The hidden action behind a widget's left and right sides")
    static let isDiscoverable = false

    @Parameter(title: LocalizedStringResource("Widget", comment: "A parameter of the hidden widget paging action: which widget"))
    var kind: String

    @Parameter(title: LocalizedStringResource("Card", comment: "A parameter of the hidden widget paging action: the card to show"))
    var cardID: String

    /// The card that led the list when the side was tapped.
    @Parameter(title: LocalizedStringResource("First Card", comment: "A parameter of the hidden widget paging action: the card that led the list"))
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
