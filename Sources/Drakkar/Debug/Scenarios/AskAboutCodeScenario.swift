#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// Ask about code in a diff of Review and with a terminal in front, answered by the fake agent.
///
/// Lines dragged over in the diff are the Ask panel's live chip once ⇧⌘A opens it; ↵ sends the question
/// with them to a new session that only reads: the read-only tools, the git commands it may run, the sandbox in its
/// settings and the instructions, as no session ran in the copy yet; the chip goes. The answer streams into
/// the panel and its place in code goes to that line of the diff. A follow-up about lines of that other file resumes
/// the session, now with the copy's folder of session transcripts beside it, read-only, and the line about them; Finish
/// conversation leaves it to Sessions, marked `ask` with its files. With a terminal in front, a
/// question about the project starts a new session, and commands that would write into the copy or its transcripts
/// are refused by the sandbox. Changes stays open over Ask all the while, and closes by itself. On a narrow window
/// Ask hides the side panel it does not fit beside, and closing it shows the panel again, unless ⌘B showed or hid the
/// panel meanwhile.
enum AskAboutCodeScenario {
    static let file = "app.py"
    static let committedApp = "def main():\n    return 0\n"
    static let editedApp = "def main():\n    cache = {}\n    return cache\n"
    static let other = "lib.py"
    static let committedLib = "def load():\n    pass\n"
    static let editedLib = "def load():\n    return read()\n\ndef read():\n    return 1\n"
    static let question = "Why is there a cache?"
    static let followUp = "And where is it read?"
    static let projectQuestion = "Where is the cache kept?"
    /// The fake agent's answer, its place in code a link to the other file.
    static let answer = "Answer: the cache is filled in `\(other):2`."
    /// The Ask panel's title while it shows no conversation.
    static let emptyTitle = "No conversations"

    static let scenario = Scenario(
        block: .review,
        covers: ScenarioPaths(
            "Sources/DrakkarState/Ask/",
            "Sources/DrakkarUI/Ask/",
            "Sources/DrakkarHost/Ask/",
            "Sources/DrakkarProtocol/Ask/",
            "Sources/DrakkarModel/Ask/",
            "Sources/DrakkarModel/Claude/Headless/ClaudeAskCommand.swift",
            "Sources/DrakkarModel/Process/ProcessStop.swift",
            "Sources/Drakkar/MacAskParts.swift",
            "Sources/DrakkarUI/Window/ProjectView.swift",
            "Sources/DrakkarState/Project/Places/ProjectStore+Places.swift",
        ),
        summary: "Ask about code: lines selected in Review's diff go with ⇧⌘A and ↵ to a new read-only session, "
            + "its answer links to code, a follow-up from another file resumes it, Finish leaves it to Sessions "
            + "marked ask; with a terminal in front a question about the project, its sandbox refusing a write; "
            + "with no claude in Settings a question runs the launch's own; "
            + "on a narrow window Ask hides the side panel until it closes, unless ⌘B came between"
    ) { s in
        let record = s.root.url.appending(path: "record", directoryHint: .isDirectory)
        let commands = s.root.url.appending(path: "commands.txt")
        let repo = try await s.prepare("Make shop with \(file) and \(other), then change both, uncommitted") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit("Add the files", writing: [file: committedApp, other: committedLib], in: repo)
            try s.disk.write(editedApp, to: file, in: repo)
            try s.disk.write(editedLib, to: other, in: repo)
            return repo
        }
        try await s.prepare("The fake agent answers questions and keeps what it got") {
            try FileManager.default.createDirectory(at: record, withIntermediateDirectories: true)
            try Data().write(to: commands)
            let program = try FakeClaude.program(
                at: s.root.url.appending(path: "asked-claude"),
                variables: [
                    "FAKE_CLAUDE_COMMANDS": PathKey.plain(commands),
                    "FAKE_CLAUDE_RECORD": PathKey.plain(record),
                    "FAKE_CLAUDE_TEXT": answer,
                ]
            )
            var settings = s.app.store.settings
            settings.agentPaths[.claude] = program
            await s.app.store.appSettings.save(settings)
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let copy = project.main.path
        try await s.step("Choose File › New Shell Tab") {
            try s.user.choose("File", "New Shell Tab", in: window)
        } expect: {
            let tab = try s.found(project.activeTab, "the tab in front")
            try s.check(!tab.isFile, "a terminal tab in front", got: "a file")
        }
        try await openReview(in: window, s: s)
        try await askAboutShownFile(in: window, project: project, s: s)

        try await select(from: "    cache = {}", to: "    return cache", in: window, s: s, expecting: (file, 2...3))
        try await askFromCode(in: window, chip: "\(file):2–3", s: s)
        await s.shot("live-chip", of: window)
        let id = try await send(question, in: window, project: project, messages: 1, s: s)
        try await s.step("Look at what the agent got") {
        } expect: {
            try requireReadOnly(record: record, copy: repo, sessions: nil, s: s)
            let args = try arguments(in: record)
            try ScenarioCheckFailure.requireEqual(value(after: "--session-id", in: args), id, "--session-id")
            try s.check(!args.contains("--resume"), "a new session", got: "--resume")
            let stdin = try String(contentsOf: record.appending(path: "stdin"), encoding: .utf8)
            try ScenarioCheckFailure.requireEqual(
                stdin,
                "\(file):2-3\n```\n    cache = {}\n    return cache\n```\n\n\(question)",
                "the question with its lines"
            )
            try s.check(
                args.contains("--include-partial-messages"),
                "the answer streamed",
                got: args.joined(separator: " ")
            )
        }
        await s.shot("answer", of: window)

        try await s.step("Click \(other):2 in the answer") {
            let page = try answerPage(in: window, s: s)
            let clicked = await page.evaluate(
                "const a = document.querySelector('a[href]:not(.ask-chip)'); if (!a) return false; a.click(); return true",
                [:]
            )
            try s.check(clicked as? Bool == true, "a link in the answer", got: "none")
        } expect: {
            let review = try s.found(s.app.store.reviews?.store(for: project), "the project's review")
            try ScenarioCheckFailure.requireEqual(review.selection?.file.path, other, "the file Review shows")
            let diff = try s.ui.diffView(in: window)
            try s.check(diff.rows.contains { $0.line?.text == "def read():" }, "\(other) in the diff", got: "not yet")
            try ScenarioCheckFailure.requireEqual(diff.pick?.rows.map(\.newNumber), [2], "the line the cursor is on")
        }

        let sessions = try await s.prepare("Claude Code keeps the first question's transcript, as a run with -p does") {
            try writeTranscript(id: id, of: repo, home: s.root.home)
        }
        try await select(from: "def read():", to: "    return 1", in: window, s: s, expecting: (other, 4...5))
        try await askFromCode(in: window, chip: "\(other):4–5", s: s)
        _ = try await send(followUp, in: window, project: project, messages: 2, withCommand: true, s: s)
        try await s.step("Look at what the agent got for the follow-up") {
        } expect: {
            let args = try arguments(in: record)
            try ScenarioCheckFailure.requireEqual(value(after: "--resume", in: args), id, "--resume")
            try s.check(!args.contains("--session-id"), "the same session", got: "--session-id")
            try requireReadOnly(record: record, copy: repo, sessions: sessions, s: s)
            let open = try s.found(project.ask.openConversation(of: copy), "the conversation")
            try ScenarioCheckFailure.requireEqual(open.sessionID, id, "the conversation's session")
            try ScenarioCheckFailure.requireEqual(open.places, [file, other], "the conversation's places")
        }
        await s.shot("follow-up", of: window)

        try await finish(in: window, project: project, id: id, s: s)
        try await lookInSessions(in: window, s: s)
        try await askAboutProject(
            in: window,
            project: project,
            outputs: [repo.appending(path: "x"), sessions.appending(path: "x")],
            first: id,
            s: s
        )
        try await askWithNoClaudeSet(in: window, project: project, s: s)
        try await makeRoom(in: window, project: project, s: s)
    }

    // MARK: - Steps

    /// Opens Review and the diff of ``file``.
    private static func openReview(in window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Press ⌘4 (Review)") {
            try s.user.choose("View", "Review", in: window)
        } expect: {
            _ = try s.ui.changedFileRow(file, in: window)
        }
        try await s.step("Click \(file) in CHANGED FILES") {
            try s.user.press(try s.ui.changedFileRow(file, in: window))
        } expect: {
            let diff = try s.ui.diffView(in: window)
            try s.check(diff.rows.contains { $0.line?.text == "    cache = {}" }, "\(file) in the diff", got: "not yet")
        }
    }

    private static func askAboutShownFile(in window: NSWindow, project: ProjectStore, s: ScenarioContext) async throws {
        func point(of line: String) throws -> NSPoint {
            let diff = try s.ui.diffView(in: window)
            let document = try s.found(try ReviewWideLineScenario.scrollView(of: diff).documentView, "the diff's rows")
            let y = try ReviewWideLineScenario.middle(of: line, in: diff)
            return document.convert(NSPoint(x: document.bounds.width / 3, y: y), to: nil)
        }
        try await s.step("Right-click “return cache” with nothing selected") {
            try s.user.rightClick(at: try point(of: "    return cache"), in: window)
        } expect: {
            _ = try s.ui.menuItem("Ask about file", in: window)
            _ = try s.ui.menuItem("Add note to line 3…", in: window)
            let clears = (try? s.ui.menuItem("Clear selection", in: window)) != nil
            try s.check(!clears, "no Clear selection", got: "one")
        }
        await s.shot("menu-file", of: window)
        try await s.step("Click Ask about file") {
            try s.user.press(try s.ui.menuItem("Ask about file", in: window))
        } expect: {
            let chip = try s.found(try liveChip(in: window, s: s), "the live chip")
            try ScenarioCheckFailure.requireEqual(chip.accessibilityLabel(), file, "the live chip")
        }
        await s.shot("file-chip", of: window)
        try await s.step("Click × of the chip") {
            let chip = try s.found(try liveChip(in: window, s: s), "the live chip")
            let remove = UIProbe.subtree(chip).compactMap { $0 as? ChromeButton }.first
            try s.user.press(try s.found(remove, "the chip's ×"))
        } expect: {
            try s.check(try liveChip(in: window, s: s) == nil, "no live chip", got: "a chip")
        }
        try await s.step("Click “cache = {}”: the cursor moves and the chip stays away") {
            try s.user.drag(at: try point(of: "    cache = {}"), to: try point(of: "    cache = {}"), in: window)
        } expect: {
            let rows = try s.ui.diffView(in: window).pick?.rows.map(\.newNumber)
            try ScenarioCheckFailure.requireEqual(rows, [2], "the line the cursor is on")
            try s.check(try liveChip(in: window, s: s) == nil, "no live chip", got: "a chip")
        }
    }

    private static func liveChip(in window: NSWindow, s: ScenarioContext) throws -> AskLiveChip? {
        UIProbe.subtree(try askPanel(in: window, s: s)).compactMap { $0 as? AskLiveChip }
            .first { !$0.isHiddenOrHasHiddenAncestor }
    }

    /// Drags in the diff from the row of `start` to the row of `end`, which picks the lines.
    static func select(
        from start: String,
        to end: String,
        in window: NSWindow,
        s: ScenarioContext,
        expecting code: (path: String, lines: ClosedRange<Int>)
    ) async throws {
        try await s.step("Drag over “\(start.trimmingCharacters(in: .whitespaces))” to the line below") {
            let diff = try s.ui.diffView(in: window)
            let document = try s.found(try ReviewWideLineScenario.scrollView(of: diff).documentView, "the diff's rows")
            let x = document.bounds.width / 3
            let from = document.convert(
                NSPoint(x: x, y: try ReviewWideLineScenario.middle(of: start, in: diff)),
                to: nil
            )
            let to = document.convert(NSPoint(x: x, y: try ReviewWideLineScenario.middle(of: end, in: diff)), to: nil)
            try s.user.drag(at: from, to: to, in: window)
        } expect: {
            let picked = try s.ui.diffView(in: window).selectedCode
            try ScenarioCheckFailure.requireEqual(picked?.path, code.path, "the selected file")
            try ScenarioCheckFailure.requireEqual(picked?.lines, code.lines, "the selected lines")
        }
    }

    /// Presses ⇧⌘A from the code: the Ask panel shows the selection as its live chip, the keyboard in its field.
    static func askFromCode(in window: NSWindow, chip: String, s: ScenarioContext) async throws {
        try await s.step("Press ⇧⌘A") {
            try s.user.press("A", .command, in: window)
        } expect: {
            let panel = try askPanel(in: window, s: s)
            try s.check(panel.inputHasKeyboard, "the keyboard in the panel's field", got: "\(s.ui.focus(in: window))")
            let live = UIProbe.subtree(panel).compactMap { $0 as? AskLiveChip }
                .first { !$0.isHiddenOrHasHiddenAncestor }
            try ScenarioCheckFailure.requireEqual(
                live?.accessibilityLabel(),
                "Selection · \(chip)",
                "the live chip"
            )
        }
    }

    /// Types `text` in the panel's field and presses ↵, or ⌘↵; returns the session of the conversation once its answer
    /// came.
    private static func send(
        _ text: String,
        in window: NSWindow,
        project: ProjectStore,
        messages: Int,
        answer: String = answer,
        links: Int? = nil,
        withCommand: Bool = false,
        s: ScenarioContext
    ) async throws -> String {
        let copy = project.main.path
        try await s.step("Type “\(text)”") {
            s.user.type(text, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(try field(in: window, s: s).string, text, "the field's text")
        }
        var answered: String?
        try await s.step(withCommand ? "Press ⌘↵" : "Press ↵") {
            if withCommand { try s.user.press("\r", .command, in: window) } else { s.user.type("\n", in: window) }
        } expect: {
            let open = try s.found(project.ask.openConversation(of: copy), "the conversation")
            try ScenarioCheckFailure.requireEqual(open.messages.count, messages, "its messages")
            try ScenarioCheckFailure.requireEqual(open.messages.last?.question, text, "the question")
            try ScenarioCheckFailure.requireEqual(project.ask.answerState(of: open.sessionID), .done, "the answer")
            try s.check(
                open.messages.last?.answer.hasSuffix(answer) == true,
                "the answer “\(answer)”",
                got: open.messages.last?.answer ?? "none"
            )
            try ScenarioCheckFailure.requireEqual(try field(in: window, s: s).string, "", "the field after sending")
            let live = UIProbe.subtree(try askPanel(in: window, s: s)).contains {
                $0 is AskLiveChip && !$0.isHiddenOrHasHiddenAncestor
            }
            try s.check(!live, "no live chip after sending", got: "a chip")
            let page = try answerPage(in: window, s: s)
            let onPage =
                await page.evaluate("return document.querySelectorAll('a[href]:not(.ask-chip)').length", [:]) as? Int
            try ScenarioCheckFailure.requireEqual(onPage, links ?? messages, "the links of the answers on the page")
            answered = open.sessionID
        }
        return try s.found(answered, "the conversation's session")
    }

    /// Finish conversation in the header's `⌄`: the panel shows a new conversation.
    private static func finish(in window: NSWindow, project: ProjectStore, id: String, s: ScenarioContext) async throws
    {
        try await s.step("Click the conversation's title") {
            let title = UIProbe.subtree(try askPanel(in: window, s: s)).compactMap { $0 as? AskTitleButton }.first
            try s.user.press(try s.found(title, "the panel's title"))
        } expect: {
            _ = try s.ui.label("CONVERSATIONS", in: window)
            _ = try s.ui.menuItem("Finish conversation", in: window)
        }
        try await s.step("Click Finish conversation") {
            try s.user.press(try s.ui.menuItem("Finish conversation", in: window))
        } expect: {
            try s.check(project.ask.openConversation(of: project.main.path) == nil, "no open conversation", got: "one")
            try s.check(
                project.ask.conversations.contains { $0.sessionID == id && $0.isFinished },
                "the conversation finished",
                got: "not finished"
            )
            _ = try s.ui.label(emptyTitle, in: window)
        }
    }

    /// Sessions lists the conversation's session, marked `ask` with its files.
    private static func lookInSessions(in window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Press ⌘2 (Sessions)") {
            try s.user.press("2", .command, in: window)
        } expect: {
            let row = try s.ui.drawnRow(question, inListLabeled: "Sessions", in: window)
            try ScenarioCheckFailure.requireEqual(row.value, "ask \(file) · +1 file", "the row's tag")
        }
        await s.shot("sessions", of: window)
    }

    /// With a terminal in front: a question about the project starts a new session; the commands that
    /// write into the copy and into the folder of its session transcripts are refused.
    private static func askAboutProject(
        in window: NSWindow,
        project: ProjectStore,
        outputs: [URL],
        first: String,
        s: ScenarioContext
    ) async throws {
        let record = s.root.url.appending(path: "record", directoryHint: .isDirectory)
        let commands = s.root.url.appending(path: "commands.txt")
        try await s.step("Press ⌘1 (Workspaces)") {
            try s.user.press("1", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.viewState.mode, .workspaces, "the mode")
            let tab = try s.found(project.activeTab, "the tab in front")
            try s.check(tab.isDiff, "the diff still in front", got: project.tabState.title(of: tab))
            _ = try s.ui.reviewTargetChip(in: window)
            _ = try askPanel(in: window, s: s)
        }
        let shell = try s.found(project.openTabs.first { $0.content == .panes }, "the terminal tab")
        try await s.step("Click the terminal's tab") {
            try s.user.press(try s.ui.tab(project.tabState.title(of: shell), in: window))
        } expect: {
            try s.check(project.activeTab === shell, "the terminal tab in front", got: "another tab")
            try s.requireTyping(into: try s.found(shell.orderedPanes.first, "its pane"), in: window)
            _ = try askPanel(in: window, s: s)
            _ = try s.ui.label(emptyTitle, in: window)
        }
        let lines = outputs.map { "git log --output=\(PathKey.plain($0))" }
        try await s.prepare("The agent's Bash tool runs “\(lines.joined(separator: "” and “"))”") {
            try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: commands)
        }
        try await s.step("Press ⇧⌘A") {
            try s.user.press("A", .command, in: window)
        } expect: {
            try s.check(try askPanel(in: window, s: s).inputHasKeyboard, "the keyboard in the field", got: "elsewhere")
            let live = UIProbe.subtree(try askPanel(in: window, s: s)).contains {
                $0 is AskLiveChip && !$0.isHiddenOrHasHiddenAncestor
            }
            try s.check(!live, "no live chip", got: "a chip")
        }
        let id = try await send(projectQuestion, in: window, project: project, messages: 1, s: s)
        try await s.step("Look at what the agent got and did") {
        } expect: {
            try s.check(id != first, "a new conversation", got: "the finished one")
            let args = try arguments(in: record)
            try ScenarioCheckFailure.requireEqual(value(after: "--session-id", in: args), id, "--session-id")
            let stdin = try String(contentsOf: record.appending(path: "stdin"), encoding: .utf8)
            try ScenarioCheckFailure.requireEqual(stdin, projectQuestion, "the question, without code")
            let answer = project.ask.openConversation(of: project.main.path)?.messages.last?.answer ?? ""
            for line in lines {
                try s.check(
                    answer.contains(FakeClaude.commandRefused + line),
                    "“\(FakeClaude.commandRefused)\(line)”",
                    got: answer
                )
            }
            for output in outputs {
                let folder = output.deletingLastPathComponent().path
                try s.check(!s.disk.exists(output), "nothing written in \(folder)", got: "x")
            }
        }
        await s.shot("project-question", of: window)
    }

    /// With no claude in Settings a question runs the claude the launch finds: in a scenario its stand-in, never the
    /// user's own.
    private static func askWithNoClaudeSet(in window: NSWindow, project: ProjectStore, s: ScenarioContext) async throws
    {
        try await s.prepare("No claude set in Settings") {
            var settings = s.app.store.settings
            settings.agentPaths[.claude] = nil
            await s.app.store.appSettings.save(settings)
        }
        let open = try s.found(project.ask.openConversation(of: project.main.path), "the open conversation")
        try await finish(in: window, project: project, id: open.sessionID, s: s)
        _ = try await send(
            projectQuestion,
            in: window,
            project: project,
            messages: 1,
            answer: FakeClaude.reply,
            links: 0,
            s: s
        )
    }

    /// On the narrowest window Ask hides the side panel when it opens and shows it again when it closes; once ⌘B showed
    /// the panel beside Ask and hid it again, closing Ask leaves it hidden.
    private static func makeRoom(in window: NSWindow, project: ProjectStore, s: ScenarioContext) async throws {
        try await s.step("Click Ask in the right rail") {
            try s.user.press(try s.ui.railButton("Ask", in: window))
        } expect: {
            try s.check(!project.viewState.isAskPanelShown, "Ask closed", got: "open")
            _ = try s.ui.reviewTargetChip(in: window)
            try requireSidebar(shown: true, in: window, project: project, s: s)
        }
        try await s.step("Click Changes in the right rail") {
            try s.user.press(try s.ui.railButton("Changes", in: window))
        } expect: {
            try s.check((try? s.ui.reviewTargetChip(in: window)) == nil, "Changes closed", got: "open")
            try requireSidebar(shown: true, in: window, project: project, s: s)
        }
        try await s.step("Narrow the window to its narrowest") {
            var frame = window.frame
            frame.size.width = window.minSize.width
            window.setFrame(frame, display: true)
        } expect: {
            try ScenarioCheckFailure.requireEqual(window.frame.width, window.minSize.width, "the window's width")
            try requireSidebar(shown: true, in: window, project: project, s: s)
            _ = try s.ui.railButton("Ask", in: window)
        }
        try await s.step("Click Ask in the right rail: the side panel makes room") {
            try s.user.press(try s.ui.railButton("Ask", in: window))
        } expect: {
            _ = try askPanel(in: window, s: s)
            try requireSidebar(shown: false, in: window, project: project, s: s)
        }
        await s.shot("ask-hides-sidebar", of: window)
        try await s.step("Click Ask in the right rail: the side panel back") {
            try s.user.press(try s.ui.railButton("Ask", in: window))
        } expect: {
            try s.check(!project.viewState.isAskPanelShown, "Ask closed", got: "open")
            try requireSidebar(shown: true, in: window, project: project, s: s)
        }
        try await s.step("Click Ask in the right rail once more") {
            try s.user.press(try s.ui.railButton("Ask", in: window))
        } expect: {
            _ = try askPanel(in: window, s: s)
            try requireSidebar(shown: false, in: window, project: project, s: s)
        }
        try await s.step("Press ⌘B: the side panel beside Ask") {
            try s.user.press("b", .command, in: window)
        } expect: {
            _ = try askPanel(in: window, s: s)
            try requireSidebar(shown: true, in: window, project: project, s: s)
        }
        try await s.step("Press ⌘B again") {
            try s.user.press("b", .command, in: window)
        } expect: {
            _ = try askPanel(in: window, s: s)
            try requireSidebar(shown: false, in: window, project: project, s: s)
        }
        try await s.step("Click Ask in the right rail: the side panel stays hidden, as ⌘B left it") {
            try s.user.press(try s.ui.railButton("Ask", in: window))
        } expect: {
            try s.check(!project.viewState.isAskPanelShown, "Ask closed", got: "open")
            try requireSidebar(shown: false, in: window, project: project, s: s)
        }
    }

    // MARK: - Probes

    /// Fails unless the side panel is on screen when `shown`, and gone when not.
    private static func requireSidebar(
        shown: Bool,
        in window: NSWindow,
        project: ProjectStore,
        s: ScenarioContext
    ) throws {
        try ScenarioCheckFailure.requireEqual(!project.viewState.isSidebarHidden, shown, "the side panel shown")
        let isOnScreen = s.ui.views(in: window).contains { $0 is SidebarView }
        try ScenarioCheckFailure.requireEqual(isOnScreen, shown, "the side panel on screen")
    }

    /// Fails unless the last run the agent got only reads: the tools, the commands, the sandbox and the instructions;
    /// with `sessions`, the copy's folder of session transcripts beside it, read-only, else none.
    private static func requireReadOnly(record: URL, copy: URL, sessions: URL?, s: ScenarioContext) throws {
        let args = try arguments(in: record)
        try ScenarioCheckFailure.requireEqual(value(after: "--tools", in: args), "Read,Grep,Glob,Bash", "--tools")
        let allowed = args.indices.filter { args[$0] == "--allowedTools" }.map { args[$0 + 1] }
        try ScenarioCheckFailure.requireEqual(
            allowed,
            ["Bash(git blame *)", "Bash(git log *)", "Bash(git show *)"],
            "--allowedTools"
        )
        try ScenarioCheckFailure.requireEqual(
            value(after: "--permission-mode", in: args),
            "dontAsk",
            "--permission-mode"
        )
        try ScenarioCheckFailure.requireEqual(value(after: "--system-prompt-snapshot", in: args), "off", "the snapshot")
        let added = value(after: "--add-dir", in: args)
        if let sessions {
            let added = try s.found(added, "--add-dir")
            try ScenarioCheckFailure.requireEqual(
                PathKey.normalized(added),
                PathKey.normalized(sessions),
                "--add-dir"
            )
        } else {
            try s.check(added == nil, "no --add-dir", got: added ?? "")
        }
        try ScenarioCheckFailure.requireEqual(
            value(after: "--append-system-prompt", in: args),
            ClaudeAskCommand.instructions(sessions: added),
            "the instructions"
        )
        let settings = try JSONDecoder().decode(
            JSONValue.self,
            from: try Data(contentsOf: record.appending(path: "settings"))
        )
        try ScenarioCheckFailure.requireEqual(settings["sandbox"]?["enabled"]?.boolValue, true, "the sandbox")
        let denied = settings["sandbox"]?["filesystem"]?["denyWrite"]?.arrayValue?.compactMap(\.stringValue) ?? []
        try ScenarioCheckFailure.requireEqual(
            denied.map { PathKey.normalized($0) },
            [copy, sessions].compactMap { $0.map(PathKey.normalized) },
            "what commands can't write"
        )
    }

    /// The arguments of the agent's last run, as it wrote them one a line; an argument of several lines is joined
    /// again.
    private static func arguments(in record: URL) throws -> [String] {
        let text = try String(contentsOf: record.appending(path: "args"), encoding: .utf8)
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }
        guard let start = lines.firstIndex(of: "--append-system-prompt"), start + 1 < lines.count else { return lines }
        let end = lines[(start + 1)...].firstIndex { $0.hasPrefix("--") } ?? lines.count
        let multilineInstructions = lines[(start + 1)..<end].joined(separator: "\n")
        return Array(lines[...start]) + [multilineInstructions] + Array(lines[end...])
    }

    private static func value(after flag: String, in args: [String]) -> String? {
        guard let index = args.firstIndex(of: flag), index + 1 < args.count else { return nil }
        return args[index + 1]
    }

    static func askPanel(in window: NSWindow, s: ScenarioContext) throws -> AskPanelView {
        let panel = s.ui.views(in: window).compactMap { $0 as? AskPanelView }.first { !$0.isHiddenOrHasHiddenAncestor }
        return try s.found(panel, "the Ask panel")
    }

    /// The panel's field for the question.
    static func field(in window: NSWindow, s: ScenarioContext) throws -> NSTextView {
        let editor = UIProbe.subtree(try askPanel(in: window, s: s)).compactMap { $0 as? NSTextView }
            .first { $0.accessibilityLabel() == "Question" }
        return try s.found(editor, "the question's field")
    }

    /// The page of the conversation's questions and answers, once loaded.
    static func answerPage(in window: NSWindow, s: ScenarioContext) throws -> MarkdownPreviewView {
        let page = UIProbe.subtree(try askPanel(in: window, s: s)).compactMap { $0 as? MarkdownPreviewView }.first
        let found = try s.found(page, "the conversation's page")
        try s.check(found.isLoaded, "the page loaded", got: "loading")
        return found
    }

    /// Writes the transcript of the conversation's session as Claude Code does for a run with `-p`: the question and
    /// the answer, `sdk-cli` its entry point.
    ///
    /// - Returns: The folder of the copy's transcripts.
    private static func writeTranscript(id: String, of repo: URL, home: URL) throws -> URL {
        let path = PathKey.plain(repo)
        let folder = home.appending(
            path: "claude/projects/\(ProjectFolderName.encode(path))",
            directoryHint: .isDirectory
        )
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let started = Date.now.addingTimeInterval(-120)
        let stamp = { (date: Date) in date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }
        let records: [[String: Any]] = [
            [
                "type": "user", "uuid": "u-\(id)", "parentUuid": NSNull(), "sessionId": id, "timestamp": stamp(started),
                "cwd": path, "entrypoint": "sdk-cli", "gitBranch": "main",
                "message": ["role": "user", "content": question],
            ],
            [
                "type": "assistant", "uuid": "a-\(id)", "parentUuid": "u-\(id)", "sessionId": id,
                "timestamp": stamp(started.addingTimeInterval(30)), "cwd": path, "gitBranch": "main",
                "message": ["role": "assistant", "type": "message", "content": [["type": "text", "text": answer]]],
            ],
        ]
        var file = Data()
        for record in records {
            file.append(try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]))
            file.append(Data("\n".utf8))
        }
        try file.write(to: folder.appending(path: "\(id).jsonl"))
        return folder
    }
}
#endif
