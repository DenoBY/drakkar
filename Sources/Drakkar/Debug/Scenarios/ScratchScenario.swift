import AppKit
import DrakkarCore
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// The Scratch window beside a project window, with the stand-in claude in it.
///
/// ⌘J opens it beside a project that does not change, the keyboard in its terminal, and without the tools of Drakkar.
/// Hidden at once, it leaves the agent starting behind it. Esc goes to the agent and the window stays. ⌘W, red and the
/// rail's icon hide it and the agent goes on; hidden, its status is on the rail and its notice opens it. ⌘J in the
/// window with the keyboard hides it, elsewhere it only asks for the keyboard. A project goes on beside it, and the
/// project's commands do not reach it from Scratch. Under a
/// dialog of its own nothing hides it. New and the history ask only while the agent is busy. Its frame outlives
/// hiding. `/exit`, an exit with an error, an exit while starting, no program and no folder each show what can be
/// done about it. With no project window left, and with no other window at all, it stays and ⌘J works.
///
/// A scenario's app is never active, so its windows never become key or main and a press goes straight to the window
/// it names. This scenario therefore does not prove the key state, the main window, the window's level or first
/// mouse, and it never drags the window: those take the real activation of the app. What ⌘J does with the keyboard
/// in the window is told to the store by ``ScratchRun/windowHasKeyboard(_:)``.
enum ScratchScenario {
    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarState/Scratch/",
            "Sources/DrakkarUI/Scratch/",
            "Sources/DrakkarUI/Tabs/TerminalPool.swift",
            "Sources/DrakkarUI/Tabs/AgentNotFound.swift",
            "Sources/DrakkarUI/Sidebar/ModeRail.swift",
            "Sources/DrakkarUI/Window/WindowCoordinator.swift",
            "Sources/DrakkarUI/App/AppChrome.swift",
            "Sources/DrakkarUI/App/AppScreens.swift",
            "Sources/DrakkarUI/Settings/SettingsScratch.swift",
            "Sources/DrakkarUI/Dialogs/BusyAgentsDialog.swift",
            "Sources/DrakkarUI/Notices/NoticePresenter.swift",
            "Sources/DrakkarState/Agents/AppStore+AgentStart.swift",
            "Sources/DrakkarServices/Claude/ClaudeLauncher.swift",
            "Sources/DrakkarServices/Claude/HookSettings.swift",
            "Sources/Drakkar/Debug/Scenarios/ScratchScenario+Sessions.swift",
            "Sources/Drakkar/Debug/Scenarios/ScratchScenario+Windows.swift",
            "Sources/Drakkar/Debug/Scenarios/ScratchScenario+Failures.swift",
            "Sources/Drakkar/Debug/Scenarios/ScratchProbes.swift",
        ),
        summary:
            "⌘J opens the Scratch window beside an unchanged project, the keyboard in its terminal, no tools of "
            + "Drakkar in its start; hidden at once, the agent still starts behind it; Esc reaches the agent and "
            + "keeps the window; ⌘W, red and the rail's icon hide it, "
            + "the agent goes on with a dot on the rail, its notice opens it; ⌘J hides only the window with the "
            + "keyboard; the project goes on beside it and its commands stay out of Scratch; under a dialog nothing "
            + "hides it; New and the history ask only when busy; its frame outlives hiding; /exit and an exit with an "
            + "error leave a strip with New session and Resume; an exit while starting, no program and no folder each "
            + "say so and offer the way out; it stays with Welcome and with no other window, and ⌘J works there"
    ) { s in
        let run = try await ScratchRun.start(s)
        try await startingWhileHidden(run)
        try await opening(run)
        try await windowButtons(run)
        try await escape(run)
        try await hiding(run)
        try await workingOutOfSight(run)
        try await besideTheProject(run)
        let earlier = try await newSession(run)
        try await history(run, earlier: earlier)
        try await placeAndSize(run)
        try await exitAfterStart(run)
        try await exitWithError(run)
        try await exitWhileStarting(run)
        try await programMissing(run)
        try await folderMissing(run)
        try await lastWindowClosed(run)
    }

    /// Typed in the project's agent: what was typed in Scratch must not be there.
    private static let projectKeys = "project-keys"
    private static let scratchKeys = "scratch-keys"

    // MARK: - Opening

    /// Hidden as soon as it opens, the window leaves the agent on its way up: it starts behind the hidden window, or
    /// it would stay "starting", keeping the Mac awake and Quit asking, until the next show.
    private static func startingWhileHidden(_ run: ScratchRun) async throws {
        let (s, window, scratchWindow) = (run.s, run.window, run.scratchWindow)
        try await s.step("Press ⌘J and at once ⌘W: the window hides, the agent starts behind it") {
            try s.user.press("j", .command, in: window)
            try await run.waitForWindow(onScreen: true)
            try s.user.press("w", .command, in: scratchWindow)
            try await run.waitForWindow(onScreen: false)
            if run.scratch.pane?.command != nil {
                s.note("The agent had its command before the window hid: this run saw no start behind it.")
            }
        } expect: {
            try run.requireHidden()
            let terminal = try s.ui.terminal(of: try run.agent())
            let process = try s.found(terminal.foregroundProcessID, "the agent's process")
            try s.check(s.disk.isRunning(process), "its process alive", got: "gone")
        }
    }

    private static func opening(_ run: ScratchRun) async throws {
        let (s, window, scratchWindow, project) = (run.s, run.window, run.scratchWindow, run.project)
        let tabBefore = project.activeTab
        try await s.step("Press ⌘J: the window opens at its size, the project as it was") {
            try s.user.press("j", .command, in: window)
        } expect: {
            try run.requireOpen()
            let agent = try run.agent()
            try s.requireTyping(into: agent, in: scratchWindow)
            let size = NSSize(width: 760, height: 520)
            try ScenarioCheckFailure.requireEqual(scratchWindow.frame.size, size, "the window's size")
            try s.check(project.activeTab === tabBefore, "the project's tab as it was", got: "another")
            try ScenarioCheckFailure.requireEqual(project.mode, .workspaces, "the project's mode")
            try ScenarioCheckFailure.requireEqual(project.openTabs.count, 1, "the project's tabs")
            try s.check(!project.isSidebarHidden, "the project's side panel as it was", got: "hidden")
            try s.requireTyping(into: run.projectAgent, in: window)
            try s.requireInsideRoot(agent.directory, "Scratch's folder")
            try run.requireStatus("starting", .idle)
        }
        await s.shot("starting", of: scratchWindow)

        try await s.step("Look at the rail's tooltip") {
        } expect: {
            let icon = try s.ui.railButton(ScratchStore.name, in: window)
            try ScenarioCheckFailure.requireEqual(icon.toolTip, "Scratch (⌘J)", "the rail's tooltip")
        }

        try await s.step("Look at what a click finds in the window: each control, the terminal") {
        } expect: {
            let terminal = try s.ui.terminal(of: try run.agent())
            let targets: [NSView] = [try run.newButton(), try run.historyButton(), terminal]
            for target in targets {
                let found = try s.user.viewAt(target.convert(target.bounds, to: nil).center, in: scratchWindow)
                let name = UIProbe.name(of: target)
                try s.check(found.isDescendant(of: target), "\(name) under a click", got: "\(type(of: found))")
            }
        }

        let record = s.root.url.appending(path: "first-start-arguments")
        try await s.step("Have the agent write down how it was started: no tools of Drakkar") {
            s.user.type("args \(record.path(percentEncoded: false))\n", in: scratchWindow)
        } expect: {
            let arguments = try run.arguments(in: record)
            for word in ["--session-id", "--permission-mode", "default", "--settings"] {
                try s.check(arguments.contains(word), "“\(word)” in its arguments", got: "\(arguments)")
            }
            for word in ["--mcp-config", "--plugin-dir"] {
                try s.check(!arguments.contains(word), "no “\(word)” in its arguments", got: "\(arguments)")
            }
            let settings = try s.found(run.settingsFile(in: arguments), "--settings in \(arguments)")
            let text = try String(contentsOf: settings, encoding: .utf8)
            for word in ["WorktreeCreate", "WorktreeRemove", "mcp__", "reports"] {
                try s.check(!text.contains(word), "no “\(word)” in \(settings.lastPathComponent)", got: text)
            }
            try s.check(text.contains("SessionStart"), "the status hooks in its settings", got: text)
        }

        try await s.step("Type start in the window: its agent gets no context from Drakkar") {
            s.user.type("start\n", in: scratchWindow)
        } expect: {
            let agent = try run.agent()
            let screen = try s.ui.screen(of: agent)
            let noContext = "\(FakeClaude.context)none"
            try s.check(screen.contains(noContext), "“\(noContext)” on its screen", got: s.tail(screen))
            try ScenarioCheckFailure.requireEqual(agent.isStarting, false, "starting")
            try run.requireStatus("idle", .idle)
        }
        await s.shot("idle", of: scratchWindow)

        try await s.step("Click the list of sessions: this one, nothing earlier; New is off") {
            try s.user.press(try run.historyButton())
        } expect: {
            _ = try s.ui.menuItem(ScratchStore.newSessionTitle, in: scratchWindow)
            _ = try s.ui.menuItem("No earlier sessions", in: scratchWindow)
            try s.check(!(try run.newButton().isEnabled), "New off", got: "on")
        }
        await s.shot("history-empty", of: scratchWindow)

        try await s.step("Press Esc: the menu closes, the window stays with the keyboard in its terminal") {
            s.user.pressInFocus("\u{1b}", [], in: scratchWindow)
        } expect: {
            try s.check(s.ui.menuItems(in: scratchWindow).isEmpty, "no menu", got: "a menu")
            try run.requireOpen()
            try s.requireTyping(into: try run.agent(), in: scratchWindow)
        }
    }

    // MARK: - The window's buttons

    /// Red is the one button that does anything; the window does not zoom, minimize or go full screen.
    private static func windowButtons(_ run: ScratchRun) async throws {
        let (s, scratchWindow) = (run.s, run.scratchWindow)
        try await s.step("Look at the window's buttons: red on, yellow and green off") {
        } expect: {
            try s.check(try run.closeButton().isEnabled, "the red button on", got: "off")
            for kind in [NSWindow.ButtonType.miniaturizeButton, .zoomButton] {
                let button = try s.found(scratchWindow.standardWindowButton(kind), "the window's button")
                try s.check(!button.isEnabled, "button \(kind.rawValue) off", got: "on")
            }
        }
        try await run.requireLightsInPlace(
            of: scratchWindow,
            name: "the Scratch window",
            barHeight: ScratchWindowMetrics.headerHeight,
            inset: ScratchWindowMetrics.lightsInset
        )
        try await s.step("Look at Minimize, Zoom and Enter Full Screen in the menu bar: off") {
        } expect: {
            for (menu, title) in [("Window", "Minimize"), ("Window", "Zoom"), ("View", "Enter Full Screen")] {
                var refusal: ScenarioCheckFailure?
                do throws(ScenarioCheckFailure) {
                    try s.user.choose(menu, title, in: scratchWindow)
                } catch {
                    refusal = error
                }
                try ScenarioCheckFailure.requireEqual(refusal?.actual, "disabled", "\(menu) › \(title) in Scratch")
            }
        }
    }

    // MARK: - Esc

    private static func escape(_ run: ScratchRun) async throws {
        let (s, scratchWindow) = (run.s, run.scratchWindow)
        try await s.step("Press Esc, then Return: the agent gets it, the window stays") {
            s.user.pressInFocus("\u{1b}", [], in: scratchWindow)
            s.user.type("\n", in: scratchWindow)
        } expect: {
            let screen = try s.ui.screen(of: try run.agent())
            try s.check(screen.contains(FakeClaude.escReceived), "the Esc byte at the agent", got: s.tail(screen))
            try run.requireOpen()
        }
    }

    // MARK: - Hiding

    /// ⌘W, red and the rail's icon hide the window whoever has the keyboard, ⌘J only when the window has it; the
    /// agent goes on through all of them.
    private static func hiding(_ run: ScratchRun) async throws {
        let (s, window, scratchWindow, project) = (run.s, run.window, run.scratchWindow, run.project)
        let agent = try run.agent()
        let terminal = try s.ui.terminal(of: agent)
        let process = try s.found(terminal.foregroundProcessID, "the agent's process")
        let requireAgentAlive = {
            try s.check(run.scratch.pane === agent, "the same agent", got: "another")
            try s.check(agent.exit == nil, "the agent running", got: "ended")
            try s.check(s.disk.isRunning(process), "its process alive", got: "gone")
            try ScenarioCheckFailure.requireEqual(terminal.foregroundProcessID, process, "its process")
        }

        try await s.step("Press ⌘W in the window: it hides, the agent goes on, the project keeps its tab") {
            try s.user.press("w", .command, in: scratchWindow)
        } expect: {
            try run.requireHidden()
            try requireAgentAlive()
            try ScenarioCheckFailure.requireEqual(project.openTabs.count, 1, "the project's tabs")
            try s.check(run.projectAgent.exit == nil, "the project's agent running", got: "ended")
            try s.requireTyping(into: run.projectAgent, in: window)
        }

        try await s.step("Type in the project: it reaches its agent") {
            s.user.type("\(projectKeys)\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: run.projectAgent)
            try s.check(screen.contains(projectKeys), "what was typed at its agent", got: s.tail(screen))
            try s.check(!screen.contains("start"), "nothing of Scratch at its agent", got: s.tail(screen))
        }

        try await s.step("Press ⌘J in the project: the window comes back with the same agent") {
            try s.user.press("j", .command, in: window)
        } expect: {
            try run.requireOpen()
            try requireAgentAlive()
            try s.requireTyping(into: agent, in: scratchWindow)
        }

        try await s.step("Type in the window: it reaches its agent, nothing at the project's") {
            s.user.type("\(scratchKeys)\n", in: scratchWindow)
        } expect: {
            let screen = try s.ui.screen(of: agent)
            try s.check(screen.contains(scratchKeys), "what was typed at the window's agent", got: s.tail(screen))
            try s.check(!screen.contains(projectKeys), "nothing of the project's", got: s.tail(screen))
            let other = try s.ui.screen(of: run.projectAgent)
            try s.check(!other.contains(scratchKeys), "nothing of it at the project's agent", got: s.tail(other))
        }

        try await s.step("Click the red button: it hides, the agent goes on") {
            try run.clickRed()
        } expect: {
            try run.requireHidden()
            try requireAgentAlive()
        }

        try await s.step("Click the Scratch icon on the rail: the window comes back, the mode as it was") {
            try s.user.press(try s.ui.railButton(ScratchStore.name, in: window))
        } expect: {
            try run.requireOpen()
            try requireAgentAlive()
            try ScenarioCheckFailure.requireEqual(project.mode, .workspaces, "the mode")
        }

        try await s.step("Press ⌘J with the keyboard in the project: the window stays and takes it") {
            try s.user.press("j", .command, in: window)
        } expect: {
            try run.requireOpen()
            try s.check(!run.scratch.wantsKeyboard, "the keyboard's request handled", got: "still waiting")
            try s.requireTyping(into: agent, in: scratchWindow)
        }

        try await s.step("Click the Scratch icon on the rail: a plain switch, it hides at once") {
            try s.user.press(try s.ui.railButton(ScratchStore.name, in: window))
        } expect: {
            try run.requireHidden()
            try requireAgentAlive()
        }

        try await s.step("Choose View › Scratch: the window comes back") {
            try s.user.choose("View", ScratchStore.name, in: window)
        } expect: {
            try run.requireOpen()
            try requireAgentAlive()
        }

        try await run.windowHasKeyboard(true)
        try await s.step("Press ⌘J in the window with the keyboard: it hides") {
            try s.user.press("j", .command, in: scratchWindow)
        } expect: {
            try run.requireHidden()
            try s.check(!run.scratch.isKey, "the keyboard gone with the window", got: "still there")
            try requireAgentAlive()
        }
    }

    // MARK: - Out of sight

    private static func workingOutOfSight(_ run: ScratchRun) async throws {
        let (s, window, scratchWindow, project) = (run.s, run.window, run.scratchWindow, run.project)
        let agent = try run.agent()
        let process = try s.found(try s.ui.terminal(of: agent).foregroundProcessID, "the agent's process")
        try await s.prepare("The agent gets a task in the hidden window") {
            run.send(.userPromptSubmit, from: agent)
        }
        try await s.step("Look at the rail: a blue dot on the Scratch icon") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                try s.ui.railDot(of: ScratchStore.name, in: window),
                .working,
                "the dot on the Scratch icon"
            )
            try s.check(s.disk.isRunning(process), "the agent's process alive", got: "gone")
            try ScenarioCheckFailure.requireEqual(agent.exit == nil, true, "the agent running")
            try ScenarioCheckFailure.requireEqual(project.status, .idle, "the project's status")
            let kinds = s.app.store.busyPlaces.map(\.kind)
            try ScenarioCheckFailure.requireEqual(kinds, [.scratch], "the busy places Quit asks about")
        }
        await s.shot("hidden-working", of: window)

        // The quit waits in a run loop of AppKit's own until it is answered: the press goes from the run loop, not
        // the main queue, whose block would hold back the rest of the scenario.
        var quitPress: (any Error)?
        try await s.step("Press ⌘Q: Quit Drakkar? counts the hidden agent") {
            RunLoop.main.perform(inModes: [.default]) {
                MainActor.assumeIsolated {
                    do { try s.user.press("q", .command, in: window) } catch { quitPress = error }
                }
            }
        } expect: {
            if let quitPress { throw quitPress }
            let dialog = try s.ui.requireDialog(QuitBusyScenario.question, in: window)
            _ = try s.ui.label(ScratchStore.name, in: window, inside: dialog)
            _ = try s.ui.label("scratch", in: window, inside: dialog)
            _ = try s.ui.label("working", in: window, inside: dialog)
        }
        await s.shot("quit-question", of: window)

        try await s.step("Click Cancel") {
            let dialog = try s.ui.requireDialog(QuitBusyScenario.question, in: window)
            try s.user.press(try s.ui.button("Cancel", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog(QuitBusyScenario.question, in: window) == nil, "the question closed", got: "open")
            try s.check(agent.exit == nil, "the agent running", got: "ended")
            try s.requireTyping(into: run.projectAgent, in: window)
        }

        try await s.step("Press ⌘J: the same session, working") {
            try s.user.press("j", .command, in: window)
        } expect: {
            try run.requireOpen()
            try s.check(run.scratch.pane === agent, "the same agent", got: "another")
            let now = try s.ui.terminal(of: agent).foregroundProcessID
            try ScenarioCheckFailure.requireEqual(now, process, "its process")
            let screen = try s.ui.screen(of: agent)
            try s.check(screen.contains(scratchKeys), "its earlier screen", got: s.tail(screen))
            try run.requireStatus("working", .working)
        }
        await s.shot("working", of: scratchWindow)

        try await s.prepare("The agent asks to run Bash, in sight") {
            run.send(.permissionRequest, from: agent, tool: "Bash")
        }
        try await s.step("Look at the header: needs you, no notice") {
        } expect: {
            try run.requireStatus("needs you", AgentStatus.needsYou.dotStyle)
            try s.check(s.app.store.notices.isEmpty, "no notice while the window is in sight", got: "a notice")
        }
        await s.shot("needs-you", of: scratchWindow)

        try await s.step("Press ⌘W in the window: it hides") {
            try s.user.press("w", .command, in: scratchWindow)
        } expect: {
            try run.requireHidden()
        }
        try await s.prepare("The agent ends its turn in the hidden window") {
            run.send(.stop, from: agent)
        }
        var notice: NoticeView?
        try await s.step("Look at the project window: the agent's notice, a ring on the rail") {
        } expect: {
            notice = try s.notice("claude finished", in: window)
            try ScenarioCheckFailure.requireEqual(
                try s.ui.railDot(of: ScratchStore.name, in: window),
                .done,
                "the dot on the Scratch icon"
            )
            try ScenarioCheckFailure.requireEqual(run.scratch.unseenEvent, .done, "what is not seen")
        }
        await s.shot("hidden-notice", of: window)

        try await s.step("Click Open Scratch in the notice") {
            let notice = try s.found(notice, "the notice")
            try s.user.press(try s.ui.button("Open Scratch", in: window, inside: notice))
        } expect: {
            try run.requireOpen()
            try s.requireTyping(into: agent, in: scratchWindow)
            try ScenarioCheckFailure.requireEqual(run.scratch.unseenEvent, nil, "what is not seen")
            try s.check(s.app.store.notices.isEmpty, "the notice gone", got: "still there")
            try run.requireStatus("done", .done)
        }
        await s.shot("done", of: scratchWindow)
    }

    // MARK: - Beside the project

    /// The project goes on in its own window while Scratch stays, and its commands do not reach it from Scratch.
    private static func besideTheProject(_ run: ScratchRun) async throws {
        let (s, window, scratchWindow, project) = (run.s, run.window, run.scratchWindow, run.project)
        let agent = try run.agent()

        try await s.step("Press ⌘5 with the keyboard in Scratch: it stops short of the project") {
        } expect: {
            var refusal: ScenarioCheckFailure?
            do throws(ScenarioCheckFailure) {
                try s.user.press("5", .command, in: scratchWindow)
            } catch {
                refusal = error
            }
            try ScenarioCheckFailure.requireEqual(refusal?.actual, "none in the responder chain", "⌘5 in Scratch")
            try ScenarioCheckFailure.requireEqual(project.mode, .workspaces, "the mode")
        }

        try await s.step("Press ⌘5 in the project: Files beside the window") {
            try s.user.press("5", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .files, "the mode")
            try run.requireOpen()
            try s.requireTyping(into: agent, in: scratchWindow)
        }

        try await s.step("Press ⌘2 in the project: its session in Sessions, the window stays") {
            try s.user.press("2", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .sessions, "the mode")
            _ = try s.ui.drawnRow(oldTitle, inListLabeled: "Sessions", in: window)
            try run.requireOpen()
            try s.requireTyping(into: agent, in: scratchWindow)
        }

        try await s.step("Press ⌘1 in the project") {
            try s.user.press("1", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .workspaces, "the mode")
            try s.requireTyping(into: run.projectAgent, in: window)
            try run.requireOpen()
        }

        let typedBeside = "typed-beside"
        try await s.step("Type in the project with the window on screen: only its agent gets it") {
            s.user.type("\(typedBeside)\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: run.projectAgent)
            try s.check(screen.contains(typedBeside), "what was typed at its agent", got: s.tail(screen))
            let other = try s.ui.screen(of: agent)
            try s.check(!other.contains(typedBeside), "nothing of it in Scratch", got: s.tail(other))
            try run.requireOpen()
        }
    }
}
