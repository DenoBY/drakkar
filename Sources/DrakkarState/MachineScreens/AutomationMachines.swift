import DrakkarModel
import Foundation
import Observation

/// What Where to run asks of the machines and of Settings.
@MainActor
package protocol AutomationMachinesDelegate: AnyObject {
    /// Set key… of an automation held for want of a key: Key on <machine> of the connection in Settings › Connections.
    func setKey(of connection: String, on machine: String)
    /// Makes the move of an automation to another machine.
    ///
    /// - Parameters:
    ///   - slug: The automation's row.
    ///   - name: Its name.
    ///   - machine: The machine it moves to.
    ///   - closed: Runs once the move's sheet should go.
    /// - Returns: The move's sheet; `nil` while it cannot be measured.
    func move(_ slug: String, named name: String, to machine: String, closed: @escaping () -> Void)
        -> MoveAutomationModel?
    /// Why an automation, its slug and name, can't move now, known before a move: a run of it goes on, or its question
    /// waits in the Inbox; `nil` when nothing stops it.
    func refusal(of slug: String, named name: String) -> AutomationMoveProblem?
}

/// The machines automations run on: Where to run, the label in the tree, the move to another machine, the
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
    package var noUserNamespaces: Set<String> = []
    /// The SSH connection each automation on a server takes that has no key on that server, by its slug: it is held
    /// there until one is set.
    package var keyless: [String: String] = [:]
    /// The move sheet open over Settings.
    package var sheet: MoveAutomationModel?
    /// Why the last move asked of an automation did not happen, under its Where to run.
    package var problem: AutomationMoveProblem?
    @ObservationIgnored private weak var delegate: (any AutomationMachinesDelegate)?

    package init(machines: MachinesModel, delegate: any AutomationMachinesDelegate) {
        self.machines = machines
        self.delegate = delegate
    }

    /// Set key… of an automation held for want of a key on its machine.
    package func setKey(of connection: String, on machine: String) {
        delegate?.setKey(of: connection, on: machine)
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
    ///
    /// - Parameters:
    ///   - slug: The automation's row.
    ///   - mode: When this Mac's automations run by their schedule.
    /// - Returns: The words.
    package func runsNote(of slug: String, mode: AutomationRunMode) -> String {
        let machine = machine(of: slug)
        if machine.kind == .thisMac {
            return switch mode {
            case .always: "Runs on this Mac, also while Drakkar is closed. Needs the Mac on and you logged in."
            case .whileOpen: "Runs on this Mac while Drakkar is open."
            case .off: "Runs on this Mac, only with Run now: the schedule is off for all automations."
            }
        }
        let runs =
            machines.details[machine.name]?.noSystemd == true
            ? Self.withoutSystemd(on: machine.name) : "Runs on \(machine.name), also while this Mac is off."
        return runs + " The result comes to this Inbox when Drakkar connects."
    }

    /// What runs on a server without systemd: its host does not outlive a reboot or the logout, and its automations
    /// wait for this Mac after one.
    package static func withoutSystemd(on machine: String) -> String {
        "Runs only while drakkar-host is up: no systemd on \(machine)."
    }

    /// The menu's note of a machine: `sign-in expired` in red, `offline since 14:02`; none while it is fine, or
    /// lacks only the sandbox, which the strip over the fields tells.
    package func note(of machine: MachineSummary) -> String? {
        switch machine.health {
        case .online, .connecting, .updating, .attention(.noSandbox): nil
        case .offline, .attention, .failed: machine.health.word
        }
    }

    /// The sentence over the fields of an automation whose machine cannot run its commands, `nil` when it can or the
    /// automation runs none.
    ///
    /// - Parameters:
    ///   - slug: The automation's row.
    ///   - agent: The agent of its runs, some of which bring a sandbox of their own.
    ///   - runsCommands: Whether its agent may run commands: one without them runs without a sandbox.
    /// - Returns: The sentence.
    package func sandboxProblem(of slug: String, agent: AgentKind, runsCommands: Bool) -> String? {
        let machine = machine(of: slug)
        let bringsSandbox = agent.definition?.bringsSandbox == true
        guard bringsSandbox || runsCommands, (bringsSandbox ? noUserNamespaces : noSandbox).contains(machine.name)
        else { return nil }
        return "Commands can't run on \(machine.name) without a sandbox."
    }

    /// The sentence over the fields of an automation held on its server for want of an SSH key there, `nil` when it
    /// is not.
    package func keyProblem(of slug: String) -> (connection: String, sentence: String)? {
        let machine = machine(of: slug)
        guard machine.kind == .server, let connection = keyless[slug] else { return nil }
        return (connection, "\(connection) is an SSH connection with no key on \(machine.name).")
    }

    /// Where to run picked another machine: the move sheet opens, or the box under the field says why it can't move
    /// now; nothing changes until the move is done.
    package func pick(_ name: String, for slug: String, named automation: String) {
        problem = nil
        guard name != machine(of: slug).name, machines.machine(named: name) != nil else { return }
        guard let delegate else { return }
        if let refused = delegate.refusal(of: slug, named: automation) {
            problem = refused
            return
        }
        let move = delegate.move(slug, named: automation, to: name) { [weak self] in self?.sheet = nil }
        guard let move else { return }
        sheet = move
    }

    /// The box under Where to run of `slug`, `nil` without one.
    package func problem(of slug: String) -> AutomationMoveProblem? {
        problem?.slug == slug ? problem : nil
    }

    /// Another automation opened: the box of the one before goes.
    package func leave(_ slug: String) {
        if problem?.slug == slug { problem = nil }
    }
}

/// Why an automation did not move, in the red box under its Where to run: the reason, and what to do when there is
/// something.
package struct AutomationMoveProblem: Hashable, Sendable {
    /// The automation's row.
    package var slug: String
    package var reason: String
    package var whatToDo: String?

    package init(slug: String, reason: String, whatToDo: String? = nil) {
        self.slug = slug
        self.reason = reason
        self.whatToDo = whatToDo
    }

    /// The box of a run under way: `<name> runs now.` and `Move it when the run ends.`.
    package static func runsNow(_ slug: String, name: String) -> Self {
        .init(slug: slug, reason: "\(name) runs now.", whatToDo: "Move it when the run ends.")
    }

    /// The box of a question in the Inbox: `<name> waits for an answer in the Inbox.` and `Answer it, then move.`.
    package static func waitsForAnswer(_ slug: String, name: String) -> Self {
        .init(slug: slug, reason: "\(name) waits for an answer in the Inbox.", whatToDo: "Answer it, then move.")
    }

    /// The box of a name taken there: `dev-1 already has an automation named <name>.`.
    package static func exists(_ slug: String, name: String, on machine: String) -> Self {
        .init(slug: slug, reason: "\(machine) already has an automation named \(name).")
    }

    /// The box of a change on the way: `<name> changed while it moved.` and `Try again.`.
    package static func changed(_ slug: String, name: String) -> Self {
        .init(slug: slug, reason: "\(name) changed while it moved.", whatToDo: "Try again.")
    }

    /// The box of a package too large: `<name> is too large to move (over 64 MB of data).`.
    package static func tooLarge(_ slug: String, name: String) -> Self {
        .init(slug: slug, reason: "\(name) is too large to move (over 64 MB of data).")
    }
}
