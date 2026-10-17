import DrakkarCore
import Foundation
import os

extension GitWorktreeManager {
    private static let scriptLog = Logger(subsystem: "dev.drakkar", category: "worktree")

    /// The variables setup and teardown get, as the workspace's panes do: its name, the other members
    /// of a linked workspace and its block of ports.
    static func scriptEnvironment(
        name: String,
        linked: [WorkspaceLink.Member],
        ports: PortBlock?
    ) -> [String: String] {
        WorkspaceEnvironment.variables(name: name, linked: linked)
            .merging(WorkspaceEnvironment.variables(ports: ports)) { _, port in port }
    }

    /// The variables setup and teardown get in a worktree made earlier, from its marker: a linked
    /// member's folder is named after its repository, so the name and the block come from there.
    ///
    /// `DRAKKAR_LINKED_*` comes only while the marker still carries its link id. Delete both and the
    /// removal of a merged linked child unlink first, so a linked member's teardown never gets them: a
    /// teardown script cleans up after its own workspace only, by `DRAKKAR_WORKSPACE_KEY`.
    func scriptEnvironment(of worktree: URL) async -> [String: String] {
        let marker: DrakkarWorktreeMarker?
        do {
            marker = try await markers.read(in: worktree)
        } catch {
            Self.logScriptFailure("Reading a marker for the environment", error)
            marker = nil
        }
        guard let marker else {
            return WorkspaceEnvironment.variables(for: worktree)
        }
        var linked: [WorkspaceLink.Member] = []
        if let linkID = marker.linkID {
            linked = await linkMembers(beside: worktree, linkID: linkID)
        }
        return Self.scriptEnvironment(name: marker.name, linked: linked, ports: marker.ports)
    }

    /// The other members of the link `linkID`: the worktrees beside `worktree` in `<root>/links/<name>/`
    /// whose markers carry that id.
    private func linkMembers(beside worktree: URL, linkID: UUID) async -> [WorkspaceLink.Member] {
        let folder = worktree.deletingLastPathComponent()
        let own = worktree.standardizedFileURL.path(percentEncoded: false)
        let entries: [URL]
        do {
            entries = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        } catch {
            Self.logScriptFailure("Listing a link's folder", error)
            return []
        }
        var members: [WorkspaceLink.Member] = []
        for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let sibling = URL(filePath: entry.path(percentEncoded: false), directoryHint: .isDirectory)
            guard sibling.standardizedFileURL.path(percentEncoded: false) != own else { continue }
            // Anything else in the folder, such as a worktree being removed, is just not a member.
            guard let other = try? await markers.read(in: sibling), other.linkID == linkID else { continue }
            members.append(
                WorkspaceLink.Member(
                    projectRoot: URL(filePath: other.projectRoot, directoryHint: .isDirectory),
                    worktree: sibling,
                    base: other.base
                )
            )
        }
        return members
    }

    private static func logScriptFailure(_ step: String, _ error: any Error) {
        scriptLog.error("\(step, privacy: .public) failed: \(String(describing: error), privacy: .private)")
    }
}
