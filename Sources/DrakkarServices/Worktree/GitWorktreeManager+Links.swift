import DrakkarCore
import Foundation
import os

/// The worktrees of a linked workspace once added, before anything is copied into them.
private struct AddedLink: Sendable {
    let name: String
    let branch: String
    /// One per member, in the order of the options.
    let folders: [URL]
    /// Each member's block of ports, in the order of the options.
    let ports: [PortBlock?]
}

extension GitWorktreeManager {
    private static let linkLog = Logger(subsystem: "dev.drakkar", category: "worktree")

    package func nextFreeLinkName(in members: [LinkedMemberOptions], excluding: Set<String>) async throws -> String {
        // Not while a worktree is being added: git fails to list one whose files it has not written yet.
        try await addGate.run { try await freeLinkName(in: members, excluding: excluding) }
    }

    /// The first `ws-N` free in every member and not in `excluding`, read without the add gate: for callers
    /// inside it.
    private func freeLinkName(in members: [LinkedMemberOptions], excluding: Set<String>) async throws -> String {
        var used = excluding
        for member in members {
            used.formUnion(try await usedNames(in: member.project, layout: member.layout))
        }
        var number = 1
        while used.contains("\(Self.namePrefix)\(number)") {
            number += 1
        }
        return "\(Self.namePrefix)\(number)"
    }

    package func createLinked(
        _ options: LinkedWorkspaceOptions,
        progress: (@Sendable (CopyProgress) -> Void)?
    ) async throws(LinkedCreationError) -> CreatedLink {
        try await createLinked(options, progress: progress, added: nil)
    }

    package func createLinked(
        _ options: LinkedWorkspaceOptions,
        progress: (@Sendable (CopyProgress) -> Void)?,
        added report: (@Sendable ([Workspace]) -> Void)?
    ) async throws(LinkedCreationError) -> CreatedLink {
        let members = options.members
        guard let root = options.primary.layout.root else {
            throw LinkedCreationError(project: options.primary.project, error: .linksNeedWorkspaceRoot)
        }
        for member in members {
            let hasCommits = try await refusal(by: member.project) {
                try await gitCall { try await git.hasCommits(in: member.project) }
            }
            guard hasCommits else {
                throw LinkedCreationError(project: member.project, error: .needsFirstCommit)
            }
        }
        // Every member's add in one turn of the gate: creations alongside see these folders and branches.
        let added = try await addGate.run { () async throws(LinkedCreationError) in
            try await addLinkedWorktrees(options, root: root)
        }
        let (name, branch) = (added.name, added.branch)
        report?(added.folders.map { Workspace(name: name, path: $0, branch: branch, isMain: false) })
        var created: [CreatedWorkspace] = []
        var copied = CopyProgress()
        // Resolved as the link's members are, so setup names the same paths as the panes.
        let linkMembers = zip(members, added.folders).map { member, folder in
            WorkspaceLink.Member(
                projectRoot: member.project,
                worktree: folder.resolvingSymlinksInPath(),
                base: member.base
            )
        }
        for (index, (member, folder)) in zip(members, added.folders).enumerated() {
            let before = copied
            let report = progress.map { report in
                { @Sendable (step: CopyProgress) in
                    report(CopyProgress(files: before.files + step.files, bytes: before.bytes + step.bytes))
                }
            }
            let result = await prepare(
                Workspace(name: name, path: folder, branch: branch, isMain: false),
                ports: added.ports[index],
                linked: linkMembers.enumerated().filter { $0.offset != index }.map(\.element),
                in: member.project,
                preferences: member.preferences,
                progress: report
            )
            copied.files += result.copied.files
            copied.bytes += result.copied.bytes
            created.append(result)
        }
        return CreatedLink(name: name, branch: branch, members: created)
    }

    /// Chooses the name and the branch and adds every member's worktree, the primary's first; when
    /// one fails, those already added are taken back.
    private func addLinkedWorktrees(
        _ options: LinkedWorkspaceOptions,
        root: URL
    ) async throws(LinkedCreationError) -> AddedLink {
        let members = options.members
        let name = try await chooseLinkName(options.name, members: members)
        var branch = ""
        // Checked in every member before anything is made: a taken branch then costs no rollback.
        for member in members {
            branch = try await refusal(by: member.project) {
                try await chooseBranch(options.branch, name: name, in: member.project)
            }
        }
        try await refusal(by: options.primary.project) { try Self.prepareRoot(root) }
        let folders = WorktreeLayout.linkFolders(root: root, name: name, projects: members.map(\.project))
        var added: [(project: URL, worktree: URL)] = []
        var ports: [PortBlock?] = []
        for (member, folder) in zip(members, folders) {
            do {
                var marker = Self.marker(
                    name: name,
                    branch: branch,
                    base: member.base,
                    project: member.project,
                    linkID: options.id,
                    parent: member.parent,
                    parentBranch: member.parentBranch,
                    task: options.task,
                    createdBy: options.createdBy
                )
                marker.parentID = await markerID(of: member.parent)
                marker.paneID = options.paneID
                marker.sessionID = options.sessionID
                // Each member gets its own block: the repositories run their own servers side by side.
                marker.ports = await allocatePorts(for: members.map(\.project), layout: member.layout)
                try await addWorktree(at: folder, project: member.project, marker: marker)
                added.append((member.project, folder))
                ports.append(marker.ports)
            } catch {
                let leftBehind = await rollBack(
                    added,
                    branch: branch,
                    linkFolder: folders[0].deletingLastPathComponent()
                )
                throw LinkedCreationError(
                    project: member.project,
                    error: Self.worktreeError(error),
                    leftBehind: leftBehind
                )
            }
        }
        return AddedLink(name: name, branch: branch, folders: folders, ports: ports)
    }

    package func setLinkID(_ id: UUID?, of worktree: URL) async throws {
        guard var marker = try await markers.read(in: worktree), marker.linkID != id else { return }
        marker.linkID = id
        try await markers.write(marker, in: worktree)
    }

    package func renameMarkerBranch(_ old: String, to branch: String, of worktree: URL) async throws {
        guard old != branch, var marker = try await markers.read(in: worktree), marker.branch == old else { return }
        marker.branch = branch
        try await markers.write(marker, in: worktree)
    }

    package func setRequester(paneID: String, sessionID: String, of worktree: URL) async throws {
        guard var marker = try await markers.read(in: worktree),
            marker.paneID != paneID || marker.sessionID != sessionID
        else { return }
        marker.paneID = paneID
        marker.sessionID = sessionID
        try await markers.write(marker, in: worktree)
    }

    /// The typed name, checked in every member, or the next free one.
    private func chooseLinkName(
        _ chosen: String?,
        members: [LinkedMemberOptions]
    ) async throws(LinkedCreationError) -> String {
        guard let chosen else {
            return try await refusal(by: members[0].project) { try await freeLinkName(in: members, excluding: []) }
        }
        guard !chosen.isEmpty, chosen != ".", chosen != "..", !chosen.contains("/") else {
            throw LinkedCreationError(
                project: members[0].project,
                error: .fileOperationFailed(path: chosen, reason: "A workspace name is one folder name.")
            )
        }
        for member in members {
            let used = try await refusal(by: member.project) {
                try await usedNames(in: member.project, layout: member.layout)
            }
            if used.contains(chosen) {
                throw LinkedCreationError(project: member.project, error: .nameTaken(chosen))
            }
        }
        return chosen
    }

    /// Takes back the worktrees a failed linked creation added, newest first.
    ///
    /// - Returns: What could not be removed: a worktree stays as an ordinary workspace, without the link id.
    private func rollBack(
        _ added: [(project: URL, worktree: URL)],
        branch: String,
        linkFolder: URL
    ) async -> [RollbackFailure] {
        var failures: [RollbackFailure] = []
        for (project, worktree) in added.reversed() {
            do {
                // Without force: the worktree was added a moment ago, so git refuses only when
                // something else has written there since, and that is not ours to delete.
                try await git.removeWorktree(at: worktree, force: .none, in: project)
            } catch {
                await forgetLink(of: worktree)
                failures.append(
                    RollbackFailure(project: project, worktree: worktree, branch: branch, reason: Self.reason(error))
                )
                continue
            }
            do {
                // `-D` is safe: chooseBranch checked the branch did not exist, so this creation made it
                // a moment ago and it holds no commit of anyone's.
                try await git.deleteBranch(branch, force: true, in: project)
            } catch {
                failures.append(
                    RollbackFailure(project: project, worktree: nil, branch: branch, reason: Self.reason(error))
                )
            }
        }
        Self.removeIfEmpty(linkFolder)
        return failures
    }

    /// Clears the link id of a worktree that stays after a failed creation: its link was never saved.
    private func forgetLink(of worktree: URL) async {
        do {
            try await setLinkID(nil, of: worktree)
        } catch {
            Self.linkLog.error(
                "Clearing the link of a kept worktree failed: \(String(describing: error), privacy: .private)"
            )
        }
    }

    /// Removes the `links/<ws-N>` folder a rolled back creation leaves empty.
    private static func removeIfEmpty(_ folder: URL) {
        let path = folder.path(percentEncoded: false)
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: path), entries.isEmpty else { return }
        do {
            try FileManager.default.removeItem(atPath: path)
        } catch {
            // An empty folder only takes a name: the next free ws-N skips it.
            linkLog.error("Removing an empty link folder failed: \(String(describing: error), privacy: .private)")
        }
    }

    /// Runs `body`, turning its error into a refusal by `project`.
    private func refusal<T>(
        by project: URL,
        _ body: () async throws -> T
    ) async throws(LinkedCreationError) -> T {
        do {
            return try await body()
        } catch {
            throw LinkedCreationError(project: project, error: Self.worktreeError(error))
        }
    }

    private static func worktreeError(_ error: any Error) -> WorktreeError {
        switch error {
        case let error as WorktreeError: error
        case let error as GitError: .git(error)
        default: .fileOperationFailed(path: "", reason: error.localizedDescription)
        }
    }
}
