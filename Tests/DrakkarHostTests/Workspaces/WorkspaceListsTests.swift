import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

@testable import DrakkarHost

/// How the host tells a list's changes and which changes on its disk read the list again.
@Suite("The host's lists of workspaces")
struct WorkspaceListsTests {
    private let filter = ListEventFilter(
        commonDir: "/private/tmp/r/.git",
        workspaces: "/w/repo",
        listed: ["/tmp/r", "/w/repo/ws-1"],
        records: WorkspaceLists.recordFiles
    )

    private func touches(_ path: String, _ flags: FileEvent.Flags = .modified) -> Bool {
        filter.touchesList([FileEvent(path: path, flags: flags)])
    }

    @Test("Git's records of worktrees and what comes or goes in the workspaces folder read the list again")
    func touching() {
        for path in [
            "/tmp/r/.git/worktrees", "/tmp/r/.git/worktrees/ws-2", "/private/tmp/r/.git/worktrees/ws-1/locked",
            "/tmp/r/.git/worktrees/ws-1/gitdir", "/tmp/r/.git/worktrees/ws-1/drakkar.json", "/w/repo/ws-3",
            "/w/repo/ws-1", "/w/repo", "/w/repo/ws-1/.git",
        ] {
            #expect(touches(path), "\(path)")
        }
        #expect(touches("/elsewhere", .mustRescan))
    }

    @Test("A worktree's work, git's other files and files inside a workspace leave the list alone")
    func notTouching() {
        for path in [
            "/tmp/r/.git/worktrees/ws-1/HEAD", "/tmp/r/.git/worktrees/ws-1/index",
            "/tmp/r/.git/worktrees/ws-1/logs/HEAD",
            "/tmp/r/.git/objects/ab/cdef", "/tmp/r/.git/refs/heads/main", "/w/repo/ws-1/src/a.swift",
            "/w/repo/ws-1/node_modules", "/w/repo/ws-1/src/.git",
        ] {
            #expect(!touches(path), "\(path)")
        }
    }

    @Test("A list tells what came, changed and went by path; a new commit alone changes nothing")
    func changes() {
        func entry(_ path: String, head: String, branch: String) -> ClassifiedWorktree {
            ClassifiedWorktree(
                worktree: Worktree(path: URL(filePath: path, directoryHint: .isDirectory), head: head, branch: branch),
                kind: .external
            )
        }
        let before = Inventory(entries: [
            entry("/r", head: "a", branch: "main"), entry("/w/ws-1", head: "b", branch: "one"),
            entry("/w/ws-2", head: "c", branch: "two"),
        ])
        let after = Inventory(entries: [
            entry("/r", head: "z", branch: "main"), entry("/w/ws-1", head: "b", branch: "renamed"),
            entry("/w/ws-3", head: "d", branch: "three"),
        ])
        let told = WorkspaceLists.changes(from: before, to: after).map { "\($0.0) \($0.1.lastPathComponent)" }
        #expect(told == ["changed ws-1", "created ws-3", "removed ws-2"])
    }
}
