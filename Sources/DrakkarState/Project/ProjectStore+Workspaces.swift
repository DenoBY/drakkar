import DrakkarCore
import DrakkarServices
import Foundation

extension ProjectStore {
    /// Creates a workspace from the main branch and opens its tab (⌘N, "+ New workspace").
    ///
    /// The folder is the next free `ws-N`; the branch is `request.branchName` made by
    /// `BranchName.compose` with the type, or `ws-N` itself. Setup, teardown and the copied files are
    /// the project's ``workspaceSettings()``. A setup from the repository that is not approved yet
    /// waits in ``setupApproval``: the agent starts once ``approveSetup(hash:)`` or ``skipSetup()``
    /// answers.
    ///
    /// Without commits the "needs a first commit" dialog opens instead. A failure replaces the
    /// "creating…" row with an error card; nothing is left behind.
    ///
    /// - Parameter request: Branch, base and what starts in the new tab.
    package func newWorkspace(_ request: NewWorkspaceRequest = NewWorkspaceRequest()) async {
        guard case .git(let hasCommits) = repository, creatingWorkspace == nil else { return }
        guard hasCommits else {
            dialog = .firstCommit(agent: request.agent, request: request)
            return
        }
        // Claimed before the first await, so a second ⌘N waits for this one instead of taking the same ws-N.
        creatingWorkspace = PendingWorkspace(name: "", agent: request.agent)
        creatingProgress = nil
        workspaceError = nil
        if let problem = await branchNameProblem(type: request.branchType, name: request.branchName) {
            creatingWorkspace = nil
            notice = .failure(title: "Workspace not created", detail: problem.message)
            return
        }
        let layout: WorktreeLayout
        let name: String
        do {
            layout = try await services.worktrees.layout(for: project.root, settings: app?.settings ?? Settings())
            name = try await services.worktrees.nextFreeName(in: project.root, layout: layout)
        } catch {
            creatingWorkspace = nil
            notice = .failure(title: "Workspace not created", detail: Self.message(of: error))
            return
        }
        creatingWorkspace = PendingWorkspace(name: name, agent: request.agent)
        let options = WorkspaceOptions(
            name: name,
            base: request.base ?? main.branch ?? "HEAD",
            branch: Self.branch(for: request)
        )
        let preferences = app?.preferences(for: project.root) ?? ProjectPreferences(root: project.root)
        do {
            let created = try await services.worktrees.create(
                options,
                in: project.root,
                layout: layout,
                preferences: preferences,
                progress: { [weak self] copied in
                    Task { @MainActor in self?.noteCopyProgress(copied) }
                }
            )
            workspaceGeneration += 1
            adoptCreated(created.workspace)
            creatingWorkspace = nil
            creatingProgress = nil
            reportProblems(of: created)
            if case .needsApproval(let command, let hash) = created.setup {
                // An earlier question still open gives way: its agent starts without the setup.
                skipSetup()
                setupApproval = SetupApproval(
                    workspace: created.workspace.path,
                    command: command,
                    hash: hash,
                    agent: request.agent
                )
            } else {
                startAgent(in: created.workspace.path, agent: request.agent)
            }
            scheduleRefresh()
        } catch {
            creatingWorkspace = nil
            creatingProgress = nil
            workspaceError = Self.creationError(error, name: name, agent: request.agent, request: request)
        }
    }

    /// Creates a workspace with the defaults for `agent`.
    package func newWorkspace(agent: AgentKind) async {
        await newWorkspace(NewWorkspaceRequest(agent: agent))
    }

    /// The branch a request names, `nil` for the folder's own name.
    static func branch(for request: NewWorkspaceRequest) -> String? {
        guard let name = request.branchName, !name.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return BranchName.compose(type: request.branchType, name: name)
    }

    /// Opens the agent's tab in a workspace that was just made.
    func startAgent(in workspace: URL, agent: AgentKind) {
        let key = PathKey.normalized(workspace)
        guard let created = workspaces.first(where: { PathKey.normalized($0.path) == key }) else { return }
        addTab(in: created.path, kind: agent, start: agent == .claude ? .new(sessionID: UUID()) : nil)
    }

    private func noteCopyProgress(_ copied: CopyProgress) {
        // Updates hop to the main actor one by one and may arrive late or out of order.
        guard creatingWorkspace != nil, copied.files >= (creatingProgress?.files ?? 0) else { return }
        creatingProgress = copied
    }

    /// Tries again after a failed creation: a typed branch gets the suggested name, `ws-N` the next free one.
    package func retryWorkspaceWithSuggestedName() async {
        guard let error = workspaceError else { return }
        var request = error.request
        if request.branchName != nil { request.branchName = error.suggestedName }
        workspaceError = nil
        await newWorkspace(request)
    }

    /// Removes the error card of a workspace that was not created.
    package func dismissWorkspaceError() {
        workspaceError = nil
    }

    /// Closes the "needs a first commit" dialog without committing.
    package func cancelFirstCommit() {
        if case .firstCommit = dialog { dialog = nil }
    }

    /// Continues the pending New workspace after the first commit was made.
    package func firstCommitDone() async {
        guard case .firstCommit(_, let request) = dialog else { return }
        dialog = nil
        await refreshRepository()
        guard case .git(hasCommits: true) = repository else { return }
        await newWorkspace(request)
    }

    /// The name the next workspace gets when none is typed: the next free `ws-N`.
    package func suggestedWorkspaceName() async -> String {
        do {
            let layout = try await services.worktrees.layout(
                for: project.root,
                settings: app?.settings ?? Settings()
            )
            return try await services.worktrees.nextFreeName(in: project.root, layout: layout)
        } catch {
            Self.log.error("Next workspace name failed: \(String(describing: error), privacy: .private)")
            return "ws-\(workspaces.count + 1)"
        }
    }

    /// Untracked files worth copying into a new workspace that exist in the project: `.env`, `.venv/`.
    package func untrackedCopyCandidates() -> [String] {
        let names = [".env", ".env.local", ".envrc", ".venv"]
        return names.compactMap { name in
            switch services.files.kind(of: project.root.appending(path: name)) {
            case .file: name
            case .folder: name + "/"
            case nil: nil
            }
        }
    }

    /// The folder to show for a failed workspace: the workspaces folder, or the project when there is none.
    package func workspacesFolderToReveal() -> URL {
        let folder = project.root.appending(
            path: app?.settings.inRepositoryWorktreesFolder ?? Settings.oldDefaultWorktreesFolder,
            directoryHint: .isDirectory
        )
        return services.files.kind(of: folder) == .folder ? folder : project.root
    }

    /// Keeps the setup script for the next New workspace form of this project.
    package func rememberSetupCommand(_ command: String?) {
        setupCommand = command
        updatePreferences { $0.setupCommand = command }
    }

    /// Changes what is kept about the project, starting from the saved entry.
    ///
    /// The live workspace list may be incomplete (a failed refresh, another workspaces folder), so
    /// the entry is never rebuilt from it.
    func updatePreferences(_ change: (inout ProjectPreferences) -> Void) {
        guard let app else { return }
        var entry = app.preferences(for: project.root)
        change(&entry)
        app.remember(entry)
    }

    /// Why `name` cannot be used for a new workspace, `nil` when it can.
    package func nameProblem(_ name: String) -> WorkspaceNameProblem? {
        let prefix = app?.settings.branchPrefix ?? Settings.legacyBranchPrefix
        if let problem = WorkspaceName.problem(with: name, branchPrefix: prefix) { return problem }
        return isWorkspaceNameTaken(name.trimmingCharacters(in: .whitespaces)) ? .taken : nil
    }

    /// True when a workspace already uses `name` as its folder or its display name.
    package func isWorkspaceNameTaken(_ name: String) -> Bool {
        workspaces.contains { $0.folderName == name || $0.name == name }
    }

    /// A free name made from `name`, such as `ring-buffer-2`.
    package func freeName(basedOn name: String) -> String {
        var number = 2
        while isWorkspaceNameTaken("\(name)-\(number)") { number += 1 }
        return "\(name)-\(number)"
    }

    func reportProblems(of created: CreatedWorkspace) {
        var problems: [String] = []
        if !created.failedCopies.isEmpty {
            problems.append("Not copied: " + created.failedCopies.map(\.path).joined(separator: ", "))
        }
        switch created.setup {
        case .finished(let result) where !result.succeeded:
            problems.append("Setup script exited with code \(result.status)")
        case .couldNotStart(let reason):
            problems.append("Setup script did not start: \(reason)")
        default:
            break
        }
        guard !problems.isEmpty else { return }
        notice = .failure(
            title: "\(created.workspace.name) created with problems",
            detail: problems.joined(separator: " · ")
        )
    }

    /// Turns a creation failure into the card's text.
    static func creationError(
        _ error: any Error,
        name: String,
        agent: AgentKind,
        request: NewWorkspaceRequest
    ) -> WorkspaceCreationError {
        let gitMessage: String?
        let explanation: String
        switch error {
        case WorktreeError.nameTaken:
            gitMessage = nil
            explanation = "A workspace with this name exists. Nothing was created."
        case WorktreeError.branchTaken(let branch):
            gitMessage = nil
            explanation = "A branch named \(branch) exists. Nothing was created."
        case WorktreeError.invalidBranch(let branch):
            gitMessage = nil
            explanation = "\(branch) is not a usable branch name. Nothing was created."
        case WorktreeError.fileOperationFailed(_, let reason):
            gitMessage = reason
            explanation = "The folder could not be made. Nothing was created."
        default:
            let message = message(of: error)
            gitMessage = message
            explanation =
                message.contains("already checked out") || message.contains("already used by worktree")
                ? "The branch is in use by another folder. Nothing was created."
                : "Git refused to create it. Nothing was created."
        }
        return WorkspaceCreationError(
            name: name,
            explanation: explanation,
            gitMessage: gitMessage,
            suggestedName: nextName(after: request.branchName ?? name),
            agent: agent,
            request: request
        )
    }

    /// `ws-4` → `ws-5`; any other name gets `-2`.
    static func nextName(after name: String) -> String {
        if let dash = name.lastIndex(of: "-"), let number = Int(name[name.index(after: dash)...]) {
            return "\(name[..<dash])-\(number + 1)"
        }
        return "\(name)-2"
    }
}

extension ProjectStore {
    /// The tabs and panes to restore on the next launch.
    func layout() -> ProjectLayout {
        let copies = [main] + workspaces
        let workspaceLayouts: [WorkspaceLayout] = copies.compactMap { workspace in
            let workspaceTabs = orderedTabs.filter { $0.workspacePath == workspace.path && $0.content == .panes }
            let tabLayouts: [(UUID, TabLayout)] = workspaceTabs.compactMap { tab in
                guard let content = tab.tree?.layout({ tab.panes[$0]?.persistedState }) else { return nil }
                return (tab.id, TabLayout(title: tab.customTitle, content: content))
            }
            guard !tabLayouts.isEmpty else { return nil }
            return WorkspaceLayout(
                path: workspace.path,
                tabs: tabLayouts.map(\.1),
                selectedTab: tabLayouts.firstIndex { $0.0 == activeTabID }
            )
        }
        return ProjectLayout(
            root: project.root,
            workspaces: workspaceLayouts,
            selectedWorkspace: activeTab.map(\.workspacePath),
            mode: mode.rawValue,
            review: reviewPosition
        )
    }

    /// Opens the saved tabs again, agents resuming their sessions, and the saved mode; a project
    /// left without tabs gets a shell.
    ///
    /// Only terminal tabs were ever saved, so a Review tab of an older Drakkar never comes back:
    /// Review is a mode now, restored from `mode` and `review`.
    func restore(_ layout: ProjectLayout) {
        restoreTabs(layout)
        if tabs.isEmpty { newTab(.shell) }
        reviewPosition = layout.review
        // After the tabs: activating one switches to Workspaces.
        if let mode = layout.mode.flatMap(WorkMode.init(rawValue:)) { show(mode) }
    }

    private func restoreTabs(_ layout: ProjectLayout) {
        var activeCandidate: TabModel?
        for workspaceLayout in layout.workspaces {
            let path = workspace(at: workspaceLayout.path)?.path
            guard let path else { continue }
            for (index, tabLayout) in workspaceLayout.tabs.enumerated() {
                let tab = TabModel(workspacePath: path)
                var panes: [(PaneModel, PaneState)] = []
                tab.tree = PaneTree.restore(tabLayout.content) { state in
                    let pane = PaneModel(kind: state.kind, directory: state.directory)
                    tab.panes[pane.id] = pane
                    panes.append((pane, state))
                    return pane.id
                }
                tab.focusedPaneID = tab.tree?.firstLeaf
                tab.rename(tabLayout.title)
                tabs.append(tab)
                for (pane, state) in panes {
                    pane.isQuietAfterRestore = pane.kind == .claude
                    launch(pane, start: pane.kind == .claude ? state.sessionID.map { .resume(sessionID: $0) } : nil)
                }
                if workspaceLayout.path == layout.selectedWorkspace, index == workspaceLayout.selectedTab {
                    activeCandidate = tab
                }
            }
        }
        if let tab = activeCandidate ?? openTabs.first { activate(tab) }
    }
}
