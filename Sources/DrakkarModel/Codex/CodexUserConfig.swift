/// The lists of the user's `config.toml` that Drakkar's own of the same name would replace.
///
/// A `-c` option of Codex replaces a list instead of adding to it, so Drakkar's carries the user's. It reads only
/// lists of strings, by the key as people write it: `key = […]` under its `[table]`, or `table.key = […]`.
package struct CodexUserConfig: Sendable, Hashable {
    package var writableRoots: [String] = []
    package var projectDocuments: [String] = []

    package init() {}

    package init(toml: String) {
        writableRoots = Self.strings(of: "writable_roots", in: "sandbox_workspace_write", toml: toml)
        projectDocuments = Self.strings(of: "project_doc_fallback_filenames", in: nil, toml: toml)
    }

    private static func strings(of key: String, in table: String?, toml: String) -> [String] {
        var current: String?
        var lines = toml.split(separator: "\n", omittingEmptySubsequences: false)[...]
        while let line = lines.popFirst() {
            let text = line.trimming(.whitespaces)
            if text.hasPrefix("[") {
                current = String(text.drop { $0 == "[" }.prefix { $0 != "]" }).trimming(.whitespaces)
                continue
            }
            guard let equals = text.firstIndex(of: "=") else { continue }
            let name = text[..<equals].trimming(.whitespaces)
            let full = [current, name].compactMap(\.self).joined(separator: ".")
            guard full == [table, key].compactMap(\.self).joined(separator: ".") else { continue }
            let value = [String(text[text.index(after: equals)...])] + lines.map(String.init)
            return list(at: value.joined(separator: "\n"))
        }
        return []
    }

    /// The strings of the list `text` starts with.
    private static func list(at text: String) -> [String] {
        var rest = text.drop(while: \.isWhitespace)
        guard rest.popFirst() == "[" else { return [] }
        var found: [String] = []
        while let next = rest.popFirst() {
            switch next {
            case "]": return found
            case "#": rest = rest.drop { !$0.isNewline }
            case "\"", "'":
                var value = ""
                while let character = rest.popFirst(), character != next {
                    if character == "\\", next == "\"", let escaped = rest.popFirst() {
                        value.append(escaped)
                    } else {
                        value.append(character)
                    }
                }
                found.append(value)
            default: continue
            }
        }
        return []
    }
}
