import DrakkarModel

extension GitLogStore {
    /// The start of the keys of a project's groups in the branch tree of a folder of several repositories.
    package static let projectGroup = "Project/"

    /// True when the branch tree's `group` starts open, before the user opens or closes it.
    package func opensByDefault(_ group: String) -> Bool {
        Self.opensByDefault(group, refs: refs, projects: projects)
    }

    /// True when the branch tree's `group` starts open: Local and the folder of the current branch, so the current
    /// branch shows.
    ///
    /// Remote and the other folders of Local start closed; a remote's folder opens with Remote. In a folder of
    /// several repositories each project starts closed, its groups keyed `Project/web/Local/feature`.
    /// - Parameters:
    ///   - group: `Local`, `Remote`, `Local/feature`, `Project/web` or a group of a project.
    ///   - refs: The branches of a single repository.
    ///   - projects: The repositories of a folder of several, with their branches.
    /// - Returns: Whether it starts open.
    package static func opensByDefault(_ group: String, refs: [BranchRef], projects: [LogProject]) -> Bool {
        var key = Substring(group)
        var refs = refs
        if key.hasPrefix(projectGroup) {
            let rest = key.dropFirst(projectGroup.count)
            guard let slash = rest.firstIndex(of: "/") else { return false }
            let name = String(rest[..<slash])
            refs = projects.first { $0.name == name }?.refs ?? []
            key = rest[rest.index(after: slash)...]
        }
        if key == "Local" { return true }
        if key == "Remote" { return false }
        guard key.hasPrefix("Local/") else { return true }
        let folder = key.dropFirst("Local/".count) + "/"
        return refs.contains { $0.kind == .local && $0.isCurrent && $0.name.hasPrefix(folder) }
    }
}
