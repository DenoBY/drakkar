#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What Codex takes of a flow: its rules at a session's start, and the skills every agent shares.
package struct CodexFlowDialect: FlowDialect {
    package init() {}

    package var rulesLimit: Int { 10_000 }
    package var reservedNames: [String] { [] }

    package func hookFolder(_ name: String) -> String { "hooks/\(name)" }

    package func files(of flow: Flow, log: DrakkarLog?) -> [String: FlowPluginFile] {
        var files: [String: FlowPluginFile] = [:]
        for line in flow.working(for: .codex) where line.kind == .skill && line.agent == nil {
            guard let main = line.kind.mainFile else { continue }
            let folder = "\(line.kind.folder)/\(line.place.name)"
            files["\(folder)/\(main)"] = FlowPluginFile(data: Data(line.text.utf8))
            for file in line.files where FlowLineFile.isSafe(file.path, besides: main) {
                files["\(folder)/\(file.path)"] = FlowPluginFile(data: file.data, executable: file.executable)
            }
        }
        return files
    }

    /// Codex runs nothing of a skill's text as it loads it.
    package func loadCommands(in text: String) -> [String] { [] }
    package func runs(inFile text: String) -> [String] { [] }

    /// The folder of skills in a built folder of files(of:log:).
    package static func skillsFolder(in built: String) -> String {
        "\(PathKey.plain(built))/\(FlowPlace.Kind.skill.folder)"
    }
}
