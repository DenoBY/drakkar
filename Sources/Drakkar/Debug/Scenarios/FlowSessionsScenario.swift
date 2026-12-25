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
        let open = try await run.edit("notes-1.txt", refusedBy: "first rule")

        try await s.prepare("The check is changed to the second rule") {
            let shown = try s.found(flows.flow(slug)?.lines.first, "the check")
            let script = try s.found(check("before-edits", "second rule").files.first, "its script")
            try await flows.saveFile(script.path, data: script.data, of: shown, in: slug)
        }
        try await run.compare(open, file: "notes-2.txt", newTab: "second rule")

        try await s.prepare("The check is turned off") {
            var off = check("before-edits", "second rule")
            off.enabled = false
            try await flows.saveLine(off, in: slug, approvedByUser: true)
        }
        try await run.compare(open, file: "notes-3.txt", newTab: nil)

        try await s.prepare("The check is another file, renamed") {
            _ = try await flows.deleteLine(check("before-edits", "").id, in: slug)
            try await flows.saveLine(check("renamed", "third rule"), in: slug, approvedByUser: true)
        }
        try await run.compare(open, file: "notes-4.txt", newTab: "third rule")

        try await s.prepare("The project goes back to the default flow") {
            flows.setFlow(nil, forProject: project.project.root)
        }
        try await run.compare(open, file: "notes-5.txt", newTab: nil)
        await s.shot("open-session", of: window)
    }

    private static func check(_ name: String, _ rule: String) -> FlowLine {
        FlowsHarnessFixture.hook(
            name,
            "Before edits",
            about: "Refuses every edit",
            at: "PreToolUse",
            matcher: "Edit|Write",
            command: #"sh "${CLAUDE_PLUGIN_ROOT}/hooks/\#(name)/check.sh""#,
            files: [FlowLineFile(path: "check.sh", data: Data("#!/bin/sh\necho \(rule) >&2\nexit 2\n".utf8))]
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

        @discardableResult
        func edit(_ file: String, refusedBy rule: String?) async throws -> PaneModel {
            let pane = try s.runningClaude(in: project)
            let path = project.project.root.appending(path: file).path(percentEncoded: false)
            try await s.step("claude edits \(file); expected: \(rule ?? "allowed")", within: .seconds(30)) {
                s.user.type("edit Edit \(path)\n", in: window)
            } expect: {
                let unwrapped = try s.ui.screen(of: pane).replacingOccurrences(of: "\n", with: "")
                let asked = try s.found(unwrapped.range(of: file, options: .backwards), "\(file) on the screen")
                let answer = String(unwrapped[asked.upperBound...])
                let expected = rule == nil ? FakeClaude.editAllowed : FakeClaude.checkRefused
                try s.check(answer.contains(expected), "“\(expected)”", got: s.tail(answer))
                if let rule { try s.check(answer.contains(rule), "the \(rule)", got: s.tail(answer)) }
            }
            return pane
        }

        /// The tab `open` still refuses by the first rule; a tab opened now follows `newTab`.
        func compare(_ open: PaneModel, file: String, newTab rule: String?) async throws {
            try await edit(file, refusedBy: "first rule")
            try await newTab()
            try await edit(file, refusedBy: rule)
            try await s.step("Press ⇧⌘[ (Previous Tab)") {
                try s.user.press("{", .command, in: window)
            } expect: {
                try s.check(project.activeTab?.agentPane === open, "the first tab", got: "another tab")
                try s.requireTyping(into: open, in: window)
            }
        }
    }
}
#endif
