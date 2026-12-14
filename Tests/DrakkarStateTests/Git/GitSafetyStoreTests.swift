import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The repository of a ``DiskWorkspaces`` pushed to a bare remote, opened in the app, and a second clone
/// of that remote that pushes too.
@MainActor
struct Pushed {
    let disk: DiskWorkspaces
    let project: ProjectStore
    let remote: URL
    let theirs: URL

    var repo: URL { disk.repo() }

    /// - Parameter gitThroughHost: Reaches git through this Mac's in-process host, as the app does.
    /// - Throws: What making the repositories throws.
    init(gitThroughHost: Bool = false) async throws {
        disk = try await DiskWorkspaces(gitThroughHost: gitThroughHost)
        remote = disk.base.appending(path: "remote.git", directoryHint: .isDirectory)
        theirs = disk.base.appending(path: "theirs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
        try await disk.git("init", "--quiet", "--bare", "--initial-branch=main", in: remote)
        try await disk.git("remote", "add", "origin", remote.path(percentEncoded: false), in: disk.repo())
        try await disk.git("push", "--quiet", "--set-upstream", "origin", "main", in: disk.repo())
        try await disk.git(
            "clone",
            "--quiet",
            remote.path(percentEncoded: false),
            theirs.path(percentEncoded: false),
            in: disk.base
        )
        await disk.app.start(launchDirectory: nil)
        project = await disk.open(disk.repo())
    }

    /// Commits `content` into `path` in the other clone and pushes it to the remote's `branch`.
    func theyPush(_ path: String, _ content: String, to branch: String = "main") async throws {
        try await disk.git("fetch", "--quiet", in: theirs)
        try await disk.git("switch", "--quiet", "-C", branch, "origin/\(branch)", in: theirs)
        try disk.write(path, content, in: theirs)
        try await disk.commitAll("theirs", in: theirs)
        try await disk.git("push", "--quiet", "origin", branch, in: theirs)
    }

    /// The subject of the last commit of `branch` on the remote.
    func remoteSubject(_ branch: String = "main") async throws -> String {
        try await disk.git("log", "-1", "--format=%s", branch, in: remote)
    }

    func pushStore(force: Bool = false) -> PushStore {
        PushStore(project: project, details: disk.client, force: force)
    }
}

@Suite("Git safety", .serialized)
@MainActor
struct GitSafetyStoreTests {
    // MARK: - Push

    @Test("Push sends a branch whose upstream is origin/main to its own name, not into main")
    func pushKeepsTheBranchName() async throws {
        let pushed = try await Pushed()
        let mainTip = try await pushed.disk.git("rev-parse", "main", in: pushed.remote)
        // What `switch --create feature origin/main` did before --no-track.
        try await pushed.disk.git("switch", "--quiet", "--track", "-c", "feature", "origin/main", in: pushed.repo)
        try pushed.disk.write("feature.txt", "feature\n", in: pushed.repo)
        try await pushed.disk.commitAll("feature work", in: pushed.repo)

        let store = pushed.pushStore()
        await store.load()
        #expect(store.target == "origin/feature")
        #expect(
            store.redirect
                == PushRedirect(
                    branch: "feature",
                    upstream: "origin/main",
                    destination: "origin/feature",
                    setsUpstream: true
                )
        )
        #expect(store.outgoing.map(\.subject) == ["feature work"])
        #expect(await store.push() != nil)
        #expect(try await pushed.disk.git("rev-parse", "main", in: pushed.remote) == mainTip)
        #expect(try await pushed.remoteSubject("feature") == "feature work")
        #expect(
            try await pushed.disk.git("rev-parse", "--abbrev-ref", "feature@{upstream}", in: pushed.repo)
                == "origin/feature"
        )
    }

    @Test("Push sends a branch tracking a branch of another name to its own name and keeps the tracking")
    func pushKeepsTheTracking() async throws {
        let pushed = try await Pushed()
        try await pushed.disk.git("push", "--quiet", "origin", "main:develop", in: pushed.repo)
        try await pushed.disk.git("fetch", "--quiet", in: pushed.repo)
        let developTip = try await pushed.disk.git("rev-parse", "develop", in: pushed.remote)
        // Tracking set by hand: no reflog entry says it came with the branch.
        try await pushed.disk.git("switch", "--quiet", "-c", "feature", in: pushed.repo)
        try await pushed.disk.git("branch", "--quiet", "--set-upstream-to=origin/develop", in: pushed.repo)
        try pushed.disk.write("feature.txt", "feature\n", in: pushed.repo)
        try await pushed.disk.commitAll("feature work", in: pushed.repo)

        let store = pushed.pushStore()
        await store.load()
        #expect(store.target == "origin/feature")
        #expect(
            store.redirect
                == PushRedirect(
                    branch: "feature",
                    upstream: "origin/develop",
                    destination: "origin/feature",
                    setsUpstream: false
                )
        )
        #expect(await store.push() != nil)
        #expect(try await pushed.disk.git("rev-parse", "develop", in: pushed.remote) == developTip)
        #expect(try await pushed.remoteSubject("feature") == "feature work")
        #expect(
            try await pushed.disk.git("rev-parse", "--abbrev-ref", "feature@{upstream}", in: pushed.repo)
                == "origin/develop"
        )
    }

    @Test("With push.default=upstream, Push goes to an upstream of another name and leaves it as the upstream")
    func pushToUpstreamOfAnotherName() async throws {
        let pushed = try await Pushed()
        try await pushed.disk.git("config", "push.default", "upstream", in: pushed.repo)
        try await pushed.disk.git("switch", "--quiet", "-c", "my-feature", in: pushed.repo)
        try pushed.disk.write("feature.txt", "one\n", in: pushed.repo)
        try await pushed.disk.commitAll("first", in: pushed.repo)
        try await pushed.disk.git("push", "--quiet", "--set-upstream", "origin", "my-feature:feature", in: pushed.repo)
        try pushed.disk.write("feature.txt", "two\n", in: pushed.repo)
        try await pushed.disk.commitAll("second", in: pushed.repo)

        let store = pushed.pushStore()
        await store.load()
        #expect(store.target == "origin/feature")
        #expect(store.redirect == nil)
        #expect(store.outgoing.map(\.subject) == ["second"])
        #expect(await store.push() != nil)
        #expect(try await pushed.remoteSubject("feature") == "second")
        #expect(try await pushed.disk.git("branch", "--list", "my-feature", in: pushed.remote).isEmpty)
        #expect(
            try await pushed.disk.git("rev-parse", "--abbrev-ref", "my-feature@{upstream}", in: pushed.repo)
                == "origin/feature"
        )
    }

    @Test("A new branch's files are one diff from where its unpushed commits start, and its files come per commit")
    func newBranchTotals() async throws {
        let pushed = try await Pushed()
        try await pushed.disk.git("switch", "--quiet", "-c", "feature", in: pushed.repo)
        try pushed.disk.write("kept.txt", "kept\n", in: pushed.repo)
        try pushed.disk.write("gone.txt", "for a while\n", in: pushed.repo)
        try await pushed.disk.commitAll("add both", in: pushed.repo)
        try await pushed.disk.git("rm", "--quiet", "gone.txt", in: pushed.repo)
        try await pushed.disk.commitAll("drop one", in: pushed.repo)

        let store = pushed.pushStore()
        await store.load()
        #expect(store.outgoing.map(\.subject) == ["drop one", "add both"])
        #expect(store.totals == [GitFileEntry(path: "kept.txt", kind: .added, additions: 1, deletions: 0)])
        #expect(store.selection == .allChanges)
        #expect(store.selectedFiles == store.totals)
        let added = try #require(store.outgoing.last?.hash)
        store.select(added)
        #expect(await eventually { store.files[added] != nil })
        #expect(store.files[added]?.map(\.path) == ["gone.txt", "kept.txt"])
        #expect(store.files[added]?.map(\.kind) == [.added, .added])
    }

    @Test("With push.default=nothing, Push names nothing and says why")
    func pushDefaultNothing() async throws {
        let pushed = try await Pushed()
        try await pushed.disk.git("config", "push.default", "nothing", in: pushed.repo)
        try pushed.disk.write("mine.txt", "mine\n", in: pushed.repo)
        try await pushed.disk.commitAll("mine", in: pushed.repo)

        let store = pushed.pushStore()
        await store.load()
        #expect(store.target == nil)
        #expect(!store.canPush)
        #expect(store.error?.hasPrefix("push.default is nothing") == true)
    }

    @Test("A push remote apart from the upstream's takes the branch, and the upstream stays for pulls")
    func pushToPushRemote() async throws {
        let pushed = try await Pushed()
        let fork = pushed.disk.base.appending(path: "fork.git", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: fork, withIntermediateDirectories: true)
        try await pushed.disk.git("init", "--quiet", "--bare", "--initial-branch=main", in: fork)
        try await pushed.disk.git("remote", "add", "fork", fork.path(percentEncoded: false), in: pushed.repo)
        try await pushed.disk.git("config", "remote.pushDefault", "fork", in: pushed.repo)
        try pushed.disk.write("mine.txt", "mine\n", in: pushed.repo)
        try await pushed.disk.commitAll("mine", in: pushed.repo)

        let store = pushed.pushStore()
        await store.load()
        #expect(store.target == "fork/main")
        #expect(
            store.redirect
                == PushRedirect(branch: "main", upstream: "origin/main", destination: "fork/main", setsUpstream: false)
        )
        #expect(await store.push() != nil)
        #expect(try await pushed.disk.git("log", "-1", "--format=%s", "main", in: fork) == "mine")
        #expect(try await pushed.remoteSubject() == "initial")
        #expect(
            try await pushed.disk.git("rev-parse", "--abbrev-ref", "main@{upstream}", in: pushed.repo)
                == "origin/main"
        )
    }

    @Test("Destination follows push.default, none for nothing; upstream set only when none or accidental")
    func destinations() {
        let main = UpstreamRef(remote: "origin", branch: "main")
        let release = UpstreamRef(remote: "origin", branch: "release/1.2")
        let remotes = ["origin", "fork"]
        func destination(
            _ branch: String,
            _ upstream: UpstreamRef?,
            accidental: Bool = false,
            pushRemote: String? = nil,
            mode: String? = nil,
            remotes: [String] = remotes
        ) -> PushStore.Destination? {
            PushStore.destination(
                of: branch,
                upstream: upstream,
                isAccidental: accidental,
                config: PushStore.PushConfig(remote: pushRemote, mode: PushStore.PushMode(config: mode)),
                remotes: remotes
            )
        }
        #expect(
            destination("main", main)
                == PushStore.Destination(remote: "origin", branch: "main", isUpstream: true, setsUpstream: false)
        )
        #expect(
            destination("hotfix", release)
                == PushStore.Destination(remote: "origin", branch: "hotfix", isUpstream: false, setsUpstream: false)
        )
        #expect(
            destination("hotfix", release, mode: "upstream")
                == PushStore.Destination(remote: "origin", branch: "release/1.2", isUpstream: true, setsUpstream: false)
        )
        #expect(
            destination("feature", main, accidental: true, mode: "upstream")
                == PushStore.Destination(remote: "origin", branch: "feature", isUpstream: false, setsUpstream: true)
        )
        #expect(
            destination("main", main, pushRemote: "fork")
                == PushStore.Destination(remote: "fork", branch: "main", isUpstream: false, setsUpstream: false)
        )
        #expect(
            destination("feature", main, accidental: true, pushRemote: "fork")
                == PushStore.Destination(remote: "fork", branch: "feature", isUpstream: false, setsUpstream: false)
        )
        #expect(
            destination("x", nil, remotes: ["backup"])
                == PushStore.Destination(remote: "backup", branch: "x", isUpstream: false, setsUpstream: true)
        )
        #expect(destination("x", nil, remotes: []) == nil)
        #expect(
            destination("hotfix", release, mode: "tracking")
                == PushStore.Destination(remote: "origin", branch: "release/1.2", isUpstream: true, setsUpstream: false)
        )
        for ownName in ["matching", "current", "simple", "Matching"] {
            #expect(
                destination("hotfix", release, mode: ownName)
                    == PushStore.Destination(remote: "origin", branch: "hotfix", isUpstream: false, setsUpstream: false)
            )
        }
        #expect(destination("main", main, mode: "nothing") == nil)
        #expect(destination("x", nil, mode: "nothing") == nil)
    }

    @Test("A forced push after an amend stops at a commit a fetch brought, and Update then pushes")
    func forcedPushAfterFetch() async throws {
        let pushed = try await Pushed()
        try pushed.disk.write("mine.txt", "mine\n", in: pushed.repo)
        try await pushed.disk.commitAll("mine", in: pushed.repo)
        try await pushed.disk.git("push", "--quiet", "origin", "main", in: pushed.repo)
        try await pushed.theyPush("theirs.txt", "theirs\n")
        // A background fetch before the window opens: the lease alone would overwrite their commit.
        try await pushed.disk.git("fetch", "--quiet", in: pushed.repo)
        try await pushed.disk.git("commit", "--quiet", "--amend", "-m", "mine, amended", in: pushed.repo)

        let store = pushed.pushStore(force: true)
        await store.load()
        #expect(await store.push() == nil)
        #expect(store.phase == .rejected)
        #expect(store.error?.contains("never took in") == true)
        #expect(store.incoming.map(\.subject).contains("theirs"))
        #expect(try await pushed.remoteSubject() == "theirs")

        #expect(await store.update(andPush: true) != nil)
        let history = try await pushed.disk.git("log", "--format=%s", "main", in: pushed.remote)
        #expect(history.contains("theirs") && history.contains("mine, amended"))
    }

    @Test("A forced push stops when the remote moved after the window listed it")
    func forcedPushAfterLoad() async throws {
        let pushed = try await Pushed()
        try pushed.disk.write("mine.txt", "mine\n", in: pushed.repo)
        try await pushed.disk.commitAll("mine", in: pushed.repo)
        try await pushed.disk.git("push", "--quiet", "origin", "main", in: pushed.repo)
        try await pushed.disk.git("commit", "--quiet", "--amend", "-m", "mine, amended", in: pushed.repo)
        let store = pushed.pushStore(force: true)
        await store.load()

        try await pushed.theyPush("theirs.txt", "theirs\n")
        // A fetch while the window is open, and main's reflog made to hold their commit, so that
        // `--force-if-includes` lets it pass: only the tip the window listed tells the remote moved.
        try await pushed.disk.git("fetch", "--quiet", in: pushed.repo)
        let theirs = try await pushed.disk.git("rev-parse", "origin/main", in: pushed.repo)
        let amended = try await pushed.disk.git("rev-parse", "main", in: pushed.repo)
        try await pushed.disk.git("update-ref", "-m", "seen", "refs/heads/main", theirs, in: pushed.repo)
        try await pushed.disk.git("update-ref", "-m", "back", "refs/heads/main", amended, in: pushed.repo)
        #expect(await store.push() == nil)
        #expect(store.phase == .rejected)
        #expect(try await pushed.remoteSubject() == "theirs")
    }

    @Test("Update after a rejected push of a branch without upstream pulls the remote branch of its name")
    func updateWithoutUpstream() async throws {
        let pushed = try await Pushed()
        try await pushed.disk.git("switch", "--quiet", "-c", "feature", in: pushed.repo)
        try pushed.disk.write("mine.txt", "mine\n", in: pushed.repo)
        try await pushed.disk.commitAll("mine", in: pushed.repo)
        try await pushed.disk.git("fetch", "--quiet", in: pushed.theirs)
        try await pushed.disk.git("switch", "--quiet", "-c", "feature", "origin/main", in: pushed.theirs)
        try pushed.disk.write("theirs.txt", "theirs\n", in: pushed.theirs)
        try await pushed.disk.commitAll("theirs", in: pushed.theirs)
        try await pushed.disk.git("push", "--quiet", "origin", "feature", in: pushed.theirs)

        let store = pushed.pushStore()
        await store.load()
        #expect(store.target == "origin/feature")
        #expect(await store.push() == nil)
        #expect(store.phase == .rejected)
        #expect(store.incoming.map(\.subject) == ["theirs"])
        #expect(await store.update(andPush: true) != nil)
        let history = try await pushed.disk.git("log", "--format=%s", "feature", in: pushed.remote)
        #expect(history.contains("theirs") && history.contains("mine"))
    }

    @Test("Update and push keeps clashing changes in the stash and does not push")
    func updateAndPushStopsAtStash() async throws {
        let pushed = try await Pushed()
        try await pushed.theyPush("shared.txt", "theirs\n")
        try pushed.disk.write("mine.txt", "mine\n", in: pushed.repo)
        try await pushed.disk.commitAll("mine", in: pushed.repo)
        try pushed.disk.write("shared.txt", "uncommitted\n", in: pushed.repo)

        let store = pushed.pushStore()
        await store.load()
        #expect(await store.push() == nil)
        #expect(store.phase == .rejected)
        let report = await store.update(andPush: true)
        let stash = try await pushed.disk.git("rev-parse", "refs/stash", in: pushed.repo)
        #expect(report == GitActionReport.keptInStash(stash, updated: "main", pushSkipped: true))
        #expect(report?.title == "Updated main · your changes stay in stash \(stash.prefix(7))")
        #expect(
            report?.detail
                == "They conflict with the update: the clashing files have conflict markers. Nothing was pushed."
        )
        #expect(store.error == nil)
        #expect(try await pushed.remoteSubject() == "theirs")
    }

    // MARK: - Gone upstream

    @Test("A branch whose upstream was deleted and pruned pushes, commits and updates as one without")
    func goneUpstream() async throws {
        let pushed = try await Pushed()
        try await pushed.disk.git("switch", "--quiet", "-c", "feature", in: pushed.repo)
        try pushed.disk.write("feature.txt", "feature\n", in: pushed.repo)
        try await pushed.disk.commitAll("feature work", in: pushed.repo)
        try await pushed.disk.git("push", "--quiet", "--set-upstream", "origin", "feature", in: pushed.repo)
        try await pushed.disk.git("push", "--quiet", "origin", ":feature", in: pushed.theirs)
        try await pushed.disk.git("fetch", "--quiet", "--prune", in: pushed.repo)
        await pushed.project.refreshGit()

        let commit = CommitStore(
            project: pushed.project,
            services: GitScreenServices(details: pushed.disk.client, files: DiskFiles(runner: SystemProcessRunner())),
            allFiles: false,
            message: nil
        )
        await commit.load()
        #expect(commit.upstream == nil)
        #expect(commit.lastCommitIsPushed == false)

        let update = UpdateStore(project: pushed.project, details: pushed.disk.client)
        await update.load()
        #expect(update.canUpdate == false)
        #expect(update.error == "origin/feature, the upstream of feature, is gone from the remote.")

        let store = pushed.pushStore()
        await store.load()
        #expect(store.error == nil)
        #expect(store.target == "origin/feature")
        #expect(store.redirect == nil)
        #expect(store.outgoing.map(\.subject) == ["feature work"])
        #expect(await store.push() != nil)
        #expect(try await pushed.remoteSubject("feature") == "feature work")
    }

    // MARK: - Update project

    @Test("Update with clashing uncommitted changes reports Updated with the stash they stay in, not an error")
    func updateStopsAtStash() async throws {
        let pushed = try await Pushed()
        try await pushed.theyPush("shared.txt", "theirs\n")
        try pushed.disk.write("shared.txt", "uncommitted\n", in: pushed.repo)

        let store = UpdateStore(project: pushed.project, details: pushed.disk.client)
        #expect(await store.start() == .fastForward)
        #expect(store.behind == 1)
        let report = await store.fastForward().report
        let stash = try await pushed.disk.git("rev-parse", "refs/stash", in: pushed.repo)
        #expect(report?.title == "Updated main · your changes stay in stash \(stash.prefix(7))")
        #expect(report?.detail == "They conflict with the update: the clashing files have conflict markers.")
        #expect(report?.keptStash == stash)
        #expect(report?.showsCommits == true)
        #expect(store.error == nil)
        let head = try await pushed.disk.git("rev-parse", "HEAD", in: pushed.repo)
        #expect(try await pushed.disk.git("rev-parse", "origin/main", in: pushed.repo) == head)
    }

    @Test("Untracked files alone are no uncommitted changes to stash: Update counts none and moves the branch")
    func updateWithUntrackedOnly() async throws {
        let pushed = try await Pushed()
        try await pushed.theyPush("shared.txt", "theirs\n")
        try pushed.disk.write("deploy/.env.dev", "local\n", in: pushed.repo)
        try pushed.disk.write("logs/access.log", "line\n", in: pushed.repo)

        let store = UpdateStore(project: pushed.project, details: pushed.disk.client)
        #expect(await store.start() == .fastForward)
        #expect(store.behind == 1)
        #expect(store.uncommitted == 0)
        let report = await store.fastForward().report
        #expect(report?.title == "Updated main: 1 commit")
        #expect(report?.detail == "Fast-forwarded to origin/main")
        #expect(report?.keptStash == nil)
        #expect(store.error == nil)
        let head = try await pushed.disk.git("rev-parse", "HEAD", in: pushed.repo)
        #expect(try await pushed.disk.git("rev-parse", "origin/main", in: pushed.repo) == head)
        await #expect(throws: GitError.self) {
            try await pushed.disk.git("rev-parse", "--verify", "--quiet", "refs/stash", in: pushed.repo)
        }
        let untracked = try await pushed.disk.git("status", "--porcelain", "-uall", in: pushed.repo)
        #expect(untracked.split(separator: "\n").count == 2)
    }

    @Test("With no commits of its own the branch fast-forwards after the fetch, no merge commit whatever merge.ff says")
    func noCommitsOfItsOwnFastForward() async throws {
        let pushed = try await Pushed()
        try await pushed.theyPush("shared.txt", "theirs\n")
        try await pushed.disk.git("config", "merge.ff", "false", in: pushed.repo)

        let store = UpdateStore(project: pushed.project, details: pushed.disk.client)
        // The counts come after the fetch: before it the branch is not behind.
        #expect(await store.start() == .fastForward)
        #expect(store.behind == 1)
        #expect(store.ahead == 0)
        let report = await store.fastForward().report
        #expect(report?.title == "Updated main: 1 commit")
        #expect(report?.showsCommits == true)
        let head = try await pushed.disk.git("rev-parse", "HEAD", in: pushed.repo)
        #expect(try await pushed.disk.git("rev-parse", "origin/main", in: pushed.repo) == head)
    }

    @Test("A commit of the branch's own made after ⌥⌘T read asks for the window: nothing replayed, nothing changed")
    func commitAfterTheReadChooses() async throws {
        let pushed = try await Pushed()
        try await pushed.theyPush("shared.txt", "theirs\n")

        let store = UpdateStore(project: pushed.project, details: pushed.disk.client)
        #expect(await store.start() == .fastForward)
        // An agent commits between the read and the fast-forward.
        try pushed.disk.write("mine.txt", "mine\n", in: pushed.repo)
        let head = try await pushed.disk.commitAll("mine", in: pushed.repo)
        #expect(await store.fastForward() == .diverged)
        #expect(store.error == nil)
        #expect(store.ahead == 1)
        #expect(store.behind == 1)
        #expect(store.canUpdate)
        #expect(try await pushed.disk.git("rev-parse", "HEAD", in: pushed.repo) == head)
    }

    @Test("Up to date after the fetch: no window, and the notice says so")
    func upToDateNeedsNoWindow() async throws {
        let pushed = try await Pushed()

        let store = UpdateStore(project: pushed.project, details: pushed.disk.client)
        #expect(await store.start() == .fastForward)
        let report = await store.fastForward().report
        #expect(report?.title == "main is up to date")
    }

    @Test(
        "Commits on both sides ask for the window, with the branch, its upstream and the counts read, through the host too",
        arguments: [false, true]
    )
    func commitsOnBothSidesChoose(throughHost: Bool) async throws {
        let pushed = try await Pushed(gitThroughHost: throughHost)
        try await pushed.theyPush("shared.txt", "theirs\n")
        try pushed.disk.write("mine.txt", "mine\n", in: pushed.repo)
        let head = try await pushed.disk.commitAll("mine", in: pushed.repo)

        let store = UpdateStore(project: pushed.project, details: pushed.disk.client)
        #expect(await store.start() == .diverged)
        #expect(store.branch == "main")
        #expect(store.upstream == "origin/main")
        #expect(store.behind == 1)
        #expect(store.ahead == 1)
        #expect(store.error == nil)
        #expect(store.canUpdate)
        #expect(try await pushed.disk.git("rev-parse", "HEAD", in: pushed.repo) == head)
    }

    @Test("A branch with no upstream asks for the window, which says why, with no fetch")
    func noUpstreamChoosesToSayWhy() async throws {
        let pushed = try await Pushed()
        try await pushed.disk.git("switch", "--quiet", "-c", "loose", in: pushed.repo)
        await pushed.project.refreshGit()

        let store = UpdateStore(project: pushed.project, details: pushed.disk.client)
        #expect(await store.start() == .cannotUpdate)
        #expect(store.canUpdate == false)
        #expect(store.error == "loose has no upstream branch to update from.")
    }

    @Test("A fetch that fails stops ⌥⌘T before the window, and Update itself stops at it with nothing changed")
    func updateStopsAtFailedFetch() async throws {
        let pushed = try await Pushed()
        try await pushed.theyPush("shared.txt", "theirs\n")
        try await pushed.disk.git("fetch", "--quiet", in: pushed.repo)
        let head = try await pushed.disk.git("rev-parse", "HEAD", in: pushed.repo)
        let gone = pushed.disk.base.appending(path: "gone.git").path(percentEncoded: false)
        try await pushed.disk.git("remote", "set-url", "origin", gone, in: pushed.repo)

        let store = UpdateStore(project: pushed.project, details: pushed.disk.client)
        #expect(await store.start() == .failed)
        #expect(store.error?.hasPrefix("Fetch failed: ") == true)
        #expect(store.phase == .ready)
        #expect(store.canUpdate)
        #expect(await store.update() == nil)
        #expect(store.error?.hasPrefix("Fetch failed: ") == true)
        #expect(store.phase == .ready)
        #expect(try await pushed.disk.git("rev-parse", "HEAD", in: pushed.repo) == head)
    }

    @Test(
        "A changed file the update does not change stays where it is: no stash, the change kept",
        arguments: [false, true]
    )
    func updateLeavesUnmetChanges(throughHost: Bool) async throws {
        let pushed = try await Pushed(gitThroughHost: throughHost)
        try pushed.disk.write("local.txt", "committed\n", in: pushed.repo)
        try await pushed.disk.commitAll("local", in: pushed.repo)
        try await pushed.disk.git("push", "--quiet", "origin", "main", in: pushed.repo)
        try await pushed.theyPush("shared.txt", "theirs\n")
        try pushed.disk.write("local.txt", "uncommitted\n", in: pushed.repo)

        let store = UpdateStore(project: pushed.project, details: pushed.disk.client, mode: .rebase)
        await store.load()
        #expect(store.uncommitted == 1)
        let report = await store.update()
        #expect(report?.title == "Updated main: 1 commit, 1 file")
        #expect(report?.detail == "Rebased onto origin/main")
        let head = try await pushed.disk.git("rev-parse", "HEAD", in: pushed.repo)
        #expect(try await pushed.disk.git("rev-parse", "origin/main", in: pushed.repo) == head)
        #expect(try String(contentsOf: pushed.repo.appending(path: "local.txt"), encoding: .utf8) == "uncommitted\n")
        #expect(try await pushed.disk.git("stash", "list", in: pushed.repo).isEmpty)
    }

    @Test("An update that conflicts is undone and says so")
    func conflictingUpdateIsUndone() async throws {
        let pushed = try await Pushed()
        try await pushed.theyPush("shared.txt", "theirs\n")
        try pushed.disk.write("shared.txt", "mine\n", in: pushed.repo)
        let head = try await pushed.disk.commitAll("mine", in: pushed.repo)

        let store = UpdateStore(project: pushed.project, details: pushed.disk.client, mode: .rebase)
        await store.load()
        #expect(await store.update() == nil)
        #expect(store.error == "The update conflicts in shared.txt; it was undone and nothing changed.")
        #expect(try await pushed.disk.git("rev-parse", "HEAD", in: pushed.repo) == head)
        #expect(try await pushed.disk.git("status", "--porcelain", in: pushed.repo).isEmpty)
    }

    // MARK: - Commit

    @Test("During a merge Commit waits for Continue, which refuses while a file has conflict markers")
    func conflictedFileInCommit() async throws {
        let pushed = try await Pushed()
        try await pushed.disk.git("switch", "--quiet", "-c", "topic", in: pushed.repo)
        try pushed.disk.write("shared.txt", "topic\n", in: pushed.repo)
        try await pushed.disk.commitAll("topic", in: pushed.repo)
        try await pushed.disk.git("switch", "--quiet", "main", in: pushed.repo)
        try pushed.disk.write("shared.txt", "main\n", in: pushed.repo)
        try await pushed.disk.commitAll("main", in: pushed.repo)
        await #expect(throws: GitError.self) {
            try await pushed.disk.git("merge", "--quiet", "topic", in: pushed.repo)
        }

        let store = CommitStore(
            project: pushed.project,
            services: GitScreenServices(details: pushed.disk.client, files: DiskFiles(runner: SystemProcessRunner())),
            allFiles: false,
            message: "Merge topic"
        )
        await store.load()
        #expect(store.changes.map(\.kind) == [.conflicted])
        #expect(store.checked.isEmpty)
        store.toggle(["shared.txt"])
        #expect(store.canCommit == false)
        #expect(await store.commit() == false)
        let operation = try #require(store.operation)
        #expect(operation.conflictedPaths == ["shared.txt"])
        await store.continueOperation(operation)
        #expect(
            store.error
                == "Conflict markers are still in shared.txt: resolve them before committing, or mark it resolved "
                + "with git add in a terminal."
        )
        #expect(try await pushed.disk.git("status", "--porcelain", in: pushed.repo) == "UU shared.txt")
    }
}

extension UpdateStore.FastForward {
    /// The notice of a fast-forward that updated; `nil` otherwise.
    fileprivate var report: GitActionReport? {
        guard case .updated(let report) = self else { return nil }
        return report
    }
}
