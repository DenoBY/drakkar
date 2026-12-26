import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

extension ProjectStore: ProjectWatchDelegate {
    var appSettings: Settings { app?.settings ?? Settings() }
    /// The agent that starts where nothing names one, of those that run on the project's machine.
    package var mainAgent: AgentKind { appSettings.mainAgent(among: serverAgents) }

    /// The agents that can start on the server of the project's place; `nil` for a project of this Mac.
    var serverAgents: [AgentKind]? { app?.agents(onServerOf: model) }

    /// The agents a new tab or workspace on the project's machine may start, the main one first.
    package var agentChoices: [AgentKind] {
        guard let programs = app?.agentPrograms else { return [mainAgent] }
        return serverAgents.map { $0.leading(with: mainAgent) } ?? programs.choices
    }

    /// The agent words about `workspace` name: the one of its open tabs, else the one its tab would start.
    package func agent(of workspace: WorkspaceModel) -> AgentKind {
        tabs(for: workspace).lazy.compactMap { $0.agentPane?.kind }.first ?? tabState.agentToResume(in: workspace)
    }

    /// The agent that keeps `workspace` on its machine: one of its open tabs, or the one it ran last.
    package func agentStayingHere(in workspace: WorkspaceModel) -> AgentKind? {
        let open = tabs(for: workspace).flatMap(\.orderedPanes).map(\.kind)
        return (open + [workspace.ownAgent].compactMap(\.self)).first { $0.isAgent && !$0.isAble(to: .moves) }
    }

    var isMember: Bool { owner != nil }

    /// Checks whether the folder is a repository or holds repositories on its first level, then reads
    /// branches, worktrees and changes; the repositories it holds get a member store each.
    func refreshRepository() async {
        let root = project.root
        let added: [ProjectStore]
        do {
            let isGit = try await services.git.repositoryRoot(containing: root) != nil
            // A member's own nested repositories are not projects: only the first level of the root is.
            let nested = owner == nil ? await services.files.nestedRepositories(in: root) : []
            let hasCommits = isGit ? try await services.git.hasCommits(in: root) : nil
            // Re-check after await: a closed project makes no members.
            guard !isClosed else { return }
            repository = Self.repositoryState(of: project.root, hasCommits: hasCommits, nested: nested)
            added = adoptMembers(nested)
            if !isGit {
                watch.resetRepositoryRetry()
                // Where the folder's workspaces and their subagents' copies go: no repository gives it.
                if !nested.isEmpty {
                    let settings = app?.settings ?? Settings()
                    watch.worktreeLayout = try? await services.worktrees.groupLayout(
                        for: root,
                        isRepository: false,
                        settings: settings
                    )
                }
                await loadMembers(added)
                if added.isEmpty { await groups.syncGroupModels() }
                await watch.updateFolderWatches()
                return
            }
            // Agents put their own copies in a folder of the checkout; keep those out of git status.
            if let exclude = await settings.excludeFile() {
                // The repositories inside are projects of their own, not untracked folders of the root's;
                // their worktrees sit in the root's workspaces the same way.
                for folder in services.agents.copyFolders + nested.map(\.lastPathComponent) {
                    do {
                        try await services.workspaceSettings.edit(.folder(folder), excludeFile: exclude)
                    } catch {
                        // The folder then shows as untracked in Review, which loses nothing.
                        Self.log.error("Keeping a folder out of git failed", error: error, context: folder)
                    }
                }
            }
            // A project whose scripts sat in .drakkar/workspace/ before Drakkar kept them out of git, such as one set
            // up by an earlier version, gets the line now.
            await settings.keepDrakkarFolderOutOfGit()
        } catch {
            // Not a plain folder: git failed (an unaccepted Xcode license, a timeout). A repository
            // stays one, an unchecked folder offers no git init, and git is asked again.
            Self.log.error("Repository check failed", error: error)
            // Re-check after await: a project closed meanwhile asks git no more.
            guard !Task.isCancelled, app?.windowsApp.isOpen(self) == true else { return }
            watch.scheduleRepositoryRetry()
            return
        }
        watch.resetRepositoryRetry()
        await refreshGit()
        await loadMembers(added)
    }

    /// See ``ProjectGitState/refresh()``.
    package func refreshGit() async {
        await gitState.refresh()
    }

    func refreshGit(_ scope: GitRefreshScope) async {
        await gitState.refresh(scope)
    }

    func takeRootEvents(_ events: [FileEvent]) {
        // A plain folder, and a folder of several that is no repository itself, have nothing more to read.
        guard let own = groups.routeToMembers(events), repository.isGit || repository == .unknown else { return }
        takeEvents(own)
    }

    func routeToGroupMembers(_ events: [FileEvent]) -> [FileEvent]? {
        groups.routeToGroupMembers(events)
    }

    /// Refreshes what a batch of events under the project folder can change; an empty batch stands for
    /// events that were dropped.
    func takeEvents(_ events: [FileEvent]) {
        app?.machinesApp.sharedFiles.filesChanged(in: self, events)
        if events.isEmpty || events.contains(where: { settings.mayHold($0.path) }) {
            Task {
                await settings.reload()
                setups.promoteSharedDatabaseStrips()
            }
        }
        watch.scheduleRefresh(for: events)
    }
}
