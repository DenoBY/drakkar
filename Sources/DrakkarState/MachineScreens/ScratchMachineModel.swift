import Foundation
import Observation

/// What the Scratch window asks of the machines.
package enum ScratchMachineRequest: Hashable, Sendable {
    /// A new session on the machine named; the one in the window stays in the history.
    case start(on: String)
    /// Sign in again… on the machine named.
    case signIn(String)
}

/// What the machine button of the Scratch window asks of the machines.
@MainActor
package protocol ScratchMachineDelegate: AnyObject {
    func perform(_ request: ScratchMachineRequest)
}

/// The machine of the Scratch window: the button after its name, the confirmation before another machine, the
/// start that failed there.
///
/// Without a server there is no button and Scratch runs on this Mac, as before.
@Observable
@MainActor
package final class ScratchMachineModel {
    package let machines: MachinesModel
    /// The machine the window's session runs on; the last one picked is remembered.
    package private(set) var current: String
    /// Another machine picked while a conversation runs: the window asks first.
    package private(set) var asking: String?
    /// Why claude did not start on the current machine, such as an expired sign-in.
    package private(set) var startProblem: String?
    /// The machine of each history session, by its id; this Mac's need no entry.
    package var sessions: [String: String] = [:]
    /// How the window reaches its agent on a server, when not plainly: the strip under its terminal and the word in
    /// its header; `nil` on this Mac and while the server answers.
    package var link: PaneLink?
    /// Runs what the button asks: a start on another machine, a sign-in.
    @ObservationIgnored package weak var delegate: (any ScratchMachineDelegate)?
    /// True while a conversation runs in the window.
    @ObservationIgnored private let isTalking: () -> Bool

    /// - Parameters:
    ///   - machines: The machines to pick from.
    ///   - current: The machine the window's session runs on; this Mac for `nil`.
    ///   - isTalking: True while a conversation runs in the window.
    package init(machines: MachinesModel, current: String? = nil, isTalking: @escaping () -> Bool) {
        self.machines = machines
        self.current = current ?? machines.thisMac.name
        self.isTalking = isTalking
    }

    /// The button shows only while there is a server to pick.
    package var showsButton: Bool { machines.hasServers }

    /// The machine the header's button shows.
    package var shown: MachineSummary { machines.machine(named: current) ?? machines.thisMac }

    /// A machine picked in the menu: at once while nothing runs, after the confirmation otherwise; a machine that does
    /// not answer cannot be picked.
    package func pick(_ name: String) {
        guard name != current, let machine = machines.machine(named: name), machine.health.isReachable else { return }
        if isTalking() {
            asking = name
        } else {
            start(on: name)
        }
    }

    /// The confirmation agreed: a new session on the machine it asked about.
    package func confirm() {
        guard let name = asking else { return }
        asking = nil
        start(on: name)
    }

    /// The confirmation cancelled: the session stays where it is.
    package func cancelAsk() {
        asking = nil
    }

    private func start(on name: String) {
        current = name
        startProblem = nil
        delegate?.perform(.start(on: name))
    }

    /// The server named `old` is named `new` now: the button and the history stay on it.
    package func renamed(_ old: String, to new: String) {
        if current == old { current = new }
        if asking == old { asking = new }
        for (id, name) in sessions where name == old { sessions[id] = new }
    }

    /// claude could not start on the current machine.
    package func failedToStart(_ reason: String) {
        startProblem = reason
    }

    /// The window's agent runs on the machine named now, as the connection tells: the button shows it, and a problem
    /// of a start before goes.
    package func follow(_ name: String) {
        if current != name { current = name }
        if startProblem != nil { startProblem = nil }
    }

    /// Use This Mac after claude could not start on a server.
    package func useThisMac() {
        start(on: machines.thisMac.name)
    }

    /// Sign in again… on the machine where claude did not start.
    package func signIn() {
        delegate?.perform(.signIn(current))
    }

    /// The server of a history session, `nil` for this Mac's.
    package func machine(ofSession id: String) -> MachineSummary? {
        guard let name = sessions[id], name != machines.thisMac.name else { return nil }
        return machines.machine(named: name)
    }

    /// How an agent that runs on a server of `health` is reached: reconnecting, detached while the server is offline,
    /// updating; `nil` while the server answers.
    package static func link(whileRunningOn health: MachineHealth) -> PaneLink? {
        switch health {
        case .connecting: .reconnecting
        case .offline(let since): .detached(since: since)
        case .updating: .updating
        case .online, .attention, .failed: nil
        }
    }

    /// The menu's note of a machine: `sign-in expired`, `offline since 14:02`; none while it is fine.
    package static func note(of machine: MachineSummary) -> String? {
        switch machine.health {
        case .online, .connecting, .updating: nil
        case .offline, .attention, .failed: machine.health.word
        }
    }
}
