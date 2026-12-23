import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension DiskWorkspaceMaker {
    /// A workspace whose branch a new one starts from, with what it and the new one's base last agreed on.
    private struct AgentFilesOrigin {
        var folder: URL
        var snapshot: URL
        var record: AgentFilesRecord
        /// The newest commit of the base the branch holds.
        var fork: String
    }

    /// Gives `folder` its own copy of the synced files of `base` (``AgentFileCopies``), recorded for the agent
    /// whose files they are (``AgentRegistry/fileSet(syncing:)``).
    func provideAgentFiles(from base: URL, into folder: URL, roots: [String]) async {
        guard let files = agents.fileSet(syncing: roots) else { return }
        await AgentFileCopies.provide(from: base, into: folder, roots: roots, files: files, platform: platform)
    }

    /// Gives `folder`, made from `start`, its own copy of the synced files, synced with `base`.
    ///
    /// When `start` is the branch of another workspace synced with `base`, the files are that workspace's, as the
    /// commits are. Its snapshot comes too: against the base's files of now, what the base changed since that
    /// workspace was made would look undone in the new one, and its merge would undo it.
    ///
    /// - Parameters:
    ///   - start: The branch or commit the worktree was made from.
    ///   - base: The main checkout or the parent workspace, which its merge goes to.
    ///   - folder: The new worktree.
    ///   - roots: The paths to sync.
    func provideAgentFiles(startingAt start: String, base: URL, into folder: URL, roots: [String]) async {
        guard let origin = await agentFilesOrigin(of: start, base: base),
            let store = AgentFilesSync.linkedGitdir(of: folder)?
                .appending(path: AgentFilesRecord.folderName, directoryHint: .isDirectory)
        else { return await provideAgentFiles(from: base, into: folder, roots: roots) }
        let agreed = store.appendingPathExtension("agreed")
        defer { try? FileManager.default.removeItem(at: agreed) }
        do {
            // Before the files: a carry in between then reads as the same change on both sides.
            try FileManager.default.copyItem(at: origin.snapshot, to: agreed)
        } catch {
            platform.log.error("Copying a workspace's agent files snapshot failed", error: error)
            return await provideAgentFiles(from: base, into: folder, roots: roots)
        }
        await provideAgentFiles(from: origin.folder, into: folder, roots: roots)
        guard var record = AgentFilesSync.readRecord(in: store) else { return }
        record.base = origin.record.base
        record.baseTip = origin.fork
        record.roots = record.roots.filter(origin.record.roots.contains)
        record.marked = origin.record.marked
        do {
            let snapshot = store.appending(path: AgentFilesRecord.snapshotFolder, directoryHint: .isDirectory)
            try FileManager.default.removeItem(at: snapshot)
            try FileManager.default.moveItem(at: agreed, to: snapshot)
            try AgentFilesSync.writeRecord(record, in: store)
        } catch {
            platform.log.error("Recording the agent files of a workspace's branch failed", error: error)
        }
    }

    /// The workspace on the branch `start` whose synced files go to `base`; `nil` when there is none.
    private func agentFilesOrigin(of start: String, base: URL) async -> AgentFilesOrigin? {
        guard let listed = try? await git.worktrees(in: base),
            let folder = listed.first(where: { $0.branch == start && !$0.isPrunable })?.path,
            let store = AgentFilesSync.linkedGitdir(of: folder)?
                .appending(path: AgentFilesRecord.folderName, directoryHint: .isDirectory),
            let record = AgentFilesSync.readRecord(in: store), AgentFilesSync.samePlace(record.base, base),
            let head = try? await git.revision("HEAD", in: base),
            let fork = try? await git.mergeBase(start, head, in: base)
        else { return nil }
        let snapshot = store.appending(path: AgentFilesRecord.snapshotFolder, directoryHint: .isDirectory)
        return AgentFilesOrigin(folder: folder, snapshot: snapshot, record: record, fork: fork)
    }
}
