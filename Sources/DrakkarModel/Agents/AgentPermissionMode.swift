/// What the agent's own settings allow or refuse applies in every mode.
package struct AgentPermissionMode: Sendable, Hashable {
    package struct ID: RawRepresentable, Sendable, Hashable, Codable {
        package var rawValue: String

        package init(rawValue: String) {
            self.rawValue = rawValue
        }

        /// Asks first: every agent has it, and it stands in for a mode an agent doesn't have.
        package static let manual = ID(rawValue: "manual")
    }

    package var id: ID
    package var label: String
    package var explanation: String
    package var isUnsafe: Bool

    package init(id: ID, label: String, explanation: String, isUnsafe: Bool = false) {
        self.id = id
        self.label = label
        self.explanation = explanation
        self.isUnsafe = isUnsafe
    }
}
