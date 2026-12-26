/// The skills of a project's `.claude/skills`: Codex looks only in `.agents/skills` and `.codex/skills` itself.
package struct CodexProjectSkills: Sendable, Hashable {
    package struct Skill: Sendable, Hashable {
        package var folder: String
        package var name: String
        package var setsUpServers: Bool

        package init(folder: String, text: String, otherFiles: [FlowLineFile]) {
            self.folder = folder
            let name = Frontmatter.split(text).0.value("name") ?? ""
            self.name = name.isEmpty ? PathText.lastPart(of: folder) : name
            setsUpServers = !CodexRunningFiles.skillSettings(otherFiles).isEmpty
        }
    }

    package struct KnownToCodex: Sendable, Hashable {
        package var name: String
        package var file: String

        package init(name: String, file: String) {
            self.name = name
            self.file = file
        }
    }

    package var folder: String
    package var isTrusted: Bool
    package var skills: [Skill]

    package init(folder: String, isTrusted: Bool, skills: [Skill]) {
        self.folder = folder
        self.isTrusted = isTrusted
        self.skills = skills
    }

    /// The folders of skills to give Codex: the whole folder when it may have every skill of it, as Codex then finds one
    /// added later too.
    ///
    /// Of two skills with one name Codex shows both and takes neither by its name, so one it has from elsewhere, such as a
    /// flow's, is not given. The same file reached over a link it shows once itself.
    package func roots(besides known: [KnownToCodex]) -> [String] {
        let files = Dictionary(grouping: known, by: \.name).mapValues { $0.map { PathKey.real($0.file) } }
        let given = skills.filter { skill in
            guard isTrusted || !skill.setsUpServers else { return false }
            let own = PathKey.real(PathText.appending("SKILL.md", to: skill.folder))
            return (files[skill.name] ?? []).allSatisfy { $0 == own }
        }
        guard !given.isEmpty else { return [] }
        return isTrusted && given.count == skills.count ? [folder] : given.map(\.folder)
    }
}
