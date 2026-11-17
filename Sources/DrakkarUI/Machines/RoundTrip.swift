import AppKit
import DrakkarCore

/// The round trip to a server as the headers of its panes and of Scratch show it: the last one its connection's
/// heartbeat measured, in whole milliseconds.
package struct RoundTrip: Hashable, Sendable {
    /// From this many milliseconds on the link counts as slow: the number turns yellow.
    package static let slowFrom = 300

    package var milliseconds: Int

    package init(milliseconds: Int) {
        self.milliseconds = milliseconds
    }

    /// Rounds `duration` to whole milliseconds.
    package init(_ duration: Duration) {
        milliseconds = Int((duration / .milliseconds(1)).rounded())
    }

    /// `42 ms`; from a second on, `1.2 s`.
    package var text: String {
        guard milliseconds >= 1000 else { return "\(milliseconds) ms" }
        let tenths = (Double(milliseconds) / 100).rounded()
        return "\(Int(tenths) / 10).\(Int(tenths) % 10) s"
    }

    package var isSlow: Bool { milliseconds >= Self.slowFrom }

    /// The number's colour: muted, the waiting status's yellow on a slow link.
    package var color: RGBA { isSlow ? Theme.Color.statusWaiting : Theme.Color.textMuted }

    /// `Round trip to dev-1: 42 ms`: the only place the header names the machine.
    package func toolTip(to machine: String) -> String {
        "Round trip to \(machine): \(text)"
    }

    /// The round trip a header shows of a server reached by `link`: none while the link is down or the session is
    /// lost, as the strip under the terminal tells it then.
    package static func shown(_ trip: RoundTrip?, link: PaneLink?) -> RoundTrip? {
        switch link {
        case nil, .signInExpired: trip
        case .reconnecting, .detached, .updating, .lost: nil
        }
    }

    /// Whether a header keeps its round trip: what gives way before it, the folder or the list of sessions, shrinks to
    /// `minimum` first; the status never gives way.
    ///
    /// - Parameters:
    ///   - room: The width left for what gives way and the round trip, after the status and what stays.
    ///   - width: The round trip's width with its gap.
    ///   - minimum: The least width of what gives way before it, such as the folder's ellipsis.
    /// - Returns: False when the round trip has to go.
    package static func fits(room: CGFloat, width: CGFloat, minimum: CGFloat) -> Bool {
        room - width >= minimum
    }
}

extension TextLabel {
    /// A label for a header's round trip: caption, digits of one width, so the number does not jump as it changes.
    static func roundTrip() -> TextLabel {
        let size = DesignTokens.Text.caption.nsFont.pointSize
        let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)
        return TextLabel("", font: font, color: Theme.Color.textMuted)
    }

    /// Shows `trip` to the server named `machine`, or hides the label for none.
    func show(_ trip: RoundTrip?, to machine: String) {
        isHidden = trip == nil
        guard let trip else { return }
        stringValue = trip.text
        color = trip.color
        toolTip = trip.toolTip(to: machine)
    }
}
