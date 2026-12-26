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
    /// The longest Always rules block a starting session gets, in characters; `nil` for an agent that takes any.
    var rulesLimit: Int? { get }

    /// Words the agent keeps for its own skills and agents: no name in its plugins is one or starts with
    /// `<word>-`.
    var reservedNames: [String] { get }

    var subagentFileExtension: String { get }

    func blankSubagent(named name: String) -> String

    /// The file `text` of a subagent whose own name follows its file's, from `old` to `name`; as it is when it says
    /// another.
    func subagent(_ text: String, renamedFrom old: String, to name: String) -> String

    /// How a command of a hook names the folder of the hook `name`, wherever the agent loads the flow from.
    func hookFolder(_ name: String) -> String

    /// What the agent loads of `flow`, whose lines that may not run are already off: the files of its folder, by path
    /// in it.
    func files(of flow: Flow, log: DrakkarLog?) -> [String: FlowPluginFile]
}

extension FlowDialect {
    package var subagentFileExtension: String { "md" }

    package func blankSubagent(named name: String) -> String { "---\nname: \(name)\ndescription: \n---\n" }

    package func subagent(_ text: String, renamedFrom old: String, to name: String) -> String {
        Frontmatter.renamed(text, from: old, to: name)
    }
}
