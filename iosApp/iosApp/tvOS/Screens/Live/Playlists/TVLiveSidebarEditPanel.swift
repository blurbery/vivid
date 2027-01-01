#if os(tvOS)
import SwiftUI

/// Edit Sidebar in the sidebar's own panel: the title over what the remote
/// does, Done, and every category to hide, show and move.
///
/// Two focus zones, and only one is ever enabled: the list, a single target
/// whose box is `TVLiveSidebarEditing`'s, and Done, which Up from the first
/// row hands over to.
struct TVLiveSidebarEditPanel: View {
    let side: TVLivePlaylists
    let editing: TVLiveSidebarEditing
    var focus: FocusState<TVLivePage.Target?>.Binding

    @State private var remote = TVLiveRemote()
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Up from Done stops here, and never reaches the top bar.
            TVLiveFocusWall().frame(height: 2)
            HStack(spacing: 12) {
                title
                Spacer(minLength: 0)
                done
            }
            .frame(height: 60)
            .padding(.horizontal, 22)
            .padding(.top, 24)
            .padding(.bottom, 14)
            if voiceOver {
                TVLiveSidebarEditAccessibleList(editing: editing, focus: focus)
            } else {
                list
            }
        }
        .padding(.bottom, 12)
        .onExitCommand { editing.back() }
        .accessibilityAddTraits(.isModal)
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: TVLiveSidebarMenu.Action.edit.title)
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(Color.vividTextPrimary)
                .frame(height: 32)
                .accessibilityAddTraits(.isHeader)
            // VoiceOver's list has neither a hold nor a row to carry.
            if !voiceOver {
                Text(verbatim: editing.hint.words)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.6))
                    .minimumScaleFactor(0.7)
                    .frame(height: 26)
            }
        }
        .lineLimit(1)
        .padding(.leading, 12)
    }

    private var done: some View {
        Button { side.endEditing() } label: { Text("Done") }
            .buttonStyle(DoneStyle())
            .focused(focus, equals: .playlists(.editDone))
            .onMoveCommand { if $0 == .down, !voiceOver { editing.leaveDone() } }
            .disabled(!editing.isOnDone && !voiceOver)
            .opacity(editing.isCarrying ? 0.34 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: editing.isCarrying)
    }

    private var list: some View {
        Button(action: editing.press) {
            TVLiveSidebarEditCanvasHost(canvas: editing.canvas)
        }
        .buttonStyle(Plain())
        .focusEffectDisabled()
        // Only a swipe's move commands step, as on the guide.
        .onMoveCommand { direction in
            guard remote.isSwipe(direction) else { return }
            step(direction)
        }
        // A press hides or shows and a hold picks the row up. The hold wins
        // while the button is still down, so its release never also hides.
        .highPriorityGesture(LongPressGesture(minimumDuration: TVLiveGuide.holdDuration).onEnded { _ in editing.hold() })
        .background {
            TVLivePlaylistPresses(isActive: focus.wrappedValue == .playlists(.editList), watchesSelect: true, remote: remote,
                                  onStep: { step($0, repeats: $1) }, onSelect: { editing.select(isDown: $0) })
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
        }
        .focused(focus, equals: .playlists(.editList))
        .disabled(editing.isOnDone)
        .mask { TVLiveSidebarFade(isScrolled: editing.isScrolled) }
    }

    private func step(_ direction: MoveCommandDirection, repeats: Int = 0) {
        switch direction {
        case .up: editing.move(.up, repeats: repeats)
        case .down: editing.move(.down, repeats: repeats)
        default: break
        }
    }

    /// The label alone: the list never shrinks or dims under a press.
    private struct Plain: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View { configuration.label }
    }

    /// Sort's shape, in the same place at the other end.
    private struct DoneStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            Label(label: configuration.label)
        }

        private struct Label<Content: View>: View {
            let label: Content
            @Environment(\.isFocused) private var isFocused

            var body: some View {
                label
                    .font(.system(size: 25, weight: .semibold))
                    .foregroundStyle(isFocused ? Color.black : Color.vividTextPrimary)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 26)
                    .frame(height: 56)
                    .background {
                        Capsule().fill(isFocused ? Color(white: 236 / 255) : Color.white.opacity(0.08))
                        Capsule().strokeBorder(Color.white.opacity(isFocused ? 0 : 0.09), lineWidth: 1)
                    }
            }
        }
    }
}

/// Puts the drawn list in the panel.
private struct TVLiveSidebarEditCanvasHost: UIViewRepresentable {
    let canvas: TVLiveSidebarEditCanvas

    func makeUIView(context: Context) -> UIView {
        let host = UIView()
        host.isUserInteractionEnabled = false
        attach(to: host)
        return host
    }

    func updateUIView(_ host: UIView, context: Context) {
        if canvas.superview !== host { attach(to: host) }
    }

    private func attach(to host: UIView) {
        canvas.frame = host.bounds
        canvas.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.addSubview(canvas)
    }
}

/// Edit Sidebar for VoiceOver: a button for each row in the drawn list's
/// place. A category says whether it's shown and a press switches it, and it
/// moves by a step each way in place of being picked up.
private struct TVLiveSidebarEditAccessibleList: View {
    let editing: TVLiveSidebarEditing
    var focus: FocusState<TVLivePage.Target?>.Binding

    var body: some View {
        // Read so the list follows the rows as they change.
        let _ = editing.changes
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(editing.rows) { row in
                        if row.isNote {
                            Text(verbatim: row.title)
                                .font(.system(size: 21))
                                .foregroundStyle(Color.white.opacity(0.6))
                                .padding(.leading, 82)
                                .padding(.bottom, 12)
                        } else if row.isHeading {
                            HStack(spacing: 18) {
                                Image(systemName: LiveSidebarModel.pinSymbol).font(.system(size: 30, weight: .medium)).frame(width: 30).accessibilityHidden(true)
                                Text(verbatim: row.title)
                            }
                            .font(.system(size: 28, weight: .medium))
                            .foregroundStyle(Color.vividTextPrimary)
                            .padding(.leading, 34)
                            .frame(height: 68)
                            .accessibilityElement(children: .combine)
                            .accessibilityAddTraits(.isHeader)
                        } else {
                            button(row)
                        }
                    }
                }
                .padding(.bottom, 30)
            }
            .scrollIndicators(.hidden)
            .onAppear { proxy.scrollTo(editing.boxID, anchor: .center) }
        }
    }

    private func button(_ row: TVLiveSidebarEditing.Row) -> some View {
        Button { editing.toggle(row) } label: {
            HStack(spacing: 18) {
                Image(systemName: !row.isCategory ? "tv" : row.isPinned ? "pin.fill" : row.isHidden ? "eye.slash" : "eye")
                    .font(.system(size: row.isCategory ? 27 : 30, weight: .medium))
                    .frame(width: 30)
                Text(verbatim: row.title)
                    .opacity(row.isHidden ? 0.62 : 1)
                Spacer(minLength: 0)
                if let words = Self.words(row) {
                    Text(verbatim: words).font(.system(size: 22, weight: .medium)).opacity(0.6)
                }
            }
        }
        .buttonStyle(RowStyle())
        .focused(focus, equals: .playlists(.editRow(row.id)))
        .accessibilityLabel(Text(verbatim: [row.title, Self.words(row)].compactMap { $0 }.joined(separator: ", ")))
        .accessibilityValue(Text(verbatim: !row.isCategory ? "" : row.isPinned ? LiveSidebarModel.pinnedState : TVLiveSidebarEditing.state(isHidden: row.isHidden)))
        .accessibilityActions {
            if editing.canMove(row.id, by: -1) { Button(TVLiveSidebarMenu.Action.moveUp.title) { move(row.id, by: -1) } }
            if editing.canMove(row.id, by: 1) { Button(TVLiveSidebarMenu.Action.moveDown.title) { move(row.id, by: 1) } }
        }
        .padding(.horizontal, 12)
        .padding(.top, row.hasGapAbove ? 16 : 0)
        .id(row.id)
    }

    private func move(_ id: TVLiveSidebarEditing.Row.ID, by offset: Int) {
        editing.move(id, by: offset)
        editing.onFocus()
    }

    /// A category's count, or a playlist's button.
    private static func words(_ row: TVLiveSidebarEditing.Row) -> String? {
        row.isCategory ? row.words : TVLiveSidebarEditing.allTitle(showsAll: row.showsAll)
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
                    .padding(.leading, 22)
                    .padding(.trailing, 24)
                    .frame(height: 68)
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
