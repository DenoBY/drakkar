#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Asks `claude` which models its picker offers: the control request that opens a session of stream-json, with no
/// prompt after it, so no model takes a turn.
package enum ClaudeModelsQuestion {
    package static let input = Data(
        (#"{"type":"control_request","request_id":"models","request":{"subtype":"initialize"}}"# + "\n").utf8
    )

    package static func arguments(settingsFile: String?) -> [String] {
        var arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose"]
        arguments += ["--setting-sources", "", "--strict-mcp-config", "--no-session-persistence"]
        if let settingsFile { arguments += [ClaudeCommandLine.settingsOption, settingsFile] }
        return arguments
    }

    package static func settings(env: [String: String]) throws(AgentHeadlessRefusal) -> String {
        var settings = ClaudeHeadlessSettings.Settings()
        settings.env = env
        return try ClaudeHeadlessSettings.encoded(settings)
    }

    // The answer tells the user's account too: nothing but the models is kept of it.
    package static func models(in output: Data) -> [AgentModel]? {
        let messages = output.split(separator: UInt8(ascii: "\n")).lazy
            .compactMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0)) }
        guard let answer = messages.first(where: { $0["type"]?.stringValue == "control_response" }) else { return nil }
        let models = (answer["response"]?["response"]?["models"]?.arrayValue ?? []).compactMap { model -> AgentModel? in
            guard let id = model["value"]?.stringValue, id != "default", model["overflow"]?.boolValue != true else {
                return nil
            }
            return AgentModel(id: id, label: model["displayName"]?.stringValue ?? id)
        }
        return models.isEmpty ? nil : models
    }
}

package struct ClaudeToldNoModels: Error, UserFacingError {
    package let status: Int32

    package init(status: Int32) {
        self.status = status
    }

    package var sentence: String { "Claude Code named no models and ended with status \(status)." }
}
