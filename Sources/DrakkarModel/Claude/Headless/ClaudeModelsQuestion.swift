#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Asks `claude` which models its picker offers and which it goes to by itself: the control requests that open a
/// session of stream-json, with no prompt after them, so no model takes a turn.
package enum ClaudeModelsQuestion {
    package static let input = Data(
        [("models", "initialize"), ("settings", "get_settings")]
            .map { #"{"type":"control_request","request_id":"\#($0)","request":{"subtype":"\#($1)"}}"# + "\n" }
            .joined().utf8
    )

    /// - Parameters:
    ///   - usersModel: The model the user's settings choose, which `claude` does not read here; `nil` for none.
    ///   - settingsFile: The settings of the proxy; `nil` without one.
    /// - Returns: The arguments.
    package static func arguments(usersModel: String?, settingsFile: String?) -> [String] {
        var arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose"]
        arguments += ["--setting-sources", "", "--strict-mcp-config", "--no-session-persistence"]
        if let usersModel, let model = try? ClaudeHeadlessCommand.checkedModel(usersModel) {
            arguments += ["--model", model]
        }
        if let settingsFile { arguments += [ClaudeCommandLine.settingsOption, settingsFile] }
        return arguments
    }

    /// The model a tab of the user's starts with, by the settings file's `data` and `environment`, in the order
    /// `claude` takes them; `nil` when they choose none.
    package static func usersModel(inSettings data: Data?, environment: [String: String]) -> String? {
        let variable = "ANTHROPIC_MODEL"
        let settings = data.flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }
        let choices = [
            settings?["env"]?[variable]?.stringValue, environment[variable], settings?["model"]?.stringValue,
        ]
        return choices.lazy.compactMap(\.self).first { !$0.isEmpty }
    }

    package static func settings(env: [String: String]) throws(AgentHeadlessRefusal) -> String {
        var settings = ClaudeHeadlessSettings.Settings()
        settings.env = env
        return try ClaudeHeadlessSettings.encoded(settings)
    }

    // The answers tell the user's account and settings too: nothing but the models is kept of them.
    package static func told(in output: Data) -> ToldAgentModels? {
        let answers = output.split(separator: UInt8(ascii: "\n"))
            .compactMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0)) }
            .filter { $0["type"]?.stringValue == "control_response" }
            .compactMap { $0["response"]?["response"] }
        let offered = answers.lazy.compactMap { $0["models"]?.arrayValue }.first ?? []
        let models = offered.compactMap { model -> AgentModel? in
            guard let id = model["value"]?.stringValue, id != "default", model["overflow"]?.boolValue != true else {
                return nil
            }
            return AgentModel(id: id, label: model["displayName"]?.stringValue ?? id)
        }
        guard !models.isEmpty else { return nil }
        let applied = answers.lazy.compactMap { $0["applied"]?["model"]?.stringValue }.first
        return ToldAgentModels(models: models, defaultModel: applied.map { model(running: $0, of: offered) })
    }

    /// The `default` of the picker is left out of the names: its own is no model's.
    private static func model(running id: String, of offered: [JSONValue]) -> AgentModel {
        let named = offered.first { $0["resolvedModel"]?.stringValue == id && $0["value"]?.stringValue != "default" }
        return AgentModel(id: id, label: named?["displayName"]?.stringValue ?? id)
    }
}

package struct ClaudeToldNoModels: Error, UserFacingError {
    package let status: Int32

    package init(status: Int32) {
        self.status = status
    }

    package var sentence: String { "Claude Code named no models and ended with status \(status)." }
}
