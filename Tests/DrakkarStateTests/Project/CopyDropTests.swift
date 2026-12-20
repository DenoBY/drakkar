import Testing

@testable import DrakkarState

@MainActor
@Suite("Workspace settings: a line dropped on a group of the files")
struct CopyDropTests {
    private static let own = WorkspaceCopyRow(pattern: "/.env", title: ".env", kind: .line)
    private static let shared = WorkspaceCopyRow(pattern: "docs/", title: "docs/", kind: .line, isShared: true)

    @Test("A line of the machine's own dropped on the files on every machine is shared; a shared one goes back")
    func otherGroup() {
        #expect(CopyDrop.action(of: Self.own, on: true, canDrop: true) == .share)
        #expect(CopyDrop.action(of: Self.shared, on: false, canDrop: true) == .keepOwn)
    }

    @Test("A drop on its own group, on neither, or of a line that cannot go does nothing")
    func nothing() {
        #expect(CopyDrop.action(of: Self.own, on: false, canDrop: true) == nil)
        #expect(CopyDrop.action(of: Self.shared, on: true, canDrop: true) == nil)
        #expect(CopyDrop.action(of: Self.own, on: nil, canDrop: true) == nil)
        #expect(CopyDrop.action(of: Self.shared, on: nil, canDrop: true) == nil)
        #expect(CopyDrop.action(of: Self.own, on: true, canDrop: false) == nil)
        #expect(CopyDrop.action(of: Self.shared, on: false, canDrop: false) == nil)
    }
}
