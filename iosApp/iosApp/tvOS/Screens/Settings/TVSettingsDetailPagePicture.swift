#if os(tvOS)
import SwiftUI

/// The pane's picture for Detail Pages, and for Episodes & Extras: the
/// Spotlight slide's own page, in the layout chosen. A 600 by 338 screen, so every size is the page's own
/// divided by 3.2.
struct TVSettingsDetailPagePicture: View {
    let model: SettingsMiniatureModel
    let style: TVDetailPageStyle
    /// Set to show what is under the opening screen instead.
    var extras: TVDetailExtrasStyle? = nil

    private static let size = CGSize(width: 600, height: 338)

    var body: some View {
        Color.black
            .overlay {
                if let slide = model.slide {
                    page(slide)
                        .id(slide.id)
                        .transition(.opacity)
                }
            }
            .foregroundStyle(SettingsStagePalette.ink)
            .animation(.easeInOut(duration: 0.3), value: style)
            .animation(.easeInOut(duration: 0.3), value: extras)
    }

    private func page(_ slide: TVHomeSpotlightSlide) -> some View {
        let item = slide.item
        return ZStack(alignment: .topLeading) {
            artwork(item.backdropUrl ?? item.seriesBackdropUrl ?? item.posterUrl,
                    thumbhash: item.backdropThumbhash ?? item.posterThumbhash, size: Self.size)
            if let extras {
                lowerPage(slide, extras: extras)
            } else {
                switch style {
                case .centreStage: centreStage(slide).transition(.opacity)
                case .original: original(slide).transition(.opacity)
                }
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }

    private func centreStage(_ slide: TVHomeSpotlightSlide) -> some View {
        ZStack(alignment: .top) {
            LinearGradient(stops: [.init(color: .clear, location: 0.3), .init(color: .black.opacity(0.62), location: 0.7),
                                   .init(color: .black.opacity(0.92), location: 1)],
                           startPoint: .top, endPoint: .bottom)
            logo(slide, height: 43, alignment: .center)
                .padding(.top, 170)
            facts(slide.item)
                .padding(.top, 221)
            VStack(spacing: 5) {
                line(330)
                line(290)
            }
            .padding(.top, 239)
            HStack(spacing: 7.5) {
                circle
                circle
                play
                circle
                circle
            }
            .padding(.top, 268)
            line(150)
                .padding(.top, 307)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func original(_ slide: TVHomeSpotlightSlide) -> some View {
        ZStack(alignment: .topLeading) {
            RadialGradient(colors: [.black.opacity(0.7), .clear], center: UnitPoint(x: 0.3, y: 0.78), startRadius: 60, endRadius: 330)
            logo(slide, height: 50, alignment: .topLeading)
                .padding(.leading, 31)
                .padding(.top, 31)
            HStack(alignment: .bottom, spacing: 12) {
                artwork(slide.item.posterUrl, thumbhash: slide.item.posterThumbhash, size: CGSize(width: 91, height: 136))
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                VStack(alignment: .leading, spacing: 0) {
                    facts(slide.item)
                    VStack(alignment: .leading, spacing: 5) {
                        line(270)
                        line(250)
                        line(130)
                    }
                    .padding(.top, 8)
                    Spacer(minLength: 0)
                    line(150)
                    HStack(spacing: 6) {
                        play
                        ForEach(0..<4, id: \.self) { _ in circle }
                    }
                    .padding(.top, 8)
                }
                .frame(height: 136)
            }
            .padding(.leading, 31)
            .padding(.top, 171)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: Under the opening screen

    private func lowerPage(_ slide: TVHomeSpotlightSlide, extras: TVDetailExtrasStyle) -> some View {
        let isCentred = style == .centreStage
        return ZStack(alignment: .topLeading) {
            Rectangle().fill(.regularMaterial)
            Color.black.opacity(0.35)
            logo(slide, height: 43, alignment: isCentred ? .center : .topLeading)
                .frame(maxWidth: .infinity, alignment: isCentred ? .center : .leading)
                .padding(.leading, isCentred ? 0 : 31)
                .padding(.top, isCentred ? 22 : 31)
            switch extras {
            case .shelves: shelves(slide).transition(.opacity)
            case .list: list(slide, isCentred: isCentred).transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func shelves(_ slide: TVHomeSpotlightSlide) -> some View {
        ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 6) {
                Capsule().fill(.white).frame(width: 60, height: 9)
                line(300)
                line(240)
            }
            .padding(.top, 98)
            HStack(alignment: .top, spacing: 12.5) {
                ForEach(0..<4, id: \.self) { index in
                    VStack(alignment: .leading, spacing: 5) {
                        still(slide, size: CGSize(width: 125, height: 70), radius: 6)
                            .overlay {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(.white, lineWidth: index == 0 ? 1.5 : 0)
                            }
                        line(80)
                        line(110).opacity(0.6)
                    }
                }
            }
            .padding(.top, 178)
        }
        .padding(.leading, 31)
    }

    private func list(_ slide: TVHomeSpotlightSlide, isCentred: Bool) -> some View {
        ZStack(alignment: .topLeading) {
            HStack(spacing: 8) {
                ForEach(0..<5, id: \.self) { index in
                    Capsule().fill(.white.opacity(index == 0 ? 0.9 : 0.4)).frame(width: 28, height: 4)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 18)
            .background(.black.opacity(0.3), in: Capsule())
            .frame(maxWidth: .infinity, alignment: isCentred ? .center : .trailing)
            .padding(.trailing, isCentred ? 0 : 31)
            .padding(.top, isCentred ? 74 : 38)
            VStack(alignment: .leading, spacing: 2) {
                Capsule().fill(.black.opacity(0.3)).frame(width: 62, height: 19)
                    .overlay { line(34) }
                    .padding(.bottom, 4)
                ForEach(0..<7, id: \.self) { index in
                    HStack {
                        line([92, 120, 78, 104, 88, 112, 96][index])
                        Spacer()
                        line(24)
                    }
                    .padding(.horizontal, 9)
                    .frame(width: 281, height: 22.5)
                    .background(.black.opacity(index == 2 ? 0.3 : 0), in: Capsule())
                    .overlay(Capsule().strokeBorder(.white.opacity(index == 2 ? 0.9 : 0), lineWidth: 1))
                }
            }
            .padding(.leading, 31)
            .padding(.top, isCentred ? 103 : 89)
            VStack(alignment: .leading, spacing: 6) {
                still(slide, size: CGSize(width: 200, height: 112.5), radius: 6)
                Capsule().fill(.white).frame(width: 90, height: 7).padding(.top, 4)
                line(190)
                line(140)
            }
            .padding(.leading, 369)
            .padding(.top, isCentred ? 103 : 89)
        }
    }

    private func still(_ slide: TVHomeSpotlightSlide, size: CGSize, radius: CGFloat) -> some View {
        artwork(slide.item.backdropUrl ?? slide.item.seriesBackdropUrl ?? slide.item.posterUrl,
                thumbhash: slide.item.backdropThumbhash ?? slide.item.posterThumbhash, size: size)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }

    private func logo(_ slide: TVHomeSpotlightSlide, height: CGFloat, alignment: Alignment) -> some View {
        TVDetailLogoTitle(logoUrl: slide.item.logoUrl, label: slide.item.seriesTitle ?? slide.item.title,
                          maxWidth: 203, maxHeight: height, alignment: alignment) {
            Text(verbatim: slide.item.seriesTitle ?? slide.item.title)
                .font(.system(size: 22, weight: .heavy))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
        }
        .frame(width: 203, height: height, alignment: alignment)
    }

    private func facts(_ item: SectionItem) -> some View {
        Text(verbatim: [item.genres?.first, item.year.map(String.init)].compactMap { $0 }.joined(separator: " · "))
            .font(.system(size: 9, weight: .semibold))
            .lineLimit(1)
            .frame(height: 11)
    }

    /// A line of text.
    private func line(_ width: CGFloat) -> some View {
        Capsule().fill(.white.opacity(0.45)).frame(width: width, height: 4)
    }

    private var circle: some View {
        Circle().fill(.white.opacity(0.22)).frame(width: 24, height: 24)
    }

    private var play: some View {
        Capsule()
            .fill(.white.opacity(0.22))
            .overlay(Capsule().strokeBorder(.white.opacity(0.9), lineWidth: 1))
            .overlay { Image(systemName: "play.fill").font(.system(size: 10)) }
            .frame(width: 97, height: 26)
    }

    @ViewBuilder
    private func artwork(_ url: String?, thumbhash: String?, size: CGSize) -> some View {
        if let url, !url.isEmpty {
            AsyncImageView(url: url, thumbhash: thumbhash, targetSize: size, contentMode: .fill)
                .frame(width: size.width, height: size.height)
                .clipped()
        } else {
            Color.white.opacity(0.08).frame(width: size.width, height: size.height)
        }
    }
}
#endif
