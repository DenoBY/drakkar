import DrakkarModel

/// The variables a script of an automation gets.
enum AutomationScriptEnvironment {
    /// The variable that tells a script when the automation last ran, empty for never.
    static let lastRun = "LAST_RUN"
    /// The variable that names the one folder a script may write.
    static let dataFolder = "DRAKKAR_DATA"
    /// The variable that names the file with the result, for `Run after`.
    static let result = "DRAKKAR_RESULT"
    /// The folder the script's `PATH` starts with, for the `ssh` of its connections; it never reaches the script.
    static let pathPrefix = "DRAKKAR_SSH_BIN"

    /// Returns what a script gets of `environment`: the user's own, without Drakkar's variables, an agent session's
    /// (`sessions`), and what reads as a secret: a script gets secrets only by name, from its connection.
    static func variables(from environment: [String: String], sessions: [SessionVariables]) -> [String: String] {
        SessionVariables.cleaned(environment, sessions: sessions).filter { name, _ in
            !name.hasPrefix("DRAKKAR_") && !AppProcessVariables.contains(name) && !SecretVariableName.matches(name)
        }
    }
}
