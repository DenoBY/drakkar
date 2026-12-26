#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

enum CodexFlowScenario {
    private static let slug = "guarded"
    private static let bell = "codex/hooks/ring-on-a-question"

    static let scenario = Scenario(
        block: .settings,
        covers: ScenarioPaths(
            "Sources/DrakkarModel/Codex/Flows/",
            "Sources/DrakkarModel/Flows/",
            "Sources/DrakkarHost/Codex/AgentFiles/",
            "Sources/DrakkarHost/Codex/Server/",
            "Sources/DrakkarState/Flows/",
            "Sources/DrakkarUI/Settings/SettingsFlowsPage.swift",
            "Sources/DrakkarUI/Settings/SettingsFlowTree.swift",
            "Sources/DrakkarUI/Settings/SettingsFlowLine.swift",
            "Scripts/fake-codex.py",
        ),
        summary: "A check of the flow's Codex part refuses an edit in a Codex tab, one that waits for Allow never "
            + "reaches Codex; allowed, it is an event Codex does not know: a new tab opens without the flow's checks "
            + "and the strip and Settings › Flows give Codex's words; once it is changed, the next tab has the checks",
        otherAgents: [.codex]
    ) { s in
        let repo = try await s.prepare("Make the repository backend on main") {
            try await s.disk.makeGitRepository("backend")
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let flows = s.app.store.flows
        try await s.prepare("The project's flow refuses edits of Codex; another hook of it waits for Allow") {
            _ = try await flows.createFlow(named: "Guarded")
            for line in [gate, role, longRule] { try await flows.saveLine(line, in: slug, approvedByUser: true) }
            try await flows.saveLine(
                ring(at: "Notification"),
                in: slug,
                approvedByUser: false,
                changedBy: .agent(.codex)
            )
            await flows.setDefaultFlow(slug)
        }
        let first = try await newTab(window: window, project: project, s: s)
        try await edit("a.txt", answer: "Edit refused: gate says no", in: first, window: window, s: s)
        try await s.step("Look at the strip under the tab") {
        } expect: {
            try s.check(first.launch.caution == nil, "no strip", got: "\(String(describing: first.launch.caution))")
        }

        let settings = try await openFlows(s: s, over: window)
        try await s.step("Look at the hook that waits") {
        } expect: {
            for text in ["Codex, CODEX, codex/", "waits for Allow"] {
                try s.check(s.ui.showsText(text, in: settings), text, got: s.ui.accessibilityDump(of: settings))
            }
        }
        _ = try s.ui.accessibleButton("All agents", in: settings)
        await s.shot("codex-flow-allow", of: settings)
        try await s.prepare("The user allows the hook as it is") {
            try await flows.saveLine(ring(at: "Notification"), in: slug, approvedByUser: true)
        }

        window.makeKeyAndOrderFront(nil)
        let second = try await newTab(window: window, project: project, s: s)
        try await s.step("Look at the strip under the tab") {
        } expect: {
            guard case .hooksLeftOut(names: ["ring-on-a-question"], let answer)? = second.launch.caution else {
                throw ScenarioCheckFailure(
                    expected: "the strip with Codex's words",
                    actual: "\(String(describing: second.launch.caution))"
                )
            }
            try s.check(answer.contains("`hooks.Notification`"), "the event Codex does not know", got: answer)
            _ = try s.ui.label("A check of the flow is off here", in: window)
            _ = try s.ui.label("Codex refused ring-on-a-question: \(answer)", in: window)
        }
        await s.shot("codex-flow-strip", of: window)
        try await edit("b.txt", answer: "Edit refused: gate says no", in: second, window: window, s: s)
        try await s.step("Look at the hook on the page") {
            settings.makeKeyAndOrderFront(nil)
        } expect: {
            try s.check(
                s.ui.showsText("Codex refused it", in: settings),
                "the hook refused in the list",
                got: s.ui.accessibilityDump(of: settings)
            )
            try s.check(
                flows.refusal(of: bell, in: slug)?.contains("`hooks.Notification`") == true,
                "Codex's words",
                got: flows.refusal(of: bell, in: slug) ?? "none"
            )
        }
        await s.shot("codex-flow-refused", of: settings)

        try await s.prepare("The hook gets an event Codex knows") {
            try await flows.saveLine(ring(at: "Stop"), in: slug, approvedByUser: true)
        }
        try await s.step("Look at the hook on the page") {
        } expect: {
            try s.check(!s.ui.showsText("Codex refused it", in: settings), "no refusal", got: "still refused")
        }
        window.makeKeyAndOrderFront(nil)
        let third = try await newTab(window: window, project: project, s: s)
        try await edit("c.txt", answer: "Edit refused: gate says no", in: third, window: window, s: s)
    }

    // MARK: - The flow

    private static var gate: FlowLine {
        hook(
            "gate",
            "Gate",
            about: "Refuses every edit",
            at: "PreToolUse",
            command: #""$DRAKKAR_FLOW/hooks/gate/check.sh""#,
            files: [
                FlowLineFile(
                    path: "check.sh",
                    data: Data("#!/bin/sh\necho gate says no >&2\nexit 2\n".utf8),
                    executable: true
                )
            ]
        )
    }

    private static var role: FlowLine {
        FlowLine(
            FlowPlace(agent: .codex, kind: .subagent, name: "reviewer"),
            title: "Reviewer",
            about: "Reads a diff before a merge",
            text:
                "name = \"reviewer\"\ndescription = \"Reviews a diff\"\ndeveloper_instructions = \"Look for races.\"\n"
        )
    }

    private static var longRule: FlowLine {
        FlowLine(
            FlowPlace(kind: .rule, name: "house-style"),
            title: "House style",
            text: String(repeating: "Prefer a clear name to a comment.\n", count: 340)
        )
    }

    private static func ring(at event: String) -> FlowLine {
        hook(
            "ring-on-a-question",
            "Ring on a question",
            about: "A sound when the agent asks",
            at: event,
            command: "true"
        )
    }

    private static func hook(
        _ name: String,
        _ title: String,
        about: String,
        at event: String,
        command: String,
        files: [FlowLineFile] = []
    ) -> FlowLine {
        var line = FlowsHarnessFixture.hook(name, title, about: about, at: event, command: command, files: files)
        line.place.agent = .codex
        return line
    }

    // MARK: - Parts

    private static func newTab(window: NSWindow, project: ProjectStore, s: ScenarioContext) async throws -> PaneModel {
        try await CodexTabScenario.open(.codex, banner: "Fake codex", in: project, window: window, s: s)
    }

    private static func edit(
        _ file: String,
        answer: String,
        in pane: PaneModel,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await s.step("Have Codex edit \(file)") {
            s.user.type("patch \(file)\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains(answer), "“\(answer)” in the pane", got: s.tail(screen))
        }
    }

    private static func openFlows(s: ScenarioContext, over window: NSWindow) async throws -> NSWindow {
        s.ui.exposeSwiftUIAccessibility()
        var opened: NSWindow?
        try await s.step("Press ⌘, (Settings…)") {
            try s.user.press(",", .command, in: window)
        } expect: {
            opened = try s.ui.settingsWindow()
        }
        let settings = try s.found(opened, "the Settings window")
        try await s.step("Click Flows in the list") {
            try s.user.press(try s.ui.accessibleButton("Flows", in: settings))
        } expect: {
            try s.ui.requireSettingsPage("Flows", in: settings)
        }
        try await s.step("Click Ring on a question") {
            try s.user.press(try s.ui.accessibleButton("Ring on a question", in: settings))
        } expect: {
            try s.check(s.ui.showsText("Allow", in: settings), "Allow", got: s.ui.accessibilityDump(of: settings))
        }
        return settings
    }
}
#endif
