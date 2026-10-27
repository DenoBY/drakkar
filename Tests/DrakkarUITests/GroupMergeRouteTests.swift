import Testing

@testable import DrakkarUI

@MainActor
@Suite("Where a project of a workspace of several repositories merges")
struct GroupMergeRouteTests {
    @Test("A project made from its target names only the target")
    func sameBase() {
        #expect(GroupMergeDialog.route("ws-4", into: "main", from: "main") == "ws-4 → main")
    }

    @Test("A project made from another branch says so")
    func otherBase() {
        #expect(GroupMergeDialog.route("ws-4", into: "main", from: "develop") == "ws-4 → main · made from develop")
    }

    @Test("A project without a known base names only the target")
    func noBase() {
        #expect(GroupMergeDialog.route("ws-4", into: "main", from: nil) == "ws-4 → main")
    }
}
