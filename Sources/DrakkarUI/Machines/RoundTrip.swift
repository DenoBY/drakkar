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

    /// Whether a header shows the round trip to a server reached by `link`: not while the link is down or the session
    /// is lost, as the strip under the terminal tells it then.
    package static func shows(for link: PaneLink?) -> Bool {
        switch link {
        case nil, .signInExpired: true
        case .reconnecting, .detached, .updating, .lost: false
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

/// A header's round trip: its label, which follows the value of one server alone.
///
/// The header tells it which server to follow; a heartbeat then redraws the label and asks the header for a layout,
/// without the header's own render: one server's PONG touches nothing of another's panes.
@MainActor
package final class RoundTripWatch {
    /// The number, caption with digits of one width, so it does not jump as it changes.
    package let label = TextLabel("", font: Typography.captionDigits, color: Theme.Color.textMuted)
    /// What the label shows; `nil` while it is hidden.
    package private(set) var shown: RoundTrip?
    /// Runs after the number came, changed or went: its width is the header's to lay out.
    package var onChange: (() -> Void)?
    private var target: Target?
    private var loop: ObservationLoop?
    private var isStarting = false

    /// The server whose round trip the label follows.
    private struct Target: Equatable {
        let machines: MachinesModel
        let name: String

        static func == (lhs: Target, rhs: Target) -> Bool {
            lhs.machines === rhs.machines && lhs.name == rhs.name
        }
    }

    package init() {
        label.isHidden = true
    }

    /// Follows the round trip to the machine named `name` while `link` lets it show; none for `nil`, and none on this
    /// Mac, which has no round trip.
    ///
    /// Called from the header's render, it reads no round trip there: the label's own loop does, a turn later.
    package func follow(_ name: String?, in machines: MachinesModel?, link: PaneLink?) {
        let next: Target? =
            if let name, let machines, RoundTrip.shows(for: link) { Target(machines: machines, name: name) } else {
                nil
            }
        guard next != target else { return }
        target = next
        if next == nil { show(nil) }
        startSoon()
    }

    /// Renders the label's loop on the next turn: begun inside the caller's render, it would add the server's value to
    /// what the caller observes.
    private func startSoon() {
        guard !isStarting else { return }
        isStarting = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            isStarting = false
            if let loop {
                loop.renderNow()
            } else {
                loop = ObservationLoop { [weak self] in self?.render() }
            }
        }
    }

    private func render() {
        show(target.flatMap { $0.machines.roundTrip(to: $0.name) })
    }

    private func show(_ trip: RoundTrip?) {
        let tip = target.flatMap { target in trip?.toolTip(to: target.name) }
        guard trip != shown || label.toolTip != tip else { return }
        shown = trip
        label.isHidden = trip == nil
        label.toolTip = tip
        if let trip {
            label.stringValue = trip.text
            label.color = trip.color
        }
        onChange?()
    }
}
