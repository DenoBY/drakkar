import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Opening the Inbox for another part of the app")
struct InboxOpeningTests {
    @Test("The project in front shows the item, and the Inbox learns that a window shows it")
    func showsInFront() async {
        let harness = Harness()
        let project = await harness.open()
        let opening = InboxOpening(app: harness.store)
        let inbox = harness.store.inbox
        opening.follow(front: { project })
        #expect(!inbox.isScreenOpen)
        inbox.show(UUID())
        opening.follow(front: { project })
        #expect(inbox.itemToShow == nil)
        #expect(project.viewState.isInboxOpen)
        #expect(inbox.isScreenOpen)
        project.viewState.closeInbox()
        opening.follow(front: { project })
        #expect(!inbox.isScreenOpen)
    }

    @Test("The Inbox over Workspaces hides its tabs, so nothing closes or moves them")
    func hidesTabs() async {
        let harness = Harness()
        let project = await harness.open()
        let view = project.viewState
        #expect(view.showsTabs)
        view.openInbox()
        #expect(!view.showsTabs)
        view.closeInbox()
        #expect(view.showsTabs)
        view.show(.backlog)
        #expect(!view.showsTabs)
    }

    @Test("A project closed already does not take the item: the first window's does")
    func skipsClosedFront() async {
        let harness = Harness()
        let other = Harness()
        let closed = await other.open()
        let project = await harness.open()
        harness.store.inbox.show(UUID())
        InboxOpening(app: harness.store).follow(front: { closed })
        #expect(!closed.viewState.isInboxOpen)
        #expect(project.viewState.isInboxOpen)
    }

    @Test("With no window the last opened project opens for the item, once; with none known the item waits")
    func opensProject() async {
        let harness = Harness()
        await harness.store.start(launchDirectory: nil)
        let store = harness.store
        let opening = InboxOpening(app: store)
        store.inbox.show(UUID())
        opening.follow(front: { nil })
        await Task.yield()
        #expect(store.appWindows.projects.isEmpty)
        #expect(store.inbox.itemToShow != nil)

        store.knownProjects.all = [Project(root: harness.root, lastOpened: Date())]
        #expect(
            await eventually {
                opening.follow(front: { nil })
                return !store.appWindows.projects.isEmpty
            }
        )
        opening.follow(front: { nil })
        #expect(store.inbox.itemToShow == nil)
        #expect(store.appWindows.projects.count == 1)
    }
}
