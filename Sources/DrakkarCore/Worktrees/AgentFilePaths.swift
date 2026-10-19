/// Paths of agent files against the files and folders a side could not read.
package enum AgentFilePaths {
    /// Whether `path` is one of `unreadable` or lies inside one of them.
    package static func isUnder(_ path: String, anyOf unreadable: some Collection<String>) -> Bool {
        unreadable.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    /// The paths of `unreadable` that are not inside another of them, each once.
    ///
    /// A folder one side could not read stands for whatever another side could not read inside it.
    package static func outermost(_ unreadable: [String]) -> Set<String> {
        let all = Set(unreadable)
        return all.filter { path in !all.contains { path.hasPrefix($0 + "/") } }
    }
}
