import DrakkarCore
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
            linkID: UUID(),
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
        #expect(marker.linkID == nil)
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

    @Test("Data that is not a marker decodes to nil")
    func notAMarker() {
        #expect(DrakkarWorktreeMarker.decode(Data("{\"name\": \"x\"}".utf8)) == nil)
        #expect(DrakkarWorktreeMarker.decode(Data("nope".utf8)) == nil)
    }
}
