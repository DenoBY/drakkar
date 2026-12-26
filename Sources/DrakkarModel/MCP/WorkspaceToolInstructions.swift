#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Where the agent of a project's pane runs, as Drakkar's MCP server tells it when the agent's MCP client starts.
///
/// The Mac's window fills it from its models, the engine of a server from what it keeps; both say it in these words.
package struct WorkspaceToolInstructions: Sendable, Hashable {
    /// A workspace as the instructions name it.
    package struct Place: Sendable, Hashable {
        /// Its name in Drakkar's tools; `main` for the main checkout.
        package var name: String
        package var isMain: Bool
        package var branch: String?

        package init(name: String, isMain: Bool, branch: String?) {
            self.name = name
            self.isMain = isMain
            self.branch = branch
        }

        /// `workspace login-form`, or `the main checkout (main)`.
        var described: String {
            isMain ? "the main checkout (\(name))" : "workspace \(name)"
        }
    }

    /// A project of a folder of several repositories at a folder: its worktree in a workspace, else its main checkout.
    package struct Project: Sendable, Hashable {
        package var name: String
        package var path: URL

        package init(name: String, path: URL) {
            self.name = name
            self.path = path
        }
    }

    /// The projects of a workspace of several repositories.
    package struct Group: Sendable, Hashable {
        /// Those it holds, each at its worktree.
        package var own: [Project]
        /// Those it lacks, each at its main checkout, which its agent reads in place.
        package var readOnly: [Project]

        package init(own: [Project], readOnly: [Project]) {
            self.own = own
            self.readOnly = readOnly
        }
    }

    /// The project's full setup, which a workspace may be brought to.
    package struct FullSetup: Sendable, Hashable {
        /// Its commands on one line.
        package var summary: String
        /// When it last ran in the workspace and how that went; `nil` when it has not.
        package var lastRun: WorkspaceCommandRun?

        package init(summary: String, lastRun: WorkspaceCommandRun?) {
            self.summary = summary
            self.lastRun = lastRun
        }
    }

    /// The project's name.
    package var project: String
    /// The caller's workspace.
    package var workspace: Place
    /// The workspace's folder.
    package var folder: URL
    /// Its projects, in a workspace of several repositories; `nil` otherwise.
    package var group: Group?
    /// Where it merges; `nil` in the main checkout.
    package var parent: Place?
    /// The synced files Drakkar carries back on a merge, as examples: `.claude/ and CLAUDE.md`.
    package var presetExamples: String
    package var ports: PortBlock?
    /// The projects whose last setup in the workspace failed: the project itself in a workspace of one.
    package var failedSetups: [String] = []
    /// The project's full setup the user allowed; `nil` in the main checkout or without one.
    package var fullSetup: FullSetup?
    package var reportsToCreator = false
    /// The projects of a folder of several repositories, each at its main checkout, told in its main checkout; `nil`
    /// elsewhere.
    package var mainProjects: [Project]?
    /// True when the agent has the automation tools; without, the line on their guide is left out.
    package var hasAutomationTools = true
    /// The connections bound to the project, which the agent calls; none leaves their lines out.
    package var connections: [ConnectionCatalog.Entry] = []

    package init(
        project: String,
        workspace: Place,
        folder: URL,
        group: Group? = nil,
        parent: Place? = nil,
        presetExamples: String,
        ports: PortBlock? = nil,
        failedSetups: [String] = [],
        fullSetup: FullSetup? = nil,
        mainProjects: [Project]? = nil
    ) {
        self.project = project
        self.workspace = workspace
        self.folder = folder
        self.group = group
        self.parent = parent
        self.presetExamples = presetExamples
        self.ports = ports
        self.failedSetups = failedSetups
        self.fullSetup = fullSetup
        self.mainProjects = mainProjects
    }

    /// The line that sends an agent to the guide before it changes workspace settings.
    package static let guideLine =
        "Before saving or changing workspace settings, read \(WorkspaceSettingsMCPTools.workspaceSetupGuide)."

    /// The line that sends an agent to the guide before it saves an automation; Scratch's instructions have it too.
    package static let automationGuideLine = "Before saving an automation, read \(AutomationMCPTools.automationGuide)."

    /// The line that tells an agent the setup of `project` failed in its workspace.
    package static func failedSetupLine(of project: String) -> String {
        "Setup of \(project) failed — it can't be run in this workspace."
    }

    /// The instructions, a line each.
    package var text: String {
        let path = WorkspaceEnvironment.path(of: folder)
        var lines: [String] = []
        var place = "You are running inside Drakkar, in \(workspace.described) of project \(project)"
        if let branch = workspace.branch { place += " on branch \(branch)" }
        lines.append(place + " (folder \(path)).")
        if !workspace.isMain {
            if let group {
                lines += Self.groupLines(group)
            } else {
                lines.append(
                    "Edit only files in \(path); the main checkout and other workspaces are read-only from here."
                )
            }
            let parent = parent ?? Place(name: "main", isMain: true, branch: nil)
            let parentBranch = parent.branch.map { " on branch \($0)" } ?? ""
            lines.append("Its parent is \(parent.described)\(parentBranch); merges go there.")
            lines.append(
                "Drakkar carries the synced files (such as \(presetExamples)) back into the parent when the "
                    + "workspace is merged: do not copy them over by hand or ask the user to."
            )
            if reportsToCreator { lines.append(Self.reportLine) }
        }
        if let ports {
            lines.append("Its ports are \(ports.label): PORT=\(ports.base), DRAKKAR_PORT_BASE and DRAKKAR_PORT_COUNT.")
        }
        lines += failedSetups.map(Self.failedSetupLine(of:))
        if let fullSetup, !workspace.isMain {
            lines.append(
                "This workspace is set up light; the project's full setup (\(fullSetup.summary)) brings it to the "
                    + "full stand — run it with run_workspace_setup full: true only when the user asks."
            )
            if let run = fullSetup.lastRun {
                let started = run.started.formatted(Date.ISO8601FormatStyle(timeZone: .current))
                lines.append("The full setup last ran here at \(started): \(run.summary).")
            }
        }
        // A workspace's projects are told with where it edits.
        if workspace.isMain, let mainProjects {
            lines.append(Self.projectsLine(mainProjects, readOnly: []))
        }
        lines.append(Self.guideLine)
        if hasAutomationTools { lines.append(Self.automationGuideLine) }
        lines += ConnectionCatalog.lines(of: connections, of: .project)
        lines.append(Self.workspacesLine)
        return lines.joined(separator: "\n")
    }

    /// The line that keeps an agent from reporting twice: its message tool tells it to answer a message with a message.
    package static let reportLine =
        "Another agent created this workspace; workspace_info names it (creator). You may message each other while you "
        + "work, with your own tool for messaging sessions when creator has a session, else with "
        + "\(DrakkarMCPTools.messageWorkspace). \(WorkspaceMessage.noAllow) When you end your turn, Drakkar brings it your final message by itself: do not send the same "
        + "with a message tool."

    /// The line on the workspaces the agent creates; the reports that wake it say themselves what follows them.
    package static let workspacesLine =
        "Create workspaces only when the user asks to split work or hand it off. Then end your turn: Drakkar wakes you "
        + "with each workspace agent's final message, and again if the user continues one later."

    /// The lines on a workspace of several repositories: its projects at their worktrees, the others at their main
    /// checkouts, and where its agent edits.
    static func groupLines(_ group: Group) -> [String] {
        let folders = group.own.map { WorkspaceEnvironment.path(of: $0.path) }
        let others =
            ["the main checkout"] + (group.readOnly.isEmpty ? [] : ["the projects left out"]) + ["other workspaces"]
        return [
            projectsLine(group.own, readOnly: group.readOnly, inWorkspace: true),
            "Edit only files in \(folders.joined(separator: ", ")); \(WorkspaceTaskArguments.list(others)) are "
                + "read-only from here.",
        ]
    }

    /// The line on the projects of a folder of several repositories.
    ///
    /// - Parameters:
    ///   - projects: The projects the agent may change, each at its folder: in the main checkout all of them, in a
    ///     workspace those it holds.
    ///   - readOnly: The projects a workspace lacks, each at its main checkout.
    ///   - inWorkspace: True in a workspace, false in the main checkout.
    /// - Returns: One line naming each project and its folder, the read-only ones apart.
    static func projectsLine(_ projects: [Project], readOnly: [Project], inWorkspace: Bool = false) -> String {
        func listed(_ projects: [Project]) -> String {
            WorkspaceTaskArguments.list(projects.map { "\($0.name) in \(WorkspaceEnvironment.path(of: $0.path))" })
        }
        guard inWorkspace else {
            return "This project is a folder of several git repositories, a project each: \(listed(projects))."
        }
        let holds = "This workspace holds projects \(listed(projects)), of a folder of several git repositories"
        guard !readOnly.isEmpty else { return holds + "." }
        return holds + "; the other projects are read-only here, and you read them in place: \(listed(readOnly))."
    }
}
