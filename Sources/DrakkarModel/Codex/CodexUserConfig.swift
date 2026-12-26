/// The list of the user's `config.toml` that Drakkar's own of the same name would replace.
///
/// A `-c` option of Codex replaces a list instead of adding to it, so Drakkar's carries the user's.
package struct CodexUserConfig: Sendable, Hashable {
    package var projectDocuments: [String] = []

    package init() {}

    package init(toml: String) {
        projectDocuments = Self.strings(of: "project_doc_fallback_filenames", toml: toml)
    }

    package static func mayChooseProvider(toml: String) -> Bool {
        (["model_provider"] + CodexModelProvider.addressKeys).contains { toml.contains($0) }
    }

    private static func strings(of key: String, toml: String) -> [String] {
        var lines = toml.split(separator: "\n", omittingEmptySubsequences: false)[...]
        while let line = lines.popFirst() {
            let text = line.trimming(.whitespaces)
            // The keys of a table are other keys.
            if text.hasPrefix("[") { return [] }
            guard let equals = text.firstIndex(of: "="), text[..<equals].trimming(.whitespaces) == key else { continue }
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
