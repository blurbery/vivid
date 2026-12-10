// SPDX-License-Identifier: GPL-3.0-only
// Additional permission applies to Vivid's adapter only: LICENSE-APPLE-EXCEPTION.
#if os(iOS) || os(tvOS)
import SwiftUI

/// The adapter's persistent host view. Every layout pass updates the core's
/// geometry and the subtitle style that depends on it.
final class VividMPVHostView: UIView {
    weak var core: VividPlayerCore?
    var didLayout: (() -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        core?.updateFrame()
        didLayout?()
    }
}

struct VividMPVSurface: UIViewRepresentable {
    @ObservedObject var engine: VividMPVPlayer

    func makeUIView(context: Context) -> UIView {
        engine.surface.backgroundColor = .black
        engine.surface.isUserInteractionEnabled = false
        return engine.surface
    }

    func updateUIView(_ view: UIView, context: Context) {
        view.setNeedsLayout()
    }
}
#endif
