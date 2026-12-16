import SwiftUI

#if os(iOS)
/// One line of metadata pills that drops tokens from the end until it fits,
/// always keeping the trailing content. Once the user's text is larger than
/// the default, every pill shows and they wrap onto more lines instead,
/// centred unless `centresLines` is false.
struct MetadataPillRow<Trailing: View>: View {
    let tokens: [String]
    var centresLines = true
    @ViewBuilder var trailing: () -> Trailing

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(tokens: [String], centresLines: Bool = true, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.tokens = tokens
        self.centresLines = centresLines
        self.trailing = trailing
    }

    var body: some View {
        if VividTextStyle.textIsGrown(dynamicTypeSize) {
            FlowLayout(spacing: 6, centresLines: centresLines) {
                ForEach(Array(tokens.enumerated()), id: \.offset) { _, token in
                    pill(token, holdsItsWidth: false)
                }
                trailing()
            }
        } else {
            ViewThatFits(in: .horizontal) {
                ForEach(Array(stride(from: tokens.count, through: 0, by: -1)), id: \.self) { count in
                    row(Array(tokens.prefix(count)))
                }
            }
        }
    }

    private func row(_ shown: [String]) -> some View {
        HStack(spacing: 6) {
            ForEach(Array(shown.enumerated()), id: \.offset) { _, token in
                pill(token)
            }
            trailing()
        }
    }

    /// `holdsItsWidth` false lets a pill wider than the whole row truncate
    /// inside it, for the wrapping layout.
    private func pill(_ token: String, holdsItsWidth: Bool = true) -> some View {
        Text(verbatim: token)
            .vividFont(size: 12, weight: .medium)
            .foregroundStyle(Color.vividOnSurface.opacity(0.9))
            .lineLimit(1)
            .fixedSize(horizontal: holdsItsWidth, vertical: true)
            .padding(.horizontal, 8)
            .frame(minHeight: 22)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.white.opacity(0.08)))
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75)
            )
    }
}

extension MetadataPillRow where Trailing == EmptyView {
    init(tokens: [String], centresLines: Bool = true) {
        self.init(tokens: tokens, centresLines: centresLines) { EmptyView() }
    }
}

/// A content rating such as M or PG-13 in a thin outlined box.
struct ContentRatingChip: View {
    let rating: String

    var body: some View {
        Text(verbatim: rating)
            .vividFont(size: 11, weight: .heavy)
            .tracking(0.7)
            .foregroundStyle(Color.vividOnSurface)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.vividOnSurface.opacity(0.55), lineWidth: 1))
    }
}
#endif
