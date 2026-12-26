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
}
