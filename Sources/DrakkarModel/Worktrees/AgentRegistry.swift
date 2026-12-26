#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What an agent's adapter tells general code about the agent's files, copies and locks.
package struct AgentProfile: Sendable {
    package var kind: AgentKind
    /// The files the agent reads its instructions and settings from, which workspaces sync.
    package var files: AgentFileSet
    /// Where the agent puts its copies and what it leaves in their gitdir.
    package var worktrees: AgentWorktreeConvention
    /// Copy-list lines a project copies when it names none, such as the agent's settings a workspace keeps
    /// its own.
    package var defaultCopy: [String]
    /// The agent's folder of settings in a project and the folders of it the machines may share, which Share parts of
    /// `.claude/` and Add file or folder of the files every machine keeps the same offer; `nil` for none.
    package var settingsFolder: AgentSettingsFolder?
    /// A file in the repository, relative to its root, listing in gitignore syntax the ignored files the agent
    /// copies into its worktrees, such as `.worktreeinclude`: the project's copy list when it has no
    /// `.drakkar/workspace/workspace.json` one; `nil` for an agent without one.
    package var copyListFile: String?
    /// Reads a reason the agent gives `git worktree lock`; `nil` for one it did not write.
    package var readLock: @Sendable (String) -> AgentLock?
    /// What the interface says about the agent's program; `nil` says nothing of it.
    package var program: AgentProgram?

    package init(
        kind: AgentKind,
        files: AgentFileSet,
        worktrees: AgentWorktreeConvention,
        defaultCopy: [String] = [],
        settingsFolder: AgentSettingsFolder? = nil,
        copyListFile: String? = nil,
        readLock: @escaping @Sendable (String) -> AgentLock? = { _ in nil },
        program: AgentProgram? = nil
    ) {
        self.kind = kind
        self.files = files
        self.worktrees = worktrees
        self.defaultCopy = defaultCopy
        self.settingsFolder = settingsFolder
        self.copyListFile = copyListFile
        self.readLock = readLock
        self.program = program
    }
}

/// What an agent's adapter tells the interface about the agent's program, in the words hints use.
package struct AgentProgram: Sendable, Hashable {
    /// The command that resumes a session.
    package var resumeCommand: String
    /// The folder the agent keeps its sessions in, from the home: `~/…`.
    package var sessionsFolder: String
    /// Where the agent reads the rules and skills of the folder it starts in.
    package var folderRules: String
    /// The user's settings file of the agent, from the home: `~/…`.
    package var settingsFile: String

    package init(resumeCommand: String, sessionsFolder: String, folderRules: String, settingsFile: String) {
        self.resumeCommand = resumeCommand
        self.sessionsFolder = sessionsFolder
        self.folderRules = folderRules
        self.settingsFile = settingsFile
    }
}

/// The agents Drakkar runs, by kind, as their adapters describe them; the composition root makes it and
/// hands it to the code that needs their files, copies or locks.
package struct AgentRegistry: Sendable {
    private let profiles: [AgentKind: AgentProfile]

    /// Makes the registry; a later profile of the same kind replaces an earlier one.
    package init(_ profiles: [AgentProfile]) {
        self.profiles = Dictionary(profiles.map { ($0.kind, $0) }) { _, later in later }
    }

    /// The profile of an agent, `nil` for a kind no adapter describes.
    package subscript(kind: AgentKind) -> AgentProfile? {
        profiles[kind]
    }

    /// Every profile, in the order of ``AgentKind/agents``.
    package var all: [AgentProfile] {
        AgentKind.agents.compactMap { profiles[$0] }
    }

    /// The files of every agent, in the agents' order.
    package var fileSets: [AgentFileSet] {
        all.map(\.files)
    }

    /// The files of the agent that owns the first of `roots` an agent owns, else of the first agent, with what no
    /// agent ever carries; `nil` without agents.
    ///
    /// A copy's record of synced roots names that one agent; each root keeps to its own agent's rules all the same,
    /// as every agent's never-carried paths lie in that agent's roots.
    package func fileSet(syncing roots: [String]) -> AgentFileSet? {
        let sets = fileSets
        let owner = roots.lazy.compactMap { root in
            sets.first { files in files.roots.contains { PathKey.isWithin(root, $0) } }
        }.first
        guard var set = owner ?? sets.first else { return nil }
        set.neverCarried = sets.flatMap(\.neverCarried)
        set.ignoredNames = sets.reduce(into: []) { $0.formUnion($1.ignoredNames) }
        return set
    }

    /// The roots of every agent's files as presets of the copy list, in the agents' order.
    package var presets: [SyncPreset] {
        var presets: [SyncPreset] = []
        for files in fileSets {
            for root in files.roots {
                if let index = presets.firstIndex(where: { $0.path == root }) {
                    presets[index].agents.append(files.agent)
                    presets[index].readers.append(files.reader)
                } else {
                    let isFolder = files.folders.contains(root)
                    presets.append(
                        SyncPreset(path: root, agents: [files.agent], readers: [files.reader], isFolder: isFolder)
                    )
                }
            }
        }
        return presets
    }

    /// The preset a copy-list line names, such as `.claude` for `/.claude/`; `nil` for any other line.
    package func preset(named line: String) -> SyncPreset? {
        let path = WorkspaceCopyList.normalizedPath(line)
        return presets.first { $0.path == path }
    }

    /// Presets that stand for the rest in a sentence, such as `.claude/ and CLAUDE.md`: each agent's first
    /// folder and first file.
    package var presetExamples: String {
        let presets = presets
        var shown: [String] = []
        for files in fileSets {
            let own = presets.filter { $0.agents.contains(files.agent) }
            for example in [own.first(where: \.isFolder), own.first { !$0.isFolder }].compactMap(\.?.shownPath)
            where !shown.contains(example) {
                shown.append(example)
            }
        }
        return Self.sentence(shown)
    }

    /// Every agent's roots as text names them, such as `CLAUDE.md, .claude/ and CLAUDE.local.md`.
    ///
    /// - Parameter slash: Whether a folder is written with its `/`.
    /// - Returns: The roots joined as a sentence does.
    package func rootsSentence(slash: Bool) -> String {
        Self.sentence(presets.map { slash ? $0.shownPath : $0.path })
    }

    /// Every agent's folder of settings, in the agents' order (``AgentProfile/settingsFolder``).
    package var settingsFolders: [AgentSettingsFolder] {
        all.compactMap(\.settingsFolder)
    }

    /// What a project copies when it names nothing: local env files and each agent's settings that a
    /// workspace keeps its own.
    package var defaultCopy: [String] {
        [".env*"] + all.flatMap(\.defaultCopy)
    }

    /// The agents' copy-list files (``AgentProfile/copyListFile``), in the order the first one present is
    /// read.
    package var copyListFiles: [String] {
        all.compactMap(\.copyListFile)
    }

    /// The worktree conventions of the agents Drakkar runs, then those it only recognises, in the order a
    /// path rule is tried.
    package var worktreeConventions: [AgentWorktreeConvention] {
        let own = all.map(\.worktrees)
        let run = Set(own.map(\.id))
        return own + AgentWorktreeConventions.recognized.filter { !run.contains($0.id) }
    }

    /// The folders inside a checkout where the agents Drakkar runs put their own copies, such as
    /// `.claude/worktrees`.
    package var copyFolders: [String] {
        all.flatMap { profile in
            profile.worktrees.pathRules.compactMap { rule in
                if case .insideWorktree(let folder) = rule { folder } else { nil }
            }
        }
    }

    /// The convention of the agent whose `WorktreeCreate` hook makes subagents' copies under the workspace
    /// root: the first that asks for such copies, as a copy's marker names no agent.
    package var copyMaker: AgentWorktreeConvention? {
        all.lazy.map(\.worktrees).first { $0.subagentCopies != nil }
    }

    /// Reads a lock reason with each agent's adapter; `nil` when none of them wrote it.
    package func readLock(_ reason: String) -> AgentLock? {
        all.lazy.compactMap { $0.readLock(reason) }.first
    }

    /// Joins words as a sentence does: `a`, `a and b`, `a, b and c`.
    private static func sentence(_ words: [String]) -> String {
        guard let last = words.last else { return "" }
        return words.count == 1 ? last : words.dropLast().joined(separator: ", ") + " and " + last
    }
}
