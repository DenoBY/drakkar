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
            linkID: UUID()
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

    @Test("Data that is not a marker decodes to nil")
    func notAMarker() {
        #expect(DrakkarWorktreeMarker.decode(Data("{\"name\": \"x\"}".utf8)) == nil)
        #expect(DrakkarWorktreeMarker.decode(Data("nope".utf8)) == nil)
    }
}
