import Foundation
import Observation

/// The machines automations run on (phase 3): Where to run, the label in the tree, the move to another machine, the
/// machine without a sandbox, the offline one whose automations are read-only.
///
/// Without a server there is no Where to run, and every automation runs on this Mac as before.
@Observable
@MainActor
package final class AutomationMachines {
    package let machines: MachinesModel
    /// The machine of each automation, by its slug; this Mac's need no entry.
    package var places: [String: String] = [:]
    /// Automations moving to another machine, by slug: read-only until they are there.
    package var moving: [String: String] = [:]
    /// Machines where commands cannot run without a sandbox: `bwrap` missing, or namespaces refused.
    package var noSandbox: Set<String> = []
    /// The move sheet open over Settings.
    package var sheet: MoveAutomationModel?
    /// Makes the move of an automation (its slug and name) to a machine; `nil` while it cannot be measured.
    @ObservationIgnored package var makeMove: (String, String, String) -> MoveAutomationModel? = { _, _, _ in nil }

    package init(machines: MachinesModel) {
        self.machines = machines
    }

    /// Where to run shows only while there is a server.
    package var showsWhere: Bool { machines.hasServers }

    /// The machine `slug` runs on, this Mac when it has no entry.
    package func machine(of slug: String) -> MachineSummary {
        places[slug].flatMap(machines.machine(named:)) ?? machines.thisMac
    }

    /// The label after the automation's name in the tree: its server, none for this Mac.
    package func label(of slug: String) -> MachineSummary? {
        let machine = machine(of: slug)
        return machine.kind == .server ? machine : nil
    }

    /// True when the automation cannot be changed now: its machine does not answer, or it is on its way.
    package func isReadOnly(_ slug: String) -> Bool {
        moving[slug] != nil || !machine(of: slug).health.isReachable
    }

    /// The words under Where to run.
    package func runsNote(of slug: String) -> String {
        let machine = machine(of: slug)
        if machine.kind == .thisMac {
            return "Runs on this Mac, also while Drakkar is closed. Needs the Mac on and you logged in."
        }
        return "Runs on \(machine.name), also while this Mac is off. The result comes to this Inbox when Drakkar "
            + "connects."
    }

    /// The menu's note of a machine: `sign-in expired` in red, `offline since 14:02`; none while it is fine.
    package func note(of machine: MachineSummary) -> String? {
        switch machine.health {
        case .online, .connecting, .updating: nil
        case .offline, .attention, .failed: machine.health.word
        }
    }

    /// The sentence over the fields of an automation whose machine cannot run its commands, `nil` when it can.
    package func sandboxProblem(of slug: String) -> String? {
        let machine = machine(of: slug)
        guard noSandbox.contains(machine.name) else { return nil }
        return "Commands can't run on \(machine.name) without a sandbox."
    }

    /// The status line's addition while it moves: `moving to dev-1 · read-only until it's there`.
    package func movingNote(of slug: String) -> String? {
        moving[slug].map { "moving to \($0) · read-only until it's there" }
    }

    /// Where to run picked another machine: the move sheet opens; nothing changes until it is done.
    package func pick(_ name: String, for slug: String, named automation: String) {
        guard name != machine(of: slug).name, machines.machine(named: name) != nil else { return }
        guard let move = makeMove(slug, automation, name) else { return }
        move.onClose = { [weak self] in self?.sheet = nil }
        sheet = move
    }
}
