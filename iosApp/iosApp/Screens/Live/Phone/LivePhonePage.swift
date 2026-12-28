#if os(iOS)
import SwiftUI

/// Live on iPhone and the closed iPhone Duo: the preview, what's playing, and
/// a guide whose clock turns for every channel at once.
struct LivePhonePage: View {
    @State private var store = LiveStore.shared
    @State private var playback = LivePlayback.shared
    @State private var guide = LivePhoneGuideModel()
    @State private var flight = LiveLineUpFlight()
    @State private var sheet: LiveSheet?
    /// The later title whose sheet was opened last. Playing it from there
    /// brings the clock back to now.
    @State private var openedProgramme: LiveProgramme.ID?
    @Environment(AppRouter.self) private var router: AppRouter?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.duoSideStrip) private var duoSideStrip
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Nothing plays, so there's nothing for the words under the preview to
    /// say and the guide takes their place.
    private var isIdle: Bool { playback.programme == nil && !store.channels.isEmpty }

    var body: some View {
        GeometryReader { proxy in
            let insets = proxy.safeAreaInsets
            let size = CGSize(
                width: proxy.size.width + insets.leading + insets.trailing,
                height: proxy.size.height + insets.top + insets.bottom
            )
            let layout = LivePhoneLayout(size: size, insets: insets, strip: duoSideStrip, typeSize: typeSize, layoutDirection: layoutDirection)
            page(layout, size: size, insets: insets)
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .ignoresSafeArea()
        }
        .background(Color.black.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .liveSheets($sheet, flight: flight) { guide.arrive($0) }
        .onAppear {
            let guide = guide
            flight.target = { [weak guide] in guide?.titleRect($0) }
            store.pageAppeared()
        }
        .onChange(of: sheet?.id) { _, id in
            if id != nil { router?.tabSheetDidPresent() }
        }
        .onChange(of: playback.programme?.id) { _, id in
            if let id, id == openedProgramme { guide.goHome() }
            openedProgramme = nil
        }
    }

    private func page(_ layout: LivePhoneLayout, size: CGSize, insets: EdgeInsets) -> some View {
        let rise = isIdle ? layout.idleRise : 0
        let hidesInfo = isIdle && !layout.isShort
        return ZStack(alignment: .topLeading) {
            LivePhoneInfo(isShort: layout.isShort, guide: guide)
                .frame(width: layout.info.width, height: layout.info.height, alignment: .topLeading)
                .padding(.leading, layout.info.minX)
                .padding(.top, layout.info.minY)
                .opacity(hidesInfo ? 0 : 1)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: hidesInfo)
                .accessibilityHidden(hidesInfo)
                .accessibilitySortPriority(2)

            // The guide is drawn tall enough for its higher place, so moving
            // never lays it out again.
            LivePhoneGuide(
                model: guide, metrics: layout.metrics,
                bottomRoom: LivePhoneGuideMetrics.bottomRoom + layout.idleRise - rise,
                restingTop: layout.guideTop - rise, perform: perform
            )
            .frame(width: size.width, height: size.height - layout.guideTop + layout.idleRise)
            .offset(y: layout.guideTop - rise)
            .animation(reduceMotion ? nil : LivePhoneMotion.animation, value: rise)
            .accessibilitySortPriority(1)

            preview(layout)
                .padding(.leading, layout.preview.minX)
                .padding(.top, layout.preview.minY)
                .accessibilitySortPriority(3)

            nowPill
                .frame(width: size.width, height: size.height, alignment: .bottomLeading)
        }
    }

    // MARK: The preview

    private func preview(_ layout: LivePhoneLayout) -> some View {
        Color.clear
            .frame(width: layout.preview.width, height: layout.preview.height)
            .livePreviewSlot(cornerRadius: layout.isShort ? 12 : 0) {
                LivePhonePreviewControls(isShort: layout.isShort)
            }
            .contentShape(Rectangle())
            .onTapGesture { playback.expand() }
    }

    // MARK: Back to now

    private var nowPill: some View {
        ZStack {
            if guide.isTurned {
                Button { guide.goHome() } label: {
                    Text("Now", comment: "Brings the Live guide's clock back to the time it is")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.vividTextPrimary)
                        .padding(.horizontal, 22)
                        .frame(height: 48)
                        .vividGlass(in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(LivePhonePressStyle())
                .padding(.leading, 20)
                // Level with the tab bar in the other corner.
                .padding(.bottom, PhoneDuo.ControlCorner.centreFromEdge - 24)
                .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: 16)))
            }
        }
        .animation(reduceMotion ? nil : .timingCurve(0.22, 0.8, 0.24, 1, duration: 0.3), value: guide.isTurned)
    }

    // MARK: Acting

    private func perform(_ action: LivePhoneGuideAction) {
        switch action {
        case .press(let channel):
            playback.press(channel: channel.id)
        case .programme(let programme):
            openedProgramme = programme.id
            sheet = .programme(programme)
        case .menu(let channel):
            sheet = .channelMenu(channel)
        case .add:
            sheet = .add
        case .retry(let channel):
            store.retry(channel.id)
        }
    }
}

/// What stands over the preview: Full Screen while something plays, and its
/// outline while it's empty. The player draws it above the picture, outside
/// this page, so it reads what's playing itself.
private struct LivePhonePreviewControls: View {
    let isShort: Bool
    @State private var playback = LivePlayback.shared

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if playback.programme != nil {
                LivePhoneRoundButton(symbol: "arrow.down.left.and.arrow.up.right", isOverVideo: true) { playback.expand() }
                    .accessibilityLabel("Full Screen")
                    .padding(isShort ? 6 : 12)
            } else {
                outline
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
    }

    @ViewBuilder
    private var outline: some View {
        if isShort {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(.white.opacity(0.14), lineWidth: 1)
                .allowsHitTesting(false)
        } else {
            // A black band between two hairlines.
            VStack(spacing: 0) {
                Color.white.opacity(0.09).frame(height: 1)
                Spacer(minLength: 0)
                Color.white.opacity(0.09).frame(height: 1)
            }
            .allowsHitTesting(false)
        }
    }
}
#endif
