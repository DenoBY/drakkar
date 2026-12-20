import AppKit
import DrakkarModel
import DrakkarState

/// The outcomes of a project's work: git, Review, workspaces Drakkar removed, carried agent files.
extension NoticePresenter {
    /// What an outcome of a project's work shows; `nil` for a notice of another kind.
    func outcomeFace(of notice: Notice, inHistory: Bool) -> NoticeFace? {
        switch notice.content {
        case .project(let outcome): return projectFace(outcome, of: notice, inHistory: inHistory)
        case .review(let outcome): return reviewFace(outcome, of: notice, inHistory: inHistory)
        case .agentFilesCarry(let carry): return carryFace(carry, of: notice, inHistory: inHistory)
        case .gitAction(let report): return gitFace(report, of: notice, inHistory: inHistory)
        case .projectsReport(let report): return projectsFace(report, of: notice, inHistory: inHistory)
        case .branchesDeleted(let result): return branchesFace(result, of: notice, inHistory: inHistory)
        case .branchRenamed(let result): return renamedFace(result, of: notice, inHistory: inHistory)
        case .branchesRestored(let result):
            let report = BranchDeletionReport(restore: result)
            var face = NoticeFace(mark: .dot(.error), title: report?.title ?? "Branches not all restored")
            face.alert = report?.alert
            return face
        default: return nil
        }
    }

    /// The open project a notice comes from.
    func project(of notice: Notice) -> ProjectStore? {
        notice.source.project.flatMap(store.appWindows.project(at:))
    }

    // MARK: - Project

    func projectFace(_ outcome: ProjectNotice, of notice: Notice, inHistory: Bool) -> NoticeFace {
        let project = project(of: notice)
        var face = projectFace(outcome, in: project, of: notice, inHistory: inHistory)
        if let project { face.onClick = showsProject(project) }
        return face
    }

    /// What an outcome of `project` shows, without the click that shows the project.
    private func projectFace(_ outcome: ProjectNotice, in project: ProjectStore?, of notice: Notice, inHistory: Bool)
        -> NoticeFace
    {
        var face: NoticeFace
        switch outcome {
        case .gitInitialized(let branch):
            face = initializedFace(branch, in: project, of: notice, inHistory: inHistory)
        case .failure(let title, let detail):
            face = NoticeFace(mark: .dot(.error), title: title, text: detail)
        case .done(let title, let detail):
            face = NoticeFace(mark: .dot(.done), title: title, text: detail)
        case .fetchFailed(let lines):
            face = NoticeFace(mark: .dot(.error), title: "Fetch failed")
            face.alert = lines.joined(separator: "\n")
        case .operationStopped(let operation):
            face = stoppedFace(operation, in: project, of: notice, inHistory: inHistory)
        case .removedMerged(let title, _, let undo):
            face = NoticeFace(mark: .dot(.done), title: title)
            face.links = links(undoRemoval(undo, in: project, of: notice), of: notice, inHistory)
        case .removedCopies(let title, let detail, let undo):
            face = NoticeFace(mark: .dot(.done), title: title, text: detail)
            face.links = links(undoRemoval(undo, in: project, of: notice), of: notice, inHistory)
        case .fileRename(let outcome):
            let text = [outcome.text, outcome.note].compactMap(\.self).joined(separator: "\n")
            face = NoticeFace(mark: Self.mark(of: outcome.tone), title: outcome.title, text: text)
            face.tab = "Files"
            face.alert = outcome.alert
        case .filesSent(let sent):
            face = sentFace(sent, in: project, of: notice, inHistory: inHistory)
        case .ignoreAdded(let added):
            face = Self.ignoredFace(added)
        }
        return face
    }

    /// `Added to .gitignore`, under it the branch and the line written.
    private static func ignoredFace(_ added: IgnoreAddedNotice) -> NoticeFace {
        var face = NoticeFace(mark: .dot(.done), title: added.title)
        face.tab = added.branch
        face.code = added.line
        return face
    }

    /// `Initialized git in shop` with Commit… of every file.
    private func initializedFace(_ branch: String, in project: ProjectStore?, of notice: Notice, inHistory: Bool)
        -> NoticeFace
    {
        var face = NoticeFace(
            mark: .dot(.done),
            title: "Initialized git in \(notice.source.projectName ?? "the project")",
            text: "Branch \(branch) · nothing committed yet"
        )
        guard let project, hooks?.git != nil else { return face }
        let commit = open("Commit…", of: notice) { [weak hooks] in
            hooks?.perform(
                .commit(
                    project,
                    CommitRequest(copy: project.main, allFiles: true, message: "Initial commit") { _ in }
                )
            )
        }
        face.links = links([commit], of: notice, inHistory)
        return face
    }

    /// `Merge stopped on conflicts` with what waits, and Resolve in Commit (⌘K), where it is finished.
    private func stoppedFace(_ operation: GitOperation, in project: ProjectStore?, of notice: Notice, inHistory: Bool)
        -> NoticeFace
    {
        var face = NoticeFace(
            mark: .dot(.waiting),
            title: OperationText.stopTitle(operation),
            text: OperationText.sentence(operation)
        )
        guard let project, hooks?.git != nil else { return face }
        let title = Keymap.tip("Resolve in Commit", command: "commit", in: store.settings.keymap)
        let resolve = open(title, of: notice) { [weak hooks] in
            hooks?.perform(.commit(project, CommitRequest(copy: project.main, allFiles: false, message: nil) { _ in }))
        }
        face.links = links([resolve], of: notice, inHistory)
        return face
    }

    /// `Sent .drakkar/workspace/ to dev-1` with Show on dev-1, `Already the same on dev-1`, or why a send failed.
    private func sentFace(_ sent: FilesSentNotice, in project: ProjectStore?, of notice: Notice, inHistory: Bool)
        -> NoticeFace
    {
        var face = NoticeFace(mark: Self.mark(of: sent.tone), title: sent.title, text: sent.text)
        face.tab = sent.origin
        if let show = sent.show, let place = project?.placeStore(on: show.hostId) {
            let link = open("Show on \(show.machine)", of: notice) { [weak self, weak place] in
                guard let self, let place else { return }
                self.showSent(show.item, in: place)
            }
            face.links = links([link], of: notice, inHistory)
        }
        return face
    }

    /// Show on <machine> of a send: the place's tab in front with Files open, on what was sent.
    private func showSent(_ item: FileSendItem, in place: ProjectStore) {
        let tab = place.tabStore
        if store.appWindows.window(of: tab)?.selectedProject !== tab { store.appWindows.select(tab) }
        tab.showPlace(place)
        place.viewState.showFilesPanel()
        hooks?.perform(.revealInFiles(place, item))
    }

    /// Shows `project` in its window again, once another project of the window is in front: a click on its
    /// notice.
    func showsProject(_ project: ProjectStore) -> () -> Void {
        { [weak store, weak project] in
            guard let store, let project, store.appWindows.window(of: project)?.selectedProject !== project else {
                return
            }
            store.appWindows.select(project)
        }
    }

    private func undoRemoval(_ undo: DeleteUndo, in project: ProjectStore?, of notice: Notice) -> [NoticeAction] {
        guard let project else { return [] }
        return [
            action("Undo", .undo, of: notice, undone: true) { Task { await project.removals.undoMergedRemoval(undo) } }
        ]
    }

    /// Returns the face of a carry's notice: `Synced files updated: 2` with the way and the files.
    ///
    /// A file not carried makes the dot yellow, a red line names it and Show in Review opens the copy's Review on
    /// it. A carry that wrote nothing says only what it did not carry.
    func carryFace(_ shown: AgentFilesCarryNotice, of notice: Notice, inHistory: Bool) -> NoticeFace {
        let conflicts = shown.carry.conflicts
        var face = NoticeFace(
            mark: .dot(conflicts.isEmpty ? .done : .waiting),
            title: AgentFileWording.carryTitle(shown),
            text: AgentFileWording.carried(shown)
        )
        let alert = conflicts.map { AgentFileWording.notCarriedLine($0, base: shown.baseName) }
        face.alert = alert.isEmpty ? nil : alert.joined(separator: "\n")
        if let conflict = conflicts.first, let project = project(of: notice),
            let copy = project.workspace(at: shown.copy)
        {
            let review = open("Show in Review", of: notice) { [weak hooks] in
                hooks?.perform(.reviewFile(project, copy, path: conflict.path))
            }
            face.links = links([review], of: notice, inHistory)
        }
        return face
    }

    // MARK: - Review

    func reviewFace(_ outcome: ReviewNotice, of notice: Notice, inHistory: Bool) -> NoticeFace {
        let project = project(of: notice)
        let review = project.flatMap { store.reviews?.store(for: $0) }
        var actions: [NoticeAction] = []
        let face: NoticeFace
        switch outcome {
        case .pushed(let remote, let local):
            face = NoticeFace(
                mark: .dot(.done),
                title: "Pushed \(remote) to origin",
                text: "from \(local) · upstream set"
            )
        case .merged:
            face = mergedFace(outcome, project: project, review: review, of: notice, actions: &actions)
        case .keptAgentFiles(let title, let detail, let path, let file):
            face = NoticeFace(mark: .dot(.error), title: title, text: detail)
            if let review, let workspace = project?.workspace(at: path) {
                actions.append(
                    open("Open in Review", of: notice) {
                        if let file { review.review(workspace, file: file) } else { review.review(workspace) }
                    }
                )
            }
        case .deleted:
            face = deletedFace(outcome, review: review, of: notice, actions: &actions)
        case .groupFinished(let report):
            face = groupFace(report, project: project, review: review, of: notice, actions: &actions)
        case .mergeOffline(let machine):
            face = NoticeFace(
                mark: .dot(.quiet),
                title: ReviewWording.mergeOffline(machine),
                text: ReviewWording.mergeOfflineDetail(machine)
            )
            if let machines = hooks?.machines?.machines {
                actions.append(open("Reconnect", of: notice) { machines.perform(.reconnect(machine)) })
            }
        default:
            face = plainReviewFace(outcome, of: notice, actions: &actions)
        }
        var shown = face
        shown.links = links(actions, of: notice, inHistory)
        return shown
    }

    /// The outcomes of Review that tell and lead nowhere else.
    private func plainReviewFace(_ outcome: ReviewNotice, of notice: Notice, actions: inout [NoticeAction])
        -> NoticeFace
    {
        switch outcome {
        case .failure(let title, let detail):
            return NoticeFace(mark: .dot(.error), title: title, text: detail)
        case .changedOnDisk(let path):
            return NoticeFace(
                mark: .dot(.waiting),
                title: "File changed on disk — diff refreshed",
                text: "nothing rolled back · \(path)"
            )
        default:
            let (title, detail) = NoticeContent.review(outcome).bannerWords
            return NoticeFace(mark: .dot(.done), title: title, text: detail)
        }
    }

    /// `Merged ws-2 into main` with what it took, View in Git log, and Undo of the workspace it deleted.
    private func mergedFace(
        _ outcome: ReviewNotice,
        project: ProjectStore?,
        review: ReviewStore?,
        of notice: Notice,
        actions: inout [NoticeAction]
    ) -> NoticeFace {
        guard
            case .merged(
                let name,
                let target,
                let commits,
                let files,
                let deleted,
                let stash,
                let undo,
                let agentFiles,
                let later,
                let commit
            ) =
                outcome
        else { return NoticeFace(mark: .dot(.done), title: "") }
        var text = Self.mergedDetail(commits: commits, files: files, deleted: deleted, later: later, stash: stash)
        text += Self.carriedDetail(agentFiles)
        // A workspace the merge deleted comes back with the same Undo as after Delete; the merge stays.
        if let review, let undo { actions.append(undoDelete(undo, review: review, of: notice)) }
        if let project { actions.append(viewInGitLog(project, at: commit, of: notice)) }
        return NoticeFace(mark: .dot(.done), title: "Merged \(name) into \(target)", text: text)
    }

    /// The agent files a merge carried, after its detail; none, no words.
    private static func carriedDetail(_ agentFiles: Int) -> String {
        agentFiles > 0 ? " · synced files updated: \(agentFiles)" : ""
    }

    private func viewInGitLog(_ project: ProjectStore, at commit: String?, of notice: Notice) -> NoticeAction {
        open("View in Git log", of: notice) { [weak hooks] in
            hooks?.perform(.showGitLog(project, commit.map { .commit($0) }))
        }
    }

    /// The one history row of a merge and of the removal of its workspace that followed: what `Merged … into
    /// main` shows when the merge deleted the workspace, its Undo that of the removal.
    ///
    /// - Parameters:
    ///   - merge: The notice of the merge.
    ///   - removal: The notice of the removal.
    /// - Returns: The row's face; `nil` for notices of other kinds.
    func mergeRemovedFace(merge: Notice, removal: Notice) -> NoticeFace? {
        guard
            case .review(.merged(_, _, let commits, let files, _, let stash, _, let agentFiles, _, let commit)) =
                merge.content,
            case .project(.removedMerged(_, _, let undo)) = removal.content
        else { return nil }
        let project = project(of: merge)
        var face = face(of: merge, inHistory: true)
        let deleted = !removal.isUndone
        face.text =
            Self.mergedDetail(commits: commits, files: files, deleted: deleted, later: false, stash: stash)
            + Self.carriedDetail(agentFiles)
        face.links =
            links(undoRemoval(undo, in: project, of: removal), of: removal, true)
            + links(project.map { [viewInGitLog($0, at: commit, of: merge)] } ?? [], of: merge, true)
        return face
    }

    /// `ws-3 deleted` with Show full output of a failed teardown and Undo.
    ///
    /// The text keeps the teardown's last line, the rest of what it printed is a click away; the notice stays
    /// under the output with its Undo.
    private func deletedFace(
        _ outcome: ReviewNotice,
        review: ReviewStore?,
        of notice: Notice,
        actions: inout [NoticeAction]
    ) -> NoticeFace {
        guard case .deleted(let title, let detail, let teardownFailed, let output, let undo) = outcome else {
            return NoticeFace(mark: .dot(.done), title: "")
        }
        if let output {
            actions.append(
                open("Show full output", of: notice, closes: false) { [weak self] in
                    guard let window = self?.window else { return }
                    RunSetupDialog.output(
                        output.text,
                        title: "Teardown output",
                        emptyText: "The teardown printed nothing.",
                        workspace: output.workspace
                    )
                    .show(in: window)
                }
            )
        }
        if let review, let undo { actions.append(undoDelete(undo, review: review, of: notice)) }
        return NoticeFace(mark: .dot(teardownFailed ? .waiting : .done), title: title, text: detail)
    }

    private func undoDelete(_ undo: DeleteUndo, review: ReviewStore, of notice: Notice) -> NoticeAction {
        action("Undo", .undo, tip: ReviewCoordinator.undoHint(undo), of: notice, undone: true) {
            Task { await review.finish.undoDelete(undo) }
        }
    }

    /// A line per project after a Merge or Push of a workspace of several repositories, with Retry for what
    /// failed and Undo of a Delete after the merge.
    private func groupFace(
        _ report: GroupFinishReport,
        project: ProjectStore?,
        review: ReviewStore?,
        of notice: Notice,
        actions: inout [NoticeAction]
    ) -> NoticeFace {
        let path = report.workspace
        if let retry = report.retry, let review, let workspace = project?.workspace(at: path) {
            actions.append(
                action("Retry", .undo, of: notice) {
                    Task {
                        switch retry {
                        case .merge: await review.groupFinish.beginGroupMerge(workspace)
                        case .push(let prefixes): await review.groupFinish.pushGroup(workspace, only: prefixes)
                        }
                    }
                }
            )
        }
        if let review, let undo = report.undo { actions.append(undoDelete(undo, review: review, of: notice)) }
        var lines = report.reason.map { [$0 + "."] } ?? []
        lines += report.projects.map(\.line)
        if report.deleted {
            lines.append("Workspace deleted")
        } else if let kept = report.kept {
            lines.append("Workspace kept: \(kept)")
        }
        let failed = report.projects.contains { !$0.succeeded } || report.reason != nil
        return NoticeFace(mark: .dot(failed ? .error : .done), title: report.title, text: lines.joined(separator: "\n"))
    }

    /// Returns `2 commits, 3 files · workspace deleted` under "Merged … into main".
    ///
    /// - Parameters:
    ///   - commits: Commits merged.
    ///   - files: Files they touch.
    ///   - deleted: The workspace was deleted with the merge.
    ///   - later: The workspace's own agent merged it with delete: it goes when the turn ends.
    ///   - stash: The stash commit your changes stay in.
    /// - Returns: The notice's text.
    static func mergedDetail(commits: Int, files: Int, deleted: Bool, later: Bool, stash: String?) -> String {
        var detail =
            plural(commits, "commit", "commits") + ", " + plural(files, "file", "files")
        if deleted { detail += " · workspace deleted" }
        if later { detail += " · deleted when \(AgentKind.defaultAgent.name)’s turn ends" }
        if let stash { detail += " · your changes stay in stash \(stash.prefix(7))" }
        return detail
    }

    // MARK: - Git

    /// The outcome of a git action, with View commits when it brought commits; one that kept your changes in
    /// a stash is a warning with Copy for the stash.
    func gitFace(_ report: GitActionReport, of notice: Notice, inHistory: Bool) -> NoticeFace {
        let project = project(of: notice)
        var actions: [NoticeAction] = []
        if let stash = report.keptStash {
            actions.append(
                open("Copy \(GitText.short(stash))", of: notice, closes: false) { [weak self] in
                    CopyNotice.copy(stash, as: .hash, in: self?.window)
                }
            )
        }
        if report.showsCommits || report.keptStash != nil, let project {
            actions.append(viewCommits(project, of: notice))
        }
        var face = NoticeFace(
            mark: .dot(report.keptStash == nil ? .done : .waiting),
            title: report.title,
            text: report.detail.isEmpty ? nil : report.detail
        )
        face.links = links(actions, of: notice, inHistory)
        return face
    }

    private func viewCommits(_ project: ProjectStore, of notice: Notice) -> NoticeAction {
        open("View commits", of: notice) { [weak hooks] in hooks?.perform(.showGitLog(project, nil)) }
    }

    /// What an action across the projects of a folder of several did, a line per project; a project that
    /// failed is a red line.
    func projectsFace(_ report: ProjectsReport, of notice: Notice, inHistory: Bool) -> NoticeFace {
        let done = report.doneLines.map(\.shown)
        let failed = report.failedLines.map(\.shown)
        let changed = report.lines.contains { $0.outcome != .unchanged && $0.outcome != .failed }
        let dot: DotStyle = !report.needsAttention ? .done : done.isEmpty ? .error : .waiting
        var face = NoticeFace(
            mark: .dot(dot),
            title: report.title,
            text: done.isEmpty ? nil : done.joined(separator: "\n")
        )
        face.alert = failed.isEmpty ? nil : failed.joined(separator: "\n")
        if changed, let project = project(of: notice) {
            face.links = links([viewCommits(project, of: notice)], of: notice, inHistory)
        }
        return face
    }

    /// `Deleted 6 branches`, how they went and what stayed, with Undo for the local ones; what git refused is
    /// a red line each.
    func branchesFace(_ result: BranchDeletionResult, of notice: Notice, inHistory: Bool) -> NoticeFace {
        let report = BranchDeletionReport(result: result)
        var face = NoticeFace(mark: .dot(report.dot), title: report.title, text: report.detail)
        face.alert = report.alert
        if let undo = result.undo, let project = project(of: notice), hooks?.git != nil {
            // The notice stays while an Undo is ignored, as another deletion runs, so it can be clicked again;
            // the Undo closes it once the branches came back.
            let id = notice.id
            let link = NoticeAction("Undo", role: .undo) { [weak hooks] in
                hooks?.perform(.undoBranchDeletion(project, undo, notice: id))
            }
            face.links = links([link], of: notice, inHistory)
        }
        return face
    }

    /// `Renamed to feature/b`, the old name and where the rename went; when origin refused, a yellow dot, git's
    /// answer as a red line and Retry on origin, `Retrying…` while it runs.
    func renamedFace(_ result: BranchRenameResult, of notice: Notice, inHistory: Bool) -> NoticeFace {
        var face = NoticeFace(
            mark: .dot(result.retry == nil ? .done : .waiting),
            title: result.title,
            text: result.detail
        )
        face.alert = result.alert
        if let retry = result.retry, let project = project(of: notice), hooks?.git != nil {
            let link = action("Retry on origin", running: "Retrying…", .undo, of: notice) { [weak hooks] in
                await hooks?.git?.retryBranchRename(retry, in: project) ?? false
            }
            face.links = links([link], of: notice, inHistory)
        }
        return face
    }
}
