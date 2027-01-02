#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Turns Codex's hook events into ``AgentEvent``s, in the order they came.
package struct CodexHookTranslator: Sendable {
    /// The session in the window of each pane, by the pane's id.
    ///
    /// `/new` starts another conversation in the same window with a `SessionStart` that says `startup`, and the last
    /// one's `SessionEnd` comes only when the window closes: only the session before tells it from a new window.
    private var sessions: [String: String] = [:]

    package init() {}

    /// Returns the agent event `event` tells, `nil` for one Drakkar does not follow.
    package mutating func translate(_ event: CodexHookEvent) -> AgentEvent? {
        let kind = kind(of: event)
        note(event)
        return kind.map {
            AgentEvent(
                agent: .codex,
                paneID: event.agentID,
                sessionID: event.sessionID,
                subagentID: event.subagentID,
                receivedAt: event.receivedAt,
                cwd: event.cwd,
                worktreeAdd: Self.worktreeAdd(of: event),
                workFolders: Self.workFolders(of: event),
                kind: $0
            )
        }
    }

    /// Forgets what it keeps of `session`, which ended, with or without its `SessionEnd`.
    package mutating func forget(session: String) {
        sessions = sessions.filter { $0.value != session }
    }

    private mutating func note(_ event: CodexHookEvent) {
        guard event.subagentID == nil, let pane = event.agentID else { return }
        switch event.name {
        case .sessionEnd:
            forget(session: event.sessionID)
        case .sessionStart, .userPromptSubmit:
            sessions[pane] = event.sessionID
        default:
            // The conversation before a `/new` may still work: its events do not make it the window's again.
            if sessions[pane] == nil { sessions[pane] = event.sessionID }
        }
    }

    private func kind(of event: CodexHookEvent) -> AgentEvent.Kind? {
        switch event.name {
        case .sessionStart:
            .sessionStarted(reason: startReason(of: event), title: nil)
        case .sessionEnd:
            .sessionEnded(reason: .exit)
        case .userPromptSubmit:
            .promptSubmitted(by: .user, title: nil, line: event.prompt.flatMap(TranscriptText.promptLine))
        case .preToolUse, .postToolUse:
            .working(activity: event.activity)
        case .stop:
            .turnEnded(lastMessage: event.lastAssistantMessage, work: nil)
        case .subagentStart:
            .subagentStarted
        case .subagentStop:
            .subagentEnded(work: nil, maybeInCopy: false)
        case .permissionRequest, .postModelRequest, .interrupt, .other:
            // A question, a failed turn and an interrupted one are the live source's to tell.
            nil
        }
    }

    private func startReason(of event: CodexHookEvent) -> SessionStartReason {
        switch event.source {
        case "resume": return .resume
        case "clear": return .clear
        case "compact": return .compact
        default:
            guard let last = event.agentID.flatMap({ sessions[$0] }) else { return .startup }
            return last == event.sessionID ? .startup : .clear
        }
    }

    private static func workFolders(of event: CodexHookEvent) -> [String]? {
        let folders: [String]
        switch event.name {
        case .preToolUse: folders = event.command.map { CommandFolders.worked(by: $0, in: event.cwd) } ?? []
        case .postToolUse:
            let cwd = event.cwd.map(PathKey.lexical)
            folders = Set(event.patchedFiles.compactMap { CommandFolders.file($0, in: cwd) }).sorted()
        default: return nil
        }
        return folders.isEmpty ? nil : folders
    }

    private static func worktreeAdd(of event: CodexHookEvent) -> WorktreeAddCommand? {
        guard let command = event.command, WorktreeAddCommand.matches(command) else { return nil }
        switch event.name {
        case .preToolUse: return .started
        case .postToolUse: return .ended
        default: return nil
        }
    }
}
