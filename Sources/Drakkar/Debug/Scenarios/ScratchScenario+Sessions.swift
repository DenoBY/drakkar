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

    // MARK: - The filter field

    /// A filter field with the cursor gets it back when the panel hides, though its field editor left it as soon as
    /// the panel's terminal took the keyboard.
    static func filterFieldGetsKeyboardBack(_ run: ScratchRun) async throws {
        let (s, window, project) = (run.s, run.window, run.project)
        try await s.step("Press ⌘2 (Sessions)") {
            try s.user.press("2", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .sessions, "the mode")
            _ = try s.ui.drawnRow(oldTitle, inListLabeled: "Sessions", in: window)
        }
        try await s.step("Press ⌘F: the cursor in the filter field") {
            try s.user.press("f", .command, in: window)
        } expect: {
            try requireEditingFilter(run)
        }
        try await s.step("Press ⌘J over the filter field") {
            try s.user.press("j", .command, in: window)
        } expect: {
            try run.requireOpen()
            try s.requireTyping(into: try run.agent(), in: window)
        }
        try await s.step("Press ⌘J: the cursor is back in the filter field") {
            try s.user.press("j", .command, in: window)
        } expect: {
            try run.requireHidden()
            try requireEditingFilter(run)
        }
        let typed = "typed-in-filter"
        try await s.step("Type: it reaches the filter field") {
            s.user.type(typed, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(try filterField(run).stringValue, typed, "the filter's text")
        }
        try await s.step("Press Esc: the filter is empty") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(try filterField(run).stringValue, "", "the filter's text")
            _ = try s.ui.drawnRow(oldTitle, inListLabeled: "Sessions", in: window)
        }
        try await s.step("Press ⌘1 (Workspaces)") {
            try s.user.press("1", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .workspaces, "the mode")
            try s.requireTyping(into: run.projectAgent, in: window)
        }
    }

    /// The text filter of Sessions.
    private static func filterField(_ run: ScratchRun) throws -> NSTextField {
        let field = run.s.ui.views(in: run.window).lazy.compactMap { $0 as? NSTextField }.first {
            $0.placeholderAttributedString?.string == "Filter by title or branch"
        }
        return try run.s.found(field, "the filter field of Sessions")
    }

    /// Fails unless the keyboard is in the filter field: its field editor has it.
    private static func requireEditingFilter(_ run: ScratchRun) throws {
        let field = try filterField(run)
        let editing = (run.window.firstResponder as? NSTextView)?.delegate === field
        try run.s.check(editing, "the filter field focused", got: run.s.ui.focus(in: run.window))
    }

    // MARK: - New

    /// New without a question while the agent is free, with one while it is busy; over the question ⌘W and ⌘J keep the
    /// panel, Cancel gives the keyboard back to the agent and ⌘↩ answers.
    ///
    /// - Returns: The sessions it left behind, oldest first.
    static func newSession(_ run: ScratchRun) async throws -> [String] {
        let (s, window) = (run.s, run.window)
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
            _ = try s.ui.label(ScratchStore.newSessionTitle, in: window, inside: try run.panel())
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
            try s.check(run.scratch.windowID != nil, "the panel kept", got: "hidden")
            try run.requireOpen()
        }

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
        try await s.step("Type: it reaches the agent in the panel") {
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

        try await s.step("Press ⌘↩ over the question: a new session") {
            try s.user.press("\r", .command, in: window)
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
        let (s, window) = (run.s, run.window)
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
            _ = try s.ui.label(oldTitle, in: window, inside: try run.panel())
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

    /// A drag of the header moves the panel, a drag of its edge resizes it; both outlive hiding, and a double click
    /// on the header puts it back.
    static func placeAndSize(_ run: ScratchRun) async throws {
        let (s, window) = (run.s, run.window)
        let start = try run.cardFrame()
        let offset = NSSize(width: -60, height: 40)
        var moved = NSRect.zero
        try await s.step("Drag the panel by its header") {
            try s.user.drag(at: try headerSpot(run), by: offset, in: window)
        } expect: {
            let frame = try run.cardFrame()
            try ScenarioCheckFailure.requireEqual(frame.origin.x, start.origin.x + offset.width, "the panel's left")
            try ScenarioCheckFailure.requireEqual(frame.origin.y, start.origin.y + offset.height, "the panel's top")
            try ScenarioCheckFailure.requireEqual(frame.size, start.size, "the panel's size")
            moved = frame
        }

        var resized = NSRect.zero
        try await s.step("Drag the panel's right edge") {
            let panel = try run.panel().convert(try run.panel().bounds, to: nil)
            let edge = NSPoint(x: panel.maxX - ScratchRun.gripOverhang, y: panel.midY)
            try s.user.drag(at: edge, by: NSSize(width: -100, height: 0), in: window)
        } expect: {
            let frame = try run.cardFrame()
            try ScenarioCheckFailure.requireEqual(frame.width, moved.width - 100, "the panel's width")
            try ScenarioCheckFailure.requireEqual(frame.origin, moved.origin, "the panel's place")
            resized = frame
        }
        await s.shot("moved-and-resized", of: window)

        try await s.step("Press ⌘J twice: hidden and back, in the same place at the same size") {
            try s.user.press("j", .command, in: window)
            await Task.yield()
            try s.user.press("j", .command, in: window)
        } expect: {
            try run.requireOpen()
            try ScenarioCheckFailure.requireEqual(try run.cardFrame(), resized, "the panel's frame")
            let saved = try s.found(s.app.store.scratchWindowFrame, "the frame kept for the next launch")
            try ScenarioCheckFailure.requireEqual(saved.width, resized.width, "the width kept")
        }

        try await s.step("Drag the panel's top left corner") {
            let panel = try run.panel().convert(try run.panel().bounds, to: nil)
            let corner = NSPoint(x: panel.minX + ScratchRun.gripOverhang, y: panel.maxY - ScratchRun.gripOverhang)
            try s.user.drag(at: corner, by: NSSize(width: 30, height: 20), in: window)
        } expect: {
            let frame = try run.cardFrame()
            try ScenarioCheckFailure.requireEqual(frame.minX, resized.minX + 30, "the panel's left")
            try ScenarioCheckFailure.requireEqual(frame.minY, resized.minY + 20, "the panel's top")
            try ScenarioCheckFailure.requireEqual(frame.maxX, resized.maxX, "the panel's right")
            try ScenarioCheckFailure.requireEqual(frame.maxY, resized.maxY, "the panel's bottom")
        }

        try await s.step("Double-click the header: the panel goes back to its place") {
            try s.user.doubleClick(at: try headerSpot(run), in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(try run.cardFrame(), start, "the panel's frame")
            try ScenarioCheckFailure.requireEqual(s.app.store.scratchWindowFrame, nil, "the frame kept")
        }

        try await smallestWindow(run, defaultFrame: start)
    }

    /// In the smallest window the panel stays inside its limits with all its controls.
    private static func smallestWindow(_ run: ScratchRun, defaultFrame: NSRect) async throws {
        let (s, window) = (run.s, run.window)
        let frameBefore = window.frame
        try await s.useSmallestWindow(window)
        try await s.step("Look at the panel in the smallest window") {
        } expect: {
            let content = try s.found(window.contentView, "the window's content").bounds
            let card = try run.cardFrame()
            try s.check(card.maxX <= content.maxX, "the panel inside the window", got: NSStringFromRect(card))
            try s.check(card.maxY <= content.maxY, "the panel inside the window", got: NSStringFromRect(card))
            let controls: [NSView] = [try run.hideButton(), try run.newButton(), try run.historyButton()]
            for control in controls { try UIProbe.requireWhole(control, UIProbe.name(of: control)) }
            let history = try run.historyButton().frame
            try s.check(history.maxX <= (try run.newButton().frame.minX), "the list clear of New", got: "over it")
        }
        await s.shot("smallest-window", of: window)
        try await s.prepare("The user makes the window large again") {
            window.setFrame(frameBefore, display: true)
            window.contentView?.layoutSubtreeIfNeeded()
        }
        try await s.step("Look at the panel: back in its place") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(try run.cardFrame(), defaultFrame, "the panel's frame")
        }
    }

    /// A point of the panel's header where no control is.
    private static func headerSpot(_ run: ScratchRun) throws -> NSPoint {
        let history = try run.historyButton()
        let panel = try run.panel()
        let frame = panel.convert(panel.bounds, to: nil)
        // Past the status at the left, before the controls at the right.
        return NSPoint(x: frame.minX + frame.width * 0.4, y: history.convert(history.bounds, to: nil).midY)
    }
}
