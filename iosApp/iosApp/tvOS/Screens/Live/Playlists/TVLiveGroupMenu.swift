#if os(tvOS)
import SwiftUI

/// Add to Group's second step: the channel menu's own dark panel with the
/// viewer's groups, ticked where the channel already is, and New Group. There
/// can be more than fit, so they scroll.
struct TVLiveGroupMenu: View {
    typealias Action = TVLivePlaylistMenu.Action

    let actions: [[Action]]
    var focus: FocusState<TVLivePage.Target?>.Binding
    let perform: (Action) -> Void
    let close: () -> Void

    private static let header: CGFloat = 48
    private static let most: CGFloat = 860

    /// Each group and whether the channel is in it, then New Group.
    @MainActor
    static func actions(for channelID: String, in store: LivePlaylistStore) -> [[Action]] {
        let groups = store.channelGroups.map { Action.group($0, isIn: store.isInGroup($0.id, channelID)) }
        return groups.isEmpty ? [[.newGroup]] : [groups, [.newGroup]]
    }

    private static func rows(_ actions: [[Action]]) -> CGFloat {
        min(most, TVLiveChannelMenu.height(rows: actions.reduce(0) { $0 + $1.count }, groups: actions.count) - 24)
    }

    static func height(_ actions: [[Action]]) -> CGFloat { rows(actions) + header + 24 }

    var body: some View {
        VStack(spacing: 0) {
            Text(verbatim: LiveGroups.addTitle)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.6))
                .lineLimit(1)
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity, minHeight: Self.header, maxHeight: Self.header, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    ForEach(actions.indices, id: \.self) { index in
                        if index > 0 { TVLivePlaylistMenu.Line() }
                        ForEach(actions[index]) { action in
                            Button { perform(action) } label: {
                                HStack {
                                    Text(verbatim: action.title)
                                    Spacer(minLength: 12)
                                    if let symbol = action.symbol { TVLivePlaylistMenu.Symbol(name: symbol) }
                                }
                            }
                            .buttonStyle(TVLivePlaylistMenu.RowStyle())
                            .focused(focus, equals: .playlists(.menu(action)))
                            .accessibilityAddTraits(action.isTicked ? .isSelected : [])
                        }
                    }
                }
            }
            .scrollIndicators(.hidden)
            .frame(height: Self.rows(actions))
        }
        .modifier(TVLivePlaylistMenu.Panel { close() })
    }
}
#endif
