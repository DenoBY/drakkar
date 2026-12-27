/// The model a run without a terminal goes to when it names none.
///
/// Such a run passes the user's `config.toml` by, its `model` too, but for the model of a provider chosen there
/// (``CodexModelProvider/model``).
package enum CodexDefaultModel {
    /// - Parameters:
    ///   - answer: The answer to `config/read` with its layers, the strongest first.
    ///   - listed: The rows of `model/list`.
    /// - Returns: The model's id; `nil` when the answers do not say.
    package static func id(in answer: JSONValue, listed: [JSONValue]) -> String? {
        guard let config = answer["config"] else { return nil }
        let configured: String?
        if CodexModelProvider.isChosen(in: config) {
            configured = config["model"]?.stringValue
        } else {
            guard let layers = answer["layers"]?.arrayValue else { return nil }
            configured = layers.lazy.filter(isReadByRun).compactMap { $0["config"]?["model"]?.stringValue }.first
        }
        return configured ?? listed.first { $0["isDefault"]?.boolValue == true }?["model"]?.stringValue
    }

    private static func isReadByRun(_ layer: JSONValue) -> Bool {
        let source = layer["name"]?["type"]?.stringValue
        return source != "user" && source != "project" && layer["disabledReason"]?.stringValue == nil
    }
}
