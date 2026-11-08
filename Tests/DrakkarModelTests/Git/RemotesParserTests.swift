import DrakkarModel
import Foundation
import Testing

struct RemotesParserTests {
    @Test("Reads the remote and the branch there, slashes included")
    func upstream() {
        let output = "origin\0refs/heads/feature/x\n"
        #expect(GitParser.upstream(output) == UpstreamRef(remote: "origin", branch: "feature/x"))
        #expect(
            GitParser.upstream("team/upstream\0refs/heads/main\n")
                == UpstreamRef(remote: "team/upstream", branch: "main")
        )
    }

    @Test("A branch without an upstream, and lines it does not understand, give none")
    func noUpstream() {
        #expect(GitParser.upstream("\0\n") == nil)
        #expect(GitParser.upstream("") == nil)
        #expect(GitParser.upstream("origin\0refs/tags/v1\n") == nil)
        #expect(GitParser.upstream("garbage") == nil)
    }

    @Test("ls-remote gives the commit of exactly the ref asked for, not of a longer name ending in it")
    func remoteTip() {
        let a = String(repeating: "a", count: 40)
        let b = String(repeating: "b", count: 40)
        let output = "\(a)\trefs/heads/x/feature/a\n\(b)\trefs/heads/feature/a\n"
        #expect(GitParser.remoteTip(of: "refs/heads/feature/a", lsRemote: output) == b)
        #expect(GitParser.remoteTip(of: "refs/heads/feature/a", lsRemote: "\(a)\trefs/heads/x/feature/a\n") == nil)
        #expect(GitParser.remoteTip(of: "refs/heads/feature/a", lsRemote: "") == nil)
        #expect(GitParser.remoteTip(of: "refs/heads/feature/a", lsRemote: "garbage\n") == nil)
    }

    @Test("Remotes come one per line; origin is preferred, else the first")
    func remotes() {
        let remotes = GitParser.remotes("backup\norigin\n\n")
        #expect(remotes == ["backup", "origin"])
        #expect(GitParser.defaultRemote(remotes) == "origin")
        #expect(GitParser.defaultRemote(["backup", "mirror"]) == "backup")
        #expect(GitParser.defaultRemote([]) == nil)
    }

    @Test("Without a remote HEAD, the remote's main wins, then its master, then the local main, then master")
    func conventionalDefaultBranch() {
        #expect(
            GitParser.conventionalDefaultBranchArguments(remote: "team/origin") == [
                "for-each-ref", "--format=%(refname)", "--", "refs/remotes/team/origin/main",
                "refs/remotes/team/origin/master", "refs/heads/main", "refs/heads/master",
            ]
        )
        // As git 2.45 prints it: for-each-ref sorts by ref name, so the local refs come first.
        let all = "refs/heads/main\nrefs/heads/master\nrefs/remotes/origin/main\nrefs/remotes/origin/master\n"
        #expect(GitParser.conventionalDefaultBranch(all, remote: "origin") == "main")
        let remoteOverLocal = "refs/heads/main\nrefs/remotes/origin/master\n"
        #expect(GitParser.conventionalDefaultBranch(remoteOverLocal, remote: "origin") == "master")
        let local = "refs/heads/main\nrefs/heads/master\n"
        #expect(GitParser.conventionalDefaultBranch(local, remote: "origin") == "main")
        #expect(GitParser.conventionalDefaultBranch("refs/heads/master\n", remote: "origin") == "master")
        #expect(GitParser.conventionalDefaultBranch("", remote: "origin") == nil)
    }

    @Test("Only exact names stand in for a remote HEAD, not the refs below them or another remote's")
    func conventionalDefaultBranchExactNames() {
        let below = "refs/heads/main/x\nrefs/heads/master\nrefs/remotes/origin/main/y\n"
        #expect(GitParser.conventionalDefaultBranch(below, remote: "origin") == "master")
        #expect(GitParser.conventionalDefaultBranch("refs/heads/main/x\n", remote: "origin") == nil)
        let otherRemote = "refs/remotes/backup/main\nrefs/heads/master\n"
        #expect(GitParser.conventionalDefaultBranch(otherRemote, remote: "origin") == "master")
    }

    @Test("A remote branch splits at the longest known remote")
    func remoteBranch() {
        let remotes = ["origin", "team", "team/origin"]
        #expect(
            GitParser.remoteBranch("origin/feature/x", remotes: remotes)
                == UpstreamRef(remote: "origin", branch: "feature/x")
        )
        #expect(
            GitParser.remoteBranch("team/origin/main", remotes: remotes)
                == UpstreamRef(remote: "team/origin", branch: "main")
        )
        #expect(GitParser.remoteBranch("other/main", remotes: remotes) == nil)
    }

    @Test("The oldest reflog entry tells what a branch was created from; an expired reflog tells nothing")
    func createdFrom() {
        // Captured from git 2.45: `switch --create f1 origin/main`, then a commit.
        #expect(GitParser.createdFrom("commit: b\nbranch: Created from origin/main\n") == "origin/main")
        #expect(GitParser.createdFrom("branch: Created from HEAD\n") == "HEAD")
        #expect(GitParser.createdFrom("commit: b\ncommit: a\n") == nil)
        #expect(GitParser.createdFrom("") == nil)
    }

    @Test("A branch's reflog names what it was renamed from and when, through a chain; a copy names nothing")
    func renames() {
        // Captured from git 2.45: `worktree add -b drakkar/agent-x`, `branch -m perf/p2c`, a commit,
        // `branch -m perf/p2d`, read with `renamesArguments(of: "perf/p2d")`.
        let entries = [
            ("perf/p2d@{1792928790}", "Branch: renamed refs/heads/perf/p2c to refs/heads/perf/p2d"),
            ("perf/p2d@{1792928785}", "commit: work"),
            ("perf/p2d@{1792928779}", "Branch: renamed refs/heads/drakkar/agent-x to refs/heads/perf/p2c"),
            ("perf/p2d@{1792928770}", "branch: Created from HEAD"),
        ]
        let reflog = entries.map { "\($0.0)\0\($0.1)\0" }.joined()
        #expect(
            GitParser.renames(of: "perf/p2d", reflog: reflog) == [
                BranchRename(from: "perf/p2c", at: Date(timeIntervalSince1970: 1_792_928_790)),
                BranchRename(from: "drakkar/agent-x", at: Date(timeIntervalSince1970: 1_792_928_779)),
            ]
        )
        #expect(GitParser.renames(of: "other", reflog: reflog).isEmpty)
        // `branch -c`: the branch it was copied from lives on.
        let copied = "copied@{1792928779}\0Branch: copied refs/heads/drakkar/agent-x to refs/heads/copied\0"
        #expect(GitParser.renames(of: "copied", reflog: copied).isEmpty)
        #expect(GitParser.renames(of: "perf/p2c", reflog: "").isEmpty)
        #expect(GitParser.renamesArguments(of: "perf/p2c").contains("-z"))
    }
}
