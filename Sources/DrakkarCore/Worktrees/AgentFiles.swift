import Foundation

/// The files an agent reads its instructions, skills and settings from, which a project may keep out
/// of git: each workspace gets its own copy of them, and Drakkar carries their edits between it and its
/// base when one's branch is merged into the other; an agent copy links to its parent's.
package struct AgentFileSet: Sendable, Hashable {
    /// The agent the files belong to, such as `claude`.
    package var agent: String
    /// The program that reads the files, as people know it, such as `Claude Code`.
    package var reader: String
    /// Files and folders relative to the checkout, such as `CLAUDE.md`, `.claude`, `CLAUDE.local.md`.
    package var roots: [String]
    /// The roots that are folders, such as `.claude`.
    package var folders: Set<String>
    /// Paths inside the roots that stay where they are: never copied, compared or carried.
    package var neverCarried: [String]
    /// File names never compared or carried at any depth, such as Finder's `.DS_Store`.
    package var ignoredNames: Set<String>

    package init(
        agent: String,
        reader: String,
        roots: [String],
        folders: Set<String> = [],
        neverCarried: [String],
        ignoredNames: Set<String> = [".DS_Store"]
    ) {
        self.agent = agent
        self.reader = reader
        self.roots = roots
        self.folders = folders
        self.neverCarried = neverCarried
        self.ignoredNames = ignoredNames
    }

    /// Claude Code's: `CLAUDE.md`, `.claude/` and `CLAUDE.local.md`, without the per-workspace
    /// `settings.local.json` and the runtime state Claude Code keeps there.
    ///
    /// That state is what Claude Code 2.1.302 adds to `info/exclude` under `# claude-code-runtime`
    /// (its worktrees, `/loop`'s scheduled tasks, checkpoints…): a workspace's own, never an edit; an
    /// agent copy, linked, shares its parent's.
    package static let claude = AgentFileSet(
        agent: "claude",
        reader: "Claude Code",
        roots: ["CLAUDE.md", ".claude", "CLAUDE.local.md"],
        folders: [".claude"],
        neverCarried: [
            ".claude/worktrees", ".claude/settings.local.json", ".claude/scheduled_tasks.lock",
            ".claude/scheduled_tasks.json", ".claude/routines/.state", ".claude/checkpoints", ".claude/mailbox",
            ".claude/agent-registry.json", ".claude/agent-memory-local", ".claude/first-run",
            ".claude/assistant-daemon-state.json",
        ]
    )

    /// The files of every agent Drakkar runs.
    package static let all: [AgentFileSet] = [.claude]

    /// Largest file merged line by line; a larger one is carried whole.
    package static let textLimit = 8 * 1024 * 1024
    /// Bytes looked at for a NUL, as git does, to tell a binary file.
    package static let binaryProbe = 8000

    /// The set with other roots, such as those a copy's record names: what is never carried stays.
    package func with(roots: [String]) -> AgentFileSet {
        var set = self
        set.roots = roots
        return set
    }

    /// True when `path`, relative to the checkout, is one the set carries: a root or inside one.
    package func carries(_ path: String) -> Bool {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return false }
        guard roots.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) else { return false }
        if let name = components.last, ignoredNames.contains(String(name)) { return false }
        return !neverCarried.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    /// The root a copy-list pattern names, such as `.claude` for `.claude/skills/`; `nil` for a pattern
    /// that names no root or only what the set never carries.
    ///
    /// A glob counts only past a root named literally (`.claude/*.json`): `*.md` is not `CLAUDE.md`'s
    /// pattern. A negation (`!CLAUDE.md`) names nothing to copy.
    package func agentRoot(ofPattern pattern: String) -> String? {
        guard !pattern.hasPrefix("!") else { return nil }
        var path = pattern.hasPrefix("/") ? String(pattern.dropFirst()) : pattern
        while true {
            if path.hasSuffix("/") {
                path.removeLast()
            } else if path.hasSuffix("/**") {
                path.removeLast(3)
            } else {
                break
            }
        }
        guard path.contains(where: { "*?[".contains($0) }) else {
            return carries(path) ? path.split(separator: "/").first.map(String.init) : nil
        }
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard let first = components.first.map(String.init), roots.contains(first),
            components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." })
        else { return nil }
        return neverCarried.contains { path == $0 || path.hasPrefix($0 + "/") } ? nil : first
    }

    /// True when `content` is text a line merge may join: no NUL in its first bytes and not too large.
    package static func isText(_ content: Data) -> Bool {
        content.count <= textLimit && !content.prefix(binaryProbe).contains(0)
    }
}

/// One agent file as it is on disk; two are the same file when they are equal.
package struct AgentFileState: Sendable, Hashable {
    package enum Kind: Sendable, Hashable {
        case file(executable: Bool)
        /// A symbolic link, compared and carried by the path it holds, never followed.
        case link
    }

    package var kind: Kind
    /// SHA-256 of the contents, or of the path a link holds, in lowercase hex.
    package var digest: String
    /// True for a file a line merge may join (``AgentFileSet/isText(_:)``).
    package var isText: Bool

    package init(kind: Kind, digest: String, isText: Bool) {
        self.kind = kind
        self.digest = digest
        self.isText = isText
    }
}

/// Which way agent files go.
package enum AgentFilesDirection: String, Sendable, Hashable, Codable {
    /// From the copy into its base: the copy's branch was merged there.
    case toBase
    /// From the base into the copy: the base's branch was merged into the copy's.
    case fromBase
}

/// An agent file that could not be carried: both sides changed it, or it is not fit to go.
package struct AgentFileConflict: Sendable, Hashable, Codable {
    package enum Reason: String, Sendable, Hashable, Codable {
        /// Both sides changed the same lines.
        case bothChanged
        /// The copy's file still holds a conflict Drakkar's join wrote there (``AgentFilesRecord/marked``):
        /// its markers would land in the base.
        case markers
        /// One side deleted the file, the other changed it.
        case deletedOnOneSide
        /// Both changed a file carried whole: binary, larger than ``AgentFileSet/textLimit`` or a link.
        case wholeFile
        /// A folder on the way to it is a link, which Drakkar never writes through.
        case throughLink
        /// It changed on disk while it was being carried.
        case changedMeanwhile
        /// A reason a newer Drakkar wrote, which this one does not know.
        case unknown

        // A record a newer Drakkar wrote still decodes: an open conflict is never taken for none.
        package init(from decoder: any Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Self(rawValue: raw) ?? .unknown
        }
    }

    /// Path relative to the checkout, such as `.claude/skills/build/SKILL.md`.
    package var path: String
    package var direction: AgentFilesDirection
    package var reason: Reason

    package init(path: String, direction: AgentFilesDirection, reason: Reason) {
        self.path = path
        self.direction = direction
        self.reason = reason
    }
}

/// How one side's agent file differs from the copy's snapshot.
package struct AgentFileChange: Sendable, Hashable {
    package enum Kind: Sendable, Hashable {
        case added
        case modified
        case deleted
    }

    package var path: String
    package var kind: Kind

    package init(path: String, kind: Kind) {
        self.path = path
        self.kind = kind
    }

    /// The changes from `snapshot` to `side`, sorted by path.
    package static func changes(from snapshot: [String: AgentFileState], to side: [String: AgentFileState])
        -> [AgentFileChange]
    {
        Set(snapshot.keys).union(side.keys).sorted().compactMap { path in
            switch (snapshot[path], side[path]) {
            case (nil, .some): AgentFileChange(path: path, kind: .added)
            case (.some, nil): AgentFileChange(path: path, kind: .deleted)
            case (.some(let old), .some(let new)) where old != new: AgentFileChange(path: path, kind: .modified)
            default: nil
            }
        }
    }
}

/// What Drakkar keeps about a copy's agent files beside its marker
/// (`.git/worktrees/<id>/drakkar-agent-files/state.json`, the snapshot in `snapshot/` next to it).
///
/// The snapshot is the agent files both sides last agreed on: the base's at creation, then what each
/// carry took. A copy without a record (made with links before, or from a workspace that has none)
/// is never synced.
package struct AgentFilesRecord: Sendable, Hashable, Codable {
    package var version: Int
    /// The agent whose files these are (``AgentFileSet/agent``).
    package var agent: String
    /// The folder the files came from and go back to: the main checkout or the parent workspace.
    package var base: String
    /// The roots synced: those git ignores in both and the copy does not track.
    package var roots: [String]
    /// The copy's HEAD when the files were last carried into the base, or when it was made.
    package var copyTip: String?
    /// The newest base commit the copy's history held at the last sync.
    package var baseTip: String?
    /// The copy's HEAD when a check last saw it with commits its base lacked since ``copyTip``: its own
    /// work, so the base holding it later means it was merged, even by a fast-forward.
    package var aheadTip: String?
    /// Files a carry left for the user.
    package var conflicts: [AgentFileConflict]
    /// Files whose base lines Drakkar wrote into the copy between conflict markers (Update project), until
    /// a carry takes them: only these are checked for markers still in.
    package var marked: [String] = []
    /// Paths the last carry of each direction set aside because a side could not read them or a folder
    /// above them, by ``AgentFilesDirection/rawValue``.
    ///
    /// The record's tips move past such a carry all the same, so a later move of the commits does not
    /// carry again what went. A check carries these paths alone once every side reads them, and nothing else:
    /// edits made after the merge stay for the next one, except inside a folder set aside, whose files at
    /// the merge are unknown.
    ///
    /// An older Drakkar does not know the key and drops it on its next write of the record. Nothing is lost
    /// then: the snapshot keeps the old version, so the change still shows in Review and goes with the next
    /// merge.
    package var skipped: [String: [String]] = [:]

    package static let currentVersion = 1
    /// Folder of the record and the snapshot inside the copy's gitdir.
    package static let folderName = "drakkar-agent-files"
    package static let fileName = "state.json"
    package static let snapshotFolder = "snapshot"

    package init(
        version: Int = currentVersion,
        agent: String,
        base: String,
        roots: [String],
        copyTip: String? = nil,
        baseTip: String? = nil,
        aheadTip: String? = nil,
        conflicts: [AgentFileConflict] = []
    ) {
        self.version = version
        self.agent = agent
        self.base = base
        self.roots = roots
        self.copyTip = copyTip
        self.baseTip = baseTip
        self.aheadTip = aheadTip
        self.conflicts = conflicts
    }

    private enum CodingKeys: String, CodingKey {
        case version, agent, base, roots, copyTip, baseTip, aheadTip, conflicts, marked, skipped
    }

    // The shell script that makes agent copies writes only some fields.
    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion
        agent = try container.decode(String.self, forKey: .agent)
        base = try container.decode(String.self, forKey: .base)
        roots = try container.decodeIfPresent([String].self, forKey: .roots) ?? []
        copyTip = try container.decodeIfPresent(String.self, forKey: .copyTip).flatMap { $0.isEmpty ? nil : $0 }
        baseTip = try container.decodeIfPresent(String.self, forKey: .baseTip).flatMap { $0.isEmpty ? nil : $0 }
        aheadTip = try container.decodeIfPresent(String.self, forKey: .aheadTip)
        conflicts = try container.decodeIfPresent([AgentFileConflict].self, forKey: .conflicts) ?? []
        marked = try container.decodeIfPresent([String].self, forKey: .marked) ?? []
        skipped = try container.decodeIfPresent([String: [String]].self, forKey: .skipped) ?? [:]
    }

    /// The record in `data`; `nil` when it does not decode or comes from a newer Drakkar.
    package static func decode(_ data: Data) -> AgentFilesRecord? {
        guard let record = try? JSONDecoder().decode(AgentFilesRecord.self, from: data),
            record.version <= currentVersion
        else { return nil }
        return record
    }

    /// The record as Drakkar writes it.
    package func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }
}

/// What one carry did.
package struct AgentFilesCarry: Sendable, Hashable {
    package var direction: AgentFilesDirection
    /// Files written to the target, as the source changed them.
    package var carried: [AgentFileChange]
    /// The carried files whose changes were joined line by line with the target's own.
    package var merged: [String]
    /// Files left for the user, this carry's and those still open from earlier ones.
    package var conflicts: [AgentFileConflict]

    package init(
        direction: AgentFilesDirection,
        carried: [AgentFileChange] = [],
        merged: [String] = [],
        conflicts: [AgentFileConflict] = []
    ) {
        self.direction = direction
        self.carried = carried
        self.merged = merged
        self.conflicts = conflicts
    }

    /// True when the carry wrote nothing and left nothing new open.
    package var isEmpty: Bool { carried.isEmpty && conflicts.isEmpty }
}

/// An agent file or folder one side could not read; a carry leaves it alone on every side.
package struct AgentFileUnreadable: Sendable, Hashable {
    /// Which of the three trees a carry compares.
    package enum Side: String, Sendable, Hashable {
        /// The workspace or agent copy.
        case workspace
        /// The folder its files go back to.
        case base
        /// Drakkar's own copy of what both last agreed on, in the copy's gitdir.
        case snapshot
    }

    /// Path relative to the side's folder, such as `.claude/agents/reviewer.md`.
    package var path: String
    package var side: Side
    /// The root of that side: the copy, its base or the snapshot.
    package var folder: URL
    /// Why, in the system's words.
    package var reason: String

    package init(path: String, side: Side, folder: URL, reason: String) {
        self.path = path
        self.side = side
        self.folder = folder
        self.reason = reason
    }
}

/// A copy's agent files against its snapshot, for Review.
package struct AgentFilesSummary: Sendable, Hashable {
    /// The folder they go back to.
    package var base: URL
    package var roots: [String]
    /// What the copy changed since the snapshot: what its merge would carry into the base.
    ///
    /// Nothing under an unreadable path is in it.
    package var copyChanges: [AgentFileChange]
    /// What the base changed since the snapshot: what merging the base into the copy would bring.
    ///
    /// Nothing under an unreadable path is in it.
    package var baseChanges: [AgentFileChange]
    package var conflicts: [AgentFileConflict]
    /// The files and folders a side could not read, one entry per side, sorted by path.
    package var unreadable: [AgentFileUnreadable]

    package init(
        base: URL,
        roots: [String],
        copyChanges: [AgentFileChange],
        baseChanges: [AgentFileChange],
        conflicts: [AgentFileConflict],
        unreadable: [AgentFileUnreadable] = []
    ) {
        self.base = base
        self.roots = roots
        self.copyChanges = copyChanges
        self.baseChanges = baseChanges
        self.conflicts = conflicts
        self.unreadable = unreadable
    }
}

/// What a read of a copy's agent files against its snapshot found.
package enum AgentFilesReading: Sendable, Hashable {
    /// The copy has no record: its agent files are not synced.
    case notSynced
    /// The comparison itself broke: its record, git or the number of files; `reason` says which.
    case failed(reason: String)
    /// Every side was compared; files a side could not read are in ``AgentFilesSummary/unreadable``.
    case read(AgentFilesSummary)
}

/// The three versions of a conflicted agent file; `nil` where that side has none.
package struct AgentFileVersions: Sendable, Hashable {
    /// What both sides last agreed on.
    package var snapshot: Data?
    /// The copy's.
    package var copy: Data?
    /// The base's.
    package var base: Data?

    package init(snapshot: Data?, copy: Data?, base: Data?) {
        self.snapshot = snapshot
        self.copy = copy
        self.base = base
    }
}

/// How the user settles a conflicted agent file.
package enum AgentFileChoice: Sendable, Hashable {
    /// The side the carry writes to keeps its version; the other side's change is dropped from the sync.
    case keepTarget
    /// The side the carry comes from wins: its version replaces the target's.
    case useSource
    /// Plan the file again, such as after the user joined both versions by hand.
    case retry
    /// Brings the base's changes into the copy's file, the lines both changed between conflict markers,
    /// whichever way the conflict went: the base's version becomes the agreed one, so once the user
    /// settles the markers a carry into the base takes the copy's file as it is.
    case joinIntoCopy
}

/// Which commits are a copy's own work.
package enum AgentFilesSyncRule {
    /// Reflog subjects of a move that made a commit.
    ///
    /// Git writes `commit: …`, `commit (amend): …`, `cherry-pick: …`, `revert: …`, and a rebase that
    /// replays one writes `rebase (pick): …`; a fast-forward or a reset only moves HEAD to commits made
    /// elsewhere, and `commit (merge): …` only joins the base's commits in.
    static let ownSubjects = ["commit", "cherry-pick", "revert"]
    static let mergeSubject = "commit (merge)"
    static let replayMarker = " (pick): "

    /// The commits made in a copy since HEAD was at `tip`, newest first, from HEAD's reflog (newest first).
    package static func commitsMade(_ entries: [ReflogEntry], since tip: String?) -> [String] {
        var made: [String] = []
        for entry in entries {
            // The move that reached `tip` is the last sync's or older.
            if entry.commit == tip { break }
            if entry.subject.hasPrefix(mergeSubject) { continue }
            if ownSubjects.contains(where: entry.subject.hasPrefix) || entry.subject.contains(replayMarker) {
                made.append(entry.commit)
            }
        }
        return made
    }
}

/// What a carry does with one agent file, from the snapshot, the side it carries from and the side it
/// writes to.
package enum AgentFileStep: Sendable, Hashable {
    /// The source did not change it: nothing to carry.
    case skip
    /// The target already has the source's version: only the snapshot moves.
    case adopt
    /// The target did not change it: the source's version replaces it (or deletes it).
    case apply
    /// Both changed a text file: a line merge decides.
    case merge
    case conflict(AgentFileConflict.Reason)

    /// The step for one file; `nil` states mean the file is absent on that side.
    package static func plan(snapshot: AgentFileState?, source: AgentFileState?, target: AgentFileState?)
        -> AgentFileStep
    {
        if source == snapshot { return .skip }
        if target == source { return .adopt }
        if target == snapshot { return .apply }
        guard let source, let target else { return .conflict(.deletedOnOneSide) }
        let texts = [snapshot, source, target].allSatisfy { state in
            guard let state else { return true }
            return state.isText && state.kind != .link
        }
        return texts ? .merge : .conflict(.wholeFile)
    }
}
