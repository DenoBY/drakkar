#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import Foundation

/// A claude session keeps the checks its flow had when it started.
///
/// The check is changed, turned off, saved under another name and the project's flow switched, and the open tab still
/// runs the old one, while each new tab gets what the flow has then. A check whose script a rebuild took away would refuse every edit of the open tab.
enum FlowSessionsScenario {
    private static let slug = "guarded"

    static let scenario = Scenario(
        block: .settings,
        covers: ScenarioPaths(
            "Sources/DrakkarModel/Flows/",
            "Sources/DrakkarModel/Claude/Flows/",
            "Sources/DrakkarHost/Flows/",
            "Sources/DrakkarHost/Claude/Flows/",
            "Sources/DrakkarServices/Claude/Flows/ClaudeFlowPlugins.swift",
            "Sources/DrakkarState/Flows/FlowsStore.swift",
            "Sources/DrakkarState/Flows/FlowsStore+Hosts.swift",
            "Sources/DrakkarState/Agents/AgentRuns+Start.swift",
        ),
        summary: "An open claude tab keeps the check its flow had when it started, while the check is changed, turned "
            + "off and renamed and the project gets another flow; each new tab runs what the flow has then"
    ) { s in
        let repo = try await s.prepare("Make the repository backend on main") {
            try await s.disk.makeGitRepository("backend")
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let flows = s.app.store.flows
        try await s.prepare("The project has the flow Guarded, whose check refuses edits by the first rule") {
            _ = try await flows.createFlow(named: "Guarded")
            try await flows.saveLine(check("before-edits", "first rule"), in: slug, approvedByUser: true)
            flows.setFlow(slug, forProject: project.project.root)
        }
        let run = Run(s: s, window: window, project: project)
        try await run.newTab()
        let open = try await run.edit(expecting: "first rule", refusals: 1)

        try await s.prepare("The check is changed to the second rule") {
            try await flows.saveLine(check("before-edits", "second rule"), in: slug, approvedByUser: true)
        }
        try await run.compare(open, refusals: 2, newTab: "second rule")

        try await s.prepare("The check is turned off") {
            var off = check("before-edits", "second rule")
            off.enabled = false
            try await flows.saveLine(off, in: slug, approvedByUser: true)
        }
        try await run.compare(open, refusals: 3, newTab: nil)

        try await s.prepare("The check is another file, renamed") {
            _ = try await flows.deleteLine("before-edits", in: slug)
            try await flows.saveLine(check("renamed", "third rule"), in: slug, approvedByUser: true)
        }
        try await run.compare(open, refusals: 4, newTab: "third rule")

        try await s.prepare("The project goes back to the default flow") {
            flows.setFlow(nil, forProject: project.project.root)
        }
        try await run.compare(open, refusals: 5, newTab: nil)
        await s.shot("open-session", of: window)
    }

    private static func check(_ id: String, _ rule: String) -> FlowLine {
        FlowLine(
            id: id,
            title: "Before edits",
            about: "Refuses every edit",
            kind: .toolCheck(
                FlowToolCheck(timing: .before, tools: "Edit, Write", action: .command("echo \(rule); exit 1"))
            )
        )
    }

    @MainActor
    private struct Run {
        let s: ScenarioContext
        let window: NSWindow
        let project: ProjectStore

        func newTab() async throws {
            let before = project.activeTab?.id
            try await s.step("Choose File › New Claude Tab", within: .seconds(30)) {
                try s.user.choose("File", "New Claude Tab", in: window)
            } expect: {
                try s.check(project.activeTab?.id != before, "a new tab", got: "the tab before")
                _ = try s.runningClaude(in: project)
            }
        }

        /// The active tab's claude edits a file: the check of its session refuses it by `rule`, or none does for `nil`.
        @discardableResult
        func edit(expecting rule: String?, refusals: Int = 1) async throws -> PaneModel {
            let pane = try s.runningClaude(in: project)
            let file = project.project.root.appending(path: "notes.txt").path(percentEncoded: false)
            try await s.step("claude edits notes.txt; expected: \(rule ?? "allowed")", within: .seconds(30)) {
                s.user.type("edit Edit \(file)\n", in: window)
            } expect: {
                let screen = try s.ui.screen(of: pane)
                if let rule {
                    let count = screen.components(separatedBy: FakeClaude.checkRefused).count - 1
                    try ScenarioCheckFailure.requireEqual(count, refusals, "the refusals on the screen")
                    try ScenarioCheckFailure.requireEqual(
                        screen.components(separatedBy: rule).count - 1,
                        refusals,
                        "the refusals by the \(rule)"
                    )
                } else {
                    try s.check(screen.contains(FakeClaude.editAllowed), "the edit allowed", got: s.tail(screen))
                }
            }
            return pane
        }

        /// The tab `open` still refuses by the first rule; a tab opened now follows `newTab`.
        func compare(_ open: PaneModel, refusals: Int, newTab rule: String?) async throws {
            try await edit(expecting: "first rule", refusals: refusals)
            try await newTab()
            try await edit(expecting: rule)
            try await s.step("Press ⇧⌘[ (Previous Tab)") {
                try s.user.press("{", .command, in: window)
            } expect: {
                try s.check(project.activeTab?.agentPane === open, "the first tab", got: "another tab")
            }
        }
    }
}
#endif
