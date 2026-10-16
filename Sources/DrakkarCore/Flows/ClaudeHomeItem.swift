import Foundation

/// An agent, skill or command of the user's `~/.claude`, as a line it can become in a flow.
///
/// Agents become roles, skills and commands become skills (Claude Code treats commands as skills).
/// What a flow line has no field for is left out and listed in ``dropped``; the text below the
/// header always comes along, and so do the other files of a skill's folder. A command stays one
/// file and becomes a skill folder with only `SKILL.md`.
package struct ClaudeHomeItem: Sendable, Hashable, Identifiable {
    package enum Kind: Sendable, Hashable {
        case agent, skill, command
    }

    package var kind: Kind
    /// The file inside `~/.claude`, such as `agents/reviewer.md`.
    package var path: String
    /// The line it becomes; its id is a ``FlowSlug`` that the flow may still need to make unique.
    package var line: FlowLine
    /// What does not come along, such as `color` or `tools: Bash, Edit`.
    package var dropped: [String]

    package var id: String { path }

    /// The tools of a role that reads only, as Drakkar builds it.
    private static let readTools: Set<String> = ["Read", "Grep", "Glob", "WebFetch", "WebSearch"]

    /// An agent file, `agents/<file>.md`, as a role: `name`, `description` (call it for), `model` and
    /// `tools` (only reading tools → read only, anything else → can edit).
    package static func agent(file: String, text: String) -> ClaudeHomeItem {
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
            callItFor: oneLine(header.value("description") ?? ""),
            instructions: body,
            model: model,
            access: access
        )
        return ClaudeHomeItem(
            kind: .agent,
            path: "agents/\(file)",
            line: FlowLine(id: FlowSlug.make(from: name, fallback: "role"), title: name, kind: .role(role)),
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
    ) -> ClaudeHomeItem {
        let (header, body) = Frontmatter.split(text)
        let dropped = header.keys.filter { !["name", "description"].contains($0) } + left
        var line = skillLine(name: header.value("name") ?? folder, when: header.value("description"), body: body)
        if case .skill(var skill) = line.kind {
            skill.files = files
            line.kind = .skill(skill)
        }
        return ClaudeHomeItem(kind: .skill, path: "skills/\(folder)/SKILL.md", line: line, dropped: dropped)
    }

    /// A command, `commands/<file>.md`, as a skill named after the file, `description` as its when.
    package static func command(file: String, text: String) -> ClaudeHomeItem {
        let (header, body) = Frontmatter.split(text)
        return ClaudeHomeItem(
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
        let id = FlowSlug.make(from: name, fallback: "skill")
        // A skill needs its "when"; without a description the name says the most.
        let when = oneLine(when ?? "").isEmpty ? name : oneLine(when ?? "")
        return FlowLine(id: id, title: id, kind: .skill(FlowSkill(name: id, when: when, body: body)))
    }

    private static func roleModel(_ value: String?, dropped: inout [String]) -> FlowRole.Model {
        guard let value, !value.isEmpty, value != "inherit" else { return .sameAsMain }
        let lowered = value.lowercased()
        let found = FlowRole.Model.allCases.first { $0 != .sameAsMain && lowered.contains($0.rawValue) }
        if found?.rawValue != lowered { dropped.append("model: \(value)") }
        return found ?? .sameAsMain
    }

    /// The text with its lines trimmed and joined by spaces, empty lines left out.
    static func oneLine(_ text: String) -> String {
        text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
    }
}

/// The YAML header of a Claude Code agent, skill or command file, read loosely.
///
/// It takes `key: value`, quoted values, `[a, b]` and `- item` lists, `|` / `>` blocks; anything
/// else is kept as text.
struct Frontmatter {
    private(set) var keys: [String] = []
    private var values: [String: String] = [:]
    private var lists: [String: [String]] = [:]

    /// The header and the text below it, trimmed; a file without a header is all text.
    static func split(_ text: String) -> (Frontmatter, String) {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---",
            let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" })
        else { return (Frontmatter(), text.trimmingCharacters(in: .whitespacesAndNewlines)) }
        let body = lines[(end + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return (parse(Array(lines[1..<end])), body)
    }

    private static func parse(_ lines: [String]) -> Frontmatter {
        var header = Frontmatter()
        var current: String?
        var block: [String]?
        for line in lines {
            let indented = line.first?.isWhitespace == true
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let key = current, indented || trimmed.isEmpty {
                if trimmed.hasPrefix("- "), block == nil {
                    header.lists[key, default: []].append(unquoted(String(trimmed.dropFirst(2))))
                } else if block != nil {
                    block?.append(trimmed)
                    header.values[key] = block?.joined(separator: "\n").trimmingCharacters(in: .newlines)
                }
                continue
            }
            block = nil
            guard let colon = line.firstIndex(of: ":") else {
                current = nil
                continue
            }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty, !header.keys.contains(key) else { continue }
            header.keys.append(key)
            current = key
            if value == "|" || value == ">" || value == "|-" || value == ">-" {
                block = []
            } else if value.hasPrefix("["), value.hasSuffix("]") {
                header.lists[key] = items(String(value.dropFirst().dropLast()))
            } else if !value.isEmpty {
                header.values[key] = unquoted(value)
            }
        }
        return header
    }

    /// The value of `key`, `nil` when missing or empty.
    func value(_ key: String) -> String? {
        guard let value = values[key] ?? lists[key]?.joined(separator: ", "), !value.isEmpty else { return nil }
        return value
    }

    /// The items of `key`: a list, or a value split at commas; `nil` when the key is missing.
    func list(_ key: String) -> [String]? {
        if let list = lists[key] { return list }
        return values[key].map(Self.items)
    }

    private static func items(_ text: String) -> [String] {
        text.split(separator: ",").map { unquoted($0.trimmingCharacters(in: .whitespaces)) }.filter { !$0.isEmpty }
    }

    private static func unquoted(_ value: String) -> String {
        for quote in ["\"", "'"] where value.count >= 2 && value.hasPrefix(quote) && value.hasSuffix(quote) {
            return String(value.dropFirst().dropLast())
        }
        return value
    }
}
