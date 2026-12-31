#if os(iOS)
import SwiftUI

/// What the sidebar holds: Sort, then the sections. It's laid out once at the
/// open panel's size, and the glass is opened over it.
struct LiveTouchSidebarList: View {
    /// From the panel's top to Sort, which clears the status bar.
    let contentTop: CGFloat
    let onChoose: (LiveSidebarModel.Row) -> Void

    @State private var stage = LiveTouchSidebarStage.shared
    @State private var isScrolled = false

    var body: some View {
        let model = stage.model
        let rows = model.rows
        let current = model.section
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                LiveTouchSidebarSort(model: model)
                Spacer(minLength: 0)
                LiveTouchSidebarRefresh()
            }
            .frame(minHeight: 44)
            .padding(.horizontal, 2)
            .padding(.bottom, 6)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(rows) { row in
                            LiveTouchSidebarRowView(row: row, isCurrent: row.section == current) { onChoose(row) }
                                .padding(.top, row.hasGapAbove ? 10 : 0)
                                .id(row.id)
                        }
                    }
                    .padding(.bottom, 20)
                }
                .scrollIndicators(.hidden)
                .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y > 0.5 } action: { _, scrolled in
                    isScrolled = scrolled
                }
                .mask { LiveTouchSidebarFade(fadesTop: isScrolled) }
                // It opens with the current section in sight, in the middle
                // of a long list, next to where the viewer was.
                .onChange(of: stage.opens) { _, _ in
                    guard let id = rows.first(where: { $0.section == current })?.id else { return }
                    proxy.scrollTo(id, anchor: .center)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
        .padding(.top, contentTop)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .environment(\.colorScheme, .dark)
    }
}

/// The list fades out over its last 28 points, and over its first 14 once
/// it's been scrolled.
private struct LiveTouchSidebarFade: View {
    let fadesTop: Bool

    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.black.opacity(fadesTop ? 0 : 1), .black], startPoint: .top, endPoint: .bottom)
                .frame(height: 14)
            Color.black
            LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: 28)
        }
    }
}

private struct LiveTouchSidebarRowView: View {
    let row: LiveSidebarModel.Row
    let isCurrent: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if let symbol = row.symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 17))
                        .frame(width: 20)
                        .accessibilityHidden(true)
                }
                // A name too long for the row is cut at its end.
                Text(verbatim: row.title)
                    .vividFont(size: 17)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .foregroundStyle(row.section == nil ? Color.vividSecondaryText : Color.vividTextPrimary)
            .padding(.leading, row.symbol == nil ? 44 : 12)
            .padding(.trailing, 14)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        }
        .buttonStyle(LiveTouchSidebarRowStyle(isCurrent: isCurrent))
        .hoverEffect(.highlight)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

private struct LiveTouchSidebarRowStyle: ButtonStyle {
    let isCurrent: Bool

    func makeBody(configuration: Configuration) -> some View {
        let fill: Double = isCurrent ? 0.13 : configuration.isPressed ? 0.09 : 0
        configuration.label
            .background(Color.white.opacity(fill), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }
}

/// The quick refresh at the other end of Sort's row: every playlist and its
/// guide again. It's as tall as Sort and drawn in the same fill, because it
/// sits on glass too. Its symbol turns while it works and finishes its turn
/// before stopping; with Reduce Motion it dims instead.
private struct LiveTouchSidebarRefresh: View {
    @State private var refresh = LiveQuickRefresh.shared
    @State private var angle = 0.0
    @State private var isTurning = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let turn = 0.8

    var body: some View {
        let working = refresh.isWorking
        Button {
            refresh.start()
        } label: {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.vividTextPrimary)
                .rotationEffect(.degrees(angle))
                .opacity(reduceMotion && working ? 0.4 : 1)
                .frame(width: 34, height: 34)
                .background(Color.white.opacity(0.08), in: Circle())
                .overlay { Circle().strokeBorder(Color.white.opacity(0.09), lineWidth: 1) }
                // A finger's worth to press, though it's drawn as tall as Sort.
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(LivePhonePressStyle())
        .hoverEffect(.highlight)
        .accessibilityLabel(Text("Refresh"))
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : nil, value: working)
        .onChange(of: working, initial: true) { _, working in
            if working { startTurning() }
        }
    }

    /// One whole turn at a time, for as long as there's work, so it always
    /// stops upright.
    private func startTurning() {
        guard !isTurning, !reduceMotion else { return }
        isTurning = true
        Task {
            repeat {
                withAnimation(.linear(duration: Self.turn)) { angle += 360 }
                try? await Task.sleep(for: .seconds(Self.turn))
            } while refresh.isWorking
            isTurning = false
        }
    }
}

/// Sort, in the shape of the Sort control on library pages. It's a plain
/// fill, not glass, because it sits on glass. The order is one setting for
/// every playlist.
private struct LiveTouchSidebarSort: View {
    let model: LiveSidebarModel

    var body: some View {
        let sort = model.sort
        Menu {
            Picker(selection: Binding(get: { sort }, set: { model.setSort($0) })) {
                ForEach(LiveGroupSort.allCases, id: \.self) { sort in
                    Text(verbatim: sort.title).tag(sort)
                }
            } label: {
                Text("Sort By")
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 14, weight: .semibold))
                    .accessibilityHidden(true)
                Text("Sort", comment: "Live's sidebar: opens the choice of order for a playlist's categories")
                    .vividFont(size: 15, weight: .semibold)
                Text(verbatim: sort.title)
                    .vividFont(size: 15, weight: .medium)
                    .foregroundStyle(Color.vividSecondaryText)
            }
            .lineLimit(1)
            .foregroundStyle(Color.vividTextPrimary)
            .padding(.horizontal, 14)
            .frame(minHeight: 34)
            .background(Color.white.opacity(0.08), in: Capsule())
            .overlay { Capsule().strokeBorder(Color.white.opacity(0.09), lineWidth: 1) }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}
#endif
