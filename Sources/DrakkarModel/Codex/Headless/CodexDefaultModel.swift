/// The model Ask goes to until the user picks one there: the one a tab of the user's starts with.
///
/// A run without a terminal passes the user's `config.toml` by, its `model` too: it is named to the run.
package enum CodexDefaultModel {
    /// - Parameters:
    ///   - answer: The answer to `config/read`.
    ///   - listed: The rows of `model/list`.
    /// - Returns: The model's id; `nil` when the answers do not say.
    package static func id(in answer: JSONValue, listed: [JSONValue]) -> String? {
        guard let config = answer["config"] else { return nil }
        return config["model"]?.stringValue
            ?? listed.first { $0["isDefault"]?.boolValue == true }?["model"]?.stringValue
    }
}
