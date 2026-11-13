import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// The details of a commit picked in the Git log: its whole message under its files, the subject once, the
/// lines of a paragraph joined, list items and trailers each on a line of their own; then the hash, the
/// author with the email, the date and the branches that hold it.
///
/// The commit sits on `feature/receipts` with `release` pointing at it and one commit above it, while `main`,
/// checked out, stays behind: two branches hold it and HEAD does not.
enum GitLogDetailsScenario {
    static let feature = "feature/receipts"
    static let release = "release"
    static let subject = "Keep only the last four digits of a saved card"
    static let paragraph = [
        "The receipt printed the whole number of a saved card when the payment",
        "step reused it; it now prints the last four digits only.",
    ]
    static let items = ["- Mask the number before the receipt is drawn", "- Keep the whole number out of the logs"]
    static let trailers = ["Reviewed-by: Ann Lee <ann@drakkar.dev>", "Refs: PAY-112"]
    static let author = "Ann Lee <ann@drakkar.dev>"
    /// When it was written, in the Mac's time zone, and how the details print it.
    static let date = (git: "2026-03-14 09:26:00", shown: "on 14.03.26 at 09:26")
    static let newer = "Print the receipt in the shop's font"

    static let scenario = Scenario(
        block: .git,
        covers: ScenarioPaths(
            "Sources/DrakkarModel/Git/",
            "Sources/DrakkarUI/Git/GitLogPanel.swift",
            "Sources/DrakkarUI/Git/GitLogTable.swift",
            "Sources/DrakkarUI/Git/GitViews.swift",
            "Sources/DrakkarUI/Components/DrawnRowElement.swift",
            "Sources/DrakkarState/Git/GitLogStore.swift",
            "Sources/DrakkarHost/Git/CLIGitClient+Details.swift",
        ).adding(Scenarios.hostGit),
        summary:
            "Git log details: a picked commit shows its body without the subject, paragraphs joined, lists and "
            + "trailers on their own lines, hash, author with email, date and In 2 branches"
    ) { s in
        let (repo, hash) = try await s.prepare(
            "Make shop: a commit with a long message on \(feature) and \(release), one above it, main checked out"
        ) {
            let repo = try await s.disk.makeGitRepository("shop")
            _ = try await s.disk.git(["checkout", "-q", "-b", feature], in: repo)
            try s.disk.write("Card •••• 4242\n", to: "receipt.txt", in: repo)
            _ = try await s.disk.git(["add", "-A"], in: repo)
            _ = try await s.disk.git(
                ["commit", "-q", "--author=\(author)", "--date=\(date.git)", "-F", "-"],
                in: repo,
                input: Data(message.utf8)
            )
            let hash = try await s.disk.hash(in: repo)
            _ = try await s.disk.git(["branch", release], in: repo)
            try await s.disk.commit(newer, writing: ["receipt.txt": "Card •••• 4242 in Geist\n"], in: repo)
            _ = try await s.disk.git(["checkout", "-q", "main"], in: repo)
            return (repo, hash)
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)

        try await s.step("Press ⌘9 (Git Log)") {
            try s.user.press("9", .command, in: window)
        } expect: {
            try s.check(project.isGitLogOpen, "the Git log open", got: "closed")
            let rows = try commits(in: window, s: s)
            try ScenarioCheckFailure.requireEqual(rows.map(\.name), [newer, subject, "Start shop"], "the commits")
            try s.check(rows.first?.isSelected == true, "the newest commit selected", got: names(rows))
            let heights = try treeRowHeights(in: window, s: s)
            // The height at Interface font size 13, the default.
            try s.check(
                !heights.isEmpty && heights.allSatisfy { $0 == 24 },
                "the branch tree's rows 24 tall",
                got: heights.map { "\($0)" }.joined(separator: ", ")
            )
        }

        try await s.step("Click the commit “\(subject)”") {
            try s.user.press(try s.ui.drawnRow(subject, inListLabeled: "Commits", in: window))
        } expect: {
            let rows = try commits(in: window, s: s)
            try s.check(rows.first { $0.name == subject }?.isSelected == true, "the commit selected", got: names(rows))
            let text = try messageText(in: window, s: s)
            let lines = text.components(separatedBy: "\n")
            try s.check(
                text.components(separatedBy: subject).count == 2,
                "the subject once, not again at the start of the body",
                got: text
            )
            let joined = paragraph.joined(separator: " ")
            try s.check(lines.contains(joined), "the paragraph's lines joined into one: \(joined)", got: text)
            for line in items + trailers {
                try s.check(lines.contains(line), "“\(line)” on a line of its own", got: text)
            }
        }
        await s.shot("commit-message", of: window)

        try await s.step("Scroll the commit's message to its end") {
            let text = try messageLabel(in: window, s: s)
            let middle = text.convert(NSPoint(x: text.bounds.midX, y: text.visibleRect.midY), to: nil)
            try s.user.scroll(at: middle, by: NSSize(width: 0, height: 1000), in: window)
        } expect: {
            let branches = try branchesLine(in: window, s: s)
            try UIProbe.requireWhole(branches, "the branches line")
            let value = plain(branches.accessibilityValue() as? String ?? "")
            let lead = "In 2 branches: "
            try s.check(value.hasPrefix(lead), "the line reading “\(lead)…”", got: value)
            let listed = value.dropFirst(lead.count).components(separatedBy: ", ")
            try s.check(
                Set(listed) == [feature, release] && listed.count == 2,
                "\(feature) and \(release), without HEAD: main is checked out and does not hold it",
                got: value
            )
        }
        await s.shot("commit-details", of: window)

        // The message's part of the column is short: the two lines of the hash, author and date and the
        // branches line under them do not fit at once.
        try await s.step("Scroll the commit's message up a little") {
            let meta = try metaLabel(of: hash, in: window, s: s)
            let hidden = meta.visibleRect.minY - meta.bounds.minY
            let text = try messageLabel(in: window, s: s)
            let middle = text.convert(NSPoint(x: text.bounds.midX, y: text.visibleRect.midY), to: nil)
            try s.user.scroll(at: middle, by: NSSize(width: 0, height: -(hidden.rounded(.up) + 4)), in: window)
        } expect: {
            let meta = try metaLabel(of: hash, in: window, s: s)
            try UIProbe.requireWhole(meta, "the hash, author and date")
            try ScenarioCheckFailure.requireEqual(
                plain(meta.stringValue),
                "\(GitText.short(hash)) \(author) \(date.shown)",
                "the hash, author and date"
            )
        }
    }

    /// The commit's message as `git commit -F` takes it.
    private static var message: String {
        ([subject, paragraph.joined(separator: "\n"), items.joined(separator: "\n"), trailers.joined(separator: "\n")])
            .joined(separator: "\n\n") + "\n"
    }

    /// The rows of the log, as VoiceOver reads them.
    private static func commits(in window: NSWindow, s: ScenarioContext) throws -> [AccessibleElement] {
        try s.found(s.ui.drawnRows(inListLabeled: "Commits", in: window), "the log's commits")
    }

    /// Heights of the rows of the branch tree on screen.
    private static func treeRowHeights(in window: NSWindow, s: ScenarioContext) throws -> [CGFloat] {
        let tree = try s.found(s.ui.views(in: window).lazy.compactMap { $0 as? BranchTree }.first, "the branch tree")
        return tree.subviews.filter(UIProbe.isOnScreen).map(\.frame.height)
    }

    /// The text of the details that starts with the subject: the message.
    private static func messageLabel(in window: NSWindow, s: ScenarioContext) throws -> NSTextField {
        try s.found(
            s.ui.views(in: window).lazy.compactMap { $0 as? NSTextField }.first { $0.stringValue.hasPrefix(subject) },
            "the commit's message in the details"
        )
    }

    private static func messageText(in window: NSWindow, s: ScenarioContext) throws -> String {
        try messageLabel(in: window, s: s).stringValue
    }

    /// The line under the message that starts with the short hash of `hash`.
    private static func metaLabel(of hash: String, in window: NSWindow, s: ScenarioContext) throws -> NSTextField {
        try s.found(
            s.ui.views(in: window).lazy.compactMap { $0 as? NSTextField }.first {
                $0.stringValue.hasPrefix(GitText.short(hash) + " ")
            },
            "the hash, author and date of \(GitText.short(hash))"
        )
    }

    /// The `In N branches: …` line, drawn by itself; VoiceOver reads its text as its value.
    private static func branchesLine(in window: NSWindow, s: ScenarioContext) throws -> NSView {
        try s.found(
            s.ui.views(in: window).first { view in
                view.accessibilityRole() == .staticText
                    && (view.accessibilityValue() as? String)?.hasPrefix("In ") == true
            },
            "the In … branches line"
        )
    }

    /// `text` with its no-break spaces as plain ones.
    private static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{A0}", with: " ")
    }

    private static func names(_ rows: [AccessibleElement]) -> String {
        rows.map { $0.isSelected ? "[\($0.name)]" : $0.name }.joined(separator: " | ")
    }
}
