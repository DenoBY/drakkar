import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// The Sessions mode: the project's Claude Code sessions, written as Claude Code writes them, listed under ⌘2.
///
/// A row pressed is selected and its View opens the session; ‹ Sessions goes back to the list, the text filter
/// narrows it, Return opens the one left, and the transcript reads as the session went.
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

    static let scenario = Scenario(
        block: .sessions,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Sessions/",
            "Sources/DrakkarUI/Transcript/",
            "Sources/DrakkarState/Sessions/",
            "Sources/DrakkarUI/Components/DrawnRowElement.swift",
        ),
        summary:
            "Sessions: two Claude Code sessions listed under ⌘2; a row pressed and View open its transcript, "
            + "‹ Sessions goes back; the filter narrows the list, Return opens the one left"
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

        try await s.step("Click the “\(login.prompt)” row") {
            try s.user.press(try s.ui.sessionRow(login.prompt, in: window))
        } expect: {
            let row = try s.ui.sessionRow(login.prompt, in: window)
            try s.check(row.object.isAccessibilitySelected?() == true, "the row selected", got: "not selected")
            let newest = try s.ui.sessionRow(cart.prompt, in: window)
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
        }
        await s.shot("login", of: window)

        try await s.step("Click ‹ Sessions") {
            try s.user.press(try s.ui.sessionButton("Back to sessions (Esc)", in: window))
        } expect: {
            try s.check(s.ui.transcript(in: window) == nil, "the transcript closed", got: "still on screen")
            _ = try s.ui.label("2 of 2", in: window)
            let row = try s.ui.sessionRow(login.prompt, in: window)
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
    }

    /// Writes each session as Claude Code does: `<home>/claude/projects/<encoded path>/<id>.jsonl`, a user
    /// prompt and the assistant's reply, one compact JSON record a line.
    private static func write(_ sessions: [Session], of repo: URL, home: URL) throws {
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
            let assistant: [String: Any] = [
                "type": "assistant", "uuid": "a-\(session.id)", "parentUuid": "u-\(session.id)",
                "sessionId": session.id, "timestamp": stamp(started.addingTimeInterval(60)), "cwd": path,
                "gitBranch": "main",
                "message": [
                    "role": "assistant", "type": "message", "content": [["type": "text", "text": session.reply]],
                ],
            ]
            var file = Data()
            for record in [user, assistant] {
                // Compact, as Claude Code writes: the message counter looks for `"type":"user"` without spaces.
                file.append(try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]))
                file.append(Data("\n".utf8))
            }
            try file.write(to: folder.appending(path: "\(session.id).jsonl"))
        }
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

    /// The row of the Sessions list titled `title`, as VoiceOver reads it.
    func sessionRow(_ title: String, in window: NSWindow) throws(ScenarioCheckFailure) -> AccessibleElement {
        let list = views(in: window).first { $0.accessibilityRole() == .list && $0.accessibilityLabel() == "Sessions" }
        let rows = (list?.accessibilityChildren() ?? []).map { AccessibleElement(object: $0 as AnyObject, depth: 0) }
            .filter { $0.role == .button }
        guard let row = rows.first(where: { $0.name == title }) else {
            throw ScenarioCheckFailure(
                expected: "a “\(title)” row",
                actual: list == nil ? "no Sessions list" : "rows: \(rows.map(\.name).joined(separator: " | "))"
            )
        }
        return row
    }

    /// The transcript of the session on screen.
    func transcript(in window: NSWindow) -> TranscriptView? {
        views(in: window).compactMap { $0 as? TranscriptView }.first
    }
}
