import DrakkarModel
import DrakkarServices
import Foundation

extension WorkspaceSettingsToolBroker {
    /// The agent's synced lines as the main checkout's git sees them.
    struct SyncedLines {
        /// The lines saved, in the agent's order: those git ignores and those that wait for Allow.
        var saved: [String] = []
        /// The lines git sees but does not track: saved, they wait for the user's Allow.
        var waiting: [String] = []
        /// The lines not saved, each with why.
        var refused: [(path: String, reason: String)] = []
    }

    /// The lines an agent's save asks every machine to keep the same.
    struct SharedAsk {
        /// The lines asked for that wait now: not shared yet.
        var asked: [CopyRow] = []
        /// The lines asked for that every machine shares already.
        var already: [String] = []
    }

    /// The lines of an agent's save git sees files of, which wait for the user's Allow unless already the
    /// user's own and not ``widened``: the synced ones, normalized, and the copied ones as written with their
    /// files.
    struct Waiting {
        var rows: [CopyRow] = []
        /// The files git sees of each copied line of ``rows``.
        var files: [String: [String]] = [:]
        /// The copied lines of ``rows`` git now sees more files of than before the save: such a line waits
        /// even if it was the user's own, as when the agent drops `!.env.secret` beside `.env*`.
        var widened: Set<String> = []
        /// The lines the save asks every machine to keep the same.
        var shared = SharedAsk()
    }

    /// The lines `rows` the agent asks every machine to keep the same, sorted: those that wait, joined to the ones
    /// waiting before, and those shared already; why nothing is saved when the project is on one machine, or a line
    /// names more than one path or what each machine keeps its own. `.drakkar/workspace/` is left out.
    func sharedAsk(
        _ rows: [CopyRow],
        app: any WorkspaceSettingsToolApp,
        for caller: Caller
    ) -> Result<SharedAsk, Refusal> {
        var ask = SharedAsk()
        let rows = rows.filter { !WorkspaceConfig.namesDrakkarFolder($0.path) }
        guard !rows.isEmpty else { return .success(ask) }
        guard app.sharedFilesOfTools.machines(holding: caller.project).count > 1 else {
            return .failure(Refusal(message: WorkspaceSettingsWords.sharedOnOneMachine(caller.project.project.name)))
        }
        let agents = caller.project.services.agents
        for row in rows {
            guard WorkspaceCopyList.namesOnePath(row.path) else {
                return .failure(Refusal(message: WorkspaceSettingsWords.sharedNotOnePath(row.path)))
            }
            if let own = agents.machineOwn(row.path) {
                return .failure(Refusal(message: WorkspaceSettingsWords.sharedMachineOwn(row.path, own)))
            }
        }
        let shared = caller.project.settings.snapshot().shared
        ask.already = rows.filter { shared.contains($0.path) }.map(\.path)
        ask.asked = rows.filter { !shared.contains($0.path) }
        return .success(ask)
    }

    /// The lines that wait for Allow once `asked` joins those waiting, `waiting`, read when the save writes them:
    /// a line asked for again in the other mode waits in the mode asked last, and one shared by then waits no more.
    /// `waiting` as it is when nothing is asked.
    static func asking(_ asked: [CopyRow], besides waiting: SharedCopyList?, shared: SharedCopyList?)
        -> SharedCopyList?
    {
        guard !asked.isEmpty else { return waiting }
        let paths = Set(asked.map { WorkspaceCopyList.normalizedPath($0.path) })
        let kept = (waiting?.rows ?? []).filter { !paths.contains(WorkspaceCopyList.normalizedPath($0.path)) }
        let rows = (kept + asked).filter { !(shared ?? SharedCopyList()).contains($0.path) }
        return rows.isEmpty ? nil : SharedCopyList(rows: rows)
    }

    /// Sorts the agent's synced lines `paths` by what the main checkout's git says of each: ignored, seen
    /// and untracked (waits for Allow), tracked, missing, or not to be synced at all.
    ///
    /// In a folder without git every line naming one path counts as ignored, as in
    /// ``WorkspaceSettingsState/copyListFacts(for:copied:)``.
    static func sorted(_ paths: [String], for caller: Caller) async -> SyncedLines {
        let files = caller.project.services.workspaceFiles
        let single = paths.filter(WorkspaceCopyList.namesOnePath)
        let ignored = caller.project.isPlainRoot ? Set(single) : await files.ignoredPaths(single, in: caller.root)
        let seen = single.filter { !ignored.contains($0) }
        let visible = seen.isEmpty ? [] : await files.visibleToGit(seen, in: caller.root)
        let others = seen.filter { !visible.contains($0) }
        // A machine that cannot be asked finds nothing, so nothing counts as missing.
        let found =
            others.isEmpty
            ? [:] : (try? await caller.project.services.workspaceSettings.copyMatches(others, in: caller.root)) ?? [:]
        let missing = Set(others.filter { found[$0] == .notFound })
        let present = others.filter { !missing.contains($0) }
        let tracked = present.isEmpty ? [] : await files.trackedPaths(present, in: caller.root)
        var lines = SyncedLines()
        for path in paths {
            if ignored.contains(path) {
                lines.saved.append(path)
            } else if visible.contains(path) {
                lines.saved.append(path)
                lines.waiting.append(path)
            } else {
                let reason = notSyncedReason(
                    path,
                    missing: missing.contains(path),
                    tracked: tracked?.contains(path) == true
                )
                lines.refused.append((path, reason))
            }
        }
        return lines
    }

    /// Returns the files git sees of each of the agent's copied lines `lines` in the main checkout
    /// (``WorkspaceFileTools/visibleCopyPaths(_:in:)``); none in a folder without git, which has none.
    ///
    /// When git cannot tell, every line waits with no files named: copying checks again what git sees, so
    /// a line that brings none holds nothing back, while one that does stays out until Allow.
    static func visibleFiles(of lines: [String], for caller: Caller) async -> [String: [String]] {
        guard !lines.isEmpty, caller.project.repository.isGit else { return [:] }
        guard let visible = await caller.project.services.workspaceFiles.visibleCopyPaths(lines, in: caller.root) else {
            return Dictionary(lines.filter { !$0.isEmpty && !$0.hasPrefix("!") }.map { ($0, []) }) { first, _ in first }
        }
        return visible
    }

    /// The lines marked as waiting for Allow after an agent's save.
    ///
    /// Those marked before that are still lines in the same mode, and those in `waiting`, except a line
    /// there before in that mode without a mark, the user's own, unless the save widened what git sees of it.
    ///
    /// - Parameters:
    ///   - marked: ``ProjectPreferences/pendingLines`` before the save.
    ///   - old: The copy list before the save.
    ///   - saved: The copy list the save leaves.
    ///   - waiting: The agent's lines git sees files of: synced ones normalized, copied ones as written.
    ///   - widened: The copied lines of `waiting` git sees more files of than before the save.
    /// - Returns: The marks, in the order of `saved`'s lines.
    static func marks(
        _ marked: [String],
        old: WorkspaceCopyList,
        saved: WorkspaceCopyList,
        waiting: [CopyRow],
        widened: Set<String>
    ) -> [String] {
        let kept = Set(old.rows(marked: marked))
        let own = Set(old.rows).subtracting(kept).filter { $0.mode == .sync || !widened.contains($0.path) }
        let waiting = Set(waiting).subtracting(own)
        return saved.rows.filter { kept.contains($0) || waiting.contains($0) }.map(\.path)
    }

    /// Why the synced line `path` was not saved: `missing` when the main checkout lacks it, `tracked` when
    /// git tracks it; neither when git could not tell.
    static func notSyncedReason(_ path: String, missing: Bool, tracked: Bool) -> String {
        guard WorkspaceCopyList.namesOnePath(path) else {
            return "Only one path can be synced, not a pattern; send it as a string to copy it."
        }
        guard !missing else {
            return "\(path) is not in the project yet; sync it once it exists, or send it as a string to copy it."
        }
        guard !tracked else { return "Git tracks \(path), so it can't be synced; send it as a string to copy it." }
        return "Add \(path) to .gitignore to sync it."
    }
}
