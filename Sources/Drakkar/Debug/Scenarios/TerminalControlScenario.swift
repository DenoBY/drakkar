#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import DrakkarTerminal
import Foundation

enum TerminalControlScenario {
    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/Drakkar/PaneTerminalSources.swift",
            "Sources/DrakkarHost/Terminal/",
            "Sources/DrakkarProtocol/Terminal/AgentTerminals.swift",
            "Sources/DrakkarState/Agents/TerminalCovers.swift",
            "Sources/DrakkarTerminal/TerminalRedraw.swift",
            "Sources/DrakkarTerminal/TerminalTap.swift",
            "Sources/DrakkarTerminal/TerminalView+Cover.swift",
            "Sources/DrakkarTerminal/TerminalView+Hold.swift",
            "Sources/DrakkarTerminal/TerminalView+Keyboard.swift",
            "Sources/DrakkarTerminal/TerminalView+Tap.swift",
            "Sources/DrakkarUI/Tabs/CoveredTerminals.swift",
            "Sources/DrakkarUI/Tabs/TerminalCoverView.swift",
            "Sources/Drakkar/Debug/Scenarios/ScenarioTerminalViewer.swift"
        ),
        summary:
            "A client away from the window opens the terminal of claude: its pane is covered and has their size, what they "
            + "type reaches claude; ⇧ alone and a tab's shortcut leave it covered. A key gives the size back at once, then "
            + "the cover goes, and the key never reaches claude; so does a click. A client that leaves uncovers it too"
    ) { s in
        let stage = try await stage(s)
        try await openedFromElsewhere(stage)
        try await takenBackByAKey(stage)
        try await takenBackByAClick(stage)
        try await givenBack(stage)
    }

    private struct Stage {
        let s: ScenarioContext
        let window: NSWindow
        let agent: PaneModel
        let terminal: TerminalView
        let grid: TerminalGridSize
        let viewer: ScenarioTerminalViewer

        static let narrow = TerminalGridSize(
            columns: Int(ScenarioTerminalViewer.size.cols),
            rows: Int(ScenarioTerminalViewer.size.rows)
        )

        func requireCover() throws {
            let shown = TerminalGrid(columns: grid.columns, rows: grid.rows)
            try ScenarioCheckFailure.requireEqual(agent.terminalGrid, shown, "the size the status bar tells")
            _ = try s.ui.label("Controlled from iPhone", in: window)
            _ = try s.ui.label("Click or press any key to take it back.", in: window)
            try s.requireTyping(into: agent, in: window)
        }

        func requireNoCover() throws {
            let covers = s.ui.labels("Controlled from iPhone", in: window)
            try s.check(covers.isEmpty, "the terminal in sight", got: s.ui.summary(of: window))
        }

        func requireGrid(_ grid: TerminalGridSize) throws {
            try ScenarioCheckFailure.requireEqual(terminal.gridSize, grid, "the size of the terminal")
        }

        func requireScreen(_ text: String) throws {
            let screen = try s.ui.screen(of: agent)
            try s.check(screen.contains(text), "“\(text)” in the pane", got: s.tail(screen))
        }

        func requireNotOnScreen(_ text: String) throws {
            let screen = try s.ui.screen(of: agent)
            try s.check(!screen.contains(text), "no “\(text)” in the pane", got: s.tail(screen))
        }

        func takeAgain() async throws {
            try await s.step("They take the terminal again") {
                try await viewer.takeControl()
            } expect: {
                try requireCover()
                try requireGrid(Self.narrow)
            }
        }
    }

    private static func stage(_ s: ScenarioContext) async throws -> Stage {
        let tabs = try await QuitBusyScenario.twoClaudeTabs(in: "shop", s: s)
        try await s.prepare("The user looks at the window") { AgentStatusScenario.look(at: tabs.project, s: s) }
        let agent = tabs.claudes[1]
        let viewer = try await s.prepare("Somebody away from the window connects") {
            try await ScenarioTerminalViewer(of: s.app.launched.thisMac.engine, agent: agent.agentID)
        }
        try await s.step("Wait until they see the agent's terminal") {
        } expect: {
            try s.check(viewer.state != nil, "the terminal told", got: "not yet")
            try s.requireTyping(into: agent, in: tabs.window)
        }
        let terminal = try s.ui.terminal(of: agent)
        let grid = try s.found(terminal.gridSize, "the size of the terminal")
        return Stage(s: s, window: tabs.window, agent: agent, terminal: terminal, grid: grid, viewer: viewer)
    }

    private static func openedFromElsewhere(_ stage: Stage) async throws {
        let s = stage.s
        try await s.step("They open the agent's terminal") {
            try await stage.viewer.open()
        } expect: {
            try stage.requireCover()
            try stage.requireGrid(Stage.narrow)
            try stage.viewer.requireControl(true)
            try s.check(stage.viewer.screen.contains(FakeClaude.banner), "claude's screen there", got: "none")
        }
        await s.shot("controlled", of: stage.window)
        try await s.step("They write “hello” there") {
            try stage.viewer.type("hello\r")
        } expect: {
            try stage.requireScreen("> hello")
            try stage.requireScreen(FakeClaude.reply)
            try s.check(stage.viewer.screen.contains(FakeClaude.reply), "claude's answer there", got: "none")
        }
        try await s.step("Press ⇧⌘[ and ⇧⌘] (Previous Tab, Next Tab)") {
            try s.user.press("{", .command, in: stage.window)
            try s.user.press("}", .command, in: stage.window)
        } expect: {
            try stage.requireCover()
            try stage.viewer.requireControl(true)
            try stage.requireGrid(Stage.narrow)
        }
    }

    private static func takenBackByAKey(_ stage: Stage) async throws {
        let s = stage.s
        var atOnce: (grid: TerminalGridSize?, isCovered: Bool)?
        try await s.step("Press “x”") {
            s.user.type("x", in: stage.window)
            atOnce = (stage.terminal.gridSize, (try? stage.requireCover()) != nil)
        } expect: {
            try ScenarioCheckFailure.requireEqual(atOnce?.grid, stage.grid, "the size at the key")
            try ScenarioCheckFailure.requireEqual(atOnce?.isCovered, true, "whether the cover outlasts the key")
            try stage.viewer.requireControl(false)
            try stage.requireNoCover()
            try stage.requireGrid(stage.grid)
        }
        await s.shot("taken-back", of: stage.window)
        try await s.step("Write “again”") {
            s.user.type("again\n", in: stage.window)
        } expect: {
            try stage.requireScreen("> again")
            try stage.requireNotOnScreen("xagain")
        }
    }

    private static func takenBackByAClick(_ stage: Stage) async throws {
        try await stage.takeAgain()
        try await stage.s.step("Click the middle of the pane") {
            let pane = stage.terminal.convert(stage.terminal.bounds, to: nil)
            try stage.s.user.click(at: NSPoint(x: pane.midX, y: pane.midY), in: stage.window)
        } expect: {
            try stage.viewer.requireControl(false)
            try stage.requireNoCover()
            try stage.requireGrid(stage.grid)
        }
    }

    private static func givenBack(_ stage: Stage) async throws {
        try await stage.takeAgain()
        try await stage.s.step("They leave") {
            await stage.viewer.leave()
        } expect: {
            try stage.requireNoCover()
            try stage.requireGrid(stage.grid)
            try stage.s.requireTyping(into: stage.agent, in: stage.window)
        }
    }
}
#endif
