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
        let first = await store.opened(folder("/p/first"))
        let window = try #require(store.appWindows.window(of: first))
        let second = await store.opened(folder("/p/second"), in: window)
        store.appWindows.select(first)
        first.viewState.openInbox()
        #expect(first.viewState.isInboxOpen)

        store.appWindows.select(second, keepsInbox: true)
        #expect(second.viewState.isInboxOpen)
        #expect(!first.viewState.isInboxOpen)

        second.viewState.closeInbox()
        #expect(!second.viewState.isInboxOpen)
        store.appWindows.select(first, keepsInbox: true)
        #expect(!first.viewState.isInboxOpen)

        first.viewState.openInbox()
        store.appWindows.select(first)
        #expect(first.viewState.isInboxOpen)
        store.appWindows.select(second)
        #expect(!second.viewState.isInboxOpen)
        store.appWindows.select(first)
        #expect(!first.viewState.isInboxOpen)

        first.viewState.openInbox()
        let third = await store.opened(folder("/p/third"), in: window)
        #expect(!third.viewState.isInboxOpen)
        store.appWindows.select(first, keepsInbox: true)
        #expect(!first.viewState.isInboxOpen)
    }

    @Test("Opening a project without showing it leaves the Inbox as it is")
    func openingBehind() async throws {
        let harness = Harness(repository: FakeRepository(isGit: false))
        let store = harness.store
        let first = await store.opened(folder("/p/first"))
        let window = try #require(store.appWindows.window(of: first))
        first.viewState.openInbox()
        _ = await store.opened(folder("/p/second"), in: window, focus: false)
        #expect(first.viewState.isInboxOpen)
    }

    @Test("Another window has its own")
    func windows() async throws {
        let harness = Harness(repository: FakeRepository(isGit: false))
        let store = harness.store
        let first = await store.opened(folder("/p/first"))
        let elsewhere = await store.opened(folder("/p/elsewhere"), focus: false)
        _ = try #require(store.appWindows.detach(elsewhere, frame: nil))
        first.viewState.openInbox()
        #expect(first.viewState.isInboxOpen)
        #expect(!elsewhere.viewState.isInboxOpen)
    }
}
