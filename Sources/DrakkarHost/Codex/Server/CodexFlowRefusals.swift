import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Reads what the script of a tab wrote of the lines of its flow Codex did not take (``CodexScripts``).
enum CodexFlowRefusals {
    /// Each entry starts with the separator and the line's place, empty for a refusal of all hooks together; the rest is
    /// Codex's own last words, or the message of its server that tells.
    static func read(_ record: String) -> [FlowRefusal] {
        record.split(separator: "\u{1E}").map { entry in
            let parts = entry.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            let line = String(parts[0])
            return FlowRefusal(line: line.isEmpty ? nil : line, answer: answer(parts.count > 1 ? String(parts[1]) : ""))
        }
    }

    private static let commandLinePrefix = "Error: "

    private static func answer(_ said: String) -> String {
        let text = said.trimming(.whitespacesAndNewlines)
        guard let message = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) else {
            return text.isEmpty
                ? "Codex did not answer."
                : text.hasPrefix(commandLinePrefix) ? String(text.dropFirst(commandLinePrefix.count)) : text
        }
        if let summary = message["params"]?["summary"]?.stringValue { return summary.trimming(.whitespacesAndNewlines) }
        let told = (message["result"]?["data"]?.arrayValue ?? []).flatMap { folder in
            (folder["warnings"]?.arrayValue ?? []) + (folder["errors"]?.arrayValue ?? [])
        }
        let words = told.compactMap { $0.stringValue ?? $0["message"]?.stringValue }
        return words.isEmpty ? "Codex does not list this hook." : words.joined(separator: "\n")
    }
}
