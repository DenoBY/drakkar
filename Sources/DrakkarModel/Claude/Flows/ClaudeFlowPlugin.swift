#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The Claude Code plugin Drakkar makes of a flow (``FlowPluginLayout`` has where it lies):
///
///     built/<hash>/.claude-plugin/plugin.json      the plugin, always named `drakkar`
///     built/<hash>/skills/<name>/                  a skill's folder as it is in the flow
///     built/<hash>/agents/<name>.md                a subagent's file as it is
///     built/<hash>/hooks/<name>/                   a hook's folder as it is
///     built/<hash>/hooks/hooks.json                the `hooks` of every `hook.json` together
///
/// Claude Code runs the hooks itself, Drakkar takes no part.
///
/// A session loads exactly one `drakkar` plugin, so skills are `/drakkar:<skill>` and subagents `drakkar:<name>` whatever
/// the flow is called.
package enum ClaudeFlowPlugin {
    /// The words Claude Code keeps for its own skills and agents, which no name in a plugin starts with.
    package static let reservedNames = ["claude", "anthropic"]

    /// The files of the plugin of `flow`, by path inside the plugin folder: those of its lines that are on and that Claude
    /// Code loads (``Flow/working(for:)``), byte for byte, and its hooks together.
    ///
    /// They are the files the lines' approvals cover, read with the snapshot, never the folder as it is now. Rules reach
    /// the session through SessionStart.
    ///
    /// - Parameters:
    ///   - flow: The flow, with the lines that may not run already disabled.
    ///   - log: Where a hook left out is told.
    /// - Returns: The files, by path inside the plugin folder.
    package static func files(of flow: Flow, log: DrakkarLog? = nil) -> [String: FlowPluginFile] {
        var files = [".claude-plugin/plugin.json": text(manifest(of: flow))]
        var hooks: [String: JSONValue] = [:]
        var events: [String: [JSONValue]] = [:]
        for line in flow.working(for: .claude) where line.kind != .rule {
            if line.kind == .hook {
                do throws(FlowFileError) {
                    let (own, other) = try FlowFile.hooks(in: line.text)
                    for (event, groups) in own { events[event, default: []] += groups.arrayValue ?? [groups] }
                    hooks.merge(other) { first, _ in first }
                } catch {
                    log?.error("A flow's hook is left out: its hook.json does not read")
                    continue
                }
            }
            let folder = line.kind.folder
            guard let main = line.kind.mainFile else {
                files["\(folder)/\(line.place.mainFileName)"] = text(line.text)
                continue
            }
            files["\(folder)/\(line.place.name)/\(main)"] = text(line.text)
            for file in line.files where FlowLineFile.isSafe(file.path, besides: main) {
                files["\(folder)/\(line.place.name)/\(file.path)"] = FlowPluginFile(
                    data: file.data,
                    executable: file.executable
                )
            }
        }
        if !events.isEmpty {
            hooks["description"] = .string("Hooks of the Drakkar flow \u{201C}\(flow.name)\u{201D}.")
            hooks["hooks"] = .object(events.mapValues(JSONValue.array))
            files["hooks/hooks.json"] = text(json(.object(hooks)))
        }
        return files
    }

    private static func text(_ text: String) -> FlowPluginFile {
        FlowPluginFile(data: Data(text.utf8))
    }

    private static func json(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        // Plain values: encoding cannot fail.
        return (String(bytes: (try? encoder.encode(value)) ?? Data(), encoding: .utf8) ?? "{}") + "\n"
    }

    /// `plugin.json`: the fixed name, so a session's skills and subagents never change prefix.
    private static func manifest(of flow: Flow) -> String {
        json([
            "name": .string(FlowPluginLayout.pluginName),
            "version": "1.0.0",
            "description": .string("Skills, subagents and hooks of the Drakkar flow \u{201C}\(flow.name)\u{201D}."),
            "author": ["name": "Drakkar"],
        ])
    }
}
