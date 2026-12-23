import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

/// `state.json` of format 6: Review is the Changes panel of Workspaces and its file a tab, beside the tabs of commits'
/// files.
@Suite("App state of format 6", .hangGuard)
struct AppStateFormatSixTests {
    private static let root = folder("/Users/dev/sundial/")
    private static let worktree = folder("/Users/dev/sundial-ws-1/")
    private static let first = CommitDiffLayout(hash: "a41c", path: "a.py", parent: nil, project: nil, subject: "Add a")
    private static let second = CommitDiffLayout(
        hash: "9b4f",
        path: "b.py",
        parent: "77aa",
        project: "api",
        subject: "Merge"
    )

    private static func folder(_ path: String) -> URL {
        URL(filePath: path, directoryHint: .isDirectory)
    }

    /// The one project a format 5 file holds, its layout written as `fields` beside the root and no tabs.
    private func upgraded(_ fields: String) async throws -> ProjectLayout {
        let folder = try TempFolder()
        let file = try folder.write(
            #"""
            {"version": 5, "projects": [], "groups": [], "windows": [{"projects": [
             {"root": "file:///Users/dev/sundial/", "workspaces": [], \#(fields)}]}]}
            """#,
            to: "state.json"
        )
        let state = try #require(try await FileAppStateStore(file: file).load())
        return try #require(state.windows.first?.projects.first)
    }

    private static let position = #""review": {"target": "file:///Users/dev/sundial-ws-1/", "file": "src/noon.py"}"#
    private static let commits = #"""
        "commitDiffs": [{"hash": "a41c", "path": "a.py", "subject": "Add a"},
         {"hash": "9b4f", "path": "b.py", "parent": "77aa", "project": "api", "subject": "Merge"}]
        """#
    private static let shown = DiffTabLayout(
        .changes(copy: worktree, path: "src/noon.py"),
        openedFrom: worktree,
        isPreview: true
    )

    @Test("The Review mode opens as Workspaces with the Changes panel and its file in the preview tab in front")
    func reviewMode() async throws {
        let layout = try await upgraded(#""mode": "review", \#(Self.position)"#)
        #expect(layout.mode == "workspaces")
        #expect(layout.rightPanels == ["changes"])
        #expect(layout.review == ReviewPosition(target: Self.worktree))
        #expect(layout.diffs == [Self.shown])
        #expect(layout.selectedDiff == 0)
    }

    @Test("The file of the Review mode goes after the tabs of commits' files and takes the front from them")
    func reviewModeWithCommitFiles() async throws {
        let layout = try await upgraded(
            #""mode": "review", \#(Self.position), \#(Self.commits), "selectedCommitDiff": 0"#
        )
        #expect(
            layout.diffs == [DiffTabLayout(.commit(Self.first)), DiffTabLayout(.commit(Self.second)), Self.shown]
        )
        #expect(layout.selectedDiff == 2)
    }

    @Test("The Review mode without a file or a target opens the Changes panel alone")
    func reviewModeWithoutFile() async throws {
        let withoutFile = try await upgraded(
            #""mode": "review", "review": {"target": "file:///Users/dev/sundial-ws-1/"}, \#(Self.commits)"#
        )
        #expect(withoutFile.mode == "workspaces")
        #expect(withoutFile.rightPanels == ["changes"])
        #expect(withoutFile.review == ReviewPosition(target: Self.worktree))
        #expect(withoutFile.diffs?.count == 2)
        #expect(withoutFile.selectedDiff == nil)
        let withoutPosition = try await upgraded(#""mode": "review""#)
        #expect(withoutPosition.mode == "workspaces")
        #expect(withoutPosition.rightPanels == ["changes"])
        #expect(withoutPosition.review == nil)
        #expect(withoutPosition.diffs == nil)
    }

    @Test("Another mode stays, no panel open, and what Review last showed is only its copy")
    func otherMode() async throws {
        let layout = try await upgraded(
            #""mode": "backlog", \#(Self.position), \#(Self.commits), "selectedCommitDiff": 1"#
        )
        #expect(layout.mode == "backlog")
        #expect(layout.rightPanels == nil)
        #expect(layout.review == ReviewPosition(target: Self.worktree))
        #expect(layout.diffs == [DiffTabLayout(.commit(Self.first)), DiffTabLayout(.commit(Self.second))])
        #expect(layout.selectedDiff == 1)
    }

    @Test("A tab of a commit's file that does not read goes alone; the selection stays on its tab")
    func unreadableCommitFile() async throws {
        let broken = #""commitDiffs": [{"hash": 7}, "x", {"hash": "a41c", "path": "a.py", "subject": "Add a"}]"#
        let layout = try await upgraded(#"\#(broken), "selectedCommitDiff": 2"#)
        #expect(layout.diffs == [DiffTabLayout(.commit(Self.first))])
        #expect(layout.selectedDiff == 0)
        let review = try await upgraded(#""mode": "review", \#(Self.position), \#(broken)"#)
        #expect(review.diffs == [DiffTabLayout(.commit(Self.first)), Self.shown])
        #expect(review.selectedDiff == 1)
        let notAList = try await upgraded(#""mode": "review", \#(Self.position), "commitDiffs": 7"#)
        #expect(notAList.diffs == [Self.shown])
        #expect(notAList.selectedDiff == 0)
    }

    @Test("A Review position that does not read costs only itself")
    func unreadablePosition() async throws {
        for position in [#""review": 4"#, #""review": {"file": 7}"#, #""review": {"target": 1, "file": "a.py"}"#] {
            let layout = try await upgraded(#""mode": "review", \#(position), \#(Self.commits)"#)
            #expect(layout.mode == "workspaces")
            #expect(layout.rightPanels == ["changes"])
            #expect(layout.review == nil)
            #expect(layout.diffs?.count == 2)
            #expect(layout.selectedDiff == nil)
        }
    }

    @Test("A server place's tabs of commits' files come over with their selection; a closed project's Review too")
    func placesAndClosedProjects() async throws {
        let folder = try TempFolder()
        let file = try folder.write(
            #"""
            {"version": 5, "projects": [], "groups": [], "windows": [{"projects": [
             {"root": "file:///Users/dev/sundial/", "workspaces": [], "places": [7,
              {"hostId": "h-1", "root": "file:///home/dev/sundial/", "workspaces": [],
               \#(Self.commits), "selectedCommitDiff": 1}]}]}],
             "closedProjects": [
              {"root": "file:///Users/dev/sundial/", "workspaces": [], "mode": "review", \#(Self.position)}]}
            """#,
            to: "state.json"
        )
        let state = try #require(try await FileAppStateStore(file: file).load())
        let places = try #require(state.windows.first?.projects.first?.places)
        #expect(places.count == 1)
        #expect(places.first?.diffs == [DiffTabLayout(.commit(Self.first)), DiffTabLayout(.commit(Self.second))])
        #expect(places.first?.selectedDiff == 1)
        let closed = try #require(state.closedProjects.first)
        #expect(closed.rightPanels == ["changes"])
        #expect(closed.diffs == [Self.shown])
    }

    @Test("What v0.6.0 left in the Review mode opens with every tab of it")
    func releasedFile() async throws {
        let sample = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Fixtures/DataFiles/v0.6.0/state.json")
        let folder = try TempFolder()
        let file = try folder.write(try String(contentsOf: sample, encoding: .utf8), to: "state.json")
        let state = try #require(try await FileAppStateStore(file: file).load())
        let project = try #require(state.windows.first?.projects.first)
        #expect(project.mode == "workspaces")
        #expect(project.rightPanels == ["changes"])
        #expect(project.workspaces.first?.tabs.map(\.title) == ["Claude"])
        let paths = project.diffs?.map { diff in
            switch diff.content {
            case .changes(_, let path): "changes \(path)"
            case .commit(let commit): "commit \(commit.path)"
            }
        }
        #expect(paths == ["commit app/Cart.php", "commit app/Order.php", "changes app/Cart.php"])
        #expect(project.selectedDiff == 2)
        #expect(project.places?.first?.diffs?.count == 1)
        #expect(project.places?.first?.selectedDiff == 0)
    }

    @Test("Panels, their sizes and tabs of diffs come back as they were saved, the file written the same again")
    func roundTrip() async throws {
        let folder = try TempFolder()
        let support = AppSupportFolder(url: folder.url)
        let diffs = [
            DiffTabLayout(.commit(Self.second), openedFrom: Self.worktree),
            DiffTabLayout(.changes(copy: Self.root, path: "a b/ü.py"), openedFrom: Self.root),
            Self.shown,
        ]
        let layout = ProjectLayout(
            root: Self.root,
            mode: "workspaces",
            rightPanels: ["changes", "ask"],
            review: ReviewPosition(target: Self.worktree),
            places: [
                PlaceLayout(
                    hostId: "h-1",
                    root: Self.folder("/home/dev/sundial/"),
                    workspaces: [],
                    diffs: [Self.shown],
                    selectedDiff: 0
                )
            ],
            diffs: diffs,
            selectedDiff: 1
        )
        let state = AppState(
            windows: [WindowLayout(projects: [layout])],
            panels: PanelSizes(askPanelWidth: 400, changesPanelWidth: 340, changesPanelShare: 0.6)
        )
        let file = folder.url.appending(path: "state.json")
        try await FileAppStateStore(folder: support).save(state)
        let written = try Data(contentsOf: file)
        let loaded = try #require(try await FileAppStateStore(folder: support).load())
        #expect(loaded == state)
        try await FileAppStateStore(folder: support).save(loaded)
        #expect(try Data(contentsOf: file) == written)
    }

    @Test("A tab of a diff that does not read goes alone, and unreadable panels leave the project's tabs")
    func unreadableDiffs() throws {
        let text = #"""
            {"root": "file:///Users/dev/sundial/", "workspaces": [], "rightPanels": 4, "selectedDiff": 2,
             "diffs": [{"path": "a.py"}, {"commit": {"hash": 7}},
              {"copy": "file:///Users/dev/sundial-ws-1/", "path": "src/noon.py", "preview": "yes", "openedFrom": 3}]}
            """#
        let layout = try JSONDecoder().decode(ProjectLayout.self, from: Data(text.utf8))
        #expect(layout.rightPanels == nil)
        #expect(layout.diffs == [DiffTabLayout(.changes(copy: Self.worktree, path: "src/noon.py"))])
        #expect(layout.selectedDiff == 0)
        let place = #"""
            {"hostId": "h-1", "root": "file:///home/dev/sundial/", "workspaces": [], "selectedDiff": 0, "diffs": [7]}
            """#
        let read = try JSONDecoder().decode(PlaceLayout.self, from: Data(place.utf8))
        #expect(read.diffs?.isEmpty == true)
        #expect(read.selectedDiff == nil)
    }
}
