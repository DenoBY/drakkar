/// What reading an agent's hook leaves to log: the reader of the hooks writes it to the log of its machine.
package struct AgentHookLog: Sendable, Hashable {
    /// The part logged in the clear: names, ids and states.
    package var message: String
    /// The part that may hold the user's words, such as a task's description: a log keeps it private.
    package var detail: String

    package init(message: String, detail: String) {
        self.message = message
        self.detail = detail
    }
}
