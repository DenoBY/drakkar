#if DEBUG
import AppKit
import DrakkarCore
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

extension ScratchScenario {
    private static let didNotStart = "claude didn't start"
    private static let exitedTitle = "claude exited"

    /// `/exit` after the agent started: quiet, its last screen over the strip.
    ///
    /// Other keys go nowhere; Return and New session start anew, Resume goes back to the conversation.
    static func exitAfterStart(_ run: ScratchRun) async throws {
        let (s, window) = (run.s, run.scratchWindow)
        let agent = try run.agent()
        let session = try s.found(agent.sessionID, "the agent's session")
        try await run.exit(agent)
        await s.shot("exited", of: window)

        try await s.step("Type without Return: the keys go nowhere, the screen stays") {
            s.user.type("lost-keys", in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(run.scratch.screen, .ended, "what the window shows")
            try s.check(run.scratch.pane === agent, "the same agent", got: "another")
            _ = try s.ui.label(exitedTitle, in: window, inside: try run.content())
            let own = try s.ui.screen(of: agent)
            try s.check(!own.contains("lost-keys"), "nothing of it in its terminal", got: s.tail(own))
            let project = try s.ui.screen(of: run.projectAgent)
            try s.check(!project.contains("lost-keys"), "nothing at the project's agent", got: s.tail(project))
        }

        try await s.step("Press ⌘W: hidden, no dot on the rail") {
            try s.user.press("w", .command, in: window)
        } expect: {
            try run.requireHidden()
            let dot = try s.ui.railDot(of: ScratchStore.name, in: run.window)
            try ScenarioCheckFailure.requireEqual(dot, .hidden, "the dot on the Scratch icon")
        }

        try await s.step("Press ⌘J: the strip is there") {
            try s.user.press("j", .command, in: run.window)
        } expect: {
            try run.requireOpen()
            _ = try s.ui.label(exitedTitle, in: window, inside: try run.content())
            try s.check(run.scratch.pane === agent, "the same agent", got: "another")
        }

        try await s.step("Press Return under the strip: a new session") {
            s.user.type("\n", in: window)
        } expect: {
            let fresh = try run.requireFreshAgent(after: agent)
            try s.check(fresh.sessionID != session, "a new session", got: "the same")
        }

        var last = try run.agent()
        try await run.exit(last)
        try await s.step("Click New session in the strip: a new session") {
            try s.user.press(try s.ui.button(ScratchStore.newSessionTitle, in: window, inside: try run.content()))
        } expect: {
            let fresh = try run.requireFreshAgent(after: last)
            try s.check(fresh.sessionID != last.sessionID, "a new session", got: "the same")
        }

        last = try run.agent()
        let conversation = try s.found(last.sessionID, "the session to go back to")
        try await s.prepare("The agent answers a question, and Claude Code writes its transcript") {
            run.send(.sessionStart, from: last)
            run.send(.userPromptSubmit, from: last)
            run.send(.stop, from: last)
            try writeTranscript(session: conversation, in: last.directory, s: s)
        }
        try await run.exit(last)
        try await s.step("Click Resume in the strip: the same conversation") {
            try s.user.press(try s.ui.button("Resume", in: window, inside: try run.content()))
        } expect: {
            let fresh = try run.requireFreshAgent(after: last)
            try ScenarioCheckFailure.requireEqual(fresh.sessionID, conversation, "its session")
        }
        let record = s.root.url.appending(path: "resume-ended-arguments")
        try await s.step("Have the agent write down how it was started: the conversation resumed") {
            s.user.type("args \(record.path(percentEncoded: false))\n", in: window)
        } expect: {
            let arguments = try run.arguments(in: record)
            let index = try s.found(arguments.firstIndex(of: "--resume"), "--resume in \(arguments)")
            try ScenarioCheckFailure.requireEqual(arguments[index + 1], conversation, "the session it resumes")
        }
    }

    /// An exit with an error after the agent started: the same strip, but red, with its code and time; hidden, a red
    /// dot on the rail.
    ///
    /// The code comes from `prepare`: the terminal hears the `login` wrapper around the stand-in, which ends with 0
    /// whatever the stand-in ended with.
    static func exitWithError(_ run: ScratchRun) async throws {
        let (s, window) = (run.s, run.scratchWindow)
        let agent = try run.agent()
        try await s.prepare("The agent has started, and its process ends with code 3") {
            run.send(.sessionStart, from: agent)
            run.scratch.paneExited(agent, code: 3)
        }
        try await s.step("Look at the window: the strip is red, with the code and the time") {
        } expect: {
            let content = try run.content()
            _ = try s.ui.label(exitedTitle, in: window, inside: content)
            _ = try s.ui.button(ScratchStore.newSessionTitle, in: window, inside: content)
            _ = try s.ui.button("Resume", in: window, inside: content)
            let time = try s.found(agent.exit?.date, "the time it ended").formatted(date: .omitted, time: .shortened)
            _ = try s.ui.label("(code 3) · \(time)", in: window, inside: content)
            try run.requireStatus("exited", .error)
            let last = try s.ui.screen(of: agent)
            try s.check(last.contains(FakeClaude.banner), "its last screen kept", got: s.tail(last))
        }
        await s.shot("exited-with-error", of: window)
        try await run.requireWholeAtSmallest([ScratchStore.newSessionTitle, "Resume"], shot: "exited-at-smallest")

        try await s.step("Press ⌘W: hidden, a red dot on the rail") {
            try s.user.press("w", .command, in: window)
        } expect: {
            try run.requireHidden()
            let dot = try s.ui.railDot(of: ScratchStore.name, in: run.window)
            try ScenarioCheckFailure.requireEqual(dot, .error, "the dot on the Scratch icon")
        }

        try await s.step("Press ⌘J") {
            try s.user.press("j", .command, in: run.window)
        } expect: {
            try run.requireOpen()
            _ = try s.ui.label(exitedTitle, in: window, inside: try run.content())
        }

        try await s.step("Press Return under the strip: a new session") {
            s.user.type("\n", in: window)
        } expect: {
            _ = try run.requireFreshAgent(after: agent)
        }
    }

    /// The program ends before it reported anything: the window says so in place of the terminal, and Try again runs
    /// it once more.
    static func exitWhileStarting(_ run: ScratchRun) async throws {
        let (s, window) = (run.s, run.scratchWindow)
        let agent = try run.agent()
        try await s.step("The agent ends while it starts") {
            s.user.type("fail 3\n", in: window)
        } expect: {
            let content = try run.content()
            _ = try s.ui.label(didNotStart, in: window, inside: content)
            guard case .didNotStart(let failure) = run.scratch.screen, case .exited = failure else {
                throw ScenarioCheckFailure(expected: "the exit in the window", actual: "\(run.scratch.screen)")
            }
            // The terminal may hear the code of the `login` wrapper, 0, instead of the program's.
            let reasons = ["exited", "exited with code 3"]
            try s.check(reasons.contains(failure.reason), "the reason", got: failure.reason)
            _ = try s.ui.label(failure.reason, in: window, inside: content)
            _ = try s.ui.button("Try again", in: window, inside: content)
            _ = try s.ui.button("Open Settings › Scratch", in: window, inside: content)
            try run.requireStatus("error", .error)
            try run.requireKeyboardInContent()
        }
        await s.shot("exited-while-starting", of: window)

        try await s.step("Click Try again") {
            try s.user.press(try s.ui.button("Try again", in: window, inside: try run.content()))
        } expect: {
            _ = try run.requireFreshAgent(after: agent)
            try s.check(s.ui.labels(didNotStart, in: window).isEmpty, "the message gone", got: "still there")
        }
    }

    /// No program: the window says so, Open Settings › Agents goes to that page, and opening the window looks again.
    static func programMissing(_ run: ScratchRun) async throws {
        let (s, window) = (run.s, run.scratchWindow)
        try await s.prepare("Settings › Agents names a program that is not there") {
            var settings = s.app.store.settings
            settings.agentPaths[.claude] = s.root.url.appending(path: "no-such-claude").path(percentEncoded: false)
            await s.app.store.saveSettings(settings)
        }
        try await run.finishTurn()
        try await s.step("Click New") {
            try s.user.press(try run.newButton())
        } expect: {
            let content = try run.content()
            _ = try s.ui.label("claude not found", in: window, inside: content)
            _ = try s.ui.button("Open Settings › Agents", in: window, inside: content)
            _ = try s.ui.button("How to install", in: window, inside: content)
            try run.requireStatus("not found", .error)
            try run.requireKeyboardInContent()
        }
        await s.shot("not-found", of: window)
        try await run.requireWholeAtSmallest(
            ["Choose claude…", "How to install", "Open Settings › Agents"],
            shot: "not-found-at-smallest"
        )

        try await s.step("Click Open Settings › Agents") {
            try s.user.press(try s.ui.button("Open Settings › Agents", in: window, inside: try run.content()))
        } expect: {
            let settings = try s.ui.settingsWindow()
            s.ui.exposeSwiftUIAccessibility()
            try s.ui.requireSettingsPage("Agents", in: settings)
        }
        try await run.requireLightsInPlace(
            of: try s.ui.settingsWindow(),
            name: "Settings",
            barHeight: DesignTokens.Size.titlebar,
            inset: Metrics.trafficLightInset
        )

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
        try await s.step("Press ⌘W") {
            try s.user.press("w", .command, in: window)
        } expect: {
            try run.requireHidden()
        }
        try await s.step("Press ⌘J: the window looks again") {
            try s.user.press("j", .command, in: run.window)
        } expect: {
            let fresh = try run.agent()
            try run.requireOpen()
            try s.requireTyping(into: fresh, in: window)
            try s.check(s.ui.labels("claude not found", in: window).isEmpty, "the message gone", got: "still there")
        }
    }

    /// No folder: the window names it, Open Settings › Scratch goes to that page, and Try again starts once it is back.
    static func folderMissing(_ run: ScratchRun) async throws {
        let (s, window) = (run.s, run.scratchWindow)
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
            let content = try run.content()
            _ = try s.ui.label(didNotStart, in: window, inside: content)
            let shown = (folder.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
            _ = try s.ui.label("folder not found: \(shown)", in: window, inside: content)
            _ = try s.ui.button("Try again", in: window, inside: content)
            try run.requireStatus("error", .error)
            try run.requireKeyboardInContent()
        }
        await s.shot("folder-not-found", of: window)
        try await run.requireWholeAtSmallest(["Try again", "Open Settings › Scratch"], shot: "folder-at-smallest")

        try await s.step("Click Open Settings › Scratch") {
            try s.user.press(try s.ui.button("Open Settings › Scratch", in: window, inside: try run.content()))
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
            try s.user.press(try s.ui.button("Try again", in: window, inside: try run.content()))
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

    /// Ends `agent` as its `/exit` does, after it reported in: quiet, its last screen over the strip.
    func exit(_ agent: PaneModel) async throws {
        try await s.prepare("The agent has started") {
            send(.sessionStart, from: agent)
        }
        try await s.step("Type /exit") {
            s.user.type("/exit\n", in: scratchWindow)
        } expect: {
            let content = try content()
            _ = try s.ui.label("claude exited", in: scratchWindow, inside: content)
            _ = try s.ui.button(ScratchStore.newSessionTitle, in: scratchWindow, inside: content)
            _ = try s.ui.button("Resume", in: scratchWindow, inside: content)
            try ScenarioCheckFailure.requireEqual(scratch.screen, .ended, "what the window shows")
            try s.check(try s.ui.terminal(of: agent).isDescendant(of: content), "its last screen shown", got: "gone")
            try s.check(try newButton().isEnabled, "New on", got: "off")
            try requireStatus("exited", .idle)
            try requireOpen()
        }
    }

    /// Makes the window its smallest, fails unless the buttons `titles` are whole there and clear of each other, and
    /// makes it large again.
    func requireWholeAtSmallest(_ titles: [String], shot name: String) async throws {
        let frame = scratchWindow.frame
        try await s.useSmallestWindow(scratchWindow)
        try await s.step("Look at the window at its smallest: \(titles.joined(separator: ", ")) whole") {
        } expect: {
            let content = try content()
            let buttons = try titles.map { try s.ui.button($0, in: scratchWindow, inside: content) }
            for (button, title) in zip(buttons, titles) { try UIProbe.requireWhole(button, title) }
            for (left, right) in zip(buttons, buttons.dropFirst()) {
                let overlaps = left.convert(left.bounds, to: nil).intersects(right.convert(right.bounds, to: nil))
                try s.check(!overlaps, "\(left.title) clear of \(right.title)", got: "over it")
            }
        }
        await s.shot(name, of: scratchWindow)
        try await s.prepare("The user makes the window large again") {
            scratchWindow.setFrame(frame, display: true)
        }
    }

    /// Fails unless an agent other than `old` runs with the keyboard and no strip is left; returns it.
    func requireFreshAgent(after old: PaneModel) throws -> PaneModel {
        let fresh = try agent()
        try s.check(fresh !== old, "a new agent", got: "the same")
        try s.requireTyping(into: fresh, in: scratchWindow)
        try s.check(s.ui.labels("claude exited", in: scratchWindow).isEmpty, "the strip gone", got: "still there")
        return fresh
    }
}
#endif
