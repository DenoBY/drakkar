/// What the tab that goes on with a session of an automation starts with, over the tab's own files.
package struct CodexAutomationFiles: Sendable, Hashable {
    /// The options of the tab's server; no secret is in them, a command line is no place for one.
    package var options: [String]
    package var environment: [String: String]

    package init(options: [String], environment: [String: String]) {
        self.options = options
        self.environment = environment
    }
}
