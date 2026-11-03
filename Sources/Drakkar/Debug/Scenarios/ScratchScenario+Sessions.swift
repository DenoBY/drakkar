import AppKit
import DrakkarCore
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

extension ScratchScenario {
    private static let newQuestion = "Start a new session?"
    private static let resumeQuestion = "Resume another session?"
    /// What the transcript of a session of the history asks, which titles it.
    static let oldTitle = "Flush DNS cache on macOS"

    // MARK: - New

    /// New without a question while the agent is free, with one while it is busy; over the question ⌘W, ⌘J, red and
    /// the rail's icon keep the window, Cancel gives the keyboard back to the agent and Return answers.
    ///
    /// - Returns: The sessions it left behind, oldest first.
    static func newSession(_ run: ScratchRun) async throws -> [String] {
        let (s, window) = (run.s, run.scratchWindow)
        let first = try run.agent()
        let firstSession = try s.found(first.sessionID, "the first session")
        let firstProcess = try s.found(try s.ui.terminal(of: first).foregroundProcessID, "its process")
        try await s.prepare("The agent has a transcript and is free") {
            run.send(.userPromptSubmit, from: first)
            run.send(.stop, from: first)
        }
        var second: PaneModel?
        try await s.step("Click New while the agent is free: no question") {
            try s.user.press(try run.newButton())
        } expect: {
            try s.check(s.ui.dialog(newQuestion, in: window) == nil, "no question", got: "“\(newQuestion)”")
            let agent = try run.agent()
            try s.check(agent !== first, "a new agent", got: "the same")
            try s.check(agent.sessionID != firstSession, "a new session", got: "the same")
            try s.check(!s.disk.isRunning(firstProcess), "the old agent's process gone", got: "still running")
            try s.requireTyping(into: agent, in: window)
            try ScenarioCheckFailure.requireEqual(run.scratch.currentSession, agent.sessionID, "the current one")
            _ = try s.ui.label(ScratchStore.newSessionTitle, in: window, inside: try run.content())
            second = agent
        }
        let agent = try s.found(second, "the new agent")
        let secondSession = try s.found(agent.sessionID, "the second session")
        try await s.prepare("The agent gets a task") {
            run.send(.sessionStart, from: agent)
            run.send(.userPromptSubmit, from: agent)
        }
        try await s.step("Look at the header: working, New on") {
        } expect: {
            try run.requireStatus("working", .working)
            try s.check(try run.newButton().isEnabled, "New on", got: "off")
        }
        try await s.step("Click New while the agent works: it asks") {
            try s.user.press(try run.newButton())
        } expect: {
            let dialog = try s.ui.requireDialog(newQuestion, in: window)
            _ = try s.ui.label(
                "This agent stops. Its session stays in the history, and you can resume it.",
                in: window,
                inside: dialog
            )
            _ = try s.ui.label("working", in: window, inside: dialog)
            _ = try s.ui.button("Start new", in: window, inside: dialog)
        }
        await s.shot("new-question", of: window)

        // With the keyboard in the window ⌘J would hide it: only the question holds it now.
        try await run.windowHasKeyboard(true)
        try await s.step("Press ⌘W over the question: nothing closes") {
            try s.user.press("w", .command, in: window)
        } expect: {
            _ = try s.ui.requireDialog(newQuestion, in: window)
            try run.requireOpen()
        }

        try await s.step("Press ⌘J over the question: nothing closes") {
            try s.user.press("j", .command, in: window)
        } expect: {
            _ = try s.ui.requireDialog(newQuestion, in: window)
            try run.requireOpen()
        }

        try await s.step("Click the red button over the question: nothing closes") {
            try run.clickRed()
        } expect: {
            _ = try s.ui.requireDialog(newQuestion, in: window)
            try run.requireOpen()
        }

        try await s.step("Click the Scratch icon on the rail over the question: nothing closes") {
            try s.user.press(try s.ui.railButton(ScratchStore.name, in: run.window))
        } expect: {
            _ = try s.ui.requireDialog(newQuestion, in: window)
            try run.requireOpen()
        }
        try await run.windowHasKeyboard(false)

        try await s.step("Click Cancel: the agent goes on") {
            let dialog = try s.ui.requireDialog(newQuestion, in: window)
            try s.user.press(try s.ui.button("Cancel", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog(newQuestion, in: window) == nil, "the question closed", got: "open")
            try s.check(run.scratch.pane === agent, "the same agent", got: "another")
            try s.requireTyping(into: agent, in: window)
            try run.requireOpen()
        }

        let typedAfterQuestion = "typed-after-question"
        try await s.step("Type: it reaches the agent") {
            s.user.type("\(typedAfterQuestion)\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: agent)
            try s.check(screen.contains(typedAfterQuestion), "what was typed at the agent", got: s.tail(screen))
        }

        try await s.step("Click New again") {
            try s.user.press(try run.newButton())
        } expect: {
            _ = try s.ui.requireDialog(newQuestion, in: window)
        }

        try await s.step("Press Return over the question: a new session") {
            s.user.type("\n", in: window)
        } expect: {
            try s.check(s.ui.dialog(newQuestion, in: window) == nil, "the question closed", got: "open")
            let fresh = try run.agent()
            try s.check(fresh !== agent, "a new agent", got: "the same")
            try s.requireTyping(into: fresh, in: window)
            try run.requireOpen()
        }
        return [firstSession, secondSession]
    }

    // MARK: - History

    /// The list holds what has a transcript, the current session first; another one resumes in its folder, with a
    /// question only while the agent is busy.
    ///
    /// - Parameters:
    ///   - run: The run.
    ///   - earlier: The sessions the agent left behind, oldest first.
    /// - Throws: ``ScenarioCheckFailure`` when a step finds something else than it expects.
    static func history(_ run: ScratchRun, earlier: [String]) async throws {
        let (s, window) = (run.s, run.scratchWindow)
        let agent = try run.agent()
        let old = try s.found(earlier.first, "a session left behind")
        try await s.prepare("The earliest session has a transcript, as Claude Code writes it") {
            try writeTranscript(session: old, in: agent.directory, s: s)
        }
        try await s.step("Click the list of sessions") {
            try s.user.press(try run.historyButton())
        } expect: {
            _ = try s.ui.menuItem(ScratchStore.newSessionTitle, in: window)
            _ = try s.ui.menuItem(oldTitle, in: window)
            let first = try s.found(s.ui.menuItems(in: window).first, "a row")
            try ScenarioCheckFailure.requireEqual(
                first.accessibilityLabel(),
                ScratchStore.newSessionTitle,
                "the first row"
            )
        }
        await s.shot("history", of: window)

        try await s.step("Click the earlier session: no question, it resumes in its folder") {
            try s.user.press(try s.ui.menuItem(oldTitle, in: window))
        } expect: {
            try s.check(s.ui.dialog(resumeQuestion, in: window) == nil, "no question", got: "“\(resumeQuestion)”")
            let resumed = try run.agent()
            try s.check(resumed !== agent, "a new agent", got: "the same")
            try ScenarioCheckFailure.requireEqual(resumed.sessionID, old, "its session")
            _ = try s.ui.label(oldTitle, in: window, inside: try run.content())
            try s.requireTyping(into: resumed, in: window)
        }
        await s.shot("resumed", of: window)

        let record = s.root.url.appending(path: "resume-arguments")
        try await s.step("Have the agent write down how it was started: the session resumed") {
            s.user.type("args \(record.path(percentEncoded: false))\n", in: window)
        } expect: {
            let arguments = try run.arguments(in: record)
            let index = try s.found(arguments.firstIndex(of: "--resume"), "--resume in \(arguments)")
            try ScenarioCheckFailure.requireEqual(arguments[index + 1], old, "the session it resumes")
            try s.check(arguments.contains("--permission-mode"), "the permission mode", got: "\(arguments)")
        }

        let resumed = try run.agent()
        try await s.prepare("The resumed agent gets a task; the other session has a transcript too") {
            run.send(.userPromptSubmit, from: resumed)
            try writeTranscript(session: earlier.last ?? "", in: agent.directory, s: s)
        }
        try await s.step("Click the list of sessions") {
            try s.user.press(try run.historyButton())
        } expect: {
            _ = try s.ui.menuItem(oldTitle, in: window)
            try ScenarioCheckFailure.requireEqual(s.ui.menuItems(in: window).count, 2, "the rows")
        }
        try await s.step("Click the other session while the agent works: it asks") {
            let rows = s.ui.menuItems(in: window)
            try s.user.press(try s.found(rows.last, "the other session's row"))
        } expect: {
            let dialog = try s.ui.requireDialog(resumeQuestion, in: window)
            _ = try s.ui.button("Resume", in: window, inside: dialog)
        }
        await s.shot("resume-question", of: window)

        try await s.step("Press Esc: the question closes, the agent goes on") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(s.ui.dialog(resumeQuestion, in: window) == nil, "the question closed", got: "open")
            try s.check(run.scratch.pane === resumed, "the same agent", got: "another")
            try s.requireTyping(into: resumed, in: window)
        }

        try await s.step("Click the list of sessions") {
            try s.user.press(try run.historyButton())
        } expect: {
            try ScenarioCheckFailure.requireEqual(s.ui.menuItems(in: window).count, 2, "the rows")
        }
        try await s.step("Click the other session") {
            try s.user.press(try s.found(s.ui.menuItems(in: window).last, "the other session's row"))
        } expect: {
            _ = try s.ui.requireDialog(resumeQuestion, in: window)
        }
        try await s.step("Press Return: it resumes") {
            s.user.type("\n", in: window)
        } expect: {
            try s.check(s.ui.dialog(resumeQuestion, in: window) == nil, "the question closed", got: "open")
            let next = try run.agent()
            try s.check(next !== resumed, "a new agent", got: "the same")
            try ScenarioCheckFailure.requireEqual(next.sessionID, earlier.last, "its session")
            try s.requireTyping(into: next, in: window)
        }
    }

    /// Writes a transcript of `session` as Claude Code does: one compact JSON record a line, in the folder it keeps
    /// the sessions of `folder` in.
    static func writeTranscript(session: String, in folder: URL, s: ScenarioContext) throws {
        // As given: resolving symlinks would drop the /private of a path as git prints it.
        var path = folder.path(percentEncoded: false)
        if path.count > 1, path.hasSuffix("/") { path.removeLast() }
        let transcripts = s.root.home.appending(
            path: "claude/projects/\(ProjectFolderName.encode(path))",
            directoryHint: .isDirectory
        )
        try FileManager.default.createDirectory(at: transcripts, withIntermediateDirectories: true)
        let time = Date.now.addingTimeInterval(-3600).ISO8601Format()
        let records: [[String: Any]] = [
            [
                "type": "user", "uuid": "u-\(session)", "parentUuid": NSNull(), "sessionId": session,
                "timestamp": time, "cwd": path, "entrypoint": "cli", "gitBranch": "main",
                "message": ["role": "user", "content": oldTitle],
            ],
            [
                "type": "assistant", "uuid": "a-\(session)", "parentUuid": "u-\(session)", "sessionId": session,
                "timestamp": time, "cwd": path, "gitBranch": "main",
                "message": ["role": "assistant", "type": "message", "content": [["type": "text", "text": "Done."]]],
            ],
        ]
        var file = Data()
        for record in records {
            file.append(try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]))
            file.append(Data("\n".utf8))
        }
        try file.write(to: transcripts.appending(path: "\(session).jsonl"))
    }

    // MARK: - Place and size

    /// The frame the user gives the window outlives hiding; at its smallest all its controls fit.
    ///
    /// The frame comes from `prepare`: only the system moves a window.
    static func placeAndSize(_ run: ScratchRun) async throws {
        let (s, window) = (run.s, run.scratchWindow)
        let start = window.frame
        let frame = NSRect(
            x: start.minX - 60,
            y: start.minY - 40,
            width: start.width - 100,
            height: start.height - 60
        )
        try await s.prepare("The user moves the window and makes it smaller") {
            window.setFrame(frame, display: true)
        }
        try await s.step("Look at the window: the frame is kept") {
        } expect: {
            try run.requireFrame(frame)
        }
        await s.shot("moved-and-resized", of: window)

        try await s.step("Press ⌘W") {
            try s.user.press("w", .command, in: window)
        } expect: {
            try run.requireHidden()
        }
        try await s.step("Press ⌘J: in the same place at the same size") {
            try s.user.press("j", .command, in: run.window)
        } expect: {
            try run.requireOpen()
            try run.requireFrame(frame)
            try s.requireTyping(into: try run.agent(), in: window)
        }

        try await s.useSmallestWindow(window)
        try await s.step("Look at the window at its smallest: the controls whole, the list clear of New") {
        } expect: {
            let controls: [NSView] = [try run.newButton(), try run.historyButton()]
            for control in controls { try UIProbe.requireWhole(control, UIProbe.name(of: control)) }
            let history = try run.historyButton().frame
            try s.check(history.maxX <= (try run.newButton().frame.minX), "the list clear of New", got: "over it")
        }
        await s.shot("smallest", of: window)
        try await s.prepare("The user makes the window large again") {
            window.setFrame(start, display: true)
        }
        try await s.step("Look at the window: the frame is kept") {
        } expect: {
            try run.requireFrame(start)
        }
    }
}
