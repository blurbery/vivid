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
                .offset(x: layout.info.minX, y: layout.info.minY)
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
                .offset(x: layout.preview.minX, y: layout.preview.minY)
                .accessibilitySortPriority(3)

            nowPill
                .frame(width: size.width, height: size.height, alignment: .bottomLeading)
        }
    }

    // MARK: The preview

    private func preview(_ layout: LivePhoneLayout) -> some View {
        let radius: CGFloat = layout.isShort ? 12 : 0
        let isPlaying = playback.programme != nil
        return Color.clear
            .frame(width: layout.preview.width, height: layout.preview.height)
            .livePreviewSlot(cornerRadius: radius)
            .overlay {
                if layout.isShort {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(.white.opacity(0.14), lineWidth: 1)
                        .allowsHitTesting(false)
                } else if !isPlaying {
                    // Empty, it's a black band between two hairlines.
                    VStack {
                        Color.white.opacity(0.09).frame(height: 1)
                        Spacer()
                        Color.white.opacity(0.09).frame(height: 1)
                    }
                    .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { playback.expand() }
            .overlay(alignment: .bottomTrailing) {
                if isPlaying {
                    LivePhoneRoundButton(symbol: "arrow.down.left.and.arrow.up.right", isOverVideo: true) { playback.expand() }
                        .accessibilityLabel("Full Screen")
                        .padding(layout.isShort ? 6 : 12)
                }
            }
    }

    // MARK: Back to now

    private var nowPill: some View {
        let isShown = guide.isTurned
        return Button { guide.goHome() } label: {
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
        .opacity(isShown ? 1 : 0)
        .offset(y: isShown || reduceMotion ? 0 : 16)
        .animation(reduceMotion ? nil : LivePhoneMotion.animation, value: isShown)
        .allowsHitTesting(isShown)
        .accessibilityHidden(!isShown)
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
#endif
