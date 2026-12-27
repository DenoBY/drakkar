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

    /// `Round trip to dev-1: 42 ms`: the only place the header names the machine.
    package func toolTip(to machine: String) -> String {
        "Round trip to \(machine): \(text)"
    }

    /// Whether a header shows the round trip to a server reached by `link`: not while the link is down or the session
    /// is lost, as the strip under the terminal tells it then.
    package static func shows(for link: PaneLink?) -> Bool {
        switch link {
        case nil, .signInExpired: true
        case .reconnecting, .detached, .updating, .lost, .serverIsNewer: false
        }
    }
}
