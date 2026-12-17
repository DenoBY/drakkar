#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// How Claude Code runs flows: its check calls (``ClaudeFlowChecks``), the commands its skills run as they load, and its
/// words for Settings › Flows.
package struct ClaudeFlowDialect: FlowDialect {
    package init() {}

    private static let checks = ClaudeFlowChecks()

    package func checkInput(from body: Data) -> FlowCheckInput? {
        Self.checks.checkInput(from: body)
    }

    package func reply(_ verdict: FlowVerdict, to input: FlowCheckInput) -> Data? {
        Self.checks.reply(verdict, to: input)
    }

    package func toolMatches(_ tool: String?, tools: String) -> Bool {
        Self.checks.toolMatches(tool, tools: tools)
    }

    package func handTo(role: String, message: String) -> FlowVerdict {
        Self.checks.handTo(role: role, message: message)
    }

    package var rulesLimit: Int { Self.checks.rulesLimit }

    package var reservedNames: [String] { Self.reservedNames }

    /// The prefixes Claude Code refuses in the names of plugins' skills and agents.
    package static let reservedNames = ClaudeFlowPlugin.reservedNames

    /// Each ` ```! ` block and `` !`command` `` Claude Code runs as it loads a skill.
    package func loadCommands(in text: String) -> [String] {
        ClaudeLoadCommands.commands(in: text)
    }

    package var agent: AgentKind { .claude }
    package var product: String { "Claude Code" }
    package var pluginKind: String { "Claude plugin" }
    package var pluginManifest: String { ".claude-plugin/plugin.json" }
    package var homeFolder: String { "~/.claude" }
    package var flowPlugin: String { ClaudeFlowChecks.pluginName }

    package func qualified(_ name: String, in plugin: String) -> String {
        "\(plugin):\(name)"
    }

    package func event(of moment: FlowCheckMoment) -> String {
        ClaudeFlowChecks.event(of: moment).rawName
    }

    package var sessionStartEvent: String { "SessionStart" }

    package var hookEvents: [String] {
        [
            "SessionStart", "UserPromptSubmit", "UserPromptExpansion", "PreToolUse", "PermissionRequest",
            "PermissionDenied", "PostToolUse", "PostToolUseFailure", "PostToolBatch", "Notification", "SubagentStart",
            "SubagentStop", "Stop", "StopFailure", "PreCompact", "PostCompact", "InstructionsLoaded", "ConfigChange",
            "CwdChanged", "FileChanged", "PreModelSwitch", "PostModelSwitch", "TaskCreated", "TaskCompleted",
            "TeammateIdle", "Elicitation", "ElicitationResult", "WorktreeCreate", "WorktreeRemove", "SessionEnd",
        ]
    }

    package var ownEvents: Set<String> { ["WorktreeCreate", "WorktreeRemove"] }

    package func eventPhrase(_ event: String) -> String? {
        switch event {
        case "SessionStart": "at session start"
        case "SessionEnd": "at session end"
        case "UserPromptSubmit": "on each message"
        case "PreToolUse": "before a tool"
        case "PostToolUse": "after a tool"
        case "Stop": "before finishing a reply"
        case "SubagentStop": "when a subagent finishes"
        case "PreCompact": "before compaction"
        case "Notification": "on a notification"
        default: nil
        }
    }

    package func toolWord(_ tool: String) -> String? {
        switch tool {
        case "ExitPlanMode": "approving a plan"
        case "EnterPlanMode": "entering plan mode"
        case "Edit", "Write", "MultiEdit", "NotebookEdit": "editing files"
        case "Bash": "running a command"
        case "Read": "reading a file"
        case "Glob", "Grep": "searching files"
        case "WebFetch", "WebSearch": "going to the web"
        case "Task", "Agent": "handing work to a subagent"
        case "TodoWrite": "updating the task list"
        default: nil
        }
    }

    package var fileEditTools: String { "Edit, Write" }
    package var shellTool: String { "Bash" }
    package var planApprovalTool: String { "ExitPlanMode" }

    package func splitToolPattern(_ text: String) -> (tool: String, pattern: String)? {
        ClaudeToolFilters.splitPattern(text).map { (tool: $0.0, pattern: $0.1) }
    }
}
