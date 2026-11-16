#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// An agent a connection can be bound to: the agents of one project, by its root, or the agent of Scratch.
package enum ConnectionTarget: Sendable, Hashable {
    case project(String)
    case scratch
}

/// Whose agents get a connection: those of some projects, each by its root, and the agent of Scratch.
///
/// Nothing is bound by default: a connection bound to no one goes to no agent, only to the automations that turn it on
/// in their tools. Only the user binds, in Settings.
package struct ConnectionBinding: Sendable, Hashable {
    /// How Scratch is written among the roots: a root is a whole path, which never reads so.
    package static let scratchWord = "scratch"

    /// The roots of the projects, as the binding was written.
    package var projects: Set<String>
    package var scratch: Bool

    package init(projects: some Sequence<String> = [String](), scratch: Bool = false) {
        self.projects = Set(projects)
        self.scratch = scratch
    }

    /// Bound to nobody.
    package static let none = ConnectionBinding()

    package var isEmpty: Bool { projects.isEmpty && !scratch }

    /// The agents of both.
    package func union(_ other: ConnectionBinding) -> ConnectionBinding {
        ConnectionBinding(projects: projects.union(other.projects), scratch: scratch || other.scratch)
    }

    /// Whether the agents of `target` get it, roots compared as `key` writes them.
    ///
    /// - Parameters:
    ///   - target: The project or Scratch.
    ///   - key: Writes a root the way two spellings of one folder compare equal; `nil` for one that names nothing.
    /// - Returns: Whether they get it.
    package func includes(_ target: ConnectionTarget, by key: (String) -> String?) -> Bool {
        switch target {
        case .scratch:
            return scratch
        case .project(let root):
            guard let own = key(root) else { return false }
            return projects.contains { key($0) == own }
        }
    }

    /// The binding with `target` in or out.
    package func setting(_ target: ConnectionTarget, to isIn: Bool) -> ConnectionBinding {
        var binding = self
        switch target {
        case .scratch:
            binding.scratch = isIn
        case .project(let root):
            if isIn { binding.projects.insert(root) } else { binding.projects.remove(root) }
        }
        return binding
    }

    /// The roots, then Scratch, as files keep it.
    package var words: [String] {
        projects.sorted() + (scratch ? [Self.scratchWord] : [])
    }

    /// Reads the binding from its words; a word that is neither a whole path nor Scratch is left out.
    package init(words: [String]) {
        self.init(
            projects: words.filter { $0.hasPrefix("/") },
            scratch: words.contains(Self.scratchWord)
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
