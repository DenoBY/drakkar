import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// The claude of a folder of several repositories makes and keeps its workspaces with Drakkar's tools:
/// `create_workspaces` names the projects of each task, `workspace_info` in the new workspace tells its
/// projects and the read-only rest, `add_workspace_project` brings one more in, and `delete_workspace`
/// deletes it in every project.
///
/// The stand-in claude makes each call itself (`mcp <tool> <arguments>` in `Scripts/fake-claude.sh`) with
/// its pane's address, token and agent id, so the whole path runs: HookServer, the broker, the folder's store.
enum MultiRepoMCPScenario {
    static let name = "refunds"

    static let scenario = Scenario(
        block: .mcp,
        covers: ScenarioPaths(
            "Sources/DrakkarCore/MCP/DrakkarMCPTools.swift",
            "Sources/DrakkarCore/MCP/WorkspaceTaskArguments.swift",
            "Sources/DrakkarCore/MCP/AddWorkspaceProjectArguments.swift",
            "Sources/DrakkarState/Agents/AgentWorkspaceBroker.swift",
            "Sources/DrakkarState/Agents/AgentWorkspaceBroker+Create.swift",
            "Sources/DrakkarState/Agents/AgentWorkspaceBroker+Projects.swift",
            "Sources/DrakkarState/Agents/AgentWorkspaceBroker+Delete.swift",
            "Sources/DrakkarState/Agents/AgentWorkspaceBroker+List.swift",
            "Sources/DrakkarState/Project/ProjectStore+ChildWorkspaces.swift",
            "Sources/DrakkarState/Project/ProjectStore+GroupChildren.swift",
            "Sources/DrakkarState/Project/ProjectStore+Groups.swift",
            "Sources/DrakkarState/Review/ReviewStore+AgentGroupDelete.swift",
            "Sources/DrakkarState/Review/ReviewStore+GroupDelete.swift",
            "Sources/DrakkarState/App/TrashKeeper.swift",
            "Sources/DrakkarServices/Worktree/GroupWorktrees.swift",
            "Sources/DrakkarServices/Worktree/GitWorktreeManager+Groups.swift",
            "Sources/DrakkarServices/Worktree/GitWorktreeManager+Trash.swift",
            "Sources/Drakkar/Debug/Scenarios/MultiRepoScenario.swift",
            "Scripts/fake-claude.sh",
        ).adding(Scenarios.tabs),
        summary:
            "claude in a folder of api, web and infra: create_workspaces naming a project the folder lacks is "
            + "refused with the projects listed, with projects api and web makes \(name) of their worktrees; its "
            + "claude reads both and infra read-only in workspace_info, add_workspace_project infra adds it; "
            + "delete_workspace from the folder's claude waits for that agent, then deletes \(name) in every project"
    ) { s in
        let root = try await s.prepare("Make ivroshe without git, holding api, web and infra") {
            var made: [URL] = []
            for project in MultiRepoScenario.projects {
                made.append(try await s.disk.makeGitRepository("ivroshe/\(project)"))
            }
            return try s.found(made.first?.deletingLastPathComponent(), "the folder of the repositories")
        }
        var opened: NSWindow?
        try await s.step("Open ivroshe as Finder hands a folder over") {
            s.user.openFromFinder(root)
        } expect: {
            let project = try s.ui.project(at: root)
            try s.check(
                project.repository.isMultiRepo,
                "ivroshe read as several repositories",
                got: "\(project.repository)"
            )
            opened = try s.ui.projectWindow(of: root)
        }
        let window = try s.found(opened, "the window of ivroshe")
        let project = try s.ui.project(at: root)

        var mainClaude: PaneModel?
        try await s.step("Click New claude tab", within: .seconds(30)) {
            try s.user.press(try s.ui.button("New claude tab", in: window))
        } expect: {
            let pane = try s.runningClaude(in: project)
            try s.requireTyping(into: pane, in: window)
            mainClaude = pane
        }
        let main = try s.found(mainClaude, "the folder's claude")

        try await s.step(
            "claude asks create_workspaces for a task in mobile, which the folder lacks",
            within: .seconds(30)
        ) {
            let task = #"{"tasks":[{"task":"Refund orders","name":"\#(name)","type":"feature","projects":["mobile"]}]}"#
            s.user.type("mcp \(DrakkarMCPTools.createWorkspaces) \(task)\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: main).replacingOccurrences(of: "\n", with: "")
            try s.check(
                screen.contains("names mobile, which is no project here; the projects are"),
                "the refusal naming mobile and the projects",
                got: s.tail(screen)
            )
            try s.check(project.workspaces.isEmpty, "no workspace made", got: "\(project.workspaces.map(\.name))")
        }

        var made: WorkspaceModel?
        try await s.step("claude asks create_workspaces for \(name) in api and web", within: .seconds(40)) {
            let task =
                #"{"tasks":[{"task":"Refund orders","name":"\#(name)","type":"feature","projects":["api","web"]}]}"#
            s.user.type("mcp \(DrakkarMCPTools.createWorkspaces) \(task)\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: main).replacingOccurrences(of: "\n", with: "")
            try s.check(screen.contains(#""workspace":"\#(name)""#), "the answer naming \(name)", got: s.tail(screen))
            let workspace = try s.found(
                project.workspaces.first { $0.groupID != nil },
                "a workspace of several repositories",
                got: "\(project.workspaces.map(\.name))"
            )
            try s.check(!project.isPreparing(workspace), "\(name) made", got: "still being made")
            let group = try s.found(project.workspaceGroup(of: workspace), "its record")
            try ScenarioCheckFailure.requireEqual(
                group.members.map { $0.project.lastPathComponent }.sorted(),
                ["api", "web"],
                "its projects"
            )
            for member in group.members {
                let listed = try await s.disk.worktrees(of: member.project)
                try s.check(
                    listed.contains { MultiRepoScenario.same($0.path, member.worktree) && $0.branch == group.branch },
                    "\(member.project.lastPathComponent)'s worktree on \(group.branch)",
                    got: listed.map { $0.path.path(percentEncoded: false) }.joined(separator: ", ")
                )
            }
            try s.check(project.tab(for: workspace)?.agentPane != nil, "an agent of \(name)", got: "none")
            made = workspace
        }
        let workspace = try s.found(made, "the workspace \(name)")
        let agent = try s.found(project.tab(for: workspace)?.agentPane, "the agent of \(name)")

        try await s.step("Click the \(workspace.name) row") {
            try s.user.press(try s.ui.workspaceRow(workspace.name, in: window))
        } expect: {
            try s.check(project.activeTab?.agentPane === agent, "the tab of \(name) in front", got: "another")
            _ = try s.runningClaude(in: project)
            try s.requireTyping(into: agent, in: window)
        }

        try await s.step("The claude of \(name) asks workspace_info", within: .seconds(30)) {
            s.user.type("mcp \(DrakkarMCPTools.workspaceInfo) {}\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: agent).replacingOccurrences(of: "\n", with: "")
            for project in ["api", "web"] {
                try s.check(
                    screen.contains(#""project":"\#(project)""#),
                    "\(project) among its projects",
                    got: s.tail(screen)
                )
            }
            try s.check(screen.contains(#""read_only""#), "the read-only projects", got: s.tail(screen))
            let readOnly = screen.components(separatedBy: #""read_only""#).last ?? ""
            try s.check(readOnly.contains(#""project":"infra""#), "infra read-only", got: s.tail(screen))
        }

        try await s.step("The claude of \(name) asks add_workspace_project for infra", within: .seconds(40)) {
            s.user.type("mcp \(DrakkarMCPTools.addWorkspaceProject) {\"project\":\"infra\"}\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: agent).replacingOccurrences(of: "\n", with: "")
            try s.check(screen.contains("Added infra to \(name)"), "the answer", got: s.tail(screen))
            try s.check(screen.contains("You may edit it now."), "it may edit infra", got: s.tail(screen))
            let group = try s.found(project.workspaceGroup(of: workspace), "the record of \(name)")
            let member = try s.found(
                group.members.first { $0.project.lastPathComponent == "infra" },
                "infra in \(name)"
            )
            let listed = try await s.disk.worktrees(of: member.project)
            try s.check(
                listed.contains { MultiRepoScenario.same($0.path, member.worktree) && $0.branch == group.branch },
                "infra's worktree on \(group.branch)",
                got: listed.map { $0.path.path(percentEncoded: false) }.joined(separator: ", ")
            )
        }

        try await s.step("The claude of \(name) asks workspace_info again", within: .seconds(30)) {
            s.user.type("mcp \(DrakkarMCPTools.workspaceInfo) {}\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: agent).replacingOccurrences(of: "\n", with: "")
            let last = screen.components(separatedBy: #""projects""#).last ?? ""
            try s.check(last.contains(#""project":"infra""#), "infra among its projects", got: s.tail(screen))
            try s.check(last.contains(#""read_only":[]"#), "no read-only project left", got: s.tail(screen))
        }

        // MERGE: merge_workspace of \(name) from the folder's claude — each project's branch merged into its
        // own main, the answer project by project. Added once Merge of a workspace of several repositories is
        // in (task 6 of the multi-repo plan); until then merge_workspace refuses it.

        let group = try s.found(project.workspaceGroup(of: workspace), "the record of \(name)")
        let call = "mcp \(DrakkarMCPTools.deleteWorkspace) {\"workspace\":\"\(name)\"}\n"
        try await s.step("Click the YOUR FOLDER row") {
            try s.user.press(
                try s.found(
                    s.ui.views(in: window).compactMap { $0 as? WorkspaceRowView }.first {
                        $0.accessibilityIdentifier() == WorkspacesSidebar.mainRowIdentifier
                    },
                    "the YOUR FOLDER row"
                )
            )
        } expect: {
            try s.check(project.activeTab?.agentPane === main, "the folder's claude in front", got: "another tab")
            try s.requireTyping(into: main, in: window)
        }
        try await s.step("claude asks delete_workspace for \(name) while its agent starts", within: .seconds(30)) {
            s.user.type(call, in: window)
        } expect: {
            let screen = try s.ui.screen(of: main).replacingOccurrences(of: "\n", with: "")
            try s.check(screen.contains("Not deleted: "), "the refusal", got: s.tail(screen))
            try s.check(s.disk.exists(group.folder), "\(name) still there", got: "gone")
        }
        try await s.prepare("The agent of \(name) has done its task") {
            s.app.store.handle(HookEvent(name: .sessionStart, sessionID: name, agentID: agent.agentID))
            s.app.store.handle(HookEvent(name: .userPromptSubmit, sessionID: name, agentID: agent.agentID))
            s.app.store.handle(HookEvent(name: .stop, sessionID: name, agentID: agent.agentID))
        }
        try await s.step("claude asks delete_workspace for \(name) again", within: .seconds(40)) {
            s.user.type(call, in: window)
        } expect: {
            let screen = try s.ui.screen(of: main).replacingOccurrences(of: "\n", with: "")
            try s.check(
                screen.contains("Deleted \(name) with its branch in each of its projects"),
                "the answer project by project",
                got: s.tail(screen)
            )
            try s.check(!s.disk.exists(group.folder), "the folder of \(name) gone", got: "still there")
            for member in group.members {
                let listed = try await s.disk.worktrees(of: member.project)
                let live = listed.filter { MultiRepoScenario.same($0.path, member.worktree) && !$0.isPrunable }
                try s.check(
                    live.isEmpty,
                    "no worktree of \(name) left in \(member.project.lastPathComponent)",
                    got: live.map { $0.path.path(percentEncoded: false) }.joined(separator: ", ")
                )
            }
            try s.check(!project.workspaces.contains { $0 === workspace }, "no \(name) row", got: "still listed")
            try s.check(agent.retirement != nil, "its agent kept with its last screen", got: "a live pane")
        }
    }
}
