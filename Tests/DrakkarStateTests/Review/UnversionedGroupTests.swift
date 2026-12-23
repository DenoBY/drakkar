import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@Suite("UNVERSIONED group of CHANGED FILES")
struct UnversionedGroupTests {
    private func file(_ path: String, _ kind: FileChangeKind = .modified, additions: Int = 1) -> ReviewFile {
        ReviewFile(path: path, kind: kind, additions: additions, deletions: 1)
    }

    private var files: [ReviewFile] {
        [
            file("src/new.py", .untracked, additions: 7),
            file("src/conn.py"),
            file("notes/a.md", .untracked, additions: 3),
            file("README.md"),
            file("scratch.py", .untracked, additions: 2),
        ]
    }

    @Test("Untracked files go into the group, the last row; closed, it shows no files")
    func closedGroup() {
        let rows = ReviewTree.groupedRows(files, openUnversioned: [])
        #expect(
            rows == [
                .folder(path: "src", name: "src", depth: 0, fileCount: 1),
                .file(file("src/conn.py"), depth: 1),
                .file(file("README.md"), depth: 0),
                .unversioned(fileCount: 3),
            ]
        )
    }

    @Test("Open, the group shows its own tree one level down; a folder in it has its own key")
    func openGroup() {
        let rows = ReviewTree.groupedRows(files, openUnversioned: [""])
        let inside = Array(rows.drop { $0 != .unversioned(fileCount: 3) }.dropFirst())
        #expect(
            inside == [
                .folder(path: "notes", name: "notes", depth: 1, fileCount: 1, isUnversioned: true),
                .file(file("notes/a.md", .untracked, additions: 3), depth: 2),
                .folder(path: "src", name: "src", depth: 1, fileCount: 1, isUnversioned: true),
                .file(file("src/new.py", .untracked, additions: 7), depth: 2),
                .file(file("scratch.py", .untracked, additions: 2), depth: 1),
            ]
        )
        let keys = rows.map(\.key)
        #expect(Set(keys).count == keys.count)
        #expect(inside[2].scope == .unversionedFolder("src"))
        #expect(rows[0].scope == .folder("src"))
        #expect(rows[3].scope == .unversioned)
    }

    @Test("Picking an untracked file opens the folders on the way to it")
    func revealOpensTheWay() {
        let untracked = files.filter { $0.kind == .untracked }
        let prefix = ReviewTreeRow.unversionedKey + "/"
        var collapsed: Set<String> = [prefix + "src", prefix + "notes"]
        ReviewTree.revealFolders(to: "src/new.py", in: untracked, keyPrefix: prefix, collapsed: &collapsed)
        #expect(collapsed == [prefix + "notes"])
    }

    @Test("Without untracked files there is no group; files order tracked ones first")
    func noGroupAndOrder() {
        let tracked = files.filter { $0.kind != .untracked }
        #expect(!ReviewTree.groupedRows(tracked, openUnversioned: []).contains(.unversioned(fileCount: 0)))
        #expect(ReviewTree.groupedRows(tracked, openUnversioned: [""]) == ReviewTree.rows(tracked))
        #expect(
            ReviewTree.ordered(files).map(\.path) == [
                "src/conn.py", "README.md", "notes/a.md", "src/new.py", "scratch.py",
            ]
        )
    }

    @Test("A folder key in `collapsed` closes the tracked folder or the group's, not both")
    func foldersFoldApart() {
        let groupSrc = ReviewTree.groupedRows(files, openUnversioned: [""])
            .first { $0.scope == .unversionedFolder("src") }
        let key = try? #require(groupSrc?.key)
        let rows = ReviewTree.groupedRows(files, collapsed: [key ?? ""], openUnversioned: [""])
        #expect(rows.contains(.file(file("src/conn.py"), depth: 1)))
        #expect(!rows.contains { $0.path == "src/new.py" })
        #expect(ReviewTree.folders(files).count == 3)
    }

    /// `path` of the project with the prefix `prefix`, as a copy of several repositories names it.
    private func file(in prefix: String, _ path: String, _ kind: FileChangeKind = .modified) -> ReviewFile {
        var file = file(prefix + path, kind)
        file.projectPrefix = prefix
        return file
    }

    @Test("In a copy of several CHANGED FILES heads only projects with tracked files, UNVERSIONED those with new ones")
    func severalProjects() {
        let projects = ["api/", "web/", "docs/"].map { ReviewTreeProject(name: String($0.dropLast()), prefix: $0) }
        let files = [
            file(in: "api/", "a.py"),
            file(in: "web/", "b.ts"),
            file(in: "web/", "todo.md", .untracked),
            file(in: "docs/", "notes/x.md", .untracked),
        ]
        let closed = ReviewTree.groupedRows(files, projects: projects, openUnversioned: [])
        #expect(
            closed == [
                .project(projects[0], additions: 1, deletions: 1),
                .file(files[0], depth: 1),
                .project(projects[1], additions: 1, deletions: 1),
                .file(files[1], depth: 1),
                .unversioned(fileCount: 2),
            ]
        )
        #expect(closed.last?.scope == .unversioned)
        let open = ReviewTree.groupedRows(files, projects: projects, openUnversioned: [""])
        let inside = Array(open.drop { $0 != .unversioned(fileCount: 2) }.dropFirst())
        #expect(
            inside == [
                .unversionedProject(projects[1]),
                .file(files[2], depth: 2),
                .unversionedProject(projects[2]),
                .folder(path: "docs/notes", name: "notes", depth: 2, fileCount: 1, isUnversioned: true),
                .file(files[3], depth: 3),
            ]
        )
        #expect(inside[0].scope == .projectUnversioned("web/"))
        #expect(inside[0].scope.files(in: files) == [files[2]])
        let keys = open.map(\.key)
        #expect(Set(keys).count == keys.count)
        // web's row in UNVERSIONED folds apart from its row in CHANGED FILES.
        let folded = ReviewTree.groupedRows(
            files,
            projects: projects,
            collapsed: [inside[0].key],
            openUnversioned: [""]
        )
        #expect(folded.contains(.file(files[1], depth: 1)))
        #expect(!folded.contains(.file(files[2], depth: 2)))
        let all = ReviewTree.folders(files, projects: projects)
        #expect(all.isSuperset(of: [inside[0].key, inside[2].key, ReviewTreeRow.projectKey + "web/"]))
        #expect(
            ReviewTree.ordered(files, projects: projects).map(\.path)
                == ["api/a.py", "web/b.ts", "web/todo.md", "docs/notes/x.md"]
        )
        let nodes = open.map { $0.node(collapsed: [], openUnversioned: [""]) }
        let docsFile = open.count - 1
        #expect(TreeNavigation.step(.left, from: docsFile, in: nodes) == .move(to: docsFile - 1))
        #expect(TreeNavigation.step(.up, from: open.count - 5, in: nodes) == .move(to: open.count - 7))
    }

    @Test("A copy of several with only new files has no project row in CHANGED FILES, its projects in UNVERSIONED")
    func severalProjectsOnlyUntracked() {
        let projects = ["api/", "web/"].map { ReviewTreeProject(name: String($0.dropLast()), prefix: $0) }
        let files = [file(in: "web/", "todo.md", .untracked)]
        #expect(ReviewTree.groupedRows(files, projects: projects, openUnversioned: []) == [.unversioned(fileCount: 1)])
        #expect(
            ReviewTree.groupedRows(files, projects: projects, openUnversioned: [""])
                == [.unversioned(fileCount: 1), .unversionedProject(projects[1]), .file(files[0], depth: 2)]
        )
    }

    @Test("Counts, Add to git and Delete… of a scope: folders cover their own group only")
    func scopes() {
        let groups = ReviewFileGroups(files)
        #expect(groups.tracked.count == 2)
        #expect(groups.unversioned.count == 3)
        #expect(groups.additions == 2)
        #expect(groups.deletions == 2)
        #expect(ReviewScope.folder("src").files(in: files).map(\.path) == ["src/conn.py"])
        #expect(ReviewScope.unversionedFolder("src").files(in: files).map(\.path) == ["src/new.py"])
        #expect(ReviewScope.unversioned.files(in: files).count == 3)
        #expect(ReviewScope.unversioned.path == nil)
    }

    @Test("Expand all leaves a closed group closed; Collapse all has the group to close while it is open")
    func folds() {
        let closed = ReviewTree.groupedRows(files, openUnversioned: [])
        #expect(
            ReviewTree.folds(closed, collapsed: [], openUnversioned: [])
                == TreeFolds(canExpand: false, canCollapse: true)
        )
        let all = ReviewTree.folders(files)
        let folded = ReviewTree.groupedRows(files, collapsed: all, openUnversioned: [])
        #expect(
            ReviewTree.folds(folded, collapsed: all, openUnversioned: [])
                == TreeFolds(canExpand: true, canCollapse: false)
        )
        let open = ReviewTree.groupedRows(files, collapsed: ["src"], openUnversioned: [""])
        let onlyGroup = Set(all.filter { $0 != "src" })
        let openFolded = ReviewTree.groupedRows(files, collapsed: all, openUnversioned: [""])
        #expect(ReviewTree.folds(openFolded, collapsed: all, openUnversioned: [""]).canCollapse)
        #expect(ReviewTree.folds(open, collapsed: ["src"], openUnversioned: [""]).canExpand)
        #expect(!onlyGroup.isEmpty)
    }

    @Test("← walks from a file in the group to its folder and closes it, never onto the group")
    func keys() {
        let rows = ReviewTree.groupedRows(files, openUnversioned: [""])
        let nodes = rows.map { $0.node(collapsed: [], openUnversioned: [""]) }
        let group = rows.firstIndex(of: .unversioned(fileCount: 3)) ?? -1
        let newFile = rows.firstIndex { $0.path == "src/new.py" } ?? -1
        let srcFolder = newFile - 1
        #expect(TreeNavigation.step(.left, from: newFile, in: nodes) == .move(to: srcFolder))
        #expect(TreeNavigation.step(.left, from: srcFolder, in: nodes) == .collapse(srcFolder))
        let notes = group + 1
        #expect(TreeNavigation.step(.left, from: notes, in: nodes) == .collapse(notes))
        let foldedNotes = rows.map { $0.node(collapsed: [rows[notes].key], openUnversioned: [""]) }
        #expect(TreeNavigation.step(.left, from: notes, in: foldedNotes) == nil)
        #expect(TreeNavigation.step(.up, from: notes, in: nodes) == .move(to: group - 1))
    }

    @Test("The fold is kept per copy and starts closed")
    func perCopy() {
        var folds = CopyFolds()
        #expect(!folds.isOpen(in: "/p"))
        folds.set(true, in: "/p")
        #expect(folds.isOpen(in: "/p"))
        #expect(!folds.isOpen(in: "/p/.worktrees/ws-1"))
    }
}

@MainActor
@Suite("UNVERSIONED group in the Review store", .hangGuard)
struct UnversionedReviewTests {
    /// An open review and the harness that keeps its project: a review whose project is gone never
    /// ends a reload.
    private struct Opened {
        let harness: ReviewHarness
        let review: ReviewStore
        let project: ProjectStore
    }

    /// Shows the changes of the main checkout with the first tracked file in the preview tab, or none when nothing
    /// tracked changed.
    private func open(_ repository: ReviewRepository) async -> Opened {
        let harness = ReviewHarness(repository)
        let (project, review) = await harness.open()
        review.review(project.main)
        #expect(await eventually { !review.isLoading })
        if !review.groups.tracked.isEmpty { #expect(await review.showsFirstFile()) }
        return Opened(harness: harness, review: review, project: project)
    }

    @Test("With tracked changes the group starts closed and next file stops before it; opening a file of it opens it")
    func startsClosed() async throws {
        var repository = ReviewRepository()
        repository.diffs = [modifiedDiff("a.py"), modifiedDiff("b.py")]
        repository.untracked = ["new.py"]
        let opened = await open(repository)
        let review = opened.review
        #expect(review.changes?.openUnversioned.isEmpty == true)
        #expect(review.selection?.file.path == "a.py")
        #expect(review.groups.tracked.count == 2)
        #expect(review.changes?.shownFiles.map(\.path) == ["a.py", "b.py"])
        #expect(review.changes?.file(1, from: "a.py") == "b.py")
        #expect(review.changes?.file(1, from: "b.py") == nil)
        review.select("new.py")
        #expect(await eventually { review.selection?.file.path == "new.py" })
        #expect(review.changes?.openUnversioned == [""])
        #expect(review.changes?.file(-1, from: "new.py") == "b.py")
        withExtendedLifetime(opened) {}
    }

    @Test("With only untracked files the group starts closed and no file is shown until one is picked")
    func onlyUntracked() async throws {
        var repository = ReviewRepository()
        repository.untracked = ["b.py", "a.py"]
        let opened = await open(repository)
        let review = opened.review
        #expect(review.changes?.openUnversioned.isEmpty == true)
        #expect(review.selection == nil)
        #expect(review.changes?.shownFiles.isEmpty == true)
        review.select("a.py")
        #expect(await eventually { review.selection?.file.path == "a.py" })
        #expect(review.changes?.openUnversioned == [""])
        review.reload()
        #expect(await eventually { !review.isLoading })
        #expect(review.selection?.file.path == "a.py")
        withExtendedLifetime(opened) {}
    }

    @Test("A launch that restores the tab of an untracked file keeps the group closed")
    func restoredUntracked() async throws {
        var repository = ReviewRepository()
        repository.diffs = [modifiedDiff("a.py")]
        repository.untracked = ["new.py"]
        let harness = ReviewHarness(repository)
        let (project, review) = await harness.open()
        let diff = DiffTabLayout(.changes(copy: project.main.path, path: "new.py"), isPreview: true)
        project.restore(
            ProjectLayout(root: project.project.root, rightPanels: ["changes"], diffs: [diff], selectedDiff: 0)
        )
        review.followShownCopy()
        #expect(await eventually { !review.isLoading && review.selection?.file.path == "new.py" })
        #expect(review.changes?.openUnversioned.isEmpty == true)
        withExtendedLifetime(harness) {}
    }

    @Test("Opening an untracked file of another copy in Review opens its group")
    func requestedUntracked() async throws {
        var repository = ReviewRepository()
        repository.diffs = [modifiedDiff("a.py")]
        repository.untracked = ["new.py"]
        let opened = await open(repository)
        let (review, project) = (opened.review, opened.project)
        let workspace = try #require(project.workspaces.first)
        review.review(workspace, file: "new.py")
        #expect(await review.showsFirstFile())
        #expect(review.selection?.file.path == "new.py")
        #expect(review.changes?.openUnversioned == [""])
        withExtendedLifetime(opened) {}
    }

    @Test("A group closed over a shown untracked file stays closed on a reload, its tab still showing the file")
    func reloadKeepsFold() async throws {
        var repository = ReviewRepository()
        repository.diffs = [modifiedDiff("a.py")]
        repository.untracked = ["new.py"]
        let opened = await open(repository)
        let (review, project) = (opened.review, opened.project)
        review.select("new.py")
        #expect(await eventually { review.selection?.file.path == "new.py" })
        review.changes?.setUnversionedOpen(false)
        review.reload()
        #expect(await eventually { !review.isLoading })
        #expect(review.selection?.file.path == "new.py")
        #expect(review.changes?.openUnversioned.isEmpty == true)
        let workspace = try #require(project.workspaces.first)
        review.pick(workspace)
        #expect(await eventually { !review.isLoading })
        #expect(review.changes?.openUnversioned.isEmpty == true)
        review.changes?.setUnversionedOpen(true)
        review.pick(project.main)
        #expect(await eventually { !review.isLoading })
        #expect(review.changes?.openUnversioned.isEmpty == true)
        review.pick(workspace)
        #expect(review.changes?.openUnversioned == [""])
        withExtendedLifetime(opened) {}
    }
}
