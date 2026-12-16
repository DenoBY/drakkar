#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// How one agent asks a flow line's check and reads the answer: the shape of its check calls and replies.
///
/// A host's runner of checks knows only this, so the agent's adapter on any machine supplies it.
package protocol FlowCheckDialect: Sendable {
    /// Reads the body of a check call; `nil` when it is not one or comes at no moment a line runs at.
    func checkInput(from body: Data) -> FlowCheckInput?

    /// Returns the reply to a check call that says `verdict`.
    ///
    /// - Returns: The reply body, `nil` for an empty reply that changes nothing.
    func reply(_ verdict: FlowVerdict, to input: FlowCheckInput) -> Data?

    /// Whether a call of `tool` is one an around-tools check on `tools` (as the user wrote them) runs for.
    func toolMatches(_ tool: String?, tools: String) -> Bool

    /// Holds the finish and asks the agent to hand the reply's changes to the role line `role`.
    ///
    /// - Parameters:
    ///   - role: The role line's id.
    ///   - message: What to ask the role, empty for nothing more.
    /// - Returns: A block with the request to run the role.
    func handTo(role: String, message: String) -> FlowVerdict

    /// The longest Always rules block a starting session gets.
    var rulesLimit: Int { get }
}

/// How one agent runs flows: the shape of its check calls and replies, what its skills run as they
/// load, and the words Settings › Flows uses for its events, tools and plugins.
///
/// The agent's adapter supplies it; the flow model and the page know only this.
package protocol FlowDialect: FlowLoadCommands, FlowCheckDialect {

    /// Words the agent keeps for its own skills and agents: no name in its plugins is one or starts with
    /// `<word>-`.
    var reservedNames: [String] { get }

    /// The agent that speaks this dialect.
    var agent: AgentKind { get }
    /// The agent's program as people know it, such as the name of its CLI product.
    var product: String { get }
    /// What its plugins are called in menus.
    var pluginKind: String { get }
    /// Where a plugin keeps its manifest, inside the plugin's folder.
    var pluginManifest: String { get }
    /// The user's folder of the agent's own agents and skills, as shown.
    var homeFolder: String { get }
    /// The name of the plugin a flow is built into.
    var flowPlugin: String { get }

    /// The full name of a skill or agent `name` of `plugin`, as the agent calls it.
    func qualified(_ name: String, in plugin: String) -> String

    /// The agent's event for `moment`.
    func event(of moment: FlowCheckMoment) -> String
    /// The event a session starts with, where Always rules go.
    var sessionStartEvent: String { get }
    /// Every event an other-hook line can run at, in the order the menu lists them.
    var hookEvents: [String] { get }
    /// Events Drakkar hooks itself to run workspaces; another hook there would fight it.
    var ownEvents: Set<String> { get }
    /// An event in plain words, such as `at session end`; `nil` for one without.
    func eventPhrase(_ event: String) -> String?

    /// What the agent does with `tool` in plain words, `nil` for a tool without.
    func toolWord(_ tool: String) -> String?
    /// The tools that edit files, as a check's tools name them: what a new check before tool runs for.
    var fileEditTools: String { get }
    /// The tool that runs a shell command: its pattern is a command.
    var shellTool: String { get }
    /// The tool the agent calls to have its plan approved.
    var planApprovalTool: String { get }
    /// `Tool: pattern` or `Tool(pattern)` split in two; `nil` for a plain tool name.
    func splitToolPattern(_ text: String) -> (tool: String, pattern: String)?
}
