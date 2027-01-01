import AppKit
import DrakkarCore
import DrakkarHost
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("The Commit window", .hangGuard)
struct CommitDialogTests {
    /// Every view under `view`, depth first.
    private func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    @Test("The title names the branch and Commit and push are off with no file checked, before anything changes")
    func opensWithBranchAndButtonsOff() async throws {
        let project = try BenchProject(name: "shop")
        defer { project.remove() }
        // A remote branch gives Commit and push….
        try await project.fill(commits: 1, local: 0, remote: 1, tags: 0)
        await project.store.refreshGit()
        // An untracked file is not checked by default.
        try Data("note\n".utf8).write(to: project.root.appending(path: "notes.txt"))
        let store = CommitStore(
            project: project.store,
            services: GitScreenServices(details: project.git, files: DiskFiles(runner: SystemProcessRunner())),
            allFiles: false,
            message: "Add notes"
        )
        await store.load()
        #expect(store.included.isEmpty)
        #expect(store.canPush)

        let (dialog, _) = CommitDialog.make(store: store, onDone: { _, _ in })
        let views = descendants(of: dialog)
        let texts = views.compactMap { ($0 as? NSTextField)?.stringValue }
        #expect(texts.contains("main"))
        let buttons = views.compactMap { $0 as? ChromeButton }
        let commit = try #require(buttons.first { $0.title == "Commit" })
        let push = try #require(buttons.first { $0.title == "Commit and push…" })
        #expect(!commit.isEnabled)
        #expect(!push.isEnabled)
    }

    @Test("Cancel and Esc wait for a running commit, which ends the window; the project stays busy till then")
    func cancelWaitsForCommit() async throws {
        let project = try BenchProject(name: "shop")
        defer { project.remove() }
        try await project.fill(commits: 1, local: 0, remote: 0, tags: 0)
        try await project.run(["config", "user.name", "Dev"])
        try await project.run(["config", "user.email", "dev@example.com"])
        await project.store.refreshGit()
        let gate = project.root.appending(path: ".git/hook-gate")
        let hook = project.root.appending(path: ".git/hooks/pre-commit")
        try FileManager.default.createDirectory(at: hook.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nwhile [ ! -f '\(gate.path)' ]; do sleep 0.05; done\n".utf8).write(to: hook)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        try Data("note\n".utf8).write(to: project.root.appending(path: "notes.txt"))
        let services = GitScreenServices(details: project.git, files: DiskFiles(runner: SystemProcessRunner()))
        let store = CommitStore(project: project.store, services: services, allFiles: true, message: "Add notes")
        await store.load()
        let git = GitActions()
        git.commit = store
        var outcomes: [Bool] = []
        let (dialog, _) = CommitDialog.make(store: store) { committed, _ in outcomes.append(committed) }
        let buttons = descendants(of: dialog).compactMap { $0 as? ChromeButton }
        let commit = try #require(buttons.first { $0.title == "Commit 1 file" })
        let cancel = try #require(buttons.first { $0.title == "Cancel" })

        #expect(commit.accessibilityPerformPress())
        #expect(await eventually { store.phase == .committing })
        #expect(git.isBusy)
        #expect(await eventually { !cancel.isEnabled })
        _ = cancel.accessibilityPerformPress()
        dialog.onCancel?()
        #expect(outcomes.isEmpty)

        try Data().write(to: gate)
        #expect(await eventually { !outcomes.isEmpty })
        #expect(outcomes == [true])
        #expect(!git.isBusy)
    }
}
