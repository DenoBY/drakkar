package struct AgentSessionAddress: Sendable, Hashable {
    package var name: String
    package var tool: String

    package init(name: String, tool: String) {
        self.name = name
        self.tool = tool
    }
}
