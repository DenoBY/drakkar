import DrakkarCore
import DrakkarModel
import Foundation

/// The agents, skills and commands of the user's `~/.claude` as the lines they can become in a flow.
///
/// Agents become roles, skills and commands become skills (Claude Code treats commands as skills).
/// What a flow line has no field for is left out and listed in `dropped`; the text below the
/// header always comes along, and so do the other files of a skill's folder. A command stays one
/// file and becomes a skill folder with only `SKILL.md`.
package enum ClaudeHomeItems {
    /// The tools of a role that reads only, as Drakkar builds it.
    private static let readTools: Set<String> = ["Read", "Grep", "Glob", "WebFetch", "WebSearch"]

    /// An agent file, `agents/<file>.md`, as a role: `name`, `description` (call it for), `model` and
    /// `tools` (only reading tools → read only, anything else → can edit).
    package static func agent(file: String, text: String) -> AgentHomeItem {
        let (header, body) = Frontmatter.split(text)
        let base = (file as NSString).deletingPathExtension
        let name = header.value("name") ?? base
        var dropped: [String] = []
        let model = roleModel(header.value("model"), dropped: &dropped)
        var access = FlowRole.Access.canEdit
        if let tools = header.list("tools") {
            let set = Set(tools)
            if !set.isEmpty, set.isSubset(of: readTools) {
                access = .readOnly
                if set != readTools { dropped.append("tools: \(tools.joined(separator: ", "))") }
            } else {
                dropped.append("tools: \(tools.joined(separator: ", "))")
            }
        }
        dropped += header.keys.filter { !["name", "description", "model", "tools"].contains($0) }
        let role = FlowRole(
            callItFor: Frontmatter.oneLine(header.value("description") ?? ""),
            instructions: body,
            model: model,
            access: access
        )
        return AgentHomeItem(
            kind: .agent,
            path: "agents/\(file)",
            line: FlowLine(
                id: FlowSlug.make(from: name, fallback: "role", reserved: ClaudeFlowDialect.reservedNames),
                title: name,
                kind: .role(role)
            ),
            dropped: dropped
        )
    }

    /// A skill of `skills/<folder>/SKILL.md`, with its `name` and its `description` as when.
    ///
    /// The other files of the folder come along as they are.
    ///
    /// - Parameters:
    ///   - folder: The skill's folder name.
    ///   - text: The text of its `SKILL.md`.
    ///   - files: The other files of its folder.
    ///   - left: Files of the folder that were not read, such as `notes.md (a symlink)`.
    /// - Returns: The skill and what it leaves out.
    package static func skill(
        folder: String,
        text: String,
        files: [FlowSkillFile] = [],
        left: [String] = []
    ) -> AgentHomeItem {
        let (header, body) = Frontmatter.split(text)
        let dropped = header.keys.filter { !["name", "description"].contains($0) } + left
        var line = skillLine(name: header.value("name") ?? folder, when: header.value("description"), body: body)
        if case .skill(var skill) = line.kind {
            skill.files = files
            line.kind = .skill(skill)
        }
        return AgentHomeItem(kind: .skill, path: "skills/\(folder)/SKILL.md", line: line, dropped: dropped)
    }

    /// A command, `commands/<file>.md`, as a skill named after the file, `description` as its when.
    package static func command(file: String, text: String) -> AgentHomeItem {
        let (header, body) = Frontmatter.split(text)
        return AgentHomeItem(
            kind: .command,
            path: "commands/\(file)",
            line: skillLine(
                name: (file as NSString).deletingPathExtension,
                when: header.value("description"),
                body: body
            ),
            dropped: header.keys.filter { $0 != "description" }
        )
    }

    private static func skillLine(name: String, when: String?, body: String) -> FlowLine {
        let id = FlowSlug.make(from: name, fallback: "skill", reserved: ClaudeFlowDialect.reservedNames)
        // A skill needs its "when"; without a description the name says the most.
        let when = Frontmatter.oneLine(when ?? "").isEmpty ? name : Frontmatter.oneLine(when ?? "")
        return FlowLine(id: id, title: id, kind: .skill(FlowSkill(name: id, when: when, body: body)))
    }

    private static func roleModel(_ value: String?, dropped: inout [String]) -> FlowRole.Model {
        guard let value, !value.isEmpty, value != "inherit" else { return .sameAsMain }
        let lowered = value.lowercased()
        let found = FlowRole.Model.allCases.first { $0 != .sameAsMain && lowered.contains($0.rawValue) }
        if found?.rawValue != lowered { dropped.append("model: \(value)") }
        return found ?? .sameAsMain
    }
}
