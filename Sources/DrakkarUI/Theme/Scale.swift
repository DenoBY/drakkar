import AppKit
import DrakkarCore

/// Local chrome sizes at this run's Interface font size, see ``InterfaceScale``.
///
/// A size from a token is scaled already; only a literal in a metrics enum goes through here, once.
/// Nonisolated, as ``InterfaceScale`` is: a SwiftUI `Layout`, whose methods are nonisolated, reads these sizes too.
nonisolated package enum Scale {
    /// A height, padding, gap or text column width, rounded to a whole point.
    package static func length(_ value: CGFloat) -> CGFloat {
        CGFloat(InterfaceScale.length(Double(value)))
    }

    /// A font size, exact.
    package static func font(_ size: Double) -> Double {
        InterfaceScale.fontSize(size)
    }

    /// A size whose width and height both scale.
    package static func size(width: CGFloat, height: CGFloat) -> NSSize {
        NSSize(width: length(width), height: length(height))
    }
}
