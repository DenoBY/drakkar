import AppKit
import DrakkarCore
import DrakkarHost
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("The Commit window as it opens")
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
}
