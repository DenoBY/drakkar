import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

/// The file a skill, agent or hook of an imported plugin comes from, shown read only.
package struct FlowPluginEntryFile: Sendable, Hashable {
    /// Its path inside the plugin's copy: `skills/commits/SKILL.md`.
    package var path: String
    /// Its text; `nil` when it can't be shown, as ``unreadable`` says.
    package var text: String?
    package var unreadable: UnreadableText?
}

extension FlowsPage {
    // MARK: - Allow

    /// The head of the yellow box of a line waiting for Allow, before what it runs.
    package static func allowHead(_ reason: FlowWaitReason, dialect: any FlowDialect) -> String {
        let then = "It runs only after you allow it:"
        return switch reason {
        case .added: "The agent changed this line. \(then)"
        case .imported: "This line came from \(dialect.homeFolder) and runs something. \(then)"
        case .runsCommand, .runsScript: "This line runs something. \(then)"
        case .outside: "This line changed outside Drakkar. \(then)"
        }
    }

    /// Everything a waiting line runs, whole, every line of it, as one row in Added: what Allow approves.
    ///
    /// A skill's executable files and load commands, or the command or hook; never its About.
    package static func allowRows(of line: FlowLine, loading: any FlowLoadCommands) -> [AllowRow] {
        [AllowRow(runsText(of: line, loading: loading) ?? command(of: line) ?? editorText(of: line), in: .added)]
    }

    /// Everything `request` changes in `line`, by the lines of its file: those that come in Added, those that go in
    /// Removed; a new line as it waits, and none for a removal.
    package static func requestRows(_ request: FlowRequest, over line: FlowLine, loading: any FlowLoadCommands)
        -> [AllowRow]
    {
        if request.change.isAddition { return allowRows(of: line, loading: loading) }
        guard let proposed = request.change.proposed(over: line) else { return [] }
        let lines = { (line: FlowLine) in FlowFile.serialize(line).components(separatedBy: "\n") }
        let difference = lines(proposed).difference(from: lines(line))
        let added = difference.insertions.map(\.text)
        let removed = difference.removals.map(\.text)
        return [(added, AllowRow.Group.added), (removed, .removed)].compactMap { texts, group in
            texts.isEmpty ? nil : AllowRow(texts.joined(separator: "\n"), in: group)
        }
    }

    /// When a waiting line runs and for how long, under ``allowRows(of:loading:)``: `Runs before finishing a
    /// reply · up to 600 s`; `nil` for a skill or rule, which run as the agent loads them.
    package static func allowWhen(of line: FlowLine, in flow: Flow, dialect: any FlowDialect) -> String? {
        switch line.kind {
        case .rule, .ruleWhenFits, .skill, .role, .plugin: return nil
        case .roleDone, .messageCommand, .toolCheck, .finishCheck, .rawHook: break
        }
        let runs = "Runs " + when(of: line, in: flow, dialect: dialect)
        guard let limit = line.timeLimit else { return runs }
        return runs + " · up to \(limit.components.seconds) s"
    }

    /// The head of the yellow box of a plugin waiting for Allow, before what it runs.
    package static func pluginAllowHead(_ plugin: ImportedFlowPlugin) -> String {
        plugin.loadedFolder == nil
            ? "It runs something on this Mac. It loads after you allow it:"
            : "The update changed what it runs. It loads after you allow it:"
    }

    /// What the yellow box of a plugin waiting for Allow shows it runs, one thing a row.
    ///
    /// Such as `PostToolUse · Edit|Write → ./lint.sh` or `bin/lint`. All a plugin loaded for the first time runs, in
    /// Added; for an update, only what the copy allowed before (`before`) did not run, in Added. All it runs without
    /// groups when the difference can't be named: nothing is new, as for a script changed in place, or the copy
    /// before is not read.
    ///
    /// - Parameters:
    ///   - contents: What the plugin waiting holds.
    ///   - before: What the copy allowed before holds; `nil` until it is read, and for a plugin not loaded before.
    ///   - isUpdate: Whether a copy was allowed before.
    /// - Returns: The rows.
    package static func pluginRuns(
        _ contents: FlowPluginContents,
        before: FlowPluginContents?,
        isUpdate: Bool
    ) -> [AllowRow] {
        let all = runLines(of: contents)
        guard let before else { return all.map { AllowRow($0, in: isUpdate ? nil : .added) } }
        let old = Set(runLines(of: before))
        let new = all.filter { !old.contains($0) }
        return new.isEmpty ? all.map { AllowRow($0) } : new.map { AllowRow($0, in: .added) }
    }

    private static func runLines(of contents: FlowPluginContents) -> [String] {
        let hooks = contents.hooks.map { hook in
            (hook.matcher.isEmpty ? hook.event : "\(hook.event) · \(hook.matcher)") + " → " + hook.handler
        }
        let servers = contents.servers.map { "\($0.kind == .mcp ? "MCP" : "LSP") server \($0.name): \($0.launch)" }
        return hooks + contents.programs + servers + contents.runningFiles
    }

    // MARK: - History

    /// The note right of each History entry, newest first: `by you`, `by the agent`, `changed outside`;
    /// `created` for the first version when none was dropped; `nil` for a version kept before Drakkar
    /// noted who wrote it.
    package static func historyNotes(_ authors: [FlowVersionAuthor?]) -> [String?] {
        authors.enumerated().map { index, author in
            if index == authors.count - 1, authors.count < FileFlowStore.historyLimit { return "created" }
            switch author {
            case .user: return "by you"
            case .agent: return "by the agent"
            case .outside: return "changed outside"
            case nil: return nil
            }
        }
    }

    // MARK: - Lines

    /// A copy of `line` for Duplicate: `<title> copy`, with a file name not taken in `flow`, in the
    /// same set.
    package static func duplicate(_ line: FlowLine, in flow: Flow, reserved: [String]) -> FlowLine {
        let title = line.title.isEmpty ? "" : line.title + " copy"
        let id = FlowSlug.make(
            from: title.isEmpty ? line.id + " copy" : title,
            taken: Set(flow.lines.map(\.id)),
            fallback: line.id,
            reserved: reserved
        )
        var copy = renamed(line, to: id)
        copy.title = title
        return copy
    }

    /// Why `data` can't be shown as text; `nil` for UTF-8 text.
    nonisolated package static func unreadable(_ data: Data) -> UnreadableText? {
        if data.contains(0) { return .binary }
        return String(data: data, encoding: .utf8) == nil ? .notUTF8 : nil
    }
}

extension CollectionDifference<String>.Change {
    fileprivate var text: String {
        switch self {
        case .insert(_, let text, _), .remove(_, let text, _): text
        }
    }
}
