#if os(iOS)
import SwiftUI

/// The bar of times over a playlist's rows on iPhone and the closed iPhone
/// Duo: Now, then each half hour. The chosen one is a near-white capsule,
/// which slides to the next as it's chosen, and the bar slides sideways to
/// keep it in view.
struct LiveTouchTimeBar: View {
    let model: LiveTouchPhoneGuideModel
    @Namespace private var space
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    private static let text = VividTextStyle(size: 15, weight: .semibold)
    /// Stands for now where a time's own value can't.
    private static let nowID = Date.distantPast

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 2) {
                    item(nil, LiveTouchText.now)
                    ForEach(model.slots) { slot in
                        item(slot.date, slot.title)
                    }
                }
                .padding(.horizontal, 4)
                .frame(height: LiveTouchPhoneMetrics.barHeight)
            }
            .scrollIndicators(.hidden)
            .onChange(of: model.chosen) { _, chosen in
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) {
                    proxy.scrollTo(chosen ?? Self.nowID, anchor: .center)
                }
            }
        }
        .frame(height: LiveTouchPhoneMetrics.barHeight)
        .clipShape(Capsule())
        .background { ground }
        .animation(reduceMotion ? nil : .snappy(duration: 0.26), value: model.chosen)
    }

    /// Liquid Glass where the system has it, as the page's other controls
    /// are, and a flat fill with a hairline edge before.
    @ViewBuilder
    private var ground: some View {
        if #available(iOS 26, *) {
            Color.clear.vividGlass(in: Capsule())
        } else {
            Capsule().fill(Color.white.opacity(0.09))
                .overlay { Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 1) }
        }
    }

    private func item(_ time: Date?, _ title: String) -> some View {
        let isChosen = model.chosen == time
        return Button {
            model.choose(time)
        } label: {
            Text(verbatim: title)
                .font(.system(size: Self.text.scaledSize(for: typeSize), weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(isChosen ? Color.black : Color.white.opacity(0.62))
                .padding(.horizontal, 15)
                .frame(height: LiveTouchPhoneMetrics.barHeight - 8)
                .background {
                    if isChosen {
                        Capsule().fill(Color.white.opacity(0.93))
                            .matchedGeometryEffect(id: "chosen", in: space)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
        .id(time ?? Self.nowID)
    }
}
#endif
