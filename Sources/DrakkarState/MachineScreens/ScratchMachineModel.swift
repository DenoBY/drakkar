import DrakkarCore
import DrakkarModel
import Foundation
import Observation

/// What the Scratch window asks of the machines.
package enum ScratchMachineRequest: Hashable, Sendable {
    case newTab(AgentKind, on: String)
    /// Sign in again… of an agent on the machine named.
    case signIn(String, AgentKind)
}

@MainActor
package protocol ScratchMachineDelegate: AnyObject {
    func perform(_ request: ScratchMachineRequest)
}

package struct ScratchTabServer: Hashable, Sendable {
    package var name: String
    /// How the tab's program is reached, when not plainly: the strip under its terminal; `nil` while the server answers.
    package var link: PaneLink?

    package init(name: String, link: PaneLink? = nil) {
        self.name = name
        self.link = link
    }
}

package struct ScratchTabRun: Sendable {
    package var tab: UUID
    package var machine: HostID?
    package var screen: ScratchScreen
    package var endedWithMachine: Date?

    package init(tab: UUID, machine: HostID?, screen: ScratchScreen, endedWithMachine: Date? = nil) {
        self.tab = tab
        self.machine = machine
        self.screen = screen
        self.endedWithMachine = endedWithMachine
    }
}

/// The machines of the Scratch window: where a new tab can open, the servers its tabs run on, and those of the
/// sessions in its history.
@Observable
@MainActor
package final class ScratchMachineModel {
    package let machines: MachinesModel
    /// The server of each tab on one, by the tab's id; a tab of this Mac has none.
    package var tabs: [UUID: ScratchTabServer] = [:]
    package var names: [HostID: String] = [:]
    @ObservationIgnored package weak var delegate: (any ScratchMachineDelegate)?

    package init(machines: MachinesModel) {
        self.machines = machines
    }

    /// The server of a session of the history; `nil` for this Mac's and for one gone from the list.
    package func server(of row: ScratchHistoryRow) -> MachineSummary? {
        row.machine.flatMap { names[$0] }.flatMap(machines.machine(named:))
    }

    package func openTab(running program: AgentKind, on name: String) {
        delegate?.perform(.newTab(program, on: name))
    }

    package func signIn(for tab: ScratchTab) {
        guard let name = tabs[tab.id]?.name else { return }
        delegate?.perform(.signIn(name, tab.agent))
    }

    /// How a program that runs on a server of `health` is reached: reconnecting, detached while the server is offline,
    /// updating, with a newer Drakkar than this Mac's; `nil` while the server answers.
    package static func link(whileRunningOn health: MachineHealth) -> PaneLink? {
        switch health {
        case .connecting: .reconnecting
        case .offline(let since): .detached(since: since)
        case .updating: .updating
        case .failed(.serverIsNewer(let newer)): .serverIsNewer(newer)
        case .online, .attention, .failed: nil
        }
    }
}
