#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What Codex takes of a flow, in a folder of ``FlowPluginLayout``.
///
///     built/<hash>/hooks.list          the `hooks` of every `hook.json` as the tab gives them to its server
///     built/<hash>/hooks/<name>/       a hook's folder as it is in the flow
///     built/<hash>/agents/<name>.toml  a subagent's file as it is
///     built/<hash>/skills/<name>/      a skill's folder as it is
///
/// Codex runs the hooks itself, Drakkar takes no part. Rules reach the session through SessionStart.
package struct CodexFlowDialect: FlowDialect {
    package init() {}

    /// Drakkar's hooks turn off the limit Codex has for the text of a hook.
    package var rulesLimit: Int? { nil }
    package var reservedNames: [String] { [] }
    package var subagentFileExtension: String { "toml" }

    package func blankSubagent(named name: String) -> String {
        """
        name = "\(name)"
        description = ""
        developer_instructions = \"""

        \"""

        """
    }

    package func subagent(_ text: String, renamedFrom old: String, to name: String) -> String {
        let said = "name = \"\(old)\"\n"
        return text.hasPrefix(said) ? "name = \"\(name)\"\n" + text.dropFirst(said.count) : text
    }

    package func hookFolder(_ name: String) -> String {
        "$\(CodexVariables.flow)/\(FlowPlace.Kind.hook.folder)/\(name)"
    }

    package func files(of flow: Flow, log: DrakkarLog?) -> [String: FlowPluginFile] {
        var files: [String: FlowPluginFile] = [:]
        var hooks: [CodexFlowHook] = []
        for line in flow.working(for: .codex) where line.kind != .rule {
            if line.kind == .hook {
                do throws(FlowFileError) {
                    hooks += try CodexFlowHook.all(of: line)
                } catch {
                    log?.error("A flow's hook is left out: its hook.json does not read")
                    continue
                }
            }
            guard let main = line.kind.mainFile else {
                files["\(line.kind.folder)/\(line.place.mainFileName)"] = FlowPluginFile(data: Data(line.text.utf8))
                continue
            }
            let folder = "\(line.kind.folder)/\(line.place.name)"
            files["\(folder)/\(main)"] = FlowPluginFile(data: Data(line.text.utf8))
            for file in line.files where FlowLineFile.isSafe(file.path, besides: main) {
                files["\(folder)/\(file.path)"] = FlowPluginFile(data: file.data, executable: file.executable)
            }
        }
        if !hooks.isEmpty {
            let rows = hooks.map { $0.row + "\n" }.joined()
            files[CodexFlowHook.listName] = FlowPluginFile(data: Data(rows.utf8))
        }
        return files
    }

    /// Codex runs nothing of a skill's text as it loads it.
    package func loadCommands(in text: String) -> [String] { [] }

    package func runs(of line: FlowLine) -> [String] {
        switch (line.kind, line.agent) {
        case (.subagent, .codex): [CodexRunningFiles.subagent(line)]
        case (.skill, nil): CodexRunningFiles.skillSettings(line.files)
        case (.skill, .codex): CodexRunningFiles.header(line) + CodexRunningFiles.skillSettings(line.files)
        default: []
        }
    }

    /// The folder of skills in a built folder of files(of:log:).
    package static func skillsFolder(in built: String) -> String { "\(built)/\(FlowPlace.Kind.skill.folder)" }
}
