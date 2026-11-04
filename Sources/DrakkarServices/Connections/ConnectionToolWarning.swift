import Foundation

/// Which tools run commands, by name only, for the warning next to their checkbox.
///
/// A server's other tools may run commands too; only their names are known, so they get no warning.
package enum ConnectionToolWarning {
    private static let startTask = "drakkar.start_task"
    private static let commandTools: Set<Substring> = ["exec", "bash", "shell"]

    /// Returns whether to warn about a tool.
    ///
    /// - Parameter name: The name as the Tools tab shows it, `<connection>.<tool>`, or a bare `bash`.
    /// - Returns: True for `.exec` at the end, `bash`, `shell` and `drakkar.start_task`.
    package static func runsCommands(_ name: String) -> Bool {
        let lowered = name.lowercased()
        if lowered == startTask { return true }
        return lowered.split(separator: ".").last.map(commandTools.contains) ?? false
    }
}
