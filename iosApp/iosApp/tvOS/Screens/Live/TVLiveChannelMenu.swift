#if os(tvOS)
import SwiftUI

/// What pressing and holding a channel shows: Start Over, Back to Live once
/// behind, then the channel's own settings. Its rows are ordinary buttons in
/// a focus scope of their own, and the guide is disabled while it is open.
struct TVLiveChannelMenu: View {
    let model: TVLiveModel
    let menu: TVLiveModel.Menu
    var focus: FocusState<TVLivePage.Target?>.Binding

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasArrived = false

    private struct Row: Identifiable {
        let action: TVLiveModel.MenuAction
        let title: String
        let symbol: String
        var id: TVLiveModel.MenuAction { action }
    }

    /// The rows in their three groups.
    private var groups: [[Row]] {
        let channel = menu.channel
        var play = [Row(action: .startOver, title: String(localized: "Start Over"), symbol: "arrow.counterclockwise")]
        if menu.canGoBackToLive {
            play.append(Row(action: .backToLive,
                            title: String(localized: "Back to Live", comment: "Rejoins a Live channel where its timetable is now"),
                            symbol: AppTab.live.icon))
        }
        var manage = [Row(action: .edit, title: String(localized: "Edit Channel"), symbol: "ellipsis")]
        // A series in order has no shuffle to do again.
        if !(channel.source.kind == .series && channel.options.playsInOrder) {
            manage.append(Row(action: .shuffleAgain,
                              title: String(localized: "Shuffle Again", comment: "Puts a Live channel's titles in a new order"),
                              symbol: "shuffle"))
        }
        if menu.canMoveUp { manage.append(Row(action: .moveUp, title: String(localized: "Move Up"), symbol: "chevron.up")) }
        if menu.canMoveDown { manage.append(Row(action: .moveDown, title: String(localized: "Move Down"), symbol: "chevron.down")) }
        return [play, manage, [Row(action: .remove, title: String(localized: "Remove"), symbol: "trash")]]
    }

    static let width: CGFloat = 440
    private static let rowHeight: CGFloat = 68
    private static let padding: CGFloat = 12
    private static let dividerHeight: CGFloat = 17

    /// The menu's height for these rows, so it can be kept on screen.
    static func height(rows: Int, groups: Int) -> CGFloat {
        padding * 2 + CGFloat(rows) * rowHeight + CGFloat(max(0, groups - 1)) * dividerHeight
    }

    var height: CGFloat {
        let groups = groups
        return Self.height(rows: groups.reduce(0) { $0 + $1.count }, groups: groups.count)
    }

    var body: some View {
        let groups = groups
        VStack(spacing: 0) {
            ForEach(groups.indices, id: \.self) { index in
                if index > 0 {
                    Rectangle()
                        .fill(Color.white.opacity(0.12))
                        .frame(height: 1)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 8)
                }
                ForEach(groups[index]) { row in
                    Button { model.perform(row.action, on: menu.channel) } label: {
                        HStack {
                            Text(verbatim: row.title)
                            Spacer(minLength: 12)
                            Symbol(name: row.symbol)
                        }
                    }
                    .buttonStyle(RowStyle())
                    .focused(focus, equals: .menu(row.action))
                }
            }
        }
        .padding(Self.padding)
        .frame(width: Self.width)
        .background {
            // Frosted, so the guide's words don't show through the tint.
            RoundedRectangle(cornerRadius: 30, style: .continuous)
                .fill(.ultraThinMaterial)
                .shadow(color: .black.opacity(0.6), radius: 40, y: 30)
            RoundedRectangle(cornerRadius: 30, style: .continuous)
                .fill(Color(red: 38 / 255, green: 38 / 255, blue: 41 / 255).opacity(0.94))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 30, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        }
        .focusSection()
        // Left closes it too, as Back does.
        .onMoveCommand { direction in
            if direction == .left { model.closeMenu() }
        }
        .onExitCommand { model.closeMenu() }
        .opacity(hasArrived ? 1 : 0)
        .offset(x: hasArrived ? 0 : -14)
        .onAppear {
            withAnimation(reduceMotion ? nil : .timingCurve(0.22, 0.8, 0.24, 1, duration: 0.24)) { hasArrived = true }
        }
        .accessibilityAddTraits(.isModal)
    }

    /// A row's symbol is a shade quieter than its words until focused.
    private struct Symbol: View {
        let name: String
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            Image(systemName: name)
                .font(.system(size: 26, weight: .medium))
                .opacity(isFocused ? 1 : 0.72)
                .accessibilityHidden(true)
        }
    }

    private struct RowStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            Label(label: configuration.label)
        }

        private struct Label<Content: View>: View {
            let label: Content
            @Environment(\.isFocused) private var isFocused

            var body: some View {
                label
                    .font(.system(size: 28, weight: .medium))
                    .symbolRenderingMode(.monochrome)
                    .foregroundStyle(isFocused ? Color.black : Color.vividTextPrimary)
                    .lineLimit(1)
                    .padding(.horizontal, 24)
                    .frame(height: TVLiveChannelMenu.rowHeight)
                    .frame(maxWidth: .infinity)
                    .background {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(Color(white: 236 / 255).opacity(isFocused ? 1 : 0))
                    }
            }
        }
    }
}
#endif
