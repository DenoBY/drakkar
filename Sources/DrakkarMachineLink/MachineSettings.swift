import DrakkarState

/// What the machines tell Settings and ask of it.
@MainActor
package protocol MachineSettings: AnyObject {
    /// Why this Mac is kept awake now, for the line under Keep this Mac awake.
    var awake: AwakeNow? { get set }
    /// Where the connections go: the line under Settings › Connections' description.
    var connectionsSync: ConnectionsSyncFacts? { get set }
    /// Looks at a path on a server as an SSH connection's key there.
    var machineKeys: (any MachineKeyChecking)? { get set }
    /// Choose… of Key on <machine>: the picker of that server's files.
    var machineFiles: (any MachineFilePicking)? { get set }
    /// The machines automations run on.
    var automationMachines: AutomationMachines? { get set }
    /// Settings › Connections on `connection`, its Key on `machine` asked.
    func askMachineKey(of connection: String, on machine: String)
    /// The automation of the row `row` moved and is the row `slug` now: a selection of it stays on it.
    func automationMoved(from row: String, to slug: String)
}
