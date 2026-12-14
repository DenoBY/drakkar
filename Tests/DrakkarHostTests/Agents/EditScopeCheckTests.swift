import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite("Edit scope check")
struct EditScopeCheckTests {
    /// A main checkout and workspace `ws-3` side by side, in a temporary folder that is not writable
    /// by itself here.
    private struct Layout {
        let temp: TempFolder
        let main: URL
        let workspace: URL
        let scope: AgentEditScope

        init(extra: [URL] = []) throws {
            temp = try TempFolder()
            main = try temp.folder("repo")
            workspace = try temp.folder("worktrees/ws-3")
            scope = AgentEditScope(name: "login-form", folders: [workspace], extraFolders: extra, readOnly: [main])
        }

        func path(_ url: URL, _ file: String) -> String {
            url.appending(path: file).path(percentEncoded: false)
        }

        /// The refusal of an edit of `path`, with no folder writable but the scope's.
        func refusal(path: String, cwd: String? = nil) -> String? {
            EditScopeCheck.refusal(
                ofEditing: path,
                cwd: cwd ?? WorkspaceEnvironment.path(of: workspace),
                scope: scope,
                writable: []
            )
        }
    }

    @Test("A file inside the workspace may be edited, a new one too")
    func inside() throws {
        let layout = try Layout()
        try layout.temp.write("a", to: "worktrees/ws-3/Sources/a.swift")
        #expect(layout.refusal(path: layout.path(layout.workspace, "Sources/a.swift")) == nil)
        #expect(layout.refusal(path: layout.path(layout.workspace, "New/b.swift")) == nil)
    }

    @Test("A file in the main checkout is refused, and the reason names it and the workspace")
    func outside() throws {
        let layout = try Layout()
        let target = layout.path(layout.main, "Sources/a.swift")
        let reason = try #require(layout.refusal(path: target))
        #expect(reason.contains(target))
        #expect(reason.contains("workspace login-form"))
        #expect(reason.contains("read-only"))
    }

    @Test("A sibling folder whose name starts like the workspace's is outside it")
    func siblingPrefix() throws {
        let layout = try Layout()
        _ = try layout.temp.folder("worktrees/ws-30")
        #expect(layout.refusal(path: layout.path(layout.workspace, "../ws-30/a.swift")) != nil)
        #expect(layout.refusal(path: layout.temp.url.appending(path: "worktrees/ws-30/a.swift").path) != nil)
        #expect(layout.refusal(path: layout.path(layout.workspace, "../../repo/a.swift")) != nil)
    }

    @Test("A link inside the workspace that points at the main checkout does not open it")
    func symlink() throws {
        let layout = try Layout()
        try layout.temp.write("a", to: "repo/a.swift")
        try FileManager.default.createSymbolicLink(
            at: layout.workspace.appending(path: "shared"),
            withDestinationURL: layout.main
        )
        #expect(layout.refusal(path: layout.path(layout.workspace, "shared/a.swift")) != nil)
        #expect(layout.refusal(path: layout.path(layout.workspace, "shared/new.swift")) != nil)
        #expect(layout.refusal(path: layout.path(layout.workspace, "shared/../a.swift")) != nil)
    }

    @Test("A link to the workspace from outside reaches files inside it")
    func linkToWorkspace() throws {
        let layout = try Layout()
        let alias = layout.temp.url.appending(path: "alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: layout.workspace)
        #expect(layout.refusal(path: layout.path(alias, "a.swift")) == nil)
    }

    @Test("A relative path is taken from the cwd, or the workspace's folder without one; `..` cannot climb out")
    func relative() throws {
        let layout = try Layout()
        let cwd = WorkspaceEnvironment.path(of: layout.workspace.appending(path: "Sources"))
        #expect(layout.refusal(path: "a.swift", cwd: cwd) == nil)
        #expect(layout.refusal(path: "../Tests/a.swift", cwd: cwd) == nil)
        #expect(layout.refusal(path: "../../../repo/a.swift", cwd: cwd) != nil)
        #expect(layout.refusal(path: "missing/../../../../repo/a.swift", cwd: cwd) != nil)
        let noCwd = EditScopeCheck.refusal(ofEditing: "a.swift", cwd: nil, scope: layout.scope, writable: [])
        #expect(noCwd == nil)
        let relativeCwd = EditScopeCheck.refusal(ofEditing: "a.swift", cwd: "x", scope: layout.scope, writable: [])
        #expect(relativeCwd == nil)
    }

    @Test("Extra folders such as the subagents' copies are writable too")
    func extraFolders() throws {
        let temp = try TempFolder()
        let copies = try temp.folder("agents/ws-3")
        let layout = try Layout(extra: [copies])
        #expect(layout.refusal(path: copies.appending(path: "agent-1/a.swift").path) == nil)
        #expect(layout.refusal(path: temp.url.appending(path: "agents/main/agent-2/a.swift").path) != nil)
    }

    @Test("Writable folders stay open but for the read-only ones in them")
    func writable() throws {
        let layout = try Layout()
        let scratch = layout.temp.url.appending(path: "scratch/notes.md").path(percentEncoded: false)
        func refusal(_ path: String, writable: [URL]) -> String? {
            EditScopeCheck.refusal(ofEditing: path, cwd: nil, scope: layout.scope, writable: writable)
        }
        #expect(refusal(scratch, writable: [layout.temp.url]) == nil)
        #expect(refusal(scratch, writable: []) != nil)
        #expect(refusal(layout.path(layout.main, "a.swift"), writable: [layout.temp.url]) != nil)
        #expect(refusal("/tmp/drakkar-edit-guard/a.txt", writable: EditScopeCheck.temporaryFolders) == nil)
    }

    @Test("Lexical normalization drops `.`, `..` and empty components")
    func lexical() {
        #expect(EditScopeCheck.lexical("/a/./b//c/../d") == "/a/b/d")
        #expect(EditScopeCheck.lexical("/../a") == "/a")
        #expect(EditScopeCheck.lexical("/") == "/")
    }

    @Test(
        "In a workspace of several repositories its projects are open; a project left out, the root's files and another workspace are not"
    )
    func workspaceOfSeveral() throws {
        let temp = try TempFolder()
        let root = try temp.folder("ivroshe")
        try temp.write("a", to: "ivroshe/compose.yml")
        let docs = try temp.folder("ivroshe/docs")
        let apiMain = try temp.folder("ivroshe/api")
        let folder = try temp.folder("location/ivroshe-1/ws-1")
        let api = try temp.folder("location/ivroshe-1/ws-1/api")
        let other = try temp.folder("location/ivroshe-1/ws-2")
        try FileManager.default.createSymbolicLink(
            at: folder.appending(path: "compose.yml"),
            withDestinationURL: root.appending(path: "compose.yml")
        )
        let scope = AgentEditScope(
            name: "ws-1",
            folders: [folder, api],
            readOnly: [root, docs, other],
            projectsLeftOut: [docs],
            sharedRoot: SharedRoot(root: root, projects: [apiMain, docs])
        )
        func refusal(_ path: URL) -> String? {
            EditScopeCheck.refusal(
                ofEditing: path.path(percentEncoded: false),
                cwd: WorkspaceEnvironment.path(of: folder),
                scope: scope,
                writable: []
            )
        }
        #expect(refusal(api.appending(path: "src/a.ts")) == nil)
        #expect(refusal(folder.appending(path: "notes.md")) == nil)
        let leftOut = try #require(refusal(docs.appending(path: "README.md")))
        #expect(leftOut.contains("is in project docs, which workspace ws-1 does not have"))
        #expect(leftOut.contains("add_workspace_project"))
        let throughLink = try #require(refusal(folder.appending(path: "compose.yml")))
        #expect(throughLink.contains("is a file of the folder ivroshe itself"))
        #expect(throughLink.contains("changed in the main folder, \(WorkspaceEnvironment.path(of: root))"))
        #expect(!throughLink.contains("add_workspace_project"))
        let inPlace = try #require(refusal(root.appending(path: "compose.yml")))
        #expect(inPlace.contains("is a file of the folder ivroshe itself"))
        // A project's own main checkout is not a file of the folder.
        let project = try #require(refusal(apiMain.appending(path: "src/a.ts")))
        #expect(project.contains("outside workspace ws-1"))
        #expect(refusal(other.appending(path: "api/a.ts")) != nil)
    }
}
