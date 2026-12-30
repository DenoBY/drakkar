#if DEBUG
import AppKit
import DrakkarState
import DrakkarUI
import Foundation

/// Settings with servers (`DRAKKAR_HARNESS=app`):
/// settings-automations-where (Morning logs on dev-1), -where-menu (its Where to run open), -where-move (the move of
/// Weekly prices to dev-1), -where-running (it runs now: refused before the move), -where-moving (the move under way),
/// -where-moveerr (it failed), -where-exists (dev-1 refused: the name is taken), -where-noplace (to dev-2, which lacks
/// the project), -where-offline (Chat requests on home-server, offline), -where-nosandbox (Morning logs on dev-1
/// without a sandbox), -where-nosystemd (Morning logs on dev-1, which has no systemd), -where-nosync (the move of
/// Weekly prices, which uses connections, to dev-1, whose sync is off);
/// settings-connections-sync (synced to dev-1, dev-2 and home-server offline), -syncfail, -sync-leftout (STRIPE_KEY of
/// sundial not on dev-1), -sync-leftout2 (and SENTRY_DSN of backend not on dev-2), -syncfail-leftout;
/// settings-general-awake (2 agents keep this Mac awake), -awake-idle (3 agents work on dev-1 only, no battery), -awake-battery (2 agents work, off on battery), -awake-off (the
/// switch off).
@MainActor
enum RemoteSettingsHarness {
    private static let morning = "morning-logs"
    private static let prices = "weekly-prices"
    private static let chats = "chat-requests"
    /// The sample moves of the state shown, which its Where to run holds weakly.
    private static var moves: SampleAutomationMoves?

    /// True for a state of this harness.
    static func covers(_ state: String) -> Bool {
        state.hasPrefix("settings-automations-where") || state.hasPrefix("settings-connections-sync")
            || state.hasPrefix("settings-general-awake")
    }

    /// Gives Settings the sample machines the state needs.
    static func install(_ state: String, in model: SettingsModel) {
        guard covers(state) else { return }
        let machines = MachinesHarnessFixture.machines(for: "remote", projects: URL(filePath: "/"))
        if state.hasPrefix("settings-general-awake") {
            model.awake =
                switch state {
                case "settings-general-awake-idle":
                    AwakeNow(holding: false, agents: 0, serverAgents: [("dev-1", 3)])
                case "settings-general-awake-battery":
                    AwakeNow(holding: false, agents: 2, hasBattery: true, sleepsOnBattery: true)
                default: AwakeNow(holding: true, agents: 2, hasBattery: true)
                }
        }
        if state.hasPrefix("settings-connections-sync") {
            let leftOut: [ConnectionsSyncFacts.LeftOut] =
                switch state {
                case "settings-connections-sync-leftout":
                    [.init(machine: "dev-1", connection: "STRIPE_KEY", project: "sundial")]
                case "settings-connections-sync-leftout2", "settings-connections-syncfail-leftout":
                    [
                        .init(machine: "dev-1", connection: "STRIPE_KEY", project: "sundial"),
                        .init(machine: "dev-2", connection: "SENTRY_DSN", project: "backend"),
                    ]
                default: []
                }
            model.connectionsSync = ConnectionsSyncFacts(
                targets: [.init("dev-1"), .init("dev-2"), .init("home-server", offlineSince: "14:02")],
                failure: state.hasPrefix("settings-connections-syncfail")
                    ? .init(machine: "dev-2", reason: "connection dropped at 14:20") : nil,
                leftOut: leftOut
            )
        }
        // Connections name the server each automation that uses them runs on.
        if state.hasPrefix("settings-automations-where") || state.hasPrefix("settings-connections-sync") {
            model.automationMachines = automations(state, machines)
        }
    }

    private static func automations(_ state: String, _ machines: MachinesModel) -> AutomationMachines {
        let sample = SampleAutomationMoves(state: state)
        moves = sample
        let machinesOf = AutomationMachines(machines: machines, delegate: sample)
        machinesOf.places = [morning: "dev-1", chats: "home-server"]
        if state == "settings-automations-where-nosandbox" { machinesOf.noSandbox = ["dev-1"] }
        if state == "settings-automations-where-nosystemd" { machines.details["dev-1"]?.noSystemd = true }
        let moves = [
            "settings-automations-where-move": "dev-1", "settings-automations-where-running": "dev-1",
            "settings-automations-where-moving": "dev-1", "settings-automations-where-moveerr": "dev-1",
            "settings-automations-where-noplace": "dev-2", "settings-automations-where-nosync": "dev-1",
        ]
        if let target = moves[state] {
            machinesOf.pick(target, for: prices, named: "Weekly prices")
            if state == "settings-automations-where-moving" {
                machinesOf.sheet?.press(.confirm)
                machinesOf.sheet?.started(.importing)
                machinesOf.moving[prices] = target
            }
            if state == "settings-automations-where-moveerr" {
                machinesOf.sheet?.press(.confirm)
                machinesOf.sheet?.failed("dev-1 disconnected during Import.")
            }
        }
        // A refusal the machine answered: the sheet went, the box stays.
        if state == "settings-automations-where-exists" {
            machinesOf.problem = .exists(prices, name: "Weekly prices", on: "dev-1")
        }
        return machinesOf
    }

    /// The automation the state selects, `nil` to keep the default.
    static func selected(in state: String) -> String? {
        switch state {
        case "settings-automations-where-offline": chats
        case _
        where state.hasPrefix("settings-automations-where-mov") || state.hasSuffix("noplace")
            || state.hasSuffix("running") || state.hasSuffix("exists") || state.hasSuffix("nosync"):
            prices
        default: nil
        }
    }

    /// The menu the state opens.
    static func menu(in state: String) -> String? {
        state == "settings-automations-where-menu" ? "automations.select.Where to run" : nil
    }
}

/// The moves of the sample automations: Weekly prices measured for its sheet, refused while it runs in the state of
/// a run under way.
@MainActor
private final class SampleAutomationMoves: AutomationMachinesDelegate {
    private let state: String

    init(state: String) {
        self.state = state
    }

    func setKey(of connection: String, on machine: String) {}

    func move(_ slug: String, named name: String, to machine: String, closed: @escaping () -> Void)
        -> MoveAutomationModel?
    {
        var facts = AutomationMoveFacts(automation: name, from: "This Mac", to: machine)
        facts.runs = 14
        facts.size = "2.3 MB"
        if machine == "dev-2" { facts.cloneProject = "drakkar" }
        if state == "settings-automations-where-nosync" { facts.blocker = .connectionsOff }
        return MoveAutomationModel(facts: facts, mover: QuietAutomations(), closed: closed)
    }

    /// A run under way is known before the move: the box under Where to run says it, and no sheet opens.
    func refusal(of slug: String, named name: String) -> AutomationMoveProblem? {
        state == "settings-automations-where-running" ? .runsNow(slug, name: name) : nil
    }
}

/// Machines that move nothing: the harness sets the stage itself.
@MainActor
private final class QuietAutomations: AutomationMoving {
    func move() {}
    func cancel() {}
    func retry() {}
    func resolve(_ blocker: MoveBlocker) {}
    func addOtherWays() {}
}
#endif
