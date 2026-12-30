package enum AgentTurnWords {
    package static func usageLimit(_ reset: String?) -> String {
        "Usage limit" + (reset.map { " · \($0)" } ?? "")
    }

    /// The error class of a failed turn in words: `server_error` → `server error`; `nil` for `unknown`.
    package static func failureReason(_ error: String) -> String? {
        let words = error.replacing("_", with: " ").trimming(.whitespacesAndNewlines)
        return words.isEmpty || words == "unknown" ? nil : words
    }
}
