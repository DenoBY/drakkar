import DrakkarCore
import Foundation
import Testing

struct WorktreeParserTests {
    @Test("Main checkout, branch, detached and locked, prunable worktrees")
    func worktrees() {
        // Captured from `git worktree list --porcelain -z`.
        let output =
            "worktree /Users/me/My Repo\0HEAD 5ed3d2ef85aba1e0f26f99f196ce81a77a236c64\0branch refs/heads/main\0\0"
            + "worktree /Users/me/My Repo/.worktrees/ws 1\0HEAD 5ed3d2ef85aba1e0f26f99f196ce81a77a236c64\0"
            + "branch refs/heads/worktree-ws-1\0\0"
            + "worktree /Users/me/My Repo/.worktrees/ws-2\0HEAD bde5d5cdf70669f3f66e7404fa817144a1593bab\0"
            + "detached\0locked on usb\0\0"
            + "worktree /Users/me/My Repo/.worktrees/ws-3\0HEAD 5ed3d2ef85aba1e0f26f99f196ce81a77a236c64\0"
            + "branch refs/heads/feature/ws-3\0prunable gitdir file points to non-existent location\0\0"
        let worktrees = GitParser.worktrees(output)
        #expect(worktrees.count == 4)
        #expect(worktrees[0].path.path(percentEncoded: false) == "/Users/me/My Repo/")
        #expect(worktrees[0].branch == "main")
        #expect(worktrees[0].head == "5ed3d2ef85aba1e0f26f99f196ce81a77a236c64")
        #expect(worktrees[1].path.lastPathComponent == "ws 1")
        #expect(worktrees[1].branch == "worktree-ws-1")
        #expect(worktrees[2].branch == nil)
        #expect(worktrees[2].isLocked)
        #expect(!worktrees[2].isPrunable)
        #expect(worktrees[3].branch == "feature/ws-3")
        #expect(worktrees[3].isPrunable)
    }

    @Test("Bare repository and a last record without its closing NUL")
    func bareAndUnterminated() {
        let worktrees = GitParser.worktrees(
            "worktree /srv/repo.git\0bare\0\0worktree /srv/checkout\0HEAD abc\0branch refs/heads/dev\0unknown-key x"
        )
        #expect(worktrees.count == 2)
        #expect(worktrees[0].isBare)
        #expect(worktrees[0].head == nil)
        #expect(worktrees[1].branch == "dev")
    }

    @Test("Fields before the first worktree line are ignored")
    func strayFields() {
        #expect(GitParser.worktrees("HEAD abc\0\0").isEmpty)
        #expect(GitParser.worktrees("").isEmpty)
    }
}
