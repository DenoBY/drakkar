#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The agent-file edits a copy has not carried to its base, as the last read found them: git holds none
/// of them, so only the copy does.
package enum AgentFileEdits: Sendable, Hashable, Codable {
    /// The edited files by path, the shallow first; empty when there are none or the copy's agent files
    /// are not synced.
    case files([String])
    /// The files or their snapshot could not be read: edits may be there.
    case unreadable

    package static let none = Self.files([])

    /// True when they keep the copy: edits, or files that could not be read and may hold some.
    package var keepsCopy: Bool { self != .none }

    /// How many files were edited; `nil` when they could not be read.
    package var count: Int? {
        if case .files(let paths) = self { paths.count } else { nil }
    }

    /// The edits of the worktree at `folder` not carried to its base, as `agentFiles` reads them: none when its agent
    /// files are not synced, unreadable when they are but could not be read.
    ///
    /// Only the copy and its snapshot are read: the base has no say in what the copy would lose.
    package static func uncarried(at folder: URL, in agentFiles: any AgentFilesSyncing) async -> AgentFileEdits {
        do {
            return edited(try await agentFiles.copyChanges(of: folder)?.map(\.path) ?? [])
        } catch {
            // Edits may be there unread: keeping the copy loses nothing, removing it might.
            return .unreadable
        }
    }

    /// The edits of the files at `paths`, the shallow first.
    package static func edited(_ paths: [String]) -> Self {
        .files(Set(paths).sorted(by: shallowFirst))
    }

    /// `CLAUDE.md` before `.claude/skills/build/SKILL.md`: the files at the root first, then by path.
    private static func shallowFirst(_ first: String, _ second: String) -> Bool {
        let depths = (first.split(separator: "/").count, second.split(separator: "/").count)
        return depths.0 != depths.1 ? depths.0 < depths.1 : first < second
    }
}

/// The agent-file edits a Delete loses with one worktree, not carried to its base: git holds none of
/// them, so they go with its folder.
package struct LostAgentFiles: Sendable, Hashable, Codable {
    /// The worktree that holds them.
    package var worktree: URL
    /// Its name, as the rows name it: `agent-7c02`, `ws-4`.
    package var name: String
    /// True for the worktree the user deletes, which the row does not name.
    package var isTarget: Bool
    /// The edits, never none.
    package var edits: AgentFileEdits
    /// The name of the checkout they were not carried to: `main`, `ws-4`.
    package var base: String

    package init(worktree: URL, name: String, isTarget: Bool, edits: AgentFileEdits, base: String) {
        self.worktree = worktree
        self.name = name
        self.isTarget = isTarget
        self.edits = edits
        self.base = base
    }

    /// Why a Delete no dialog confirms keeps the workspace for `own`, the edits its own repository's worktrees lose,
    /// never none: each worktree's summary with its paths.
    package static func keepReason(_ own: [LostAgentFiles]) -> String {
        own.map { lost in
            lost.summary + (lost.paths.isEmpty ? "" : ": " + lost.paths.joined(separator: ", ")) + "."
        }.joined(separator: " ")
    }

    /// The edits a notice of `own` opens in Review: the workspace's own first, else those of the first copy inside
    /// that holds some.
    package static func shown(_ own: [LostAgentFiles]) -> LostAgentFiles? {
        own.first(where: \.isTarget) ?? own.first
    }

    /// The row's words for these edits, before their paths.
    ///
    /// `2 synced files not carried to main`, `2 synced files in agent-7c02 not carried to ws-4`,
    /// `Synced files could not be read`, `Synced files in agent-7c02 could not be read`.
    package var summary: String {
        let place = isTarget ? "" : " in \(name)"
        guard let count = edits.count else { return "Synced files\(place) could not be read" }
        return plural(count, "synced file", "synced files") + "\(place) not carried to \(base)"
    }

    /// The words after `merged` in the row of a merged workspace they keep: `2 files not carried`; `nil` when they
    /// could not be read.
    package var shortSummary: String? {
        edits.count.map { plural($0, "file", "files") + " not carried" }
    }

    /// The edited files' paths; empty when they could not be read.
    package var paths: [String] {
        if case .files(let paths) = edits { paths } else { [] }
    }

    /// Returns the agent-file edits `now` loses that `shown`, what a dialog showed, did not, `nil` when there are
    /// none: the user has not agreed to lose them.
    package static func change(_ now: [LostAgentFiles], since shown: [LostAgentFiles]) -> String? {
        for lost in now {
            let key = PathKey.normalized(lost.worktree)
            let before = shown.first { PathKey.normalized($0.worktree) == key }
            guard let count = lost.edits.count else {
                if before?.edits == .unreadable { continue }
                return "Synced files of \(lost.name) could not be read."
            }
            let seen = Set(before?.paths ?? [])
            let added = lost.paths.filter { !seen.contains($0) }
            if !added.isEmpty { return "New synced-file edits in \(lost.name): " + added.joined(separator: ", ") }
            if count > before?.edits.count ?? 0 { return "\(lost.name) has new synced-file edits." }
        }
        return nil
    }
}
