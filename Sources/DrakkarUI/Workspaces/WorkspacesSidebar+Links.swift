import AppKit
import DrakkarCore
import DrakkarState

/// Linked workspaces in the sidebar: the `⇄ frontend` chip, the row of the member `claude` does not run in,
/// and the unlinked note with Show where it was · Dismiss (`Main.dc.html`, block 4 of
/// "Worktree: копии агентов, пропавшие папки, External, связанные воркспейсы"; `Errors.dc.html`, block 2 of
/// "Errors: связанный воркспейс откачен или разорван, setup пропущен или не сработал").
extension WorkspacesSidebar {
    /// What the row of `workspace` shows once its link is taken into account.
    func linkedContent(_ content: WorkspaceRowContent, of workspace: WorkspaceModel, project: ProjectStore)
        -> WorkspaceRowContent
    {
        guard let app = project.app, let link = app.link(of: workspace) else { return content }
        var linked = content
        switch app.state(of: link) {
        case .linked:
            linked.link = Self.chip(of: workspace, link: link, project: project, app: app)
            guard !app.isLinkPrimary(workspace) else { return linked }
            // claude runs in the primary member: its status and note stand for this row too.
            let primaryName = LinkNames.repository(link.primary)
            if let place = app.primaryWorkspace(of: workspace) {
                let tab = place.project.tab(for: place.workspace)
                let status = place.project.status(of: place.workspace)
                linked.status = tab == nil ? .idle : status.dotStyle
                linked.note = LinkNames.secondaryNote(place.project.note(for: place.workspace), primary: primaryName)
                linked.noteColor = status == .needsYou ? Theme.Color.statusWaiting : Theme.Color.textMuted
            } else {
                linked.status = .idle
                linked.note = "claude in \(primaryName)"
                linked.noteColor = Theme.Color.textMuted
            }
            linked.isCurrent = false
            linked.hint = "claude runs in \(primaryName) · click to open its tab there"
        case .unlinked(let missing):
            let gone = Self.goneProjects(of: link, missing: missing, besides: workspace)
            guard !gone.isEmpty else { return content }
            linked.note = "unlinked · \(gone.joined(separator: ", ")) copy gone"
            linked.noteColor = Theme.Color.statusWaiting
            linked.hint = "claude keeps working here; it starts without the other folder next time"
        }
        return linked
    }

    /// The `⇄` chip of a linked row: the other half's changes, and its project unless the row's parent
    /// is linked too and names it already (`Main.dc.html`, "Агенты создают воркспейсы", block 3).
    private static func chip(of workspace: WorkspaceModel, link: WorkspaceLink, project: ProjectStore, app: AppStore)
        -> LinkChipContent?
    {
        guard let other = LinkNames.otherProject(of: link, besides: workspace) else { return nil }
        let parentIsLinked = project.parentWorkspace(of: workspace).map { app.link(of: $0) != nil } ?? false
        let half = app.otherHalf(of: workspace)?.workspace
        return LinkChipContent(
            project: parentIsLinked ? nil : other,
            otherProject: other,
            additions: half?.additions,
            deletions: half?.deletions
        )
    }

    /// Show where it was · Dismiss under a linked workspace whose other copy is gone; `nil` otherwise.
    func unlinkedActions(for workspace: WorkspaceModel, project: ProjectStore) -> Slot? {
        guard let app = project.app, let link = app.link(of: workspace),
            case .unlinked(let missing) = app.state(of: link),
            let gone = missing.first(where: { LinkNames.pathKey($0) != LinkNames.pathKey(workspace.path) })
        else { return nil }
        let row =
            worktreeRows.linkActions[workspace.path]
            ?? {
                let made = RowActionsView(indent: WorktreeRowMetrics.workspaceActionIndent)
                worktreeRows.linkActions[workspace.path] = made
                return made
            }()
        let shown = project.nearestFolder(to: gone)
        let display = (shown.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
        let id = link.id
        row.show([
            RowAction(title: "Show where it was", hint: "The nearest folder still there: \(display)") {
                NSWorkspace.shared.activateFileViewerSelecting([shown])
            },
            RowAction(
                title: "Dismiss",
                hint: "Unlink: both stay as ordinary workspaces",
                isMuted: true
            ) { [weak app] in
                Task { await app?.unlink(id) }
            },
        ])
        return Slot(row, row.height(forWidth: bounds.width), 0)
    }

    /// A row click: the member `claude` does not run in jumps to the primary's project, whose row
    /// click then decides between its last tab and the row menu.
    func openRow(_ workspace: WorkspaceModel, project: ProjectStore) {
        guard let app = project.app, let link = app.link(of: workspace), app.state(of: link) == .linked,
            !app.isLinkPrimary(workspace)
        else {
            clickRow(workspace, project: project)
            return
        }
        let primaryKey = LinkNames.pathKey(link.primary)
        guard let primary = link.members.first(where: { LinkNames.pathKey($0.projectRoot) == primaryKey }) else {
            return
        }
        LinkNames.withProject(at: link.primary, app: app) { [weak app] store in
            // Re-check after a project opened: the link's worktree may be gone meanwhile.
            guard let model = LinkNames.workspace(at: primary.worktree, in: store) else {
                app?.select(store)
                return
            }
            app?.handRowClick(model, to: store)
        }
    }

    /// The `⇄` chip: the other project, at the same workspace; the primary's row is clicked there.
    func openLinkedProject(of workspace: WorkspaceModel, project: ProjectStore) {
        guard let app = project.app, let link = app.link(of: workspace),
            let other = link.others(than: workspace.path).first
        else { return }
        let otherIsPrimary = LinkNames.pathKey(other.projectRoot) == LinkNames.pathKey(link.primary)
        LinkNames.withProject(at: other.projectRoot, app: app) { [weak app] store in
            guard otherIsPrimary, let model = LinkNames.workspace(at: other.worktree, in: store) else {
                app?.select(store)
                return
            }
            app?.handRowClick(model, to: store)
        }
    }

    /// The repositories whose member is among `missing`, this workspace's own left out.
    private static func goneProjects(of link: WorkspaceLink, missing: [URL], besides workspace: WorkspaceModel)
        -> [String]
    {
        let gone = Set(missing.map(LinkNames.pathKey))
        return link.others(than: workspace.path).filter { gone.contains(LinkNames.pathKey($0.worktree)) }
            .map { LinkNames.repository($0.projectRoot) }
    }
}
