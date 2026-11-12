import AppKit
import DrakkarUI
import Foundation

/// Settings with servers (`DRAKKAR_HARNESS=app`):
/// settings-automations-where (Morning logs on dev-1), -where-menu (its Where to run open), -where-move (the move of
/// Weekly prices to dev-1), -where-running (the same while it runs), -where-moving (the move under way),
/// -where-moveerr (it failed), -where-noplace (to dev-2, which lacks the project), -where-offline (Chat requests on
/// home-server, offline), -where-nosandbox (Morning logs on dev-1 without a sandbox);
/// settings-connections-sync (synced to dev-1, dev-2 and home-server offline), -syncfail, -sync-leftout (STRIPE_KEY of
/// sundial not on dev-1), -sync-leftout2 (and SENTRY_DSN of backend not on dev-2), -syncfail-leftout;
/// settings-general-awake (2 agents keep this Mac awake), -awake-idle (3 agents work on dev-1 only), -awake-off (the
/// switch off).
@MainActor
enum RemoteSettingsHarness {
    private static let morning = "morning-logs"
    private static let prices = "weekly-prices"
    private static let chats = "chat-requests"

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
                state == "settings-general-awake-idle"
                ? AwakeNow(holding: false, agents: 0, serverAgents: [("dev-1", 3)])
                : AwakeNow(holding: true, agents: 2)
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
        if state.hasPrefix("settings-automations-where") { model.automationMachines = automations(state, machines) }
    }

    private static func automations(_ state: String, _ machines: MachinesModel) -> AutomationMachines {
        let machinesOf = AutomationMachines(machines: machines)
        machinesOf.places = [morning: "dev-1", chats: "home-server"]
        if state == "settings-automations-where-nosandbox" { machinesOf.noSandbox = ["dev-1"] }
        machinesOf.makeMove = { _, name, target in
            var facts = AutomationMoveFacts(automation: name, from: "This Mac", to: target)
            facts.runs = 14
            facts.size = "2.3 MB"
            if state == "settings-automations-where-running" { facts.runningSince = "14:20" }
            if target == "dev-2" { facts.cloneProject = "drakkar" }
            return MoveAutomationModel(facts: facts, mover: QuietAutomations())
        }
        let moves = [
            "settings-automations-where-move": "dev-1", "settings-automations-where-running": "dev-1",
            "settings-automations-where-moving": "dev-1", "settings-automations-where-moveerr": "dev-1",
            "settings-automations-where-noplace": "dev-2",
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
        return machinesOf
    }

    /// The automation the state selects, `nil` to keep the default.
    static func selected(in state: String) -> String? {
        switch state {
        case "settings-automations-where-offline": chats
        case _
        where state.hasPrefix("settings-automations-where-mov") || state.hasSuffix("noplace")
            || state.hasSuffix("running"):
            prices
        default: nil
        }
    }

    /// The menu the state opens.
    static func menu(in state: String) -> String? {
        state == "settings-automations-where-menu" ? "automations.select.Where to run" : nil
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
