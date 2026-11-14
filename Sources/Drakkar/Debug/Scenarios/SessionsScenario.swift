#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// The Sessions mode: the project's Claude Code sessions, written as Claude Code writes them, listed under ⌘2.
///
/// A row pressed is selected and its View opens the session; ‹ Sessions goes back to the list, the text filter
/// narrows it, Return opens the one left, and the transcript reads as the session went. Its text selects as text
/// does on a Mac: a drag, a double click, ⌘A; ⌘C and the selection's menu copy it, a click or Esc drops it. An
/// edit shows its rows as Review does, folded to the rows from its first change; its code copies without numbers.
/// Its long line scrolls sideways under its numbers and sign, which stay put; find brings a match back right of them.
/// The PROMPTS column opens at its default width, keeps the width its left edge is dragged to in the next session
/// opened, and a double click on the edge puts the default back.
enum SessionsScenario {
    struct Session {
        let id: String
        let prompt: String
        let reply: String
        /// Minutes before the run the session started; it ends a minute later.
        let minutesAgo: Int
    }

    static let login = Session(
        id: "6f1c2a8e-0d4b-4c3e-9a51-1b2c3d4e5f60",
        prompt: "Fix the login bug",
        reply: "Fixed the login bug in auth.py.",
        minutesAgo: 30
    )
    static let cart = Session(
        id: "9a7b6c5d-4e3f-4a1b-8c2d-0e1f2a3b4c5d",
        prompt: "Add the cart page",
        reply: "Added the cart page with a running total.",
        minutesAgo: 20
    )
    /// Words only the reply of ``cart`` has: found in its transcript, the reply is there.
    static let replyWords = "running total"
    /// The file the agent of ``cart`` edits, in the project.
    static let editedFile = "cart.py"
    /// A hunk of `structuredPatch`, as Claude Code records an edit.
    struct EditHunk {
        let oldStart: Int
        let newStart: Int
        let lines: [String]
    }

    /// The edit's line too long for the window, which scrolls sideways; ``ratesWord`` starts its code.
    static let ratesLine =
        "RATES = {"
        + [
            "AT", "BE", "BG", "CY", "CZ", "DE", "DK", "EE", "ES", "FI", "FR", "GR", "HR", "HU", "IE", "IT", "LT",
            "LU", "LV", "MT", "NL", "PL", "PT", "RO", "SE", "SI", "SK",
        ]
        .map { "\"\($0)\": Decimal(\"0.200\")" }.joined(separator: ", ") + "}"
    static let ratesWord = "RATES"
    /// How far the wheel scrolls the long line: well past the start of its code.
    static let scrollBy: CGFloat = 400
    /// How far the left edge of the PROMPTS column is dragged to the left.
    static let promptsDrag: CGFloat = 80
    /// Width of the PROMPTS column until it is dragged, in a window wide enough for it.
    static let promptsDefault = PanelLimits.sessionPromptsWidth(nil, totalWidth: .greatestFiniteMagnitude)

    /// The hunks of that edit: two, 16 unchanged lines apart.
    static let editHunks = [
        EditHunk(
            oldStart: 10,
            newStart: 10,
            lines: [
                " def total(items):",
                "-    return sum(i.price for i in items)",
                "+    subtotal = sum(i.price for i in items)",
                "+    return subtotal + tax(subtotal)",
                " def count(items):",
                "     return len(items)",
            ]
        ),
        EditHunk(
            oldStart: 30,
            newStart: 31,
            lines: ["+" + ratesLine, " def tax(amount):", "-    return 0", "+    return round(amount * RATE)"]
        ),
    ]
    /// The edit as the transcript shows and copies it, folded: five rows from the first change.
    static let foldedEdit = """
        Update(cart.py)
        Updated cart.py with 4 additions and 2 removals
            return sum(i.price for i in items)
            subtotal = sum(i.price for i in items)
            return subtotal + tax(subtotal)
        def count(items):
            return len(items)
        """
    /// The edit unfolded: every row, the strip between the hunks a blank line.
    static let unfoldedEdit = """
        Update(cart.py)
        Updated cart.py with 4 additions and 2 removals
        def total(items):
            return sum(i.price for i in items)
            subtotal = sum(i.price for i in items)
            return subtotal + tax(subtotal)
        def count(items):
            return len(items)

        \(ratesLine)
        def tax(amount):
            return 0
            return round(amount * RATE)
        """

    static let scenario = Scenario(
        block: .sessions,
        covers: ScenarioPaths(
            "Sources/DrakkarModel/Sessions/",
            "Sources/DrakkarModel/Claude/",
            "Sources/DrakkarHost/Claude/",
            "Sources/DrakkarHost/Files/WatchedFileFollower.swift",
            "Sources/DrakkarProtocol/Sessions/",
            "Sources/DrakkarProtocol/Client/HostLiveLines.swift",
            "Sources/DrakkarUI/Sessions/",
            "Sources/DrakkarUI/Transcript/",
            "Sources/DrakkarState/Sessions/",
            "Sources/DrakkarUI/Components/DrawnRowElement.swift",
        ),
        summary:
            "Sessions: two Claude Code sessions listed under ⌘2; a row pressed and View open its transcript, "
            + "‹ Sessions goes back; the filter narrows the list, Return opens the one left; "
            + "the transcript's text selects by drag, double click and ⌘A, and copies by ⌘C and its menu; "
            + "an edit shows Review's rows, folded from its first change, and unfolds with Unfold all; "
            + "its long line scrolls sideways under numbers that stay put; the PROMPTS column keeps the width its "
            + "edge is dragged to in the next session, a double click on the edge puts the default back"
    ) { s in
        let repo = try await s.prepare("Make shop and two Claude Code sessions of it in ~/.claude/projects") {
            let repo = try await s.disk.makeRepository("shop")
            try write([login, cart], of: repo, home: s.root.home)
            return repo
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)

        try await s.step("Press ⌘2 (Sessions)") {
            try s.user.press("2", .command, in: window)
        } expect: {
            try s.check(project.mode == .sessions, "the Sessions mode", got: "\(project.mode)")
            _ = try s.ui.label("2 of 2", in: window)
            // Rows are drawn; the selected one, the newest, carries its buttons.
            _ = try s.ui.sessionButton("View", in: window)
        }
        await s.shot("sessions", of: window)

        try await s.step("Press ↓ right away") {
            s.user.pressInFocus(String(Arrow.down), [], in: window)
        } expect: {
            let row = try s.ui.drawnRow(login.prompt, inListLabeled: "Sessions", in: window)
            try s.check(
                row.object.isAccessibilitySelected?() == true,
                "the next row selected",
                got: "not selected, focus: \(s.ui.focus(in: window))"
            )
        }

        try await s.step("Click the “\(login.prompt)” row") {
            try s.user.press(try s.ui.drawnRow(login.prompt, inListLabeled: "Sessions", in: window))
        } expect: {
            let row = try s.ui.drawnRow(login.prompt, inListLabeled: "Sessions", in: window)
            try s.check(row.object.isAccessibilitySelected?() == true, "the row selected", got: "not selected")
            let newest = try s.ui.drawnRow(cart.prompt, inListLabeled: "Sessions", in: window)
            try s.check(
                newest.object.isAccessibilitySelected?() != true,
                "the newest row no longer selected",
                got: "still selected"
            )
            // The selected row carries the buttons.
            _ = try s.ui.sessionButton("View", in: window)
        }

        try await s.step("Click View") {
            try s.user.press(try s.ui.sessionButton("View", in: window))
        } expect: {
            // The session's title heads its screen: the first prompt, as Claude Code names a session.
            _ = try s.ui.label(login.prompt, in: window)
            try s.check(s.ui.transcript(in: window) != nil, "the transcript on screen", got: s.ui.summary(of: window))
            try ScenarioCheckFailure.requireEqual(
                try promptsWidth(in: window, s: s),
                promptsDefault,
                "the width of the PROMPTS column"
            )
        }
        await s.shot("login", of: window)

        try await s.step("Drag the left edge of the PROMPTS column \(Int(promptsDrag)) to the left") {
            try s.user.drag(
                at: try promptsEdge(in: window, s: s),
                by: NSSize(width: -promptsDrag, height: 0),
                in: window
            )
        } expect: {
            let width = try promptsWidth(in: window, s: s)
            try ScenarioCheckFailure.requireEqual(
                width,
                promptsDefault + promptsDrag,
                "the width of the PROMPTS column"
            )
            let kept = s.app.store.sessionPromptsWidth
            try ScenarioCheckFailure.requireEqual(kept, Double(width), "the width of the PROMPTS column kept")
        }
        await s.shot("prompts-dragged", of: window)

        try await s.step("Click ‹ Sessions") {
            try s.user.press(try s.ui.sessionButton("Back to sessions (Esc)", in: window))
        } expect: {
            try s.check(s.ui.transcript(in: window) == nil, "the transcript closed", got: "still on screen")
            _ = try s.ui.label("2 of 2", in: window)
            let row = try s.ui.drawnRow(login.prompt, inListLabeled: "Sessions", in: window)
            try s.check(row.object.isAccessibilitySelected?() == true, "the row still selected", got: "not selected")
        }

        try await s.step("Press ⌘F and type “cart”") {
            try s.user.press("f", .command, in: window)
            s.user.type("cart", in: window)
        } expect: {
            _ = try s.ui.label("1 of 2", in: window)
            try s.check(window.firstResponder is NSTextView, "the filter focused", got: "\(s.ui.focus(in: window))")
        }
        await s.shot("filtered", of: window)

        try await s.step("Press Return to open the session left") {
            s.user.type("\n", in: window)
        } expect: {
            // The session's title heads its screen: the first prompt, as Claude Code names a session.
            _ = try s.ui.label(cart.prompt, in: window)
            try s.check(s.ui.transcript(in: window) != nil, "the transcript on screen", got: s.ui.summary(of: window))
            // A new screen for this session: the dragged width comes from the app, not from the last screen.
            try ScenarioCheckFailure.requireEqual(
                try promptsWidth(in: window, s: s),
                promptsDefault + promptsDrag,
                "the width of the PROMPTS column"
            )
        }

        try await s.step("Double-click the left edge of the PROMPTS column") {
            try s.user.doubleClick(at: try promptsEdge(in: window, s: s), in: window)
        } expect: {
            let width = try promptsWidth(in: window, s: s)
            try ScenarioCheckFailure.requireEqual(width, promptsDefault, "the width of the PROMPTS column")
            try s.check(s.app.store.sessionPromptsWidth == nil, "no width of the PROMPTS column kept", got: "one kept")
        }

        try await s.step("Press ⌘F in the transcript and type “\(replyWords)”") {
            try s.user.press("f", .command, in: window)
            s.user.type(replyWords, in: window)
        } expect: {
            let transcript = try s.found(s.ui.transcript(in: window), "the transcript")
            try ScenarioCheckFailure.requireEqual(transcript.promptCount, 1, "prompts in the transcript")
            try ScenarioCheckFailure.requireEqual(transcript.matchCount, 1, "matches of “\(replyWords)”")
            _ = try s.ui.label("1 of 1", in: window)
        }
        await s.shot("transcript", of: window)
        try await selectAndCopy(in: window, s: s)
    }

    /// Selects the transcript's text as a reader does and copies it, into a pasteboard of the scenario's own.
    private static func selectAndCopy(in window: NSWindow, s: ScenarioContext) async throws {
        let transcript = try s.found(s.ui.transcript(in: window), "the transcript")
        // A pasteboard of its own: copies leave the user's clipboard alone.
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("dev.drakkar.scenarios.sessions"))
        pasteboard.clearContents()
        defer { pasteboard.releaseGlobally() }
        transcript.pasteboard = pasteboard
        let copied = { pasteboard.string(forType: .string) ?? "" }
        let words = try s.found(transcript.rect(ofMatch: 0), "where “\(replyWords)” is drawn")
        let wordsStart = transcript.convert(NSPoint(x: words.minX + 1, y: words.midY), to: nil)
        let lastWord = transcript.convert(NSPoint(x: words.maxX - 1, y: words.midY), to: nil)

        try await s.step("Drag across “\(replyWords)” in the transcript") {
            try s.user.drag(at: wordsStart, by: NSSize(width: words.width - 2, height: 0), in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(transcript.selectedText, replyWords, "the selected text")
            try s.check(window.firstResponder === transcript, "the transcript focused", got: s.ui.focus(in: window))
        }
        await s.shot("selection", of: window)

        try await s.step("Press ⌘C") {
            try s.user.press("c", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(copied(), replyWords, "the copied text")
        }

        try await s.step("Double-click “total”") {
            try s.user.doubleClick(at: lastWord, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(transcript.selectedText, "total", "the selected text")
        }

        try await s.step("Click the transcript") {
            try s.user.click(at: lastWord, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(transcript.selectedText, "", "the selected text")
        }

        // The prompt card's `>`, its time and the answer's `⏺` are not text, nor are the edit's numbers and signs.
        let whole = [cart.prompt, foldedEdit, cart.reply].joined(separator: "\n\n")
        try await s.step("Press ⌘A, then ⌘C") {
            try s.user.press("a", .command, in: window)
            try s.user.press("c", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(transcript.selectedText, whole, "the selected text")
            try ScenarioCheckFailure.requireEqual(copied(), whole, "the copied text")
        }

        try await s.step("Right-click the selection") {
            pasteboard.clearContents()
            try s.user.rightClick(transcript)
        } expect: {
            _ = try s.ui.menuItem("Copy", in: window)
        }

        try await s.step("Choose Copy") {
            try s.user.press(try s.ui.menuItem("Copy", in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(copied(), whole, "the copied text")
            try s.check(window.firstResponder === transcript, "the transcript focused", got: s.ui.focus(in: window))
        }

        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(transcript.selectedText, "", "the selected text")
            // Esc with a selection only drops it; the session stays open.
            try s.check(s.ui.transcript(in: window) === transcript, "the transcript on screen", got: "closed")
        }

        try await s.step("Click Unfold all") {
            try s.user.press(try s.ui.sessionButton("Unfold all", in: window))
        } expect: {
            try s.check(transcript.isAllExpanded, "the edit unfolded", got: "folded")
            _ = try s.ui.sessionButton("Fold all", in: window)
        }
        await s.shot("edit", of: window)

        let unfolded = [cart.prompt, unfoldedEdit, cart.reply].joined(separator: "\n\n")
        try await s.step("Press ⌘A, then ⌘C") {
            try s.user.press("a", .command, in: window)
            try s.user.press("c", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(copied(), unfolded, "the copied text")
        }
        try await scrollSideways(transcript, in: window, s: s)
    }

    /// Scrolls the edit's long line sideways with the wheel: its numbers and sign stay put, its code moves
    /// under them; find brings its match back right of them.
    private static func scrollSideways(_ transcript: TranscriptView, in window: NSWindow, s: ScenarioContext)
        async throws
    {
        // Where the long line's code starts, and the numbers and sign left of it as drawn before scrolling.
        var codeStart = NSRect.zero
        var numbers: Data?
        let numbersRect = {
            NSRect(x: 0, y: codeStart.minY, width: codeStart.minX.rounded(.down), height: codeStart.height)
        }
        try await s.step("Press ⌘F and type “\(ratesWord)”") {
            try s.user.press("f", .command, in: window)
            s.user.type(ratesWord, in: window)
        } expect: {
            // The matches of the search before stand until the new ones arrive.
            try s.check(!transcript.isSearching, "the search done", got: "under way")
            try ScenarioCheckFailure.requireEqual(transcript.matchCount, 1, "matches of “\(ratesWord)”")
            codeStart = try s.found(transcript.rect(ofMatch: 0), "where “\(ratesWord)” is drawn")
            numbers = pixels(of: transcript, in: numbersRect())
        }

        try await s.step("Scroll the long line of the edit sideways") {
            let point = transcript.convert(NSPoint(x: codeStart.maxX + 100, y: codeStart.midY), to: nil)
            try s.user.scroll(at: point, by: NSSize(width: scrollBy, height: 0), in: window)
        } expect: {
            let shown = try s.found(transcript.rect(ofMatch: 0), "where “\(ratesWord)” is drawn")
            // The wheel's points are not the view's: the system scales them.
            try s.check(
                codeStart.minX - shown.minX > 50,
                "the code scrolled sideways, its start under the numbers",
                got: "scrolled \(codeStart.minX - shown.minX) points"
            )
            try s.check(
                numbers != nil && pixels(of: transcript, in: numbersRect()) == numbers,
                "the line numbers and sign where they were",
                got: "drawn otherwise"
            )
        }
        await s.shot("edit-scrolled", of: window)

        try await s.step("Press Return to show the match") {
            s.user.type("\n", in: window)
        } expect: {
            let shown = try s.found(transcript.rect(ofMatch: 0), "where “\(ratesWord)” is drawn")
            try s.check(
                abs(shown.minX - codeStart.minX) < 1,
                "“\(ratesWord)” right of the numbers, at \(codeStart.minX)",
                got: "at \(shown.minX)"
            )
            try s.check(
                pixels(of: transcript, in: numbersRect()) == numbers,
                "the line numbers and sign where they were",
                got: "drawn otherwise"
            )
        }
    }

    /// What `view` draws in `rect` of itself, to compare with what it drew there before.
    private static func pixels(of view: NSView, in rect: NSRect) -> Data? {
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: rect), let data = bitmap.bitmapData else {
            return nil
        }
        view.cacheDisplay(in: rect, to: bitmap)
        return Data(bytes: data, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
    }

    /// Writes each session as Claude Code does: `<home>/claude/projects/<encoded path>/<id>.jsonl`, a user
    /// prompt, for ``cart`` the edit its agent made, and the assistant's reply, one compact JSON record a line.
    static func write(_ sessions: [Session], of repo: URL, home: URL) throws {
        // As git and Claude Code spell it, /private/var and all, without the trailing slash.
        var path = repo.path(percentEncoded: false)
        if path.count > 1, path.hasSuffix("/") { path.removeLast() }
        let folder = home.appending(
            path: "claude/projects/\(ProjectFolderName.encode(path))",
            directoryHint: .isDirectory
        )
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for session in sessions {
            let started = Date.now.addingTimeInterval(-60 * Double(session.minutesAgo))
            let user: [String: Any] = [
                "type": "user", "uuid": "u-\(session.id)", "parentUuid": NSNull(), "sessionId": session.id,
                "timestamp": stamp(started), "cwd": path, "entrypoint": "cli",
                "gitBranch": "main", "message": ["role": "user", "content": session.prompt],
            ]
            var records = [user]
            if session.id == cart.id {
                records += editRecords(of: session, in: path, at: started)
            }
            records.append([
                "type": "assistant", "uuid": "a-\(session.id)", "parentUuid": records.last?["uuid"] ?? NSNull(),
                "sessionId": session.id, "timestamp": stamp(started.addingTimeInterval(60)), "cwd": path,
                "gitBranch": "main",
                "message": [
                    "role": "assistant", "type": "message", "content": [["type": "text", "text": session.reply]],
                ],
            ])
            var file = Data()
            for record in records {
                // Compact, as Claude Code writes: the message counter looks for `"type":"user"` without spaces.
                file.append(try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]))
                file.append(Data("\n".utf8))
            }
            try file.write(to: folder.appending(path: "\(session.id).jsonl"))
        }
    }

    /// The `Edit` call of ``editedFile`` after the prompt of `session` and its result with ``editHunks``.
    private static func editRecords(of session: Session, in path: String, at started: Date) -> [[String: Any]] {
        let file = path + "/" + editedFile
        let hunks: [[String: Any]] = editHunks.map { hunk in
            [
                "oldStart": hunk.oldStart, "oldLines": hunk.lines.count { !$0.hasPrefix("+") },
                "newStart": hunk.newStart, "newLines": hunk.lines.count { !$0.hasPrefix("-") }, "lines": hunk.lines,
            ]
        }
        let call: [String: Any] = [
            "type": "assistant", "uuid": "e-\(session.id)", "parentUuid": "u-\(session.id)",
            "sessionId": session.id, "timestamp": stamp(started.addingTimeInterval(20)), "cwd": path,
            "gitBranch": "main",
            "message": [
                "role": "assistant", "type": "message",
                "content": [
                    [
                        "type": "tool_use", "id": "toolu-\(session.id)", "name": "Edit",
                        "input": [
                            "file_path": file, "old_string": "return 0", "new_string": "return round(amount * RATE)",
                        ],
                    ]
                ],
            ],
        ]
        let result: [String: Any] = [
            "type": "user", "uuid": "r-\(session.id)", "parentUuid": "e-\(session.id)", "sessionId": session.id,
            "timestamp": stamp(started.addingTimeInterval(30)), "cwd": path, "gitBranch": "main",
            "message": [
                "role": "user",
                "content": [
                    [
                        "type": "tool_result", "tool_use_id": "toolu-\(session.id)",
                        "content": "The file \(file) has been updated successfully.",
                    ]
                ],
            ],
            "toolUseResult": ["filePath": file, "structuredPatch": hunks, "userModified": false, "replaceAll": false],
        ]
        return [call, result]
    }

    /// Width of the PROMPTS column: the session's screen right of the transcript.
    private static func promptsWidth(in window: NSWindow, s: ScenarioContext) throws -> CGFloat {
        let transcript = try s.found(s.ui.transcript(in: window), "the transcript")
        let screen = try s.found(transcript.superview, "the session's screen")
        return screen.bounds.width - transcript.frame.maxX
    }

    /// The middle of the left edge of the PROMPTS column, in the window.
    private static func promptsEdge(in window: NSWindow, s: ScenarioContext) throws -> NSPoint {
        let transcript = try s.found(s.ui.transcript(in: window), "the transcript")
        let edge = try s.found(
            transcript.superview?.subviews.compactMap { $0 as? DividerHandle }.first { !$0.isHidden },
            "the left edge of the PROMPTS column"
        )
        return edge.convert(NSPoint(x: edge.bounds.midX, y: edge.bounds.midY), to: nil)
    }

    /// A record's time as Claude Code writes it: `2026-10-18T10:00:00.000Z`.
    private static func stamp(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }
}

extension UIProbe {
    /// A button of the Sessions mode titled `title`, such as `View` on the selected row.
    func sessionButton(_ title: String, in window: NSWindow) throws(ScenarioCheckFailure) -> NSView {
        let found = views(in: window).first { view in
            view is NSControl && view.accessibilityRole() == .button && view.accessibilityLabel() == title
        }
        guard let found else {
            throw ScenarioCheckFailure(expected: "a “\(title)” button", actual: summary(of: window))
        }
        return found
    }

    /// The transcript of the session on screen.
    func transcript(in window: NSWindow) -> TranscriptView? {
        views(in: window).compactMap { $0 as? TranscriptView }.first
    }
}
#endif
