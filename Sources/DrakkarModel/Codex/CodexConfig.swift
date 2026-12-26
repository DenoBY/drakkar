/// Settings of one run of Codex, as `-c <key>=<TOML value>` gives them over the user's `config.toml`.
package enum CodexConfig {
    package static func option(_ key: String, _ value: String) -> [String] { ["-c", "\(key)=\(value)"] }

    /// A JSON string is a basic string of TOML too.
    package static func text(_ value: String) -> String { JSONText.quoted(value) }

    package static func list(_ values: [String]) -> String {
        "[\(values.map(text).joined(separator: ","))]"
    }

    package static func table(_ entries: KeyValuePairs<String, String>) -> String {
        "{\(entries.map { "\(text($0.key))=\($0.value)" }.joined(separator: ","))}"
    }

    /// `value` of a JSON file as the same value in TOML, which has no `null`: a field without a value is left out.
    package static func value(_ value: JSONValue) -> String {
        switch value {
        case .string(let string): return text(string)
        case .bool(let bool): return bool ? "true" : "false"
        case .number(let number): return Int(exactly: number).map(String.init) ?? "\(number)"
        case .array(let values): return "[\(values.map(self.value).joined(separator: ","))]"
        case .object(let fields):
            let filled = fields.filter { $0.value != .null }.sorted { $0.key < $1.key }
            return "{\(filled.map { "\(text($0.key))=\(self.value($0.value))" }.joined(separator: ","))}"
        case .null: return text("null")
        }
    }
}
