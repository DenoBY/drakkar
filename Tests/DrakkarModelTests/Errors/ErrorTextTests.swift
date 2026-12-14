import DrakkarModel
import Foundation
import Testing

@Suite("An error in words for people")
struct ErrorTextTests {
    private struct Unknown: Error {}

    private enum Described: Error, CustomStringConvertible {
        case failed
        var description: String { "Described.failed with /Users/me/secret" }
    }

    @Test("An error that says nothing of its own reads as one generic sentence, never as its type or case")
    func unknown() {
        #expect(ErrorText.of(Unknown()) == "Something went wrong.")
        #expect(ErrorText.of(Described.failed) == "Something went wrong.")
        #expect(ErrorText.unknown == "Something went wrong.")
    }

    @Test("A cancelled task says it was cancelled")
    func cancelled() {
        #expect(ErrorText.of(CancellationError()) == "Cancelled.")
    }

    @Test("A file error of the system reads as strerror, the same on every host")
    func fileErrors() {
        #expect(ErrorText.of(POSIXError(.EACCES)) == "Permission denied")
        #expect(ErrorText.of(CocoaError(.fileReadNoSuchFile)) == "No such file or directory")
        #expect(ErrorText.of(errno: ENOSPC) == "No space left on device")
        #expect(ErrorText.errno(of: CocoaError(.fileWriteNoPermission)) == EACCES)
        #expect(ErrorText.errno(of: Unknown()) == nil)
    }

    @Test("Git's errors say their sentence; git's own message stays git's")
    func gitErrors() {
        #expect(ErrorText.of(GitError.detachedHead) == "HEAD is detached: check out a branch first.")
        #expect(
            ErrorText.of(GitError.commandFailed(command: "push", status: 1, message: "fatal: no remote"))
                == "fatal: no remote"
        )
        #expect(
            ErrorText.of(GitError.commandFailed(command: "fetch", status: 128, message: ""))
                == "git fetch failed with exit status 128."
        )
        #expect(ErrorText.of(GitError.timedOut(command: "fetch")) == "git fetch took too long and was stopped.")
    }

    @Test("A push the remote turned down says what to do, for a plain rejection and for a stale lease alike")
    func pushRejections() {
        #expect(
            ErrorText.of(GitError.pushRejected(.needsUpdate))
                == "The remote has commits this branch doesn’t have; nothing was pushed. Bring them in first, then "
                + "push again."
        )
        #expect(
            ErrorText.of(GitError.pushRejected(.staleLease))
                == "The remote branch has commits this branch never took in; nothing was pushed. Bring them in first, "
                + "then push again."
        )
    }

    @Test("A workspace's error says its own words and git's through it")
    func worktreeErrors() {
        #expect(ErrorText.of(WorktreeError.git(.noCommits)) == "The repository has no commits yet")
        #expect(ErrorText.of(WorktreeError.branchTaken("feature/x")) == "A branch named feature/x exists already.")
        #expect(
            ErrorText.of(WorktreeError.fileOperationFailed(path: "", reason: "Permission denied"))
                == "Permission denied"
        )
        #expect(ErrorText.of(WorktreeError.unanswered(mayHaveRun: false)) == "Not connected to its machine.")
        #expect(
            ErrorText.of(WorktreeEntryError.worktreeExists(path: "/w/ws-1"))
                == "/w/ws-1 is still there: remove the worktree instead."
        )
    }

    @Test("The errors of files, sessions, synced files, processes and the backlog say their sentence")
    func layerErrors() {
        #expect(ErrorText.of(ProjectFilesError.permissionDenied("/p")) == "Permission denied")
        #expect(ErrorText.of(ProjectFilesError.alreadyExists("a.txt")) == "a.txt already exists")
        #expect(ErrorText.of(SessionStoreError.emptyTitle) == "The name is empty.")
        #expect(ErrorText.of(AgentFilesError.noConflict) == "The conflict was settled already.")
        #expect(ErrorText.of(ProcessError.timedOut(executable: "git")) == "git took too long and was stopped.")
        #expect(ErrorText.of(BacklogError.noTask(7)) == "Task #7 is no longer in the backlog.")
        #expect(ErrorText.of(FileWatchError.cannotOpen(path: "/s.jsonl", errno: ENOENT)) == "No such file or directory")
        #expect(
            ErrorText.of(WorkspaceFilesError.changedMeanwhile)
                == ".drakkar/workspace/workspace.json changed meanwhile, so it was left as it is."
        )
        #expect(ErrorText.of(DeleteRefusal(reason: "An agent is working there.")) == "An agent is working there.")
    }

    @Test("An error whose description is written for people says it once, as its sentence")
    func describedErrors() {
        let error = AutomationStoreError.changedSince(slug: "daily")
        #expect(ErrorText.of(error) == "daily changed since you looked at it. Look again.")
        #expect(error.sentence == error.description)
    }
}
