import DrakkarModel
import DrakkarServices
import Foundation

/// The projects of a copy of a folder of several repositories, and the base the copy or the project picked among them
/// is compared with.
extension ReviewChanges {
    /// The base "vs" compares the copy with: the one picked in the base list, else the found one; `nil` when there is
    /// none, and Review shows only uncommitted changes.
    ///
    /// A copy of several repositories has one only while Review shows a single project: that project's.
    package var compareBase: String? {
        if let branch { return branch.name }
        guard places.isEmpty else { return shownSlice?.compareBase }
        return delegate?.memory.pickedBases[ReviewStore.branchKey(copy)] ?? foundBase?.name
    }

    /// The repositories of the copy when it is a copy of a folder of several; empty for any other copy.
    package var places: [CopyProject] {
        guard let project = delegate?.project else { return [] }
        return project.projects(of: copy)
    }

    /// True when CHANGED FILES heads each project's files with a row of its own: the copy holds several.
    package var showsProjects: Bool {
        places.count > 1
    }

    /// The project rows of CHANGED FILES for every project of the copy, as ``treeProjects`` without a pick.
    var allTreeProjects: [ReviewTreeProject] {
        let projects = places
        guard projects.count > 1, commit == nil else { return [] }
        return projects.map { project in
            let base = comparison == .sinceBase ? slice(of: project.prefix)?.compareBase : nil
            return ReviewTreeProject(name: project.name, prefix: project.prefix, base: base)
        }
    }

    /// What was read of the copy's project with the prefix `prefix`, `nil` before it is read.
    package func slice(of prefix: String) -> ReviewProjectSlice? {
        projects.first { $0.project.prefix == prefix }
    }

    /// True when "vs" has a base to compare with: the copy's, or in a copy of several that of any project.
    package var canCompareWithBase: Bool {
        guard !places.isEmpty else { return compareBase != nil }
        return shownSlice.map { $0.compareBase != nil } ?? projects.contains { $0.compareBase != nil }
    }

    /// What the stores of the copy's projects last read of them; empty for a copy of one repository.
    ///
    /// When it changes, git saw a project change and the review reads it again.
    package var projectsSignature: [Int] {
        guard let project = delegate?.project else { return [] }
        return places.flatMap { place -> [Int] in
            guard let store = project.reviewedRepository(of: place) else { return [] }
            let key = PathKey.normalized(place.folder)
            let worktree = copy.isMain ? store.main : store.copies.first { PathKey.normalized($0.path) == key }
            guard let worktree else { return [] }
            let uncommitted = worktree.isMain ? store.reviewGit.uncommittedCount : worktree.uncommittedCount ?? -1
            return [
                worktree.gitRevision, uncommitted, worktree.additions, worktree.deletions, worktree.changedFiles,
            ]
        }
    }

    /// The one project of a copy of several holding a single one; the review then shows it as a copy of one.
    var soleProject: ReviewProjectSlice? {
        projects.count == 1 ? projects.first : nil
    }

    /// The prefix of the project the panel of a copy of several shows alone, `nil` for All projects; never while
    /// a commit, which is one project's, is shown.
    package var shownProject: String? {
        guard commit == nil, let prefix = branch?.project ?? delegate?.memory.pickedProjects[key] else {
            return nil
        }
        let projects = places
        guard projects.count > 1, projects.contains(where: { $0.prefix == prefix }) else { return nil }
        return prefix
    }

    /// What was read of the one project Review shows as a copy of one: the only project of the copy, or the one
    /// picked in the panel; `nil` while it shows several.
    var shownSlice: ReviewProjectSlice? {
        soleProject ?? shownProject.flatMap(slice(of:))
    }

    /// Picks the project of `file` when the panel picked another one: a file asked for shows with its project.
    func showProject(of file: ReviewFile) {
        guard let shown = shownProject, file.projectPrefix != shown else { return }
        delegate?.memory.pickedProjects[key] = file.projectPrefix
        takeShownProject()
    }

    /// Takes the comparison, the base and the commits ahead of the projects shown: the picked one's, else of all
    /// of them.
    ///
    /// A project without a base shows its uncommitted changes, as a copy without one does, while "vs" stays the
    /// copy's choice for the other projects.
    func takeShownProject() {
        guard let delegate, !projects.isEmpty, !comparison.isReadOnly else { return }
        let shown = shownSlice
        foundBase = shown?.foundBase
        commitsAhead = shown?.commitsAhead ?? projects.reduce(0) { $0 + $1.commitsAhead }
        baseAhead = shown?.baseAhead ?? 0
        let wanted = delegate.memory.comparisons[key] ?? .initial(kind: copy.kind)
        let comparison = canCompareWithBase ? wanted : .uncommitted
        if self.comparison != comparison { self.comparison = comparison }
    }

    var otherSide: ReviewedBranch? {
        compareBase.map { ReviewedBranch(name: $0, project: shownSlice?.project.prefix ?? "") }
    }

    func takeSides(of own: ReviewChanges, showing branch: ReviewedBranch) {
        foundBase = own.foundBase
        projects = own.projects
        guard !hasEnded else { return }
        folderBranch = own.branch == nil ? (own.shownSlice?.facts ?? own.facts)?.branch : own.folderBranch
    }

    func takeProjects(of left: ReviewChanges) {
        guard projects.isEmpty, !left.projects.isEmpty else { return }
        projects = left.projects.map { slice in
            var slice = slice
            if let branch = left.branch, slice.project.prefix == branch.project { slice.compareBase = branch.name }
            return slice
        }
        takeShownProject()
    }
}
