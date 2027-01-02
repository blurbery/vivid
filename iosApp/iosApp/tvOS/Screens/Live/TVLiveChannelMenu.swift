#if os(tvOS)
import SwiftUI

/// What pressing and holding a channel shows. The rows, their words and
/// their symbols are `LiveChannelMenu`'s, the same on every device; this is
/// only how Apple TV draws them. They are ordinary buttons, and the guide is
/// disabled while the menu is open.
struct TVLiveChannelMenu: View {
    let model: TVLiveModel
    let menu: TVLiveModel.Menu
    var focus: FocusState<TVLivePage.Target?>.Binding

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasArrived = false

    /// The rows, a section at a time, as every device's guide has them.
    private var groups: [[LiveChannelMenu.Action]] {
        LiveChannelMenu.sections(for: LiveStore.shared.channel(menu.channel.id) ?? menu.channel)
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
        return Self.height(rows: groups.reduce(0) { $0 + $1.count } + (showsFavourite ? 2 : 0), groups: groups.count + (showsFavourite ? 1 : 0))
    }

    /// While there's a playlist there are Favourites and groups, and one of
    /// Vivid's own channels can be in them: a section of its own after Edit Channel's. With
    /// no playlist the menu is exactly as it was.
    private var showsFavourite: Bool { TVLivePlaylists.isOffered }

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
                ForEach(groups[index]) { action in
                    Button { model.perform(action, on: menu.channel) } label: {
                        HStack {
                            Text(verbatim: action.title)
                            Spacer(minLength: 12)
                            Symbol(name: action.symbol)
                        }
                    }
                    .buttonStyle(RowStyle())
                    .focused(focus, equals: .menu(action))
                }
                if groups[index].contains(.edit), showsFavourite {
                    Rectangle()
                        .fill(Color.white.opacity(0.12))
                        .frame(height: 1)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 8)
                    let mark = TVLivePlaylistMenu.mark(for: menu.channel.id)
                    Button { model.markFavourite(menu.channel) } label: {
                        HStack {
                            Text(verbatim: mark.title)
                            Spacer(minLength: 12)
                            Symbol(name: mark.symbol ?? "heart")
                        }
                    }
                    .buttonStyle(RowStyle())
                    .focused(focus, equals: .playlists(.menu(mark)))
                    Button { model.showGroups() } label: {
                        HStack {
                            Text(verbatim: LiveGroups.addTitle)
                            Spacer(minLength: 12)
                            Symbol(name: LiveGroups.addSymbol)
                        }
                    }
                    .buttonStyle(RowStyle())
                    .focused(focus, equals: .playlists(.menu(.addToGroup)))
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
                .fill(Color(red: 24 / 255, green: 24 / 255, blue: 26 / 255).opacity(0.94))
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
