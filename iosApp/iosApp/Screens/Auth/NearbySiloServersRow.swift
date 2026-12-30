import SwiftUI

/// The Silo servers found on the home network, as a row of the address page's
/// chips. It stands where the line under the title was, so nothing else on
/// the page moves when a server is found, and Apple TV's focus stays put.
struct NearbySiloServersRow<Focus: Hashable>: View {
    let servers: [NearbySiloServer]
    let focus: FocusState<Focus?>.Binding
    let target: (NearbySiloServer) -> Focus
    let choose: (NearbySiloServer) -> Void

    var body: some View {
        if !servers.isEmpty {
            // Always one scroll view, so a chip keeps focus when more servers
            // make the row too long.
            ScrollView(.horizontal) { chips }
                .defaultScrollAnchor(.center, for: .alignment)
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .scrollClipDisabled()
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var chips: some View {
        HStack(spacing: 8) {
            ForEach(servers) { server in
                Button { choose(server) } label: { chip(server) }
                #if os(tvOS)
                    .buttonStyle(.vividFlat)
                #else
                    .buttonStyle(.plain)
                #endif
                    .focused(focus, equals: target(server))
            }
        }
    }

    @ViewBuilder
    private func chip(_ server: NearbySiloServer) -> some View {
        let label = Text(verbatim: server.label)
        #if os(tvOS)
        FirstRunChip(label, isFocused: focus.wrappedValue == target(server))
        #else
        // As tall to a finger as the protocol chips.
        FirstRunChip(label)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        #endif
    }
}

extension NearbySiloServer {
    /// "Living Room · 192.168.1.20:8090": names aren't unique, and the
    /// address says where choosing it goes.
    var label: String { name + " · " + (address.components(separatedBy: "://").last ?? address) }
}
