/// What is wrong with the arguments of a tool, in one sentence for the agent.
package struct ParseError: Error, Sendable, Hashable {
    package var message: String

    init(_ message: String) {
        self.message = message
    }
}
