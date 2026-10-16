import Foundation

/// What a flow check needs from the JSON input Claude Code posts to a hook.
///
/// Read leniently: a missing or mistyped field is `nil` (or `false`), unknown fields are ignored,
/// so a newer Claude Code never breaks a check.
package struct FlowHookInput: Sendable, Hashable {
    /// `hook_event_name`.
    package var event: HookEvent.Name
    /// `session_id`; empty when missing.
    package var sessionID: String
    /// `agent_id`: the subagent that fired the event, `nil` for the main agent.
    package var agentID: String?
    /// `agent_type`, such as `drakkar:reviewer`; on `SubagentStop` the type of the subagent that stops.
    package var agentType: String?
    /// `stop_hook_active`: true when claude is already going on because a stop hook blocked it.
    package var stopHookActive: Bool
    package var cwd: String?
    /// `tool_name` of a tool event.
    package var toolName: String?
    /// `tool_input.file_path` of a tool event, such as the file an `Edit` changed.
    package var filePath: String?

    package init(
        event: HookEvent.Name,
        sessionID: String = "",
        agentID: String? = nil,
        agentType: String? = nil,
        stopHookActive: Bool = false,
        cwd: String? = nil,
        toolName: String? = nil,
        filePath: String? = nil
    ) {
        self.event = event
        self.sessionID = sessionID
        self.agentID = agentID
        self.agentType = agentType
        self.stopHookActive = stopHookActive
        self.cwd = cwd
        self.toolName = toolName
        self.filePath = filePath
    }

    /// Reads a hook's JSON input; fails when the body is not a JSON object with a `hook_event_name`.
    ///
    /// - Parameter json: The POST body Claude Code sent.
    package init?(json: Data) {
        guard let object = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any],
            let name = object["hook_event_name"] as? String, !name.isEmpty
        else { return nil }
        let tool = object["tool_input"] as? [String: Any]
        self.init(
            event: HookEvent.Name(name),
            sessionID: object["session_id"] as? String ?? "",
            agentID: Self.text(object["agent_id"]),
            agentType: Self.text(object["agent_type"]),
            stopHookActive: object["stop_hook_active"] as? Bool ?? false,
            cwd: Self.text(object["cwd"]),
            toolName: Self.text(object["tool_name"]),
            filePath: Self.text(tool?["file_path"])
        )
    }

    private static func text(_ value: Any?) -> String? {
        guard let string = value as? String, !string.isEmpty else { return nil }
        return string
    }
}
