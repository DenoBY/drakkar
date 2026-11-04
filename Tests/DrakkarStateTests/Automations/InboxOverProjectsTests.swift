import DrakkarCore
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("The Inbox stays over the projects of its window")
struct InboxOverProjectsTests {
    private func folder(_ path: String) -> URL {
        URL(filePath: path, directoryHint: .isDirectory)
    }

    @Test("A click on a project tab keeps it; whatever else leads to a project shows that project")
    func selecting() async throws {
        let harness = Harness(repository: FakeRepository(isGit: false))
        let store = harness.store
        let first = await store.open(folder("/p/first"))
        let window = try #require(store.window(of: first))
        let second = await store.open(folder("/p/second"), in: window)
        store.select(first)
        first.openInbox()
        #expect(first.isInboxOpen)

        store.select(second, keepsInbox: true)
        #expect(second.isInboxOpen)
        #expect(!first.isInboxOpen)

        second.closeInbox()
        #expect(!second.isInboxOpen)
        store.select(first, keepsInbox: true)
        #expect(!first.isInboxOpen)

        first.openInbox()
        store.select(first)
        #expect(first.isInboxOpen)
        store.select(second)
        #expect(!second.isInboxOpen)
        store.select(first)
        #expect(!first.isInboxOpen)

        first.openInbox()
        let third = await store.open(folder("/p/third"), in: window)
        #expect(!third.isInboxOpen)
        store.select(first, keepsInbox: true)
        #expect(!first.isInboxOpen)
    }

    @Test("Opening a project without showing it leaves the Inbox as it is")
    func openingBehind() async throws {
        let harness = Harness(repository: FakeRepository(isGit: false))
        let store = harness.store
        let first = await store.open(folder("/p/first"))
        let window = try #require(store.window(of: first))
        first.openInbox()
        _ = await store.open(folder("/p/second"), in: window, focus: false)
        #expect(first.isInboxOpen)
    }

    @Test("Another window has its own")
    func windows() async throws {
        let harness = Harness(repository: FakeRepository(isGit: false))
        let store = harness.store
        let first = await store.open(folder("/p/first"))
        let elsewhere = await store.open(folder("/p/elsewhere"), focus: false)
        _ = try #require(store.detach(elsewhere, frame: nil))
        first.openInbox()
        #expect(first.isInboxOpen)
        #expect(!elsewhere.isInboxOpen)
    }
}
