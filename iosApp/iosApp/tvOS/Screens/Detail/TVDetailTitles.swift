#if os(tvOS)
import SwiftUI

/// A title logo, or the fallback while it loads or when there is none. A
/// logo already in memory draws on the first frame.
struct TVDetailLogoTitle<Fallback: View>: View {
    let logoUrl: String?
    let label: String
    let maxWidth: CGFloat
    let maxHeight: CGFloat
    var alignment: Alignment = .bottomLeading
    /// Crops the logo's transparent margins, so its visible edge lines up
    /// with the layout.
    var trimsTransparentEdges = false
    /// Decodes the logo no larger than the box it's drawn in, rather than
    /// at its source size.
    var decodesToFit = false
    /// Centres the logo's solid part in the box, ignoring a faint flare or
    /// glow on one side.
    var centresSolidPart = false
    @ViewBuilder let fallback: () -> Fallback

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    private var url: URL? {
        let trimmed = logoUrl?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : URL(string: trimmed)
    }

    var body: some View {
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: label))
    }

    private func request(for url: URL) -> VividImageRequest {
        var request = VividImageRequest(url: url)
        request.trimsTransparentEdges = trimsTransparentEdges
        if decodesToFit {
            request.thumbnail = .init(
                size: CGSize(width: maxWidth * displayScale, height: maxHeight * displayScale),
                unit: .pixels,
                contentMode: .aspectFit
            )
        }
        return request
    }

    private func solidPartOffset(for url: URL) -> CGFloat {
        guard let image = VividImagePipeline.shared.cache[request(for: url)]?.image, image.size.width > 0, image.size.height > 0
        else { return 0 }
        let width = min(maxWidth, maxHeight * image.size.width / image.size.height)
        return TVLogoOptics.shift(of: image) * width
    }

    @ViewBuilder
    private var content: some View {
        if let url {
            let animation: Animation? = reduceMotion ? nil : .easeInOut(duration: 0.2)
            VividLazyImage(request: request(for: url), transaction: Transaction(animation: animation)) { state in
                if let image = state.image {
                    image
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: maxWidth, maxHeight: maxHeight, alignment: alignment)
                        .offset(x: centresSolidPart ? solidPartOffset(for: url) : 0)
                        .accessibilityHidden(true)
                        .transition(reduceMotion ? .identity : .opacity)
                } else {
                    fallback()
                }
            }
        } else {
            fallback()
        }
    }
}

/// An episode's series logo (or name) above the episode title.
struct TVDetailHierarchyTitle: View {
    let seriesTitle: String
    let seriesLogoUrl: String?
    let episodeTitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TVDetailLogoTitle(logoUrl: seriesLogoUrl, label: seriesTitle, maxWidth: 650, maxHeight: 140) {
                Text(verbatim: seriesTitle.uppercased())
                    .font(.system(size: 92, weight: .black).width(.compressed))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(verbatim: episodeTitle)
                .font(.system(size: 46, weight: .bold))
                .foregroundStyle(Color.vividTextStrong)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A title in condensed capitals, with a subtitle line when the title has
/// one after a colon or dash.
struct TVDetailDisplayTitle: View {
    let title: String

    var body: some View {
        let parts = Self.split(title)
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: parts.main.uppercased())
                .font(.system(size: 92, weight: .black).width(.compressed))
                .foregroundStyle(.white)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            if let subtitle = parts.subtitle {
                Text(verbatim: subtitle.uppercased())
                    .font(.system(size: 40, weight: .heavy).width(.compressed))
                    .foregroundStyle(Color.vividTextStrong)
                    .tracking(1.5)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    static func split(_ title: String) -> (main: String, subtitle: String?) {
        for separator in [": ", " \u{2014} ", " \u{2013} ", " - "] {
            guard let range = title.range(of: separator) else { continue }
            let main = title[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            let subtitle = title[range.upperBound...].trimmingCharacters(in: .whitespaces)
            if !main.isEmpty, !subtitle.isEmpty {
                return (main, subtitle)
            }
        }
        return (title, nil)
    }
}

/// The small capsule above a season page's title.
struct TVDetailEyebrow: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: 18, weight: .semibold))
            .tracking(1.2)
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Capsule().fill(Color.black.opacity(0.55)))
            .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 1))
    }
}

/// The logo that appears over the shelves once the hero has scrolled away.
/// Its visibility comes from the page's scroll state.
struct TVDetailShelfLogo: View {
    let logoUrl: String?
    let title: String

    @Environment(TVDetailScrollState.self) private var scroll: TVDetailScrollState?

    private var isVisible: Bool { scroll?.showsShelfLogo ?? false }

    var body: some View {
        TVDetailLogoTitle(
            logoUrl: logoUrl,
            label: title,
            maxWidth: 480,
            maxHeight: 110,
            alignment: .bottom,
            trimsTransparentEdges: true
        ) {
            Text(verbatim: title)
                .font(.system(size: 54, weight: .bold))
                .lineLimit(2)
                .minimumScaleFactor(0.72)
                .multilineTextAlignment(.center)
        }
        .frame(width: 480, height: 110, alignment: .bottom)
        .padding(.top, 4)
        .opacity(isVisible ? 1 : 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
#endif
