/// What the tab that goes on with a session of a run without a terminal starts with, over the tab's own files.
package struct CodexContinuation: Sendable, Hashable {
    package var program: String
    /// The options of the tab's server; no secret is in them, a command line is no place for one.
    package var options: [String]
    package var environment: [String: String]

    package init(program: String, options: [String], environment: [String: String]) {
        self.program = program
        self.options = options
        self.environment = environment
    }
}
