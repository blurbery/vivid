#if os(iOS)
import SwiftUI

/// Live on iPhone and the closed iPhone Duo, for Vivid's own channels, a
/// playlist and Favourites alike: the preview, a bar of times, and rows that
/// say what's on and what's next (`LiveTouchPhoneGuideView`).
///
/// A row says what its channel is playing, so nothing stands under the
/// preview but the page with no channels yet, and Edit Order. Where the
/// preview stands beside its words, on a short screen, they stay.
struct LiveTouchPhonePage: View {
    let desk: LiveDesk
    let section: LiveSection
    @Binding var isEditingOrder: Bool
    let place: LiveTouchGuidePlace

    @State private var store = LiveStore.shared
    @State private var playback = LivePlayback.shared
    @State private var guide = LiveTouchPhoneGuideModel()
    /// The later title whose sheet was opened last. Playing it from there
    /// brings the guide back to now.
    @State private var openedProgramme: LiveProgramme.ID?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.duoSideStrip) private var duoSideStrip
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let insets = proxy.safeAreaInsets
            let size = CGSize(
                width: proxy.size.width + insets.leading + insets.trailing,
                height: proxy.size.height + insets.top + insets.bottom
            )
            let layout = LiveTouchPhoneLayout.page(size: size, insets: insets, typeSize: typeSize, layoutDirection: layoutDirection,
                                                   isEditingOrder: isEditingOrder)
            page(layout, size: size, insets: insets)
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .ignoresSafeArea()
        }
        .background(Color.black.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            let guide = guide
            desk.flight.target = { [weak guide] in guide?.titleRect($0) }
            desk.reveal = { [weak guide] in guide?.arrive($0) }
        }
        .onChange(of: playback.programme?.id) { _, id in
            if let id, id == openedProgramme { guide.choose(nil) }
            openedProgramme = nil
        }
    }

    private func page(_ layout: LiveTouchPhoneLayout, size: CGSize, insets: EdgeInsets) -> some View {
        let showsWords = LiveTouchPhoneLayout.showsWords(in: section, isEditingOrder: isEditingOrder, hasChannels: !store.channels.isEmpty)
        let rise = showsWords ? 0 : layout.idleRise
        return ZStack(alignment: .topLeading) {
            info
                .frame(width: layout.info.width, height: layout.info.height, alignment: .topLeading)
                .padding(.leading, layout.info.minX)
                .padding(.top, layout.info.minY)
                .opacity(showsWords ? 1 : 0)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: showsWords)
                .accessibilityHidden(!showsWords)
                .accessibilitySortPriority(2)

            // The guide is drawn tall enough for its higher place, so moving
            // never lays it out again.
            guide(layout, rise: rise)
                .frame(width: size.width, height: size.height - layout.guideTop + layout.idleRise)
                .offset(y: layout.guideTop - rise)
                .animation(reduceMotion ? nil : LivePhoneMotion.animation, value: rise)
                .accessibilitySortPriority(1)

            if section != .library {
                LiveTouchSectionMessage(section: section)
                    .padding(.leading, insets.leading + LivePhoneGuideMetrics.textInset)
                    .padding(.trailing, 16)
                    .offset(y: layout.guideTop - rise + layout.metrics.headerHeight + 12)
                    .animation(reduceMotion ? nil : LivePhoneMotion.animation, value: rise)
                LiveTouchEverythingHidden(section: section, room: 90)
                    .padding(.leading, insets.leading + 16)
                    .padding(.trailing, insets.trailing + 16)
                    .frame(width: size.width)
                    .offset(y: layout.guideTop - rise + layout.metrics.headerHeight)
                    .animation(reduceMotion ? nil : LivePhoneMotion.animation, value: rise)
            }

            Color.clear
                .frame(width: layout.preview.width, height: layout.preview.height)
                .livePreviewSlot(cornerRadius: 0) {
                    LiveTouchPhonePreviewControls(slot: layout.preview, pageWidth: size.width, direction: layoutDirection)
                }
                .contentShape(Rectangle())
                .onTapGesture { playback.expand() }
                .padding(.leading, layout.preview.minX)
                .padding(.top, layout.preview.minY)
                .accessibilitySortPriority(3)

            if guide.showsBar, !isEditingOrder {
                LiveTouchTimeBar(model: guide)
                    .padding(.leading, insets.leading + LiveTouchPhoneMetrics.barInset)
                    .padding(.trailing, LiveTouchPhoneMetrics.barInset)
                    .frame(width: size.width)
                    .offset(y: layout.guideTop - rise + LiveTouchPhoneMetrics.barTop)
                    .animation(reduceMotion ? nil : LivePhoneMotion.animation, value: rise)
                    .transition(.opacity)
                    .accessibilitySortPriority(1.5)
            }

            if isEditingOrder {
                // At the end of the guide's header.
                LiveTouchDoneButton { isEditingOrder = false }
                    .frame(width: size.width - insets.trailing - 16, height: layout.metrics.headerHeight, alignment: .trailing)
                    .offset(y: layout.guideTop - rise)
                    .animation(reduceMotion ? nil : LivePhoneMotion.animation, value: rise)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: isEditingOrder)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: guide.showsBar)
    }

    // MARK: The words

    /// A row says what its channel is playing, so nothing stands under the
    /// preview but Edit Order's words, and what Live is before there's a
    /// channel.
    @ViewBuilder
    private var info: some View {
        if isEditingOrder {
            LiveTouchPhoneInfo(who: LiveTouchSidebarStage.shared.model.title(of: .favourites),
                               title: LiveTouchChannels.editOrderTitle, when: LiveTouchText.dragToMove)
        } else if section == .library {
            LivePhoneInfo()
        }
    }

    // MARK: The guide

    private func guide(_ layout: LiveTouchPhoneLayout, rise: CGFloat) -> some View {
        LiveTouchPhoneGuide(
            model: guide, place: place, section: section,
            metrics: LiveTouchPhoneMetrics(page: layout.metrics, trailingStrip: duoSideStrip?.edge == .trailing ? duoSideStrip?.width ?? 0 : 0),
            bottomRoom: LivePhoneGuideMetrics.bottomRoom + layout.idleRise - rise, isEditingOrder: isEditingOrder,
            onRequest: { request in
                switch request {
                case .programme(let programme): desk.sheet = .programme(programme)
                case .editOrder: isEditingOrder = true
                }
            },
            onOwn: { request in
                switch request {
                case .programme(let programme):
                    openedProgramme = programme.id
                    desk.sheet = .programme(programme)
                case .edit(let channel):
                    desk.sheet = .edit(channel)
                case .add:
                    desk.sheet = .add
                }
            }
        )
    }
}

/// Where the page puts things, in the whole window's coordinates: the
/// preview from edge to edge at the top, 16:9, then the words, then the
/// guide. The same on every iPhone and on the closed iPhone Duo, where the
/// preview runs under the side strip's status icons, which the system keeps
/// readable over a picture.
struct LiveTouchPhoneLayout: Equatable {
    let preview: CGRect
    let info: CGRect
    let guideTop: CGFloat
    /// How far the guide moves up into the words' place when there are none.
    let idleRise: CGFloat
    let metrics: LivePhoneGuideMetrics

    static let previewShare: CGFloat = 9 / 16

    static func page(size: CGSize, insets: EdgeInsets, typeSize: DynamicTypeSize, layoutDirection: LayoutDirection,
                     isEditingOrder: Bool) -> LiveTouchPhoneLayout {
        LiveTouchPhoneLayout(size: size, insets: insets, typeSize: typeSize, layoutDirection: layoutDirection,
                             wordsHeight: isEditingOrder ? LiveTouchPhoneInfo.height(typeSize) : LivePhoneInfo.height(typeSize))
    }

    /// Whether anything stands under the preview: the page with no channels
    /// yet says what Live is, and Edit Order what to do.
    static func showsWords(in section: LiveSection, isEditingOrder: Bool, hasChannels: Bool) -> Bool {
        isEditingOrder || (section == .library && !hasChannels)
    }

    init(size: CGSize, insets: EdgeInsets, typeSize: DynamicTypeSize, layoutDirection: LayoutDirection, wordsHeight: CGFloat) {
        preview = CGRect(x: 0, y: insets.top, width: size.width, height: (size.width * Self.previewShare).rounded())
        let width = size.width - insets.leading - insets.trailing
        info = CGRect(x: insets.leading + 16, y: preview.maxY, width: width - 32, height: wordsHeight)
        guideTop = info.maxY
        idleRise = info.height - 12
        metrics = LivePhoneGuideMetrics(
            width: size.width, leading: insets.leading, timeStart: insets.leading + 190, isShort: false,
            typeSize: typeSize, isRightToLeft: layoutDirection == .rightToLeft
        )
    }
}

/// Edit Order's words under the preview, to the sizes the page's words
/// have always had: whose order it is, the title, and what to do.
struct LiveTouchPhoneInfo: View {
    let who: String
    let title: String
    let when: String
    @Environment(\.dynamicTypeSize) private var typeSize

    /// What its three lines take under the preview, with room under them.
    static func height(_ typeSize: DynamicTypeSize) -> CGFloat {
        14 + LivePhoneInfo.line(LivePhoneInfo.who, 18, typeSize) + LivePhoneInfo.line(LivePhoneInfo.title, 27, typeSize)
            + LivePhoneInfo.line(LivePhoneInfo.when, 20, typeSize) + 12
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: who)
                .vividFont(LivePhoneInfo.who)
                .foregroundStyle(Color.vividSecondaryText)
                .lineLimit(1)
                .frame(height: LivePhoneInfo.line(LivePhoneInfo.who, 18, typeSize))
            Text(verbatim: title)
                .vividFont(LivePhoneInfo.title)
                .foregroundStyle(Color.vividTextPrimary)
                .lineLimit(1)
                .frame(minHeight: LivePhoneInfo.line(LivePhoneInfo.title, 27, typeSize))
            Text(verbatim: when)
                .vividFont(LivePhoneInfo.when)
                .foregroundStyle(Color.vividSecondaryText)
                .lineLimit(1)
                .frame(height: LivePhoneInfo.line(LivePhoneInfo.when, 20, typeSize))
        }
        .accessibilityElement(children: .combine)
        .padding(.top, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Where the buttons stand on the preview, for a playlist's channel and one
/// of Vivid's own alike.
enum LiveTouchPreviewCorner {
    /// Every round button on the preview.
    static let buttonSide: CGFloat = 44
    static let inset: CGFloat = 12

    /// From the picture's trailing side to Full Screen. On the closed iPhone
    /// Duo the picture runs under the strip with the clock and the tabs, and
    /// the button stands on their line.
    static func trailingInset(_ inset: CGFloat, slot: CGRect, pageWidth: CGFloat, isWide: Bool, strip: PhoneDuo.SideStrip?,
                              direction: LayoutDirection) -> CGFloat {
        guard !isWide, strip?.edge == .trailing else { return inset }
        let beside = direction == .rightToLeft ? slot.minX : pageWidth - slot.maxX
        return max(inset, PhoneDuo.ControlCorner.centreFromEdge - buttonSide / 2 - beside)
    }
}

/// What stands over the preview for one of Vivid's own channels: Full
/// Screen at one bottom corner, where a playlist's channel has it, and at
/// the other Start Over and AirPlay, or Back to Live once the viewer has left
/// the timetable, as iPad has them. While it's empty, the preview's outline.
/// The player draws this above the picture, outside the page, so it reads
/// what's playing itself.
private struct LiveTouchPhonePreviewControls: View {
    let slot: CGRect
    let pageWidth: CGFloat
    /// The page's own direction.
    let direction: LayoutDirection
    @State private var playback = LivePlayback.shared
    @Environment(\.duoSideStrip) private var duoSideStrip
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let inset = LiveTouchPreviewCorner.inset
        let trailing = LiveTouchPreviewCorner.trailingInset(inset, slot: slot, pageWidth: pageWidth, isWide: false, strip: duoSideStrip, direction: direction)
        ZStack {
            if let channelID = playback.channelID, playback.programme != nil {
                Group {
                    if playback.isWithTimetable {
                        HStack(spacing: 8) {
                            LivePhoneRoundButton(symbol: "arrow.counterclockwise", isOverVideo: true) { playback.startOver(channel: channelID) }
                                .accessibilityLabel("Start Over")
                            AirPlayRoutePicker(onPresentingRoutes: { _ in }, onEscape: { false })
                                .frame(width: LiveTouchPreviewCorner.buttonSide, height: LiveTouchPreviewCorner.buttonSide)
                                .vividPlayerGlass(in: Circle())
                        }
                    } else {
                        Button { playback.backToLive(channel: channelID) } label: {
                            Text("Back to Live", comment: "Button that rejoins a Live channel where its timetable is")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Color.vividTextPrimary)
                                .lineLimit(1)
                                .padding(.horizontal, 18)
                                .frame(height: LiveTouchPreviewCorner.buttonSide)
                                .vividPlayerGlass(in: Capsule())
                                .contentShape(Capsule())
                        }
                        .buttonStyle(LivePhonePressStyle())
                    }
                }
                .padding(inset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                LivePhoneRoundButton(symbol: "arrow.down.left.and.arrow.up.right", isOverVideo: true) { playback.expand() }
                    .accessibilityLabel("Full Screen")
                    .padding([.top, .leading, .bottom], inset)
                    .padding(.trailing, trailing)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: playback.isWithTimetable)
    }
}
#endif
