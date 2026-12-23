#if DEBUG
import AppKit
import DrakkarCore
import DrakkarUI
import Foundation

// MARK: - Git on disk

extension DiskProbe {
    /// Makes `repos/<name>` as ``makeRepository(_:)`` does, with a name and an email in its own config, as
    /// a user's repository has from their global one: the app's commits (Continue of a merge) need them,
    /// and the scenario's git reads no global config.
    func makeGitRepository(_ name: String) async throws -> URL {
        let repo = try await makeRepository(name)
        try await git(["config", "user.name", "Drakkar Scenario"], in: repo)
        try await git(["config", "user.email", "scenario@drakkar.dev"], in: repo)
        return repo
    }

    /// Writes `text` to the file at `path` in `repo`, as an editor or an agent would, making its folders.
    func write(_ text: String, to path: String, in repo: URL) throws {
        let file = repo.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    /// The text of the file at `path` in `repo`.
    func read(_ path: String, in repo: URL) throws -> String {
        try String(contentsOf: repo.appending(path: path), encoding: .utf8)
    }

    /// Writes the files, stages everything and commits it.
    func commit(_ message: String, writing files: [String: String], in repo: URL) async throws {
        for (path, text) in files { try write(text, to: path, in: repo) }
        try await git(["add", "-A"], in: repo)
        try await git(["commit", "-q", "-m", message], in: repo)
    }

    /// Runs a git merge or rebase that must stop on a conflict, then checks that it did.
    ///
    /// - Parameters:
    ///   - arguments: The git command, such as `merge topic`.
    ///   - marker: What git leaves in the git directory while it waits: `MERGE_HEAD`, `rebase-merge`.
    ///   - repo: The repository.
    /// - Throws: ``ScenarioCheckFailure`` when git went through or stopped without the marker.
    func stopOnConflict(_ arguments: [String], leaving marker: String, in repo: URL) async throws {
        do {
            try await git(arguments, in: repo)
        } catch is ScenarioCheckFailure {
            // Git exits 1 when it stops on a conflict: the marker says whether that is what happened.
        }
        guard try await hasGitPath(marker, in: repo) else {
            let status = try await git(["status", "--short"], in: repo)
            throw ScenarioCheckFailure(
                expected: "git \(arguments.joined(separator: " ")) stopped on a conflict, leaving \(marker)",
                actual: "no \(marker); status: \(status.isEmpty ? "clean" : status)"
            )
        }
    }

    /// True while `name` (`MERGE_HEAD`, `rebase-merge`) exists in the git directory of `repo`.
    func hasGitPath(_ name: String, in repo: URL) async throws -> Bool {
        let path = try await git(["rev-parse", "--path-format=absolute", "--git-path", name], in: repo)
        return exists(URL(filePath: path))
    }

    /// Makes git's `hook` in `repo` wait until ``openGate(of:)``: git did its work by then, so the app's action that
    /// ran it stays under way while the scenario looks at the window.
    func holdHook(_ hook: String, in repo: URL) async throws {
        let path = try await git(["rev-parse", "--path-format=absolute", "--git-path", "hooks"], in: repo)
        let hooks = URL(filePath: path, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: hooks, withIntermediateDirectories: true)
        try writeScript(hooks.appending(path: hook), waitingFor: try await gate(of: repo), then: "exit 0")
    }

    /// Makes origin answer the fetches of `repo` only after ``openGate(of:)``: an update stays under way till then.
    func holdFetches(of repo: URL) async throws {
        let gate = try await gate(of: repo)
        let script = gate.deletingLastPathComponent().appending(path: "scenario-upload-pack")
        try writeScript(script, waitingFor: gate, then: "exec git upload-pack \"$@\"")
        _ = try await git(["config", "remote.origin.uploadpack", script.path(percentEncoded: false)], in: repo)
    }

    /// Lets go what ``holdHook(_:in:)`` and ``holdFetches(of:)`` hold in `repo`.
    func openGate(of repo: URL) async throws {
        try Data().write(to: try await gate(of: repo))
    }

    private func gate(of repo: URL) async throws -> URL {
        URL(filePath: try await git(["rev-parse", "--absolute-git-dir"], in: repo)).appending(path: "scenario-gate")
    }

    private func writeScript(_ script: URL, waitingFor gate: URL, then last: String) throws {
        let text = "#!/bin/sh\nwhile [ ! -e '\(gate.path(percentEncoded: false))' ]; do sleep 0.1; done\n\(last)\n"
        try Data(text.utf8).write(to: script)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: script.path(percentEncoded: false)
        )
    }

    /// The branch checked out in `repo`; empty on a detached HEAD.
    func currentBranch(of repo: URL) async throws -> String {
        try await git(["branch", "--show-current"], in: repo)
    }

    /// The full hash of `revision` in `repo`.
    func hash(of revision: String = "HEAD", in repo: URL) async throws -> String {
        try await git(["rev-parse", "--verify", revision], in: repo)
    }

    /// The parents of `revision`: two for a merge commit.
    func parents(of revision: String = "HEAD", in repo: URL) async throws -> [String] {
        try await git(["rev-list", "--parents", "-n", "1", revision], in: repo).split(separator: " ").dropFirst()
            .map(String.init)
    }

    /// `git status --porcelain` of `repo`: empty when nothing is changed, staged, untracked or unmerged.
    func porcelainStatus(of repo: URL) async throws -> String {
        try await git(["status", "--porcelain"], in: repo)
    }

    /// Adds `count` commits on top of the branch checked out in `repo` in one `git fast-import`, hundreds
    /// a second, and checks them out; `commit` gives the subject and the files of commit 1, 2, … `count`.
    ///
    /// The commits are a minute apart and end an hour ago, by the scenario's name and email.
    func commitMany(
        _ count: Int,
        in repo: URL,
        _ commit: (Int) -> (subject: String, files: [String: String])
    ) async throws {
        let branch = try await currentBranch(of: repo)
        let parent = try await hash(in: repo)
        let start = Int(Date().timeIntervalSince1970) - 3600 - count * 60
        var stream = ""
        func data(_ text: String) { stream += "data \(text.utf8.count)\n\(text)\n" }
        for index in 1...count {
            let (subject, files) = commit(index)
            stream += "commit refs/heads/\(branch)\n"
            stream += "committer Drakkar Scenario <scenario@drakkar.dev> \(start + index * 60) +0000\n"
            data(subject + "\n")
            if index == 1 { stream += "from \(parent)\n" }
            for path in files.keys.sorted() {
                stream += "M 100644 inline \(path)\n"
                data(files[path] ?? "")
            }
        }
        try await git(["fast-import", "--quiet"], in: repo, input: Data(stream.utf8))
        // fast-import moves the branch only: the checkout follows it.
        try await git(["reset", "-q", "--hard"], in: repo)
    }

    /// Makes the bare repository `repos/<name>` the `origin` of `repo` and pushes the branch checked out
    /// there to it as its upstream, as a clone of a server would have it; returns the bare repository.
    func addOrigin(_ name: String, to repo: URL) async throws -> URL {
        try await git(["init", "-q", "--bare", "-b", "main", name], in: repos)
        let remote = repos.appending(path: name, directoryHint: .isDirectory)
        try await git(["remote", "add", "origin", remote.path(percentEncoded: false)], in: repo)
        try await git(["push", "-q", "-u", "origin", "HEAD"], in: repo)
        return remote
    }

    /// Clones `remote` to `repos/<name>`, as a teammate's copy, with the scenario's name and email.
    func clone(_ remote: URL, as name: String) async throws -> URL {
        try await git(["clone", "-q", remote.path(percentEncoded: false), name], in: repos)
        let copy = repos.appending(path: name, directoryHint: .isDirectory)
        try await git(["config", "user.name", "Teammate"], in: copy)
        try await git(["config", "user.email", "teammate@drakkar.dev"], in: copy)
        return copy
    }

    /// `count` files in `folder`, `file-01.txt` on, each a line naming it and `version`: what
    /// ``commit(_:writing:in:)`` and ``commitMany(_:in:_:)`` take.
    static func numberedFiles(_ count: Int, in folder: String, version: String) -> [String: String] {
        let digits = String(count).count
        return Dictionary(
            uniqueKeysWithValues: (1...count).map { index in
                let number = String(repeating: "0", count: max(0, digits - String(index).count)) + String(index)
                let path = "\(folder)/file-\(number).txt"
                return (path, "\(path) \(version)\n")
            }
        )
    }

    /// A branch name as long as people make them, about 90 characters, ending in `tail`.
    static func longBranchName(_ tail: String) -> String {
        "feature/checkout-rework-of-the-payment-step-with-saved-cards-and-the-new-receipt-\(tail)"
    }
}

// MARK: - What the windows show

extension UIProbe {
    /// How the bar's sentence starts (`OperationText.summary`).
    private static let operationLeads = ["Merge of ", "Rebase onto "]

    /// The branch widget of the title bar and what it reads, such as `main · merging`.
    func titleBranch(in window: NSWindow) throws(ScenarioCheckFailure) -> (button: ChromeButton, text: String) {
        let button = views(in: window).compactMap { $0 as? ChromeButton }.first { button in
            button.accessibilityIdentifier() == TitleBarView.branchIdentifier
        }
        guard let button else {
            throw ScenarioCheckFailure(expected: "the branch in the title bar", actual: summary(of: window))
        }
        return (button, Self.visibleTexts(in: button).joined(separator: " "))
    }

    /// What the YOUR BRANCH row of the Workspaces sidebar reads: its name first, then its note.
    func mainRowTexts(in window: NSWindow) throws(ScenarioCheckFailure) -> [String] {
        let row = views(in: window).compactMap { $0 as? WorkspaceRowView }.first { row in
            row.accessibilityIdentifier() == WorkspacesSidebar.mainRowIdentifier
        }
        guard let row else {
            throw ScenarioCheckFailure(expected: "the YOUR BRANCH row", actual: summary(of: window))
        }
        return Self.visibleTexts(in: row)
    }

    /// What the branch line under a Git window's title in `dialog` reads: the branch first, then its counts.
    func branchTitleTexts(in dialog: NSView) throws(ScenarioCheckFailure) -> [String] {
        guard let title = Self.subtree(dialog).compactMap({ $0 as? BranchTitle }).first else {
            throw ScenarioCheckFailure(expected: "the branch under the window's title", actual: "none in the window")
        }
        return Self.visibleTexts(in: title)
    }

    private static func visibleTexts(in view: NSView) -> [String] {
        subtree(view).compactMap { $0 as? NSTextField }
            .filter { !$0.isHiddenOrHasHiddenAncestor && !$0.stringValue.isEmpty }.map(\.stringValue)
    }

    /// The text of the yellow bar of a merge or rebase in progress, and the bar; `nil` when none is on
    /// screen.
    func operationBar(in window: NSWindow) -> (bar: NSView, text: String)? {
        let label = views(in: window).compactMap { $0 as? NSTextField }.first { label in
            // A project of a folder of several leads the text: `api · Merge of`.
            Self.operationLeads.contains { label.stringValue.hasPrefix($0) || label.stringValue.contains(" · \($0)") }
        }
        guard let label, let bar = label.superview else { return nil }
        return (bar, label.stringValue)
    }

    /// The bar of the operation in progress, which must read `text`.
    func requireOperationBar(_ text: String, in window: NSWindow) throws(ScenarioCheckFailure) -> NSView {
        guard let shown = operationBar(in: window) else {
            throw ScenarioCheckFailure(expected: "the bar “\(text)”", actual: "no bar: \(summary(of: window))")
        }
        try ScenarioCheckFailure.requireEqual(shown.text, text, "the bar's text")
        return shown.bar
    }

    /// The filter chip `name` over a list, such as Status, Label or Project.
    func filterChip(_ name: String, in window: NSWindow) throws(ScenarioCheckFailure) -> FilterChip {
        guard let chip = views(in: window).lazy.compactMap({ $0 as? FilterChip }).first(where: { $0.name == name })
        else { throw ScenarioCheckFailure(expected: "the \(name) filter", actual: "none") }
        return chip
    }

    /// The checkbox on screen in `window` labelled `title`, inside `container` when given.
    func checkbox(_ title: String, in window: NSWindow, inside container: NSView? = nil) throws(ScenarioCheckFailure)
        -> Checkbox
    {
        let found = views(in: window).compactMap { $0 as? Checkbox }.first { box in
            box.accessibilityLabel() == title && (container.map { box.isDescendant(of: $0) } ?? true)
        }
        guard let found else {
            throw ScenarioCheckFailure(expected: "a “\(title)” checkbox", actual: summary(of: window))
        }
        return found
    }

    /// What the "vs" side of the compare switch of the Changes panel says: `feature/payments vs main`.
    func compareText(in window: NSWindow) throws(ScenarioCheckFailure) -> String {
        let found = views(in: window).compactMap { $0 as? ReviewCompareSwitch }.first(where: UIProbe.isOnScreen)
        guard let found else {
            throw ScenarioCheckFailure(expected: "the compare switch in the Changes panel", actual: "none on screen")
        }
        return found.baseText
    }

    /// The project picker in the row of CHANGED FILES: `All projects ▾`.
    func projectPicker(in window: NSWindow) throws(ScenarioCheckFailure) -> ChromeButton {
        let found = views(in: window).compactMap { $0 as? ChromeButton }.first {
            $0.toolTip == "Show the changes of one project" && UIProbe.isOnScreen($0)
        }
        guard let found else {
            throw ScenarioCheckFailure(expected: "the project picker by CHANGED FILES", actual: "none on screen")
        }
        return found
    }

    /// The button of the last line of the Changes panel: ``FooterSplitButton/main`` and the `⌄` of its menu.
    func finishButton(in window: NSWindow) throws(ScenarioCheckFailure) -> FooterSplitButton {
        let found = views(in: window).compactMap { $0 as? FooterSplitButton }.first(where: UIProbe.isOnScreen)
        guard let found else {
            throw ScenarioCheckFailure(expected: "the button under CHANGED FILES", actual: summary(of: window))
        }
        return found
    }

    /// What the last line of the Changes panel says left of its button, `nil` while it does not fit, and the whole of it
    /// as its tooltip and VoiceOver have it.
    func finishLine(in window: NSWindow) throws(ScenarioCheckFailure) -> (text: String?, hint: String) {
        guard let line = try finishButton(in: window).superview else {
            throw ScenarioCheckFailure(expected: "the last line of the Changes panel", actual: "a button without it")
        }
        let text = line.subviews.compactMap { $0 as? NSTextField }
            .first { !$0.isHidden && !$0.stringValue.isEmpty && $0.stringValue != "●" }
        return (text?.stringValue, line.accessibilityLabel() ?? "")
    }

    /// The titles of the items of the menus open in `window`, top to bottom.
    func menuTitles(in window: NSWindow) -> [String] {
        menuItems(in: window).filter(Self.isOnScreen).compactMap { $0.accessibilityLabel() }
    }

    /// The line over the diff on screen: what it names, `fix-reattach · conn.py` or `conn.py`, and its Whole file /
    /// Changes / Final.
    func diffHeader(in window: NSWindow) throws(ScenarioCheckFailure) -> (name: String, modes: SegmentedControl) {
        let modes = views(in: window).compactMap { $0 as? SegmentedControl }.first { control in
            Self.subtree(control).contains { $0.accessibilityLabel() == "Whole file" }
        }
        guard let modes, let header = modes.superview,
            let name = header.subviews.lazy.compactMap({ $0 as? NSTextField }).first(where: { !$0.isHidden })
        else {
            throw ScenarioCheckFailure(
                expected: "Whole file / Changes / Final over a diff",
                actual: summary(of: window)
            )
        }
        return (name.stringValue, modes)
    }

    /// The rows of the trees of changed files on screen in `window`, inside `container` when given, as VoiceOver
    /// reads them: CHANGED FILES and SYNCED FILES, the files of a commit, the files of Push.
    func changedFileRows(in window: NSWindow, inside container: NSView? = nil) -> [AccessibleElement] {
        let trees = views(in: window).compactMap { $0 as? ChangedFilesTree }.filter { tree in
            container.map { tree.isDescendant(of: $0) } != false
        }
        return trees.flatMap { $0.accessibilityChildren() ?? [] }.map {
            AccessibleElement(object: $0 as AnyObject, depth: 0)
        }
        .filter { $0.role == .button }
    }

    /// The CHANGED FILES row of the file at `path`, found by what VoiceOver reads: `notes.txt · modified`.
    func changedFileRow(_ path: String, in window: NSWindow) throws(ScenarioCheckFailure) -> AccessibleElement {
        let rows = changedFileRows(in: window)
        guard let row = rows.first(where: { $0.name.hasPrefix("\(path) · ") }) else {
            throw ScenarioCheckFailure(
                expected: "a CHANGED FILES row for \(path)",
                actual: "rows: \(rows.map(\.name).joined(separator: " | "))"
            )
        }
        return row
    }

    /// The middle of `row`, a row of a tree of changed files, in window coordinates, scrolled into sight: where a
    /// click on it lands.
    static func spot(of row: AccessibleElement) throws(ScenarioCheckFailure) -> NSPoint {
        guard let tree = (row.object.accessibilityParent?() ?? nil) as? ChangedFilesTree,
            let frame = row.object.accessibilityFrameInParentSpace?(), let window = tree.window,
            let content = window.contentView, let root = content.superview
        else {
            throw ScenarioCheckFailure(expected: "\(row.description) in a tree on screen", actual: "no tree")
        }
        tree.scrollToVisible(frame)
        let point = tree.convert(NSPoint(x: frame.midX, y: frame.midY), to: nil)
        guard let hit = content.hitTest(root.convert(point, from: nil)), hit.isDescendant(of: tree) else {
            throw ScenarioCheckFailure(expected: "\(row.description) shown", actual: "covered or out of sight")
        }
        return point
    }

    /// The SYNCED FILES row of the Changes panel; its VoiceOver value says whether it is open.
    func agentFilesRow(in window: NSWindow) throws(ScenarioCheckFailure) -> AgentFilesHeader {
        guard let row = views(in: window).compactMap({ $0 as? AgentFilesHeader }).first else {
            throw ScenarioCheckFailure(expected: "the SYNCED FILES row", actual: summary(of: window))
        }
        return row
    }

    /// The Carry synced files link of the SYNCED FILES row, by the name VoiceOver reads: the row titles it
    /// `Carry` when the whole title does not fit its width.
    func carrySyncedFiles(in window: NSWindow) throws(ScenarioCheckFailure) -> ChromeButton {
        let row = try agentFilesRow(in: window)
        let buttons = UIProbe.subtree(row).compactMap { $0 as? ChromeButton }.filter(Self.isOnScreen)
        guard let carry = buttons.first(where: { $0.accessibilityLabel() == "Carry synced files" }) else {
            let titles = buttons.map(\.title).joined(separator: ", ")
            throw ScenarioCheckFailure(
                expected: "Carry synced files on the SYNCED FILES row",
                actual: titles.isEmpty ? "no link" : titles
            )
        }
        return carry
    }

    /// The diff on screen in `window`.
    func diffView(in window: NSWindow) throws(ScenarioCheckFailure) -> DiffView {
        guard let diff = views(in: window).compactMap({ $0 as? DiffView }).first else {
            throw ScenarioCheckFailure(expected: "a diff on screen", actual: summary(of: window))
        }
        return diff
    }
}
#endif
