import AppKit
import DrakkarModel
import DrakkarState
import Foundation

/// Ask the agent to set up and Ask the agent to fix: a new agent tab in the main checkout that starts with the
/// request sent.
@MainActor
enum SetupAssistant {
    /// The request the agent starts with, ending with the settings the project has now.
    ///
    /// - Parameters:
    ///   - current: The project's workspace settings as Workspace settings show them.
    ///   - agents: The agents whose files the rules name.
    /// - Returns: The request.
    static func prompt(current: WorkspaceSettingsSnapshot, agents: AgentRegistry) -> String {
        WorkspaceSetupGuide.request(agents: agents) + "\n\nCurrent settings: " + settingsJSON(current)
    }

    /// The request about `project`: one project of a folder of several repositories, every project of the
    /// folder for a folder that is no repository itself, else the project alone.
    static func prompt(for project: ProjectStore) -> String {
        let agents = project.agents
        if let root = project.owner {
            return prompt(
                project: project.project.name,
                folder: root.project.name,
                places: places(in: root),
                agents: agents
            ) + "\n\nCurrent settings: " + settingsJSON(project.settings.snapshot())
        }
        if project.isPlainRoot {
            let settings = project.rootRepositories.map { ($0.project.name, $0.store.settings.snapshot()) }
            return prompt(
                allProjectsOf: project.project.name,
                places: places(in: project),
                settings: settings,
                agents: agents
            )
        }
        return prompt(current: project.settings.snapshot(), agents: agents)
    }

    /// The request about `project` of `folder`, with each project's place in it; its settings follow.
    ///
    /// - Parameters:
    ///   - project: The project's name.
    ///   - folder: The folder's name.
    ///   - places: The folder's projects in its order, which numbers their ports.
    ///   - agents: The agents whose files the rules name.
    /// - Returns: The request.
    static func prompt(project: String, folder: String, places: [String], agents: AgentRegistry) -> String {
        WorkspaceSetupGuide.request(project: project, folder: folder, agents: agents)
            + "\n\nProjects of \(folder) by place:\n"
            + places.enumerated().map { "\($0.offset) \($0.element)" }.joined(separator: "\n")
    }

    /// The request about every project of `folder`, each with its place and the settings it has now.
    ///
    /// - Parameters:
    ///   - folder: The folder's name.
    ///   - places: The folder's projects in its order, which numbers their ports.
    ///   - settings: The settings of each project read so far, by name.
    ///   - agents: The agents whose files the rules name.
    /// - Returns: The request.
    static func prompt(
        allProjectsOf folder: String,
        places: [String],
        settings: [(name: String, current: WorkspaceSettingsSnapshot)],
        agents: AgentRegistry
    ) -> String {
        let current = Dictionary(settings.map { ($0.name, $0.current) }) { first, _ in first }
        let lines = places.enumerated().map { place, name in
            "\(place) \(name): " + (current[name].map(settingsJSON) ?? "not read yet")
        }
        return WorkspaceSetupGuide.request(allProjectsOf: folder, agents: agents)
            + "\n\nProjects of \(folder) by place, with their current settings:\n" + lines.joined(separator: "\n")
    }

    /// The request of Ask the agent to fix: what failed and where, then each failed project's output and the
    /// settings it has now.
    static func prompt(fixing fix: SetupFix) -> String {
        let request = WorkspaceSetupGuide.fixRequest(
            workspace: fix.workspace,
            projects: fix.projects.map { ($0.name, $0.code) },
            folderOfSeveral: fix.folderOfSeveral
        )
        let parts = fix.projects.map { project in
            let output = project.output.isEmpty ? "(it printed nothing)" : project.output
            let settings = project.settings.map(settingsJSON) ?? "not read yet"
            return "Output of \(project.name)'s setup:\n\(output)\n\nCurrent settings of \(project.name): \(settings)"
        }
        return ([request] + parts).joined(separator: "\n\n")
    }

    /// The folder's projects in its order, the root first when it is one: a project's ten ports follow the
    /// others' by this place.
    private static func places(in root: ProjectStore) -> [String] {
        root.repository.projects.map(\.name)
    }

    /// `{"copy":[".env*",{"mode":"sync","path":"notes"}],"full_setup":null,"setup":null,"teardown":null}`:
    /// the arguments the tool takes, as they are now.
    private static func settingsJSON(_ current: WorkspaceSettingsSnapshot) -> String {
        let synced: [Any] = current.sync.map { ["path": $0, "mode": CopyMode.sync.rawValue] }
        let settings: [String: Any] = [
            "setup": current.setup ?? NSNull(),
            "full_setup": current.fullSetup ?? NSNull(),
            "teardown": current.teardown ?? NSNull(),
            "copy": current.copy + synced,
        ]
        let data = try? JSONSerialization.data(
            withJSONObject: settings,
            options: [.sortedKeys, .withoutEscapingSlashes]
        )
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    /// Opens the tab about `project`; it takes focus like any new tab.
    ///
    /// Every Ask the agent to set up comes here: from Workspace settings, New workspace and the notices. A
    /// repository of a folder of several has no window, so its tab opens in the folder's main checkout and
    /// the request names it.
    static func ask(in project: ProjectStore) {
        let window = project.owner ?? project
        window.tabState.startSetupAssistant(prompt: prompt(for: project))
    }

    /// Ask the agent to fix on the Setup failed strip of the workspace at `path`: a new tab in the main checkout
    /// of `project`, the folder's for a workspace of several repositories, so the workspace's own pane stays
    /// its agent's.
    static func askToFix(in project: ProjectStore, workspace path: URL) {
        guard let fix = project.setups.setupFix(at: path) else { return }
        project.tabState.startSetupAssistant(prompt: prompt(fixing: fix))
    }
}
