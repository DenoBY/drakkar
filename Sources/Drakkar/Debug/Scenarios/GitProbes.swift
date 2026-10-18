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

    /// Writes `text` to the file at `path` in `repo`, as an editor or an agent would.
    func write(_ text: String, to path: String, in repo: URL) throws {
        try Data(text.utf8).write(to: repo.appending(path: path))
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
}

// MARK: - What the windows show

extension UIProbe {
    /// The branch widget of the title bar and what it reads, such as `main · merging`.
    func titleBranch(in window: NSWindow) throws(ScenarioCheckFailure) -> (button: ChromeButton, text: String) {
        let bars = views(in: window).compactMap { $0 as? TitleBarView }
        // The only button of the title bar with text of its own: the others are icons.
        let found = bars.flatMap { GitViews.subtree($0) }.compactMap { $0 as? ChromeButton }.lazy.map { button in
            (button, GitViews.texts(in: button).joined(separator: " "))
        }
        .first { !$0.1.isEmpty }
        guard let found else {
            throw ScenarioCheckFailure(expected: "the branch in the title bar", actual: summary(of: window))
        }
        return found
    }

    /// The text of the yellow bar of a merge or rebase in progress, and the bar; `nil` when none is on
    /// screen.
    func operationBar(in window: NSWindow) -> (bar: NSView, text: String)? {
        let label = views(in: window).compactMap { $0 as? NSTextField }.first { label in
            GitViews.operationLeads.contains { label.stringValue.hasPrefix($0) }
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

    /// The CHANGED FILES row of the file at `path`, found by what VoiceOver reads: `notes.txt · modified`.
    func changedFileRow(_ path: String, in window: NSWindow) throws(ScenarioCheckFailure) -> NSView {
        let trees = views(in: window).compactMap { $0 as? ChangedFilesTree }
        let rows = trees.flatMap { GitViews.subtree($0) }.filter { $0.accessibilityRole() == .button }
        guard let row = rows.first(where: { $0.accessibilityLabel()?.hasPrefix("\(path) · ") == true }) else {
            throw ScenarioCheckFailure(
                expected: "a CHANGED FILES row for \(path)",
                actual: "rows: \(rows.compactMap { $0.accessibilityLabel() }.joined(separator: " | "))"
            )
        }
        return row
    }

    /// The diff on screen in `window`.
    func diffView(in window: NSWindow) throws(ScenarioCheckFailure) -> DiffView {
        guard let diff = views(in: window).compactMap({ $0 as? DiffView }).first else {
            throw ScenarioCheckFailure(expected: "a diff on screen", actual: summary(of: window))
        }
        return diff
    }
}

/// Lookups the Git probes share.
private enum GitViews {
    /// How the bar's sentence starts (`OperationText.summary`).
    static let operationLeads = ["Merge of ", "Rebase onto "]

    static func subtree(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(subtree)
    }

    /// The non-empty texts shown inside `view`, in view order.
    static func texts(in view: NSView) -> [String] {
        subtree(view).compactMap { $0 as? NSTextField }
            .filter { !$0.isHiddenOrHasHiddenAncestor && !$0.stringValue.isEmpty }.map(\.stringValue)
    }
}

// MARK: - Keys the menu bar does not have

extension UserInput {
    /// Presses a key combination with no menu item, such as the diff's ⌥⌘Z: the key goes down and up in
    /// `window`, to its focused view, as a keyboard sends it.
    func keyDown(_ key: String, keyCode: UInt16, _ modifiers: NSEvent.ModifierFlags, in window: NSWindow) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard
                let event = NSEvent.keyEvent(
                    with: type,
                    location: .zero,
                    modifierFlags: modifiers,
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber,
                    context: nil,
                    characters: key,
                    charactersIgnoringModifiers: key,
                    isARepeat: false,
                    keyCode: keyCode
                )
            else { continue }
            window.sendEvent(event)
        }
    }
}
