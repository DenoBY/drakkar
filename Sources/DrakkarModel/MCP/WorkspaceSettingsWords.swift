#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What Drakkar's workspace settings tools tell an agent of a project's commands and of a workspace's runs.
///
/// The engine says it in these words for this Mac's agents and a server's; the window only for what it does itself, such
/// as a trial it could not make.
package enum WorkspaceSettingsWords {
    /// Whether a project's setup, full setup and teardown run, as the tools tell it.
    package enum Commands: Sendable, Hashable {
        /// No setup, no full setup and no teardown.
        case none
        /// Typed by the user: they run without asking.
        case usersOwn
        /// A new text someone other than the user saved waits for the user's Allow.
        case waitingForAllow
        /// The user answered "Run this setup?" with Skip.
        case skipped
        case allowed
        /// The scripts of `.drakkar/workspace/` named changed since the user allowed the commands.
        case changed([String])
        /// No Allow for these commands yet.
        case notAllowedYet

        /// Reads the state of the commands as a project's files and preferences make them.
        ///
        /// - Parameters:
        ///   - settings: The project's settings, read from its files and `preferences`.
        ///   - preferences: What the user set in Drakkar for the project, with the commands approved or skipped.
        package init(settings: ProjectWorkspaceSettings, preferences: ProjectPreferences) {
            let approvable = settings.commandSource.approvable
            let approved = approvable.map(preferences.approvedCommands.contains) ?? true
            let skipped = approvable.map(preferences.skippedCommands.contains) ?? false
            let waits = settings.awaiting?.hasNewText == true
            self.init(
                hasCommands: settings.setup != nil || settings.fullSetup != nil || settings.teardown != nil,
                isTheUsers: approvable == nil,
                waitsForNewText: waits,
                isSkipped: skipped,
                isApproved: approved,
                changedScripts: waits || approved || skipped
                    ? [] : approvable?.changedFiles(since: preferences.approvedCommands) ?? []
            )
        }

        /// Takes the state of the commands from what is known of them.
        ///
        /// - Parameters:
        ///   - hasCommands: True when the project has a setup, a full setup or a teardown.
        ///   - isTheUsers: True for the user's own commands, which run without asking.
        ///   - waitsForNewText: True while a new text waits for the user's Allow.
        ///   - isSkipped: True when the user skipped the commands.
        ///   - isApproved: True when the user approved the commands as they are now.
        ///   - changedScripts: The scripts changed since the user allowed the commands.
        package init(
            hasCommands: Bool,
            isTheUsers: Bool,
            waitsForNewText: Bool,
            isSkipped: Bool,
            isApproved: Bool,
            changedScripts: [String]
        ) {
            self =
                if !hasCommands { .none } else if isTheUsers { .usersOwn } else if waitsForNewText {
                    .waitingForAllow
                } else if isSkipped {
                    .skipped
                } else if isApproved {
                    .allowed
                } else if !changedScripts.isEmpty {
                    .changed(changedScripts)
                } else { .notAllowedYet }
        }

        /// True when the commands may run without asking the user.
        package var runsWithoutAsking: Bool {
            switch self {
            case .none, .usersOwn, .allowed: true
            case .waitingForAllow, .skipped, .changed, .notAllowedYet: false
            }
        }

        /// The state for the agent; a refusal says it after "the commands are".
        package var text: String {
            switch self {
            case .none:
                "none: no setup, no full setup and no teardown"
            case .usersOwn:
                "the user's own: they run without asking"
            case .waitingForAllow:
                "waiting for the user's Allow in Workspace settings: they do not run until then"
            case .skipped:
                "skipped: the user answered Run this setup? with Skip, so they do not run; Run setup now on a "
                    + "workspace's Setup skipped strip asks again"
            case .allowed:
                "allowed by the user: they run while .drakkar/workspace/ stays as it was allowed"
            case .changed(let scripts):
                "not allowed as they are: \(scripts.joined(separator: ", ")) changed since the user allowed them; "
                    + "they do not run until the user's Allow in Workspace settings or Run this setup?"
            case .notAllowedYet:
                "not allowed yet: Workspace settings has no Allow for this: Drakkar asks the user (Run this setup?) "
                    + "when a new workspace is made"
            }
        }
    }

    /// The command's lines on one line, as a setup's strip lists them: `uv sync, cp .env.example .env`.
    package static func summary(of command: String) -> String {
        command.split(whereSeparator: \.isNewline).map { String($0).trimming(.whitespaces) }.filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    /// The refusal of commands that do not run without asking, with how the user allows them.
    package static func notRun(_ commands: Commands) -> String {
        "Not run: the commands are \(commands.text). Tell the user; Drakkar runs only commands the user allowed."
    }

    /// The refusal of a trial of `project`, whose commands do not run without asking.
    package static func notTried(_ project: String, _ commands: Commands) -> String {
        "Not tried: \(project)'s commands are \(commands.text). Tell the user; Drakkar tries only commands the user "
            + "allowed."
    }

    /// The answer when the setup `subject` names outlasted the call's `seconds`; `onRow` when the window shows it
    /// running on the workspace's row.
    package static func stillRuns(_ subject: String, seconds: Int, onRow: Bool = true) -> String {
        let shown = onRow ? "; Drakkar shows it on the workspace's row." : "."
        return "\(subject) still runs after \(seconds) s\(shown) Call workspace_settings once it ends for its outcome "
            + "and output."
    }

    /// The answer when the trial outlasted the call's `seconds`.
    package static func trialStillRuns(seconds: Int) -> String {
        "The trial still runs after \(seconds) s: call \(WorkspaceSettingsMCPTools.tryWorkspaceSetup) again for its "
            + "outcome; it starts no second trial."
    }

    /// The answer when the trial workspace `name` was not made, for `reason`.
    package static func trialNotMade(_ name: String, _ reason: String) -> String {
        "The trial workspace \(name) was not made: \(reason)"
    }

    /// A trial's setup as its answer tells it: the run, or that no run was recorded.
    package static func trialRun(_ run: WorkspaceCommandRun?) -> JSONValue {
        run.map { .object(setupRun($0)) } ?? "no run recorded"
    }

    /// Why the trial workspace `name` stays while Drakkar's Review, which deletes it, is not ready.
    package static func reviewNotReady(_ name: String) -> String {
        "Drakkar's Review is not ready. Ask the user to delete \(name) from Review."
    }

    /// The line on how a trial workspace's teardown goes after its Delete.
    package static let trialTeardown =
        " Its teardown runs when the trash is emptied, a couple of minutes from now: workspace_settings then shows it "
        + "as the last teardown of a deleted workspace."

    /// The refusal of a trial of `project`, which has no setup.
    package static func nothingToTry(_ project: String) -> String {
        "\(project) has no setup command, so there is nothing to try. Save one with "
            + "\(WorkspaceSettingsMCPTools.saveWorkspaceSettings) first."
    }

    /// The refusal of a run in `project`, which has no such command; `full` for the full setup.
    package static func nothingToRun(_ project: String, full: Bool) -> String {
        "\(project) has no \(full ? "full setup" : "setup") command, so there is nothing to run."
    }

    /// The refusal of a setup while one runs in workspace `id`; `full` when it is the full setup.
    package static func alreadyRunning(_ id: String, full: Bool) -> String {
        full
            ? "\(id)'s full setup is already running; call workspace_settings once it ends."
            : "\(id)'s setup or teardown is already running; call workspace_settings once it ends."
    }

    /// The refusal of a setup of workspace `id`, which is still being made: its setup runs as part of that.
    package static func stillCreating(_ id: String) -> String {
        "\(id) is still being created; its setup runs as part of that."
    }

    /// The refusal of a setup of workspace `id`, which is being deleted.
    package static func beingDeleted(_ id: String) -> String {
        "\(id) is being deleted, so its setup does not run."
    }

    /// The refusal of a setup of the agent's copy `name`.
    package static func agentCopy(_ name: String) -> String {
        "\(name) is an agent's copy: agent copies get the copy list but never run setup."
    }

    /// The answer when workspace `id` went away while its setup ran, or before it started; `full` for its full setup.
    package static func wentAway(_ id: String, full: Bool) -> String {
        "\(id) went away while its \(full ? "full setup" : "setup") ran."
    }

    /// The refusal of a setup of workspace `id`, which waits for "Run this setup?".
    package static func waitsForAnswer(_ id: String) -> String {
        "Not run: \(id)'s setup is waiting for the user's answer to Run this setup? in Drakkar."
    }

    /// The refusal of a run in the main checkout.
    package static let mainRunsNoSetup =
        "main is the project's main checkout: setup runs only in workspaces. Name a workspace."

    /// The refusal of a run with no workspace named from the main checkout.
    package static let workspaceRequired =
        "`workspace` is required in the main checkout: a workspace's name as list_workspaces gives it."

    /// The refusal of a workspace's agent that names another workspace, `own`.
    package static func onlyOwn(_ own: String) -> String {
        "Only the agent in the main checkout runs the setup of other workspaces; from \(own) you may run only \(own)'s."
    }

    /// The refusal of an agent that runs in `folder`, no workspace of `project`, which cannot do `action`.
    package static func unlisted(_ folder: URL, of project: String, cannot action: String) -> String {
        "This agent runs in \(WorkspaceEnvironment.path(of: folder)), which is not a workspace of \(project) (an "
            + "agent's copy or another worktree): it cannot \(action)."
    }

    /// What stops a workspace's full setup: its setup, which must have passed first.
    package enum FullSetupBlock: Sendable, Hashable {
        case setupRunning
        case setupFailed
        case setupStopped
        case setupSkipped

        /// What the workspace's last setup in the run log says against a full setup, `nil` when it says nothing.
        package init?(logged result: WorkspaceCommandRun.Result?) {
            switch result {
            case .failed?, .couldNotStart?, .keptChanges?: self = .setupFailed
            case .cancelled?: self = .setupStopped
            case .notApproved?: self = .setupSkipped
            case .succeeded?, nil: return nil
            }
        }

        /// What the setup of a workspace as Drakkar's window shows it says against a full setup, `nil` when it says
        /// nothing: a dismissed strip shows `ok`, and the run log tells then.
        package init?(shown setup: WorkspaceToolFacts.Setup?) {
            switch setup {
            case .running?, .waitingForApproval?: self = .setupRunning
            case .failed?: self = .setupFailed
            case .stopped?: self = .setupStopped
            case .skipped?, .notRun?: self = .setupSkipped
            case .ok?, nil: return nil
            }
        }
    }

    /// Why the full setup of workspace `id` does not run.
    package static func fullSetupRefusal(_ id: String, _ block: FullSetupBlock) -> String {
        switch block {
        case .setupRunning:
            "\(id)'s setup has not ended yet; the full setup runs only once it passed."
        case .setupFailed:
            "\(id)'s setup failed, so its full setup does not run: it brings only a ready workspace to the full "
                + "one. Fix the setup first (workspace_settings shows its output)."
        case .setupStopped:
            "\(id)'s setup was stopped by the user, so its full setup does not run: it brings only a ready "
                + "workspace to the full one."
        case .setupSkipped:
            "\(id)'s setup did not run (skipped), so its full setup does not run: it brings only a ready "
                + "workspace to the full one."
        }
    }

    /// The commands waiting for the user's Allow and who saved them, those that wait to go named apart.
    ///
    /// - Parameters:
    ///   - pending: What waits.
    ///   - inFile: True when the project keeps its commands in `.drakkar/workspace/workspace.json`.
    /// - Returns: The object's `commands`, `by`, and `removed` with its note when a removal waits.
    package static func waiting(_ pending: WorkspaceCommandsAwaitingAllow, inFile: Bool) -> [String: JSONValue] {
        let names = PendingWorkspaceCommands.Command.allCases.filter(pending.waiting.contains)
        var object: [String: JSONValue] = [
            "commands": .array(names.map { .string(toolName(of: $0)) }),
            "by": .string(author(pending.by)),
        ]
        if !pending.removals.isEmpty {
            object["removed"] = .array(names.filter(pending.removals.contains).map { .string(toolName(of: $0)) })
            let stays = inFile ? " It stays in the file until then." : ""
            object["removed_note"] = .string(removedNote(newText: pending.hasNewText) + stays)
        }
        return object
    }

    /// What a removal means until Allow: beside a new text nothing runs, as the commands are allowed as one set.
    package static func removedNote(newText: Bool) -> String {
        newText
            ? "A command you removed stays until the user's Allow, and with a new text waiting the commands do "
                + "not run until then."
            : "A command you removed keeps running until the user's Allow."
    }

    /// The presets synced without an entry, and those the user removed; a listed one is in the list's rows.
    package static func presets(of list: WorkspaceCopyList) -> [JSONValue] {
        let implicit = Set(list.implicitPresets.map(\.path))
        return list.presets.compactMap { preset in
            let state: String
            if implicit.contains(preset.path) {
                state = "synced without an entry, when the project has it and git ignores it"
            } else if list.removedPresets.contains(preset.path) {
                state = "removed by the user: neither synced nor copied"
            } else {
                return nil
            }
            return .object([
                "path": .string(preset.path),
                "agent": .string(preset.agent),
                "state": .string(state),
            ])
        }
    }

    /// The command as the tools name it: `setup`, `full_setup`, `teardown`.
    private static func toolName(of command: PendingWorkspaceCommands.Command) -> String {
        command.pick(setup: "setup", teardown: "teardown", fullSetup: "full_setup")
    }

    private static func author(_ author: PendingWorkspaceCommands.Author) -> String {
        switch author {
        case .agent(let agent): "\(agent.name), with \(WorkspaceSettingsMCPTools.saveWorkspaceSettings)"
        case .projectFile: "moved from \(WorkspaceConfig.relativePath) before the user allowed them"
        }
    }

    /// One setup run for the agent, as ``run(_:)`` gives it; a stopped setup says who stopped it.
    package static func setupRun(_ run: WorkspaceCommandRun) -> [String: JSONValue] {
        var object = self.run(run)
        // Nothing but the user stops a setup: Stop setup on its row, or Delete.
        if run.result == .cancelled { object["result"] = "stopped by the user in Drakkar before it ended" }
        return object
    }

    /// One run for the agent: command, outcome, exit status, start, duration and the end of the output.
    package static func run(_ run: WorkspaceCommandRun) -> [String: JSONValue] {
        var object: [String: JSONValue] = [
            "command": .string(run.command),
            "result": .string(run.summary),
            "started": .string(run.started.formatted(Date.ISO8601FormatStyle(timeZone: .current))),
        ]
        if case .failed(let status) = run.result { object["exit_status"] = .number(Double(status)) }
        if run.succeeded { object["exit_status"] = 0 }
        if let duration = run.duration { object["duration_seconds"] = .number((duration * 10).rounded() / 10) }
        if !run.output.isEmpty { object["output"] = .string(run.output) }
        if run.isOutputCut {
            object["output_cut"] = .string(
                "only the last \(WorkspaceCommandRun.outputLines) lines (at most "
                    + "\(WorkspaceCommandRun.outputBytes / 1024) KB) are kept"
            )
        }
        return object
    }
}
