import Foundation

/// A Claude Code hook event delivered to Drakkar.
package struct HookEvent: Sendable, Hashable {
    /// Hook event name, e.g. `Stop` or `PermissionRequest`.
    package var name: String
    package var sessionID: String
    /// The Drakkar pane the agent runs in, from `DRAKKAR_AGENT_ID`.
    package var agentID: String?
    package var cwd: URL?
    package var transcript: URL?
    /// Extra fields that depend on the event, kept as raw JSON values.
    package var fields: [String: String]

    package init(
        name: String,
        sessionID: String,
        agentID: String? = nil,
        cwd: URL? = nil,
        transcript: URL? = nil,
        fields: [String: String] = [:]
    ) {
        self.name = name
        self.sessionID = sessionID
        self.agentID = agentID
        self.cwd = cwd
        self.transcript = transcript
        self.fields = fields
    }
}
