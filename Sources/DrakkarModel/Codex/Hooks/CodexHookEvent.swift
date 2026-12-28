#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A Codex hook event delivered to Drakkar, decoded from the hook's JSON input.
package struct CodexHookEvent: Sendable, Hashable {
    package enum Name: String, Sendable, Hashable {
        case sessionStart = "SessionStart"
        case sessionEnd = "SessionEnd"
        case userPromptSubmit = "UserPromptSubmit"
        case preToolUse = "PreToolUse"
        case postToolUse = "PostToolUse"
        case permissionRequest = "PermissionRequest"
        case postModelRequest = "PostModelRequest"
        case stop = "Stop"
        case interrupt = "Interrupt"
        case subagentStart = "SubagentStart"
        case subagentStop = "SubagentStop"
        /// Any event Drakkar does not know.
        case other
    }

    package var name: Name
    /// The conversation of the main agent, for an event of its subagent too.
    package var sessionID: String
    /// The Drakkar pane the agent runs in; the hook sender adds it, not Codex.
    package var agentID: String?
    /// The subagent that fired the event, by the id of its own thread; `nil` for the main agent.
    package var subagentID: String?
    package var cwd: URL?
    package var model: String?
    package var turnID: String?
    package var toolName: String?
    package var toolUseID: String?
    /// The shell command of `Bash`.
    package var command: String?
    /// The files an `apply_patch` touches, as the patch spells them.
    package var patchedFiles: [String] = []
    package var questions: [String] = []
    package var questionInput: [JSONValue] = []
    /// Why the session started: `startup`, `resume`, `clear`, `compact`.
    package var source: String?
    package var prompt: String?
    package var lastAssistantMessage: String?
    /// How a model request ended: `completed` or `failed`.
    package var status: String?
    /// Why a model request failed, in words for the user.
    package var error: String?
    package var contextTokens: Int?
    /// When the hook came; the decoder leaves it `nil`.
    package var receivedAt: Date?

    /// The thread that fired the event: the subagent's or the session's own.
    package var threadID: String { subagentID ?? sessionID }

    /// Decodes a hook's input; a field of an unexpected type is dropped.
    ///
    /// - Throws: `CodexHookEventError` when the data is not JSON, has no event name, or its session id is missing or
    ///   not a UUID.
    package init(json data: Data, agentID: String? = nil) throws(CodexHookEventError) {
        guard let raw = JSONDecoder.decodeLine(Raw.self, from: data) else { throw .invalidJSON }
        guard let name = raw.fields["hook_event_name"], !name.isEmpty else { throw .missingField("hook_event_name") }
        guard let sessionID = raw.fields["session_id"], !sessionID.isEmpty else { throw .missingField("session_id") }
        // Any command of the agent can post a hook, and the id ends up after `resume`: only a real id is one.
        guard UUID(uuidString: sessionID) != nil else { throw .invalidField("session_id") }
        self.name = Name(rawValue: name) ?? .other
        self.sessionID = sessionID
        self.agentID = agentID
        subagentID = raw.fields["agent_id"]
        cwd = raw.fields["cwd"].flatMap { URL(absolutePath: $0, isDirectory: true) }
        model = raw.fields["model"]
        turnID = raw.fields["turn_id"]
        toolName = raw.fields["tool_name"]
        toolUseID = raw.fields["tool_use_id"]
        switch toolName {
        case CodexTools.shell: command = raw.toolCommand
        case CodexTools.patch: patchedFiles = raw.toolCommand.map(CodexPatch.files) ?? []
        default: break
        }
        source = raw.fields["source"]
        questionInput = raw.questions
        questions = raw.questions.compactMap { $0["title"]?.stringValue ?? $0["question"]?.stringValue }
        prompt = raw.fields["prompt"]
        lastAssistantMessage = raw.fields["last_assistant_message"]
        status = raw.fields["status"]
        error = raw.fields["error"]
        // A review runs in a thread of its own and is no subagent by its fields.
        let isOwnRequest = raw.fields["kind"] == "sampling" && raw.fields["thread_id"] == sessionID
        contextTokens = isOwnRequest && status == "completed" ? raw.requestTokens : nil
    }

    private struct Raw: Decodable {
        /// The top-level fields that are strings.
        var fields: [String: String] = [:]
        /// `tool_input.command`: a shell command or the text of a patch.
        var toolCommand: String?
        var questions: [JSONValue] = []
        var requestTokens: Int?

        init(from decoder: any Decoder) throws {
            let input = try decoder.container(keyedBy: AnyKey.self)
            for key in input.allKeys {
                if let value = input.lenient(String.self, key.stringValue) { fields[key.stringValue] = value }
            }
            let tool = try? input.nestedContainer(keyedBy: AnyKey.self, forKey: AnyKey("tool_input"))
            toolCommand = tool?.lenient(String.self, "command")
            let tokens = try? input.nestedContainer(keyedBy: AnyKey.self, forKey: AnyKey("token_usage"))
            requestTokens = tokens?.lenient(Int.self, "total_tokens")
            questions = tool?.lenient([JSONValue].self, "questions") ?? []
        }
    }
}

/// A hook input from Codex that Drakkar could not read.
package enum CodexHookEventError: Error, Sendable, Hashable {
    case invalidJSON
    case missingField(String)
    /// A field with a value Drakkar does not take, such as a session id that is not a UUID.
    case invalidField(String)
}
