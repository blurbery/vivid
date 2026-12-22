#if os(tvOS) || os(iOS)
import SwiftUI
import UIKit

struct VividStartupView: View {
    let isContentReady: Bool
    var statusText: String? = nil
    var isLoading = false
    let onCompletion: () -> Void
    @State private var animationFinished = false
    @State private var completed = false
    @State private var showsLoadingDots = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            VividAppBackdrop()
            GeometryReader { geometry in
                let canvasSize = min(geometry.size.width, geometry.size.height, 720)
                VividGlideLogo(size: canvasSize / 1.5) {
                    animationFinished = true
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .center) {
                    if showsLoadingDots && isLoading && !isContentReady {
                        VividLoadingDots()
                            .foregroundStyle(.white.opacity(0.85))
                            .offset(y: canvasSize / 3 + 32)
                    }
                }
            }
            // The iPhone Duo's side status bar strip would push a safe-area
            // centre sideways, so centre the logo on the whole screen there.
            .onDuo { $0.ignoresSafeArea() }
        }
        .overlay {
            if let statusText {
                VStack {
                    Spacer().frame(height: 620)
                    Text(statusText)
                        #if os(iOS)
                        // The Apple TV size is too large for iPhone and iPad.
                        .font(.vividHeadline)
                        #else
                        .font(.system(size: 28, weight: .medium, design: .rounded))
                        #endif
                        .foregroundStyle(.white.opacity(0.85))
                        .id(statusText)
                        .transition(.opacity)
                }
                .frame(height: 720, alignment: .top)
                // Centre the text under the logo on the Duo, at the height
                // the safe area gives it.
                .onDuo { $0.frame(maxWidth: .infinity).ignoresSafeArea(edges: .horizontal) }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: statusText)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(statusText ?? String(localized: "Vivid is loading"))
        .task(id: isLoading && !isContentReady) {
            showsLoadingDots = false
            guard isLoading, !isContentReady else { return }
            do { try await Task.sleep(for: .seconds(2)) }
            catch { return }
            guard !Task.isCancelled else { return }
            showsLoadingDots = true
        }
        .onChange(of: animationFinished) { _, _ in finishIfReady() }
        .onChange(of: isContentReady) { _, _ in finishIfReady() }
    }

    private func finishIfReady() {
        guard animationFinished, isContentReady, !completed else { return }
        completed = true
        onCompletion()
    }
}

struct VividGlideLogo: View {
    let size: CGFloat
    var onCompletion: () -> Void = {}
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var arrived = false
    @State private var finished = false

    private static let hasPieces = UIImage(named: "VividMarkLeft") != nil
        && UIImage(named: "VividMarkRight") != nil

    var body: some View {
        ZStack {
            if finished || reduceMotion || !Self.hasPieces {
                VividLogoView(size: size)
            } else {
                piece("VividMarkLeft", direction: -1, delay: 0)
                piece("VividMarkRight", direction: 1, delay: 0.144)
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Vivid")
        .task(id: scenePhase) {
            guard !finished, scenePhase == .active else { return }
            guard !reduceMotion, Self.hasPieces else {
                finish()
                return
            }
            arrived = true
            do {
                try await Task.sleep(for: .seconds(1.344))
            } catch { return }
            guard !Task.isCancelled else { return }
            finish()
        }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced { finish() }
        }
        .onChange(of: scenePhase) { _, phase in
            // Finish in place when interrupted, without replaying on return.
            if phase != .active && arrived { finish() }
        }
    }

    private func piece(_ name: String, direction: CGFloat, delay: Double) -> some View {
        Image(name)
            .renderingMode(.original)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .offset(x: arrived ? 0 : direction * size * 30 / 346,
                    y: arrived ? 0 : -size * 20 / 346)
            .opacity(arrived ? 1 : 0)
            .animation(.timingCurve(0.22, 0.75, 0.18, 1, duration: 1.2).delay(delay), value: arrived)
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        onCompletion()
    }
}
#endif
