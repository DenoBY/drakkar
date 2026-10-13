import DrakkarCore
import DrakkarServices
import Foundation

/// How a session is taken up again in a new tab.
package enum SessionReopen: Sendable, Hashable {
    /// `claude --resume`: the same conversation goes on.
    case continuing
    /// `claude --resume --fork-session`: a new conversation starts from it; the original stays.
    case fork
}

extension ProjectStore {
    /// The folders whose sessions the Sessions mode lists: the project root and every workspace.
    var sessionFolders: [URL] {
        [main.path] + workspaces.map(\.path)
    }

    /// Where a session ran, from its working directory.
    package func place(of session: SessionSummary) -> SessionPlace {
        let cwd = PathKey.normalized(session.cwd)
        for workspace in workspaces {
            let path = PathKey.normalized(workspace.path)
            if cwd == path || cwd.hasPrefix(path + "/") {
                return .workspace(name: workspace.name, path: workspace.path)
            }
        }
        let root = PathKey.normalized(project.root)
        let folder = app?.settings.worktreesFolder ?? WorktreeLayout().folder
        let workspacesRoot = PathKey.normalized(project.root.appending(path: folder, directoryHint: .isDirectory))
        if cwd.hasPrefix(workspacesRoot + "/") {
            let name = cwd.dropFirst(workspacesRoot.count + 1).split(separator: "/").first.map(String.init) ?? ""
            return .removedWorkspace(name: name)
        }
        if cwd == root || cwd.hasPrefix(root + "/") { return .main }
        return .elsewhere
    }

    /// Tells whether a session runs now: in one of the project's panes, or in a `claude` elsewhere.
    ///
    /// - Parameters:
    ///   - sessionID: The session.
    ///   - live: Running Claude Code processes from the registry.
    /// - Returns: The pane that runs it first, then the registry; `.ended` when neither does.
    package func liveness(of sessionID: String, live: [LiveSession]) -> SessionLiveness {
        for tab in tabs {
            for pane in tab.orderedPanes where pane.kind == .claude && pane.sessionID == sessionID {
                guard pane.exit == nil, pane.command != nil || pane.isStarting else { continue }
                return .inTab(tabID: tab.id, paneID: pane.id, status: pane.displayStatus)
            }
        }
        guard let process = live.first(where: { $0.sessionID == sessionID }) else { return .ended }
        let status: AgentStatus =
            switch process.status {
            case .busy: .working
            case .waiting: .needsYou
            case .idle, .other: .idle
            }
        return .elsewhere(status: status)
    }

    /// Shows the tab and pane that run a session (Go to tab).
    package func goToTab(of liveness: SessionLiveness) {
        guard case .inTab(let tabID, let paneID, _) = liveness, let tab = tab(id: tabID) else { return }
        if tab.panes[paneID] != nil { tab.focusedPaneID = paneID }
        activate(tab)
    }

    /// Continues or forks a session in a new claude tab, in the folder it ran in.
    ///
    /// A session of a workspace whose tab is open joins that tab as a split, since a workspace has
    /// one tab; any other gets a tab of its own.
    package func reopen(_ session: SessionSummary, as reopen: SessionReopen) {
        let start: ClaudeStart =
            switch reopen {
            case .continuing: .resume(sessionID: session.id)
            case .fork: .fork(sessionID: session.id, newSessionID: UUID())
            }
        switch place(of: session) {
        case .workspace(_, let path):
            guard let workspace = workspace(at: path) else { return }
            if let tab = tab(for: workspace) {
                let pane = PaneModel(kind: .claude, directory: workspace.path)
                tab.add(pane, beside: tab.focusedPane?.id, axis: .sideBySide)
                launch(pane, start: start)
                activate(tab)
            } else {
                addTab(in: workspace.path, kind: .claude, start: start)
            }
        case .main, .elsewhere:
            // Claude Code finds a session by the folder it ran in, so the pane starts there.
            let tab = TabModel(workspacePath: main.path)
            let directory = services.files.kind(of: session.cwd) == .folder ? session.cwd : main.path
            let pane = PaneModel(kind: .claude, directory: directory)
            tab.add(pane, beside: nil, axis: .sideBySide)
            tabs.append(tab)
            launch(pane, start: start)
            activate(tab)
        case .removedWorkspace:
            return
        }
    }
}
