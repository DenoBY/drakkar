/// What an agent's adapter prepared for its starts, such as the files it wrote: only that agent's own code reads it.
package struct AgentOwnValue: Sendable, Hashable {
    private let value: any Sendable & Hashable

    package init(_ value: some Sendable & Hashable) {
        self.value = value
    }

    package func read<Value>(as type: Value.Type) -> Value? {
        value as? Value
    }

    package static func == (left: AgentOwnValue, right: AgentOwnValue) -> Bool {
        AnyHashable(left.value) == AnyHashable(right.value)
    }

    package func hash(into hasher: inout Hasher) {
        value.hash(into: &hasher)
    }
}
