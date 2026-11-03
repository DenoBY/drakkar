import AppKit
import DrakkarCore
import DrakkarServices
import DrakkarState
import DrakkarTerminal
import DrakkarUI
import Foundation

extension ScratchScenario {
    private static let didNotStart = "claude didn't start"
    private static let exitedTitle = "claude exited"

    /// `/exit` after the agent started: the strip under its last screen, and New starts anew.
    static func exitAfterStart(_ run: ScratchRun) async throws {
        let (s, window) = (run.s, run.window)
        let agent = try run.agent()
        try await s.prepare("The agent has started") {
            run.send(.sessionStart, from: agent)
        }
        try await s.step("Type /exit") {
            s.user.type("/exit\n", in: window)
        } expect: {
            _ = try s.ui.label(exitedTitle, in: window, inside: try run.panel())
            try ScenarioCheckFailure.requireEqual(run.scratch.screen, .ended, "what the panel shows")
            try s.check(try run.newButton().isEnabled, "New on", got: "off")
            try run.requireOpen()
            try run.requireKeyboardInPanel()
        }
        await s.shot("session-ended", of: window)

        try await s.step("Type: the keys go nowhere") {
            s.user.type("lost-keys\n", in: window)
        } expect: {
            let project = try s.ui.screen(of: run.projectAgent)
            try s.check(!project.contains("lost-keys"), "nothing at the project's agent", got: s.tail(project))
            try run.requireKeyboardInPanel()
        }

        try await s.step("Click New: a new session") {
            try s.user.press(try run.newButton())
        } expect: {
            let fresh = try run.agent()
            try s.check(fresh !== agent, "a new agent", got: "the same")
            try s.requireTyping(into: fresh, in: window)
            let message = s.ui.labels(exitedTitle, in: window)
            try s.check(message.isEmpty, "the message gone", got: "still there")
        }
    }

    /// The program ends before it reported anything: the panel says so with its last screen, and Try again runs it
    /// once more.
    static func exitWhileStarting(_ run: ScratchRun) async throws {
        let (s, window) = (run.s, run.window)
        try await s.step("The agent ends while it starts") {
            s.user.type("fail 3\n", in: window)
        } expect: {
            let panel = try run.panel()
            _ = try s.ui.label(didNotStart, in: window, inside: panel)
            guard case .didNotStart(let failure) = run.scratch.screen, case .exited = failure else {
                throw ScenarioCheckFailure(expected: "the exit on the panel", actual: "\(run.scratch.screen)")
            }
            // The terminal may hear the code of the `login` wrapper, 0, instead of the program's.
            let reasons = ["exited", "exited with code 3"]
            try s.check(reasons.contains(failure.reason), "the reason", got: failure.reason)
            _ = try s.ui.label(failure.reason, in: window, inside: panel)
            _ = try s.ui.button("Try again", in: window, inside: panel)
            _ = try s.ui.button("Open Settings › Scratch", in: window, inside: panel)
            let last = try s.ui.screen(of: try s.found(run.scratch.pane, "the agent"))
            try s.check(last.contains(FakeClaude.failed), "its last screen kept", got: s.tail(last))
            let terminal = try s.ui.terminal(of: try s.found(run.scratch.pane, "the agent"))
            try s.check(terminal.isDescendant(of: panel), "its last screen in the panel", got: "elsewhere")
            try run.requireKeyboardInPanel()
        }
        await s.shot("exited-while-starting", of: window)

        try await s.step("Click Try again") {
            try s.user.press(try s.ui.button("Try again", in: window, inside: try run.panel()))
        } expect: {
            let fresh = try run.agent()
            try s.requireTyping(into: fresh, in: window)
            try s.check(s.ui.labels(didNotStart, in: window).isEmpty, "the message gone", got: "still there")
        }
    }

    /// No program: the panel says so, Open Settings › Agents goes to that page, and opening the panel looks again.
    static func programMissing(_ run: ScratchRun) async throws {
        let (s, window) = (run.s, run.window)
        try await s.prepare("Settings › Agents names a program that is not there") {
            var settings = s.app.store.settings
            settings.agentPaths[.claude] = s.root.url.appending(path: "no-such-claude").path(percentEncoded: false)
            await s.app.store.saveSettings(settings)
        }
        try await run.finishTurn()
        try await s.step("Click New") {
            try s.user.press(try run.newButton())
        } expect: {
            let panel = try run.panel()
            _ = try s.ui.label("claude not found", in: window, inside: panel)
            _ = try s.ui.button("Open Settings › Agents", in: window, inside: panel)
            _ = try s.ui.button("How to install", in: window, inside: panel)
            try run.requireStatus("error", .error)
            try run.requireKeyboardInPanel()
        }
        await s.shot("not-found", of: window)

        try await s.step("Click Open Settings › Agents") {
            try s.user.press(try s.ui.button("Open Settings › Agents", in: window, inside: try run.panel()))
        } expect: {
            let settings = try s.ui.settingsWindow()
            s.ui.exposeSwiftUIAccessibility()
            try s.ui.requireSettingsPage("Agents", in: settings)
        }

        try await s.step("Press ⇧⌘W (Close Window) in Settings") {
            try s.user.press("W", .command, in: try s.ui.settingsWindow())
        } expect: {
            try s.check((try? s.ui.settingsWindow()) == nil, "Settings closed", got: "open")
            try run.requireOpen()
        }

        try await s.prepare("The program is installed") {
            var settings = s.app.store.settings
            settings.agentPaths[.claude] = nil
            await s.app.store.saveSettings(settings)
        }
        try await s.step("Press ⌘J twice: the panel looks again") {
            try s.user.press("j", .command, in: window)
            await Task.yield()
            try s.user.press("j", .command, in: window)
        } expect: {
            let fresh = try run.agent()
            try run.requireOpen()
            try s.requireTyping(into: fresh, in: window)
            try s.check(s.ui.labels("claude not found", in: window).isEmpty, "the message gone", got: "still there")
        }
    }

    /// No folder: the panel names it, Open Settings › Scratch goes to that page, and Try again starts once it is back.
    static func folderMissing(_ run: ScratchRun) async throws {
        let (s, window) = (run.s, run.window)
        let folder = s.root.url.appending(path: "gone", directoryHint: .isDirectory)
        try await s.prepare("Settings › Scratch names a folder that is not there") {
            var settings = s.app.store.settings
            settings.scratch.folder = folder.path(percentEncoded: false)
            await s.app.store.saveSettings(settings)
        }
        try await run.finishTurn()
        try await s.step("Click New") {
            try s.user.press(try run.newButton())
        } expect: {
            let panel = try run.panel()
            _ = try s.ui.label(didNotStart, in: window, inside: panel)
            let shown = (folder.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
            _ = try s.ui.label("folder not found: \(shown)", in: window, inside: panel)
            _ = try s.ui.button("Try again", in: window, inside: panel)
            try run.requireStatus("error", .error)
            try run.requireKeyboardInPanel()
        }
        await s.shot("folder-not-found", of: window)

        try await s.step("Click Open Settings › Scratch") {
            try s.user.press(try s.ui.button("Open Settings › Scratch", in: window, inside: try run.panel()))
        } expect: {
            let settings = try s.ui.settingsWindow()
            s.ui.exposeSwiftUIAccessibility()
            try s.ui.requireSettingsPage("Scratch", in: settings)
        }
        await s.shot("settings-scratch", of: try? s.ui.settingsWindow())

        try await s.step("Press ⇧⌘W (Close Window) in Settings") {
            try s.user.press("W", .command, in: try s.ui.settingsWindow())
        } expect: {
            try s.check((try? s.ui.settingsWindow()) == nil, "Settings closed", got: "open")
        }

        try await s.prepare("The folder is back") {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try await s.step("Click Try again: the agent starts there") {
            try s.user.press(try s.ui.button("Try again", in: window, inside: try run.panel()))
        } expect: {
            let fresh = try run.agent()
            try s.requireTyping(into: fresh, in: window)
            let wanted = folder.resolvingSymlinksInPath().path(percentEncoded: false)
            let directory = fresh.directory.resolvingSymlinksInPath().path(percentEncoded: false)
            try ScenarioCheckFailure.requireEqual(directory, wanted, "the agent's folder")
        }
    }
}

extension ScratchRun {
    /// Takes the agent through a whole turn, so New has a session to leave behind, and waits for New to be on.
    func finishTurn() async throws {
        let agent = try agent()
        try await s.prepare("The agent answers a question") {
            send(.sessionStart, from: agent)
            send(.userPromptSubmit, from: agent)
            send(.stop, from: agent)
        }
        try await s.step("Look at the header: New on") {
        } expect: {
            try s.check(try newButton().isEnabled, "New on", got: "off")
        }
    }

    /// Fails unless the panel itself has the keyboard, as it does while it shows no terminal to type in.
    func requireKeyboardInPanel() throws {
        let panel = try panel()
        let first = window.firstResponder as? NSView
        try s.check(first?.isDescendant(of: panel) == true, "the keyboard in the panel", got: s.ui.focus(in: window))
        try s.check(!(first is TerminalView), "no terminal with the keyboard", got: s.ui.focus(in: window))
    }
}
