import SwiftUI

#if os(iOS)
enum PageRefreshState {
    case idle, armed, refreshing
}

/// Only a deliberate drag can arm a refresh. Pulling back before release
/// cancels it. VoiceOver can start the same request without dragging.
struct PagePullToRefresh: ViewModifier {
    @Binding var state: PageRefreshState
    @State private var phase: ScrollPhase = .idle

    func body(content: Content) -> some View {
        content
            .scrollBounceBehavior(.always, axes: .vertical)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                -(geometry.contentOffset.y + geometry.contentInsets.top) >= 90
            } action: { _, pastThreshold in
                guard phase == .interacting, state != .refreshing else { return }
                state = pastThreshold ? .armed : .idle
            }
            .onScrollPhaseChange { oldPhase, newPhase in
                phase = newPhase
                guard state == .armed, oldPhase == .interacting else { return }
                state = newPhase == .tracking ? .idle : .refreshing
            }
            .sensoryFeedback(.selection, trigger: state) { _, next in next == .armed }
            .sensoryFeedback(.impact(weight: .medium), trigger: state) { _, next in next == .refreshing }
            .accessibilityAction(named: Text("Refresh")) {
                guard state == .idle else { return }
                state = .refreshing
            }
            .onDisappear {
                if state == .armed { state = .idle }
            }
    }
}

/// Keep the request and the minimum display time alive when Home replaces
/// its scroll view with an empty or error state.
struct PageRefreshTask: ViewModifier {
    @Binding var state: PageRefreshState
    let onRequest: @MainActor () async -> Void

    func body(content: Content) -> some View {
        content
            .task(id: state) { [state] in
                guard state == .refreshing, !Task.isCancelled else { return }
                let start = ContinuousClock.now
                await onRequest()
                try? await Task.sleep(until: start + .milliseconds(1500), clock: .continuous)
                guard !Task.isCancelled else { return }
                self.state = .idle
            }
            .onDisappear { state = .idle }
    }
}

/// Home and Calendar centre the pill independently of the Duo's status strip.
struct RefreshStatusPill: View {
    let state: PageRefreshState

    var body: some View {
        VividLoadingDots(compact: true, dotDiameter: 6)
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.7), radius: 1, x: 0, y: 1)
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .vividGlass(in: Capsule(), tint: Color.black.opacity(0.35))
            .environment(\.colorScheme, .dark)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(state == .armed ? Text("Refresh") : Text("Refreshing"))
            .frame(maxWidth: .infinity)
            .ignoresSafeArea(.container, edges: .horizontal)
            .padding(.top, 64)
            .allowsHitTesting(false)
            .transition(.move(edge: .top).combined(with: .opacity))
            .zIndex(2)
    }
}
#endif

/// Shown over cached content while the server can't be reached.
struct ServerUnreachablePill: View {
    init() {}

    var body: some View {
        let isOnline = ConnectionMonitor.shared.isDeviceOnline
        HStack(spacing: 10) {
            Image(systemName: isOnline ? "exclamationmark.arrow.trianglehead.2.clockwise.rotate.90" : "wifi.slash")
                .vividFont(size: 12, weight: .semibold)
                .foregroundStyle(Color.vividOnSurface)
            visibleText(isOnline: isOnline)
                #if os(tvOS)
                .font(.vividCaption.weight(.semibold))
                #else
                .vividFont(VividTextStyle(size: 12, weight: .semibold))
                #endif
                .foregroundStyle(Color.vividOnSurface)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background { background }
        .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 0.8))
        .shadow(color: .black.opacity(0.28), radius: 14, x: 0, y: 8)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(spokenText(isOnline: isOnline))
    }

    private func visibleText(isOnline: Bool) -> Text {
        isOnline
            ? Text("Can't reach server \u{2014} showing cached content")
            : Text("You're offline \u{2014} showing cached content")
    }

    // Offline, the pill speaks what it shows.
    private func spokenText(isOnline: Bool) -> Text {
        isOnline ? Text("Can't reach the server. Showing cached content.") : visibleText(isOnline: false)
    }

    @ViewBuilder
    private var background: some View {
        #if os(tvOS)
        Capsule().fill(.ultraThinMaterial)
        #else
        Capsule().fill(Color(white: 0.10))
        #endif
    }
}
