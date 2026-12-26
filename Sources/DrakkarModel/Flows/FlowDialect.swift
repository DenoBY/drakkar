#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// How one agent's part of a flow is packed: what its folder holds, what a start loads of it, and what of it runs
/// commands.
///
/// The agent's adapter supplies it; the flow model and the page know only this, and no list of its events, tools or
/// keys: those grow without Drakkar.
package protocol FlowDialect: FlowLoadCommands {
    /// The longest Always rules block a starting session gets.
    var rulesLimit: Int { get }

    /// Words the agent keeps for its own skills and agents: no name in its plugins is one or starts with
    /// `<word>-`.
    var reservedNames: [String] { get }

    /// How a command of a hook names the folder of the hook `name`, wherever the agent loads the flow from.
    func hookFolder(_ name: String) -> String

    /// What the agent loads of `flow`, whose lines that may not run are already off: the files of its folder, by path
    /// in it.
    func files(of flow: Flow, log: DrakkarLog?) -> [String: FlowPluginFile]
}
