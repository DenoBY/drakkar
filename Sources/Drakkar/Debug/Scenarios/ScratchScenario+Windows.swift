import AppKit
import DrakkarCore
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

extension ScratchScenario {
    /// ⌘J in a second window takes the panel there, terminal and process; ⌘J in the first brings it back; closing the
    /// window that shows it only hides it.
    static func twoWindows(_ run: ScratchRun) async throws {
        let (s, window) = (run.s, run.window)
        let agent = try run.agent()
        let terminal = try s.ui.terminal(of: agent)
        let process = try s.found(terminal.foregroundProcessID, "the agent's process")

        let depotRepo = try await s.prepare("Make the repository depot on main") {
            try await s.disk.makeRepository("depot")
        }
        _ = try await s.openProject(depotRepo)
        let depot = try s.ui.project(at: depotRepo)
        try await s.step("Look at the window: depot under the panel, the keyboard in the panel") {
        } expect: {
            let shown = (window.windowController as? ProjectWindowController)?.project
            try s.check(shown === depot, "depot shown under the panel", got: window.title)
            try run.requireOpen()
            try s.requireTyping(into: agent, in: window)
        }
        var other: NSWindow?
        try await s.step("Drag the project tab depot out of the window") {
            s.app.store.detach(depot, frame: nil)
        } expect: {
            let found = try s.ui.projectWindow(of: depotRepo)
            try s.check(found !== window, "depot in a window of its own", got: "the same window")
            _ = try s.ui.railButton(ScratchStore.name, in: found)
            other = found
        }
        let second = try s.found(other, "the second window")
        try await s.prepare("The second window is key") {
            s.app.store.keyWindowID = s.app.store.window(of: depot)?.id
        }

        try await s.step("Press ⌘J in the second window: the panel moves there") {
            try s.user.press("j", .command, in: second)
        } expect: {
            try run.requireOpen(in: second)
            try s.check((try? run.panel(in: window)) == nil, "no panel in the first window", got: "one there")
            try s.check(terminal.window === second, "the terminal in the second window", got: "elsewhere")
            try ScenarioCheckFailure.requireEqual(terminal.foregroundProcessID, process, "its process")
            try s.check(run.scratch.pane === agent, "the same agent", got: "another")
            try s.requireTyping(into: agent, in: second)
            try s.requireTyping(into: try s.found(run.project.activeTab?.focusedPane, "shop's pane"), in: window)
            let icon = try s.ui.railButton(ScratchStore.name, in: window)
            try s.check(!icon.isAccessibilitySelected(), "the first window's icon not lit", got: "lit")
        }
        await s.shot("second-window", of: second)

        try await s.step("Type there: the agent answers") {
            s.user.type("in-second-window\n", in: second)
        } expect: {
            let screen = try s.ui.screen(of: agent)
            try s.check(screen.contains("in-second-window"), "what was typed on its screen", got: s.tail(screen))
            try requireAnswer(after: "in-second-window", on: screen, s: s)
        }

        try await s.prepare("The first window is key") {
            s.app.store.keyWindowID = s.app.store.window(of: run.project)?.id
        }
        try await s.step("Press ⌘J in the first window: the panel comes back") {
            try s.user.press("j", .command, in: window)
        } expect: {
            try run.requireOpen()
            try s.check((try? run.panel(in: second)) == nil, "no panel in the second window", got: "one there")
            try s.check(terminal.window === window, "the terminal in the first window", got: "elsewhere")
            try s.requireTyping(into: agent, in: window)
        }

        try await s.step("Type here: the agent answers") {
            s.user.type("back-in-first\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: agent)
            try s.check(screen.contains("back-in-first"), "what was typed on its screen", got: s.tail(screen))
            try requireAnswer(after: "back-in-first", on: screen, s: s)
        }
        await s.shot("back-in-first-window", of: window)

        try await s.step("Press ⌘J in the second window again") {
            try s.user.press("j", .command, in: second)
        } expect: {
            try run.requireOpen(in: second)
            try s.check(terminal.window === second, "the terminal in the second window", got: "elsewhere")
        }

        try await s.step("Press ⇧⌘W (Close Window) in the second window: the panel hides, the agent goes on") {
            try s.user.press("W", .command, in: second)
        } expect: {
            try s.check(!second.isVisible, "the second window closed", got: "open")
            try ScenarioCheckFailure.requireEqual(run.scratch.windowID, nil, "the window that shows the panel")
            try s.check(run.scratch.pane === agent, "the same agent", got: "another")
            try s.check(agent.exit == nil, "the agent running", got: "ended")
            try s.check(s.disk.isRunning(process), "its process alive", got: "gone")
        }

        try await s.step("Press ⌘J in the first window: the session is there") {
            try s.user.press("j", .command, in: window)
        } expect: {
            try run.requireOpen()
            try s.check(terminal.window === window, "the terminal in the first window", got: "elsewhere")
            try s.requireTyping(into: agent, in: window)
        }

        try await s.step("Type: the agent answers") {
            s.user.type("after-close\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: agent)
            try s.check(screen.contains("after-close"), "what was typed on its screen", got: s.tail(screen))
            try requireAnswer(after: "after-close", on: screen, s: s)
        }
    }

    /// With no project window left the agent goes on and Scratch is off; the next project window shows it.
    static func lastWindowClosed(_ run: ScratchRun) async throws {
        let (s, window) = (run.s, run.window)
        let agent = try run.agent()
        let root = run.project.project.root
        let process = try s.found(try s.ui.terminal(of: agent).foregroundProcessID, "the agent's process")
        try await s.step("Press ⇧⌘W (Close Window): Welcome, and the agent goes on") {
            try s.user.press("W", .command, in: window)
        } expect: {
            try s.check(!window.isVisible, "the window closed", got: "open")
            try ScenarioCheckFailure.requireEqual(run.scratch.windowID, nil, "the window that shows the panel")
            try s.check(run.scratch.pane === agent, "the same agent", got: "another")
            try s.check(s.disk.isRunning(process), "its process alive", got: "gone")
            try s.check(s.app.store.windows.isEmpty, "no project window", got: "\(s.app.store.windows.count)")
        }
        try await s.step("Look at View › Scratch on Welcome: off") {
        } expect: {
            let welcome = try s.found(NSApp.windows.first { $0.isVisible }, "the Welcome window")
            var refusal: ScenarioCheckFailure?
            do throws(ScenarioCheckFailure) {
                try s.user.choose("View", ScratchStore.name, in: welcome)
            } catch {
                refusal = error
            }
            try s.check(refusal != nil, "View › Scratch off", got: "it ran")
        }
        let next = try await s.openProject(root)
        try await s.step("Press ⌘J in the new window: the same session") {
            try s.user.press("j", .command, in: next)
        } expect: {
            try run.requireOpen(in: next)
            try s.check(run.scratch.pane === agent, "the same agent", got: "another")
            try s.requireTyping(into: agent, in: next)
        }
        try await s.step("Type: the agent answers") {
            s.user.type("after-last-window\n", in: next)
        } expect: {
            let screen = try s.ui.screen(of: agent)
            try s.check(screen.contains("after-last-window"), "what was typed on its screen", got: s.tail(screen))
            try requireAnswer(after: "after-last-window", on: screen, s: s)
        }
        await s.shot("after-last-window", of: next)
    }

    /// Fails unless the stand-in answered below the line that holds `text`.
    private static func requireAnswer(after text: String, on screen: String, s: ScenarioContext) throws {
        let after = screen.components(separatedBy: text).last ?? ""
        try s.check(after.contains(FakeClaude.reply), "“\(FakeClaude.reply)” after it", got: s.tail(screen))
    }
}
