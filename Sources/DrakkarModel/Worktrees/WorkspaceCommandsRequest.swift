#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

package typealias WorkspaceCommandsRequest = AgentRequest<WorkspaceCommandsChange>

package struct WorkspaceCommandsChange: AgentRequestChange {
    /// The project's entry holds its one request, so nothing else names it.
    package enum Subject: Sendable, Hashable {
        case commands
    }

    package typealias Command = PendingWorkspaceCommands.Command

    /// The new text of each command it changes, normalized, `.clear` for one it takes away.
    package private(set) var edits: [Command: WorkspaceConfigChange<String>]

    package var subject: Subject { .commands }

    package init?(_ edits: [Command: WorkspaceConfigChange<String>]) {
        let edits = edits.filter { $0.value != .unchanged }
        guard !edits.isEmpty else { return nil }
        self.edits = edits
    }

    /// What an agent asks for once it sent `sent` over the commands `working`: what `waiting` asked for already stays,
    /// but for a command sent back with its working text.
    package static func asking(
        _ sent: [Command: WorkspaceConfigChange<String>],
        over working: WorkspaceCommands,
        besides waiting: WorkspaceCommandsChange?
    ) -> WorkspaceCommandsChange? {
        var edits = waiting?.edits ?? [:]
        for (command, change) in sent where change != .unchanged {
            let text = WorkspaceConfig.normalizedCommand(change.applied(to: nil))
            let isBack = text == WorkspaceConfig.normalizedCommand(working.text(of: command))
            edits[command] = isBack ? nil : text.map { .set($0) } ?? .clear
        }
        return WorkspaceCommandsChange(edits)
    }

    package func without(_ commands: Set<Command>) -> WorkspaceCommandsChange? {
        WorkspaceCommandsChange(edits.filter { !commands.contains($0.key) })
    }
}

extension WorkspaceConfigChange {
    package func applied(to current: Value?) -> Value? {
        switch self {
        case .unchanged: current
        case .set(let value): value
        case .clear: nil
        }
    }
}

extension WorkspaceCommands {
    package func text(of command: PendingWorkspaceCommands.Command) -> String? {
        command.pick(setup: setup, teardown: teardown, fullSetup: fullSetup)
    }

    package mutating func set(_ command: PendingWorkspaceCommands.Command, to text: String?) {
        switch command {
        case .setup: setup = text
        case .teardown: teardown = text
        case .fullSetup: fullSetup = text
        }
    }

    package func hasTexts(of other: WorkspaceCommands) -> Bool {
        setup == other.setup && teardown == other.teardown && fullSetup == other.fullSetup
    }
}

/// An agent's request beside the commands that work now, as the box shows it: Allow makes exactly this.
package struct AskedWorkspaceCommands: Sendable, Hashable {
    package typealias Command = PendingWorkspaceCommands.Command

    package let request: WorkspaceCommandsRequest
    /// The commands that work until Allow, with the fingerprints of `.drakkar/workspace/`.
    package let working: WorkspaceCommands
    package let commands: WorkspaceCommands
    /// The commands the request still changes: one that got the asked text another way no longer waits.
    package let changed: Set<Command>

    package init?(_ request: WorkspaceCommandsRequest, over working: WorkspaceCommands) {
        var commands = working
        var changed: Set<Command> = []
        for (command, edit) in request.change.edits {
            let text = edit.applied(to: nil)
            guard text != WorkspaceConfig.normalizedCommand(working.text(of: command)) else { continue }
            commands.set(command, to: text)
            changed.insert(command)
        }
        guard !changed.isEmpty else { return nil }
        self.request = request
        self.working = working
        self.commands = commands
        self.changed = changed
    }

    package var added: Set<Command> {
        changed.filter { WorkspaceConfig.normalizedCommand(working.text(of: $0)) == nil }
    }

    /// True when any command gets a text; a removal alone brings nothing new to run.
    package var hasNewText: Bool { changed.contains { commands.text(of: $0) != nil } }

    package var verb: AgentRequestVerb {
        if added == changed { return .add }
        return hasNewText ? .change : .remove
    }

    /// The request with its new texts alone: what "Run this setup?" shows and answers, as a command that goes is not
    /// among those it lists; `nil` when it only takes away.
    package var withoutRemovals: AskedWorkspaceCommands? {
        request.change.without(changed.filter { commands.text(of: $0) == nil }).flatMap {
            AskedWorkspaceCommands(WorkspaceCommandsRequest(id: request.id, by: request.author, $0), over: working)
        }
    }

    /// The start of `command` the request adds, which asks "Run this setup?"; `nil` for one that works already, and
    /// for a teardown: with none before, a deleted workspace has nothing to run.
    package func start(_ command: Command) -> WorkspaceCommandStart? {
        guard command != .teardown, added.contains(command), let text = commands.text(of: command) else { return nil }
        return WorkspaceCommandStart(
            text: text,
            approvable: withoutRemovals?.commands,
            origin: .agent(request.author.agent),
            request: request.id
        )
    }
}

package struct WorkspaceCommandStart: Sendable, Hashable {
    package var text: String
    /// The commands that must be in ``ProjectPreferences/approvedCommands``; `nil` for the user's own.
    package var approvable: WorkspaceCommands?
    package var origin: SetupOrigin
    /// The agent's request that adds it: it never runs while the request waits, even as a text approved before.
    package var request: UUID?

    package init(text: String, approvable: WorkspaceCommands?, origin: SetupOrigin, request: UUID? = nil) {
        self.text = text
        self.approvable = approvable
        self.origin = origin
        self.request = request
    }

    package func isAllowed(by preferences: ProjectPreferences) -> Bool {
        guard let approvable else { return true }
        return request == nil && preferences.approvedCommands.contains(approvable)
    }

    package func isSkipped(by preferences: ProjectPreferences) -> Bool {
        approvable.map(preferences.skippedCommands.contains) ?? false
    }

    package func approvalNeeded(by preferences: ProjectPreferences) -> SetupOutcome? {
        guard let approvable, !isAllowed(by: preferences) else { return nil }
        return .needsApproval(command: text, commands: approvable, origin: origin)
    }
}

extension ProjectPreferences {
    /// Takes out of an agent's request each of `commands` that now has the text it asks for in `texts`: it must not
    /// come back once the user changes that text again.
    package mutating func dropRequested(_ commands: Set<WorkspaceCommandsChange.Command>, in texts: WorkspaceCommands) {
        guard let request = commandsRequest else { return }
        let met = commands.filter { command in
            request.change.edits[command].map { $0.applied(to: nil) == texts.text(of: command) } ?? false
        }
        commandsRequest = request.change.without(met).map {
            WorkspaceCommandsRequest(id: request.id, by: request.author, $0)
        }
    }

    /// Makes a request of the commands Drakkar 0.8.0 and before kept as an agent's in ``pendingCommands``.
    ///
    /// Those the user allowed with "Run this setup?" as they are now become the project's. With `workspace.json` a new
    /// text is in the file already and keeps waiting there; only what waits to go from it is a request.
    ///
    /// - Parameters:
    ///   - files: The project's files of workspace settings, as its host read them.
    ///   - settings: The settings `files` and these preferences make.
    package mutating func takeOldAgentCommands(
        files: WorkspaceSettingsFiles,
        settings: ProjectWorkspaceSettings
    ) {
        guard let pending = pendingCommands, files.configReadFailure == nil else { return }
        var byAgent = pending.waiting.filter { pending.author(of: $0) != .projectFile }
        guard !byAgent.isEmpty, case .agent(let agent) = pending.by else { return }
        if files.config != nil {
            guard case .repository(let file) = settings.commandSource else { return }
            let removed = byAgent.filter(pending.removes)
            byAgent = removed.filter {
                let text = WorkspaceConfig.normalizedCommand(file.text(of: $0))
                return text != nil && text == pending.removedText(of: $0)
            }
            pendingCommands = pending.without(removed)
        } else {
            if case .awaitingAllow(let commands, _) = settings.commandSource, approvedCommands.contains(commands),
                byAgent == pending.waiting
            {
                setupCommand = commands.setup
                teardownCommand = commands.teardown
                fullSetupCommand = commands.fullSetup
                commandsCheckScripts = true
                byAgent = byAgent.filter(pending.removes)
            }
            pendingCommands = pending.without(pending.waiting.filter { pending.author(of: $0) != .projectFile })
        }
        var edits = commandsRequest?.change.edits ?? [:]
        for command in byAgent where edits[command] == nil {
            let text = WorkspaceConfig.normalizedCommand(pending.command(command, else: nil))
            edits[command] = text.map { .set($0) } ?? .clear
        }
        guard let change = WorkspaceCommandsChange(edits), change != commandsRequest?.change else { return }
        let author = commandsRequest?.author ?? AgentChangeAuthor(agent: agent, place: "", savedAt: .distantPast)
        commandsRequest = WorkspaceCommandsRequest(by: author, change)
    }
}
