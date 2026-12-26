import Foundation
import SwiftUI

/// Whether a player notice informs or warns, which sets its accent colour.
enum PlayerNoticeTone {
    case info
    case warning

    var accentColor: Color {
        switch self {
        case .info:
            return .vividPrimary
        case .warning:
            return .vividWarning
        }
    }
}

/// A short message shown at the top of the player, such as a command from
/// another device or a Picture in Picture start that failed.
struct PlayerNotice: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let message: String
    let tone: PlayerNoticeTone
}

/// A glass banner at the top of the player for a `PlayerNotice`. It ignores
/// touches and reads as one element to VoiceOver. A notice with only a title
/// is a small capsule in the top corner.
struct PlayerNoticeOverlay: View {
    let notice: PlayerNotice

    var body: some View {
        if notice.message.isEmpty {
            capsule
        } else {
            banner
        }
    }

    private var capsule: some View {
        HStack(spacing: 14) {
            Image(systemName: "iphone")
            Text(verbatim: notice.title)
        }
        .vividFont(.subheadline)
        .foregroundStyle(Color.vividOnSurface)
        .padding(.horizontal, 26)
        .padding(.vertical, 16)
        .vividPlayerGlass(in: Capsule())
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(VividTheme.safePadding)
        .transition(.opacity)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }

    private var banner: some View {
        HStack(spacing: VividTheme.spacing) {
            Circle()
                .fill(notice.tone.accentColor)
                .frame(width: 10, height: 10)

            VStack(alignment: .leading, spacing: VividTheme.smallPadding) {
                Text(notice.title)
                    .vividFont(.subheadline)
                    .foregroundColor(.vividOnSurface)

                Text(notice.message)
                    .vividFont(.body)
                    .foregroundColor(.vividSecondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, VividTheme.padding)
        .padding(.vertical, VividTheme.spacing)
        .frame(maxWidth: 720)
        .vividPlayerGlass(
            in: RoundedRectangle(
                cornerRadius: VividTheme.cardCornerRadius,
                style: .continuous
            ),
            tint: notice.tone.accentColor.opacity(0.28)
        )
        .shadow(color: .black.opacity(0.28), radius: 24, y: 12)
        .padding(.horizontal, VividTheme.safePadding)
        .padding(.top, VividTheme.safePadding)
        .transition(
            .move(edge: .top)
            .combined(with: .opacity)
        )
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(notice.title). \(notice.message)")
    }
}
