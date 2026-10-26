import Foundation
import Synchronization

/// How much larger than at Interface font size 13 the interface is drawn for this run of Drakkar.
///
/// Every chrome size is scaled exactly once, where it is defined: the generated tokens scale
/// themselves, and local sizes go through ``length(_:)`` or ``fontSize(_:)``. Icons, code, the
/// terminal and the transcript keep their own sizes.
///
/// A process-wide value, the one exception to "no singletons": the composition root sets it once
/// from the loaded settings before any window is built, and from then on it is only read, like a
/// token. Unset it is 1, so unit tests and harnesses draw at the base sizes.
package enum InterfaceScale {
    /// The Interface font size the base token values are drawn at.
    package static let baseFontSize: Double = 13

    private struct State {
        var factor: Double = 1
        var isSet = false
        var wasRead = false
        /// Where the first read before the set came from, for the assertion.
        var firstRead = ""
    }

    private static let state = Mutex(State())

    /// The factor of this run: Interface font size over ``baseFontSize``.
    package static var factor: Double {
        state.withLock { state in
            #if DEBUG
                if !state.wasRead, !state.isSet {
                    state.firstRead = Thread.callStackSymbols.dropFirst().prefix(12).joined(separator: "\n")
                }
            #endif
            state.wasRead = true
            return state.factor
        }
    }

    /// Sets the factor for this run from an Interface font size.
    ///
    /// Call it once, before anything reads a size: a size read earlier keeps the base value.
    package static func set(fontSize: Double) {
        let problem: String? = state.withLock { state in
            defer {
                state.factor = factor(forFontSize: fontSize)
                state.isSet = true
            }
            if state.isSet { return "set twice" }
            if state.wasRead { return "read before it was set, first by:\n\(state.firstRead)" }
            return nil
        }
        if let problem { assertionFailure("Interface scale \(problem)") }
    }

    /// The factor for an Interface font size.
    package static func factor(forFontSize fontSize: Double) -> Double {
        fontSize / baseFontSize
    }

    /// A font size at `factor`, exact.
    package static func scaled(_ size: Double, by factor: Double) -> Double {
        size * factor
    }

    /// A length (height, padding, gap) at `factor`, rounded to a whole point.
    package static func length(_ value: Double, by factor: Double) -> Double {
        (value * factor).rounded()
    }

    /// A font size at this run's factor.
    package static func fontSize(_ size: Double) -> Double {
        scaled(size, by: factor)
    }

    /// A length at this run's factor, rounded to a whole point.
    package static func length(_ value: Double) -> Double {
        length(value, by: factor)
    }
}

extension TextStyle {
    /// The style at `factor`: the font size exact, the line height rounded to a whole point.
    package func scaled(by factor: Double) -> TextStyle {
        TextStyle(
            family: family,
            size: InterfaceScale.scaled(size, by: factor),
            lineHeight: InterfaceScale.length(lineHeight, by: factor),
            weight: weight,
            tracking: tracking
        )
    }
}
