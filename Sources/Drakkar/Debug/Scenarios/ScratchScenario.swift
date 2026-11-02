import AppKit
import DrakkarCore
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// The Scratch panel over a project window, with the stand-in claude in it.
///
/// ⌘J opens it over a project that does not change, the keyboard in its terminal from the first key, and
/// without the tools of Drakkar. Esc goes to the agent; ⌘J, − and ⌘W hide it and the keyboard goes back where it
/// was, also in Files, whose file tab stays, and in a filter field. A hidden agent goes on: its status is on the rail,
/// its notice opens the panel. A click outside hides it and lands on what is under it. Under a dialog the panel keeps
/// out of the keys and neither ⌘W nor ⌘J hides it. The project's commands work under it and the typing stays in it.
/// New and the history ask only while the agent is busy.
/// Its place and size outlive hiding. In a second window it moves there, terminal and all, and closing that window only
/// hides it; with no project window left the agent goes on, and the next one shows it. `/exit`, an exit while starting,
/// no program and no folder each show what can be done about it.
enum ScratchScenario {
    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarState/Scratch/",
            "Sources/DrakkarUI/Scratch/",
            "Sources/DrakkarUI/Tabs/TerminalPool.swift",
            "Sources/DrakkarUI/Sidebar/ModeRail.swift",
            "Sources/DrakkarUI/Window/ProjectWindowController.swift",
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
            "⌘J opens Scratch over an unchanged project, the keyboard in its terminal from the first key, no tools of "
            + "Drakkar in its start; Esc reaches the agent and keeps the panel; ⌘J, − and ⌘W hide it, the keyboard "
            + "back where it was, in Files the file tab stays, a filter field types again; hidden it works on with a "
            + "dot on the rail, its notice opens it; a click outside hides it and lands under it; under a dialog ⌘↩ "
            + "answers, ⌘W and ⌘J keep the panel; ⌘B and the modes change the project while typing stays in Scratch; "
            + "New and the history ask only when busy; "
            + "place and size outlive hiding; a second window takes the panel and its terminal, closing it only hides; "
            + "with no project window left the agent goes on; /exit, an exit while starting, no program and no folder "
            + "each say so and offer the way out"
    ) { s in
        let run = try await ScratchRun.start(s)
        try await opening(run)
        try await escape(run)
        try await hidingReturnsKeyboard(run)
        try await workingOutOfSight(run)
        try await clickOutside(run)
        try await closeKey(run)
        try await closeKeyInFiles(run)
        try await filterFieldGetsKeyboardBack(run)
        try await projectCommands(run)
        let earlier = try await newSession(run)
        try await history(run, earlier: earlier)
        try await placeAndSize(run)
        try await twoWindows(run)
        try await exitAfterStart(run)
        try await exitWhileStarting(run)
        try await programMissing(run)
        try await folderMissing(run)
        try await lastWindowClosed(run)
    }

    /// Typed right after the first ⌘J, while Scratch has no terminal yet.
    private static let earlyKeys = "early-keys"
    /// Typed in the project's agent: what was typed in the panel must not be above it.
    private static let projectKeys = "project-keys"
    private static let scratchKeys = "scratch-keys"
    /// The virtual key code of W.
    private static let closeKeyCode: UInt16 = 13
    /// The virtual key code of F.
    private static let findKeyCode: UInt16 = 3

    // MARK: - Opening

    private static func opening(_ run: ScratchRun) async throws {
        let (s, window, project) = (run.s, run.window, run.project)
        let tabBefore = project.activeTab
        try await s.step("Press ⌘J and type at once") {
            try s.user.press("j", .command, in: window)
            // The keyboard's next key comes through the event loop.
            await Task.yield()
            s.user.type("\(earlyKeys)\n", in: window)
        } expect: {
            try run.requireOpen()
            let agent = try run.agent()
            try s.requireTyping(into: agent, in: window)
            try s.check(project.activeTab === tabBefore, "the project's tab as it was", got: "another")
            try ScenarioCheckFailure.requireEqual(project.mode, .workspaces, "the project's mode")
            try ScenarioCheckFailure.requireEqual(project.openTabs.count, 1, "the project's tabs")
            try s.check(!project.isSidebarHidden, "the project's side panel as it was", got: "hidden")
            try s.requireInsideRoot(agent.directory, "Scratch's folder")
            try run.requireStatus("starting", .idle)
        }
        await s.shot("starting", of: window)

        try await s.step("Look at the panel's tooltip and the rail's") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(try run.hideButton().toolTip, "Hide Scratch (⌘J)", "the − tooltip")
            let icon = try s.ui.railButton(ScratchStore.name, in: window)
            try ScenarioCheckFailure.requireEqual(icon.toolTip, "Scratch (⌘J)", "the rail's tooltip")
        }

        try await s.step("Look at what a click finds in the panel: each control, the terminal") {
        } expect: {
            let terminal = try s.ui.terminal(of: try run.agent())
            let targets: [NSView] = [try run.hideButton(), try run.newButton(), try run.historyButton(), terminal]
            for target in targets {
                let found = try s.user.viewAt(target.convert(target.bounds, to: nil).center, in: window)
                let name = UIProbe.name(of: target)
                try s.check(found.isDescendant(of: target), "\(name) under a click", got: "\(type(of: found))")
            }
        }

        let record = s.root.url.appending(path: "first-start-arguments")
        try await s.step("Have the agent write down how it was started: no tools of Drakkar") {
            s.user.type("args \(record.path(percentEncoded: false))\n", in: window)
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

        try await s.step("Type start in the panel: its agent gets no context from Drakkar") {
            s.user.type("start\n", in: window)
        } expect: {
            let agent = try run.agent()
            let screen = try s.ui.screen(of: agent)
            let noContext = "\(FakeClaude.context)none"
            try s.check(screen.contains(noContext), "“\(noContext)” on its screen", got: s.tail(screen))
            try ScenarioCheckFailure.requireEqual(agent.isStarting, false, "starting")
            try run.requireStatus("idle", .idle)
        }
        await s.shot("idle", of: window)

        try await s.step("Click the list of sessions: this one, nothing earlier; New is off") {
            try s.user.press(try run.historyButton())
        } expect: {
            _ = try s.ui.menuItem(ScratchStore.newSessionTitle, in: window)
            _ = try s.ui.menuItem("No earlier sessions", in: window)
            try s.check(!(try run.newButton().isEnabled), "New off", got: "on")
        }
        await s.shot("history-empty", of: window)

        try await s.step("Press Esc: the menu closes, the panel stays with the keyboard") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(s.ui.menuItems(in: window).isEmpty, "no menu", got: "a menu")
            try run.requireOpen()
            try s.requireTyping(into: try run.agent(), in: window)
        }
    }

    // MARK: - Esc

    private static func escape(_ run: ScratchRun) async throws {
        let (s, window) = (run.s, run.window)
        try await s.step("Press Esc, then Return") {
            s.user.pressInFocus("\u{1b}", [], in: window)
            s.user.type("\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: try run.agent())
            try s.check(screen.contains(FakeClaude.escReceived), "the Esc byte at the agent", got: s.tail(screen))
            try run.requireOpen()
        }
    }

    // MARK: - Hiding

    private static func hidingReturnsKeyboard(_ run: ScratchRun) async throws {
        let (s, window) = (run.s, run.window)
        try await s.step("Press ⌘J: the panel hides and the project has the keyboard") {
            try s.user.press("j", .command, in: window)
        } expect: {
            try run.requireHidden()
            try s.requireTyping(into: run.projectAgent, in: window)
        }

        try await s.step("Type in the project: only what comes now reaches its agent") {
            s.user.type("\(projectKeys)\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: run.projectAgent)
            try s.check(screen.contains(projectKeys), "what was typed at its agent", got: s.tail(screen))
            for lost in [earlyKeys, "start", scratchKeys] {
                try s.check(!screen.contains(lost), "no “\(lost)” at the project's agent", got: s.tail(screen))
            }
        }

        try await s.step("Press ⌘J and type at once, with a terminal in the panel") {
            try s.user.press("j", .command, in: window)
            await Task.yield()
            s.user.type("\(scratchKeys)\n", in: window)
        } expect: {
            try run.requireOpen()
            let screen = try s.ui.screen(of: try run.agent())
            try s.check(screen.contains(scratchKeys), "what was typed at the panel's agent", got: s.tail(screen))
            let project = try s.ui.screen(of: run.projectAgent)
            try s.check(!project.contains(scratchKeys), "nothing of it at the project's agent", got: s.tail(project))
        }

        try await s.step("Click − in the panel's header: the keyboard goes back") {
            let hide = try run.hideButton()
            try s.user.click(at: hide.convert(hide.bounds, to: nil).center, in: window)
        } expect: {
            try run.requireHidden()
            try s.requireTyping(into: run.projectAgent, in: window)
        }
    }

    // MARK: - Out of sight

    private static func workingOutOfSight(_ run: ScratchRun) async throws {
        let (s, window, project) = (run.s, run.window, run.project)
        let agent = try run.agent()
        let process = try s.found(try s.ui.terminal(of: agent).foregroundProcessID, "the agent's process")
        try await s.prepare("The agent gets a task in the hidden panel") {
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
        await s.shot("working", of: window)

        try await s.prepare("The agent asks to run Bash, in sight") {
            run.send(.permissionRequest, from: agent, tool: "Bash")
        }
        try await s.step("Look at the header: needs you, no notice") {
        } expect: {
            try run.requireStatus("needs you", AgentStatus.needsYou.dotStyle)
            try s.check(s.app.store.notices.isEmpty, "no notice while the panel is in sight", got: "a notice")
        }
        await s.shot("needs-you", of: window)

        try await s.step("Press ⌘J: the panel hides") {
            try s.user.press("j", .command, in: window)
        } expect: {
            try run.requireHidden()
        }
        try await s.prepare("The agent ends its turn in the hidden panel") {
            run.send(.stop, from: agent)
        }
        var notice: NoticeView?
        try await s.step("Look at the window: its notice, a ring on the rail") {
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
            try s.requireTyping(into: agent, in: window)
            try ScenarioCheckFailure.requireEqual(run.scratch.unseenEvent, nil, "what is not seen")
            try s.check(s.app.store.notices.isEmpty, "the notice gone", got: "still there")
            try run.requireStatus("done", .done)
        }
        await s.shot("done", of: window)
    }

    // MARK: - Click outside

    private static func clickOutside(_ run: ScratchRun) async throws {
        let (s, window) = (run.s, run.window)
        try await s.step("Press the Scratch icon on the rail through the window: no click outside") {
            let icon = try s.ui.railButton(ScratchStore.name, in: window)
            try s.user.sendPress(.rightMouseDown, at: icon.convert(icon.bounds, to: nil).center, in: window)
        } expect: {
            try run.requireOpen()
        }

        try await s.step("Press the panel's terminal through the window: no click outside") {
            let terminal = try s.ui.terminal(of: try run.agent())
            try s.user.sendPress(.rightMouseDown, at: terminal.convert(terminal.bounds, to: nil).center, in: window)
        } expect: {
            try run.requireOpen()
        }

        let row = try s.ui.workspaceRow(run.project.mainName, in: window)
        try await s.step("Right-click the row of your branch, under the panel's side") {
            try s.user.sendPress(.rightMouseDown, at: row.convert(row.bounds, to: nil).center, in: window)
        } expect: {
            try run.requireHidden()
            try s.check(!s.ui.menuItems(in: window).isEmpty, "the row's menu open: the click landed", got: "no menu")
        }
        await s.shot("clicked-outside", of: window)

        try await s.step("Press Esc: the row's menu closes") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(s.ui.menuItems(in: window).isEmpty, "no menu", got: "a menu")
        }

        try await s.step("Press ⌘J") {
            try s.user.press("j", .command, in: window)
        } expect: {
            try run.requireOpen()
        }

        // A left press of an app that is not active stops at bringing the window forward, so only the right-click above
        // shows the press landing; this one shows that any button hides the panel.
        try await s.step("Left-press the project's terminal under the panel's foot: it hides, the keyboard goes back") {
            let terminal = try s.ui.terminal(of: run.projectAgent)
            let frame = terminal.convert(terminal.bounds, to: nil)
            let point = NSPoint(x: frame.midX, y: frame.minY + 20)
            let under = try s.user.viewAt(point, in: window)
            try s.check(under === terminal, "the project's terminal clear of the panel", got: "\(type(of: under))")
            try s.user.sendPress(.leftMouseDown, at: point, in: window)
            try s.user.sendPress(.leftMouseUp, at: point, in: window)
        } expect: {
            try run.requireHidden()
            try s.requireTyping(into: run.projectAgent, in: window)
        }
    }

    // MARK: - ⌘W

    private static func closeKey(_ run: ScratchRun) async throws {
        let (s, window, project) = (run.s, run.window, run.project)
        try await s.step("Press ⌘J") {
            try s.user.press("j", .command, in: window)
        } expect: {
            try run.requireOpen()
        }
        try await s.step("Press ⌘W in Workspaces: the panel takes it, hides, the tab stays") {
            try s.check(try run.keyEquivalentTaken("w", keyCode: closeKeyCode), "⌘W taken before the menu", got: "not")
        } expect: {
            try run.requireHidden()
            try ScenarioCheckFailure.requireEqual(project.openTabs.count, 1, "the project's tabs")
            try s.check(run.projectAgent.exit == nil, "the project's agent running", got: "ended")
            try s.check(s.ui.views(in: window).allSatisfy { !($0 is DialogView) }, "no question", got: "a dialog")
        }
    }

    private static func closeKeyInFiles(_ run: ScratchRun) async throws {
        let (s, window, project) = (run.s, run.window, run.project)
        let files = try s.ui.files(of: project)
        try await s.step("Press ⌘5 (Files)") {
            try s.user.press("5", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .files, "the mode")
            _ = try s.ui.treeRow("README.md", in: window)
        }
        try await s.step("Click README.md in the tree") {
            try s.user.press(try s.ui.treeRow("README.md", in: window))
        } expect: {
            let active = try s.found(files.active, "a file open in the editor")
            try ScenarioCheckFailure.requireEqual(active.path, "README.md", "the open file")
            _ = try s.ui.editorText(in: window)
        }
        try await s.step("Press Return to go into the editor") {
            s.user.type("\n", in: window)
        } expect: {
            let editor = try s.ui.editorText(in: window)
            try s.check(window.firstResponder === editor, "the editor focused", got: s.ui.focus(in: window))
        }
        try await s.step("Press ⌘J over Files") {
            try s.user.press("j", .command, in: window)
        } expect: {
            try run.requireOpen()
            try s.requireTyping(into: try run.agent(), in: window)
        }
        await s.shot("over-files", of: window)
        try await s.step("Press ⌘W: the panel takes it and hides, the file stays open, the editor has the keyboard") {
            try s.check(try run.keyEquivalentTaken("w", keyCode: closeKeyCode), "⌘W taken before the menu", got: "not")
        } expect: {
            try run.requireHidden()
            let active = try s.found(files.active, "the file open in the editor")
            try ScenarioCheckFailure.requireEqual(active.path, "README.md", "the open file")
            let editor = try s.ui.editorText(in: window)
            try s.check(window.firstResponder === editor, "the editor focused", got: s.ui.focus(in: window))
        }
        try await s.step("Press ⌘1 (Workspaces)") {
            try s.user.press("1", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .workspaces, "the mode")
            try s.requireTyping(into: run.projectAgent, in: window)
        }
    }

    // MARK: - The project's commands

    private struct ProjectCommand {
        let name: String
        let key: String
        let check: () -> Bool
    }

    private static func projectCommands(_ run: ScratchRun) async throws {
        let (s, window, project) = (run.s, run.window, run.project)
        try await s.step("Press ⌘J") {
            try s.user.press("j", .command, in: window)
        } expect: {
            try run.requireOpen()
            try s.requireTyping(into: try run.agent(), in: window)
        }
        let sidebarHidden = project.isSidebarHidden
        let commands = [
            ProjectCommand(name: "⌘B (sidebar)", key: "b") { project.isSidebarHidden != sidebarHidden },
            ProjectCommand(name: "⌘2 (Sessions)", key: "2") { project.mode == .sessions },
            ProjectCommand(name: "⌘3 (Backlog)", key: "3") { project.mode == .backlog },
            ProjectCommand(name: "⌘5 (Files)", key: "5") { project.mode == .files },
            ProjectCommand(name: "⌘1 (Workspaces)", key: "1") { project.mode == .workspaces },
        ]
        for command in commands {
            let marker = "typed-after-\(command.key)"
            try await s.step("Press \(command.name) under the panel, then type") {
                try s.user.press(command.key, .command, in: window)
                await Task.yield()
                s.user.type("\(marker)\n", in: window)
            } expect: {
                try s.check(command.check(), "\(command.name) done under the panel", got: "not done")
                try run.requireOpen()
                let agent = try run.agent()
                try s.requireTyping(into: agent, in: window)
                let screen = try s.ui.screen(of: agent)
                try s.check(screen.contains(marker), "“\(marker)” at the panel's agent", got: s.tail(screen))
                let other = try s.ui.screen(of: run.projectAgent)
                try s.check(!other.contains(marker), "nothing of it at the project's agent", got: s.tail(other))
            }
            await s.shot("under-\(command.key)", of: window)
        }
        // A mode change may have shown the side panel again: ⌘B turns it whichever way it is.
        let hiddenBefore = project.isSidebarHidden
        try await s.step("Press ⌘B under the panel in Workspaces") {
            try s.user.press("b", .command, in: window)
        } expect: {
            try s.check(project.isSidebarHidden != hiddenBefore, "the side panel turned", got: "as it was")
            try s.requireTyping(into: try run.agent(), in: window)
        }
        try await focusAskedUnder(run)
    }

    /// What the project does for the keyboard under the panel waits until the panel hides: Sessions gets ⌘F neither
    /// before nor after, its list and a new tab get the keyboard only then.
    private static func focusAskedUnder(_ run: ScratchRun) async throws {
        let (s, window, project) = (run.s, run.window, run.project)
        try await s.step("Press ⌘J") {
            try s.user.press("j", .command, in: window)
        } expect: {
            try run.requireHidden()
        }
        var inSessions: NSResponder?
        try await s.step("Press ⌘2 (Sessions) with the panel hidden: where the keyboard goes") {
            try s.user.press("2", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .sessions, "the mode")
            _ = try s.ui.drawnRow(oldTitle, inListLabeled: "Sessions", in: window)
            let first = window.firstResponder
            try s.check(first !== window, "Sessions with the keyboard", got: s.ui.focus(in: window))
            inSessions = first
        }
        try await s.step("Press ⌘1 (Workspaces)") {
            try s.user.press("1", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .workspaces, "the mode")
            try s.requireTyping(into: run.projectAgent, in: window)
        }
        try await s.step("Press ⌘J") {
            try s.user.press("j", .command, in: window)
        } expect: {
            try run.requireOpen()
            try s.requireTyping(into: try run.agent(), in: window)
        }
        try await s.step("Press ⌘2 (Sessions) under the panel") {
            try s.user.press("2", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .sessions, "the mode")
            _ = try s.ui.drawnRow(oldTitle, inListLabeled: "Sessions", in: window)
            try s.requireTyping(into: try run.agent(), in: window)
        }
        try await s.step("Press ⌘F: no view of Sessions gets it") {
            try s.check(!(try run.keyEquivalentTaken("f", keyCode: findKeyCode)), "⌘F left to the menu", got: "taken")
        } expect: {
            try run.requireOpen()
            try s.requireTyping(into: try run.agent(), in: window)
        }
        try await s.step("Press ⌘J: the keyboard goes where Sessions asked for it") {
            try s.user.press("j", .command, in: window)
        } expect: {
            try run.requireHidden()
            let first = window.firstResponder
            try s.check(first === inSessions, "Sessions with the keyboard again", got: s.ui.focus(in: window))
        }
        try await s.step("Press ⌘1 (Workspaces)") {
            try s.user.press("1", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .workspaces, "the mode")
            try s.requireTyping(into: run.projectAgent, in: window)
        }
        try await s.step("Press ⌘J") {
            try s.user.press("j", .command, in: window)
        } expect: {
            try run.requireOpen()
            try s.requireTyping(into: try run.agent(), in: window)
        }
        var opened: PaneModel?
        try await s.step("Choose File › New Claude Tab under the panel, then type") {
            try s.user.choose("File", "New Claude Tab", in: window)
            await Task.yield()
            s.user.type("typed-after-new-tab\n", in: window)
        } expect: {
            let pane = try s.runningClaude(in: project)
            try s.check(pane !== run.projectAgent, "a new tab", got: "the old one")
            let screen = try s.ui.screen(of: try run.agent())
            try s.check(screen.contains("typed-after-new-tab"), "what was typed in the panel", got: s.tail(screen))
            let other = try s.ui.screen(of: pane)
            try s.check(!other.contains("typed-after-new-tab"), "nothing of it in the new tab", got: s.tail(other))
            try s.requireTyping(into: try run.agent(), in: window)
            opened = pane
        }
        let pane = try s.found(opened, "the new tab's agent")
        try await s.prepare("The new tab's claude is at rest") { run.send(.sessionStart, from: pane) }
        try await s.step("Press ⌘J: the keyboard goes to the new tab") {
            try s.user.press("j", .command, in: window)
        } expect: {
            try run.requireHidden()
            try s.requireTyping(into: pane, in: window)
        }
        try await s.step("Press ⌘J") {
            try s.user.press("j", .command, in: window)
        } expect: {
            try run.requireOpen()
            try s.requireTyping(into: try run.agent(), in: window)
        }
    }
}
