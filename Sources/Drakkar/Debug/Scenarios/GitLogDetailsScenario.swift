#if DEBUG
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
    /// main's own change: a line added to the README the repository starts with.
    static let readme = (path: "README.md", text: "# shop\nPrint receipts\n")

    static let scenario = Scenario(
        block: .git,
        covers: ScenarioPaths(
            "Sources/DrakkarModel/Git/",
            "Sources/DrakkarUI/Git/GitLogPanel.swift",
            "Sources/DrakkarState/Git/GitLogPanelState.swift",
            "Sources/DrakkarUI/Git/CommitFileMenu.swift",
            "Sources/DrakkarUI/Git/GitCommitMessage.swift",
            "Sources/DrakkarUI/Git/GitCommitDetails.swift",
            "Sources/DrakkarUI/Git/GitLogMetrics.swift",
            "Sources/DrakkarUI/Git/GitLogTable.swift",
            "Sources/DrakkarUI/Git/GitViews.swift",
            "Sources/DrakkarUI/Components/DrawnRowElement.swift",
            "Sources/DrakkarState/Git/GitLogStore.swift",
            "Sources/DrakkarHost/Git/CLIGitClient+Details.swift",
            "Sources/DrakkarState/Review/ReviewStore+Commit.swift",
            "Sources/DrakkarUI/Review/ReviewCommitChip.swift",
            "Sources/DrakkarUI/Review/ReviewParts.swift",
            "Sources/DrakkarUI/Workspaces/WorkspacesSidebar.swift",
            "Sources/DrakkarUI/Workspaces/SidebarParts.swift",
            "Sources/DrakkarUI/Workspaces/WorkspacesSidebar+Menus.swift",
            "Sources/DrakkarUI/Git/CommitDiffTabView.swift",
            "Sources/DrakkarUI/Git/CommitDiffHeaderFit.swift",
            "Sources/DrakkarUI/Git/GitFeature.swift",
            "Sources/DrakkarState/Git/CommitFileTab.swift",
            "Sources/DrakkarState/Git/CommitFileDiff.swift",
        ).adding(Scenarios.hostGit),
        summary:
            "Git log details: a picked commit shows its body without the subject, paragraphs joined, lists and "
            + "trailers on their own lines, hash, author with email, date and In 2 branches; a click on its file opens "
            + "the file's diff in a preview tab at the end of the strip, its hash beside the name; the file of another "
            + "commit takes that tab, a double click keeps it, Changes staying on main's changes all the while; the "
            + "commit's row menu opens it in Changes with the commit chip, × brings main's changes back, a double-click opens "
            + "another; "
            + "Review of the YOUR BRANCH row's menu then shows main's own changes without the chip"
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
            try s.check(project.viewState.isGitLogOpen, "the Git log open", got: "closed")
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
        try await openFileTab(hash, project: project, window: window, s: s)
        try await openInReview(hash, project: project, window: window, s: s)
    }

    /// A click on a file of the commit opens its diff at the commit in a preview tab at the end of the strip, the hash
    /// beside its name.
    ///
    /// The window stays in Workspaces with the Git log open; the same click again brings that tab forward, no second
    /// one. The same file of another commit takes the tab, a double click keeps it, and the next one
    /// opens beside it; the Changes panel shows main's own changes all the while.
    private static func openFileTab(
        _ hash: String,
        project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        var tab: TabModel?
        try await s.step("Click receipt.txt in the commit's files", within: .seconds(20)) {
            try s.user.press(try logFileRow("receipt.txt", in: window, s: s))
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.viewState.mode, .workspaces, "the mode")
            try s.check(project.viewState.isGitLogOpen, "the Git log still open", got: "closed")
            let active = try s.found(project.activeTab, "the tab in front")
            try ScenarioCheckFailure.requireEqual(
                active.commitFile?.path,
                "receipt.txt",
                "the file of the tab in front"
            )
            try ScenarioCheckFailure.requireEqual(active.commitFile?.hash, hash, "the commit of the tab")
            try s.check(project.openTabs.last === active, "the tab last in the strip", got: "another place")
            try ScenarioCheckFailure.requireEqual(project.tabState.title(of: active), "receipt.txt", "the tab's title")
            try requireCommitTab(hash, isPreview: true, in: window, s: s)
            let diff = try shownDiff(in: window, s: s)
            try s.check(diff.rows.contains { $0.line?.kind == .added }, "added lines in the diff", got: "none")
            try s.check(
                UIProbe.isOnScreen(try s.ui.label("Open commit in Review", in: window)),
                "Open commit in Review in the tab's header",
                got: "off screen"
            )
            tab = active
        }
        await s.shot("commit-file-tab", of: window)

        let count = project.openTabs.count
        try await s.step("Click receipt.txt again") {
            try s.user.press(try logFileRow("receipt.txt", in: window, s: s))
        } expect: {
            try s.check(project.activeTab === tab, "the same tab in front", got: "another tab")
            try ScenarioCheckFailure.requireEqual(project.openTabs.count, count, "the tabs in the strip")
        }
        try await otherCommitFile(hash, tab: try s.found(tab, "the file's tab"), project: project, window: window, s: s)
    }

    private static func otherCommitFile(
        _ hash: String,
        tab: TabModel,
        project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let review = try s.found(s.app.store.reviews?.store(for: project), "the project's review")
        let count = project.openTabs.count
        let above = try await s.disk.hash(of: feature, in: project.main.path)
        try await s.prepare("Add a line to \(readme.path) in main, uncommitted") {
            try s.disk.write(readme.text, to: readme.path, in: project.main.path)
        }
        try await s.step("Choose View › Review") {
            try s.user.choose("View", "Review", in: window)
        } expect: {
            try requireMainChanges(review, project: project, in: window, s: s)
            try s.check(project.activeTab === tab, "the commit's file still in front", got: "another tab")
        }
        try await s.step("Click the commit “\(newer)”") {
            try s.user.press(try s.ui.drawnRow(newer, inListLabeled: "Commits", in: window))
        } expect: {
            _ = try metaLabel(of: above, in: window, s: s)
            _ = try logFileRow("receipt.txt", in: window, s: s)
        }
        try await s.step("Click receipt.txt in its files", within: .seconds(20)) {
            try s.user.press(try logFileRow("receipt.txt", in: window, s: s))
        } expect: {
            try s.check(project.activeTab === tab, "the same tab in front", got: "another tab")
            try ScenarioCheckFailure.requireEqual(tab.commitFile?.hash, above, "the commit of the tab")
            try ScenarioCheckFailure.requireEqual(project.openTabs.count, count, "the tabs in the strip")
            try requireCommitTab(above, isPreview: true, in: window, s: s)
            try requireMainChanges(review, project: project, in: window, s: s)
        }
        await s.shot("commit-file-beside-changes", of: window)
        try await s.step("Double-click receipt.txt: its tab stays") {
            let row = try logFileRow("receipt.txt", in: window, s: s)
            try s.user.doubleClick(at: try UIProbe.spot(of: row), in: window)
        } expect: {
            try s.check(!tab.isPreview, "the tab kept", got: "a preview")
            try requireCommitTab(above, isPreview: false, in: window, s: s)
        }
        try await s.step("Click the commit “\(subject)”") {
            try s.user.press(try s.ui.drawnRow(subject, inListLabeled: "Commits", in: window))
        } expect: {
            _ = try metaLabel(of: hash, in: window, s: s)
            _ = try logFileRow("receipt.txt", in: window, s: s)
        }
        try await s.step("Click receipt.txt: a new tab beside the kept one", within: .seconds(20)) {
            try s.user.press(try logFileRow("receipt.txt", in: window, s: s))
        } expect: {
            let active = try s.found(project.activeTab, "the tab in front")
            try s.check(active !== tab && active.isPreview, "another tab, a preview", got: "the kept one")
            try ScenarioCheckFailure.requireEqual(active.commitFile?.hash, hash, "the commit of the tab")
            try ScenarioCheckFailure.requireEqual(tab.commitFile?.hash, above, "the commit of the kept tab")
            try ScenarioCheckFailure.requireEqual(project.openTabs.count, count + 1, "the tabs in the strip")
            // The diff takes the keyboard once it is read, which closes a menu opened before.
            let diff = try shownDiff(in: window, s: s)
            try s.check(diff.hasKeyboard, "the diff with the keyboard", got: s.ui.focus(in: window))
            try requireMainChanges(review, project: project, in: window, s: s)
        }
    }

    /// Fails unless the selected tab names receipt.txt with the short `hash` beside it, in italics while a preview.
    private static func requireCommitTab(
        _ hash: String,
        isPreview: Bool,
        in window: NSWindow,
        s: ScenarioContext
    ) throws {
        let tab = try s.found(
            try s.ui.tabStrip(in: window).tabs.first { $0.isAccessibilitySelected() },
            "the selected tab"
        )
        try ScenarioCheckFailure.requireEqual(
            tab.accessibilityLabel(),
            "receipt.txt \(GitText.short(hash))",
            "the selected tab"
        )
        try ScenarioCheckFailure.requireEqual(s.ui.isPreview(tab), isPreview, "its name in italics")
    }

    /// Fails unless the Changes panel shows main's own changes, no commit.
    private static func requireMainChanges(
        _ review: ReviewStore,
        project: ProjectStore,
        in window: NSWindow,
        s: ScenarioContext
    ) throws {
        try s.check(project.viewState.isChangesPanelShown, "the Changes panel", got: "hidden")
        try s.check(review.target === project.main, "Changes of main", got: review.target?.name ?? "none")
        try s.check(review.shownCommit == nil, "main's own changes", got: "a commit")
        try ScenarioCheckFailure.requireEqual(review.files.map(\.path), [readme.path], "CHANGED FILES")
        let lists = s.ui.views(in: window).compactMap { $0 as? ReviewFileList }
        let rows = lists.flatMap { s.ui.changedFileRows(in: window, inside: $0) }.map(\.name)
        try ScenarioCheckFailure.requireEqual(rows, ["\(readme.path) · modified"], "the rows of CHANGED FILES")
    }

    /// The commit's row menu opens it in the Changes panel of main, which it is not part of; the chip names it, the Git
    /// log and the tab in front stay, × brings main's own changes back; a double-click opens the newer commit.
    private static func openInReview(
        _ hash: String,
        project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let review = try s.found(s.app.store.reviews?.store(for: project), "the project's review")
        let front = project.activeTabID
        try await s.step("Right-click the commit “\(subject)”") {
            try s.user.rightClick(at: try rowPoint(subject, in: window, s: s), in: window)
        } expect: {
            _ = try s.ui.menuItem("Open in Review", in: window)
            _ = try s.ui.menuItem("Copy hash", in: window)
        }
        try await s.step("Choose Open in Review", within: .seconds(20)) {
            try s.user.press(try s.ui.menuItem("Open in Review", in: window))
        } expect: {
            try s.check(project.viewState.isChangesPanelShown, "the Changes panel", got: "hidden")
            try s.check(project.viewState.isGitLogOpen, "the Git log still open", got: "closed")
            try ScenarioCheckFailure.requireEqual(review.shownCommit?.hash, hash, "the commit Review shows")
            try s.check(review.target === project.main, "Review of main, the copy in front", got: "another copy")
            try ScenarioCheckFailure.requireEqual(review.files.map(\.path), ["receipt.txt"], "CHANGED FILES")
            try ScenarioCheckFailure.requireEqual(project.activeTabID, front, "the tab in front")
            _ = try closeButton(in: window, s: s)
            // Read-only, without notes: no footer.
            try s.check(!review.showsFooter, "no footer", got: "a footer")
        }
        await s.shot("commit-in-review", of: window)

        let tabs = project.openTabs.count
        try await s.step("Click receipt.txt in CHANGED FILES of the commit") {
            let list = try s.found(
                s.ui.views(in: window).lazy.compactMap { $0 as? ReviewFileList }.first,
                "CHANGED FILES"
            )
            let row = s.ui.changedFileRows(in: window, inside: list).first { $0.name.hasPrefix("receipt.txt · ") }
            try s.user.press(try s.found(row, "receipt.txt in CHANGED FILES"))
        } expect: {
            try s.check(project.viewState.isChangesPanelShown, "the Changes panel", got: "hidden")
            try ScenarioCheckFailure.requireEqual(review.shownCommit?.hash, hash, "the commit Review shows")
            try ScenarioCheckFailure.requireEqual(review.selection?.file.path, "receipt.txt", "the file shown")
            try s.check(review.selection?.newFileLines != nil, "receipt.txt read", got: "not yet")
            // The preview of the Git log's file gives its place.
            try ScenarioCheckFailure.requireEqual(project.openTabs.count, tabs, "the tabs in the strip")
            try requireCommitTab(hash, isPreview: true, in: window, s: s)
        }
        await s.shot("commit-file-from-changes", of: window)

        try await s.step("Press × on the commit chip") {
            try s.user.press(try closeButton(in: window, s: s))
        } expect: {
            try s.check(review.shownCommit == nil, "Review on main's own changes", got: "a commit")
            try ScenarioCheckFailure.requireEqual(review.comparison, .uncommitted, "the comparison")
        }

        try await s.step("Double-click the commit “\(newer)”", within: .seconds(20)) {
            try s.user.doubleClick(at: try rowPoint(newer, in: window, s: s), in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(review.shownCommit?.subject, newer, "the commit Review shows")
            try ScenarioCheckFailure.requireEqual(review.files.map(\.path), ["receipt.txt"], "CHANGED FILES")
        }
        try await reviewFromRow(project: project, review: review, window: window, s: s)
    }

    /// With a commit open in Review, Review of the YOUR BRANCH row's menu in Workspaces shows main's own changes: the
    /// commit gives way to them, as the row's counts already did.
    private static func reviewFromRow(
        project: ProjectStore,
        review: ReviewStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await s.step("Look at the YOUR BRANCH row") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.main.additions, 1, "main's added lines")
            try s.check(UIProbe.isOnScreen(try mainRow(in: window, s: s)), "the YOUR BRANCH row on screen", got: "off")
            try ScenarioCheckFailure.requireEqual(review.shownCommit?.subject, newer, "the commit Review shows")
        }
        try await s.step("Right-click YOUR BRANCH") {
            try s.user.rightClick(try mainRow(in: window, s: s))
        } expect: {
            _ = try s.ui.menuItem("Review", in: window)
        }
        try await s.step("Choose Review") {
            try s.user.press(try s.ui.menuItem("Review", in: window))
        } expect: {
            try s.check(project.viewState.isChangesPanelShown, "the Changes panel", got: "hidden")
            try s.check(review.shownCommit == nil, "Review on main's own changes", got: "a commit")
            try s.check(review.target === project.main, "Review of main", got: "another copy")
            try ScenarioCheckFailure.requireEqual(review.comparison, .uncommitted, "the comparison")
            try ScenarioCheckFailure.requireEqual(review.files.map(\.path), [readme.path], "CHANGED FILES")
            try s.check((try? closeButton(in: window, s: s)) == nil, "no commit chip", got: "the commit chip")
        }
        await s.shot("row-review", of: window)
    }

    /// The YOUR BRANCH row of the Workspaces sidebar.
    private static func mainRow(in window: NSWindow, s: ScenarioContext) throws -> WorkspaceRowView {
        try s.found(
            s.ui.views(in: window).lazy.compactMap { $0 as? WorkspaceRowView }.first {
                $0.accessibilityIdentifier() == WorkspacesSidebar.mainRowIdentifier
            },
            "the YOUR BRANCH row"
        )
    }

    /// The row of `path` in the files of the commit the Git log shows, not in CHANGED FILES of the Changes panel.
    static func logFileRow(
        _ path: String,
        in window: NSWindow,
        s: ScenarioContext
    ) throws -> AccessibleElement {
        let lists = s.ui.views(in: window).compactMap { $0 as? ReviewFileList }
        let tree = try s.found(
            s.ui.views(in: window).compactMap { $0 as? ChangedFilesTree }.first { tree in
                UIProbe.isOnScreen(tree) && !lists.contains { tree.isDescendant(of: $0) }
            },
            "the files of the commit in the Git log"
        )
        let rows = s.ui.changedFileRows(in: window, inside: tree)
        return try s.found(
            rows.first { $0.name.hasPrefix("\(path) · ") },
            "the row of \(path)",
            got: rows.map(\.name).joined(separator: " | ")
        )
    }

    /// The diff on screen, not one of a tab in the background.
    private static func shownDiff(in window: NSWindow, s: ScenarioContext) throws -> DiffView {
        try s.found(s.ui.views(in: window).compactMap { $0 as? DiffView }.first(where: UIProbe.isOnScreen), "a diff")
    }

    /// The middle of what shows of the log's row `name`, wider than its list beside Changes, in window coordinates.
    private static func rowPoint(_ name: String, in window: NSWindow, s: ScenarioContext) throws -> NSPoint {
        let row = try s.ui.drawnRow(name, inListLabeled: "Commits", in: window)
        let element = try s.found(row.object as? NSAccessibilityElement, "the row's element")
        let list = try s.found(element.accessibilityParent() as? NSView, "the list drawing the row")
        let frame = element.accessibilityFrameInParentSpace().intersection(list.visibleRect)
        return list.convert(NSPoint(x: frame.midX, y: frame.midY), to: nil)
    }

    /// The × of the commit chip in the Changes panel.
    private static func closeButton(in window: NSWindow, s: ScenarioContext) throws -> ChromeButton {
        try s.found(
            s.ui.views(in: window).compactMap { $0 as? ChromeButton }.first {
                $0.accessibilityLabel() == "Close commit" && UIProbe.isOnScreen($0)
            },
            "the × of the commit chip"
        )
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
#endif
