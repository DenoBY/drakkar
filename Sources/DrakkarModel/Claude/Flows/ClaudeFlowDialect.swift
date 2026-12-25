#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// How Claude Code runs flows: the commands its skills run as they load, and its words for Settings › Flows.
package struct ClaudeFlowDialect: FlowDialect {
    package init() {}

    /// Claude Code keeps hook context small, so longer rules are cut.
    package var rulesLimit: Int { 10_000 }

    /// `systemMessage` is shown to the user and decides nothing.
    package func hookNotice(_ text: String) -> Data? {
        try? JSONEncoder().encode(["systemMessage": text])
    }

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
    package var flowPlugin: String { ClaudeFlowPlugin.pluginName }

    package func qualified(_ name: String, in plugin: String) -> String {
        "\(plugin):\(name)"
    }

    package func event(of moment: FlowCheckMoment) -> String {
        ClaudeFlowHooks.event(of: moment).rawName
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
