/// Which functions of Codex a run without a terminal works with.
///
/// A server takes each new Codex by itself, and one may turn on a way past the frame that nobody here looked at yet: a
/// run therefore turns off every function that is on, except these.
package enum CodexRunFeatures {
    static let hooks = "hooks"
    private static let commandsAndEdits: Set<String> = [
        "shell_tool", "unified_exec", "shell_snapshot", "code_mode_host", "code_mode_interrupt",
    ]
    private static let readingBySandbox: Set<String> = ["view_image"]
    private static let subagents: Set<String> = ["multi_agent"]
    private static let limitsOfTheRun: Set<String> = ["write_stdin_approval", "untrusted_as_tool_output"]
    private static let wayToTheModel: Set<String> = [
        "api_key_model_discovery", "enable_request_compression", "system_proxy_fallback",
        "unbounded_connection_retries",
    ]
    package static let kept = commandsAndEdits.union(readingBySandbox).union(subagents).union(limitsOfTheRun)
        .union(wayToTheModel)

    package static func turnedOff(of told: [JSONValue]) -> [String] {
        told.compactMap { feature in
            // The user's settings, which a run ignores, may turn off there what is on in the run.
            let mayBeOn = feature["enabled"]?.boolValue != false || feature["defaultEnabled"]?.boolValue != false
            guard mayBeOn, let name = feature["name"]?.stringValue, name != hooks, !kept.contains(name) else {
                return nil
            }
            return name
        }
    }
}
