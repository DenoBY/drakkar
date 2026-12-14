import DrakkarModel
import Foundation
import Testing

struct DrakkarWorktreeMarkerTests {
    @Test("A marker survives encoding and decoding")
    func roundTrip() throws {
        let marker = DrakkarWorktreeMarker(
            id: UUID(),
            projectRoot: "/Users/me/repo",
            name: "ws-4",
            branch: "feature/login",
            base: "main",
            parent: "/Users/me/repo/",
            parentBranch: "feature/parent",
            task: "Fix the login redirect",
            createdBy: .agent
        )
        #expect(DrakkarWorktreeMarker.decode(try marker.encoded()) == marker)
    }

    @Test("Optional fields may be missing and unknown keys are ignored")
    func lenient() throws {
        let json = """
            {"version": 2, "id": "8E2B1E7A-3C3B-4F57-9C1A-6C5D7E8F9A0B", "projectRoot": "/r",
             "name": "ws-1", "branch": "ws-1", "base": "main", "future": true}
            """
        let marker = try #require(DrakkarWorktreeMarker.decode(Data(json.utf8)))
        #expect(marker.version == 2)
        #expect(marker.parent == nil)
    }

    @Test("A creator a newer Drakkar knows reads as the user's and keeps the rest of the marker")
    func unknownCreator() throws {
        let json = """
            {"version": 2, "id": "8E2B1E7A-3C3B-4F57-9C1A-6C5D7E8F9A0B", "projectRoot": "/r",
             "name": "ws-5", "branch": "ws-5", "base": "main", "createdBy": "reviewer",
             "parent": "/r/ws-1", "parentBranch": "ws-1", "sessionID": "s-1", "portBase": 41050, "portCount": 10}
            """
        let marker = try #require(DrakkarWorktreeMarker.decode(Data(json.utf8)))
        #expect(marker.createdBy == .user)
        #expect(marker.parent == "/r/ws-1")
        #expect(marker.parentBranch == "ws-1")
        #expect(marker.sessionID == "s-1")
        #expect(marker.ports == PortBlock(base: 41050, count: 10))
    }

    @Test("A marker of a linked workspace, which Drakkar no longer makes, reads as an ordinary workspace's")
    func linkedMarker() throws {
        let json = """
            {"version": 1, "id": "8E2B1E7A-3C3B-4F57-9C1A-6C5D7E8F9A0B", "projectRoot": "/r",
             "name": "ws-3", "branch": "feature/login", "base": "main",
             "linkID": "1F2E3D4C-5B6A-4978-8695-A4B3C2D1E0F9", "createdBy": "user"}
            """
        let marker = try #require(DrakkarWorktreeMarker.decode(Data(json.utf8)))
        #expect(marker.name == "ws-3")
        #expect(marker.branch == "feature/login")
        #expect(marker.groupID == nil)
        let written = try #require(String(bytes: try marker.encoded(), encoding: .utf8))
        #expect(!written.contains("1F2E3D4C"))
    }

    @Test("A marker written before task, createdBy and parentBranch reads as the user's, without them")
    func oldMarker() throws {
        let json = """
            {"version": 1, "id": "8E2B1E7A-3C3B-4F57-9C1A-6C5D7E8F9A0B", "projectRoot": "/r",
             "name": "ws-1", "branch": "ws-1", "base": "main", "parent": "/r/ws-0/"}
            """
        let marker = try #require(DrakkarWorktreeMarker.decode(Data(json.utf8)))
        #expect(marker.createdBy == .user)
        #expect(marker.task == nil)
        #expect(marker.parentBranch == nil)
        #expect(marker.parent == "/r/ws-0/")
    }

    @Test("A marker written before ports reads without a block; one with ports keeps it")
    func ports() throws {
        let old = """
            {"version": 1, "id": "8E2B1E7A-3C3B-4F57-9C1A-6C5D7E8F9A0B", "projectRoot": "/r",
             "name": "ws-1", "branch": "ws-1", "base": "main"}
            """
        let legacy = try #require(DrakkarWorktreeMarker.decode(Data(old.utf8)))
        #expect(legacy.ports == nil)
        #expect(legacy.portBase == nil && legacy.portCount == nil)

        let new = """
            {"version": 1, "id": "8E2B1E7A-3C3B-4F57-9C1A-6C5D7E8F9A0B", "projectRoot": "/r",
             "name": "ws-1", "branch": "ws-1", "base": "main", "portBase": 41010, "portCount": 10}
            """
        let marker = try #require(DrakkarWorktreeMarker.decode(Data(new.utf8)))
        #expect(marker.ports == PortBlock(base: 41010, count: 10))
        #expect(DrakkarWorktreeMarker.decode(try marker.encoded()) == marker)

        var given = legacy
        given.ports = PortBlock(base: 41020, count: 10)
        #expect(given.portBase == 41020 && given.portCount == 10)
    }

    @Test("A marker of an agent's child workspace keeps its task, creator and parent branch")
    func newMarker() throws {
        let json = """
            {"version": 1, "id": "8E2B1E7A-3C3B-4F57-9C1A-6C5D7E8F9A0B", "projectRoot": "/r",
             "name": "ws-2", "branch": "fix/a", "base": "feature/p", "parent": "/r/ws-1/",
             "parentBranch": "feature/p", "task": "Fix A", "createdBy": "agent"}
            """
        let marker = try #require(DrakkarWorktreeMarker.decode(Data(json.utf8)))
        #expect(marker.createdBy == .agent)
        #expect(marker.task == "Fix A")
        #expect(marker.parentBranch == "feature/p")
        #expect(DrakkarWorktreeMarker.decode(try marker.encoded()) == marker)
    }

    @Test("The marker the worktree-create hook writes reads as a subagent's copy")
    func subagentMarker() throws {
        // As the script prints it: keys sorted, an uppercase uuidgen id.
        let json = """
            {
              "agentName" : "agent-a69a147c9ee25803e",
              "base" : "5e0a397a27276e752911a3450d8544be769c1cc1",
              "branch" : "drakkar/agent-a69a147c9ee25803e",
              "createdBy" : "subagent",
              "id" : "0F5E3A52-6C0B-4E7A-9C61-1D2B3C4D5E6F",
              "name" : "agent-a69a147c9ee25803e",
              "parent" : "/Users/me/.drakkar/worktrees/repo-1/ws-3",
              "parentBranch" : "feature/x",
              "projectRoot" : "/Users/me/repo \\"q\\"",
              "sessionID" : "3a651bcb-7015-4a40-884c-756d61ef59d2",
              "version" : 1
            }
            """
        let marker = try #require(DrakkarWorktreeMarker.decode(Data(json.utf8)))
        #expect(marker.createdBy == .subagent)
        #expect(marker.agentName == "agent-a69a147c9ee25803e")
        #expect(marker.sessionID == "3a651bcb-7015-4a40-884c-756d61ef59d2")
        #expect(marker.projectRoot == #"/Users/me/repo "q""#)
        #expect(marker.ports == nil)
        #expect(DrakkarWorktreeMarker.decode(try marker.encoded()) == marker)
    }

    @Test("A subagent's copy is removable only when clean and holding nothing its parent lacks")
    func subagentCopyRemovable() {
        #expect(SubagentCopy.isRemovable(uncommitted: 0, head: "a", base: "a", commitsBeyondParent: nil))
        #expect(!SubagentCopy.isRemovable(uncommitted: 1, head: "a", base: "a", commitsBeyondParent: nil))
        #expect(!SubagentCopy.isRemovable(uncommitted: 0, head: "b", base: "a", commitsBeyondParent: 2))
        #expect(SubagentCopy.isRemovable(uncommitted: 0, head: "b", base: "a", commitsBeyondParent: 0))
        #expect(!SubagentCopy.isRemovable(uncommitted: 0, head: "b", base: "a", commitsBeyondParent: nil))
        #expect(TestAgents.copyNames.agentID(name: "agent-a69a147c9ee25803e") == "a69a147c9ee25803e")
        #expect(TestAgents.copyNames.agentID(name: "mywt") == nil)
        #expect(TestAgents.copyNames.agentID(name: "agent-") == nil)
        #expect(TestAgents.copyNames.name(agentID: "a1") == "agent-a1")
        #expect(TestAgents.copyNames.isWorkflowName("wf_27dbab16-c23-1"))
        #expect(!TestAgents.copyNames.isWorkflowName("wf_"))
        #expect(!TestAgents.copyNames.isWorkflowName("agent-a1"))
        #expect(!TestAgents.copyNames.isWorkflowName(nil))
        #expect(TestAgents.copyNames.agentID(name: "wf_27dbab16-c23-1") == nil)
    }

    @Test("A copy's row is named by a branch other than the one it was made on; else, or detached, the folder")
    func copyRowName() {
        func name(_ branch: String?, madeOn: String?, folder: String = "agent-a19") -> String {
            TestAgents.registry.copyRowName(branch: branch, madeOn: madeOn, folder: folder)
        }
        // With a marker: its branch decides.
        #expect(name("fix/io", madeOn: "drakkar/agent-a19") == "fix/io")
        #expect(name("drakkar/agent-a19", madeOn: "drakkar/agent-a19") == "agent-a19")
        #expect(name("drakkar/fix-login", madeOn: "drakkar/fix-login", folder: "fix-login") == "fix-login")
        #expect(name("drakkar/agent-a19", madeOn: "drakkar/fix-login") == "drakkar/agent-a19")
        // Renamed by its agent: the marker follows the new name, which the row shows.
        #expect(name("perf/p2c", madeOn: "perf/p2c") == "perf/p2c")
        #expect(name(nil, madeOn: "drakkar/agent-a19") == "agent-a19")
        #expect(name("", madeOn: nil) == "agent-a19")
        // Without one: the branches the hook and Claude Code make keep the folder.
        #expect(name("drakkar/agent-a19", madeOn: nil) == "agent-a19")
        #expect(name("drakkar/fix-login", madeOn: nil, folder: "fix-login") == "fix-login")
        #expect(name("worktree-fix-login", madeOn: nil, folder: "fix-login") == "fix-login")
        let workflow = "wf_27dbab16-c23-1"
        #expect(name("drakkar/" + workflow, madeOn: nil, folder: workflow) == workflow)
        #expect(name("drakkar/feature", madeOn: nil) == "drakkar/feature")
        #expect(name("fix/io", madeOn: nil) == "fix/io")
    }

    @Test("A folder may be a subagent's copy when it or a parent bears that copy's name or a workflow copy's")
    func mayBeCopy() {
        func folder(_ path: String) -> URL { URL(filePath: path, directoryHint: .isDirectory) }
        let agents = "/Users/me/.drakkar/worktrees/repo-1/agents/main/"
        #expect(TestAgents.copyNames.mayBeCopy(folder(agents + "agent-a10"), of: "a10"))
        #expect(TestAgents.copyNames.mayBeCopy(folder(agents + "agent-a10/src/app"), of: "a10"))
        #expect(!TestAgents.copyNames.mayBeCopy(folder(agents + "agent-a11"), of: "a10"))
        #expect(!TestAgents.copyNames.mayBeCopy(folder(agents + "agent-a100"), of: "a10"))
        #expect(TestAgents.copyNames.mayBeCopy(folder(agents + "wf_x"), of: "a10"))
        #expect(TestAgents.copyNames.mayBeCopy(folder(agents + "wf_x/src"), of: "a10"))
        #expect(!TestAgents.copyNames.mayBeCopy(folder(agents + "wf_"), of: "a10"))
        #expect(!TestAgents.copyNames.mayBeCopy(folder("/Users/me/repo"), of: "a10"))
        #expect(!TestAgents.copyNames.mayBeCopy(nil, of: "a10"))
    }

    @Test("Data that is not a marker decodes to nil")
    func notAMarker() {
        #expect(DrakkarWorktreeMarker.decode(Data("{\"name\": \"x\"}".utf8)) == nil)
        #expect(DrakkarWorktreeMarker.decode(Data("nope".utf8)) == nil)
    }
}
