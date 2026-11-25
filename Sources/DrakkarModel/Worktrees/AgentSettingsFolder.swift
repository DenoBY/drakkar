#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// An agent's folder of settings in a project, such as `.claude`, and what of it the machines of a project may keep the
/// same: the folder whole holds each machine's own settings and the agent's copies, so only what lies directly in it,
/// one folder or file at a time, is shared.
///
/// What may be shared is what the machines have there, found as it comes, never a fixed list; what is always each
/// machine's own (``machineOwn``), git's own folder and a git worktree, such as an agent's copy, never are.
package struct AgentSettingsFolder: Sendable, Hashable {
    /// Relative to the checkout, without slashes around: `.claude`.
    package var path: String
    /// Names offered first, in this order, when a machine has them: `skills`, `agents`, `commands`; the first is
    /// ticked when Share parts of `.claude/` opens.
    package var leading: [String]
    /// What in it stays each machine's own whatever is shared, by name: `settings.local.json`, `worktrees`.
    package var machineOwn: Set<String>
    /// What some of ``machineOwn`` hold, by name, for the user: `its permissions and paths` of `settings.local.json`.
    package var ownNotes: [String: String]
    /// The agent that reads it (``AgentFileSet/agent``), such as `claude`.
    package var agent: String
    /// The program that reads it (``AgentFileSet/reader``), such as `Claude Code`.
    package var reader: String

    package init(
        path: String,
        leading: [String],
        machineOwn: Set<String>,
        ownNotes: [String: String] = [:],
        agent: String,
        reader: String
    ) {
        self.path = path
        self.leading = leading
        self.machineOwn = machineOwn
        self.ownNotes = ownNotes
        self.agent = agent
        self.reader = reader
    }

    /// The folder as text shows it: `.claude/`.
    package var shownPath: String { path + "/" }

    /// True when `name`, directly in the folder, may be shared: not each machine's own nor git's folder.
    package func offers(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && name != ".git" && !machineOwn.contains(name)
    }

    /// The name of what the line `line` names directly in the folder, such as `agents` for `.claude/agents/`; `nil` for
    /// a line elsewhere, deeper, or of what each machine keeps its own.
    package func name(of line: String) -> String? {
        let path = WorkspaceCopyList.normalizedPath(line)
        let prefix = self.path + "/"
        guard path.hasPrefix(prefix) else { return nil }
        let name = String(path.dropFirst(prefix.count))
        return offers(name) ? name : nil
    }

    /// What Share parts of `.claude/` offers: each folder and file directly in it that any machine has and that may be
    /// shared, with the machines that have it and whether every machine shares it already.
    ///
    /// The ``leading`` names come first in their order, then the other folders, then the files, each by name.
    ///
    /// - Parameters:
    ///   - found: What each machine has directly in the folder, by name, true for a folder, in the order of the
    ///     machines; a machine that could not be read is left out. A git worktree is left out of it by the reader.
    ///   - isShared: Whether a line of the copy list is shared already, by its path: `.claude/skills`.
    /// - Returns: The choices; none when no machine has anything it may share.
    package func choices(
        found: [(machine: String, entries: [String: Bool])],
        isShared: (String) -> Bool
    ) -> [SharePart] {
        var kinds: [String: Bool] = [:]
        for (_, entries) in found {
            for (name, isFolder) in entries where offers(name) && kinds[name] == nil { kinds[name] = isFolder }
        }
        let order = { (name: String) in leading.firstIndex(of: name) ?? leading.count }
        let names = kinds.keys.sorted { lhs, rhs in
            let (left, right) = (order(lhs), order(rhs))
            if left != right { return left < right }
            if kinds[lhs] != kinds[rhs] { return kinds[lhs] == true }
            return lhs < rhs
        }
        return names.map { name in
            let line = path + "/" + name
            return SharePart(
                path: line,
                name: name,
                isFolder: kinds[name] ?? false,
                machines: found.filter { $0.entries[name] != nil }.map(\.machine),
                isShared: isShared(line)
            )
        }
    }

    /// The line `part` becomes, as a preset tagged with the agent: `.claude/skills`.
    package func preset(of part: SharePart) -> SyncPreset {
        SyncPreset(path: part.path, agent: agent, reader: reader, isFolder: part.isFolder)
    }
}

/// What a line names that each machine of a project keeps its own, so it is never kept the same on every machine.
package enum MachineOwnLine: Sendable, Hashable {
    /// An agent's settings folder whole, such as `.claude`: it holds each machine's own settings and agent copies.
    case settingsFolder(AgentSettingsFolder)
    /// What an agent's settings folder keeps each machine's own, or a line inside it: `settings.local.json`.
    case ownPart(AgentSettingsFolder, name: String)
    /// Git's own folder, or a line inside one.
    case git
    /// A folder of the agents' copies, such as `.claude/worktrees`, a line inside it, or one holding it.
    case agentCopies(String)
}

extension AgentRegistry {
    /// What of each machine's own the line `line` names; `nil` for a line every machine may keep the same.
    ///
    /// The same parts Share parts of `.claude/` never offers (``AgentSettingsFolder/offers(_:)``), and the agents'
    /// copies wherever the line reaches them. Compared ignoring case: on the Mac's disk `.Claude/` is `.claude/`.
    package func machineOwn(_ line: String) -> MachineOwnLine? {
        let path = WorkspaceCopyList.normalizedPath(line).lowercased()
        let steps = path.split(separator: "/").map(String.init)
        if steps.contains(".git") { return .git }
        for folder in settingsFolders {
            let root = folder.path.lowercased()
            if path == root { return .settingsFolder(folder) }
            guard WorkspaceCopyList.path(path, isIn: root) else { continue }
            let name = steps.dropFirst(root.split(separator: "/").count).first ?? ""
            let own = folder.machineOwn.first { $0.lowercased() == name }
            if name.isEmpty || own != nil { return .ownPart(folder, name: own ?? name) }
        }
        // The copies of every agent recognized, not only of those Drakkar runs: a line holding them would carry them.
        let copies = worktreeConventions.flatMap { convention in
            convention.pathRules.compactMap { rule in
                if case .insideWorktree(let folder) = rule { folder } else { nil }
            }
        }
        let reached = copies.first { folder in
            let folder = folder.lowercased()
            return path.isEmpty || WorkspaceCopyList.path(path, isIn: folder)
                || WorkspaceCopyList.path(folder, isIn: path)
        }
        return reached.map(MachineOwnLine.agentCopies)
    }
}

/// What Share parts of `.claude/` offers, directly in an agent's settings folder: `skills/ on This Mac and HardBox`.
package struct SharePart: Sendable, Hashable {
    /// The line it becomes, from the checkout: `.claude/skills`.
    package var path: String
    /// Its name in the settings folder: `skills`, `settings.json`.
    package var name: String
    package var isFolder: Bool
    /// The machines that have it, as the Machine select names them, in its order.
    package var machines: [String]
    /// True when every machine shares it already.
    package var isShared: Bool

    package init(path: String, name: String, isFolder: Bool, machines: [String], isShared: Bool) {
        self.path = path
        self.name = name
        self.isFolder = isFolder
        self.machines = machines
        self.isShared = isShared
    }

    /// Its name as a list shows it: a folder with its `/`, `skills/`.
    package var shownName: String { isFolder ? name + "/" : name }
}
