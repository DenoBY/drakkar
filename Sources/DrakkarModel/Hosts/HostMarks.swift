/// The folders inside a host's folder where the machines sharing a home mark the versions they run, each mark a
/// file `<version>@<machine key>`: the host counts the other machines by them, and so does the Mac's removal script.
package enum HostMarks {
    /// The marks of the host's own versions.
    package static let folder = "marks"

    /// Every folder of marks, by path inside the host's folder: the host's own and those of the agents it installs,
    /// each in the agent's own folder there (``AgentKind/hostFolder``).
    package static let folders =
        [folder] + AgentKind.agents.filter { $0.isAble(to: .servers) }.map { "\($0.hostFolder)/\(folder)" }
}

extension AgentKind {
    /// The folder inside a host's folder for the agent the host installs for its agents.
    package var hostFolder: String { name }
}
