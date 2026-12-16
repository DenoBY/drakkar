/// A command an agent's adapter puts in Drakkar's shells, such as `claude`, so that a run typed there
/// reports to its pane.
package struct ShellCommand: Sendable, Hashable {
    /// The command's name: the file name of its shim in the shim folder and the name of its shell function.
    package var name: String
    /// Variables a shell pane empties: a Drakkar started from inside the agent inherits them, and the
    /// shim would take every run for a nested one. libghostty cannot unset, so they are emptied.
    package var emptiedVariables: [String]

    package init(name: String, emptiedVariables: [String] = []) {
        self.name = name
        self.emptiedVariables = emptiedVariables
    }
}
