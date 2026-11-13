/// How much an agent may do without asking.
///
/// What the agent's own settings allow or refuse applies in every mode.
package enum AgentPermissionMode: String, Sendable, Hashable, Codable, CaseIterable {
    /// Asks before edits and commands.
    case manual
    /// Edits files and runs common file commands without asking.
    case acceptEdits
    /// A safety check reviews each action instead of the user.
    case auto
    /// Never asks: anything not already allowed is refused.
    case dontAsk
    /// Reads and proposes changes, edits nothing until approved.
    case plan
    /// Skips prompts and safety checks.
    case bypassPermissions
}
