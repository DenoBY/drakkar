import DrakkarState

/// What the machines tell Settings and ask of it.
@MainActor
package protocol MachineSettings: AnyObject {
    /// Why this Mac is kept awake now, for the line under Keep this Mac awake.
    var awake: AwakeNow? { get set }
    /// Where the connections go: the line under Settings › Connections' description.
    var connectionsSync: ConnectionsSyncFacts? { get set }
    /// Looks at a path on a server as an SSH connection's key there: why it can't be one, `nil` when it can.
    var checkMachineKey: (_ machine: String, _ path: String) async -> String? { get set }
    /// Choose… of Key on <machine>: the picker of that server's files, from the folder of the path typed, which hands
    /// the file chosen back.
    var chooseMachineFile: ((_ machine: String, _ typed: String, _ chosen: @escaping (String) -> Void) -> Void)? {
        get set
    }
    /// The machines automations run on.
    var automationMachines: AutomationMachines? { get set }
    /// Settings › Connections on `connection`, its Key on `machine` asked.
    func askMachineKey(of connection: String, on machine: String)
    /// The automation of the row `row` moved and is the row `slug` now: a selection of it stays on it.
    func automationMoved(from row: String, to slug: String)
}
