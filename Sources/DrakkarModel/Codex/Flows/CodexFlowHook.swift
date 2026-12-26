/// The groups a `hook.json` has for one event, as a tab gives them to its server: Codex reads the same objects from
/// `-c hooks.<event>` as from its own `hooks.json`.
package struct CodexFlowHook: Hashable {
    package static let listName = "hooks.list"

    var line: String
    var event: String
    /// The groups in TOML, without the brackets of their list.
    ///
    /// An event has one list for the hooks of the whole flow and Drakkar's own. After `=`, a value that is no list and stands alone.
    var groups: String
    /// How many hooks the groups have, for telling that Codex took them all.
    var count: Int

    static func all(of line: FlowLine) throws(FlowFileError) -> [CodexFlowHook] {
        let (events, _) = try FlowFile.hooks(in: line.text)
        return events.sorted { $0.key < $1.key }.map { event, groups in
            // Codex has to say itself what is wrong with groups that are no list: joined to a list they might pass.
            guard let list = groups.arrayValue else {
                return CodexFlowHook(line: line.id, event: event, groups: "=" + CodexConfig.value(groups), count: 0)
            }
            return CodexFlowHook(
                line: line.id,
                event: event,
                groups: list.map(CodexConfig.value).joined(separator: ","),
                count: list.reduce(0) { $0 + ($1["hooks"]?.arrayValue?.count ?? 0) }
            )
        }
    }

    /// One line of the list, its fields apart by tabs, which neither JSON's strings nor a place can hold as they are.
    var row: String {
        [String(CodexConfig.text(event).dropFirst().dropLast()), groups, line, String(count)].joined(separator: "\t")
    }
}
