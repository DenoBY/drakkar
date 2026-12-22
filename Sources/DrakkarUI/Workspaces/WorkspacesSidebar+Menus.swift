import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

// MARK: - Menus

extension WorkspacesSidebar {
    /// "+ New workspace" and its agents and Shell: a workspace from the main branch, or in a folder of several
    /// repositories the form, where its projects are checked.
    func createWorkspace(agent: AgentKind) {
        guard let project else { return }
        guard !project.repository.isMultiRepo else {
            onNewWorkspaceWithOptions?(NewWorkspaceRequest(agent: agent))
            return
        }
        Task { @MainActor [weak project] in await project?.creations.newWorkspace(agent: agent) }
    }

    func showNewWorkspaceMenu(
        from button: ChromeButton,
        openOptions: (() -> Void)?,
        create: ((AgentKind) -> Void)?
    ) {
        guard let window, let project else { return }
        let keymap = project.windowApp?.settings.keymap ?? [:]
        let newKey = Keymap.keys(ofCommand: "newWorkspace", in: keymap)
        let kinds: [MenuEntry] = (AgentKind.agents + [.shell]).map { kind in
            var item = MenuItem(kind.name.capitalized, glyph: kind.mark, key: kind == .defaultAgent ? newKey : nil) {
                create?(kind)
            }
            item.iconColor = kind.markColor
            return .item(item)
        }
        let options = MenuItem("With options…", key: Keymap.keys(ofCommand: "newWorkspaceOptions", in: keymap)) {
            openOptions?()
        }
        let hooks = self.hooks
        let settings = MenuItem("Workspace settings…", icon: .gear) { [weak project] in
            guard let project else { return }
            // This Mac's settings first, from a place on a server too: its Machine select shows the others.
            let thisMac = project.isServerPlace ? project.placeGroup.first { !$0.isServerPlace } : nil
            hooks.perform(.openWorkspaceSettings(thisMac ?? project))
        }
        let menu = PopupMenu(
            kinds + [.item(options), .divider, .item(settings)],
            width: newWorkspace.frame.width
        )
        button.isOn = true
        let anchor = newWorkspace.convert(newWorkspace.bounds, to: nil)
        menu.show(in: window, anchor: anchor, placement: .belowLeading) { [weak button] in button?.isOn = false }
    }

    /// Review of the main checkout; a folder of several repositories that is no repository itself has no
    /// checkout of its own, so the Review mode shows its projects.
    func reviewMain(of project: ProjectStore) {
        guard project.repository.isGit else {
            project.viewState.show(.review)
            return
        }
        hooks.perform(.reviewChanges(project, project.main))
    }

    /// The context menu of YOUR BRANCH's row of `project`: this sidebar's, or another place's listed here.
    ///
    /// The menu of another place's row shows over this place; only an item that acts in that place shows it.
    func showMainMenu(of project: ProjectStore, at point: NSPoint) {
        guard let window else { return }
        var items: [MenuEntry] = [
            .item(
                MenuItem(
                    "Open tab",
                    icon: .terminal,
                    action: inPlace(of: project) { [weak project] in
                        project?.tabState.openMain()
                    }
                )
            )
        ]
        if project.repository.isMultiRepo, !project.repository.isGit {
            items.append(
                .item(
                    MenuItem(
                        "Review",
                        icon: .review,
                        action: inPlace(of: project) { [weak self, weak project] in
                            guard let project else { return }
                            self?.reviewMain(of: project)
                        }
                    )
                )
            )
        }
        if project.repository.isGit {
            let hooks = self.hooks
            let review = MenuItem(
                "Review",
                icon: .review,
                action: inPlace(of: project) { [weak project] in
                    guard let project else { return }
                    hooks.perform(.reviewChanges(project, project.main))
                }
            )
            items.append(.item(review))
            items.append(
                .item(
                    MenuItem(
                        "Commit…",
                        icon: .commit,
                        key: Keymap.keys(ofCommand: "commit", in: project.windowApp?.settings.keymap ?? [:]),
                        action: inPlace(of: project) { [weak project] in
                            guard let project else { return }
                            hooks.perform(
                                .commit(
                                    project,
                                    CommitRequest(copy: project.main, allFiles: false, message: nil) { _ in }
                                )
                            )
                        }
                    )
                )
            )
        }
        // A server's folder is not on this Mac: Finder has nothing to show.
        let reveal = revealItems(for: project.main.path, in: project)
        items += reveal.filter { entry in
            guard project.isServerPlace, case .item(let item) = entry else { return true }
            return item.title != "Reveal in Finder"
        }
        var entries = offlineEntries(items, for: .branch(project.project.root.path))
        let places = placeItems(for: project)
        if !places.isEmpty { entries += [.divider] + places }
        let menu = PopupMenu(entries, width: Metrics.rowMenuWidth)
        menu.show(in: window, anchor: nil, placement: .at(point))
    }

    /// Opens the context menu of YOUR BRANCH's row, as a right click on it would; for the harness.
    package func showMainMenu() {
        guard let project else { return }
        let row = mainRow
        showMainMenu(of: project, at: row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil))
    }

    /// Opens the context menu of the row for `folderName`, as a right click on it would; for the harness.
    package func showMenu(forWorkspace folderName: String) {
        guard let project, let workspace = project.workspaces.first(where: { $0.folderName == folderName }),
            let row = rows[workspace.path]
        else { return }
        showMenu(for: workspace, in: project, at: row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil))
    }

    /// Disables a Merge or Push row and says why: briefly on the right, in full in the hint.
    private static func finishItem(_ item: MenuItem, block: FinishBlock?) -> MenuItem {
        guard let block else { return item }
        var item = item
        item.isEnabled = false
        item.note = block.note
        item.hint = block.reason
        return item
    }

    /// Run full setup, disabled with the reason on the right while it cannot run; none without a full
    /// setup or while it runs.
    private func fullSetupItems(for path: URL, in project: ProjectStore) -> [MenuEntry] {
        guard project.settings.snapshot().fullSetup != nil, !project.setups.runsFullSetup(at: path) else { return [] }
        var item = MenuItem(
            "Run full setup",
            icon: .update,
            action: inPlace(of: project) { [weak project] in
                guard let project else { return }
                Task { await project.setups.runFullSetup(in: path) }
            }
        )
        if let block = project.setups.fullSetupBlock(at: path) {
            item.isEnabled = false
            item.note = block.reason
        }
        return [.item(item)]
    }

    /// The context menu of the row of `workspace` of `project`: this sidebar's, or another place's listed here.
    ///
    /// The menu of another place's row shows over this place; only an item that acts in that place shows it.
    func showMenu(for workspace: WorkspaceModel, in project: ProjectStore, at point: NSPoint) {
        guard let window else { return }
        let hooks = self.hooks
        let mergeInto = project.mergeTarget(of: workspace).name
        let path = workspace.path
        let stopTitle =
            project.setups.runningSetup(at: path) != nil
            ? "Stop setup" : project.setups.runsFullSetup(at: path) ? "Stop full setup" : nil
        let stopSetup: [MenuEntry] =
            stopTitle.map { title in
                [
                    .item(
                        MenuItem(title, icon: .close) { [weak project] in
                            guard let project else { return }
                            Task { await project.setups.stopSetup(at: path) }
                        }
                    ),
                    .divider,
                ]
            } ?? []
        let group = project.groups.groupRow(of: workspace)
        // The root's full setup is its window's: a workspace of several repositories never runs it.
        let fullSetup = group == nil ? fullSetupItems(for: path, in: project) : []
        let several = group.flatMap { $0.names.count > 1 ? $0 : nil }
        let mergeTitle = several.map { GroupFinishTitle.merge($0.finishCount) } ?? "Merge into \(mergeInto)…"
        let addProject: [MenuEntry] = group == nil ? [] : [.divider, .item(addProjectItem(to: workspace, in: project))]
        let entries: [MenuEntry] =
            stopSetup + [
                .item(
                    MenuItem(
                        "Open tab",
                        icon: .terminal,
                        action: inPlace(of: project) { [weak project, weak workspace] in
                            guard let workspace else { return }
                            project?.tabState.open(workspace)
                        }
                    )
                ),
                .item(
                    MenuItem(
                        "Review",
                        icon: .review,
                        action: inPlace(of: project) { [weak project, weak workspace] in
                            guard let project, let workspace else { return }
                            hooks.perform(.reviewChanges(project, workspace))
                        }
                    )
                ),
            ] + fullSetup + [
                .item(
                    Self.finishItem(
                        MenuItem(
                            mergeTitle,
                            icon: .merge,
                            action: inPlace(of: project) { [weak project, weak workspace] in
                                guard let project, let workspace else { return }
                                hooks.perform(.merge(project, workspace))
                            }
                        ),
                        block: workspace.mergeBlock
                    )
                ),
                .item(
                    Self.finishItem(
                        MenuItem(
                            "Push branch",
                            icon: .push,
                            action: inPlace(of: project) { [weak project, weak workspace] in
                                guard let project, let workspace else { return }
                                hooks.perform(.pushWorkspace(project, workspace))
                            }
                        ),
                        block: workspace.pushBlock
                    )
                ),
            ] + moveItems(for: workspace, in: project) + addProject + [
                .item(
                    MenuItem(
                        "Rename…",
                        icon: .pencil,
                        hint: "Renames it in the list and its tab; the branch and folder stay",
                        action: inPlace(of: project) { [weak project, weak workspace] in
                            guard let workspace else { return }
                            project?.viewState.beginRename(.workspace(workspace.path))
                        }
                    )
                )
            ] + revealItems(for: workspace.path, in: project) + [
                .divider,
                .item(
                    {
                        var item = MenuItem(
                            "Delete workspace…",
                            icon: .trash,
                            action: inPlace(of: project) { [weak project, weak workspace] in
                                guard let project, let workspace else { return }
                                hooks.perform(.deleteWorkspace(project, workspace))
                            }
                        )
                        item.isDestructive = true
                        return item
                    }()
                ),
            ]
        // Room for a reason on the right of "Push branch" or "Run full setup".
        let fullSetupBlocked = !fullSetup.isEmpty && project.setups.fullSetupBlock(at: path) != nil
        let blocked = workspace.mergeBlock != nil || workspace.pushBlock != nil || fullSetupBlocked
        let menu = PopupMenu(
            offlineEntries(entries, for: .workspace(workspace.path.path)),
            width: Metrics.rowMenuWidth + (blocked ? 110 : 0)
        )
        menu.show(in: window, anchor: nil, placement: .at(point))
    }

    /// Add project ›: the folder's projects the workspace lacks, each `from` the branch its worktree starts at.
    private func addProjectItem(to workspace: WorkspaceModel, in project: ProjectStore) -> MenuItem {
        var item = MenuItem("Add project", icon: .plus)
        item.showsMore = true
        item.submenu = { [weak project, weak workspace] in
            guard let project, let workspace else {
                return PopupMenu([], width: WorkspacesSidebarMetrics.addProjectMenuWidth)
            }
            let addable = project.groups.addableProjects(to: workspace)
            guard !addable.isEmpty else {
                var none = MenuItem("Every project is in it")
                none.isEnabled = false
                return PopupMenu([.item(none)], width: WorkspacesSidebarMetrics.addProjectMenuWidth)
            }
            let entries: [MenuEntry] = addable.map { addable in
                var row = MenuItem(addable.name, icon: .folder) { [weak project, weak workspace] in
                    guard let project, let workspace else { return }
                    Task { await project.groups.addProjectFromMenu(addable.path, to: workspace) }
                }
                row.iconColor = Theme.Color.textMuted
                row.note = "from \(addable.base)"
                return .item(row)
            }
            return PopupMenu(entries, width: WorkspacesSidebarMetrics.addProjectMenuWidth)
        }
        return item
    }

    /// Reveal in Finder and Copy path of a folder of the place of `project`, its path under the home of that place's
    /// machine; `shown` is the folder Finder opens when `path` is gone.
    func revealItems(for path: URL, in project: ProjectStore, revealing shown: URL? = nil) -> [MenuEntry] {
        let display = project.shownPath(path)
        return [
            .item(
                MenuItem("Reveal in Finder", icon: .reveal, hint: display) {
                    NSWorkspace.shared.activateFileViewerSelecting([shown ?? path])
                }
            ),
            .item(
                MenuItem("Copy path", icon: .copy, hint: display) { [weak self] in
                    CopyNotice.copy(path.path(percentEncoded: false), as: .folderPath, in: self?.window)
                }
            ),
        ]
    }
}
