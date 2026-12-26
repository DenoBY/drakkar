/// The folders of a run at their real paths, checked: permission rules compare real paths.
package struct AgentHeadlessPlace: Sendable, Hashable {
    package let folder: String
    package let data: String
    package let files: String
    package let project: String?

    package init(
        folder: String,
        data: String,
        files: String,
        project: String?,
        isFolder: (String) -> Bool
    ) throws(AgentHeadlessRefusal) {
        self.folder = folder
        self.data = data
        self.files = files
        self.project = project
        guard isFolder(folder) else { throw Self.refusal("The automation's folder is gone.") }
        // A link in place of the folder fails here too: it resolves to somewhere else.
        guard PathKey.isStrictlyInside(data, folder) else {
            throw Self.refusal("The folder the agent writes to must be a real folder inside the automation's folder.")
        }
        guard !PathKey.isWithin(files, folder) else {
            throw Self.refusal("The files of a run must stay outside the automation's folder.")
        }
        // A rule reads the path as a pattern: a `*` would let the agent write in other folders.
        guard !data.unicodeScalars.contains(where: ScalarSet(charactersIn: "*?[]()\\").contains) else {
            throw Self.refusal("The agent can't be limited to its data folder: its path has one of * ? [ ] ( ) \\.")
        }
        if let project, !isFolder(project) {
            throw Self.refusal("The project's folder is gone: \(project)")
        }
    }

    private static func refusal(_ description: String) -> AgentHeadlessRefusal {
        AgentHeadlessRefusal(cause: .unusableFolder, description: description)
    }
}
