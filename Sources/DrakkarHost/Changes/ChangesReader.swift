import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// Reads the changes of a folder a client names by its address: what they are compared with is found as Review finds it.
struct ChangesReader: Sendable {
    let addresses: WorkspaceAddresses
    let git: CLIGitClient
    let deleter: WorkspaceDeleter

    private static let contextLines = 3

    /// What new files may still be read to count their lines: a folder nobody ignored holds any number of them.
    private struct NewFileRoom {
        var files = ChangeLimits.mostFiles
        var bytes = 64 << 20

        mutating func takes(_ size: Int) -> Bool {
            guard files > 0, size <= bytes else { return false }
            files -= 1
            bytes -= size
            return true
        }
    }

    func summary(of address: WorkspaceAddress) async throws -> ChangeSummary {
        ChangeSummary(of: try await compared(at: address, countingNewFilesIn: nil).flatMap(\.files))
    }

    func list(of address: WorkspaceAddress) async throws -> ChangeList {
        let projects = try await compared(at: address, countingNewFilesIn: NewFileRoom())
        let files = projects.flatMap(\.shownFiles)
        return ChangeList(
            repositories: projects.map { project in
                ChangedRepository(
                    name: project.place.name,
                    prefix: project.place.prefix,
                    branch: project.branch,
                    comparedWith: project.comparedWith
                )
            },
            files: Array(files.prefix(ChangeLimits.mostFiles)),
            summary: ChangeSummary(of: files),
            isCut: files.count > ChangeLimits.mostFiles
        )
    }

    @concurrent
    func diff(of path: String, in address: WorkspaceAddress) async throws -> ChangedFileDiff {
        let (project, change) = try await find(path, in: address)
        let folder = project.place.folder
        var diff: FileDiff
        if change.kind == .untracked {
            diff = Self.newFile(change.path, in: folder).diff
        } else {
            if change.additions != nil, case .file(let file) = UnfollowedEntry.find(change.path, in: folder),
                file.size > ChangeLimits.largestDiffedFile
            {
                throw HostError.refused(.tooLarge)
            }
            let paths = [change.path] + (change.oldPath.map { [$0] } ?? [])
            let read = try await git.diff(
                project.target,
                paths: paths,
                contextLines: Self.contextLines,
                in: folder
            )
            let own = read.first { $0.change.path.utf8.elementsEqual(change.path.utf8) }
            diff = own ?? FileDiff(change: change, hunks: [])
        }
        diff.change = project.place.prefixed(change)
        let (kept, isCut) = diff.first(bytes: ChangeLimits.mostDiffBytes)
        let isWholeInDiff = [.untracked, .added].contains(change.kind) && !isCut
        let lines = isWholeInDiff || diff.hunks.isEmpty ? nil : Self.lines(of: change.path, in: folder)
        return ChangedFileDiff(diff: kept, newFileLines: lines, isCut: isCut)
    }

    @concurrent
    func content(of path: String, in address: WorkspaceAddress) async throws -> ChangedFileContent {
        let (project, change) = try await find(path, in: address)
        switch UnfollowedEntry.find(change.path, in: project.place.folder) {
        case .file(let file):
            let limit = ChangeLimits.largestContent
            guard file.size <= limit, let data = try file.rest(atMost: limit) else {
                throw HostError.refused(.tooLarge)
            }
            return ChangedFileContent(kind: .file, data: data)
        case .link(let destination):
            return ChangedFileContent(kind: .link, data: Data(destination.utf8))
        case .other:
            return ChangedFileContent(kind: .notAFile)
        case .missing:
            return ChangedFileContent(kind: .missing)
        }
    }

    private func find(_ path: String, in address: WorkspaceAddress) async throws -> (ComparedProject, FileChange) {
        let found = try await addresses.find(address)
        let places = Self.places(of: found)
        let holding = places.filter { path.utf8.starts(with: $0.prefix.utf8) }.sorted {
            $0.prefix.count > $1.prefix.count
        }
        for place in holding {
            var countsNothing: NewFileRoom?
            let project = try await compare(place, among: places, of: found, room: &countsNothing)
            if let change = project.change(ofListed: path) { return (project, change) }
        }
        throw HostError.notFound
    }

    private func compared(at address: WorkspaceAddress, countingNewFilesIn newFiles: NewFileRoom?) async throws
        -> [ComparedProject]
    {
        let found = try await addresses.find(address)
        let places = Self.places(of: found)
        var room = newFiles
        var projects: [ComparedProject] = []
        for place in places {
            try Task.checkCancellation()
            projects.append(try await compare(place, among: places, of: found, room: &room))
        }
        return projects
    }

    private static func places(of found: WorkspaceAddresses.Found) -> [CopyProject] {
        let (project, workspace) = (found.project, found.workspace)
        let roots = project.rootProjects.map { roots in roots.map { (name: $0.name, path: $0.path) } }
        if let group = workspace.group {
            // An agent there may put a link to another repository in place of one of its folders.
            return CopyProject.of(group, named: roots ?? []).filter { !isLink($0.folder) }
        }
        if workspace.isMain, let roots { return CopyProject.ofMain(roots, root: project.root) }
        guard NestedRepositories.holdsRepository(workspace.path) else { return [] }
        return [CopyProject(name: project.name, prefix: "", folder: workspace.path, root: project.root)]
    }

    @concurrent
    private func compare(
        _ place: CopyProject,
        among places: [CopyProject],
        of found: WorkspaceAddresses.Found,
        room: inout NewFileRoom?
    ) async throws -> ComparedProject {
        let status = place.own(try await git.status(in: place.folder), among: places)
            .excluding(nested: Self.nested(in: found))
        let base = found.workspace.isMain ? nil : try await base(of: place, branch: status.branch, in: found)
        let target: DiffTarget = base.map { .sinceMergeBase(base: $0) } ?? .workingTree
        var listed: Set<[UInt8]> = []
        var files = place.own(try await git.changedFiles(target, in: place.folder), among: places) { $0 }
            .filter { listed.insert(Array($0.path.utf8)).inserted }
        for var change in status.changes where change.kind == .untracked && !NoisePaths.isNoise(change.path) {
            if let group = found.workspace.group, place.prefix.isEmpty,
                RootLinks.isLink(change.path, in: place.folder, root: group.root)
            {
                continue
            }
            guard listed.insert(Array(change.path.utf8)).inserted else { continue }
            if room != nil { change.additions = Self.lineCount(of: change.path, in: place.folder, room: &room) }
            files.append(change)
        }
        return ComparedProject(place: place, branch: status.branch, comparedWith: base, files: files)
    }

    private static func isLink(_ folder: URL) -> Bool {
        var info = stat()
        return lstat(PathKey.plain(folder), &info) != 0 || info.st_mode & S_IFMT == S_IFLNK
    }

    private static func nested(in found: WorkspaceAddresses.Found) -> [String] {
        found.project.listed?.nestedByCopy.first { PathKey.normalized($0.key) == found.workspace.key }?.value ?? []
    }

    private func base(of place: CopyProject, branch: String?, in found: WorkspaceAddresses.Found) async throws
        -> String?
    {
        let refs = (try? await git.refs(in: place.root)) ?? []
        let remote = ReviewBaseLookup.remote
        let byDefault = try? await git.reviewDefaultBranch(remote: remote, for: branch, in: place.root)
        var mainBranch = refs.first(where: \.isCurrent)?.name
        var parent: ReviewBaseLookup.Parent?
        if let entry = found.workspace.entry, let entries = found.project.listed?.entries {
            mainBranch = try await deleter.mergeTarget(of: entry, in: entries, project: place.root).target.branch
            parent = Self.parent(of: entry, in: entries, root: place.root)
        }
        return ReviewBaseLookup(
            branch: branch,
            isMain: false,
            parent: parent,
            defaultBranch: byDefault?.name,
            defaultBranchIsGuessed: byDefault?.isGuessed ?? false,
            mainBranch: mainBranch,
            workspaceBase: place.base,
            branches: Set(refs.filter { $0.kind != .tag }.map(\.name))
        ).base(remote: remote)?.name
    }

    private static func parent(of entry: ClassifiedWorktree, in entries: [ClassifiedWorktree], root: URL)
        -> ReviewBaseLookup.Parent?
    {
        if entry.kind.isWorkspace {
            guard let parent = WorkspaceDeleter.listedParent(of: entry, in: entries)?.worktree, !parent.isPrunable,
                let ref = parent.branch ?? parent.head
            else { return nil }
            return ReviewBaseLookup.Parent(name: parent.path.lastPathComponent, ref: ref)
        }
        return WorkspaceDeleter.copyBase(of: entry, in: entries, root: root).map {
            ReviewBaseLookup.Parent(name: $0.folder.lastPathComponent, ref: $0.ref)
        }
    }

    private static func lineCount(of path: String, in folder: URL, room: inout NewFileRoom?) -> Int? {
        switch UnfollowedEntry.find(path, in: folder) {
        case .file(let file):
            guard file.size <= NewFileDiff.largestFile, room?.takes(file.size) == true,
                let data = try? file.rest(atMost: NewFileDiff.largestFile), let text = try? NewFileDiff.text(of: data)
            else { return nil }
            return DiffDocument.lines(of: text).count
        case .link: return 1
        case .other, .missing: return nil
        }
    }

    private static func newFile(_ path: String, in folder: URL) -> NewFileDiff {
        switch UnfollowedEntry.find(path, in: folder) {
        case .file(let file):
            guard file.size <= NewFileDiff.largestFile else {
                return NewFileDiff(path: path, unreadable: .tooLarge(bytes: file.size))
            }
            let data = try? file.rest(atMost: NewFileDiff.largestFile)
            return data.map { NewFileDiff(path: path, data: $0) } ?? NewFileDiff(path: path)
        case .link(let destination):
            var link = NewFileDiff(path: path, lines: [destination])
            link.diff.hunks[0].lines[0].endsWithoutLineBreak = true
            return link
        case .other, .missing:
            return NewFileDiff(path: path)
        }
    }

    private static func lines(of path: String, in folder: URL) -> [String]? {
        guard case .file(let file) = UnfollowedEntry.find(path, in: folder),
            let data = try? file.rest(atMost: ChangeLimits.mostDiffBytes), let text = try? NewFileDiff.text(of: data)
        else { return nil }
        return DiffDocument.lines(of: text)
    }
}

extension FileDiff {
    fileprivate func first(bytes limit: Int) -> (diff: FileDiff, isCut: Bool) {
        let bytesAroundALine = 64
        var left = limit
        var kept = self
        kept.hunks = []
        for hunk in hunks {
            let fitting = hunk.lines.prefix { line in
                left -= line.text.utf8.count + bytesAroundALine
                return left >= 0
            }
            guard fitting.count < hunk.lines.count else {
                kept.hunks.append(hunk)
                continue
            }
            if !fitting.isEmpty {
                var cut = hunk
                cut.lines = Array(fitting)
                cut.oldCount = fitting.count { $0.kind != .added }
                cut.newCount = fitting.count { $0.kind != .removed }
                kept.hunks.append(cut)
            }
            return (kept, true)
        }
        return (kept, false)
    }
}
