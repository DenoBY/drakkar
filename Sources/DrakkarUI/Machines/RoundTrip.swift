import AppKit
import DrakkarCore
import DrakkarState

extension RoundTrip {
    /// The number's colour: muted, the waiting status's yellow on a slow link.
    package var color: RGBA { isSlow ? Theme.Color.statusWaiting : Theme.Color.textMuted }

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
