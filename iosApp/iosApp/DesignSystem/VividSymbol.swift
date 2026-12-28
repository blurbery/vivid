import SwiftUI
import UIKit

/// Vivid's own symbols live in the asset catalog under names that start
/// `vivid.`, drawn as SF Symbols templates so they take a font's size and
/// weight like the system's. Everything else is an SF Symbol.
enum VividSymbol {
    /// Live: three guide lines, each broken once.
    static let live = "vivid.live"

    static func isCustom(_ name: String) -> Bool { name.hasPrefix("vivid.") }
}

extension Image {
    /// A symbol by name, Vivid's own or the system's.
    init(vividSymbol name: String) {
        if VividSymbol.isCustom(name) {
            self.init(name)
        } else {
            self.init(systemName: name)
        }
    }
}

extension UIImage {
    /// A symbol by name, Vivid's own or the system's.
    convenience init?(vividSymbol name: String, withConfiguration configuration: UIImage.Configuration? = nil) {
        if VividSymbol.isCustom(name) {
            self.init(named: name, in: nil, with: configuration)
        } else {
            self.init(systemName: name, withConfiguration: configuration)
        }
    }
}

extension Label where Title == Text, Icon == Image {
    /// A label whose symbol may be one of Vivid's own.
    init(_ title: LocalizedStringKey, vividSymbol name: String) {
        self.init { Text(title) } icon: { Image(vividSymbol: name) }
    }

    init(verbatim title: String, vividSymbol name: String) {
        self.init { Text(verbatim: title) } icon: { Image(vividSymbol: name) }
    }
}
