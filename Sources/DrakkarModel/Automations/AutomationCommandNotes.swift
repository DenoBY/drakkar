/// What the commands of an automation reach, as its agent's own sandbox holds them.
package struct AutomationCommandNotes: Sendable, Hashable {
    /// With any command on.
    package var any: String
    /// With only a list of commands on.
    package var only: String

    package init(any: String, only: String) {
        self.any = any
        self.only = only
    }
}
