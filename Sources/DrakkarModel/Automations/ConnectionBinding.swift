#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// An agent at work: one of a project, by its root, or the agent of Scratch.
package enum ConnectionTarget: Sendable, Hashable {
    case project(String)
    case scratch
}

/// Whose agents get a connection: those of some projects, each by its root, or of all of them.
///
/// The agent of Scratch gets every one. Nothing is bound by default: a connection bound to no project goes to no
/// project's agent, only to Scratch and to the automations that turn it on in their tools. Only the user binds, in
/// Settings.
package struct ConnectionBinding: Sendable, Hashable {
    /// The roots of the projects, as the binding was written; kept while ``allProjects`` is on, to come back to.
    package var projects: Set<String>
    /// Projects added later too.
    package var allProjects: Bool

    package init(projects: some Sequence<String> = [String](), allProjects: Bool = false) {
        self.projects = Set(projects)
        self.allProjects = allProjects
    }

    /// Bound to nobody.
    package static let none = ConnectionBinding()

    package var isEmpty: Bool { !allProjects && projects.isEmpty }

    /// The agents of both.
    package func union(_ other: ConnectionBinding) -> ConnectionBinding {
        ConnectionBinding(projects: projects.union(other.projects), allProjects: allProjects || other.allProjects)
    }

    package func intersection(_ other: ConnectionBinding) -> ConnectionBinding {
        switch (allProjects, other.allProjects) {
        case (true, true): ConnectionBinding(allProjects: true)
        case (true, false): other
        case (false, true): self
        case (false, false): ConnectionBinding(projects: projects.intersection(other.projects))
        }
    }

    /// Whether the agents of `target` get it, roots compared as `key` writes them; Scratch's always do.
    ///
    /// - Parameters:
    ///   - target: The project or Scratch.
    ///   - key: Writes a root the way two spellings of one folder compare equal; `nil` for one that names nothing.
    /// - Returns: Whether they get it.
    package func includes(_ target: ConnectionTarget, by key: (String) -> String?) -> Bool {
        switch target {
        case .scratch:
            return true
        case .project(let root):
            guard let own = key(root) else { return false }
            return allProjects || projects.contains { key($0) == own }
        }
    }

    /// The binding with the project at `root` in or out.
    package func setting(project root: String, to isIn: Bool) -> ConnectionBinding {
        var binding = self
        if isIn { binding.projects.insert(root) } else { binding.projects.remove(root) }
        return binding
    }

    package func setting(allProjects: Bool) -> ConnectionBinding {
        ConnectionBinding(projects: projects, allProjects: allProjects)
    }

    // A Drakkar or a host from before it leaves the word out and gives the connection to the listed projects alone.
    private static let allProjectsWord = "*"

    /// The roots, as files keep them, `*` first for all projects.
    package var words: [String] {
        (allProjects ? [Self.allProjectsWord] : []) + projects.sorted()
    }

    /// Reads the binding from its words; a word that is neither `*` nor a whole path is left out.
    package init(words: [String]) {
        self.init(
            projects: words.filter { $0.hasPrefix("/") },
            allProjects: words.contains(Self.allProjectsWord)
        )
    }
}

extension ConnectionBinding: Codable {
    package init(from decoder: any Decoder) throws {
        self.init(words: try decoder.singleValueContainer().decode([String].self))
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(words)
    }
}
