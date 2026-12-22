import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Rows of the branch menu: git actions, then Recent, Local and Remote branches.
enum BranchMenu {
    /// A count after an action's title, such as `↓3` of Update project.
    typealias TitleCount = (text: String, color: RGBA)

    /// A row of the branch lists, before it becomes a menu entry.
    enum Slot: Equatable {
        /// Recent, Local or Remote, or a folder of the branches named with slashes.
        case group(title: String, depth: Int, isFolder: Bool, isCollapsed: Bool)
        case branch(BranchRef, depth: Int, title: String, inRecent: Bool)
        /// The branch of an agent's copy, under its full name: only a search shows it.
        case searchOnly(BranchRef, depth: Int)
    }

    /// The indent of a row `depth` levels in: a group's rows one step in, a folder's rows two levels deeper and
    /// under the folder's name, as in the IDE.
    static func indent(depth: Int) -> CGFloat {
        guard depth > 0 else { return 0 }
        return TitleBarMetrics.menuIndent + CGFloat((depth - 1) / 2) * PopupMenu.folderNameOffset
    }

    /// The counts after Update project and Push…, only the non-zero ones, in the title bar's colours:
    /// what comes in purple, what goes out green.
    static func counts(ahead: Int, behind: Int) -> (behind: TitleCount?, ahead: TitleCount?) {
        (
            behind > 0 ? (text: "↓\(behind)", color: Theme.Color.statusRemote) : nil,
            ahead > 0 ? (text: "↑\(ahead)", color: Theme.Color.statusDone) : nil
        )
    }

    /// The menu of `entries`: a branch's actions to its right, opened by a click only, since the pointer
    /// crosses many branches on its way; searchable unless it is a submenu, whose window never takes keys.
    static func menu(_ entries: [MenuEntry], width: CGFloat, searchable: Bool = true) -> PopupMenu {
        let menu = PopupMenu(
            entries,
            width: width,
            searchPlaceholder: searchable ? "Search branches and actions" : nil
        )
        menu.submenuPlacement = .overlappingRight
        menu.opensSubmenusOnHover = false
        return menu
    }

    /// The rows of the branch menu of a folder of several repositories: Update all projects, Commit…, Push…
    /// and New branch in all projects…, then Projects, each project with its branch and its own branch menu
    /// in a submenu.
    ///
    /// - Parameters:
    ///   - root: The folder's project.
    ///   - projects: Each repository with its branches and tags, in the order of the list.
    ///   - hooks: The window's actions.
    /// - Returns: The menu's rows; Commit… commits with one message in each project of the current copy.
    static func rootEntries(
        for root: ProjectStore,
        projects: [(repository: RootRepository, refs: [BranchRef])],
        hooks: WindowHooks
    ) -> [MenuEntry] {
        var entries: [MenuEntry] = []
        let keymap = root.windowApp?.settings.keymap ?? [:]
        func action(
            _ title: String,
            _ icon: Icon,
            _ command: String,
            _ run: @escaping @MainActor @Sendable (WindowHooks, ProjectStore) -> Void
        ) -> MenuItem {
            let key = Keymap.keys(ofCommand: command, in: keymap)
            return MenuItem(title, icon: icon, key: key) { [weak root, weak hooks] in
                guard let root, let hooks else { return }
                run(hooks, root)
            }
        }
        let counts = counts(ahead: root.totalAhead, behind: root.totalBehind)
        var update = action("Update all projects", .update, "update") { $0.perform(.updateAllProjects($1)) }
        update.titleCount = counts.behind
        entries.append(.item(update))
        // One message, a commit in each project with checked files.
        var commit = action("Commit…", .commit, "commit") { hooks, root in
            hooks.perform(
                .commit(
                    root,
                    CommitRequest(copy: hooks.currentCopy(of: root), allFiles: false, message: nil) { _ in }
                )
            )
        }
        let changed = projects.filter { $0.repository.store.gitState.uncommittedCount > 0 }
            .map(\.repository.project.name)
        commit.detail = changed.isEmpty ? nil : "in " + changed.joined(separator: ", ")
        entries.append(.item(commit))
        var push = action("Push…", .push, "push") { $0.perform(.pushAllProjects($1)) }
        let pushing = projects.filter { $0.repository.store.gitState.ahead > 0 }.map(\.repository.project.name)
        push.titleCount = counts.ahead
        push.detail = pushing.isEmpty ? nil : "in " + pushing.joined(separator: ", ")
        if pushing.isEmpty {
            push.isEnabled = false
            push.note = "up to date"
        }
        entries.append(.item(push))
        entries.append(
            .item(action("New branch in all projects…", .plus, "newBranch") { $0.perform(.newBranchInAllProjects($1)) })
        )
        entries.append(.divider)
        var group = MenuItem("Projects")
        group.titleLook.isGroup = true
        group.nesting.isCollapsible = true
        group.nesting.showsDisclosure = true
        group.note = "\(projects.count)"
        entries.append(.item(group))
        for (repository, refs) in projects {
            entries.append(.item(projectRow(repository, refs: refs, hooks: hooks)))
        }
        return entries
    }

    /// A project of a folder of several: its name, the branch it is on and what it has to push; its submenu
    /// is the branch menu of its repository.
    private static func projectRow(_ repository: RootRepository, refs: [BranchRef], hooks: WindowHooks) -> MenuItem {
        let store = repository.store
        var item = MenuItem(repository.project.name, icon: .folder)
        item.iconColor = Theme.Color.textMuted
        item.nesting.indent = TitleBarMetrics.menuIndent
        item.note = store.mainName
        item.titleCount = counts(ahead: store.gitState.ahead, behind: 0).ahead
        item.showsMore = true
        item.submenu = { [weak store, weak hooks] in
            guard let store, let hooks else { return PopupMenu([], width: TitleBarMetrics.projectMenuWidth) }
            let rows = entries(for: store, refs: refs, hooks: hooks, asProject: true)
            return menu(rows, width: TitleBarMetrics.projectMenuWidth, searchable: false)
        }
        return item
    }

    /// The rows of the branch menu of one repository: its git actions, then Recent, Local and Remote.
    ///
    /// - Parameters:
    ///   - project: The repository's store.
    ///   - refs: Its branches and tags.
    ///   - hooks: The window's actions.
    ///   - asProject: For the submenu of a project of a folder of several: the actions name the project, carry
    ///     no shortcut (the keys act on all projects), and Commit… and Push… are off with nothing to do.
    /// - Returns: The menu's rows.
    static func entries(
        for project: ProjectStore,
        refs: [BranchRef],
        hooks: WindowHooks,
        asProject: Bool = false
    ) -> [MenuEntry] {
        var entries: [MenuEntry] = []
        let keymap = project.windowApp?.settings.keymap ?? [:]
        // The handler gets the hooks as an argument instead of capturing a hook closure: a
        // captured non-Sendable closure fails region checking in release builds.
        func action(
            _ title: String,
            _ icon: Icon,
            _ command: String?,
            count: TitleCount? = nil,
            off note: String? = nil,
            _ run: @escaping @MainActor @Sendable (WindowHooks, ProjectStore) -> Void
        ) {
            let key = asProject ? nil : command.flatMap { Keymap.keys(ofCommand: $0, in: keymap) }
            var item = MenuItem(title, icon: icon, key: key) { [weak project, weak hooks] in
                guard let project, let hooks else { return }
                run(hooks, project)
            }
            item.titleCount = count
            if let note {
                item.isEnabled = false
                item.note = note
            }
            entries.append(.item(item))
        }
        let counts = counts(ahead: project.gitState.ahead, behind: project.gitState.behind)
        let name = asProject ? project.repositoryName : nil
        action(name.map { "Update \($0)" } ?? "Update project", .update, "update", count: counts.behind) {
            $0.perform(.updateProject($1))
        }
        let nothingToCommit = asProject && project.gitState.uncommittedCount == 0
        action("Commit…", .commit, "commit", off: nothingToCommit ? "nothing to commit" : nil) { hooks, project in
            hooks.perform(
                .commit(
                    project,
                    CommitRequest(copy: hooks.currentCopy(of: project), allFiles: false, message: nil) { _ in }
                )
            )
        }
        let upToDate = asProject && project.gitState.isUpToDateWithUpstream
        action("Push…", .push, "push", count: counts.ahead, off: upToDate ? "up to date" : nil) {
            $0.perform(.push($1))
        }
        entries.append(.divider)
        action("New branch…", .plus, "newBranch") { $0.perform(.newBranch($1)) }
        action("Checkout tag or revision…", .tag, nil) { $0.perform(.checkoutRevision($1)) }
        entries.append(.divider)

        let inWorkspace = project.branchHolders
        func branchRow(_ ref: BranchRef, depth: Int, title: String, inRecent: Bool) -> MenuEntry {
            var item = MenuItem(title, icon: .branch)
            item.submenu = { [weak project, weak hooks] in
                guard let project, let git = hooks?.git else {
                    return PopupMenu([], width: Metrics.rowMenuWidth)
                }
                return git.branchMenu(project, ref: ref)
            }
            item.search.text = ref.name
            item.nesting.indent = Self.indent(depth: depth)
            item.iconColor = Theme.Color.statusRemote
            item.star = MenuStar(
                isOn: { [weak project] in project?.gitState.isFavourite(ref) ?? false },
                isCurrent: ref.isCurrent,
                toggle: { [weak project] in project?.gitState.toggleFavourite(ref) }
            )
            item.showsMore = true
            // A workspace's branch can be renamed, starred or branched from here; its menu keeps Checkout and
            // Delete off.
            if let workspace = inWorkspace[ref.name], ref.kind == .local {
                item.note = project.checkedOutNote(holder: workspace)
                item.noteColor = Theme.Color.statusWaiting
                item.hint = GitText.heldByAnotherWorktree
            } else {
                item.note = inRecent ? ref.upstream : nil
            }
            return .item(item)
        }
        // Groups and folders fold on a click; a folder's chevron takes a column before its icon.
        func group(_ title: String, depth: Int, folder: Bool, collapsed: Bool) -> MenuEntry {
            var item = MenuItem(title, icon: folder ? .folder : nil)
            item.titleLook.isGroup = !folder
            item.nesting.isCollapsible = true
            item.nesting.isCollapsed = collapsed
            item.nesting.showsDisclosure = true
            item.iconColor = Theme.Color.textMuted
            item.nesting.indent = Self.indent(depth: depth)
            return .item(item)
        }
        let favouritesFirst = project.gitState.favouritesFirst
        for slot in slots(refs, holders: inWorkspace, agents: project.agents, favouritesFirst: favouritesFirst) {
            switch slot {
            case .group(let title, let depth, let isFolder, let isCollapsed):
                entries.append(group(title, depth: depth, folder: isFolder, collapsed: isCollapsed))
            case .branch(let ref, let depth, let title, let inRecent):
                entries.append(branchRow(ref, depth: depth, title: title, inRecent: inRecent))
            case .searchOnly(let ref, let depth):
                guard case .item(var item) = branchRow(ref, depth: depth, title: ref.name, inRecent: false) else {
                    continue
                }
                item.search.isOnlyFound = true
                entries.append(.item(item))
            }
        }
        return entries
    }

    /// The Recent, Local and Remote lists of `refs`.
    ///
    /// - Parameters:
    ///   - refs: Every branch and tag of the project; tags and `origin/HEAD` are left out.
    ///   - holders: The copy that has each branch checked out, by branch name; Recent leaves those out.
    ///   - agents: The agents whose copies' branches stand apart.
    ///   - favouritesFirst: Splits branches into the favourites, in the order they lead, and the rest.
    /// - Returns: The rows in menu order. The branches of agents' copies (``isCopyBranch(_:agents:)``) are left
    ///   out of Recent and stand last in Local and Remote for a search only, unless starred.
    static func slots(
        _ refs: [BranchRef],
        holders: [String: String],
        agents: AgentRegistry,
        favouritesFirst: ([BranchRef]) -> (favourites: [BranchRef], others: [BranchRef])
    ) -> [Slot] {
        let isCopyBranch = { (ref: BranchRef) in Self.isCopyBranch(ref, agents: agents) }
        var slots: [Slot] = []
        let locals = refs.filter { $0.kind == .local }
        let recent = locals.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
            .filter { holders[$0.name] == nil && !isCopyBranch($0) }.prefix(TitleBarMetrics.recentBranches)
        // Branches named with slashes go into folders, as in the IDE: `feature/bots` is `bots` in
        // `feature`. Folders come first, each in the order its first branch comes.
        func tree(_ branches: [(ref: BranchRef, name: Substring)], depth: Int, inRecent: Bool = false) {
            var folders: [Substring] = []
            var nested: [Substring: [(ref: BranchRef, name: Substring)]] = [:]
            var leaves: [(ref: BranchRef, name: Substring)] = []
            for branch in branches {
                guard let slash = branch.name.firstIndex(of: "/") else {
                    leaves.append(branch)
                    continue
                }
                let folder = branch.name[..<slash]
                if nested[folder] == nil { folders.append(folder) }
                nested[folder, default: []].append((branch.ref, branch.name[branch.name.index(after: slash)...]))
            }
            // Recent holds a few branches and shows them; the folders of Local and Remote open on a click.
            for folder in folders {
                slots.append(.group(title: String(folder), depth: depth, isFolder: true, isCollapsed: !inRecent))
                tree(nested[folder] ?? [], depth: depth + 2, inRecent: inRecent)
            }
            for leaf in leaves {
                slots.append(.branch(leaf.ref, depth: depth, title: String(leaf.name), inRecent: inRecent))
            }
        }
        if !recent.isEmpty {
            slots.append(.group(title: "Recent", depth: 0, isFolder: false, isCollapsed: false))
            tree(recent.map { ($0, Substring($0.name)) }, depth: 1, inRecent: true)
        }
        // Favourites lead their group under their full name, out of their folder: one branch, one place.
        func branches(_ refs: [BranchRef]) {
            let parts = favouritesFirst(refs)
            for ref in parts.favourites {
                slots.append(.branch(ref, depth: 1, title: ref.name, inRecent: false))
            }
            let copies = parts.others.filter { Self.isCopyBranch($0, agents: agents) }
            let mine = parts.others.filter { !Self.isCopyBranch($0, agents: agents) }
            tree(mine.map { ($0, Substring($0.name)) }, depth: 1)
            slots += copies.map { Slot.searchOnly($0, depth: 1) }
        }
        if !locals.isEmpty {
            slots.append(.group(title: "Local", depth: 0, isFolder: false, isCollapsed: true))
            branches(locals)
        }
        let remotes = refs.filter { $0.kind == .remote && !$0.name.hasSuffix("/HEAD") }
        if !remotes.isEmpty {
            slots.append(.group(title: "Remote", depth: 0, isFolder: false, isCollapsed: true))
            // `origin/feature/bots` is `feature/bots` in the `origin` folder.
            branches(remotes)
        }
        return slots
    }

    /// True for the branch of an agent's copy (``AgentRegistry/isCopyBranch(_:)``), local or on a remote.
    static func isCopyBranch(_ ref: BranchRef, agents: AgentRegistry) -> Bool {
        guard ref.kind == .remote else { return agents.isCopyBranch(ref.name) }
        guard let slash = ref.name.firstIndex(of: "/") else { return false }
        return agents.isCopyBranch(String(ref.name[ref.name.index(after: slash)...]))
    }
}
