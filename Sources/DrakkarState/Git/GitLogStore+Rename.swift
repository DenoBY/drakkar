import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

@MainActor
protocol BranchRenameRepository: AnyObject {
    var gitClient: any GitClient { get }
    var gitState: ProjectGitState { get }
    var worktrees: ProjectWorktrees { get }
    func originBranch(of name: String, in folder: URL) async throws -> BranchOriginFacts
    func checkBranchName(_ name: String, renaming current: String?, in places: [BranchNamePlace]) async
        -> PushNameCheck
}

extension ProjectStore: BranchRenameRepository {}

/// Where a rename of one local branch happens, read before it starts.
struct BranchRenameTarget {
    /// One repository the rename changes.
    struct Place {
        /// The project in the Git log of a folder of several repositories; `nil` for a single repository.
        var project: String?
        var store: any BranchRenameRepository
        /// The repository's main checkout.
        var folder: URL
    }

    /// The branch's name now.
    var branch: String
    var holder: BranchRenameHolder
    /// The branch's own repository, or every project of the workspace of several repositories that has it.
    var places: [Place]
}

/// What origin has of a branch in one repository of a rename: ``ProjectStore/originBranch(of:in:)``.
struct BranchOriginFacts {
    /// The branch on origin Rename on origin too renames.
    var branch: String?
    /// The branch's upstream as its config has it.
    var tracking: BranchTracking?
    /// The upstream when it is origin's main branch, which stays the upstream: `origin/main`.
    var keptMain: String?
}

/// Renaming a local branch of the Git log, and Retry of what origin refused: each project's branch in its own
/// repository.
extension GitLogStore {
    /// Returns why the local branch `key` must not be renamed now, for its menu item and the Rename branch
    /// window; `nil` when it may, and for a remote branch, which has no Rename.
    package func renameRefusal(of key: BranchKey) -> BranchRenameRefusal? {
        guard let name = Self.localName(of: key.ref) else { return nil }
        return store(of: key.project)?.renameRefusal(ofBranch: name)
    }

    /// Renames the local branch `key` to `newName`, here and, when `onOrigin` is on and the branch tracks a
    /// branch of origin, on origin too.
    ///
    /// A branch checked out in a workspace is renamed there and its marker follows; one of a workspace of
    /// several repositories is renamed in every project, all or none. On origin the new name is pushed and
    /// tracked, then the old one deleted while origin has it at the commit just fetched, and only when origin's
    /// new branch holds that commit: commits someone pushed there are never lost. The star and the Branch filter
    /// move to the new name.
    ///
    /// - Parameters:
    ///   - key: The local branch.
    ///   - newName: Its new name.
    ///   - onOrigin: Rename on origin too.
    /// - Returns: What happened, here and on origin.
    /// - Throws: Why nothing was renamed: the name, an agent at work, git's refusal.
    package func renameBranch(_ key: BranchKey, to newName: String, onOrigin: Bool) async throws(BranchRenameError)
        -> BranchRenameResult
    {
        guard !isChangingBranches else { throw BranchRenameError("Branches are changing. Try again in a moment.") }
        isChangingBranches = true
        defer { isChangingBranches = false }
        guard let old = Self.localName(of: key.ref), let target = renameTarget(of: old, in: key.project) else {
            throw BranchRenameError("The branch is gone.")
        }
        guard newName != old else { throw BranchRenameError("\(old) has that name already.") }
        if let refusal = renameRefusal(of: key) { throw BranchRenameError(refusal.sentence) }
        let facts = try await originFacts(of: target)
        let check = await checkName(newName, of: target, facts: facts, onOrigin: onOrigin)
        if let problem = check.problem(for: newName) { throw BranchRenameError(problem) }
        // Re-check after await: the branch may have gone to another copy, or an agent woken up, meanwhile.
        guard renameTarget(of: old, in: key.project)?.holder == target.holder else {
            throw BranchRenameError("\(old) changed meanwhile. Try again.")
        }
        if let refusal = renameRefusal(of: key) { throw BranchRenameError(refusal.sentence) }
        try await renameLocally(target, to: newName)

        // A reload in flight read the refs before the rename: it would take the stars off both names.
        dropReloadsInFlight()
        for place in target.places {
            place.store.gitState.moveFavourite(from: "refs/heads/\(old)", to: "refs/heads/\(newName)")
        }
        moveBranchFilter(from: old, to: newName, renamedIn: Set(target.places.map(\.project)))
        var ends: [BranchRenameEnd] = []
        for (place, fact) in zip(target.places, facts) {
            let origin = await originEnd(of: fact, renamingTo: newName, onOrigin: onOrigin, in: place)
            var end = BranchRenameEnd(project: place.project, origin: origin, originBranch: fact.branch)
            end.tracking = await tracking(of: newName, in: place)
            ends.append(end)
        }
        moveRemoteFavourites(of: ends, to: newName)
        await reloadAfterBranchChange(in: Set(target.places.map(\.project)))
        return BranchRenameResult(oldName: old, newName: newName, ends: ends)
    }

    /// Does again on origin what it refused in a rename: pushes the new name, which carries what was brought
    /// into the branch since, then deletes the old one once origin's new branch holds every commit of it.
    ///
    /// Nothing is done on origin unless every repository still has the branch under its new name, tracking what
    /// it did, and the branch holds every commit origin's old branch has.
    ///
    /// - Parameter retry: The result's ``BranchRenameResult/retry``.
    /// - Returns: What happened on origin this time.
    /// - Throws: Why nothing was done.
    package func retryRenameOnOrigin(_ retry: BranchRenameRetry) async throws(BranchRenameError)
        -> BranchRenameResult
    {
        guard !isChangingBranches else { throw BranchRenameError("Branches are changing. Try again in a moment.") }
        isChangingBranches = true
        defer { isChangingBranches = false }
        let new = retry.newName
        var steps: [RetryStep] = []
        for end in retry.ends {
            steps.append(try await retryStep(of: end, in: retry))
        }
        var ends: [BranchRenameEnd] = []
        for step in steps {
            var end = step.end
            // Pushed even when origin has the new name: commits brought in since are not there yet.
            if let failure = await pushNewName(new, in: step.place, pushedBefore: end.origin.isPushed) {
                end.origin = failure
            } else {
                end.origin = await deleteOnOrigin(step.branch, at: step.seen, keeping: new, in: step.place)
            }
            end.tracking = await tracking(of: new, in: step.place)
            ends.append(end)
        }
        dropReloadsInFlight()
        moveRemoteFavourites(of: ends, to: new)
        await reloadAfterBranchChange(in: Set(ends.map(\.project)))
        return BranchRenameResult(oldName: retry.oldName, newName: new, ends: ends)
    }

    // MARK: - Steps

    /// One repository of a Retry on origin, checked: where it runs and the commit origin's old branch is at.
    private struct RetryStep {
        var end: BranchRenameEnd
        var place: BranchRenameTarget.Place
        /// origin's old branch.
        var branch: String
        /// `nil` when origin no longer has the old branch.
        var seen: String?
    }

    /// Checks that Retry on origin may run in the repository of `end`: the branch has its new name there, tracks
    /// what it did, and holds every commit of origin's old branch, fetched now.
    private func retryStep(of end: BranchRenameEnd, in retry: BranchRenameRetry) async throws(BranchRenameError)
        -> RetryStep
    {
        let new = retry.newName
        let nothingDone = "Nothing was done on origin."
        guard let store = store(of: end.project), let folder = project?.repositoryFolder(of: end.project),
            let branch = end.originBranch
        else { throw BranchRenameError("The project of \(new) is gone. \(nothingDone)") }
        let git = store.services.git
        do {
            guard try await git.branchExists(new, in: folder) else {
                throw BranchRenameError("\(new) was renamed or deleted since. \(nothingDone)")
            }
            guard try await git.tracking(of: new, in: folder) == end.tracking else {
                throw BranchRenameError("\(new) tracks another branch since. \(nothingDone)")
            }
            let seen = try await git.fetchRemoteBranch(branch, remote: ProjectStore.originRemote, in: folder)
            if let seen, !(try await git.isAncestor(seen, of: "refs/heads/\(new)", in: folder)) {
                throw BranchRenameError(
                    "origin has commits \(retry.oldName) doesn't have. Bring them into \(new), then retry."
                )
            }
            let place = BranchRenameTarget.Place(project: end.project, store: store, folder: folder)
            return RetryStep(end: end, place: place, branch: branch, seen: seen)
        } catch let error as BranchRenameError {
            throw error
        } catch {
            throw BranchRenameError("\(ErrorText.of(error)) \(nothingDone)")
        }
    }

    /// Where a rename of the local branch `name` of the project `project` happens; `nil` when the project is gone.
    func renameTarget(of name: String, in project: String?) -> BranchRenameTarget? {
        guard let owner = store(of: project), let folder = self.project?.repositoryFolder(of: project) else {
            return nil
        }
        let holder = owner.renameHolder(of: name)
        guard case .group(let root, let workspace) = holder else {
            return BranchRenameTarget(
                branch: name,
                holder: holder,
                places: [.init(project: project, store: owner, folder: folder)]
            )
        }
        let places = root.groupMembers(of: workspace).map { member in
            BranchRenameTarget.Place(project: member.place.name, store: member.store, folder: member.store.project.root)
        }
        return BranchRenameTarget(branch: name, holder: holder, places: places)
    }

    /// Reads what origin has of the branch in each place of `target`.
    func originFacts(of target: BranchRenameTarget) async throws(BranchRenameError) -> [BranchOriginFacts] {
        var facts: [BranchOriginFacts] = []
        for place in target.places {
            do {
                facts.append(try await place.store.originBranch(of: target.branch, in: place.folder))
            } catch {
                throw BranchRenameError(git: error, command: "git config")
            }
        }
        return facts
    }

    /// Checks `name` for the branch of `target`: free in every place, and on origin where Rename on origin too
    /// renames a branch there.
    func checkName(_ name: String, of target: BranchRenameTarget, facts: [BranchOriginFacts], onOrigin: Bool) async
        -> PushNameCheck
    {
        guard let first = target.places.first else { return .free }
        let several = target.places.count > 1
        let places = zip(target.places, facts).map { place, fact in
            BranchNamePlace(
                project: several ? place.project : nil,
                folder: place.folder,
                mainBranch: nil,
                checksOrigin: onOrigin && fact.branch != nil
            )
        }
        return await first.store.checkBranchName(name, renaming: target.branch, in: places)
    }

    /// Renames the local branch where it is checked out: in its workspace, in every project of a workspace of
    /// several repositories, or in the repository.
    private func renameLocally(_ target: BranchRenameTarget, to name: String) async throws(BranchRenameError) {
        let old = target.branch
        do {
            switch target.holder {
            case .nowhere, .main:
                guard let place = target.places.first else { return }
                try await place.store.gitClient.renameBranch(old, to: name, in: place.folder)
            case .copy(let copy):
                guard let owner = target.places.first?.store else { return }
                try await owner.worktrees.renameBranch(of: copy, from: old, to: name)
            case .group(let root, let workspace):
                guard let members = root.groupMembers(of: workspace, allOn: old) else {
                    throw BranchRenameError("\(workspace.name) changed meanwhile. Try again.")
                }
                try await root.renameGroupBranch(of: workspace, members: members, from: old, to: name)
            }
        } catch let error as BranchRenameError {
            throw error
        } catch {
            throw BranchRenameError(git: error, command: "git branch --move \(old) \(name)")
        }
    }

    /// Does on origin what a rename to `name` asks of one repository: renames the branch there with Rename on
    /// origin too, else leaves it, the upstream still.
    private func originEnd(
        of fact: BranchOriginFacts,
        renamingTo name: String,
        onOrigin: Bool,
        in place: BranchRenameTarget.Place
    ) async -> BranchRenameOrigin {
        if let branch = fact.branch {
            return onOrigin
                ? await renameOnOrigin(branch, to: name, in: place)
                : .kept(upstream: "\(ProjectStore.originRemote)/\(branch)")
        }
        return fact.keptMain.map { .kept(upstream: $0) } ?? .notOnOrigin
    }

    /// Pushes `name` to origin under that name, tracks it there, then deletes origin's `branch`.
    private func renameOnOrigin(_ branch: String, to name: String, in place: BranchRenameTarget.Place) async
        -> BranchRenameOrigin
    {
        if let failure = await pushNewName(name, in: place, pushedBefore: false) { return failure }
        do {
            let git = place.store.gitClient
            let seen = try await git.fetchRemoteBranch(branch, remote: ProjectStore.originRemote, in: place.folder)
            return await deleteOnOrigin(branch, at: seen, keeping: name, in: place)
        } catch {
            return .failed(message: ErrorText.of(error), pushed: true)
        }
    }

    /// Pushes the local branch `name` to origin under its own name, never forced, and makes it the upstream.
    ///
    /// - Parameters:
    ///   - name: The local branch.
    ///   - place: Its repository.
    ///   - pushedBefore: True when origin has the name from an earlier push, which a refusal leaves there.
    /// - Returns: The failure when origin refused, `nil` once it has the branch.
    private func pushNewName(_ name: String, in place: BranchRenameTarget.Place, pushedBefore: Bool) async
        -> BranchRenameOrigin?
    {
        do {
            try await place.store.gitClient.push(
                PushRequest(remote: ProjectStore.originRemote, branch: name, remoteBranch: name, setUpstream: true),
                in: place.folder
            )
            return nil
        } catch {
            return .failed(message: ErrorText.of(error), pushed: pushedBefore)
        }
    }

    /// Deletes origin's `branch` while origin has it at `seen`, once origin's `name` holds `seen`.
    ///
    /// origin's `name` is read from origin now: the local branch may hold commits it does not. A branch origin no
    /// longer has counts as gone.
    private func deleteOnOrigin(
        _ branch: String,
        at seen: String?,
        keeping name: String,
        in place: BranchRenameTarget.Place
    ) async -> BranchRenameOrigin {
        // The new name on origin is the same branch: deleting it would undo the push.
        guard let seen, branch != name else { return .renamed }
        let git = place.store.gitClient
        do {
            guard let kept = try await git.fetchRemoteBranch(name, remote: ProjectStore.originRemote, in: place.folder)
            else { return .failed(message: "origin no longer has \(name).", pushed: false) }
            guard try await git.isAncestor(seen, of: kept, in: place.folder) else { return .oldAhead }
            try await git.deleteRemoteBranch(branch, remote: ProjectStore.originRemote, at: seen, in: place.folder)
            return .renamed
        } catch {
            return .failed(message: ErrorText.of(error), pushed: true)
        }
    }

    /// The upstream of the local branch `name`, `nil` when git cannot tell.
    private func tracking(of name: String, in place: BranchRenameTarget.Place) async -> BranchTracking? {
        do {
            return try await place.store.gitClient.tracking(of: name, in: place.folder)
        } catch {
            gitLog.error("Upstream of a renamed branch unread", error: error)
            return nil
        }
    }

    /// Moves the star of origin's old branch to the new name where origin no longer has the old one.
    private func moveRemoteFavourites(of ends: [BranchRenameEnd], to name: String) {
        let remote = "refs/remotes/\(ProjectStore.originRemote)/"
        for end in ends where end.origin == .renamed {
            guard let branch = end.originBranch, branch != name else { continue }
            store(of: end.project)?.gitState.moveFavourite(from: remote + branch, to: remote + name)
        }
    }

    /// Moves the Branch filter from `old` to `name` where every project it showed the branch in renamed it.
    private func moveBranchFilter(from old: String, to name: String, renamedIn renamed: Set<String?>) {
        var moved = filters
        for (index, branch) in filters.branches.enumerated() where branch.ref == old {
            let showing: [String?] =
                if let only = branch.project {
                    [only]
                } else {
                    projectOrder.filter { project in
                        refs(of: project).contains { $0.kind == .local && $0.name == old }
                    }
                }
            if showing.allSatisfy(renamed.contains) { moved.branches[index].ref = name }
        }
        filters = moved
    }

    /// The short name of the local branch `ref` names: `feature/a` for `refs/heads/feature/a`; `nil` for another
    /// ref.
    static func localName(of ref: String) -> String? {
        let prefix = "refs/heads/"
        guard ref.hasPrefix(prefix), ref.count > prefix.count else { return nil }
        return String(ref.dropFirst(prefix.count))
    }
}
