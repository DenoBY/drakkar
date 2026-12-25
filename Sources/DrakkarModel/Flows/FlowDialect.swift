#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// How one agent loads a flow: what its files run as they load, what its session takes, and the names it keeps.
///
/// The agent's adapter supplies it; the flow model and the page know only this, and no list of its events, tools or
/// keys: those grow without Drakkar.
package protocol FlowDialect: FlowLoadCommands {
    /// The agent that speaks this dialect.
    var agent: AgentKind { get }

    /// The longest Always rules block a starting session gets.
    var rulesLimit: Int { get }

    /// The answer to an `http` hook that shows the user `text` and lets the agent go on.
    func hookNotice(_ text: String) -> Data?

    /// Words the agent keeps for its own skills and agents: no name in its plugins is one or starts with
    /// `<word>-`.
    var reservedNames: [String] { get }

    /// How a command of a hook names the folder of the hook `name`, wherever the agent loads the flow from.
    func hookFolder(_ name: String) -> String
}
