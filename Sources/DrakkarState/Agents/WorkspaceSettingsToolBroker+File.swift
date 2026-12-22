import DrakkarModel
import DrakkarServices
import Foundation

/// A save to `.drakkar/workspace/workspace.json`, where the project keeps its settings there.
extension WorkspaceSettingsToolBroker {
    /// Changes `.drakkar/workspace/workspace.json`, only while it holds the bytes of `file`.
    ///
    /// Each changed command is named as the agent's in the preferences until the user allows them, and so is each
    /// line in `waiting` that was not already the user's own, or is widened. The lines `waiting` asks to be shared wait
    /// in the preferences: the shared lines live in Drakkar whatever the machine's own list does.
    ///
    /// A command the agent removes stays in the file, running, until Allow takes it out: it only waits, and
    /// with nothing else to write the file is not rewritten. Sent back with the file's text, it no longer waits.
    func saveToFile(
        _ arguments: WorkspaceSettingsArguments,
        waiting: Waiting,
        file: ReadFile,
        app: any WorkspaceSettingsToolApp,
        for caller: Caller
    ) async throws -> Saved {
        let asked = waiting.shared.asked
        let commands = FileCommands(
            arguments,
            in: file.config,
            waiting: app.preferencesApp.preferences(for: caller.root).pendingCommands
        )
        let list = FileCopyList(arguments, in: file.config, agents: caller.project.services.agents)
        let edit = WorkspaceConfigEdit(
            setup: commands.written(.setup),
            teardown: commands.written(.teardown),
            fullSetup: commands.written(.fullSetup),
            copy: list.copy,
            sync: list.sync,
            removedPresets: list.presets
        )
        let rewritesFile = commands.rewriteFile || list.rewritesFile
        guard rewritesFile || commands.changeWhatWaits || !asked.isEmpty else {
            let marks = app.preferencesApp.preferences(for: caller.root).pendingLines
            return Saved(undo: nil, note: Self.unchanged, waiting: waiting.rows.filter { marks.contains($0.path) })
        }
        // Rewriting would change the file's format even with nothing to change in it.
        let writtenBytes =
            rewritesFile
            ? try await caller.project.settings.writeConfig(.replace(edit, expecting: file.bytes)) ?? Data()
            : file.bytes
        // Read after the await: the preferences may have changed meanwhile.
        let kept = app.preferencesApp.preferences(for: caller.root)
        let shared = Self.asking(asked, besides: kept.pendingSharedList, shared: kept.sharedCopyList)
        let pendingWritten = commands.waiting(besides: kept.pendingCommands, by: caller.agent)
        let pendingLinesWritten = list.marks(kept.pendingLines, waiting: waiting)
        caller.project.updatePreferences { entry in
            entry.pendingCommands = pendingWritten
            entry.pendingLines = pendingLinesWritten
            entry.pendingSharedList = shared
            entry.workspaceSetupAnswered = true
        }
        let marked = waiting.rows.filter { pendingLinesWritten.contains($0.path) }
        return Saved(
            undo: .file(
                previous: file.bytes,
                written: writtenBytes,
                pendingBefore: kept.pendingCommands,
                pendingWritten: pendingWritten,
                pendingLinesBefore: kept.pendingLines,
                pendingLinesWritten: pendingLinesWritten,
                sharedBefore: kept.pendingSharedList,
                sharedWritten: shared
            ),
            // Only lines asked to be shared: the file is as it was, and the answer says what waits.
            note: rewritesFile || commands.changeWhatWaits
                ? Self.savedToFile(
                    waits: !marked.isEmpty,
                    removes: !commands.removed.isEmpty,
                    newText: pendingWritten?.hasNewText == true
                ) : "",
            waiting: marked
        )
    }
}

private struct FileCommands {
    typealias Command = PendingWorkspaceCommands.Command

    private let config: WorkspaceConfig
    private let changes: [Command: WorkspaceConfigChange<String>]
    /// The commands the agent takes out: they stay in the file until Allow.
    let removed: Set<Command>
    /// The commands that waited to go and came back with the file's text.
    private let restored: Set<Command>
    let changeWhatWaits: Bool

    init(_ arguments: WorkspaceSettingsArguments, in config: WorkspaceConfig, waiting known: PendingWorkspaceCommands?)
    {
        let sent = { (command: Command) in
            command.pick(setup: arguments.setup, teardown: arguments.teardown, fullSetup: arguments.fullSetup)
        }
        // A command the file already has, newline aside, stays as written: its approval still holds.
        let changes = Command.allCases.reduce(into: [Command: WorkspaceConfigChange<String>]()) { changes, command in
            changes[command] = Self.change(sent(command), of: Self.stored(command, in: config))
        }
        let removed = Set(Command.allCases.filter { changes[$0] == .clear })
        let restored = Set(
            Command.allCases.filter { command in
                guard case .set = sent(command) else { return false }
                return changes[command] == .unchanged && known?.removes(command) == true
            }
        )
        let hasNewRemoval = removed.contains { command in
            known?.removes(command) != true || known?.removedText(of: command) != Self.text(command, in: config)
        }
        self.config = config
        self.changes = changes
        self.removed = removed
        self.restored = restored
        changeWhatWaits = hasNewRemoval || !restored.isEmpty
    }

    var rewriteFile: Bool { Command.allCases.contains { written($0) != .unchanged } }

    /// The change of `command` the file gets now; one taken out only waits.
    func written(_ command: Command) -> WorkspaceConfigChange<String> {
        let change = changes[command] ?? .unchanged
        return change == .clear ? .unchanged : change
    }

    func waiting(besides pending: PendingWorkspaceCommands?, by agent: AgentKind) -> PendingWorkspaceCommands? {
        var pending = pending
        for command in Command.allCases {
            if restored.contains(command) {
                pending = pending?.without([command])
                continue
            }
            let change = changes[command] ?? .unchanged
            guard change != .unchanged else { continue }
            let text = Self.text(command, in: config)
            pending = .waiting(
                command,
                as: WorkspaceSettingsToolBroker.applied(change, to: text),
                removing: text,
                by: .agent(agent),
                besides: pending
            )
        }
        return pending
    }

    private static func stored(_ command: Command, in config: WorkspaceConfig) -> String? {
        command.pick(setup: config.setup, teardown: config.teardown, fullSetup: config.fullSetup)
    }

    private static func text(_ command: Command, in config: WorkspaceConfig) -> String? {
        WorkspaceConfig.normalizedCommand(stored(command, in: config))
    }

    /// `change` of a command the file holds as `current`; `.unchanged` when it would keep its text.
    private static func change(_ change: WorkspaceConfigChange<String>, of current: String?)
        -> WorkspaceConfigChange<String>
    {
        WorkspaceSettingsToolBroker.applied(change, to: WorkspaceConfig.normalizedCommand(current))
            == WorkspaceConfig.normalizedCommand(current)
            ? .unchanged : change
    }
}

private struct FileCopyList {
    private(set) var copy = WorkspaceConfigChange<[String]>.unchanged
    private(set) var sync = WorkspaceConfigChange<[String]>.unchanged
    private(set) var presets = WorkspaceConfigChange<[String]>.unchanged
    /// The lines before and after, for the marks of those waiting for Allow; `nil` when the agent sent no list.
    private var lists: (old: WorkspaceCopyList, new: WorkspaceCopyList)?

    init(_ arguments: WorkspaceSettingsArguments, in config: WorkspaceConfig, agents: AgentRegistry) {
        guard case .set(let copied) = arguments.copy else { return }
        let old = WorkspaceCopyList(
            stored: config.copy ?? [],
            sync: config.sync,
            removedPresets: config.removedPresets,
            agents: agents
        )
        let list = old.replacingLines(copied: copied, synced: arguments.synced)
        lists = (old, list)
        if list.copied != config.copy { copy = .set(list.copied) }
        if list.synced != config.sync { sync = .set(list.synced) }
        if list.removedPresets != (config.removedPresets ?? []) {
            presets = list.removedPresets.isEmpty ? .clear : .set(list.removedPresets)
        }
    }

    var rewritesFile: Bool { copy != .unchanged || sync != .unchanged || presets != .unchanged }

    func marks(_ marked: [String], waiting: WorkspaceSettingsToolBroker.Waiting) -> [String] {
        guard let lists else { return marked }
        return WorkspaceSettingsToolBroker.marks(
            marked,
            old: lists.old,
            saved: lists.new,
            waiting: waiting.rows,
            widened: waiting.widened
        )
    }
}
