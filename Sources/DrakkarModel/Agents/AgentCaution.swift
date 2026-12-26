/// What an agent runs without in its tab while it works, which the user has to know: the strip under its terminal
/// tells it until the agent starts again.
package enum AgentCaution: String, Codable, Hashable, Sendable {
    /// The agent didn't accept Drakkar's hooks: the flow's checks don't run, and its status is not told.
    case hooksRefused
}
