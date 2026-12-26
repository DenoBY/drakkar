import DrakkarCore
import DrakkarModel
import Observation

/// What the setup card asks before its setup came.
@MainActor
package protocol MachineSetupOpeningDelegate: AnyObject {
    /// Close or Esc of `opening`.
    func close(_ opening: MachineSetupOpening)
    /// Try again of the failure `opening` shows.
    func retry(_ opening: MachineSetupOpening)
}

/// The setup card from the click that opens it: a spinner while what it opens on comes from the server, then the
/// setup; why it did not come, with Try again, when it failed.
@Observable
@MainActor
package final class MachineSetupOpening {
    /// Where the card is.
    package enum Phase {
        case loading
        /// Why what the setup opens on did not come.
        case failed(String)
        case ready(MachineSetupModel)
    }

    /// The server's name, such as `dev-4`.
    package let machine: String
    /// The address the card's title shows until the setup brings its own line.
    package let subtitle: String
    /// The one thing the card changes, as a link of the server's page opened it; `nil` for the setup with its steps.
    package let task: SetupTask?
    /// The agents whose sign-ins its steps name until the setup brings its own.
    package let agents: [AgentKind]
    package private(set) var phase: Phase
    /// Close, Esc and Try again before the setup came.
    @ObservationIgnored private weak var delegate: (any MachineSetupOpeningDelegate)?

    /// A card waiting for its setup, or for what the card of `task` shows.
    package init(
        machine: String,
        subtitle: String,
        task: SetupTask? = nil,
        agents: [AgentKind] = [.impliedAgent],
        delegate: any MachineSetupOpeningDelegate
    ) {
        self.machine = machine
        self.subtitle = subtitle
        self.task = task
        self.agents = agents
        self.delegate = delegate
        phase = .loading
    }

    /// A card of a setup at hand.
    package init(ready model: MachineSetupModel) {
        machine = model.machine
        subtitle = model.subtitle
        task = model.task
        agents = model.agents
        phase = .ready(model)
    }

    /// The setup, once it came.
    package var model: MachineSetupModel? {
        if case .ready(let model) = phase { model } else { nil }
    }

    /// Why the setup did not come; `nil` while it loads or once it is there.
    package var failure: String? {
        if case .failed(let reason) = phase { reason } else { nil }
    }

    /// The setup came: the card shows its step.
    package func loaded(_ model: MachineSetupModel) {
        phase = .ready(model)
    }

    package func failed(_ reason: String) {
        phase = .failed(reason)
    }

    /// Try again: the spinner comes back while the server is asked again.
    package func retry() {
        guard failure != nil else { return }
        phase = .loading
        delegate?.retry(self)
    }

    /// Esc and Close: the setup's own close once it came.
    package func close() {
        if let model {
            model.close()
        } else {
            delegate?.close(self)
        }
    }

    package var hints: [KeyHint] {
        let close = KeyHint("Esc", "close")
        return failure == nil ? [close] : [KeyHint("↵", "try again"), close]
    }
}
