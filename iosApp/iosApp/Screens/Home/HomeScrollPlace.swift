#if os(iOS)
import SwiftUI

/// How far down Home was when its tab was left, so coming back in the same
/// session finds it there. The shell builds Home again on every tab change.
/// Kept for one viewer: anyone else, on any server, starts at the top.
@MainActor
final class HomeScrollPlace {
    static let shared = HomeScrollPlace()

    private var scope: String?
    private var offset: CGFloat = 0

    func offset(for viewer: String?) -> CGFloat {
        if viewer == nil || viewer != scope { forget() }
        return offset
    }

    func keep(_ offset: CGFloat, for viewer: String?) {
        scope = viewer
        self.offset = max(0, offset)
    }

    func forget() {
        scope = nil
        offset = 0
    }
}

/// Home's rows, lazy unless Home opens part-way down. A lazy stack guesses
/// the height of rows it hasn't drawn, so the same distance down would show
/// other rows; these few are laid out for real then.
struct HomeRowStack<Rows: View>: View {
    @State private var isLazy: Bool
    private let spacing: CGFloat
    private let rows: Rows

    init(viewer: String?, spacing: CGFloat, @ViewBuilder rows: () -> Rows) {
        _isLazy = State(initialValue: HomeScrollPlace.shared.offset(for: viewer) <= 0)
        self.spacing = spacing
        self.rows = rows()
    }

    var body: some View {
        if isLazy {
            LazyVStack(alignment: .leading, spacing: spacing) { rows }
        } else {
            VStack(alignment: .leading, spacing: spacing) { rows }
        }
    }
}

/// Opens Home's scroll view at the place it was left, and keeps up with it.
/// The place is set before the first layout, so nothing is seen to move.
struct KeepsHomeScrollPlace: ViewModifier {
    @State private var position: ScrollPosition
    private let viewer: String?

    init(viewer: String?) {
        self.viewer = viewer
        let offset = HomeScrollPlace.shared.offset(for: viewer)
        _position = State(initialValue: offset > 0 ? ScrollPosition(y: offset) : ScrollPosition())
    }

    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            .onScrollGeometryChange(for: CGFloat.self) {
                // Whole points are enough, and change less often.
                ($0.contentOffset.y + $0.contentInsets.top).rounded()
            } action: { _, offset in
                HomeScrollPlace.shared.keep(offset, for: viewer)
            }
    }
}
#endif
