import DrakkarCore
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
    package static func allowHead(_ reason: FlowWaitReason) -> String {
        let then = "It runs only after you allow it:"
        return switch reason {
        case .added(let agent): "\(agent.name) changed this line. \(then)"
        case .imported: "This line came from ~/.claude and runs something. \(then)"
        case .runsCommand, .runsScript: "This line runs something. \(then)"
        case .outside: "This line changed outside Drakkar. \(then)"
        }
    }

    /// Everything a waiting line runs, whole, every line of it: what Allow approves.
    ///
    /// A skill's executable files and load commands, or the command or hook; never its About.
    package static func allowText(of line: FlowLine) -> String {
        runsText(of: line) ?? command(of: line) ?? editorText(of: line)
    }

    /// When a waiting line runs and for how long, under ``allowText(of:)``: `Runs before finishing a
    /// reply · up to 600 s`; `nil` for a skill or rule, which run as claude loads them.
    package static func allowWhen(of line: FlowLine, in flow: Flow) -> String? {
        switch line.kind {
        case .rule, .ruleWhenFits, .skill, .role, .plugin: return nil
        case .roleDone, .messageCommand, .toolCheck, .finishCheck, .rawHook: break
        }
        let runs = "Runs " + when(of: line, in: flow)
        guard let limit = line.timeLimit else { return runs }
        return runs + " · up to \(limit.components.seconds) s"
    }

    /// The head of the yellow box of a plugin waiting for Allow, before what it runs.
    package static func pluginAllowHead(_ plugin: ImportedFlowPlugin) -> String {
        plugin.loadedFolder == nil
            ? "It runs something on this Mac. It loads after you allow it:"
            : "The update changed what it runs. It loads after you allow it:"
    }

    /// What the yellow box of a plugin waiting for Allow shows it runs, one thing a line.
    ///
    /// Such as `PostToolUse · Edit|Write → ./lint.sh` or `bin/lint`; for an update, only what the
    /// copy allowed before (`before`) did not run, and `isNew` then. All it runs when nothing is
    /// new, a script changed in place.
    package static func pluginRuns(
        _ contents: FlowPluginContents,
        before: FlowPluginContents?
    ) -> (runs: String, isNew: Bool) {
        let all = runLines(of: contents)
        guard let before else { return (all.joined(separator: "\n"), false) }
        let old = Set(runLines(of: before))
        let new = all.filter { !old.contains($0) }
        return new.isEmpty ? (all.joined(separator: "\n"), false) : (new.joined(separator: "\n"), true)
    }

    private static func runLines(of contents: FlowPluginContents) -> [String] {
        let hooks = contents.hooks.map { hook in
            (hook.matcher.isEmpty ? hook.event : "\(hook.event) · \(hook.matcher)") + " → " + hook.handler
        }
        let servers = contents.servers.map { "\($0.kind == .mcp ? "MCP" : "LSP") server \($0.name): \($0.launch)" }
        return hooks + contents.binFiles.map { "bin/" + $0 } + servers + contents.runningFiles
    }

    /// What the plugin copy `folder` holds, `nil` when it can't be read.
    @concurrent
    package static func contents(ofCopy folder: URL) async -> FlowPluginContents? {
        try? FlowPluginImporter.contents(of: folder)
    }

    // MARK: - History

    /// The note right of each History entry, newest first: `by you`, `by claude`, `changed outside`;
    /// `created` for the first version when none was dropped; `nil` for a version kept before Drakkar
    /// noted who wrote it.
    package static func historyNotes(_ authors: [FlowVersionAuthor?]) -> [String?] {
        authors.enumerated().map { index, author in
            if index == authors.count - 1, authors.count < FileFlowStore.historyLimit { return "created" }
            switch author {
            case .user: return "by you"
            case .agent(let agent): return "by \(agent.name)"
            case .outside: return "changed outside"
            case nil: return nil
            }
        }
    }

    // MARK: - Lines

    /// A copy of `line` for Duplicate: `<title> copy`, with a file name not taken in `flow`, in the
    /// same set.
    package static func duplicate(_ line: FlowLine, in flow: Flow) -> FlowLine {
        let title = line.title.isEmpty ? "" : line.title + " copy"
        let id = FlowSlug.make(
            from: title.isEmpty ? line.id + " copy" : title,
            taken: Set(flow.lines.map(\.id)),
            fallback: line.id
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

    // MARK: - Plugins

    /// The file `entry` comes from in the plugin copy `folder`; `nil` when it is not found.
    @concurrent
    package static func file(of entry: FlowPluginEntry, in folder: URL) async -> FlowPluginEntryFile? {
        let path: String? =
            switch entry.kind {
            case .skill: FlowPluginImporter.skillFile(named: entry.name, in: folder)
            case .role: FlowPluginImporter.agentFile(named: entry.name, in: folder)
            case .hook: FlowPluginImporter.hooksFile
            }
        guard let path, let data = FlowPluginImporter.file(path, in: folder) else { return nil }
        let problem = unreadable(data)
        return FlowPluginEntryFile(
            path: path,
            text: problem == nil ? String(data: data, encoding: .utf8) : nil,
            unreadable: problem
        )
    }
}
