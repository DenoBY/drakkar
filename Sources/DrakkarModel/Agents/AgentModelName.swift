package enum AgentModelName {
    /// A name that starts with `-` would read as an option of the program.
    package static func isUsable(_ name: String) -> Bool { !name.isEmpty && !name.hasPrefix("-") }
}
